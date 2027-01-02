import CryptoKit
import Foundation

private enum Failure: Error { case check(String) }
private func check(_ value: Bool, _ name: String) throws { if !value { throw Failure.check(name) } }
private func rejects(_ name: String, _ work: () throws -> Void) throws {
    do { try work() } catch { return }; throw Failure.check(name)
}
private final class MemorySecrets: GroupSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { lock.lock(); defer { lock.unlock() }; return values[account] }
    func write(_ data: Data, account: String, createOnly: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        if createOnly && values[account] != nil { throw GroupClientError.idempotencyConflict }; values[account] = data
    }
    func accounts(prefix: String) throws -> [String] { lock.lock(); defer { lock.unlock() }; return values.keys.filter { $0.hasPrefix(prefix) } }
    func remove(_ account: String) throws { lock.lock(); defer { lock.unlock() }; values.removeValue(forKey: account) }
}

private struct DisconnectedTransport: GroupHTTPTransport {
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply { throw GroupClientError.offline }
}

private struct SyntheticBillingSigner: GroupBillingSigner {
    var account = "11111111-1111-4111-8111-111111111111"
    static let keyID = GroupWire.base64(Data(repeating: 7, count: 16))
    static var privateKey: Curve25519.Signing.PrivateKey { try! .init(rawRepresentation: Data((192..<224).map(UInt8.init))) }
    func accountID(endpoint: URL) throws -> String { account }
    func headers(endpoint: URL, accountID: String, body: Data) throws -> [String: String] {
        guard accountID == account else { throw GroupClientError.authenticationRequired }
        let timestamp = String(Int(Date().timeIntervalSince1970)), nonce = GroupWire.randomID()
        let fields = ["NWB1.REQUEST", "1", account, Self.keyID, timestamp, nonce, "POST", GroupHostBillingSigner.path,
                      GroupWire.base64(GroupCanonical.hash(body))]
        let signature = try Self.privateKey.signature(for: GroupCanonical.fields(fields.map(GroupCanonical.text)))
        return ["Neko-Billing-Protocol-Version": "1", "Neko-Billing-Account-ID": account, "Neko-Billing-Key-ID": Self.keyID,
                "Neko-Billing-Timestamp": timestamp, "Neko-Billing-Nonce": nonce, "Neko-Billing-Signature": GroupWire.base64(signature)]
    }
}

private actor ReceiptTransport: GroupHTTPTransport {
    private var bodies: [Data] = []
    private let memory: MemorySecrets
    private let fallback: (any GroupHTTPTransport)?
    private var firstReceipt: CheckedContinuation<Void, Never>?
    init(memory: MemorySecrets, fallback: (any GroupHTTPTransport)? = nil) { self.memory = memory; self.fallback = fallback }
    func sent() -> [Data] { bodies }
    func waitForFirstReceipt() async {
        if !bodies.isEmpty { return }
        await withCheckedContinuation { firstReceipt = $0 }
    }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        if let fallback, request.url?.path.hasSuffix("/anchor-receipt") != true {
            return try await fallback.send(request, maximumBytes: maximumBytes)
        }
        guard let url = request.url, url.path.hasSuffix("/anchor-receipt"), let body = request.httpBody else {
            throw Failure.check("backfill must not register a person or fetch a roster")
        }
        let window = url.path.split(separator: "/")[2]
        guard try memory.read("anchor-receipt-pending:" + String(window)) != nil else {
            throw Failure.check("receipt must be persisted before sending")
        }
        bodies.append(body)
        firstReceipt?.resume(); firstReceipt = nil
        if fallback != nil {
            return .init(status: 404, data: Data(#"{"error":{"code":"not_found"}}"#.utf8))
        }
        if bodies.count == 1 { throw GroupClientError.offline }
        // The second request committed remotely, but its response was lost.
        if bodies.count == 2 { throw GroupClientError.offline }
        return .init(status: 200, data: try JSONSerialization.data(withJSONObject: ["state": "stored", "windowId": String(window)]))
    }
}

/// Request/response echo, not a second relay implementation. Real permissions,
/// DB races and quotas are checked by Worker integration tests. This fixture
/// exercises native persistence ordering, request bytes and HPKE round trips.
private actor EchoTransport: GroupHTTPTransport {
    private var challenges: [String: (String, Int)] = [:]
    private var signingKeys: [String: Data] = [:]
    private var nonceSet = Set<String>()
    private var creation: [String: Any]?
    private var listCreations: [String: [String: Any]] = [:]
    private var creationOrder: [String] = []
    private var dropped = false
    private var createBodies: [Data] = []
    private var publicRegistrations = 0
    private var delivery = "active"
    private var billingBodies: [Data] = []
    private var billingNonces = Set<String>()
    private var dropBillingOnce: Bool
    private var refuseBillingOnce: Bool
    let photoID = GroupWire.randomID()
    private let clientPhotoID = GroupWire.randomID()
    private var heartRows: [[String: Any]] = []
    private var heartMode = "inline"
    private var paths: [String] = []
    private var heartBodies: [Data] = []
    private var listMode = "normal"
    private var listDelay: UInt64 = 0
    private var managementEnabled = false
    private var managementClosed = false
    private var nameRevision = 0
    private var nameProof: [String: Any]?
    private var originalName: Any?
    private var nameResponseMode = "normal"
    private var managementDrops = Set<String>()
    private var managementReplies: [String: (Data, [String: Any])] = [:]
    private var managementBodies: [String: [Data]] = [:]
    private var corruptManagementReceipt = false
    private var failRefreshAfterRename = false
    func configureManagement(drop: Set<String> = []) { managementEnabled = true; managementDrops = drop }
    func disableManagement() { managementEnabled = false }
    func configureNameResponse(_ mode: String) { nameResponseMode = mode }
    func corruptNextManagementReceipt() { corruptManagementReceipt = true }
    func failNextRenameRefresh() { failRefreshAfterRename = true }
    func managementStats(_ operation: String) -> [Data] { managementBodies[operation] ?? [] }
    func configureList(_ mode: String = "normal", delay: UInt64 = 0) { listMode = mode; listDelay = delay; paths = [] }
    func requestPaths() -> [String] { paths }
    private var rotationBodies: [Data] = []
    func rotationCount() -> Int { rotationBodies.count }
    func advanceRoster(identity: GroupDeviceIdentity, includeMember: Bool) throws {
        let old = try GroupWire.decode(GroupAPIModel.CreateInput.self, JSONSerialization.data(withJSONObject: creation!))
        let anchor = GroupTrustAnchor(windowID: old.packet.roster.windowID, ownerPersonID: identity.personID,
            ownerIdentityPublicKey: identity.personPublicKey)
        let previous = try GroupRosterVerifier.restoreLocalCheckpoint(old.packet, anchor: anchor,
            pinnedRevision: old.packet.roster.revision, pinnedHash: GroupCanonical.hash(old.packet.roster.canonicalBytes()))
        var members = old.packet.roster.members.filter { $0.role == .owner }
        if includeMember {
            let guest = GroupDeviceIdentity.firstDevice()
            members.append(try .init(participantID: GroupWire.randomID(), personID: guest.personID,
                identityPublicKey: guest.personPublicKey, role: .member, devices: [guest.certificate(windowID: anchor.windowID)]))
        }
        let roster = GroupRoster(windowID: anchor.windowID, revision: previous.roster.revision + 1,
            keyEpoch: previous.roster.keyEpoch + 1, previousHash: previous.hash, ownerPersonID: identity.personID, members: members)
        let packet = try GroupRosterVerifier.sign(roster, deviceID: identity.deviceID, privateKey: identity.signingKey)
        let verified = try GroupRosterVerifier.verify(packet, anchor: anchor, previous: previous), key = SymmetricKey(size: .bits256)
        let envelopes = try members.flatMap(\.devices).map {
            try GroupHPKE.wrap(roomKey: key, for: $0.id, roster: verified, signerID: identity.deviceID, signingKey: identity.signingKey)
        }
        var names: [String: Data] = [:]
        for member in members {
            names[member.participantID] = try GroupNameCrypto.seal(member.role == .owner ? "自分" : "家族",
                slot: "member:" + member.participantID, key: key, roster: verified,
                signerID: identity.deviceID, signingKey: identity.signingKey)
        }
        let updated = try GroupAPIModel.CreateInput(operationID: old.operationID, packet: packet, envelopes: envelopes,
            encryptedName: GroupNameCrypto.seal("新しいまど", slot: "window", key: key, roster: verified,
                signerID: identity.deviceID, signingKey: identity.signingKey), encryptedMemberNames: names)
        creation = try JSONSerialization.jsonObject(with: GroupWire.encode(updated)) as? [String: Any]
        nameRevision = 0; nameProof = nil; originalName = nil
    }
    func configureHearts(_ mode: String) { heartMode = mode; paths = []; heartBodies = [] }
    func heartStats() -> ([String], [Data]) { (paths, heartBodies) }
    init(dropBillingOnce: Bool = false, refuseBillingOnce: Bool = false) { self.dropBillingOnce = dropBillingOnce; self.refuseBillingOnce = refuseBillingOnce }
    func billingStats() -> [Data] { billingBodies }
    func setDelivery(_ value: String) { delivery = value }
    func stats() -> (Int, [Data]) { (publicRegistrations, createBodies) }
    private var admissionInitialPacket: [String: Any]?
    private var invited: [String: Any]?
    private var invitePublicKey: String?
    private var inviteRevoked = false
    private var joinRow: [String: Any]?
    private var joinReceipts: [String: [String: Any]] = [:]
    private var registrations: [String: [String: Any]] = [:]
    private var corruptJoinProof = false
    func setCorruptJoinProof(_ value: Bool) { corruptJoinProof = value }
    private var dropJoin = true
    private var dropApproval = true
    private var approvalCalls = 0
    private var joinBodies: [Data] = []
    func admissionStats() -> (Int, [Data]) { (approvalCalls, joinBodies) }
    func invalidateInvitation() { inviteRevoked = true }

    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        let path = request.url!.path, body = request.httpBody ?? Data()
        paths.append(path)
        if path == "/v3/group-windows/list", listDelay > 0 { try await Task.sleep(nanoseconds: listDelay) }
        let object = body.isEmpty ? [:] : try JSONSerialization.jsonObject(with: body) as! [String: Any]
        func text(_ key: String) throws -> String {
            guard let value = object[key] as? String else { throw Failure.check("native wire key: " + key) }; return value
        }
        func reply(_ value: [String: Any], status: Int = 200) throws -> GroupHTTPReply {
            let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
            try check(data.count <= maximumBytes, "bounded response")
            return .init(status: status, data: data)
        }
        if path == "/v3/group-identities/challenges" {
            let id = UUID().uuidString.lowercased(), challenge = GroupWire.randomID(), expires = Int(Date().timeIntervalSince1970) + 300
            challenges[id] = (challenge, expires)
            return try reply(["challengeId": id, "challenge": challenge, "expiresAt": expires], status: 201)
        }
        if path == "/v3/group-identities" {
            let root = try GroupWire.bytes(text("personPublicKey"), count: 32), signing = try GroupWire.bytes(text("signingPublicKey"), count: 32)
            let hpke = try GroupWire.bytes(text("hpkePublicKey"), count: 32)
            guard let challenge = challenges[try text("challengeId")] else { throw Failure.check("registration challenge") }
            let transcript = try GroupCanonical.fields(["NW3.IDENTITY", "3", text("operationId"), text("challengeId"), challenge.0, String(challenge.1)].map(GroupCanonical.text) + [root, signing, hpke])
            try check(Curve25519.Signing.PublicKey(rawRepresentation: root).isValidSignature(GroupWire.bytes(text("personSignature"), count: 64), for: transcript), "root registration proof")
            try check(Curve25519.Signing.PublicKey(rawRepresentation: signing).isValidSignature(GroupWire.bytes(text("deviceSignature"), count: 64), for: transcript), "device registration proof")
            let deviceID = try GroupWire.base64(GroupCanonical.hash(GroupCanonical.fields([signing, hpke])))
            signingKeys[deviceID] = signing; registrations[deviceID] = object; publicRegistrations += 1
            return try reply(["personId": GroupWire.base64(GroupCanonical.hash(root)), "deviceId": deviceID, "state": "registered"], status: 201)
        }
        guard let device = request.value(forHTTPHeaderField: "Neko-Device-Id"), let signing = signingKeys[device],
              let timestamp = request.value(forHTTPHeaderField: "Neko-Timestamp"), let nonce = request.value(forHTTPHeaderField: "Neko-Nonce"),
              let signature = request.value(forHTTPHeaderField: "Neko-Signature") else { throw Failure.check("signed native HTTP") }
        let transcript = try GroupCanonical.fields(["NW3.REQUEST", "3", device, timestamp, nonce, request.httpMethod!, path].map(GroupCanonical.text) + [GroupCanonical.hash(body)])
        try check(Curve25519.Signing.PublicKey(rawRepresentation: signing).isValidSignature(GroupWire.bytes(signature, count: 64), for: transcript), "native request proof")
        try check(nonceSet.insert(device + ":" + nonce).inserted, "fresh native nonce")
        if path == GroupHostBillingSigner.path {
            let account = try text("billingAccountId")
            let billingNonce = request.value(forHTTPHeaderField: "Neko-Billing-Nonce")!
            let fields = ["NWB1.REQUEST", "1", account, SyntheticBillingSigner.keyID,
                request.value(forHTTPHeaderField: "Neko-Billing-Timestamp")!, billingNonce, "POST", path,
                GroupWire.base64(GroupCanonical.hash(body))]
            try check(request.value(forHTTPHeaderField: "Neko-Billing-Account-ID") == account && object["deviceId"] as? String == device,
                      "both identities bind the exact request")
            try check(SyntheticBillingSigner.privateKey.publicKey.isValidSignature(
                GroupWire.bytes(request.value(forHTTPHeaderField: "Neko-Billing-Signature")!, count: 64),
                for: GroupCanonical.fields(fields.map(GroupCanonical.text))), "independent billing proof")
            try check(billingNonces.insert(billingNonce).inserted, "fresh billing nonce")
            billingBodies.append(body)
            if dropBillingOnce { dropBillingOnce = false; throw GroupClientError.offline }
            // 12/27: the relay answers once that it cannot (busy, a limit), as a 5xx reads here.
            if refuseBillingOnce { refuseBillingOnce = false; throw GroupClientError.unavailable }
            return try reply(["operationId": try text("operationId"), "personId": try text("personId"), "state": "connected"])
        }
        if path == "/v3/group-windows/list" {
            if listMode.hasPrefix("multi") {
                let items = creationOrder.enumerated().reversed().map { index, id -> [String: Any] in
                    ["windowId": id, "createdAt": 100 + index]
                }
                return try reply(["items": items, "next": NSNull()])
            }
            if managementClosed { return try reply(["items": [], "next": NSNull()]) }
            if listMode == "denied" { return try reply(["error": ["code": "not_found"]], status: 404) }
            if listMode == "offline" { throw GroupClientError.offline }
            guard listMode != "absent", let creation, let packet = creation["packet"] as? [String: Any],
                  let roster = packet["roster"] as? [String: Any], let members = roster["members"] as? [[String: Any]],
                  let owner = members.first(where: { $0["role"] as? String == "owner" }) else { return try reply(["items": [], "next": NSNull()]) }
            var item: [String: Any] = ["windowId": roster["windowId"]!, "revision": roster["revision"]!, "keyEpoch": roster["keyEpoch"]!,
                "rotationRequired": listMode.hasPrefix("rotation"), "encryptedName": creation["encryptedName"]!,
                "myParticipantId": owner["participantId"]!, "myRole": "owner"]
            if delivery != "legacy" {
                item["deliveryStatus"] = delivery == "active" ? "active" : "paused"
                item["deliveryReason"] = delivery == "active" ? "owner_plus" : "owner_plus_required"
                item["ownerParticipantId"] = delivery == "wrong-owner" ? "unrelated" : owner["participantId"]!
            }
            switch listMode {
            case "legacy": item = ["windowId": roster["windowId"]!]
            case "missing-version": item.removeValue(forKey: "revision")
            case "role": item["myRole"] = "member"
            case "participant": item["myParticipantId"] = "unrelated"
            case "name": item["encryptedName"] = GroupWire.base64(Data(repeating: 1, count: 32))
            case "epoch": item["keyEpoch"] = 0
            case "ahead": item["revision"] = 999
            case "partial-policy": item.removeValue(forKey: "deliveryReason")
            default: break
            }
            return try reply(["items": listMode == "duplicate" ? [item, item] : [item], "next": NSNull()])
        }
        if path == "/v3/group-windows" {
            createBodies.append(body)
            if listMode.hasPrefix("multi") {
                let input = try GroupWire.decode(GroupAPIModel.CreateInput.self, body)
                let id = input.packet.roster.windowID
                if listCreations[id] == nil { creationOrder.append(id) }
                listCreations[id] = object
                creation = object
            } else if creation == nil { creation = object }
            if !dropped { dropped = true; throw GroupClientError.offline }
            let packet = creation!["packet"] as! [String: Any], roster = packet["roster"] as! [String: Any]
            return try reply(["operationId": try text("operationId"), "windowId": roster["windowId"]!, "revision": 1, "keyEpoch": 1], status: 201)
        }
        let requestedRoom = path.split(separator: "/").dropFirst(2).first.map(String.init)
        let roomCreation = requestedRoom.flatMap { listCreations[$0] } ?? self.creation
        if requestedRoom == creationOrder.last, path.hasSuffix("/members/list") {
            if listMode == "multi-unreadable" { return try reply(["items": ["invalid member"]]) }
            if listMode == "multi-offline" { throw GroupClientError.offline }
        }
        guard let creation = roomCreation, let packet = creation["packet"] as? [String: Any], let r = packet["roster"] as? [String: Any],
              let windowID = r["windowId"] as? String, let members = r["members"] as? [[String: Any]], let owner = members.first else { throw Failure.check("echo created window") }
        let root = "/v3/group-windows/" + windowID
        if path == root + "/recovery/pending" {
            let packetValue = try GroupWire.decode(SignedGroupRoster.self, JSONSerialization.data(withJSONObject: packet))
            return try reply(["roster":packet,"rosterHash":GroupWire.base64(GroupCanonical.hash(packetValue.roster.canonicalBytes())),
                "items":[],"participationProofs":creation["participationProofs"] ?? []])
        }
        if path == root + "/invitations" {
            if invited == nil {
                invited = ["operationId": try text("operationId"), "invitationId": GroupWire.randomID(), "expiresAt": Int(Date().timeIntervalSince1970) + 86400, "revision": r["revision"]!]
                invitePublicKey = try text("proofPublicKey")
            }
            return try reply(invited!)
        }
        if path == root + "/invitations/status", let invited {
            return try reply(["invitationId": invited["invitationId"]!, "proofPublicKey": invitePublicKey!, "expiresAt": invited["expiresAt"]!, "revokedAt": inviteRevoked ? 1 : NSNull(), "serverNow": Int(Date().timeIntervalSince1970)])
        }
        if path == root + "/invitation-challenges" {
            let id = UUID().uuidString.lowercased(), value = GroupWire.base64(Data((0..<32).map(UInt8.init))), expires = Int(Date().timeIntervalSince1970) + 300
            challenges[id] = (value, expires)
            return try reply(["challengeId": id, "challenge": value, "expiresAt": expires, "ownerPersonId": owner["personId"]!,
                "ownerIdentityPublicKey": owner["identityPublicKey"]!, "ownerDevices": owner["devices"]!])
        }
        if path == root + "/join-requests", let invited {
            joinBodies.append(body)
            if let receipt = joinReceipts[try text("operationId")] { return try reply(receipt) }
            let id = GroupWire.randomID(), registration = registrations[device]!, challenge = challenges[try text("challengeId")]!
            let proof: [String: Any] = ["operationId": try text("operationId"), "challengeId": try text("challengeId"), "challenge": challenge.0,
                "challengeExpiresAt": challenge.1, "inviteProof": object["inviteProof"]!, "deviceSignature": object["deviceSignature"]!]
            joinRow = ["id": id, "invitationId": invited["invitationId"]!, "personId": try text("personId"), "candidateDeviceId": device,
                "state": "pending", "expiresAt": invited["expiresAt"]!, "encryptedDisplayName": object["encryptedDisplayName"]!,
                "personAuthorization": object["personAuthorization"]!, "signingPublicKey": registration["signingPublicKey"]!,
                "hpkePublicKey": registration["hpkePublicKey"]!, "identityPublicKey": registration["personPublicKey"]!, "admissionProof": proof]
            let receipt: [String: Any] = ["operationId": try text("operationId"), "requestId": id, "windowId": windowID, "invitationId": invited["invitationId"]!,
                "personId": object["personId"]!, "candidateDeviceId": device, "state": "pending", "expiresAt": invited["expiresAt"]!]
            joinReceipts[try text("operationId")] = receipt
            if dropJoin { dropJoin = false; throw GroupClientError.offline }
            return try reply(receipt)
        }
        if path == root + "/join-status", let joinRow {
            return try reply(["requestId": joinRow["id"]!, "windowId": windowID, "invitationId": joinRow["invitationId"]!,
                "personId": joinRow["personId"]!, "candidateDeviceId": joinRow["candidateDeviceId"]!, "state": joinRow["state"]!,
                "expiresAt": joinRow["expiresAt"]!, "resultRevision": joinRow["resultRevision"] ?? NSNull()])
        }
        if path == root + "/join-requests/list" {
            var shown = joinRow
            if corruptJoinProof, var proof = shown?["admissionProof"] as? [String: Any] {
                proof["inviteProof"] = GroupWire.base64(Data(repeating: 0, count: 64)); shown?["admissionProof"] = proof
            }
            return try reply(["items": shown.map { ($0["state"] as? String) == "pending" ? [$0] : [] } ?? [], "next": NSNull()])
        }
        if path.hasSuffix("/approve"), let joined = joinRow {
            approvalCalls += 1
            let transition = try GroupWire.decode(GroupAPIModel.Transition.self, body)
            try check(transition.expectedRevision == (r["revision"] as! Int), "automatic admission CAS")
            let anchor = GroupTrustAnchor(windowID: windowID, ownerPersonID: transition.packet.roster.ownerPersonID,
                ownerIdentityPublicKey: try GroupWire.bytes(owner["identityPublicKey"] as! String, count: 32))
            let old = try GroupWire.decode(GroupAPIModel.CreateInput.self, JSONSerialization.data(withJSONObject: creation))
            let previous = try GroupRosterVerifier.restoreLocalCheckpoint(old.packet, anchor: anchor, pinnedRevision: old.packet.roster.revision,
                pinnedHash: GroupCanonical.hash(old.packet.roster.canonicalBytes()))
            _ = try GroupRosterVerifier.verify(transition.packet, anchor: anchor, previous: previous)
            admissionInitialPacket = packet
            self.creation = object
            joinRow?["state"] = "approved"; joinRow?["resultRevision"] = transition.packet.roster.revision
            if dropApproval { dropApproval = false; throw GroupClientError.offline }
            return try reply(["operationId": try text("operationId"), "windowId": windowID, "revision": transition.packet.roster.revision,
                "keyEpoch": transition.packet.roster.keyEpoch, "requestState": "approved", "participantId": joined["personId"]!])
        }
        if path == root + "/name" || path == root + "/close" {
            let kind = path.hasSuffix("/name") ? "name" : "close"
            managementBodies[kind, default: []].append(body)
            if !managementEnabled { return try reply(["error": ["code": "group_management_disabled"]], status: 503) }
            let operationID = try text("operationId")
            if let prior = managementReplies[operationID] {
                try check(prior.0 == body, "management retry preserves exact original bytes")
                return try reply(prior.1)
            }
            if managementClosed { return try reply(["error": ["code": "not_member"]], status: 404) }
            let signed = try GroupWire.decode(GroupAPIModel.CreateInput.self, JSONSerialization.data(withJSONObject: creation))
            let roster = signed.packet.roster, hash = try GroupCanonical.hash(roster.canonicalBytes())
            try check(object["expectedRevision"] as? Int == roster.revision && object["keyEpoch"] as? Int == roster.keyEpoch,
                      "management uses current roster and epoch")
            var receipt: [String: Any] = ["operationId": operationID, "windowId": windowID,
                "revision": roster.revision, "keyEpoch": roster.keyEpoch]
            var fields = ["NW3.WINDOW-" + (kind == "name" ? "NAME" : "CLOSE"), windowID,
                String(roster.revision), String(roster.keyEpoch)].map(GroupCanonical.text) + [hash]
            if kind == "name" {
                if object["expectedNameRevision"] as? Int != nameRevision {
                    return try reply(["error": ["code": "stale_name_revision"]], status: 409)
                }
                let cipher = try GroupWire.bytes(text("encryptedName"))
                fields += [GroupCanonical.text(String(nameRevision + 1)), GroupCanonical.text(operationID), GroupCanonical.hash(cipher)]
            } else { fields += [GroupCanonical.text(operationID)] }
            try check(Curve25519.Signing.PublicKey(rawRepresentation: signing).isValidSignature(
                GroupWire.bytes(text("ownerSignature"), count: 64), for: GroupCanonical.fields(fields)), "management owner signature")
            if kind == "name" {
                if originalName == nil { originalName = creation["encryptedName"] }
                nameRevision += 1
                nameProof = ["nameRevision": nameRevision, "signerDeviceId": device,
                    "operationId": operationID, "signature": try text("ownerSignature")]
                self.creation?["encryptedName"] = try text("encryptedName")
                receipt["nameRevision"] = nameRevision
                if failRefreshAfterRename { failRefreshAfterRename = false; nameResponseMode = "missing" }
            } else { managementClosed = true; receipt["state"] = "closed" }
            managementReplies[operationID] = (body, receipt)
            if managementDrops.remove(kind) != nil { throw GroupClientError.offline }
            if corruptManagementReceipt { corruptManagementReceipt = false; receipt["windowId"] = "other-window" }
            return try reply(receipt)
        }
        if managementClosed { return try reply(["error": ["code": "not_member"]], status: 404) }
        let photoPath = root + "/moments/" + photoID
        func photo() throws -> [String: Any] {
            let signed = try GroupWire.decode(GroupAPIModel.CreateInput.self, JSONSerialization.data(withJSONObject: creation))
            return ["id": photoID, "clientMomentId": clientPhotoID, "senderParticipantId": owner["participantId"]!,
                "senderDeviceId": device, "keyEpoch": 1, "rosterRevision": 1,
                "rosterHash": GroupWire.base64(try GroupCanonical.hash(signed.packet.roster.canonicalBytes())),
                "ciphertextSize": 48, "ciphertextSHA256": GroupWire.base64(Data(repeating: 1, count: 32)),
                "senderSignature": GroupWire.base64(Data(repeating: 1, count: 64)), "createdAt": 1, "accessExpiresAt": 2,
                "kind": "photo", "hearts": heartRows]
        }
        if path == photoPath + "/hearts" {
            heartBodies.append(body)
            if heartMode == "denied" { return try reply(["error": ["code": "not_found"]], status: 404) }
            if heartMode == "stale-always" || (heartMode == "stale-once" && heartBodies.count == 1) {
                return try reply(["error": ["code": "stale_epoch"]], status: 409)
            }
            if heartMode == "offline" { throw GroupClientError.offline }
            let signed = try GroupWire.decode(GroupAPIModel.CreateInput.self, JSONSerialization.data(withJSONObject: creation))
            let hash = try GroupCanonical.hash(signed.packet.roster.canonicalBytes())
            let fields = ["NW3.HEART", windowID, photoID, owner["participantId"] as! String, device,
                          object["active"] as! Bool ? "1" : "0", try text("operationId"), "1"]
            try check(Curve25519.Signing.PublicKey(rawRepresentation: signing).isValidSignature(
                GroupWire.bytes(text("reactorSignature"), count: 64),
                for: GroupCanonical.fields(fields.map(GroupCanonical.text) + [hash])), "heart proof")
            heartRows = [["reactorParticipantId": owner["participantId"]!, "reactorDeviceId": device,
                "active": object["active"]!, "updatedAt": 1, "keyEpoch": 1, "rosterRevision": 1,
                "rosterHash": GroupWire.base64(hash), "operationId": try text("operationId"),
                "reactorSignature": try text("reactorSignature")]]
            var result: [String: Any] = ["operationId": try text("operationId"), "momentId": photoID]
            if heartMode != "legacy" {
                var inline = try photo()
                if heartMode == "invalid-signature" {
                    var bad = heartRows[0]; bad["reactorSignature"] = GroupWire.base64(Data(repeating: 0, count: 64))
                    inline["hearts"] = [bad]
                }
                result["moment"] = inline
            }
            return try reply(result)
        }
        if path == photoPath { return try reply(["moment": photo()]) }
        if path == root {
            let signed = try GroupWire.decode(GroupAPIModel.CreateInput.self, JSONSerialization.data(withJSONObject: creation))
            let hash = try GroupCanonical.hash(signed.packet.roster.canonicalBytes())
            var metadata: [String: Any] = ["windowId": windowID, "revision": r["revision"]!, "keyEpoch": r["keyEpoch"]!, "rotationRequired": listMode.hasPrefix("rotation"),
                                          "encryptedName": creation["encryptedName"]!, "nameKeyEpoch": r["keyEpoch"]!, "nameRosterRevision": r["revision"]!]
            if managementEnabled {
                metadata["nameRevision"] = nameRevision; metadata["nameProof"] = nameProof as Any? ?? NSNull()
                if nameResponseMode == "rollback", let originalName {
                    metadata["encryptedName"] = originalName; metadata["nameRevision"] = 0; metadata["nameProof"] = NSNull()
                }
                if nameResponseMode == "missing" { metadata["nameProof"] = NSNull() }
                if nameResponseMode == "forged", var proof = nameProof {
                    proof["signature"] = GroupWire.base64(Data(repeating: 0, count: 64)); metadata["nameProof"] = proof
                }
            }
            if delivery != "legacy" {
                metadata["deliveryStatus"] = delivery == "active" ? "active" : "paused"
                metadata["deliveryReason"] = delivery == "active" ? "owner_plus" : "owner_plus_required"
                metadata["ownerParticipantId"] = delivery == "wrong-owner" ? "unrelated" : owner["participantId"]!
            }
            return try reply(["window": metadata,
                              "roster": packet, "rosterHash": GroupWire.base64(hash)])
        }
        if path == root + "/rosters/list" {
            let after = object["afterRevision"] as? Int ?? 0
            let history = after == 0 ? admissionInitialPacket.map { [$0, packet] } ?? [packet] : [packet]
            return try reply(["items": history, "nextRevision": NSNull(), "revision": r["revision"]!])
        }
        if path == root + "/keys/" + String(r["keyEpoch"] as! Int) {
            let envelopes = creation["envelopes"] as! [[String: Any]]
            return try reply(["roster": packet, "envelopeForThisDevice": envelopes.first(where: { $0["deviceId"] as? String == device })!])
        }
        if path == root + "/rotate" {
            let input = try GroupWire.decode(GroupAPIModel.Transition.self, body)
            let kept = Set(input.packet.roster.members.map(\.participantID))
            try check(input.kind == "rotate" && kept == [owner["participantId"] as! String]
                && Set(input.encryptedMemberNames.keys) == kept, "renewal drops the departed member and carries only active names")
            rotationBodies.append(body)
            self.creation = try JSONSerialization.jsonObject(with: GroupWire.encode(GroupAPIModel.CreateInput(operationID: input.operationID,
                packet: input.packet, envelopes: input.envelopes, encryptedName: input.encryptedName,
                encryptedMemberNames: input.encryptedMemberNames))) as? [String: Any]
            nameRevision = 0; nameProof = nil; originalName = nil; listMode = "normal"
            return try reply(["operationId": input.operationID, "windowId": windowID,
                              "revision": input.packet.roster.revision, "keyEpoch": input.packet.roster.keyEpoch])
        }
        if path == root + "/members/list" {
            let names = creation["encryptedMemberNames"] as! [String: Any]
            let rows = members.map { member -> [String: Any] in
                let participant = member["participantId"] as! String, guest = member["role"] as? String == "member"
                // 11/24h: "rotation-erased" is a member who left and then erased
                // their data (empty name, still in the signed roster until the
                // key is renewed); "active-erased" is the same empty name on an
                // active member, which must still be rejected.
                let erased = guest && (listMode == "rotation-erased" || listMode == "active-erased")
                return ["id": participant, "personId": member["personId"]!, "role": member["role"]!,
                    "state": listMode.hasPrefix("rotation") && guest ? "left" : "active",
                    "joinedRevision": 1, "encryptedDisplayName": erased ? "" : names[participant]!]
            }
            return try reply(["items": rows, "next": NSNull(), "revision": r["revision"]!])
        }
        throw Failure.check("unexpected native route")
    }
}

private struct HTTPVector: Decodable {
    struct Request: Decodable { let path: String; let method: String; let timestamp: String; let nonce: Data; let bodyUTF8: String; let canonicalBytes: Data; let signature: Data }
    let personID: String; let deviceID: String; let personPublicKey: Data; let signingPublicKey: Data; let hpkePublicKey: Data; let request: Request
}
private struct RosterVector: Decodable { let packet: SignedGroupRoster; let anchor: GroupTrustAnchor; let canonicalSHA256: Data }

@main
private struct GroupAdapterChecks {
    static func admissionLifecycle() async throws {
        var stage = "create window"
        do {
        let endpoint = URL(string: "https://group.invalid")!, relay = EchoTransport(), ownerSecrets = MemorySecrets(), guestSecrets = MemorySecrets()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("admission-" + UUID().uuidString)
        let owner = try ProductionGroupWindowClient(endpoint: endpoint, secrets: ownerSecrets, transport: relay, outboxDirectory: base.appendingPathComponent("owner"), billingSigner: SyntheticBillingSigner())
        let op = UUID()
        do { _ = try await owner.createWindow(name: "実家", operationID: op) } catch GroupClientError.offline { }
        let room = try await owner.createWindow(name: "実家", operationID: op)
        stage = "create invitation"
        let invite = try await owner.createInvitation(windowID: room.id, operation: GroupOperation(expectedRevision: room.revision))
        stage = "reuse invitation"
        let again = try await owner.reusableInvitation(windowID: room.id)
        try check(again?.shareText == invite.shareText && again?.expiresAt == invite.expiresAt, "same link, unchanged expiry after reopening")
        let parsed = GroupInvitationLink(url: URL(string: invite.shareText)!)!
        try check(parsed.context?.windowName == "実家", "name available before joining")
        stage = "stage guest invitation"
        var guest = try ProductionGroupWindowClient(endpoint: endpoint, secrets: guestSecrets, transport: relay, outboxDirectory: base.appendingPathComponent("guest"))
        _ = try await guest.stageInvitation(url: parsed.url!)
        stage = "first join request"
        do { _ = try await guest.apply(invitationID: invite.id, displayName: "家族", operationID: UUID()); throw Failure.check("lost join response expected") }
        catch GroupClientError.offline { }
        stage = "restart join request"
        guest = try ProductionGroupWindowClient(endpoint: endpoint, secrets: guestSecrets, transport: relay, outboxDirectory: base.appendingPathComponent("guest"))
        let joined = try await guest.apply(invitationID: invite.id, displayName: "家族", operationID: UUID())
        let resumed = try await guest.resumableJoin(invitationID: invite.id)
        let stats = await relay.admissionStats()
        try check(joined.id == resumed?.id && stats.1.count == 2 && stats.1[0] == stats.1[1], "relaunch and a new UI operation reuse the exact original application")
        stage = "verify owner admission proof"
        _ = try await owner.pendingRequests(windowID: room.id)
        let rowData = try ownerSecrets.read("candidate:\(room.id):\(joined.id)")!
        var row = try GroupWire.decode(GroupAPIModel.PendingJoin.self, rowData)
        let capability = try GroupInvitationCapability(url: parsed.url!)
        try GroupAdmissionProofVerifier.verify(row, capability: capability, windowID: room.id)
        row.admissionProof = nil
        try rejects("legacy unsigned server assertion cannot auto-admit") { try GroupAdmissionProofVerifier.verify(row, capability: capability, windowID: room.id) }
        row = try GroupWire.decode(GroupAPIModel.PendingJoin.self, rowData); row.admissionPaused = true
        try rejects("operator pause cannot auto-admit") { try GroupAdmissionProofVerifier.verify(row, capability: capability, windowID: room.id) }
        row.admissionPaused = false
        let wrong = GroupInvitationCapability(windowID: room.id, invitationID: invite.id, privateKey: Curve25519.Signing.PrivateKey().rawRepresentation,
            ownerRoot: capability.ownerRoot, expiresAt: capability.expiresAt)
        try rejects("relay cannot replace invitation proof key") { try GroupAdmissionProofVerifier.verify(row, capability: wrong, windowID: room.id) }
        var altered = try JSONSerialization.jsonObject(with: rowData) as! [String: Any]
        altered["encryptedDisplayName"] = GroupWire.base64(Data(repeating: 1, count: 32))
        let forged = try GroupWire.decode(GroupAPIModel.PendingJoin.self, JSONSerialization.data(withJSONObject: altered))
        try rejects("invitation signature binds applicant encrypted name") { try GroupAdmissionProofVerifier.verify(forged, capability: capability, windowID: room.id) }
        stage = "changed proof between preflight and final admission"
        await relay.setCorruptJoinProof(true)
        do {
            _ = try await owner.approve(requestID: joined.id, windowID: room.id, operation: GroupOperation(expectedRevision: room.revision))
            throw Failure.check("fresh candidate proof was not rechecked")
        } catch GroupProtocolError.invalidSignature { }
        try check(await relay.admissionStats().0 == 0, "changed proof never reaches the approval endpoint")
        await relay.setCorruptJoinProof(false)
        stage = "pause owner admission"
        await relay.setDelivery("paused")
        _ = try await owner.reconcileAdmissions()
        try check(await relay.admissionStats().0 == 0, "paused owner never auto-admits")
        stage = "automatic admission and lost approval response"
        await relay.setDelivery("active")
        _ = try await owner.reconcileAdmissions() // response loss after server accepted the roster
        let results = try await owner.reconcileAdmissions()
        try check(results.contains { $0.id == joined.id && !$0.joinedLocally }, "lost approval response recovers who joined")
        try check(await relay.admissionStats().0 == 1, "no duplicate approval after lost response")
        stage = "guest roster and key prefetch"
        let ready = try await guest.joinStatus(requestID: joined.id)
        let loaded = try await guest.window(id: room.id)
        try check(ready.state == .approved && loaded.memberCount == 2, "approved status is published after verified roster and key prefetch")
        stage = "revoked invitation"
        await relay.invalidateInvitation()
        try check(try await owner.reusableInvitation(windowID: room.id) == nil, "revoked link cannot be re-shared")
        } catch { throw Failure.check("Admission lifecycle \(stage): \(error)") }
    }
    static func main() async throws {
        let recent = Date(timeIntervalSince1970: 20), older = Date(timeIntervalSince1970: 10)
        try check(GroupWindowListOrder.precedes(id: "z", received: recent, created: 9,
            otherID: "a", otherReceived: older, otherCreated: 1), "newest received first")
        try check(GroupWindowListOrder.precedes(id: "z", received: older, created: 9,
            otherID: "a", otherReceived: nil, otherCreated: 1), "received before empty")
        try check(GroupWindowListOrder.precedes(id: "z", received: nil, created: 1,
            otherID: "a", otherReceived: nil, otherCreated: 9), "empty windows creation order")
        try check(GroupWindowListOrder.precedes(id: "a", received: recent, created: 1,
            otherID: "z", otherReceived: recent, otherCreated: 1), "stable tie")

        let receiptOperation = UUID()
        let receipt = GroupPhotoCommitReceipt(operationID: receiptOperation.uuidString.lowercased(), momentID: "photo", windowID: "window",
            revision: 3, keyEpoch: 2, state: "committed", senderParticipantID: "person", senderDeviceID: "device", createdAt: 1)
        try receipt.validate(operationID: receiptOperation, windowID: "window", photoID: "photo", participantID: "person", deviceID: "device", revision: 3, epoch: 2)
        try rejects("commit receipt from another photo") {
            try receipt.validate(operationID: receiptOperation, windowID: "window", photoID: "other", participantID: "person", deviceID: "device", revision: 3, epoch: 2)
        }
        try rejects("commit receipt from another sender") {
            try receipt.validate(operationID: receiptOperation, windowID: "window", photoID: "photo", participantID: "other", deviceID: "device", revision: 3, epoch: 2)
        }
        // 11/20: a value only a newer relay sends is `unknown` (it allows nothing),
        // never a failed list; the owner binding is still checked.
        try check(try JSONDecoder().decode([GroupDeliveryStatus].self, from: Data(#"["active","sleeping"]"#.utf8)) == [.active, .unknown],
                  "unknown delivery status decodes as unknown")
        try check(try JSONDecoder().decode([GroupDeliveryReason].self, from: Data(#"["owner_plus","owner_gift"]"#.utf8)) == [.ownerPlus, .unknown],
                  "unknown delivery reason decodes as unknown")
        try check(try JSONDecoder().decode([GroupMemberState].self, from: Data(#"["active","suspended"]"#.utf8)) == [.active, .unknown],
                  "unknown member state decodes as unknown")
        try check(try JSONDecoder().decode([GroupRole].self, from: Data(#"["owner","moderator"]"#.utf8)) == [.owner, .unknown],
                  "unknown role decodes as unknown")
        let isOwner: (String) -> Bool = { $0 == "owner" }
        let knownPolicy = try ProductionGroupWindowClient.deliveryPolicy(status: .paused, reason: .ownerPlusRequired, owner: "owner", isOwner: isOwner)
        try check(knownPolicy.0 == .paused && knownPolicy.1 == .ownerPlusRequired && knownPolicy.2 == "owner", "known policy passes unchanged")
        let newer = try ProductionGroupWindowClient.deliveryPolicy(status: .unknown, reason: .ownerPlus, owner: "owner", isOwner: isOwner)
        try check(newer.0 == .unknown && newer.1 == .unknown && newer.2 == "owner", "a newer value is kept as unknown")
        var unknownWindow = GroupWindow(id: "w", name: "n", revision: 1, keyEpoch: 1, myParticipantID: "p", myRole: .member,
                                        state: .active, members: [], deliveryStatus: newer.0, deliveryReason: newer.1)
        try check(unknownWindow.hasUnknownDelivery, "an unknown delivery waits for sending")
        unknownWindow.deliveryStatus = .active; unknownWindow.deliveryReason = .ownerPlus
        try check(!unknownWindow.hasUnknownDelivery, "a known delivery does not")
        try rejects("an unknown value still names a verified owner") {
            _ = try ProductionGroupWindowClient.deliveryPolicy(status: .unknown, reason: .unknown, owner: "stranger", isOwner: isOwner)
        }
        try rejects("mixed known values stay invalid") {
            _ = try ProductionGroupWindowClient.deliveryPolicy(status: .active, reason: .ownerPlusRequired, owner: "owner", isOwner: isOwner)
        }
        // 12/26: a first window made without Plus, before its first photo.
        try check(ProductionGroupWindowClient.firstPhotoAvailable(status: .paused, field: "available") == true, "the relay's word on a paused window")
        try check(ProductionGroupWindowClient.firstPhotoAvailable(status: .active, field: "available") == nil, "never on an open window")
        try check(ProductionGroupWindowClient.firstPhotoAvailable(status: .paused, field: "used") == nil
                  && ProductionGroupWindowClient.firstPhotoAvailable(status: .paused, field: nil) == nil, "any other value is as if absent")
        func firstWindow(me: String, people: [String], available: Bool?) -> GroupWindow {
            let members = people.enumerated().map { index, id in
                GroupMember(id: id, personID: id, displayName: id, role: index == 0 ? .owner : .member, state: .active, devices: [])
            }
            return GroupWindow(id: "w", name: "n", revision: 1, keyEpoch: 1, myParticipantID: me, myRole: me == people[0] ? .owner : .member,
                               state: .active, members: members, deliveryStatus: .paused, deliveryReason: .ownerPlusRequired,
                               ownerParticipantID: people[0], firstPhotoAvailable: available)
        }
        let alone = firstWindow(me: "o", people: ["o"], available: true)
        try check(alone.awaitsFirstPhoto && !alone.isDeliveryStopped && !alone.deliveryOpenToMe, "alone: invites, does not deliver yet")
        try check(firstWindow(me: "o", people: ["o", "f"], available: true).deliveryOpenToMe, "the first photo once someone joined")
        try check(firstWindow(me: "f", people: ["o", "f"], available: true).deliveryOpenToMe, "an invited person may deliver it too (12/28)")
        let usedUp = firstWindow(me: "o", people: ["o", "f"], available: nil)
        try check(usedUp.isDeliveryStopped && !usedUp.awaitsFirstPhoto && !usedUp.deliveryOpenToMe, "after the first photo it is a stopped window")
        try check(try JSONDecoder().decode(GroupWindow.self, from: JSONEncoder().encode(usedUp)) == usedUp,
                  "a window saved without the field reads back")
        try check(try JSONDecoder().decode(GroupWindow.self, from: JSONEncoder().encode(alone)).awaitsFirstPhoto, "the state is kept with the window")
        // 11/20: only one window's own failure skips that window; a lost connection fails the list.
        try check(ProductionGroupWindowClient.concernsOneWindow(GroupClientError.invalidResponse)
                  && ProductionGroupWindowClient.concernsOneWindow(GroupProtocolError.invalidSignature)
                  && ProductionGroupWindowClient.concernsOneWindow(GroupClientError.notMember), "per-window failures")
        try check(!ProductionGroupWindowClient.concernsOneWindow(GroupClientError.offline)
                  && !ProductionGroupWindowClient.concernsOneWindow(GroupClientError.unavailable)
                  && !ProductionGroupWindowClient.concernsOneWindow(GroupClientError.authenticationRequired)
                  && !ProductionGroupWindowClient.concernsOneWindow(CancellationError()), "list-wide failures")
        // 11/20: the relay's codes for an ended reservation and an expired delivery.
        for (code, expected) in [("reservation_expired", GroupClientError.reservationExpired), ("delivery_expired", .deliveryExpired)] {
            do { _ = try GroupHTTPRequest.check(.init(status: 410, data: Data(#"{"error":{"code":"\#(code)"}}"#.utf8))) }
            catch let error as GroupClientError { try check(error == expected, code + " maps to its own case"); continue }
            throw Failure.check(code + " was not refused")
        }
        // 11/20: a refused request whose reply shows a clock over 5 minutes off.
        try check(GroupClockSkew.date("Fri, 20 Nov 2026 03:04:05 GMT") != nil, "HTTP Date parses")
        GroupClockSkew.note(.init(status: 401, data: Data(), serverDate: Date().addingTimeInterval(900)))
        try check(GroupClockSkew.isLikely, "a 401 with a 15-minute skew is noticed")
        GroupClockSkew.note(.init(status: 200, data: Data(), serverDate: Date()))
        try check(!GroupClockSkew.isLikely, "a reply with the right time clears it")
        GroupClockSkew.note(.init(status: 401, data: Data(), serverDate: Date().addingTimeInterval(60)))
        try check(!GroupClockSkew.isLikely, "a 401 within the relay's 5 minutes is not a clock problem")
        // The relay's own answer (#1120): stale_request with reason clock_skew.
        do { _ = try GroupHTTPRequest.check(.init(status: 401, data: Data(#"{"error":{"code":"stale_request","message":"m","reason":"clock_skew","serverNow":1}}"#.utf8))) }
        catch GroupClientError.authenticationRequired { }
        try check(GroupClockSkew.isLikely, "the relay's clock_skew answer is noticed")
        GroupClockSkew.note(.init(status: 200, data: Data(), serverDate: Date()))
        do { _ = try GroupHTTPRequest.check(.init(status: 401, data: Data(#"{"error":{"code":"invalid_authentication","message":"m"}}"#.utf8))) }
        catch GroupClientError.authenticationRequired { }
        try check(!GroupClockSkew.isLikely, "an older relay's plain 401 stays as today")
        try await admissionLifecycle()
        let paths = CommandLine.arguments
        guard paths.count == 3 else { throw Failure.check("two public vectors required") }
        let http = try GroupWire.decode(HTTPVector.self, Data(contentsOf: URL(fileURLWithPath: paths[1])))
        let identity = GroupDeviceIdentity(personPrivateKey: Data((0..<32).map(UInt8.init)), personPublicKey: http.personPublicKey,
            signingPrivateKey: Data((32..<64).map(UInt8.init)), agreementPrivateKey: Data((64..<96).map(UInt8.init)), windowCertificates: [:], registered: true)
        try check(identity.personID == http.personID && identity.deviceID == http.deviceID, "cross-language identity hashes")
        let request = try GroupHTTPRequest.make(endpoint: URL(string: "https://group.invalid")!, path: http.request.path,
            body: Data(http.request.bodyUTF8.utf8), identity: identity, now: Date(timeIntervalSince1970: TimeInterval(http.request.timestamp)!), nonce: http.request.nonce)
        let canonical = try GroupCanonical.fields(["NW3.REQUEST", "3", request.value(forHTTPHeaderField: "Neko-Device-Id")!,
            request.value(forHTTPHeaderField: "Neko-Timestamp")!, request.value(forHTTPHeaderField: "Neko-Nonce")!,
            request.httpMethod!, request.url!.path].map(GroupCanonical.text) + [GroupCanonical.hash(request.httpBody!)])
        try check(canonical == http.request.canonicalBytes, "exact shared HTTP canonical bytes")
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: http.signingPublicKey)
        let nativeSignature = try GroupWire.bytes(request.value(forHTTPHeaderField: "Neko-Signature")!, count: 64)
        // CryptoKit randomizes valid Ed25519 signatures (Apple's documented
        // side-channel protection). Exact SIGNATURE equality is not a contract.
        // Worker canonical bytes and signature verification are authoritative.
        try check(publicKey.isValidSignature(http.request.signature, for: canonical), "Worker vector verified by CryptoKit")
        try check(publicKey.isValidSignature(nativeSignature, for: canonical), "native signature over Worker bytes")
        try check(!publicKey.isValidSignature(nativeSignature, for: canonical + Data([0])), "altered request rejected")
        print("GROUP_HTTP_SIGNATURE=" + GroupWire.base64(nativeSignature))
        try check(try GroupWire.encode(GroupAPIModel.ListInput(after: nil)) == Data(http.request.bodyUTF8.utf8), "explicit null and stable JSON bytes")
        try rejects("HTTP target rejected") { _ = try GroupHTTPRequest.make(endpoint: URL(string: "http://group.invalid")!, path: http.request.path, body: nil, identity: identity) }
        try rejects("redirect response rejected") { _ = try GroupHTTPRequest.check(.init(status: 302, data: Data("{}".utf8))) }
        try rejects("noncanonical binary rejected") { _ = try GroupWire.bytes("AA==") }
        for (code, expected) in [("owner_plus_required", GroupSubscriptionError.ownerPlusRequired), ("window_paused", .windowPaused),
                                 ("first_photo_needs_member", .firstPhotoNeedsMember)] {
            do { _ = try GroupHTTPRequest.check(.init(status: 403, data: Data("{\"error\":{\"code\":\"\(code)\"}}".utf8))); throw Failure.check("subscription error preserved") }
            catch let error as GroupSubscriptionError { try check(error == expected, "typed subscription refusal") }
        }
        do {
            _ = try GroupHTTPRequest.check(.init(status: 503, data: Data("{\"error\":{\"code\":\"invitation_paused\"}}".utf8)))
            throw Failure.check("invitation pause must not be treated as success")
        } catch let error as GroupClientError {
            try check(error == .invitationPaused, "operator invitation pause remains distinct from network and report errors")
        }
        let oldJoinJSON = Data("{\"id\":\"request\",\"invitationId\":\"invite\",\"personId\":\"person\",\"candidateDeviceId\":\"device\",\"displayName\":\"家族\",\"verificationPhrase\":\"phrase\",\"expiresAt\":1000,\"state\":\"pending\"}".utf8)
        var storedJoin = try GroupWire.decode(GroupJoinRequest.self, oldJoinJSON)
        try check(storedJoin.state == .pending && storedJoin.admissionPaused == nil, "existing saved join survives missing pause field")
        storedJoin.admissionPaused = true
        let restoredJoin = try GroupWire.decode(GroupJoinRequest.self, GroupWire.encode(storedJoin))
        try check(restoredJoin == storedJoin, "pending admission pause survives local save and reload")
        let pausedJoinJSON = Data("{\"requestId\":\"request\",\"windowId\":\"window\",\"invitationId\":\"invite\",\"personId\":\"person\",\"candidateDeviceId\":\"device\",\"state\":\"pending\",\"expiresAt\":1000,\"admissionPaused\":true}".utf8)
        let pausedJoin = try GroupWire.decode(GroupAPIModel.JoinReply.self, pausedJoinJSON)
        try check(pausedJoin.state == .pending && pausedJoin.admissionPaused == true, "pending reply exposes operator pause without pretending admission succeeded")

        let vector = try GroupWire.decode(RosterVector.self, Data(contentsOf: URL(fileURLWithPath: paths[2])))
        let roster = try GroupRosterVerifier.verify(vector.packet, anchor: vector.anchor)
        try check(roster.hash == vector.canonicalSHA256, "roster JSON key/data spelling")
        let key = SymmetricKey(size: .bits256), signing = try identity.signingKey
        let name = try GroupNameCrypto.seal("実家のまど", slot: "window", key: key, roster: roster, signerID: vector.packet.signerDeviceID, signingKey: signing)
        try check(GroupNameCrypto.open(name, slot: "window", key: key, roster: roster) == "実家のまど", "owner-signed encrypted name")
        try rejects("name wrong slot") { _ = try GroupNameCrypto.open(name, slot: "member:other", key: key, roster: roster) }
        try rejects("name forged owner") { _ = try GroupNameCrypto.seal("偽", slot: "window", key: key, roster: roster, signerID: vector.packet.signerDeviceID, signingKey: .init()) }
        // Bypass the sender's validation to model an old or hostile owner client.
        struct ReceivedName: Encodable { let name: String; let signerDeviceID: String; let signature: Data }
        let nameContext = try GroupCanonical.fields(["NW3.NAME", roster.roster.windowID,
            String(roster.roster.keyEpoch), "window"].map(GroupCanonical.text) + [roster.hash])
        for invalid in ["", "\u{0000}", String(repeating: "あ", count: 81)] {
            let proof = try GroupCanonical.fields([GroupCanonical.text("NW3.NAME.SIGN"), nameContext, Data(invalid.utf8)])
            let signed = ReceivedName(name: invalid, signerDeviceID: vector.packet.signerDeviceID,
                signature: try signing.signature(for: proof))
            let box = try AES.GCM.seal(GroupWire.encode(signed), using: key, authenticating: nameContext).combined!
            try check(GroupNameCrypto.open(box, slot: "window", key: key, roster: roster) == "名前を表示できません",
                "invalid authenticated label is isolated")
            let forged = ReceivedName(name: invalid, signerDeviceID: vector.packet.signerDeviceID, signature: Data(repeating: 0, count: 64))
            let badBox = try AES.GCM.seal(GroupWire.encode(forged), using: key, authenticating: nameContext).combined!
            try rejects("invalid label never bypasses signature") { _ = try GroupNameCrypto.open(badBox, slot: "window", key: key, roster: roster) }
        }
        try check(GroupNameCrypto.open(name, slot: "window", key: key, roster: roster) == "実家のまど", "next valid label still opens")
        let candidate = Curve25519.Signing.PrivateKey(), agreement = try identity.agreementKey
        let join = try GroupNameCrypto.sealJoin("なつみ", windowID: roster.roster.windowID, invitationID: "invite", personID: "candidate", deviceID: "phone",
            ownerPersonID: roster.roster.ownerPersonID, ownerRoot: vector.anchor.ownerIdentityPublicKey,
            ownerDevices: roster.roster.members.first(where: { $0.role == .owner })!.devices, signingKey: candidate)
        try check(GroupNameCrypto.openJoin(join, windowID: roster.roster.windowID, invitationID: "invite", personID: "candidate", deviceID: "phone",
            candidateSigningKey: candidate.publicKey.rawRepresentation, ownerDeviceID: vector.packet.signerDeviceID, agreementKey: agreement) == "なつみ", "HPKE applicant name")
        try rejects("join cipher from another invitation") { _ = try GroupNameCrypto.openJoin(join, windowID: roster.roster.windowID,
            invitationID: "other", personID: "candidate", deviceID: "phone", candidateSigningKey: candidate.publicKey.rawRepresentation,
            ownerDeviceID: vector.packet.signerDeviceID, agreementKey: agreement) }
        _ = try GroupRosterVerifier.restoreLocalCheckpoint(vector.packet, anchor: vector.anchor, pinnedRevision: 1, pinnedHash: roster.hash)
        try rejects("wrong local pin") { _ = try GroupRosterVerifier.restoreLocalCheckpoint(vector.packet, anchor: vector.anchor, pinnedRevision: 1, pinnedHash: Data(repeating: 0, count: 32)) }

        let memory = MemorySecrets(), relay = EchoTransport(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("group-adapter-" + UUID().uuidString, isDirectory: true)
        let endpoint = URL(string: "https://group.invalid")!, op = UUID()
        var client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay, outboxDirectory: folder, billingSigner: SyntheticBillingSigner())
        try check(try await client.windows().isEmpty, "opening a fresh window list stays empty")
        try check(try memory.read("identity") == nil, "opening the list must not create a person")
        do { _ = try await client.createWindow(name: "うちのまど", operationID: op); throw Failure.check("lost response was not simulated") }
        catch GroupClientError.offline { }
        let store = try GroupOperationStore(directory: folder.appendingPathComponent("http-operations", isDirectory: true))
        let account = "op:" + op.uuidString.lowercased(), original = try store.read(account)!
        let pending = try GroupWire.decode(GroupPendingHTTP.self, original)
        let expired = GroupPendingHTTP(operationID: pending.operationID, path: pending.path, body: pending.body, intentHash: pending.intentHash,
            createdAt: Date().addingTimeInterval(-172_801), response: nil)
        try store.write(GroupWire.encode(expired), account: account, createOnly: false)
        do { _ = try await client.createWindow(name: "うちのまど", operationID: op); throw Failure.check("expired unknown operation resent") }
        catch GroupClientError.unavailable { }
        let expiredStats = await relay.stats()
        try check(expiredStats.1.count == 1, "no resend after server receipt horizon")
        try store.write(original, account: account, createOnly: false)
        client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay, outboxDirectory: folder, billingSigner: SyntheticBillingSigner())
        let room = try await client.createWindow(name: "うちのまど", operationID: op)
        try check(room.name == "うちのまど" && room.memberCount == 1 && room.deviceCount == 1 && room.members[0].displayName == "自分", "real adapter owner round trip")
        try check(room.deliveryStatus == .active && room.deliveryReason == .ownerPlus && room.ownerParticipantID == room.myParticipantID, "verified server policy reaches UI contract")
        let receiptRelay = ReceiptTransport(memory: memory)
        var backfill = try ProductionGroupWindowClient(endpoint: URL(string: "https://api.nekonomado.com")!,
            secrets: memory, transport: receiptRelay, outboxDirectory: folder.appendingPathComponent("receipts"))
        let originalIdentity = try memory.read("identity")
        await backfill.backfillAnchorReceipts()
        try check(memory.read("anchor-receipt:" + room.id) == nil, "failed receipt has no completion marker")
        let pendingReceipt = try memory.read("anchor-receipt-pending:" + room.id)
        try check(pendingReceipt != nil, "failed send preserves original signed receipt")
        backfill = try ProductionGroupWindowClient(endpoint: URL(string: "https://api.nekonomado.com")!,
            secrets: memory, transport: receiptRelay, outboxDirectory: folder.appendingPathComponent("receipts"))
        await backfill.backfillAnchorReceipts()
        try check(memory.read("anchor-receipt:" + room.id) == nil, "lost successful response is not marked complete")
        await backfill.setAnchorReceiptForeground(false)
        await backfill.setAnchorReceiptForeground(true)
        // 1115s: not again within 20 s of the last pass, whatever the foreground did.
        let beforeGap = await receiptRelay.sent().count
        await backfill.backfillAnchorReceipts()
        try check(await receiptRelay.sent().count == beforeGap, "anchor receipts keep a 20 s gap")
        await backfill.forgetAnchorBackfillGap()
        await backfill.backfillAnchorReceipts()
        let storedReceipt = try GroupWire.decode(GroupAnchorReceipt.self, memory.read("anchor-receipt:" + room.id)!)
        let receiptIdentity = try GroupWire.decode(GroupDeviceIdentity.self, originalIdentity!)
        try check(storedReceipt.verifies(root: receiptIdentity.personPublicKey, environment: "production", windowID: room.id), "backfill signs the existing pin with the existing root")
        backfill = try ProductionGroupWindowClient(endpoint: URL(string: "https://api.nekonomado.com")!,
            secrets: memory, transport: receiptRelay, outboxDirectory: folder.appendingPathComponent("receipts"))
        await backfill.backfillAnchorReceipts()
        let sentReceipts = await receiptRelay.sent()
        try check(sentReceipts.count == 3 && sentReceipts.allSatisfy { $0 == sentReceipts[0] }, "failures and lost response retry persisted bytes; completed restart sends nothing")
        try check(memory.read("anchor-receipt-pending:" + room.id) == pendingReceipt, "pending original is not replaced by a new signature")
        try check(memory.read("identity") == originalIdentity, "backfill never replaces identity")
        // Simulate termination after persisting, before the first network send.
        let unsentMemory = MemorySecrets()
        for account in try memory.accounts(prefix: "") where !account.hasPrefix("anchor-receipt") {
            if let bytes = try memory.read(account) { try unsentMemory.write(bytes, account: account, createOnly: true) }
        }
        try unsentMemory.write(pendingReceipt!, account: "anchor-receipt-pending:" + room.id, createOnly: true)
        let unsentRelay = ReceiptTransport(memory: unsentMemory)
        let resumedUnsent = try ProductionGroupWindowClient(endpoint: URL(string: "https://api.nekonomado.com")!,
            secrets: unsentMemory, transport: unsentRelay, outboxDirectory: folder.appendingPathComponent("unsent-receipts"))
        await resumedUnsent.backfillAnchorReceipts()
        let firstUnsent = await unsentRelay.sent()
        try check(firstUnsent == [sentReceipts[0]], "restart before first send uses the already persisted proof")
        let missingMemory = MemorySecrets()
        for account in try memory.accounts(prefix: "") where !account.hasPrefix("anchor-receipt") {
            if let bytes = try memory.read(account) { try missingMemory.write(bytes, account: account, createOnly: true) }
        }
        let missingRelay = ReceiptTransport(memory: missingMemory, fallback: relay)
        let missingClient = try ProductionGroupWindowClient(endpoint: URL(string: "https://api.nekonomado.com")!,
            secrets: missingMemory, transport: missingRelay, outboxDirectory: folder.appendingPathComponent("missing-receipts"))
        let openedWhileMissing = try await missingClient.window(id: room.id)
        await missingRelay.waitForFirstReceipt()
        await missingClient.setAnchorReceiptForeground(true)
        await missingClient.backfillAnchorReceipts()
        await missingClient.backfillAnchorReceipts()
        let firstForeground = await missingRelay.sent()
        try check(openedWhileMissing.name == room.name && firstForeground.count == 1,
            "404 is silent; opening a window then delayed backfill sends once in the same foreground")
        try check(missingMemory.read("anchor-receipt:" + room.id) == nil, "404 never marks the receipt complete")
        await missingClient.setAnchorReceiptForeground(false)
        await missingClient.backfillAnchorReceipts()
        let backgroundRequests = await missingRelay.sent()
        try check(backgroundRequests.count == 1, "background never sends receipts")
        await missingClient.setAnchorReceiptForeground(true)
        // 1115s: a real next foreground comes after the 20 s gap.
        await missingClient.forgetAnchorBackfillGap()
        await missingClient.backfillAnchorReceipts()
        await missingClient.backfillAnchorReceipts()
        let nextForeground = await missingRelay.sent()
        try check(nextForeground.count == 2 && nextForeground[0] == nextForeground[1],
            "next foreground retries once with identical persisted proof")
        await relay.setDelivery("paused")
        let paused = try await client.window(id: room.id)
        try check(paused.deliveryStatus == .paused && paused.deliveryReason == .ownerPlusRequired && paused.state == .active && paused.canManage,
                  "paused delivery preserves membership and management")
        await relay.setDelivery("legacy")
        let legacy = try await client.window(id: room.id)
        try check(legacy.deliveryStatus == nil && legacy.deliveryReason == nil && legacy.ownerParticipantID == nil, "missing policy never invents Plus")
        await relay.setDelivery("wrong-owner")
        do { _ = try await client.window(id: room.id); throw Failure.check("unverified billing owner accepted") }
        catch GroupClientError.invalidResponse { }
        await relay.setDelivery("active")
        _ = try await client.window(id: room.id)
        let photoID = await relay.photoID
        await relay.configureHearts("inline")
        let heartStart = Date()
        let heartPhoto = try await client.setHeart(photoID: photoID, windowID: room.id, active: true, operationID: UUID())
        var heartStats = await relay.heartStats()
        try check(heartStats.0.count == 1 && heartPhoto.hearts.first?.active == true, "warm heart uses ONE round trip")
        print("Heart transport fixture: 1 request; local fixture elapsed \(Date().timeIntervalSince(heartStart))s (not iPhone/network latency)")
        for mode in ["legacy", "invalid-signature"] {
            await relay.configureHearts(mode)
            let result = try await client.setHeart(photoID: photoID, windowID: room.id, active: false, operationID: UUID())
            heartStats = await relay.heartStats()
            try check(heartStats.0.count == 2 && result.hearts.first?.active == false, "validated metadata fallback: " + mode)
        }
        await relay.configureHearts("stale-once")
        let heartOperation = UUID()
        _ = try await client.setHeart(photoID: photoID, windowID: room.id, active: true, operationID: heartOperation)
        heartStats = await relay.heartStats()
        try check(heartStats.0.count == 4 && heartStats.1.count == 2, "one stale retry with window+members refresh")
        for bytes in heartStats.1 {
            let input = try GroupWire.decode(GroupAPIModel.HeartInput.self, bytes)
            try check(input.operationID == heartOperation.uuidString.lowercased(), "stale retry preserves operation ID")
        }
        await relay.configureHearts("stale-always")
        do { _ = try await client.setHeart(photoID: photoID, windowID: room.id, active: true, operationID: UUID()); throw Failure.check("unbounded stale retry") }
        catch GroupClientError.staleEpoch { }
        heartStats = await relay.heartStats()
        try check(heartStats.1.count == 2, "second stale rejection stops")
        await relay.configureHearts("denied")
        do { _ = try await client.setHeart(photoID: photoID, windowID: room.id, active: true, operationID: UUID()); throw Failure.check("removed member accepted") }
        catch GroupClientError.notMember { }
        heartStats = await relay.heartStats()
        try check(heartStats.0.count == 1, "denial is not retried")
        await relay.configureHearts("offline")
        let lostOperation = UUID()
        do { _ = try await client.setHeart(photoID: photoID, windowID: room.id, active: false, operationID: lostOperation); throw Failure.check("offline heart accepted") }
        catch GroupClientError.offline { }
        let lostBodies = await relay.heartStats().1
        await relay.configureHearts("inline")
        _ = try await client.setHeart(photoID: photoID, windowID: room.id, active: false, operationID: lostOperation)
        heartStats = await relay.heartStats()
        try check(heartStats.1.first == lostBodies.first, "unknown result retries the exact original body")
        let stats = await relay.stats()
        try check(stats.0 == 1 && stats.1.count == 2 && stats.1[0] == stats.1[1], "durable exact-body retry across instances")
        let billingCopies = await relay.billingStats()
        try check(billingCopies.count == 1, "paid creation connects once; retry keeps connection")
        let retryMemory = MemorySecrets(), retryRelay = EchoTransport(dropBillingOnce: true), retryFolder = folder.appendingPathComponent("billing-retry")
        let billingClient = try ProductionGroupWindowClient(endpoint: endpoint, secrets: retryMemory, transport: retryRelay,
            outboxDirectory: retryFolder, billingSigner: SyntheticBillingSigner())
        do { try await billingClient.connectExistingBillingAccount(); throw Failure.check("billing response was not dropped") }
        catch GroupClientError.offline { }
        let resumedBilling = try ProductionGroupWindowClient(endpoint: endpoint, secrets: retryMemory, transport: retryRelay,
            outboxDirectory: retryFolder, billingSigner: SyntheticBillingSigner())
        try await resumedBilling.connectExistingBillingAccount()
        try await resumedBilling.connectExistingBillingAccount()
        let retriedBodies = await retryRelay.billingStats()
        try check(retriedBodies.count == 2 && retriedBodies[0] == retriedBodies[1], "billing exact-body retry survives adapter restart")
        let otherAccount = try ProductionGroupWindowClient(endpoint: endpoint, secrets: retryMemory, transport: retryRelay, outboxDirectory: retryFolder,
            billingSigner: SyntheticBillingSigner(account: "22222222-2222-4222-8222-222222222222"))
        do { try await otherAccount.connectExistingBillingAccount(); throw Failure.check("billing account silently replaced") }
        catch GroupClientError.authenticationRequired { }
        let unpaidRelay = EchoTransport()
        let unpaid = try ProductionGroupWindowClient(endpoint: endpoint, secrets: MemorySecrets(), transport: unpaidRelay,
            outboxDirectory: folder.appendingPathComponent("no-billing"))
        // 12/26: without a membership account the request goes to the relay as
        // it is (it allows a person's first window); no membership is claimed.
        // (This relay loses the first creation reply once.)
        do { _ = try await unpaid.createWindow(name: "未接続", operationID: UUID()); throw Failure.check("lost response was not simulated") }
        catch GroupClientError.offline { }
        let unpaidStats = await unpaidRelay.stats(), unpaidBilling = await unpaidRelay.billingStats()
        try check(unpaidStats.1.count == 1 && unpaidBilling.isEmpty, "a first window is asked of the relay without a membership claim")
        let unpaidTied = await unpaid.connectMembershipIfPresent(), unpaidAfter = await unpaidRelay.billingStats()
        try check(!unpaidTied && unpaidAfter.isEmpty, "no membership account: nothing to tie, nothing sent")
        let tiedAgain = await resumedBilling.connectMembershipIfPresent()
        try check(!tiedAgain, "an account already tied is not sent again")
        let lateRelay = EchoTransport()
        let late = try ProductionGroupWindowClient(endpoint: endpoint, secrets: MemorySecrets(), transport: lateRelay,
            outboxDirectory: folder.appendingPathComponent("late-billing"), billingSigner: SyntheticBillingSigner())
        let lateFirst = await late.connectMembershipIfPresent(), lateSecond = await late.connectMembershipIfPresent()
        let lateBilling = await lateRelay.billingStats()
        try check(lateFirst && !lateSecond && lateBilling.count == 1, "a membership started after the window is tied once")
        // 12/27: a relay that could not answer is asked again after a minute,
        // not only after the app restarts; within the minute it is left alone.
        let busyRelay = EchoTransport(refuseBillingOnce: true)
        let busy = try ProductionGroupWindowClient(endpoint: endpoint, secrets: MemorySecrets(), transport: busyRelay,
            outboxDirectory: folder.appendingPathComponent("busy-billing"), billingSigner: SyntheticBillingSigner())
        let busyAt = Date()
        let busyFirst = await busy.connectMembershipIfPresent(now: busyAt)
        let busySoon = await busy.connectMembershipIfPresent(now: busyAt.addingTimeInterval(59))
        let busySent = await busyRelay.billingStats()
        try check(!busyFirst && !busySoon && busySent.count == 1, "a refused tie is not sent again within the minute")
        let busyLater = await busy.connectMembershipIfPresent(now: busyAt.addingTimeInterval(61))
        let busyDone = await busy.connectMembershipIfPresent(now: busyAt.addingTimeInterval(62))
        let busyBodies = await busyRelay.billingStats()
        try check(busyLater && !busyDone && busyBodies.count == 2 && busyBodies[0] == busyBodies[1],
                  "after the minute the same request is sent again and the membership is tied")
        let firstIdentity = try GroupWire.decode(GroupDeviceIdentity.self, memory.read("identity")!)
        let secondMemory = MemorySecrets(), secondFolder = folder.appendingPathComponent("second", isDirectory: true)
        let second = try ProductionGroupWindowClient(endpoint: endpoint, secrets: secondMemory, transport: relay, outboxDirectory: secondFolder)
        let offer = try await second.beginDeviceLink(sponsorRoot: firstIdentity.personPublicKey, windowIDs: [room.id])
        let approval = try await client.approveDeviceLink(offer)
        try await second.completeDeviceLink(approval)
        let extra = try GroupWire.decode(GroupDeviceIdentity.self, secondMemory.read("identity")!)
        try check(extra.personID == firstIdentity.personID && extra.personPrivateKey == nil && extra.registered, "no private root copied to extra phone")
        _ = try extra.certificate(windowID: room.id)
        let cap = GroupInvitationCapability(windowID: room.id, invitationID: GroupWire.randomID(), privateKey: Curve25519.Signing.PrivateKey().rawRepresentation,
            ownerRoot: firstIdentity.personPublicKey, expiresAt: Date().addingTimeInterval(86_400))
        let link = try cap.shareURL(), parsed = try GroupInvitationCapability(url: link)
        try check(parsed.privateKey == cap.privateKey && link.query == nil, "invitation secret stays in fragment")
        _ = try await client.stageInvitation(url: link)
        try rejects("invitation query is rejected") { _ = try GroupInvitationCapability(url: URL(string: link.absoluteString.replacingOccurrences(of: "/join#", with: "/join?tracking=1#"))!) }
        try await verifySeveralWindows(endpoint: endpoint, folder: folder.appendingPathComponent("several-windows"))
        try await verifyListCache(memory: memory, relay: relay, folder: folder, endpoint: endpoint, room: room, identity: firstIdentity)
        // EchoTransport models exactly one created window. Give this separate
        // intent its own relay; otherwise it returns the earlier window/name.
        let creatorOperation = UUID(), nameRelay = EchoTransport()
        let creatingClient: any GroupWindowClient = try ProductionGroupWindowClient(endpoint: endpoint, secrets: MemorySecrets(), transport: nameRelay,
            outboxDirectory: folder.appendingPathComponent("named-creator"), billingSigner: SyntheticBillingSigner())
        do { _ = try await creatingClient.createWindow(name: "みんなのまど", ownerDisplayName: "そや", operationID: creatorOperation); throw Failure.check("creator response was not dropped") }
        catch GroupClientError.offline { }
        let named = try await creatingClient.createWindow(name: "みんなのまど", ownerDisplayName: "そや", operationID: creatorOperation)
        try check(named.members.first(where: { $0.role == .owner })?.displayName == "そや", "creator name survives signed encryption round trip through protocol")
        let namedRetry = try await creatingClient.createWindow(name: "みんなのまど", ownerDisplayName: "そや", operationID: creatorOperation)
        try check(namedRetry.id == named.id, "creator-name retry reuses the original creation")
        do { _ = try await creatingClient.createWindow(name: "みんなのまど", ownerDisplayName: "別の名前", operationID: creatorOperation); throw Failure.check("creator name changed within the same intent") }
        catch GroupClientError.idempotencyConflict { }
        let namedStats = await nameRelay.stats()
        for invalidName in ["", "  ", "名前\u{0000}", String(repeating: "あ", count: 27)] {
            do { _ = try await creatingClient.createWindow(name: "みんなのまど", ownerDisplayName: invalidName, operationID: UUID()); throw Failure.check("invalid creator name accepted") }
            catch GroupClientError.invalidResponse { }
        }
        let afterInvalidName = await nameRelay.stats()
        try check(namedStats.1.count == afterInvalidName.1.count, "invalid creator name makes no creation request")
        try await verifyManagement(endpoint: endpoint, folder: folder.appendingPathComponent("management"))
        // 11/19: proofs go only to a relay whose recovery gate answered open.
        GroupRecoveryServerGate.shared.served()
        let recoveryRelay = EchoTransport(), recoverySecrets = MemorySecrets()
        let recoveryClient = try ProductionGroupWindowClient(endpoint: URL(string: "https://recovery.invalid")!,
            secrets: recoverySecrets, transport: recoveryRelay, outboxDirectory: folder.appendingPathComponent("recovery"),
            billingSigner: SyntheticBillingSigner(), recoveryEnabled: true)
        let recoveryOperation = UUID()
        do { _ = try await recoveryClient.createWindow(name: "合成", operationID: recoveryOperation) } catch GroupClientError.offline {}
        _ = try await recoveryClient.createWindow(name: "合成", operationID: recoveryOperation)
        let recoveryBodies = await recoveryRelay.stats().1
        try check(recoveryBodies.count == 2 && recoveryBodies[0] == recoveryBodies[1], "new boundary freezes with operation")
        let recoveryInput = try GroupWire.decode(GroupAPIModel.CreateInput.self, recoveryBodies[0])
        let recoveryMember = recoveryInput.packet.roster.members[0]
        let recoveryHead = try GroupRosterVerifier.verify(recoveryInput.packet, anchor: .init(windowID: recoveryInput.packet.roster.windowID,
            ownerPersonID: recoveryMember.personID, ownerIdentityPublicKey: recoveryMember.identityPublicKey))
        try check(recoveryInput.participationProofs?.count == 1 && recoveryInput.participationProofs?[0].verified(head: recoveryHead,
            environment: "staging", personID: recoveryMember.personID) != nil, "create attaches actual signed participation")

        try await verifyOutboxHousekeeping(endpoint: endpoint, folder: folder.appendingPathComponent("outbox-housekeeping"))
        print("Group adapter: wire, signed names, HPKE, durable retries and device-root separation passed")
    }

    /// A sealed copy left by an interrupted send is offered again only while
    /// it is readable and at most 30 days old; stopping removes it here only.
    private static func verifyOutboxHousekeeping(endpoint: URL, folder: URL) async throws {
        let client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: MemorySecrets(), transport: EchoTransport(),
            outboxDirectory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = UUID(), fresh = UUID(), windowID = GroupWire.randomID()
        let oldFile = folder.appendingPathComponent(old.uuidString.lowercased() + ".json")
        let freshFile = folder.appendingPathComponent(fresh.uuidString.lowercased() + ".json")
        try Data("{}".utf8).write(to: oldFile)
        try Data("{}".utf8).write(to: freshFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-31 * 86_400)], ofItemAtPath: oldFile.path)
        let none = await client.pendingDelivery(windowID: windowID)
        try check(none == nil, "an unreadable sealed copy is never offered")
        try check(!FileManager.default.fileExists(atPath: oldFile.path), "a sealed copy older than 30 days is removed")
        try check(FileManager.default.fileExists(atPath: freshFile.path), "a recent sealed copy is kept for its own retry")
        let invalid = await client.pendingDelivery(windowID: "../outbox")
        try check(invalid == nil, "an invalid window ID reads no outbox")
        await client.discardPendingDelivery(operationID: fresh)
        try check(!FileManager.default.fileExists(atPath: freshFile.path), "stopping a delivery removes its sealed copy")
    }

    private static func verifyManagement(endpoint: URL, folder: URL) async throws {
        // These public transcript vectors are also checked against the Worker.
        let wireName = try GroupManagementCanonical.rename(windowID: "AAAAAAAAAAAAAAAAAAAAAA", revision: 7,
            keyEpoch: 3, rosterHash: Data(repeating: 1, count: 32), nameRevision: 9,
            operationID: "11111111-1111-4111-8111-111111111111", ciphertextHash: Data(repeating: 2, count: 32))
        let wireClose = try GroupManagementCanonical.close(windowID: "AAAAAAAAAAAAAAAAAAAAAA", revision: 7,
            keyEpoch: 3, rosterHash: Data(repeating: 1, count: 32), operationID: "11111111-1111-4111-8111-111111111111")
        try check(wireName.map { String(format: "%02x", $0) }.joined() == "000f4e57332e57494e444f572d4e414d4500164141414141414141414141414141414141414141414100013700013300200101010101010101010101010101010101010101010101010101010101010101000139002431313131313131312d313131312d343131312d383131312d31313131313131313131313100200202020202020202020202020202020202020202020202020202020202020202", "Worker rename transcript")
        try check(wireClose.map { String(format: "%02x", $0) }.joined() == "00104e57332e57494e444f572d434c4f534500164141414141414141414141414141414141414141414100013700013300200101010101010101010101010101010101010101010101010101010101010101002431313131313131312d313131312d343131312d383131312d313131313131313131313131", "Worker close transcript")
        let memory = MemorySecrets(), relay = EchoTransport(), creationID = UUID()
        var client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay,
            outboxDirectory: folder, billingSigner: SyntheticBillingSigner())
        do { _ = try await client.createWindow(name: "元のまど", operationID: creationID); throw Failure.check("creation drop") }
        catch GroupClientError.offline { }
        let legacy = try await client.createWindow(name: "元のまど", operationID: creationID)
        do { _ = try await client.closeWindow(windowID: legacy.id, operation: .init(expectedRevision: 1)); throw Failure.check("legacy management accepted") }
        catch GroupWindowManagementError.unavailable { }
        await relay.configureManagement(drop: ["name", "close"])
        let rename = GroupOperation(expectedRevision: legacy.revision)
        do { _ = try await client.renameWindow(windowID: legacy.id, name: "新しい名前", expectedNameRevision: 0, operation: rename); throw Failure.check("rename drop") }
        catch GroupClientError.offline { }
        let store = try GroupOperationStore(directory: folder.appendingPathComponent("http-operations", isDirectory: true))
        let account = "op:" + rename.id.uuidString.lowercased(), original = try store.read(account)!
        let pending = try GroupWire.decode(GroupPendingHTTP.self, original)
        let expired = GroupPendingHTTP(operationID: pending.operationID, path: pending.path, body: pending.body,
            intentHash: pending.intentHash, createdAt: Date().addingTimeInterval(-172_801), response: nil)
        try store.write(GroupWire.encode(expired), account: account, createOnly: false)
        do { _ = try await client.renameWindow(windowID: legacy.id, name: "新しい名前", expectedNameRevision: 0, operation: rename); throw Failure.check("expired rename resent") }
        catch GroupWindowManagementError.reconciliationRequired { }
        try store.write(original, account: account, createOnly: false)
        client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay, outboxDirectory: folder)
        let renamed = try await client.renameWindow(windowID: legacy.id, name: "新しい名前", expectedNameRevision: 0, operation: rename)
        try check(renamed.name == "新しい名前" && renamed.nameRevision == 1, "rename survives restart and verifies name proof")
        let bodies = await relay.managementStats("name")
        try check(bodies.count == 2 && bodies[0] == bodies[1], "same rename bytes with fresh request authentication")
        _ = try await client.renameWindow(windowID: legacy.id, name: "新しい名前", expectedNameRevision: 0, operation: rename)
        let cachedCount = await relay.managementStats("name").count
        try check(cachedCount == 2, "durable receipt avoids duplicate rename")
        do { _ = try await client.renameWindow(windowID: legacy.id, name: "異なる意図", expectedNameRevision: 0, operation: rename); throw Failure.check("changed rename intent") }
        catch GroupClientError.idempotencyConflict { }
        do { _ = try await client.renameWindow(windowID: legacy.id, name: "古い画面", expectedNameRevision: 0, operation: .init(expectedRevision: 1)); throw Failure.check("stale name accepted") }
        catch GroupWindowManagementError.staleNameRevision { }
        await relay.disableManagement()
        let disabled = try await client.window(id: legacy.id)
        try check(disabled.name == "新しい名前" && disabled.nameRevision == nil, "management OFF preserves the pinned readable name")
        do { _ = try await client.closeWindow(windowID: legacy.id, operation: .init(expectedRevision: 1)); throw Failure.check("disabled closure accepted") }
        catch GroupWindowManagementError.unavailable { }
        await relay.configureManagement(drop: ["close"])
        for mode in ["rollback", "missing", "forged"] {
            await relay.configureNameResponse(mode)
            do { _ = try await client.window(id: legacy.id); throw Failure.check("untrusted name accepted: " + mode) }
            catch GroupClientError.invalidResponse { }
        }
        await relay.configureNameResponse("normal")
        // A malformed receipt must not poison the durable response cache.
        let refresh = GroupOperation(expectedRevision: 1)
        await relay.corruptNextManagementReceipt()
        do { _ = try await client.renameWindow(windowID: legacy.id, name: "三つ目", expectedNameRevision: 1, operation: refresh); throw Failure.check("wrong receipt accepted") }
        catch GroupClientError.invalidResponse { }
        _ = try await client.renameWindow(windowID: legacy.id, name: "三つ目", expectedNameRevision: 1, operation: refresh)
        // A successful operation whose follow-up cannot be verified is already
        // committed. Retrying the same ID refreshes without another POST.
        let followup = GroupOperation(expectedRevision: 1)
        await relay.failNextRenameRefresh()
        do { _ = try await client.renameWindow(windowID: legacy.id, name: "四つ目", expectedNameRevision: 2, operation: followup); throw Failure.check("refresh failure hidden") }
        catch GroupWindowManagementError.stateRefreshRequired { }
        let beforeRefresh = await relay.managementStats("name").count
        await relay.configureNameResponse("normal")
        _ = try await client.renameWindow(windowID: legacy.id, name: "四つ目", expectedNameRevision: 2, operation: followup)
        let afterRefresh = await relay.managementStats("name").count
        try check(beforeRefresh == afterRefresh, "confirmed rename refresh does not POST twice")
        let close = GroupOperation(expectedRevision: 1)
        let sentinel = folder.appendingPathComponent("received-photo.jpg")
        try Data([1, 2, 3]).write(to: sentinel)
        let before = try GroupWire.decode(GroupLocalWindow.self, memory.read("window:" + legacy.id)!)
        do { _ = try await client.closeWindow(windowID: legacy.id, operation: close); throw Failure.check("close drop") }
        catch GroupClientError.offline { }
        client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay, outboxDirectory: folder)
        let closed = try await client.closeWindow(windowID: legacy.id, operation: close)
        try check(closed.windowID == legacy.id && closed.operationID == close.id, "close retry works after membership ended")
        _ = try await client.closeWindow(windowID: legacy.id, operation: close)
        let closeBodies = await relay.managementStats("close")
        try check(closeBodies.count == 2 && closeBodies[0] == closeBodies[1], "close persisted request and receipt")
        let after = try GroupWire.decode(GroupLocalWindow.self, memory.read("window:" + legacy.id)!)
        try check(after.closed == true && after.left && after.keys == before.keys && after.packet == before.packet,
                  "closure persists while retaining keys and authenticated history")
        try check(try Data(contentsOf: sentinel) == Data([1, 2, 3]), "closure retains local photo bytes")
        let windows = try await client.windows()
        try check(windows.isEmpty, "closed window leaves the list")
        do { _ = try await client.closeWindow(windowID: legacy.id, operation: .init(expectedRevision: 1)); throw Failure.check("new operation on closed window") }
        catch GroupWindowManagementError.closed { }
    }

    private static func verifyLocalStaging(client: ProductionGroupWindowClient, room: GroupWindow,
                                           folder: URL, reopened: ProductionGroupWindowClient) async throws {
        struct Vector: Decodable { let canonicalJPEGBase64: String }
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("group-report-v3.json")
        let vector = try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
        guard let jpeg = Data(base64Encoded: vector.canonicalJPEGBase64) else { throw Failure.check("fixture JPEG") }
        let id = UUID(), memo = "ひなた"
        do {
            try await client.stagePhoto(normalizedJPEG: jpeg, caption: memo, windowID: room.id, participantID: "other", operationID: id)
            throw Failure.check("staged for a changed participant")
        } catch GroupClientError.notMember {}
        try await client.stagePhoto(normalizedJPEG: jpeg, caption: memo, windowID: room.id, participantID: room.myParticipantID, operationID: id)
        let file = folder.appendingPathComponent(id.uuidString.lowercased() + ".json")
        let first = try Data(contentsOf: file)
        try await client.stagePhoto(normalizedJPEG: jpeg, caption: memo, windowID: room.id, participantID: room.myParticipantID, operationID: id)
        try check(try Data(contentsOf: file) == first, "same operation reuses the existing encrypted packet")
        // Simulate a sealed photo marked by the earlier queue on a previous day.
        let refused = UUID()
        try await client.stagePhoto(normalizedJPEG: jpeg, caption: memo, windowID: room.id, participantID: room.myParticipantID, operationID: refused)
        let refusedFile = folder.appendingPathComponent(refused.uuidString.lowercased() + ".json")
        guard var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: refusedFile)) as? [String: Any] else {
            throw Failure.check("expected a sealed outbox record")
        }
        legacy["dailyLimitAt"] = Date().addingTimeInterval(-86400).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: legacy).write(to: refusedFile)
        do {
            _ = try await reopened.sendSharePhoto(normalizedJPEG: jpeg, caption: memo, windowID: room.id, operationID: id,
                                                  stagedParticipantID: room.myParticipantID, onReservation: nil)
            throw Failure.check("disconnected upload unexpectedly succeeded")
        } catch GroupClientError.offline { }
        let recovered = await reopened.stagedDeliveries(windowID: room.id)
        try check(recovered.count == 1 && recovered[0].operationID == id && recovered[0].jpeg == jpeg
            && recovered[0].caption == memo && recovered[0].stagedParticipantID == room.myParticipantID,
            "a new client can recover the exact staged photo, caption and participant")
        try check(!FileManager.default.fileExists(atPath: refusedFile.path), "a photo refused by the daily limit is discarded on restore")
        await client.discardPendingDelivery(operationID: id)
    }

    private static func verifySeveralWindows(endpoint: URL, folder: URL) async throws {
        let relay = EchoTransport(), memory = MemorySecrets()
        let client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay,
            outboxDirectory: folder, billingSigner: SyntheticBillingSigner())
        await relay.configureList("multi")
        let operation = UUID()
        do { _ = try await client.createWindow(name: "最初", operationID: operation) }
        catch GroupClientError.offline { } // The fixture drops the first creation reply.
        let first = try await client.createWindow(name: "最初", operationID: operation)
        let second = try await client.createWindow(name: "次", operationID: UUID())
        try check(first.id != second.id, "separate signed windows")
        try check(try await client.windows().map(\.id) == [first.id, second.id],
                  "parallel detail reads preserve creation order even when the list arrives reversed")
        await relay.configureList("multi-unreadable")
        try check(try await client.windows().map(\.id) == [first.id], "a malformed member excludes just its window")
        try check(await client.unreadableWindowIDs() == [second.id], "only the malformed window is unreadable")
        await relay.configureList("multi-offline")
        do {
            _ = try await client.windows()
            throw Failure.check("a connection cut during a detail read must fail the entire list")
        } catch GroupClientError.offline { }
    }

    private static func verifyListCache(memory: MemorySecrets, relay: EchoTransport, folder: URL,
                                        endpoint: URL, room: GroupWindow, identity: GroupDeviceIdentity) async throws {
        let client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: relay, outboxDirectory: folder)
        let list = "/v3/group-windows/list", root = "/v3/group-windows/" + room.id
        let full = [list, root, root + "/members/list"]
        await relay.configureList()
        let coldTrace = GroupListTrace()
        let cold = try await GroupListMeasurement.$current.withValue(coldTrace) { try await client.windows() }
        let coldPaths = await relay.requestPaths()
        try check(cold == [room] && coldPaths == full, "first list verifies detail and members: THREE requests")
        try check(coldTrace.snapshot().requests.map(\.kind) == ["一覧", "詳細", "メンバー"]
                  && coldTrace.snapshot().cache == ["不採用・検証済みデータなし"], "cold trace matches actual transport")
        try await verifyLocalStaging(client: client, room: room, folder: folder,
                                     reopened: ProductionGroupWindowClient(endpoint: endpoint, secrets: memory, transport: DisconnectedTransport(), outboxDirectory: folder))
        try check(await relay.requestPaths() == full, "staging and recovering the envelope made no relay requests")
        await relay.configureList(delay: 30_000_000)
        let warmTrace = GroupListTrace()
        let warm = try await GroupListMeasurement.$current.withValue(warmTrace) { try await client.windows() }
        let warmPaths = await relay.requestPaths()
        try check(warm == cold && warmPaths == [list], "repeat list keeps identical verified names/members: ONE request")
        let measured = warmTrace.snapshot()
        try check(measured.requests.count == 1 && measured.cache == ["採用"] && measured.networkSeconds >= 0.025,
                  "slow single list is counted and timed separately from a cache hit")
        try check(measured.storageSeconds >= 0 && measured.cacheSeconds >= 0 && measured.entryWaitSeconds >= 0,
                  "monotonic local stages")
        let presentation = measured.text(total: 0.1)
        try check(presentation.contains("通信 1回") && presentation.contains("採用")
                  && !presentation.contains(room.id) && !presentation.contains(identity.personID)
                  && !presentation.contains(endpoint.absoluteString), "diagnostic contains only labels/counts/times")

        let traceA = GroupListTrace(), traceB = GroupListTrace()
        async let loadA = GroupListMeasurement.$current.withValue(traceA) { try await client.windows() }
        async let loadB = GroupListMeasurement.$current.withValue(traceB) { try await client.windows() }
        let (valueA, valueB) = try await (loadA, loadB)
        try check(valueA == cold && valueB == cold && traceA.snapshot().requests.count == 1
                  && traceB.snapshot().requests.count == 1 && traceA.snapshot().cache == ["採用"]
                  && traceB.snapshot().cache == ["採用"], "interleaved actor calls have independent traces")
        _ = try await client.windows()
        try check(traceA.snapshot().requests.count == 1 && traceB.snapshot().requests.count == 1,
                  "ordinary untraced calls do not retain a prior trace")

        for mode in ["offline", "denied"] {
            await relay.configureList(mode, delay: 30_000_000)
            let failureTrace = GroupListTrace()
            do {
                _ = try await GroupListMeasurement.$current.withValue(failureTrace) { try await client.windows() }
                throw Failure.check("diagnosed failure was accepted")
            } catch GroupClientError.offline { try check(mode == "offline", "offline trace") }
              catch GroupClientError.notMember { try check(mode == "denied", "denied trace") }
            let failed = failureTrace.snapshot()
            try check(failed.requests.count == 1 && failed.networkSeconds >= 0.025 && failed.cache.isEmpty,
                      "failure retains attempted request timing, not a previous success")
            try check(failed.requests[0].outcome == (mode == "denied" ? "HTTP 404" : "失敗"), "bounded failure label")
        }
        await relay.configureList(delay: 10_000_000_000)
        let cancelledTrace = GroupListTrace()
        let cancelledLoad = Task {
            try await GroupListMeasurement.$current.withValue(cancelledTrace) { try await client.windows() }
        }
        while await relay.requestPaths().isEmpty { await Task.yield() }
        cancelledLoad.cancel()
        do { _ = try await cancelledLoad.value; throw Failure.check("cancelled list completed") }
        catch is CancellationError { }
        try check(cancelledTrace.snapshot().requests.count == 1 && cancelledTrace.snapshot().requests[0].outcome == "中断",
                  "actual cancellation retains its own request attempt")
        await relay.configureList()
        _ = try await client.windows()
        print("Window list transport fixture: diagnostic cold=3/warm=1, delayed list, concurrent isolation and failures passed")

        for delivery in ["paused", "legacy", "active"] {
            await relay.setDelivery(delivery); await relay.configureList()
            let windows = try await client.windows()
            let expected: GroupDeliveryStatus? = delivery == "legacy" ? nil : delivery == "active" ? .active : .paused
            try check(windows.first?.deliveryStatus == expected && windows.first?.canManage == true,
                      "fresh list policy independent of roster: " + delivery)
            try check(await relay.requestPaths() == [list], "policy change requires only list")
        }
        for mode in ["legacy", "missing-version", "role", "participant", "name", "epoch"] {
            await relay.configureList(mode)
            try check(try await client.windows() == cold, "full verified fallback: " + mode)
            try check(await relay.requestPaths() == full, "changed or missing metadata cannot reuse members: " + mode)
        }
        for mode in ["duplicate", "partial-policy", "ahead"] {
            await relay.configureList(mode)
            if mode == "duplicate" {
                do { _ = try await client.windows(); throw Failure.check("invalid list accepted: " + mode) }
                catch GroupClientError.invalidResponse { }
            } else {
                // 11/20: that window alone is left out (never shown unverified); the list still reads.
                let shown = try await client.windows(), skipped = await client.unreadableWindowIDs()
                try check(shown.isEmpty && skipped == [room.id], "invalid window left out of the list: " + mode)
            }
            await relay.configureList()
            _ = try await client.windows()
            try check(await relay.requestPaths() == full, "invalid list discards reusable snapshots: " + mode)
        }
        await relay.setDelivery("wrong-owner"); await relay.configureList()
        let wrongOwner = try await client.windows(), wrongOwnerSkipped = await client.unreadableWindowIDs()
        try check(wrongOwner.isEmpty && wrongOwnerSkipped == [room.id], "list policy owner not roster-bound: the window is left out")
        await relay.setDelivery("active"); await relay.configureList()
        _ = try await client.windows()
        for mode in ["denied", "offline", "absent"] {
            await relay.configureList(mode)
            if mode == "absent" {
                try check(try await client.windows().isEmpty, "deleted/left/removed memberships disappear from list")
            } else {
                do { _ = try await client.windows(); throw Failure.check("cached list on failed authorization/network") }
                catch GroupClientError.notMember { try check(mode == "denied", "expected authorization failure") }
                catch GroupClientError.offline { try check(mode == "offline", "expected network failure") }
            }
            try check(await relay.requestPaths() == [list], "no hidden fallback after refusal/absence")
            await relay.configureList()
            _ = try await client.windows()
            try check(await relay.requestPaths() == full, "reappearing window is reverified")
        }

        let account = "window:" + room.id, saved = try memory.read("window:" + room.id)!
        var record = try GroupWire.decode(GroupLocalWindow.self, saved)
        record.left = true
        try memory.write(GroupWire.encode(record), account: account, createOnly: false)
        await relay.configureList()
        let afterLeave = try await client.windows(), leaveSkipped = await client.unreadableWindowIDs()
        try check(afterLeave.isEmpty && leaveSkipped.isEmpty, "local leave not resurrected by list, and not called unreadable")
        try memory.write(saved, account: account, createOnly: false)
        _ = try await client.windows()
        record = try GroupWire.decode(GroupLocalWindow.self, saved)
        record.minimumAdmissionRevision = room.revision + 1
        try memory.write(GroupWire.encode(record), account: account, createOnly: false)
        let preAdmission = try await client.windows(), preAdmissionSkipped = await client.unreadableWindowIDs()
        try check(preAdmission.isEmpty && preAdmissionSkipped == [room.id], "pre-admission cache not accepted")
        try memory.write(saved, account: account, createOnly: false)
        _ = try await client.windows()
        record = try GroupWire.decode(GroupLocalWindow.self, saved)
        record.pinnedHash = Data(repeating: 0, count: 32)
        try memory.write(GroupWire.encode(record), account: account, createOnly: false)
        let changedPin = try await client.windows(), changedPinSkipped = await client.unreadableWindowIDs()
        try check(changedPin.isEmpty && changedPinSkipped == [room.id], "changed local pin not accepted")
        try memory.write(saved, account: account, createOnly: false)
        _ = try await client.windows()
        record = try GroupWire.decode(GroupLocalWindow.self, saved); record.keys = [:]
        try memory.write(GroupWire.encode(record), account: account, createOnly: false)
        await relay.configureList()
        _ = try await client.windows()
        try check(await relay.requestPaths() == [list, root, root + "/keys/1", root + "/members/list"], "missing saved key requires verified HPKE retrieval")
        record = try GroupWire.decode(GroupLocalWindow.self, saved)
        record.keys[String(room.keyEpoch)] = Data(repeating: 9, count: 32)
        try memory.write(GroupWire.encode(record), account: account, createOnly: false)
        await relay.configureList()
        let replacedKeyShown = try await client.windows(), replacedKeySkipped = await client.unreadableWindowIDs()
        let replacedKeyRejected = replacedKeyShown.isEmpty && replacedKeySkipped == [room.id]
        let replacedKeyPaths = await relay.requestPaths()
        try check(replacedKeyRejected && replacedKeyPaths == full, "same-epoch replacement key cannot reuse decrypted cache")
        try memory.write(saved, account: account, createOnly: false)
        _ = try await client.windows()
        let changedIdentity = GroupDeviceIdentity(personPrivateKey: nil, personPublicKey: Data(repeating: 8, count: 32),
            signingPrivateKey: identity.signingPrivateKey, agreementPrivateKey: identity.agreementPrivateKey,
            windowCertificates: [:], registered: true)
        try memory.write(GroupWire.encode(changedIdentity), account: "identity", createOnly: false)
        let crossed = try await client.windows(), crossedSkipped = await client.unreadableWindowIDs()
        try check(crossed.isEmpty && crossedSkipped == [room.id], "cache did not cross person identity")
        try memory.write(GroupWire.encode(identity), account: "identity", createOnly: false)
        _ = try await client.windows()

        try await relay.advanceRoster(identity: identity, includeMember: true)
        await relay.configureList()
        let admitted = try await client.windows()
        try check(admitted.first?.revision == 2 && admitted.first?.keyEpoch == 2 && admitted.first?.memberCount == 2
            && admitted.first?.name == "新しいまど", "new roster, key, name and member are verified")
        try check(await relay.requestPaths() == [list, root, root + "/rosters/list", root + "/keys/2", root + "/members/list"], "revision change loads signed chain and key")
        await relay.configureList(); _ = try await client.windows()
        try check(await relay.requestPaths() == [list], "updated verified roster becomes reusable")
        for _ in 0..<2 {
            await relay.configureList("rotation")
            let left = try await client.windows()
            try check(left.first?.revision == 2 && left.first?.memberCount == 1 && left.first?.state == .rotationRequired,
                      "member leave is visible even without revision change")
            try check(await relay.requestPaths() == full, "every pending rotation refreshes member states")
        }
        try await relay.advanceRoster(identity: identity, includeMember: false)
        await relay.configureList()
        let removed = try await client.windows()
        try check(removed.first?.revision == 3 && removed.first?.keyEpoch == 3 && removed.first?.members.count == 1,
                  "removal replaces roster and key before caching")
        await relay.configureList(); _ = try await client.windows()
        try check(await relay.requestPaths() == [list], "post-removal list remains one authorized request")

        // 11/24h production: B left and erased their data, so the server's name
        // for B is empty while the signed roster still lists B until the
        // creator's iPhone renews the key. The list and the renewal go on;
        // an empty name for an active member is still an error.
        try await relay.advanceRoster(identity: identity, includeMember: true)
        await relay.configureList(); _ = try await client.windows()
        await relay.configureList("active-erased")
        do { _ = try await client.window(id: room.id); throw Failure.check("active member with erased name was accepted") }
        catch Failure.check(let name) { throw Failure.check(name) } catch { }
        await relay.configureList("rotation-erased")
        let erased = try await client.windows()
        try check(erased.first?.state == .rotationRequired && erased.first?.memberCount == 1
            && erased.first?.members.first(where: { $0.state == .left })?.displayName == GroupNameCrypto.departedMemberName,
            "departed member with erased name loads as a former member")
        let renewed = await client.renewPendingKeys()
        try check(await relay.rotationCount() == 1 && renewed.first?.state == .active && renewed.first?.revision == 5
            && renewed.first?.members.map(\.state) == [.active], "key renewal proceeds after an erased departed member")
        print("Window list transport fixture: first 3 requests, repeat 1; membership, policy, pin, identity and key boundaries passed (not iPhone/network latency)")
    }
}
