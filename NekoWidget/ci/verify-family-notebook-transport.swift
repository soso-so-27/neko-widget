import CryptoKit
import Foundation

private enum Failure: Error { case check(String), lostReply, storage }
private func check(_ value: Bool, _ message: String) throws { if !value { throw Failure.check(message) } }
private func rejects(_ expected: FamilyNotebookTransportError, _ action: () async throws -> Void) async throws {
    do { try await action() } catch let error as FamilyNotebookTransportError { try check(error == expected, "expected \(expected), got \(error)"); return }
    throw Failure.check("expected rejection \(expected)")
}
private struct Mutation: Codable {
    let operationID: String; let expectedGeneration: Int; let expectedEpoch: Int; let payload: String
}
private actor Relay: GroupHTTPTransport {
    enum Next: Equatable { case success, lostAfterCommit, lostBeforeCommit, stale, paused, badReceipt, upgrade }
    let family: UUID, identity: GroupDeviceIdentity
    var next: Next = .success
    var requests: [URLRequest] = []
    var committed: [String: (body: Data, reply: Data)] = [:]
    init(family: UUID, identity: GroupDeviceIdentity) { self.family = family; self.identity = identity }
    func set(_ next: Next) { self.next = next }
    func count() -> Int { requests.count }
    func sent() -> [URLRequest] { requests }
    func storedCount() -> Int { committed.count }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        requests.append(request)
        let path = request.url!.path, body = request.httpBody!, deviceID = try identity.deviceID
        let timestamp = request.value(forHTTPHeaderField: "Neko-Timestamp")!, nonce = request.value(forHTTPHeaderField: "Neko-Nonce")!
        let transcript = try GroupCanonical.fields(["NW3.REQUEST", "3", deviceID, timestamp, nonce, "POST", path].map(GroupCanonical.text)
            + [GroupCanonical.hash(body)])
        try check(try identity.signingKey.publicKey.isValidSignature(GroupWire.bytes(request.value(forHTTPHeaderField: "Neko-Signature")!, count: 64),
                    for: transcript), "actual signed request binds family path/body/nonce")
        let value = try GroupWire.decode(Mutation.self, body), action = next; next = .success
        func error(_ code: String, _ status: Int) -> GroupHTTPReply {
            .init(status: status, data: Data("{\"error\":{\"code\":\"\(code)\"}}".utf8))
        }
        if action == .upgrade { return error("photo_protocol_upgrade_required", 409) }
        if action == .stale { return error("family_notebook_crypto_stale", 409) }
        if action == .paused { return error("family_notebook_paused", 403) }
        if action == .lostBeforeCommit { throw Failure.lostReply }
        struct Receipt: Encodable {
            let schemaVersion = 1; let familyID: UUID; let operationID: String; let action = "operation"
            let appliedEpoch: Int; let requestHash: Data
        }
        let reply: Data
        if let saved = committed[value.operationID] {
            if saved.body != body { return error("idempotency_conflict", 409) }
            reply = saved.reply
        } else {
            reply = try GroupWire.encode(Receipt(familyID: family, operationID: value.operationID, appliedEpoch: value.expectedEpoch,
                requestHash: FamilyNotebookTransport.requestHash(path: path, body: body)))
            committed[value.operationID] = (body, reply)
        }
        if action == .lostAfterCommit { throw Failure.lostReply }
        if action == .badReceipt { return .init(status: 200, data: Data("{}".utf8)) }
        return .init(status: 200, data: reply)
    }
}
/// No real identity/network: verifies fresh signatures after a rejected read.
private actor ReadRelay: GroupHTTPTransport {
    let identity: GroupDeviceIdentity
    let codes: [String]
    var requests: [URLRequest] = []
    init(identity: GroupDeviceIdentity, codes: [String]) { self.identity = identity; self.codes = codes }
    func sent() -> [URLRequest] { requests }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        requests.append(request)
        try check(request.httpMethod == "GET" && request.httpBody == nil, "only a read is retried")
        let message = try GroupCanonical.fields(["NW3.REQUEST", "3", identity.deviceID,
            request.value(forHTTPHeaderField: "Neko-Timestamp")!, request.value(forHTTPHeaderField: "Neko-Nonce")!,
            "GET", request.url!.path].map(GroupCanonical.text) + [GroupCanonical.hash(Data())])
        try check(try identity.signingKey.publicKey.isValidSignature(
            GroupWire.bytes(request.value(forHTTPHeaderField: "Neko-Signature")!, count: 64), for: message), "fresh read signature")
        let index = requests.count - 1
        if index < codes.count {
            return .init(status: 401, data: try JSONSerialization.data(withJSONObject: ["error": ["code": codes[index]]]))
        }
        return .init(status: 200, data: Data("{}".utf8))
    }
}
/// 11/19: the relay's push registration (family-notebook-push.ts): exact keys,
/// lowercase IDs, a base64url token, and a signed POST. Synthetic token only.
private actor PushRelay: GroupHTTPTransport {
    let identity: GroupDeviceIdentity
    var requests: [(path: String, body: Data)] = []
    var failNext: Int?
    init(identity: GroupDeviceIdentity) { self.identity = identity }
    func fail(_ status: Int) { failNext = status }
    func sent() -> [(path: String, body: Data)] { requests }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        let path = request.url!.path, body = request.httpBody ?? Data()
        try check(request.httpMethod == "POST", "push registration is a POST")
        let message = try GroupCanonical.fields(["NW3.REQUEST", "3", identity.deviceID,
            request.value(forHTTPHeaderField: "Neko-Timestamp")!, request.value(forHTTPHeaderField: "Neko-Nonce")!,
            "POST", path].map(GroupCanonical.text) + [GroupCanonical.hash(body)])
        try check(try identity.signingKey.publicKey.isValidSignature(
            GroupWire.bytes(request.value(forHTTPHeaderField: "Neko-Signature")!, count: 64), for: message), "push registration is signed")
        requests.append((path, body))
        if let status = failNext {
            failNext = nil
            return .init(status: status, data: Data("{\"error\":{\"code\":\"family_notifications_disabled\"}}".utf8))
        }
        return .init(status: 200, data: Data("{}".utf8))
    }
}

private final class BrokenJournal: GroupSecretStore, @unchecked Sendable {
    func read(_ account: String) throws -> Data? { nil }
    func write(_ data: Data, account: String, createOnly: Bool) throws { throw Failure.storage }
    func remove(_ account: String) throws { throw Failure.storage }
}

@main
private enum VerifyFamilyNotebookTransport {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("family-transport-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var identity = GroupDeviceIdentity.firstDevice(); identity.registered = true
        for code in ["replay", "invalid_authentication", "invalid_proof"] {
            let reads = ReadRelay(identity: identity, codes: [code])
            let reader = try FamilyNotebookTransport(endpoint: URL(string: "https://read.invalid")!, identity: identity,
                transport: reads, journal: GroupOperationStore(directory: root.appendingPathComponent(code)))
            _ = try await reader.read("/v3/family-notebooks/me")
            let sent = await reads.sent()
            try check(sent.count == 2 && sent[0].value(forHTTPHeaderField: "Neko-Nonce") != sent[1].value(forHTTPHeaderField: "Neko-Nonce"), "one retry uses a new nonce")
        }
        let denied = ReadRelay(identity: identity, codes: ["invalid_authentication", "invalid_authentication", "invalid_authentication"])
        let deniedReader = try FamilyNotebookTransport(endpoint: URL(string: "https://read.invalid")!, identity: identity,
            transport: denied, journal: GroupOperationStore(directory: root.appendingPathComponent("denied")))
        try await rejects(.authenticationRequired) { _ = try await deniedReader.read("/v3/family-notebooks/me") }
        try check(await denied.sent().count == 2, "persistent authentication rejection stays blocked without a loop")
        print("Family reads: fresh nonce/signature retry and persistent authentication rejection passed")

        // 11/19: the notebook's own push registration. Foundation's UUID is
        // uppercase; the relay's paths and operation IDs are lowercase.
        let pushRelay = PushRelay(identity: identity), pushFamily = UUID(), token = Data((0..<32).map { UInt8($0 * 7 % 256) })
        let pusher = try FamilyNotebookTransport(endpoint: URL(string: "https://family.invalid")!, identity: identity,
            transport: pushRelay, journal: GroupOperationStore(directory: root.appendingPathComponent("push")))
        let registerOp = UUID(), removeOp = UUID()
        try await pusher.pushSubscription(family: pushFamily, token: token, environment: "development", operationID: registerOp)
        try await pusher.pushSubscription(family: pushFamily, token: nil, environment: "development", operationID: removeOp)
        let pushes = try await pushRelay.sent().map { (path: $0.path, body: try JSONSerialization.jsonObject(with: $0.body) as! [String: Any]) }
        let base = "/v3/family-notebooks/" + pushFamily.uuidString.lowercased() + "/push-subscription"
        try check(pushes.count == 2 && pushes[0].path == base && pushes[1].path == base + "/remove", "register and remove paths, lowercase family")
        try check(Set(pushes[0].body.keys) == ["operationId", "token", "environment"], "registration body has exactly the relay's keys")
        try check(pushes[0].body["operationId"] as? String == registerOp.uuidString.lowercased(), "registration operation ID is lowercase")
        try check(pushes[0].body["token"] as? String == GroupWire.base64(token), "token is base64url")
        try check(pushes[0].body["environment"] as? String == "development", "APNs environment is sent")
        try check(Set(pushes[1].body.keys) == ["operationId"] && pushes[1].body["operationId"] as? String == removeOp.uuidString.lowercased(),
                  "removal body has only a lowercase operation ID")
        try check(pushFamily.uuidString != pushFamily.uuidString.lowercased(), "the synthetic family ID really is uppercase in Foundation")
        await pushRelay.fail(503)
        do { try await pusher.pushSubscription(family: pushFamily, token: token, environment: "development"); throw Failure.check("503 accepted") }
        catch FamilyNotebookTransportError.server(let code, let status) { try check(code == "family_notifications_disabled" && status == 503, "relay refusal surfaces") }
        try check(try GroupOperationStore(directory: root.appendingPathComponent("push")).accounts(prefix: "op:").isEmpty,
                  "push registration keeps nothing in the journal")
        print("Family push registration: signed POST, exact body, lowercase IDs, base64url token, removal and refusal passed")

        let family = UUID(), path = "/v3/family-notebooks/\(family.uuidString.lowercased())/crypto/operations"
        let relay = Relay(family: family, identity: identity), intent = GroupCanonical.hash(Data("synthetic logical edit".utf8))
        func client(endpoint: String = "https://family.invalid") throws -> FamilyNotebookTransport {
            try .init(endpoint: URL(string: endpoint)!, identity: identity, transport: relay,
                journal: GroupOperationStore(directory: root, maximumRecordBytes: 2_100_000))
        }
        func body(_ operation: UUID, epoch: Int = 1, large: Bool = false) throws -> Data {
            try GroupWire.encode(Mutation(operationID: operation.uuidString.lowercased(), expectedGeneration: epoch, expectedEpoch: epoch,
                payload: large ? String(repeating: "a", count: 1_400_000) : UUID().uuidString))
        }
        func send(_ client: FamilyNotebookTransport, _ operation: UUID, _ data: Data, replace: Bool = false) async throws -> Data {
            try await client.mutate(operationID: operation, intent: intent, path: path, body: data, replaceAfterStale: replace) { reply, sent in
                try FamilyNotebookTransport.validateCryptoReceipt(reply, body: sent, familyID: family, operationID: operation, action: "operation", path: path)
            }
        }
        // A saved preference is not an instruction to change either quota.
        let pendingZone = "notebook.nextZone." + identity.personID
        let defaults = UserDefaults.standard
        defaults.set("America/Los_Angeles", forKey: pendingZone)
        defer { defaults.removeObject(forKey: pendingZone) }
        let create = try GroupHTTPRequest.make(endpoint: URL(string: "https://family.invalid")!,
                                               path: "/v3/family-notebooks", body: Data("{}".utf8), identity: identity)
        try check(create.value(forHTTPHeaderField: "X-Window-Time-Zone") == nil &&
                  create.value(forHTTPHeaderField: "X-Window-Next-Zone") == nil, "creation uses server defaults")
        let first = try client(), op = UUID(), original = try body(op, large: true)
        await relay.set(.lostAfterCommit)
        try await rejects(.unknownOutcome) { _ = try await send(first, op, original) }
        let restart = try client()
        try await rejects(.unknownOutcome) { _ = try await send(restart, op, body(op, epoch: 2), replace: true) }
        _ = try await send(restart, op, body(op, epoch: 2))
        let requests = await relay.sent()
        try check(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Window-Next-Zone") == nil &&
                                       $0.value(forHTTPHeaderField: "X-Window-Time-Zone") == nil },
                  "neither a write nor a receipt replay changes a quota clock")
        try check(defaults.string(forKey: pendingZone) == "America/Los_Angeles", "a receipt cannot discard a preference")
        let entryKey = FamilyNotebookDailyLimits.entryKey(identity.personID)
        let photoKey = FamilyNotebookDailyLimits.photoKey(family)
        defer { defaults.removeObject(forKey: entryKey); defaults.removeObject(forKey: photoKey) }
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = 1_800_003_600
        func refusal(_ detail: [String: Any], _ request: URLRequest) throws {
            let data = try JSONSerialization.data(withJSONObject: ["error": detail])
            FamilyNotebookDailyLimits.observe(.init(status: 409, data: data), request: request,
                                              person: identity.personID, now: instant)
        }
        let code = "family_notebook_limit_exceeded"
        try refusal(["code": code, "reason": "total_bytes", "resetsAt": reset], requests[0])
        try check(defaults.object(forKey: entryKey) == nil, "a total limit has no daily reset")
        for reason in ["daily_bytes", "daily_operations"] {
            try refusal(["code": code, "reason": reason, "resetsAt": reset], requests[0])
            try check(defaults.integer(forKey: entryKey) == reset, "per-person server reset")
            try refusal(["code": code, "reason": reason], requests[0])
            try check(defaults.object(forKey: entryKey) == nil, "legacy refusal must not show a stale time")
        }
        for invalid in [1_799_999_999, 1_800_172_801] {
            try refusal(["code": code, "reason": "daily_bytes", "resetsAt": invalid], requests[0])
            try check(defaults.object(forKey: entryKey) == nil, "ignore stale or implausible reset")
        }
        try refusal(["code": "photo_daily_limit", "resetsAt": reset], requests[0])
        try check(defaults.object(forKey: photoKey) == nil, "writing cannot set the family photo reset")
        print("Notebook clock: creation, lost reply, retry, saved choice and daily versus total limits passed")
        try check(requests.count == 2 && requests[0].httpBody == original && requests[1].httpBody == original, "restart retries exactly the persisted large ciphertext")
        try check(requests[0].value(forHTTPHeaderField: "Neko-Nonce") != requests[1].value(forHTTPHeaderField: "Neko-Nonce"), "retry uses a fresh authentication nonce")
        try check(await relay.storedCount() == 1, "lost ACK never duplicates the edit")
        _ = try await send(client(), op, body(op))
        try check(await relay.count() == 2, "confirmed receipt survives reopen without network")
        try await rejects(.idempotencyConflict) { _ = try await send(client(endpoint: "https://other.invalid"), op, original) }

        let staleOp = UUID(), staleBody = try body(staleOp)
        await relay.set(.stale)
        try await rejects(.stale) { _ = try await send(first, staleOp, staleBody) }
        let resealed = try body(staleOp, epoch: 2)
        _ = try await send(client(), staleOp, resealed, replace: true)
        try check(await relay.sent().last?.httpBody == resealed, "definitive CAS rejection permits the same logical edit at the current epoch")

        let uncertain = UUID(), uncertainBody = try body(uncertain)
        await relay.set(.stale)
        try await rejects(.stale) { _ = try await send(first, uncertain, uncertainBody) }
        await relay.set(.lostBeforeCommit)
        try await rejects(.unknownOutcome) { _ = try await send(first, uncertain, uncertainBody) }
        try await rejects(.unknownOutcome) { _ = try await send(client(), uncertain, body(uncertain, epoch: 2), replace: true) }

        let paused = UUID(), pausedBody = try body(paused)
        await relay.set(.paused)
        try await rejects(.paused) { _ = try await send(first, paused, pausedBody) }
        _ = try await send(client(), paused, body(paused))
        try check(await relay.sent().last?.httpBody == pausedBody, "Plus pause keeps the original pending body")

        let malformed = UUID(), malformedBody = try body(malformed)
        await relay.set(.badReceipt)
        do { _ = try await send(first, malformed, malformedBody); throw Failure.check("malformed receipt accepted") }
        catch is DecodingError { }
        let beforeRetry = await relay.count()
        _ = try await send(client(), malformed, body(malformed))
        try check(await relay.count() == beforeRetry + 1, "malformed receipt was never cached as an ACK")

        let legacyOp = UUID(), legacyBody = try body(legacyOp)
        await relay.set(.lostBeforeCommit)
        try await rejects(.unknownOutcome) { _ = try await send(first, legacyOp, legacyBody) }
        var nextJSON = try JSONSerialization.jsonObject(with: body(legacyOp)) as! [String: Any]
        nextJSON["writeContract"] = ["version": 1, "effects": []] as [String: Any]
        await relay.set(.upgrade)
        _ = try await send(client(), legacyOp, JSONSerialization.data(withJSONObject: nextJSON))
        let upgradedBody = await relay.sent().last!.httpBody!
        var preserved = try JSONSerialization.jsonObject(with: upgradedBody) as! [String: Any]
        try check(preserved.removeValue(forKey: "writeContract") != nil, "explicit rejection upgrades envelope")
        let originalJSON = try JSONSerialization.jsonObject(with: legacyBody) as! NSDictionary
        try check(originalJSON.isEqual(to: preserved), "upgrade preserves exact original ciphertext and operation identity")

        let blocked = try FamilyNotebookTransport(endpoint: URL(string: "https://family.invalid")!, identity: identity, transport: relay, journal: BrokenJournal())
        let beforeWrite = await relay.count(), failed = UUID()
        do { _ = try await send(blocked, failed, body(failed)); throw Failure.check("journal write failure ignored") }
        catch Failure.storage { }
        try check(await relay.count() == beforeWrite, "failed durable write sends nothing")
        print("Family notebook transport: signed requests, durable large-body restart, unknown/stale distinction, pause, receipts and write-failure checks passed")
    }
}
