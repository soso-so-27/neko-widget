import Foundation

/// Contract metadata is available even when representative-photo UI/runtime is OFF.
/// An unknown contract never turns a queued edit into an acknowledgement.
enum FamilyNotebookWriteContract {
    static let supportedVersion = 1
    struct Capability: Codable, Equatable, Sendable {
        let supportedVersion: Int
        let requiredVersion: Int
        var canWrite: Bool {
            supportedVersion == FamilyNotebookWriteContract.supportedVersion
                && (0...FamilyNotebookWriteContract.supportedVersion).contains(requiredVersion)
        }
    }
    struct Envelope: Codable, Equatable, Sendable {
        let version: Int
        let effects: [Effect]
        init(effects: [Effect] = []) { self.version = supportedVersion; self.effects = effects }
    }
    struct Effect: Codable, Equatable, Sendable {
        let kind: String
        let slotID: UUID
    }
}


/// 11/19: the relay's family push registration (family-notebook-push.ts):
/// `{operationId, token, environment}` to `.../push-subscription`, and
/// `{operationId}` to `.../push-subscription/remove`. IDs are lowercase.
/// A まど subscription never stands for it.
enum FamilyNotebookPushSubscription {
    static var language: String? {
        Bundle.main.localizations.contains("en") && Bundle.main.preferredLocalizations.first == "en" ? "en" : nil
    }
    struct Registration: Encodable { let operationID: String; let token: Data; let environment: String; let language: String? }
    struct Removal: Encodable { let operationID: String }
    static func path(family: UUID, remove: Bool) -> String {
        "/v3/family-notebooks/" + family.uuidString.lowercased() + "/push-subscription" + (remove ? "/remove" : "")
    }
    static func body(token: Data?, environment: String, operationID: UUID) throws -> Data {
        let id = operationID.uuidString.lowercased()
        guard let token else { return try GroupWire.encode(Removal(operationID: id)) }
        return try GroupWire.encode(Registration(operationID: id, token: token, environment: environment, language: nil))
    }
}

enum FamilyNotebookTransportError: Error, Equatable {
    case invalidResponse, authenticationRequired, notMember, paused, unavailable
    case stale, unknownOutcome, idempotencyConflict, operationInFlight, upgradeRequired
    case server(code: String, status: Int)
}

/// Family protocol traffic uses the registered app identity. It never imports
/// photo-window membership as family consent. Only encrypted/public request
/// bodies and receipts enter the app-private journal; keys use a separate store.
actor FamilyNotebookTransport {
    private let endpoint: URL
    private let identity: GroupDeviceIdentity
    private let transport: any GroupHTTPTransport
    private let journal: any GroupSecretStore
    /// 11/20: where the pair the relay said was taken off is marked
    /// (GroupDeviceRevocation, the usual identity's device-only Keychain).
    private let revocations: (any GroupSecretStore)?
    private var inFlight = Set<UUID>()

    private struct Record: Codable {
        let operationID: UUID
        let deviceID: String
        let endpoint: String
        let intent: Data
        let path: String
        var body: Data
        var response: Data?
        // Only a definitive, authenticated CAS rejection permits resealing
        // the SAME logical edit with a current epoch. Unknown outcomes never do.
        var rejectedAsStale: Bool
    }

    init(endpoint: URL, identity: GroupDeviceIdentity, transport: any GroupHTTPTransport, journal: any GroupSecretStore,
         revocations: (any GroupSecretStore)? = nil) throws {
        guard identity.registered else { throw FamilyNotebookTransportError.authenticationRequired }
        _ = try GroupHTTPRequest.make(endpoint: endpoint, path: "/v3/family-notebooks/me", body: nil, identity: identity)
        self.endpoint = endpoint; self.identity = identity; self.transport = transport; self.journal = journal
        self.revocations = revocations
    }
    /// 11/20: the relay said this pair was taken off by another iPhone of the
    /// same person (GroupDeviceRevocation). The mark first, then the existing
    /// authenticationRequired: no second try, and a write stays in the journal
    /// unsent, with this pair. Anything else (a plain 401 included) passes.
    private func noteRevocation(_ reply: GroupHTTPReply, request: URLRequest) throws {
        guard let pair = GroupDeviceRevocation.pair(reply, request: request, identity: identity, endpoint: endpoint) else { return }
        if let revocations { try GroupDeviceRevocation.mark(pair, in: revocations) }
        throw FamilyNotebookTransportError.authenticationRequired
    }
    private func pathAllowed(_ path: String) throws {
        guard path == "/v3/family-notebooks" || path.hasPrefix("/v3/family-notebooks/") else {
            throw FamilyNotebookTransportError.invalidResponse
        }
    }
    func read(_ path: String) async throws -> Data {
        try pathAllowed(path)
        // A suspended/replayed signed GET can outlive its timestamp or nonce.
        // Retry one read with a freshly signed request; never reuse signed bytes,
        // renew an identity, or automatically repeat a mutation here.
        for attempt in 0...1 {
            try Task.checkCancellation()
            let request = try GroupHTTPRequest.make(endpoint: endpoint, path: path, body: nil, identity: identity)
            let reply: GroupHTTPReply
            do { reply = try await transport.send(request, maximumBytes: 1_600_000) }
            catch is CancellationError { throw CancellationError() }
            catch { throw FamilyNotebookTransportError.unavailable }
            try noteRevocation(reply, request: request)
            do { return try Self.check(reply) }
            catch FamilyNotebookTransportError.authenticationRequired where reply.status == 401 && attempt == 0 {
                continue
            }
        }
        throw FamilyNotebookTransportError.authenticationRequired
    }

    /// intent hashes the semantic operation (family, target, author, value),
    /// never just a button name. On retry, the original body wins even if fresh
    /// encryption/metadata supplied by the caller differs. validate must check
    /// the response against the body that was actually sent, including IDs.
    func mutate(operationID: UUID, intent: Data, path: String, body: Data, replaceAfterStale: Bool = false,
                validate: @Sendable (Data, Data) throws -> Void) async throws -> Data {
        try pathAllowed(path)
        guard intent.count == 32, (1...1_500_000).contains(body.count) else { throw FamilyNotebookTransportError.invalidResponse }
        guard inFlight.insert(operationID).inserted else { throw FamilyNotebookTransportError.operationInFlight }
        defer { inFlight.remove(operationID) }
        let account = "op:family:" + operationID.uuidString.lowercased()
        var record: Record
        if let bytes = try journal.read(account) {
            record = try GroupWire.decode(Record.self, bytes)
            guard record.operationID == operationID, record.deviceID == (try identity.deviceID), record.endpoint == endpoint.absoluteString,
                  record.intent == intent, record.path == path,
                  (1...1_500_000).contains(record.body.count) else { throw FamilyNotebookTransportError.idempotencyConflict }
            if let response = record.response {
                try validate(response, record.body)
                return response
            }
            if replaceAfterStale {
                guard record.rejectedAsStale else { throw FamilyNotebookTransportError.unknownOutcome }
                record.body = body; record.rejectedAsStale = false
                try journal.write(GroupWire.encode(record), account: account, createOnly: false)
            }
        } else {
            guard !replaceAfterStale else { throw FamilyNotebookTransportError.invalidResponse }
            record = try .init(operationID: operationID, deviceID: identity.deviceID, endpoint: endpoint.absoluteString, intent: intent, path: path,
                               body: body, response: nil, rejectedAsStale: false)
            try journal.write(GroupWire.encode(record), account: account, createOnly: true)
        }
        // Persist first; the network is never attempted after a failed write.
        // A previous rejection cannot authorize resealing after a NEW send
        // whose outcome becomes unknown (e.g. a formerly future generation).
        if record.rejectedAsStale {
            record.rejectedAsStale = false
            try journal.write(GroupWire.encode(record), account: account, createOnly: false)
        }
        let request = try GroupHTTPRequest.make(endpoint: endpoint, path: record.path, body: record.body, identity: identity)
        let reply: GroupHTTPReply
        do { reply = try await transport.send(request, maximumBytes: 262_144) }
        catch { throw FamilyNotebookTransportError.unknownOutcome }
        try noteRevocation(reply, request: request)
        noteQuota(reply, request: request)
        let response: Data
        do { response = try Self.check(reply) }
        catch FamilyNotebookTransportError.upgradeRequired {
            // Only an explicit, parsed 409 permits adding the new envelope to
            // the original rejected request. Preserve its ciphertext and ID.
            // An unknown outcome never rewrites a queued operation.
            guard var retained = try JSONSerialization.jsonObject(with: record.body) as? [String: Any],
                  retained["writeContract"] == nil,
                  let candidate = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let contract = candidate["writeContract"] as? [String: Any],
                  contract["version"] as? Int == FamilyNotebookWriteContract.supportedVersion,
                  path.hasSuffix("/crypto/operations") else {
                throw FamilyNotebookTransportError.upgradeRequired
            }
            retained["writeContract"] = contract
            record.body = try JSONSerialization.data(withJSONObject: retained, options: [.sortedKeys])
            try journal.write(GroupWire.encode(record), account: account, createOnly: false)
            let upgraded = try GroupHTTPRequest.make(endpoint: endpoint, path: record.path, body: record.body, identity: identity)
            let upgradedReply: GroupHTTPReply
            do { upgradedReply = try await transport.send(upgraded, maximumBytes: 262_144) }
            catch { throw FamilyNotebookTransportError.unknownOutcome }
            try noteRevocation(upgradedReply, request: upgraded)
            noteQuota(upgradedReply, request: upgraded)
            response = try Self.check(upgradedReply)
        }
        catch FamilyNotebookTransportError.stale {
            record.rejectedAsStale = true
            try journal.write(GroupWire.encode(record), account: account, createOnly: false)
            throw FamilyNotebookTransportError.stale
        }
        // A malformed receipt cannot turn a pending local edit into an ACK.
        try validate(response, record.body)
        record.response = response
        try journal.write(GroupWire.encode(record), account: account, createOnly: false)
        return response
    }

    /// 11/19: this iPhone's APNs token for the notebook's own pushes (nil:
    /// remove it). Not journaled: every send has a fresh operation ID and
    /// sending it again changes nothing on the relay.
    func pushSubscription(family: UUID, token: Data?, environment: String, operationID: UUID = UUID()) async throws {
        let path = FamilyNotebookPushSubscription.path(family: family, remove: token == nil)
        try pathAllowed(path)
        let body = try FamilyNotebookPushSubscription.body(token: token, environment: environment, operationID: operationID)
        let request = try GroupHTTPRequest.make(endpoint: endpoint, path: path, body: body, identity: identity)
        let reply: GroupHTTPReply
        do { reply = try await transport.send(request, maximumBytes: 16_384) }
        catch is CancellationError { throw CancellationError() }
        catch { throw FamilyNotebookTransportError.unavailable }
        try noteRevocation(reply, request: request)
        _ = try Self.check(reply)
    }

    static func requestHash(path: String, body: Data) throws -> Data {
        GroupCanonical.hash(try GroupCanonical.fields([GroupCanonical.text("NW3.OPERATION"), GroupCanonical.text("POST"),
            GroupCanonical.text(path), GroupCanonical.hash(body)]))
    }
    static func validateCryptoReceipt(_ response: Data, body: Data, familyID: UUID, operationID: UUID, action: String, path: String) throws {
        struct Receipt: Decodable {
            let schemaVersion: Int; let familyID: UUID; let operationID: UUID
            let action: String; let appliedEpoch: Int; let requestHash: Data
        }
        struct Request: Decodable { let expectedEpoch: Int }
        let request = try GroupWire.decode(Request.self, body)
        let value = try GroupWire.decode(Receipt.self, response)
        guard value.schemaVersion == 1, value.familyID == familyID, value.operationID == operationID, value.action == action,
              (0...1_000_000_000).contains(request.expectedEpoch), (0...1_000_000_000).contains(value.appliedEpoch),
              value.appliedEpoch == request.expectedEpoch + (action == "roster" ? 1 : 0),
              value.requestHash == (try requestHash(path: path, body: body)) else {
            throw FamilyNotebookTransportError.invalidResponse
        }
    }
    private func noteQuota(_ reply: GroupHTTPReply, request: URLRequest) {
        guard let path = request.url?.path, path.hasPrefix("/v3/family-notebooks/") else { return }
        let defaults = UserDefaults.standard
        let key = "notebook.nextZone." + identity.personID
        if (200...201).contains(reply.status),
           let zone = request.value(forHTTPHeaderField: "X-Window-Next-Zone"),
           defaults.string(forKey: key) == zone {
            defaults.removeObject(forKey: key)
        }
        guard reply.status == 409,
              let body = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
              let error = body["error"] as? [String: Any], let code = error["code"] as? String,
              let end = error["resetsAt"] as? Int, end > 0,
              (0.0...172800.0).contains(Double(end) - Date().timeIntervalSince1970) else { return }
        if code == "family_notebook_limit_exceeded", let reason = error["reason"] as? String,
           ["daily_operations", "daily_bytes"].contains(reason) {
            defaults.set(end, forKey: "notebook.entryReset." + identity.personID)
        } else if code == "photo_daily_limit", let family = path.split(separator: "/").dropFirst(2).first,
                  let id = UUID(uuidString: String(family)) {
            defaults.set(end, forKey: "notebook.photoReset." + id.uuidString.lowercased())
        }
    }

    private static func check(_ reply: GroupHTTPReply) throws -> Data {
        guard reply.status == 200 || reply.status == 201 else {
            struct ErrorBody: Decodable { struct Detail: Decodable { let code: String }; let error: Detail }
            guard let error = try? GroupWire.decode(ErrorBody.self, reply.data).error else { throw FamilyNotebookTransportError.unknownOutcome }
            switch error.code {
            case "invalid_authentication", "invalid_proof", "replay": throw FamilyNotebookTransportError.authenticationRequired
            case "not_found": throw FamilyNotebookTransportError.notMember
            case "family_notebook_paused": throw FamilyNotebookTransportError.paused
            case "family_notebook_stale_generation", "family_notebook_crypto_stale":
                guard reply.status == 409 else { throw FamilyNotebookTransportError.unknownOutcome }
                throw FamilyNotebookTransportError.stale
            case "photo_protocol_upgrade_required":
                guard reply.status == 409 else { throw FamilyNotebookTransportError.unknownOutcome }
                throw FamilyNotebookTransportError.upgradeRequired
            case "idempotency_conflict": throw FamilyNotebookTransportError.idempotencyConflict
            case "family_notebook_disabled", "family_notebook_unavailable": throw FamilyNotebookTransportError.unavailable
            default: throw FamilyNotebookTransportError.server(code: error.code, status: reply.status)
            }
        }
        return reply.data
    }
}
