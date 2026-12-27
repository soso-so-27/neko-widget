import CryptoKit
import Foundation

/// Main-app adapter. Construct with the reviewed sharing endpoint and connect
/// from the UI only after the group runtime is explicitly approved. No UI,
/// existing pairing record, private-photo store, or Widget key is mutated here.
@available(iOS 17.0, macOS 14.0, *)
actor ProductionGroupWindowClient: GroupWindowClient {
    private let endpoint: URL
    private let recoveryEnabled: Bool
    private var recoveryRunning = false
    private var lastRecoveryAt: Date?
    private let secrets: any GroupSecretStore
    private let operations: any GroupSecretStore
    /// 11/20: where this iPhone keeps the pairs the relay said were taken off
    /// (GroupDeviceRevocation): the usual identity's device-only Keychain store.
    nonisolated let revocations: any GroupSecretStore
    private let transport: any GroupHTTPTransport
    private let billingSigner: any GroupBillingSigner
    /// 12/27: when the relay last could not tie the membership account.
    private var membershipConnectionRefusedAt: Date?
    static let membershipConnectionRetryInterval: TimeInterval = 60
    private let ownerDisplayName: String
    private let outboxDirectory: URL
    /// The one registration in flight. A second caller (the list and a window
    /// opening together on a fresh iPhone) waits for it instead of failing.
    private var registrationTask: Task<GroupDeviceIdentity, Error>?
    private var inFlight = Set<UUID>()
    private var photoMetadata: [String: GroupAPIModel.PhotoRow] = [:]
    private var historicalRosters: [String: VerifiedGroupRoster] = [:]
    // Only fully verified, in-process snapshots. The relay still authorizes
    // every heart against its current membership and epoch.
    private var verifiedWindows: [String: GroupWindow] = [:]
    /// When each window above was verified (11/20: a sync reuses it per photo).
    private var verifiedWindowAt: [String: Date] = [:]
    /// 11/20: windows the last list read could not verify (left out of it).
    private var unreadableWindows = Set<String>()
    private var unreadableReasonCodes: [String: String] = [:]
    private var closedWindows = Set<String>()
    private var managementInFlight = Set<UUID>()
    private struct VerifiedListEntry {
        let window: GroupWindow
        let encryptedName: Data
        let rosterHash: Data
        let keyHash: Data
        let personID: String
        let deviceID: String
    }
    private var verifiedListEntries: [String: VerifiedListEntry] = [:]
    private var heartOperations = Set<UUID>()
    private var reconcilingAdmissions = false
    /// 11/21e: one key renewal pass at a time (`renewPendingKeys`).
    private var renewingKeys = false
    /// 1115s: the last list read, so registering notifications right after
    /// the admission check does not read the same list again.
    private var recentWindows: (at: Date, windows: [GroupWindow])?
    private var lastAnchorBackfillAt: Date?
    private var anchorReceiptAttempts = Set<String>()
    private var anchorReceiptBackfillRunning = false
    private var anchorReceiptForeground = true

    /// Only a real background -> active transition starts another attempt.
    /// Initial activation keeps any attempt already started by opening a window.
    func setAnchorReceiptForeground(_ active: Bool) {
        if active && !anchorReceiptForeground { anchorReceiptAttempts.removeAll() }
        anchorReceiptForeground = active
    }

    /// Checks only (verify-group-adapter): the next pass may run at once,
    /// as it would 20 s later.
    func forgetAnchorBackfillGap() { lastAnchorBackfillAt = nil }

    /// Called after a foreground delay. Reads only existing local pins/identity;
    /// no registration, new identity, roster fetch, or key recovery.
    func backfillAnchorReceipts() async {
        // 1115s: automatic; not again within 20 s of the last pass.
        guard anchorReceiptForeground, !anchorReceiptBackfillRunning,
              SharingForegroundGap.allows(since: lastAnchorBackfillAt) else { return }
        lastAnchorBackfillAt = Date()
        anchorReceiptBackfillRunning = true
        defer { anchorReceiptBackfillRunning = false }
        guard let accounts = try? secrets.accounts(prefix: "window:") else { return }
        for account in accounts {
            if Task.isCancelled { return }
            await publishAnchorReceipt(windowID: String(account.dropFirst("window:".count)))
        }
    }
    private func publishAnchorReceipt(windowID: String) async {
        guard anchorReceiptForeground, !Task.isCancelled, !anchorReceiptAttempts.contains(windowID) else { return }
        do {
            guard let id = try load(GroupDeviceIdentity.self, "identity"), id.registered, try !isRevoked(id),
                  let privateRoot = id.personPrivateKey else { return }
            let record = try local(windowID)
            // A staged but unaccepted invitation is not a recovered membership.
            guard let roster = try record.verified(), roster.roster.members.contains(where: { $0.personID == id.personID }) else { return }
            let environment: String
            switch endpoint.host {
            case "api.nekonomado.com": environment = "production"
#if DEBUG || INTERNAL_PRESENTATION
            case "api-staging.nekonomado.com", "neko-window-sharing-staging.nakanishisoya.workers.dev": environment = "staging"
#endif
            default: return
            }
            let account = "anchor-receipt:" + windowID
            let pendingAccount = "anchor-receipt-pending:" + windowID
            let receipt: GroupAnchorReceipt
            if let pending = try load(GroupAnchorReceipt.self, pendingAccount) {
                receipt = pending
            } else {
                receipt = try GroupAnchorReceipt.make(environment: environment, anchor: record.anchor,
                    root: Curve25519.Signing.PrivateKey(rawRepresentation: privateRoot))
                // App-private Keychain; this prefix is never published to the
                // share extension. Persist before any await/network operation.
                try save(receipt, pendingAccount, createOnly: true)
            }
            guard receipt.anchor == record.anchor,
                  receipt.verifies(root: id.personPublicKey, environment: environment, windowID: windowID) else { return }
            if let saved = try load(GroupAnchorReceipt.self, account), saved.anchor == receipt.anchor,
               saved.verifies(root: id.personPublicKey, environment: environment, windowID: windowID) { return }
            anchorReceiptAttempts.insert(windowID)
            struct Input: Encodable {
                let environment: String; let personId: String; let ownerPersonId: String
                let ownerPublicKey: String; let rootSignature: String
            }
            struct Reply: Decodable { let state: String; let windowID: String }
            let input = Input(environment: environment, personId: id.personID, ownerPersonId: receipt.anchor.ownerPersonID,
                ownerPublicKey: GroupWire.base64(receipt.anchor.ownerIdentityPublicKey), rootSignature: GroupWire.base64(receipt.rootSignature))
            let response = try GroupWire.decode(Reply.self, await raw("/v3/group-windows/\(windowID)/anchor-receipt",
                body: GroupWire.encode(input), identity: id))
            guard response.state == "stored", response.windowID == windowID else { return }
            try save(receipt, account)
        } catch {
            // Silent, bounded to one attempt per foreground session. The next
            // foreground retries the same persisted receipt, never new keys.
        }
    }

    init(endpoint: URL, namespace: String, ownerDisplayName: String = NSLocalizedString("自分", comment: ""), outboxDirectory: URL? = nil, recoveryEnabled: Bool = false) throws {
        self.endpoint = endpoint; self.recoveryEnabled = recoveryEnabled
        let privateStore = try GroupKeychainStore(namespace: namespace)
        self.revocations = privateStore
#if os(iOS) && !NEKO_SHARE_EXTENSION
        if Bundle.main.object(forInfoDictionaryKey: "GroupShareExtensionEnabled") as? String == "YES",
           let accessGroup = GroupShareAccess.accessGroup {
            // 11/21m: started in the background while locked, the installation
            // file cannot be read yet; the share copy opens after unlock
            // instead of staying off for this whole launch.
            self.secrets = GroupSharePublishingStore(original: privateStore, makeSnapshot: {
                guard let installation = try? GroupShareInstallation.prepareInHost() else { return nil }
                return GroupShareKeychain(namespace: namespace + "." + installation, accessGroup: accessGroup)
            })
        } else {
            self.secrets = privateStore
        }
#else
        self.secrets = privateStore
#endif
        self.transport = GroupURLSessionTransport(); self.ownerDisplayName = try GroupWire.name(ownerDisplayName)
        self.billingSigner = GroupHostBillingSigner()
        self.outboxDirectory = try Self.outboxURL(outboxDirectory, context: namespace + "|" + endpoint.absoluteString)
        self.operations = try GroupOperationStore(directory: self.outboxDirectory.appendingPathComponent("http-operations", isDirectory: true))
#if os(iOS) && !NEKO_SHARE_EXTENSION
        (self.secrets as? GroupSharePublishingStore)?.refreshSnapshot()
#endif
        _ = try GroupHTTPRequest.make(endpoint: endpoint, path: "/v3/group-identities/challenges", body: Data(), identity: nil)
    }
    // Test injection uses the same production signing/verification state machine.
    // 11/20: `revocations` nil keeps the marks next to `secrets`; a client over
    // a 機種変更 store passes the usual one, so every pair is looked up in one place.
    init(endpoint: URL, secrets: any GroupSecretStore, transport: any GroupHTTPTransport, ownerDisplayName: String = NSLocalizedString("自分", comment: ""), outboxDirectory: URL, billingSigner: any GroupBillingSigner = GroupHostBillingSigner(), recoveryEnabled: Bool = false,
         revocations: (any GroupSecretStore)? = nil) throws {
        self.endpoint = endpoint; self.recoveryEnabled = recoveryEnabled; self.secrets = secrets; self.transport = transport
        self.revocations = revocations ?? secrets
        self.ownerDisplayName = try GroupWire.name(ownerDisplayName)
        self.billingSigner = billingSigner
        self.outboxDirectory = try Self.outboxURL(outboxDirectory, context: endpoint.absoluteString)
        self.operations = try GroupOperationStore(directory: self.outboxDirectory.appendingPathComponent("http-operations", isDirectory: true))
        _ = try GroupHTTPRequest.make(endpoint: endpoint, path: "/v3/group-identities/challenges", body: Data(), identity: nil)
    }
#if !NEKO_SHARE_EXTENSION
    /// 11/19: the relay's recovery gate as last answered in this process.
    private var recoveryGate: GroupRecoveryServerGate { .shared }
    /// Proofs go only to a relay whose recovery gate answered open: a closed
    /// one refuses a roster that carries them. Not known yet: one probe with
    /// this person's key; a failed probe leaves the roster as before.
    private func recoveryServerOpen(identity: GroupDeviceIdentity, environment: String) async -> Bool {
        switch recoveryGate.state {
        case .on: return true
        case .off: return false
        case .unknown: break
        }
        guard let root = identity.personPrivateKey,
              let client = try? GroupRecoveryClient(endpoint: endpoint, environment: environment, root: root,
                  transport: transport, journal: GroupRecoveryNoStore(), enabled: true) else { return false }
        try? await client.probe()
        return recoveryGate.state == .on
    }
    private var recoveryEnvironment: String? {
        switch endpoint.host {
        case "api.nekonomado.com": return "production"
#if DEBUG || INTERNAL_PRESENTATION
        // 11/19: never in the App Store build (it talks only to production).
        case "api-staging.nekonomado.com", "neko-window-sharing-staging.nakanishisoya.workers.dev", "recovery.invalid": return "staging"
#endif
        default: return nil
        }
    }
#endif
    private func recoveryBoundaries(packet: SignedGroupRoster, anchor: GroupTrustAnchor,
        previous: VerifiedGroupRoster?, identity: GroupDeviceIdentity, newAdmissions: Set<String> = []) async throws -> [GroupParticipationBoundary]? {
#if !NEKO_SHARE_EXTENSION
        guard recoveryEnabled, let environment = recoveryEnvironment,
              await recoveryServerOpen(identity: identity, environment: environment) else { return nil }
        let next = try GroupRosterVerifier.verify(packet, anchor: anchor, previous: previous)
        var old: [GroupParticipationBoundary] = []
        if previous != nil {
            let provider = try GroupRecoveryProviderClient(endpoint: endpoint, environment: environment, secrets: secrets, transport: transport, enabled: true)
            // Closed since: the roster goes as it did before (no proofs).
            do { old = try await provider.pending(windowID: next.roster.windowID).participationProofs }
            catch GroupRecoveryClient.Failure.serverDisabled { return nil }
        }
        return try next.roster.members.compactMap { member in
            if newAdmissions.contains(member.personID) || previous?.roster.members.contains(where: { $0.personID == member.personID }) != true {
                return try GroupParticipationBoundary.forNewAdmission(head: next, environment: environment,
                    personID: member.personID, signerID: identity.deviceID, key: identity.signingKey)
            }
            guard let previous, let proof = old.first(where: { $0.personID == member.personID }),
                  let verified = proof.verified(head: previous, environment: environment, personID: member.personID) else { return nil }
            return try GroupParticipationBoundary.carry(verified, previous: previous, next: next, signerID: identity.deviceID, key: identity.signingKey)
        }
#else
        return nil
#endif
    }
#if !NEKO_SHARE_EXTENSION
    private var recoveryWindowAttempts: [String: Date] = [:]
    private func recoverAfterLoad(_ windows: [GroupWindow]) async {
        guard let window = windows.min(by: {
            let left = recoveryWindowAttempts[$0.id] ?? .distantPast
            let right = recoveryWindowAttempts[$1.id] ?? .distantPast
            return left == right ? $0.id < $1.id : left < right
        }) else { return }
        await recoverAfterLoad(window)
    }
    private func recoverAfterLoad(_ window: GroupWindow) async {
        // 11/19: the relay said its recovery gate is closed: nothing more this launch.
        guard recoveryEnabled, recoveryGate.state != .off, !recoveryRunning, anchorReceiptForeground,
              SharingForegroundGap.allows(since: lastRecoveryAt), let environment = recoveryEnvironment else { return }
        recoveryRunning = true; lastRecoveryAt = Date(); recoveryWindowAttempts[window.id] = lastRecoveryAt; defer { recoveryRunning = false }
        await SharingPersonAction.automatic {
            do {
                let provider = try GroupRecoveryProviderClient(endpoint: endpoint, environment: environment,
                    secrets: secrets, transport: transport, enabled: true)
                _ = try await provider.advanceAutomatically(window: window)
            } catch { /* Existing foreground/read schedule retries; never a new loop. */ }
        }
    }
#endif

    private static func outboxURL(_ supplied: URL?, context: String) throws -> URL {
        if let supplied {
            guard supplied.isFileURL else { throw GroupClientError.invalidResponse }; return supplied
        }
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { throw GroupClientError.unavailable }
        return root.appendingPathComponent("GroupTransport-v3", isDirectory: true)
            .appendingPathComponent(GroupWire.base64(GroupCanonical.hash(Data(context.utf8))), isDirectory: true)
            .appendingPathComponent("outbox", isDirectory: true)
    }
    private func load<T: Decodable>(_ type: T.Type, _ account: String) throws -> T? {
#if DEBUG || INTERNAL_PRESENTATION
        let started = ProcessInfo.processInfo.systemUptime
        defer { GroupListMeasurement.current?.recordStorage(seconds: ProcessInfo.processInfo.systemUptime - started) }
#endif
        guard let bytes = try (account.hasPrefix("op:") ? operations : secrets).read(account) else { return nil }
        return try GroupWire.decode(type, bytes)
    }
    private func save<T: Encodable>(_ value: T, _ account: String, createOnly: Bool = false) throws {
        try (account.hasPrefix("op:") ? operations : secrets).write(GroupWire.encode(value), account: account, createOnly: createOnly)
    }
    private func identity() throws -> GroupDeviceIdentity {
        if let current = try load(GroupDeviceIdentity.self, "identity") { return current }
        if try secrets.read("device-link") != nil { throw GroupClientError.authenticationRequired }
        // A new explicit identity must not reuse an accepted deletion receipt
        // belonging to the identity that was removed. Preserve that old receipt.
        if let deletion = try identityDeletion(), deletion.acceptedAt != nil {
            try save(deletion, "identity-deletion-history:" + deletion.operationID.uuidString.lowercased())
            try secrets.remove(Self.deletionAccount)
        }
        let proposed = GroupDeviceIdentity.firstDevice()
        do { try save(proposed, "identity", createOnly: true); return proposed }
        catch GroupClientError.idempotencyConflict {
            guard let winner = try load(GroupDeviceIdentity.self, "identity") else { throw GroupClientError.authenticationRequired }
            return winner
        }
    }
    private func raw(_ path: String, body: Data?, identity: GroupDeviceIdentity?, billingAccountID: String? = nil) async throws -> Data {
        var request = try GroupHTTPRequest.make(endpoint: endpoint, path: path, body: body, identity: identity)
        if let billingAccountID {
            guard path == GroupHostBillingSigner.path, let body, identity != nil else { throw GroupClientError.invalidResponse }
            let headers = try billingSigner.headers(endpoint: endpoint, accountID: billingAccountID, body: body)
            let names: Set<String> = ["Neko-Billing-Protocol-Version", "Neko-Billing-Account-ID", "Neko-Billing-Key-ID",
                "Neko-Billing-Timestamp", "Neko-Billing-Nonce", "Neko-Billing-Signature"]
            guard Set(headers.keys) == names, headers["Neko-Billing-Account-ID"] == billingAccountID,
                  headers["Neko-Billing-Protocol-Version"] == "1" else { throw GroupClientError.invalidResponse }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        }
#if DEBUG || INTERNAL_PRESENTATION
        let trace = GroupListMeasurement.current
        let started = ProcessInfo.processInfo.systemUptime
        var outcome = "失敗"
        defer { trace?.recordRequest(path: path, seconds: ProcessInfo.processInfo.systemUptime - started, outcome: outcome) }
#endif
        do {
            let reply = try await transport.send(request, maximumBytes: 1_048_576)
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "HTTP \(reply.status)"
#endif
            // 11/20: taken off by another iPhone of the same person: the mark
            // first; the reply then fails as any 401 does.
            if let pair = GroupDeviceRevocation.pair(reply, request: request, identity: identity, endpoint: endpoint) {
                try revoked(pair)
            }
            return try GroupHTTPRequest.check(reply)
        } catch is CancellationError {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "中断"
#endif
            throw CancellationError()
        }
    }
    private func registeredIdentity() async throws -> GroupDeviceIdentity {
        let value = try identity()
        // 11/20: a pair the relay said was taken off never signs, registers
        // or is replaced by itself (startFreshAfterRevocation: the person's tap only).
        if try isRevoked(value) { throw GroupClientError.authenticationRequired }
        if value.registered { return value }
        if let registrationTask { return try await registrationTask.value }
        let task = Task { try await self.register(value) }
        registrationTask = task
        defer { registrationTask = nil }
        return try await task.value
    }

    /// Family sharing reuses the registered app person/device, not photo-room
    /// membership. Only the host's explicitly enabled family factory calls it.
    func hasExistingIdentity() throws -> Bool {
        guard try secrets.read("identity") != nil else { return false }
        // 11/20: a device taken off is no identity to open with.
        return try !usualRevoked()
    }

    // MARK: 11/20 A device taken off by another iPhone of the same person

    private func isRevoked(_ identity: GroupDeviceIdentity) throws -> Bool {
        try GroupDeviceRevocation.isMarked(identity, in: revocations)
    }

    /// The usual identity is marked (Keychain only, no network).
    func usualRevoked() throws -> Bool {
        guard let current = try load(GroupDeviceIdentity.self, "identity") else { return false }
        return try isRevoked(current)
    }

    /// The relay said `pair` was taken off. The mark first; then, only when it
    /// is the pair this client uses now, what was verified for it is let go
    /// (a late answer about an earlier pair changes nothing shown).
    private func revoked(_ pair: GroupDeviceRevocation.Pair) throws {
        try GroupDeviceRevocation.mark(pair, in: revocations)
        guard let current = try load(GroupDeviceIdentity.self, "identity"), current.personID == pair.personID,
              (try? current.deviceID) == pair.deviceID else { return }
        forgetShown()
    }

    private func forgetShown() {
        verifiedWindows.removeAll(); verifiedListEntries.removeAll(); recentWindows = nil
        photoMetadata.removeAll(); historicalRosters.removeAll()
    }

    /// 11/20: only from the person's own 作る or 参加 (まど: GroupWindowView,
    /// GroupJoinModel; the notebook: 作る and joining by invitation), never by
    /// itself. After the relay said this iPhone's device was taken off, the
    /// person starts fresh: a new person and device, exactly as on an iPhone
    /// with no identity (identity()). The identity taken off, its person key
    /// included, is set aside (`identity-revoked:`) and never used by itself
    /// again; its mark stays. Coming back as that person is 機種変更's alone
    /// (its root is offered there: setAsideRoots). What waits to be sent for
    /// the old pair stays with it. Returns whether a fresh start was made.
    @discardableResult
    func startFreshAfterRevocation() throws -> Bool {
        guard let current = try load(GroupDeviceIdentity.self, "identity"), try isRevoked(current) else { return false }
        let old = try current.deviceID
        try save(current, Self.setAsidePrefix + old)
        try secrets.remove("registration-request")
        // The billing connection was the old person's; the new one connects itself.
        try secrets.remove("billing-connection")
        try secrets.remove("identity")
        registrationTask = nil
        forgetShown()
        _ = try identity()
        return true
    }

    /// Where startFreshAfterRevocation keeps an identity taken off.
    static let setAsidePrefix = "identity-revoked:"

    /// 11/20: the person keys of the identities set aside in `store` (the
    /// usual one), for 機種変更's candidates; Keychain only.
    static func setAsideRoots(in store: any GroupSecretStore) throws -> [Data] {
        var roots: [Data] = []
        for account in try store.accounts(prefix: setAsidePrefix) {
            guard let bytes = try store.read(account),
                  let root = try? GroupWire.decode(GroupDeviceIdentity.self, bytes).personPrivateKey,
                  !roots.contains(root) else { continue }
            roots.append(root)
        }
        return roots
    }

    /// 11/19: the person of the usual identity, without creating one.
    func existingPersonID() throws -> String? {
        try load(GroupDeviceIdentity.self, "identity")?.personID
    }

    /// 11/19: the device of the usual identity, without creating one.
    func existingDeviceID() throws -> String? {
        try load(GroupDeviceIdentity.self, "identity")?.deviceID
    }

    func familyNotebookIdentity() async throws -> GroupDeviceIdentity {
        try await registeredIdentity()
    }

    /// 11/20: `notebookIdentity` is the identity the family notebook uses
    /// (FamilyNotebookIdentityChoice's recovered one after 機種変更); nil
    /// reads with this client's usual identity, as before.
    func familyPhotoReportReplies(as notebookIdentity: GroupDeviceIdentity? = nil) async throws -> [FamilyPhotoReportReply] {
        guard let identity = try notebookIdentity ?? load(GroupDeviceIdentity.self, "identity"), identity.registered,
              try !isRevoked(identity) else {
            throw GroupClientError.authenticationRequired
        }
        struct Page: Decodable { let schemaVersion: Int; let replies: [FamilyPhotoReportReply] }
        let data = try await raw("/v3/family-notebooks/report-replies", body: nil, identity: identity)
        let page = try GroupWire.decode(Page.self, data)
        guard page.schemaVersion == 1, page.replies.count <= 100,
              Set(page.replies.map(\.receiptNumber)).count == page.replies.count else {
            throw GroupClientError.invalidResponse
        }
        for reply in page.replies {
            _ = try GroupWire.bytes(reply.receiptNumber, count: 16)
            guard reply.receivedAt > 0 else { throw GroupClientError.invalidResponse }
        }
        return page.replies
    }

    private func register(_ initial: GroupDeviceIdentity) async throws -> GroupDeviceIdentity {
        var value = initial
        var body = try secrets.read("registration-request")
        // 11/21e: a request kept from an earlier try (its challenge lasts five minutes).
        let kept = body != nil
        if body == nil {
            guard let root = value.personPrivateKey else { throw GroupClientError.authenticationRequired }
            let input = try GroupAPIModel.IdentityChallengeInput(signingPublicKey: value.signingKey.publicKey.rawRepresentation,
                hpkePublicKey: value.agreementKey.publicKey.rawRepresentation)
            let challenge = try GroupWire.decode(GroupAPIModel.Challenge.self,
                await raw("/v3/group-identities/challenges", body: GroupWire.encode(input), identity: nil))
            let op = UUID().uuidString.lowercased()
            let transcript = try GroupCanonical.fields(["NW3.IDENTITY", "3", op, challenge.challengeID, challenge.challenge, String(challenge.expiresAt)].map(GroupCanonical.text)
                + [value.personPublicKey, value.signingKey.publicKey.rawRepresentation, value.agreementKey.publicKey.rawRepresentation])
            let payload = try GroupAPIModel.IdentityInput(operationID: op, challengeID: challenge.challengeID, personPublicKey: value.personPublicKey,
                signingPublicKey: value.signingKey.publicKey.rawRepresentation, hpkePublicKey: value.agreementKey.publicKey.rawRepresentation,
                personSignature: Curve25519.Signing.PrivateKey(rawRepresentation: root).signature(for: transcript), deviceSignature: value.signingKey.signature(for: transcript))
            body = try GroupWire.encode(payload)
            try secrets.write(body!, account: "registration-request", createOnly: false)
        }
        let reply: GroupAPIModel.IdentityReply
        do { reply = try GroupWire.decode(GroupAPIModel.IdentityReply.self, await raw("/v3/group-identities", body: body, identity: nil)) }
        catch GroupClientError.invitationExpired {
            // A definite expired, uncommitted challenge can be replaced on the
            // next explicit attempt. Never discard keys or infer a new person.
            try secrets.remove("registration-request")
            // 11/21e: a kept request whose challenge ran out is made again at
            // once with the same keys (once: the fresh one is not kept).
            if kept { return try await register(initial) }
            throw GroupClientError.authenticationRequired
        }
        guard reply.personID == value.personID, reply.deviceID == (try value.deviceID), reply.state == "registered" else { throw GroupClientError.invalidResponse }
        value.registered = true; try save(value, "identity"); try secrets.remove("registration-request")
        return value
    }
    private func signed<T: Encodable>(_ path: String, _ input: T) async throws -> Data {
        let id = try await registeredIdentity()
        return try await raw(path, body: GroupWire.encode(input), identity: id)
    }
    private func pending(_ operationID: UUID, intent: String) throws -> GroupPendingHTTP? {
        guard let stored = try load(GroupPendingHTTP.self, "op:" + operationID.uuidString.lowercased()) else { return nil }
        guard stored.intentHash == GroupCanonical.hash(Data(intent.utf8)), stored.operationID == operationID else { throw GroupClientError.idempotencyConflict }
        return stored
    }
    private func mutation(operationID: UUID, intent: String, path: String, body: Data, billingAccountID: String? = nil,
                          preserveBody: Bool = false, validateResponse: ((Data) throws -> Void)? = nil) async throws -> Data {
        guard !inFlight.contains(operationID) else { throw GroupClientError.unavailable }
        inFlight.insert(operationID); defer { inFlight.remove(operationID) }
        var operation: GroupPendingHTTP
        if let stored = try pending(operationID, intent: intent) {
            guard stored.path == path else { throw GroupClientError.idempotencyConflict }
            operation = stored
        } else {
            operation = .init(operationID: operationID, path: path, body: body, intentHash: GroupCanonical.hash(Data(intent.utf8)), createdAt: Date(), response: nil)
            try save(operation, "op:" + operationID.uuidString.lowercased(), createOnly: true)
        }
        if let response = operation.response { try validateResponse?(response); return response }
        // Server mutation receipts last 48 hours. Beyond that horizon, blindly
        // retrying an unknown result could repeat a completed action. Keep the
        // local body/copy for explicit reconciliation; never invent a new ID.
        guard Date().timeIntervalSince(operation.createdAt) < 172_800 else { throw GroupClientError.unavailable }
        let id = try await registeredIdentity()
        // Exact original body, fresh timestamp/nonce/signature. A failed request
        // keeps its payload in Keychain for an explicit retry with the same ID.
        let response = try await raw(path, body: operation.body, identity: id, billingAccountID: billingAccountID)
        guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              object["operationId"] as? String == operationID.uuidString.lowercased() else { throw GroupClientError.invalidResponse }
        try validateResponse?(response)
        operation.response = response
        if !preserveBody { operation.body = Data() }
        try save(operation, "op:" + operationID.uuidString.lowercased())
        return response
    }
    private func local(_ windowID: String) throws -> GroupLocalWindow {
        guard GroupCanonical.validID(windowID), let value = try load(GroupLocalWindow.self, "window:" + windowID),
              value.anchor.windowID == windowID, !value.left, value.closed != true,
              !closedWindows.contains(windowID) else { throw GroupClientError.notMember }
        return value
    }
    private func pin(_ anchor: GroupTrustAnchor) throws {
        if let existing = try load(GroupLocalWindow.self, "window:" + anchor.windowID) {
            guard existing.anchor == anchor else { throw GroupProtocolError.invalidSignature }
        } else { try save(GroupLocalWindow.empty(anchor: anchor), "window:" + anchor.windowID, createOnly: true) }
    }
    private func saveCheckpoint(_ packet: SignedGroupRoster, verified: VerifiedGroupRoster) throws {
        var current = try local(verified.roster.windowID)
        guard verified.roster.revision >= current.pinnedRevision,
              verified.roster.revision != current.pinnedRevision || current.pinnedHash == verified.hash else { throw GroupProtocolError.staleRevision }
        current.packet = packet; current.pinnedRevision = verified.roster.revision; current.pinnedHash = verified.hash
        current.rosterHashes[String(verified.roster.revision)] = verified.hash
        try save(current, "window:" + verified.roster.windowID)
    }
    private func page<T: Decodable>(_ type: T.Type, path: String) async throws -> [T] {
        var cursor: String?, values: [T] = [], seen = Set<String>()
        for _ in 0..<32 {
            let reply = try GroupWire.decode(GroupAPIModel.Page<T>.self, await signed(path, GroupAPIModel.ListInput(after: cursor)))
            guard reply.items.count <= 50 else { throw GroupClientError.invalidResponse }
            values += reply.items
            guard let next = reply.next else { return values }
            guard next.utf8.count <= 1024, seen.insert(next).inserted else { throw GroupClientError.invalidResponse }
            cursor = next
        }
        throw GroupClientError.unavailable
    }

    func windows() async throws -> [GroupWindow] {
        // Merely opening the tab never creates or registers another person.
        guard try load(GroupDeviceIdentity.self, "identity") != nil else { return [] }
        // 11/20: taken off by another iPhone of the same person: the existing
        // "no windows", without a call.
        if try usualRevoked() { forgetShown(); return [] }
#if DEBUG || INTERNAL_PRESENTATION
        GroupListMeasurement.current?.enteredClient()
#endif
        do {
            // The signed list request still checks current person AND device
            // membership on the relay. Never display cached entries on failure.
            let items = try await page(GroupAPIModel.WindowItem.self, path: "/v3/group-windows/list")
            let ids = Set(items.map(\.windowID))
            guard items.count <= 10, ids.count == items.count else { throw GroupClientError.invalidResponse }
            verifiedListEntries = verifiedListEntries.filter { ids.contains($0.key) }
            verifiedWindows = verifiedWindows.filter { ids.contains($0.key) }
            let identity = try await registeredIdentity()
            var result: [GroupWindow] = []
            var unreadable = Set<String>()
            var reasons: [String: String] = [:]
            try await withThrowingTaskGroup(of: (String, GroupWindow?, String?).self) { group in
                for item in items where !closedWindows.contains(item.windowID) {
                    group.addTask { try await self.readListedWindow(item, identity: identity) }
                }
                for try await (id, window, reason) in group {
                    if let window { result.append(window) }
                    if let reason { unreadable.insert(id); reasons[id] = reason }
                }
            }
            unreadableWindows = unreadable
            unreadableReasonCodes = reasons
            // Fetch every immutable-ID page before changing display order.
            // Arrival dates come only from photos already received on this phone.
            var received: [String: Date] = [:]
#if os(iOS) && !NEKO_SHARE_EXTENSION
            for window in result {
                received[window.id] = await GroupWindowLocalPhotoStore.shared.entries(windowID: window.id)
                    .map(\.createdAt).max()
            }
#endif
            let created = Dictionary(uniqueKeysWithValues: items.map { ($0.windowID, $0.createdAt) })
            let sorted = result.sorted {
                GroupWindowListOrder.precedes(id: $0.id, received: received[$0.id], created: created[$0.id] ?? nil,
                    otherID: $1.id, otherReceived: received[$1.id], otherCreated: created[$1.id] ?? nil)
            }
            recentWindows = (Date(), sorted)
#if !NEKO_SHARE_EXTENSION
            if recoveryEnabled { Task { await self.recoverAfterLoad(sorted) } }
#endif
            return sorted
        } catch {
            verifiedListEntries.removeAll()
            recentWindows = nil
            throw error
        }
    }

    private func readListedWindow(_ item: GroupAPIModel.WindowItem, identity: GroupDeviceIdentity) async throws
        -> (String, GroupWindow?, String?) {
        let id = item.windowID
        do {
            if let cached = try cachedListWindow(item, identity: identity) {
                verifiedWindows[id] = cached
                return (id, cached, nil)
            }
            let fresh = try await window(id: id)
            guard fresh.revision >= (item.revision ?? 0), fresh.keyEpoch >= (item.keyEpoch ?? 0) else {
                throw GroupClientError.invalidResponse
            }
            return (id, fresh, nil)
        } catch let error where Self.concernsOneWindow(error) {
            verifiedWindows.removeValue(forKey: id)
            verifiedListEntries.removeValue(forKey: id)
            let left = (try? load(GroupLocalWindow.self, "window:" + id))?.left == true
            return (id, nil, left ? nil : Self.reasonCode(error))
        }
    }

    /// 11/20: a failure of one window's own records (its roster, pin, names or
    /// fields), not of the connection or this iPhone's identity.
    static func concernsOneWindow(_ error: Error) -> Bool {
        if error is GroupProtocolError || error is DecodingError || error is CryptoKitError { return true }
        switch error as? GroupClientError {
        case .some(.invalidResponse), .some(.notMember): return true
        default: return false
        }
    }
    func unreadableWindowIDs() -> Set<String> { unreadableWindows }
    func unreadableReasons() -> [String: String] { unreadableReasonCodes }

    /// 11/22: a short code for an error: its type and its case number (the
    /// bridged NSError code), never its text or a value from the relay.
    /// Shown only in test builds.
    nonisolated static func reasonCode(_ error: Error) -> String {
        "\(type(of: error))#\((error as NSError).code)"
    }

    /// 12/26: only the relay's exact word on a paused window counts; any
    /// other value is as if the field were absent.
    static func firstPhotoAvailable(status: GroupDeliveryStatus?, field: String?) -> Bool? {
        status == .paused && field == "available" ? true : nil
    }

    /// The relay's delivery fields, bound to the verified roster's owner.
    /// 11/20: a value only a newer relay sends is kept as `unknown` (sending
    /// waits until the app is updated), never trusted, never failing the list.
    static func deliveryPolicy(status: GroupDeliveryStatus?, reason: GroupDeliveryReason?, owner: String?,
                               isOwner: (String) -> Bool) throws -> (GroupDeliveryStatus?, GroupDeliveryReason?, String?) {
        switch (status, reason, owner) {
        case (nil, nil, nil): return (nil, nil, nil)
        case (.active?, .ownerPlus?, let owner?), (.paused?, .ownerPlusRequired?, let owner?):
            guard isOwner(owner) else { throw GroupClientError.invalidResponse }
            return (status, reason, owner)
        case (_?, _?, let owner?) where status == .unknown || reason == .unknown:
            guard isOwner(owner) else { throw GroupClientError.invalidResponse }
            return (.unknown, .unknown, owner)
        default: throw GroupClientError.invalidResponse
        }
    }

    /// The list read within the last 20 s (1115s), else a fresh read.
    private func recentOrFreshWindows() async throws -> [GroupWindow] {
        if let recentWindows, Date().timeIntervalSince(recentWindows.at) < SharingForegroundGap.seconds {
            return recentWindows.windows
        }
        return try await windows()
    }
    private func cachedListWindow(_ item: GroupAPIModel.WindowItem, identity: GroupDeviceIdentity) throws -> GroupWindow? {
#if DEBUG || INTERNAL_PRESENTATION
        let started = ProcessInfo.processInfo.systemUptime
        var outcome = "不採用・検証エラー"
        defer { GroupListMeasurement.current?.recordCache(outcome, seconds: ProcessInfo.processInfo.systemUptime - started) }
#endif
        guard let entry = verifiedListEntries[item.windowID] else {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "不採用・検証済みデータなし"
#endif
            return nil
        }
        let stored = try local(item.windowID), cached = entry.window
        if let pin = stored.nameCheckpoint,
           pin.rosterRevision != cached.revision || pin.nameRevision != (cached.nameRevision ?? pin.nameRevision)
            || pin.ciphertextHash != GroupCanonical.hash(entry.encryptedName) {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "不採用・名前の確認済み版の変更"
#endif
            return nil
        }
        // Keep every authorization/key/pin check. Only the diagnostic reason is new.
        guard item.rotationRequired == false, cached.state == .active else {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "不採用・鍵更新待ちまたは旧応答"
#endif
            return nil
        }
        guard item.revision == cached.revision, item.keyEpoch == cached.keyEpoch,
              item.encryptedName == entry.encryptedName else {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "不採用・版／鍵世代／名前の変更または欠落"
#endif
            return nil
        }
        guard item.myParticipantID == cached.myParticipantID, item.myRole == cached.myRole,
              identity.personID == entry.personID, try identity.deviceID == entry.deviceID else {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "不採用・本人／端末／役割の不一致"
#endif
            return nil
        }
        guard stored.pinnedRevision == cached.revision, stored.pinnedHash == entry.rosterHash,
              stored.minimumAdmissionRevision <= cached.revision,
              let savedKey = stored.keys[String(cached.keyEpoch)], savedKey.count == 32,
              GroupCanonical.hash(savedKey) == entry.keyHash else {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = "不採用・保存済みの版／鍵の不一致"
#endif
            return nil
        }
        var current = cached
        // Payment can change independently of the roster. Only the fresh list
        // supplies policy, and its owner must belong to the verified snapshot.
        let policy = try Self.deliveryPolicy(status: item.deliveryStatus, reason: item.deliveryReason,
            owner: item.ownerParticipantID) { owner in
                cached.members.contains(where: { $0.id == owner && $0.role == .owner && $0.state == .active })
            }
        current.deliveryStatus = policy.0
        current.deliveryReason = policy.1
        current.ownerParticipantID = policy.2
        current.firstPhotoAvailable = Self.firstPhotoAvailable(status: policy.0, field: item.firstPhoto)
#if DEBUG || INTERNAL_PRESENTATION
        outcome = "採用"
#endif
        return current
    }
    func window(id windowID: String) async throws -> GroupWindow {
#if DEBUG || INTERNAL_PRESENTATION
        let trace = GroupListMeasurement.current
        let started = ProcessInfo.processInfo.systemUptime, networkBefore = trace?.snapshot().networkSeconds ?? 0
        defer {
            if let trace {
                trace.recordDetail(seconds: ProcessInfo.processInfo.systemUptime - started
                    - (trace.snapshot().networkSeconds - networkBefore))
            }
        }
#endif
        verifiedListEntries.removeValue(forKey: windowID)
        let identity = try await registeredIdentity(), stored = try local(windowID), path = "/v3/group-windows/" + windowID
        let myDeviceID = try identity.deviceID
        let reply = try GroupWire.decode(GroupAPIModel.WindowReply.self, await raw(path, body: nil, identity: identity))
        guard reply.window.windowID == windowID, reply.window.revision >= stored.pinnedRevision,
              reply.window.revision >= stored.minimumAdmissionRevision,
              reply.window.revision == reply.roster.roster.revision, reply.window.keyEpoch == reply.roster.roster.keyEpoch,
              reply.window.nameKeyEpoch == reply.window.keyEpoch, reply.window.nameRosterRevision == reply.window.revision else { throw GroupClientError.invalidResponse }
        var head = try stored.verified(), packet = stored.packet
        for _ in 0..<8 {
            if (head?.roster.revision ?? 0) == reply.window.revision { break }
            let chain = try GroupWire.decode(GroupAPIModel.RosterReply.self,
                await signed(path + "/rosters/list", GroupAPIModel.RosterInput(afterRevision: head?.roster.revision ?? 0)))
            guard !chain.items.isEmpty, chain.items.count <= 50 else { throw GroupClientError.invalidResponse }
            for next in chain.items where next.roster.revision <= reply.window.revision {
                head = try GroupRosterVerifier.verify(next, anchor: stored.anchor, previous: head); packet = next
                try saveCheckpoint(next, verified: head!)
            }
        }
        guard let head, let packet, head.roster.revision == reply.window.revision, head.hash == reply.rosterHash,
              head.hash == GroupCanonical.hash(try reply.roster.roster.canonicalBytes()),
              let me = head.device(id: try identity.deviceID), me.member.personID == identity.personID else { throw GroupClientError.notMember }
        // Billing status is delivered by the authenticated server, not inferred
        // from room age or the membership state. Bind its displayed owner to the
        // verified roster; legacy responses without all three fields stay unknown.
        let policy = try Self.deliveryPolicy(status: reply.window.deliveryStatus, reason: reply.window.deliveryReason,
            owner: reply.window.ownerParticipantID) { owner in
                head.roster.members.contains(where: { $0.participantID == owner && $0.role == .owner })
            }
        var record = try local(windowID)
        let key: SymmetricKey
        if let saved = record.keys[String(head.roster.keyEpoch)] {
            guard saved.count == 32 else { throw GroupClientError.invalidResponse }; key = SymmetricKey(data: saved)
        } else {
            let fetched = try GroupWire.decode(GroupAPIModel.KeyReply.self, await raw(path + "/keys/" + String(head.roster.keyEpoch), body: nil, identity: identity))
            guard fetched.roster == packet else { throw GroupClientError.invalidResponse }
            key = try GroupHPKE.unwrap(fetched.envelopeForThisDevice, deviceID: identity.deviceID, agreementKey: identity.agreementKey, roster: head)
            record = try local(windowID)
            record.keys[String(head.roster.keyEpoch)] = key.withUnsafeBytes { Data($0) }
            try save(record, "window:" + windowID)
        }
        let rows = try await page(GroupAPIModel.MemberRow.self, path: path + "/members/list")
        guard Set(rows.map(\.id)).count == rows.count else { throw GroupClientError.invalidResponse }
        var members: [GroupMember] = []
        for member in head.roster.members {
            guard let row = rows.first(where: { $0.id == member.participantID }), row.personID == member.personID,
                  row.role.rawValue == member.role.rawValue else { throw GroupClientError.invalidResponse }
            let name = try GroupNameCrypto.openMember(row.encryptedDisplayName, participantID: member.participantID,
                state: row.state, key: key, roster: head)
            members.append(.init(id: member.participantID, personID: member.personID, displayName: name, role: row.role, state: row.state,
                devices: member.devices.enumerated().map { index, device in
                    let isThisDevice = device.id == myDeviceID
                    return .init(id: device.id, displayName: isThisDevice ? NSLocalizedString("このiPhone", comment: "") : "iPhone \(index + 1)", isThisDevice: isThisDevice)
                }))
        }
        let name = try GroupNameCrypto.open(reply.window.encryptedName, slot: "window", key: key, roster: head)
        try verifyAndPinName(reply.window, roster: head)
        let result = GroupWindow(id: windowID, name: name, revision: head.roster.revision, keyEpoch: head.roster.keyEpoch,
            myParticipantID: me.member.participantID, myRole: GroupRole(rawValue: me.member.role.rawValue)!,
            state: reply.window.rotationRequired ? .rotationRequired : .active, members: members,
            deliveryStatus: policy.0, deliveryReason: policy.1,
            ownerParticipantID: policy.2, nameRevision: reply.window.nameRevision,
            firstPhotoAvailable: Self.firstPhotoAvailable(status: policy.0, field: reply.window.firstPhoto))
#if os(iOS)
        if !GroupDeliverySuggestions.canDeliver(result) { GroupDeliverySuggestions.remove(windowID) }
#endif
        verifiedWindows[windowID] = result
        verifiedWindowAt[windowID] = Date()
        verifiedListEntries[windowID] = .init(window: result, encryptedName: reply.window.encryptedName,
            rosterHash: head.hash, keyHash: GroupCanonical.hash(key.withUnsafeBytes { Data($0) }),
            personID: identity.personID, deviceID: myDeviceID)
#if !NEKO_SHARE_EXTENSION
        Task { await self.publishAnchorReceipt(windowID: windowID) }
#if !NEKO_SHARE_EXTENSION
        if recoveryEnabled { Task { await self.recoverAfterLoad(result) } }
#endif
#endif
        return result
    }

    private func verifyAndPinName(_ metadata: GroupAPIModel.WindowReply.Metadata, roster: VerifiedGroupRoster) throws {
        let nameRevision = metadata.nameRevision ?? 0
        guard (0...9_007_199_254_740_991).contains(nameRevision) else { throw GroupClientError.invalidResponse }
        let hash = GroupCanonical.hash(metadata.encryptedName)
        if nameRevision == 0 {
            guard metadata.nameProof == nil else { throw GroupClientError.invalidResponse }
        } else {
            guard let proof = metadata.nameProof, proof.nameRevision == nameRevision,
                  UUID(uuidString: proof.operationID)?.uuidString.lowercased() == proof.operationID,
                  let signer = roster.device(id: proof.signerDeviceID), signer.member.role == .owner,
                  proof.signature.count == 64,
                  try Curve25519.Signing.PublicKey(rawRepresentation: signer.device.signingPublicKey).isValidSignature(proof.signature,
                    for: GroupManagementCanonical.rename(windowID: metadata.windowID, revision: roster.roster.revision,
                        keyEpoch: roster.roster.keyEpoch, rosterHash: roster.hash, nameRevision: nameRevision,
                        operationID: proof.operationID, ciphertextHash: hash)) else { throw GroupClientError.invalidResponse }
        }
        var stored = try local(metadata.windowID)
        guard stored.pinnedRevision == roster.roster.revision else { throw GroupClientError.invalidResponse }
        if let pin = stored.nameCheckpoint {
            guard pin.rosterRevision <= roster.roster.revision else { throw GroupClientError.invalidResponse }
            if pin.rosterRevision == roster.roster.revision {
                // Turning management OFF removes the optional proof fields,
                // not the current name. Accept only the exact already-pinned
                // ciphertext and retain its counter for later re-enablement.
                if metadata.nameRevision == nil {
                    guard hash == pin.ciphertextHash else { throw GroupClientError.invalidResponse }
                    return
                }
                guard nameRevision >= pin.nameRevision,
                      nameRevision != pin.nameRevision || hash == pin.ciphertextHash else { throw GroupClientError.invalidResponse }
                if nameRevision == pin.nameRevision { return }
            }
        }
        stored.nameCheckpoint = .init(rosterRevision: roster.roster.revision, nameRevision: nameRevision, ciphertextHash: hash)
        try save(stored, "window:" + metadata.windowID)
    }

    private func material(roster: GroupRoster, names: [String: String], windowName: String, identity: GroupDeviceIdentity,
                          previous: VerifiedGroupRoster?, anchor: GroupTrustAnchor) throws -> GroupAPIModel.CreateInput {
        let packet = try GroupRosterVerifier.sign(roster, deviceID: identity.deviceID, privateKey: identity.signingKey)
        let verified = try GroupRosterVerifier.verify(packet, anchor: anchor, previous: previous), key = SymmetricKey(size: .bits256)
        let envelopes = try roster.members.flatMap(\.devices).map {
            try GroupHPKE.wrap(roomKey: key, for: $0.id, roster: verified, signerID: identity.deviceID, signingKey: identity.signingKey)
        }
        var encrypted: [String: Data] = [:]
        for member in roster.members {
            guard let text = names[member.participantID] else { throw GroupClientError.invalidResponse }
            encrypted[member.participantID] = try GroupNameCrypto.seal(text, slot: "member:" + member.participantID, key: key,
                roster: verified, signerID: identity.deviceID, signingKey: identity.signingKey)
        }
        return try .init(operationID: "", packet: packet, envelopes: envelopes,
            encryptedName: GroupNameCrypto.seal(windowName, slot: "window", key: key, roster: verified, signerID: identity.deviceID, signingKey: identity.signingKey),
            encryptedMemberNames: encrypted)
    }

    func createWindow(name: String, operationID: UUID) async throws -> GroupWindow {
        let text = try GroupWire.name(name), intent = "create:" + GroupWire.base64(GroupCanonical.hash(Data(text.utf8)))
        // Preserve the old operation fingerprint and exact stored body so a
        // creation interrupted before this update can still be resumed.
        return try await createWindow(validatedName: text, creatorName: ownerDisplayName, operationID: operationID, intent: intent)
    }
    func createWindow(name: String, ownerDisplayName: String, operationID: UUID) async throws -> GroupWindow {
        let text = try GroupWire.name(name), creator = try GroupWire.name(ownerDisplayName)
        let context = try GroupCanonical.fields([GroupCanonical.text(text), GroupCanonical.text(creator)])
        let intent = "create-with-owner-name:" + GroupWire.base64(GroupCanonical.hash(context))
        return try await createWindow(validatedName: text, creatorName: creator, operationID: operationID, intent: intent)
    }
    private func createWindow(validatedName text: String, creatorName: String, operationID: UUID, intent: String) async throws -> GroupWindow {
        // 12/26: an iPhone with no membership account (Plus never started
        // here) asks as it is. The relay allows a person's first window and
        // answers owner_plus_required for the rest; nothing is inferred here.
        if try hasMembershipAccount() { try await connectExistingBillingAccount() }
        let path = "/v3/group-windows", identity = try await registeredIdentity()
        let body: Data
        if let stored = try pending(operationID, intent: intent) {
            if let response = stored.response {
                guard let id = try GroupWire.decode(GroupAPIModel.MutationReply.self, response).windowID else { throw GroupClientError.invalidResponse }
                return try await window(id: id)
            }
            body = stored.body
        } else {
#if os(iOS) && INTERNAL_PRESENTATION && !NEKO_SHARE_EXTENSION
            let windowID = OwnerTwoDeviceTrialConfiguration.current?.window ?? GroupWire.randomID()
#else
            let windowID = GroupWire.randomID()
#endif
            let participantID = GroupWire.randomID()
            let anchor = GroupTrustAnchor(windowID: windowID, ownerPersonID: identity.personID, ownerIdentityPublicKey: identity.personPublicKey)
            let member = try GroupRosterMember(participantID: participantID, personID: identity.personID, identityPublicKey: identity.personPublicKey,
                role: .owner, devices: [identity.certificate(windowID: windowID)])
            let roster = GroupRoster(windowID: windowID, revision: 1, keyEpoch: 1, previousHash: Data(repeating: 0, count: 32), ownerPersonID: identity.personID, members: [member])
            let data = try material(roster: roster, names: [participantID: creatorName], windowName: text, identity: identity, previous: nil, anchor: anchor)
            var input = GroupAPIModel.CreateInput(operationID: operationID.uuidString.lowercased(), packet: data.packet,
                envelopes: data.envelopes, encryptedName: data.encryptedName, encryptedMemberNames: data.encryptedMemberNames)
            input.participationProofs = try await recoveryBoundaries(packet: data.packet, anchor: anchor, previous: nil, identity: identity)
            body = try GroupWire.encode(input)
            try pin(anchor)
        }
        let result = try GroupWire.decode(GroupAPIModel.MutationReply.self, await mutation(operationID: operationID, intent: intent, path: path, body: body))
        guard result.operationID == operationID.uuidString.lowercased(), let id = result.windowID else { throw GroupClientError.invalidResponse }
        return try await window(id: id)
    }

    // Only the explicit create action invokes this; joining/reading/hearts stay
    // free. The server verifies both independent signatures and current Plus.
    private func hasMembershipAccount() throws -> Bool {
        do { _ = try billingSigner.accountID(endpoint: endpoint); return true }
        catch GroupClientError.authenticationRequired { return false }
    }

    /// 12/26: a first window is made before Plus, so its owner's membership
    /// account can come later (「このまどを続ける」). Ties it to this person once
    /// it exists. False where this iPhone has none, it is tied already, or
    /// the relay did not take it. 12/27: a relay that could not answer (busy,
    /// a limit) is asked again after a minute, on the next opening or
    /// 「Plusをもう一度確かめる」, so a window paid for does not stay stopped
    /// until the app restarts. Within that minute it is not asked again.
    func connectMembershipIfPresent() async -> Bool { await connectMembershipIfPresent(now: Date()) }
    func connectMembershipIfPresent(now: Date) async -> Bool {
        if let refused = membershipConnectionRefusedAt {
            let waited = now.timeIntervalSince(refused)
            if waited >= 0, waited < Self.membershipConnectionRetryInterval { return false }
        }
        guard (try? hasMembershipAccount()) == true else { return false }
        if let saved = try? load(GroupLocalBillingConnection.self, "billing-connection"), saved.connected { return false }
        do { try await connectExistingBillingAccount(); membershipConnectionRefusedAt = nil; return true }
        catch GroupClientError.offline { return false }
        catch { membershipConnectionRefusedAt = now; return false }
    }

    func connectExistingBillingAccount() async throws {
        let account = try billingSigner.accountID(endpoint: endpoint)
        guard let id = UUID(uuidString: account), id.uuidString.lowercased() == account else { throw GroupClientError.invalidResponse }
        let identity = try await registeredIdentity(), device = try identity.deviceID
        var connection: GroupLocalBillingConnection
        if let saved = try load(GroupLocalBillingConnection.self, "billing-connection") {
            guard saved.accountID == account, saved.personID == identity.personID, saved.deviceID == device else { throw GroupClientError.authenticationRequired }
            if saved.connected { return }
            connection = saved
        } else {
            connection = .init(operationID: UUID(), accountID: account, personID: identity.personID, deviceID: device, connected: false)
            try save(connection, "billing-connection", createOnly: true)
        }
        let body = try GroupWire.encode(GroupAPIModel.BillingConnection(operationID: connection.operationID.uuidString.lowercased(),
            billingAccountID: account, personID: identity.personID, deviceID: device))
        let response = try GroupWire.decode(GroupAPIModel.BillingConnectionReply.self,
            await mutation(operationID: connection.operationID, intent: "billing:\(account):\(identity.personID):\(device)",
                path: GroupHostBillingSigner.path, body: body, billingAccountID: account))
        guard response.personID == identity.personID, response.state == "connected" else { throw GroupClientError.invalidResponse }
        connection.connected = true; try save(connection, "billing-connection")
    }
}

@available(iOS 17.0, macOS 14.0, *)
extension ProductionGroupWindowClient {
    /// Start on an additional iPhone before creating a new person. The root
    /// public key is scanned from the existing phone, not inferred from Apple ID.
    func beginDeviceLink(sponsorRoot: Data, windowIDs: [String]) async throws -> GroupDeviceLinkOffer {
        guard sponsorRoot.count == 32, (1...10).contains(windowIDs.count), Set(windowIDs).count == windowIDs.count,
              windowIDs.allSatisfy({ GroupCanonical.validID($0) }) else { throw GroupClientError.invalidResponse }
        let signing: Curve25519.Signing.PrivateKey, agreement: Curve25519.KeyAgreement.PrivateKey
        if let old = try load(GroupDeviceIdentity.self, "identity") {
            guard !old.registered, old.personPrivateKey == nil, old.personPublicKey == sponsorRoot else { throw GroupClientError.idempotencyConflict }
            signing = try old.signingKey; agreement = try old.agreementKey
        } else if let draft = try load(GroupLocalDeviceLink.self, "device-link") {
            guard draft.offer.personPublicKey == sponsorRoot else { throw GroupClientError.idempotencyConflict }
            signing = try .init(rawRepresentation: draft.signingPrivateKey); agreement = try .init(rawRepresentation: draft.agreementPrivateKey)
        } else { signing = .init(); agreement = .init() }
        let challenge = try GroupWire.decode(GroupAPIModel.Challenge.self, await raw("/v3/group-identities/challenges",
            body: GroupWire.encode(GroupAPIModel.IdentityChallengeInput(signingPublicKey: signing.publicKey.rawRepresentation,
                hpkePublicKey: agreement.publicKey.rawRepresentation)), identity: nil))
        let initial = GroupDeviceLinkOffer(expectedPersonID: GroupWire.base64(GroupCanonical.hash(sponsorRoot)), personPublicKey: sponsorRoot,
            windowIDs: windowIDs, operationID: UUID().uuidString.lowercased(), challengeID: challenge.challengeID, challenge: challenge.challenge,
            expiresAt: challenge.expiresAt, signingPublicKey: signing.publicKey.rawRepresentation, hpkePublicKey: agreement.publicKey.rawRepresentation, deviceSignature: Data())
        let offer = GroupDeviceLinkOffer(expectedPersonID: initial.expectedPersonID, personPublicKey: sponsorRoot, windowIDs: windowIDs,
            operationID: initial.operationID, challengeID: initial.challengeID, challenge: initial.challenge, expiresAt: initial.expiresAt,
            signingPublicKey: initial.signingPublicKey, hpkePublicKey: initial.hpkePublicKey,
            deviceSignature: try signing.signature(for: initial.transcript(personPublicKey: sponsorRoot)))
        try save(GroupLocalDeviceLink(offer: offer, signingPrivateKey: signing.rawRepresentation, agreementPrivateKey: agreement.rawRepresentation), "device-link")
        return offer
    }
    /// Explicit confirmation on the first/root-holding phone. No private root
    /// is exported; this does NOT admit the new phone into any window.
    func approveDeviceLink(_ offer: GroupDeviceLinkOffer) async throws -> GroupDeviceLinkApproval {
        let identity = try await registeredIdentity()
        guard let root = identity.personPrivateKey, offer.expectedPersonID == identity.personID, offer.personPublicKey == identity.personPublicKey,
              offer.expiresAt > Int(Date().timeIntervalSince1970), (1...10).contains(offer.windowIDs.count),
              Set(offer.windowIDs).count == offer.windowIDs.count,
              try Curve25519.Signing.PublicKey(rawRepresentation: offer.signingPublicKey).isValidSignature(offer.deviceSignature,
                for: offer.transcript(personPublicKey: identity.personPublicKey)) else { throw GroupClientError.authenticationRequired }
        let rootKey = try Curve25519.Signing.PrivateKey(rawRepresentation: root)
        let deviceID = try GroupWire.base64(GroupCanonical.hash(GroupCanonical.fields([offer.signingPublicKey, offer.hpkePublicKey])))
        var certificates: [String: Data] = [:]
        for windowID in offer.windowIDs {
            _ = try local(windowID)
            let device = GroupRosterDevice(id: deviceID, signingPublicKey: offer.signingPublicKey, hpkePublicKey: offer.hpkePublicKey, personAuthorization: Data())
            certificates[windowID] = try rootKey.signature(for: device.authorizationBytes(windowID: windowID, personID: identity.personID))
        }
        return try .init(offer: offer, personPublicKey: identity.personPublicKey,
            personSignature: rootKey.signature(for: offer.transcript(personPublicKey: identity.personPublicKey)), windowCertificates: certificates)
    }
    func completeDeviceLink(_ approval: GroupDeviceLinkApproval) async throws {
        guard let draft = try load(GroupLocalDeviceLink.self, "device-link"), draft.offer == approval.offer,
              approval.personPublicKey == draft.offer.personPublicKey,
              GroupWire.base64(GroupCanonical.hash(approval.personPublicKey)) == draft.offer.expectedPersonID,
              Set(approval.windowCertificates.keys) == Set(draft.offer.windowIDs),
              try Curve25519.Signing.PublicKey(rawRepresentation: approval.personPublicKey).isValidSignature(approval.personSignature,
                for: draft.offer.transcript(personPublicKey: approval.personPublicKey)) else { throw GroupProtocolError.invalidSignature }
        let identity = GroupDeviceIdentity(personPrivateKey: nil, personPublicKey: approval.personPublicKey,
            signingPrivateKey: draft.signingPrivateKey, agreementPrivateKey: draft.agreementPrivateKey, windowCertificates: approval.windowCertificates, registered: false)
        guard try identity.signingKey.publicKey.rawRepresentation == draft.offer.signingPublicKey,
              try identity.agreementKey.publicKey.rawRepresentation == draft.offer.hpkePublicKey else { throw GroupClientError.invalidResponse }
        for windowID in draft.offer.windowIDs { _ = try identity.certificate(windowID: windowID) }
        if let old = try load(GroupDeviceIdentity.self, "identity") {
            guard old.personPrivateKey == nil, old.signingPrivateKey == identity.signingPrivateKey,
                  old.agreementPrivateKey == identity.agreementPrivateKey, old.personPublicKey == identity.personPublicKey else { throw GroupClientError.idempotencyConflict }
            if old.registered { try secrets.remove("device-link"); return }
        }
        let input = GroupAPIModel.IdentityInput(operationID: draft.offer.operationID, challengeID: draft.offer.challengeID,
            personPublicKey: approval.personPublicKey, signingPublicKey: draft.offer.signingPublicKey, hpkePublicKey: draft.offer.hpkePublicKey,
            personSignature: approval.personSignature, deviceSignature: draft.offer.deviceSignature)
        try save(identity, "identity"); try secrets.write(GroupWire.encode(input), account: "registration-request", createOnly: false)
        _ = try await registeredIdentity(); try secrets.remove("device-link")
    }

    /// Called by Claude's Universal Link receiver after explicit user intent.
    /// The fragment is kept only in app-private Keychain, never a server query.
    func stageInvitation(url: URL) throws -> String {
        let capability = try GroupInvitationCapability(url: url)
        try pin(.init(windowID: capability.windowID, ownerPersonID: GroupWire.base64(GroupCanonical.hash(capability.ownerRoot)),
                      ownerIdentityPublicKey: capability.ownerRoot))
        if let existing = try load(GroupInvitationCapability.self, "invite:" + capability.invitationID) {
            guard existing.windowID == capability.windowID, existing.privateKey == capability.privateKey,
                  existing.ownerRoot == capability.ownerRoot else { throw GroupProtocolError.invalidSignature }
        } else { try save(capability, "invite:" + capability.invitationID) }
        return capability.invitationID
    }
    func createInvitation(windowID: String, operation: GroupOperation) async throws -> GroupInvitation {
        // 11/26: the window is read once for the whole link (it was read
        // three times, one after another, before the link showed).
        let current = try await window(id: windowID)
        if let existing = try await reusableInvitation(windowID: windowID, current: current) { return existing }
        let intent = "invite:\(windowID):\(operation.expectedRevision)"
        var secret = try load(GroupLocalInvitation.self, "invite-op:" + operation.id.uuidString.lowercased())
        if secret == nil {
            guard current.canManage else { throw GroupClientError.ownerRequired }
            guard current.state == .active, !current.isDeliveryStopped else { throw GroupSubscriptionError.windowPaused }
            guard current.revision == operation.expectedRevision else { throw GroupClientError.staleRevision(current: current.revision) }
            secret = .init(windowID: windowID, operationID: operation.id, privateKey: Curve25519.Signing.PrivateKey().rawRepresentation,
                           invitationID: nil, expiresAt: nil)
            try save(secret!, "invite-op:" + operation.id.uuidString.lowercased(), createOnly: true)
        }
        guard var secret, secret.windowID == windowID, secret.operationID == operation.id else { throw GroupClientError.idempotencyConflict }
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: secret.privateKey)
        let payload = GroupAPIModel.InviteInput(operationID: operation.id.uuidString.lowercased(), expectedRevision: operation.expectedRevision,
                                                proofPublicKey: privateKey.publicKey.rawRepresentation)
        let reply = try GroupWire.decode(GroupAPIModel.InviteReply.self, await mutation(operationID: operation.id, intent: intent,
            path: "/v3/group-windows/\(windowID)/invitations", body: GroupWire.encode(payload)))
        guard reply.operationID == operation.id.uuidString.lowercased(), reply.revision == operation.expectedRevision else { throw GroupClientError.invalidResponse }
        var capability = GroupInvitationCapability(windowID: windowID, invitationID: reply.invitationID, privateKey: secret.privateKey,
            ownerRoot: try local(windowID).anchor.ownerIdentityPublicKey, expiresAt: Date(timeIntervalSince1970: TimeInterval(reply.expiresAt)))
        let inviter = current.members.first { $0.id == current.myParticipantID }?.displayName ?? NSLocalizedString("まどを作った人", comment: "")
        capability.contextCiphertext = try GroupInvitationContext(windowName: current.name, inviterName: inviter)
            .seal(secret: capability.privateKey, windowID: windowID, invitationID: capability.invitationID, owner: capability.ownerRoot)
        secret.invitationID = reply.invitationID; secret.expiresAt = capability.expiresAt
        try save(secret, "invite-op:" + operation.id.uuidString.lowercased()); try save(capability, "invite:" + reply.invitationID)
        try save(true, "owner-invite:" + reply.invitationID)
        var invitations = try load([String: String].self, "owner-invitation-index") ?? [:]
        invitations[windowID] = reply.invitationID; try save(invitations, "owner-invitation-index")
        return .init(id: reply.invitationID, windowID: windowID, expiresAt: capability.expiresAt, revoked: false,
                     shareText: try capability.shareURL().absoluteString)
    }
    func revokeInvitation(id: String, windowID: String, operation: GroupOperation) async throws {
        guard GroupCanonical.validID(id), GroupCanonical.validID(windowID) else { throw GroupClientError.invalidResponse }
        let payload = GroupAPIModel.Mutation(operationID: operation.id.uuidString.lowercased(), expectedRevision: operation.expectedRevision)
        _ = try await mutation(operationID: operation.id, intent: "revoke:\(windowID):\(id):\(operation.expectedRevision)",
            path: "/v3/group-windows/\(windowID)/invitations/\(id)/revoke", body: GroupWire.encode(payload))
        try secrets.remove("invite:" + id)
    }
    func apply(invitationID: String, displayName: String, operationID: UUID) async throws -> GroupJoinRequest {
        guard let capability = try load(GroupInvitationCapability.self, "invite:" + invitationID), capability.invitationID == invitationID
        else { throw GroupClientError.invitationExpired }
        let identity = try await registeredIdentity()
        if let prior = try await resumableJoin(invitationID: invitationID) { return prior }
        var attempts = try load([String: GroupJoinAttempt].self, "join-attempts") ?? [:]
        let attempt: GroupJoinAttempt
        if let saved = attempts[invitationID] {
            guard saved.personID == identity.personID, saved.deviceID == (try identity.deviceID),
                  saved.windowID == capability.windowID else { throw GroupProtocolError.invalidSignature }
            // 11/21e: a name typed again after a try that never reached the
            // relay (nothing kept to resend) replaces the first one. A kept
            // request is resent as it was, so the relay never sees two names.
            if let typed = try? GroupWire.name(displayName), typed != saved.displayName,
               try pending(saved.operationID, intent: Self.applyIntent(invitationID, saved.displayName)) == nil {
                attempt = .init(invitationID: invitationID, windowID: capability.windowID, personID: identity.personID,
                    deviceID: try identity.deviceID, operationID: operationID, displayName: typed)
                attempts[invitationID] = attempt; try save(attempts, "join-attempts")
            } else {
                attempt = saved
            }
        } else {
            attempt = .init(invitationID: invitationID, windowID: capability.windowID, personID: identity.personID,
                deviceID: try identity.deviceID, operationID: operationID, displayName: try GroupWire.name(displayName))
            attempts[invitationID] = attempt; try save(attempts, "join-attempts")
        }
        let name = attempt.displayName, operationID = attempt.operationID
        let intent = Self.applyIntent(invitationID, name)
        let path = "/v3/group-windows/\(capability.windowID)/join-requests", body: Data
        let resent: Bool
        if let stored = try pending(operationID, intent: intent) { body = stored.body; resent = true }
        else {
            resent = false
            guard capability.expiresAt > Date() else { throw GroupClientError.invitationExpired }
            let challenge: GroupAPIModel.JoinChallenge
            do {
                challenge = try GroupWire.decode(GroupAPIModel.JoinChallenge.self, await signed("/v3/group-windows/\(capability.windowID)/invitation-challenges",
                    GroupAPIModel.InvitationInput(invitationID: invitationID)))
            } catch GroupClientError.notMember {
                // 11/21e: the relay no longer has this link (deleted): said as a
                // link that cannot be used, not as "not a member".
                throw GroupClientError.invitationRevoked
            }
            let ownerID = GroupWire.base64(GroupCanonical.hash(capability.ownerRoot))
            guard challenge.ownerIdentityPublicKey == capability.ownerRoot, challenge.ownerPersonID == ownerID else { throw GroupProtocolError.invalidSignature }
            let device = try identity.certificate(windowID: capability.windowID)
            let encrypted = try GroupNameCrypto.sealJoin(name, windowID: capability.windowID, invitationID: invitationID, personID: identity.personID,
                deviceID: identity.deviceID, ownerPersonID: ownerID, ownerRoot: capability.ownerRoot, ownerDevices: challenge.ownerDevices, signingKey: identity.signingKey)
            let transcript = try GroupCanonical.fields(["NW3.JOIN", "3", capability.windowID, invitationID, challenge.challengeID, challenge.challenge,
                String(challenge.expiresAt), operationID.uuidString.lowercased(), identity.personID, identity.deviceID].map(GroupCanonical.text)
                + [GroupCanonical.hash(encrypted), device.personAuthorization])
            let payload = try GroupAPIModel.JoinInput(operationID: operationID.uuidString.lowercased(), invitationID: invitationID, challengeID: challenge.challengeID,
                personID: identity.personID, candidateDeviceID: identity.deviceID, encryptedDisplayName: encrypted, personAuthorization: device.personAuthorization,
                inviteProof: Curve25519.Signing.PrivateKey(rawRepresentation: capability.privateKey).signature(for: transcript),
                deviceSignature: identity.signingKey.signature(for: transcript))
            body = try GroupWire.encode(payload)
        }
        let reply: GroupAPIModel.JoinReply
        do { reply = try GroupWire.decode(GroupAPIModel.JoinReply.self, await mutation(operationID: operationID, intent: intent, path: path, body: body)) }
        catch GroupClientError.invitationExpired {
            // The challenge inside a stored body lasts five minutes. A request
            // built offline must not be resent forever as that same expired
            // body: drop it, so the next try (the link itself may still be
            // valid) starts from a fresh challenge.
            try? operations.remove("op:" + operationID.uuidString.lowercased())
            attempts.removeValue(forKey: invitationID); try? save(attempts, "join-attempts")
            // 11/21e: only the kept request's challenge ran out; the link itself
            // is still good. Asked again at once with a fresh challenge (once:
            // a fresh request is not `resent`), instead of saying the link expired.
            if resent, capability.expiresAt > Date() {
                return try await apply(invitationID: invitationID, displayName: displayName, operationID: UUID())
            }
            throw GroupClientError.invitationExpired
        }
        guard reply.windowID == capability.windowID, reply.invitationID == invitationID, reply.personID == identity.personID,
              reply.candidateDeviceID == (try identity.deviceID) else { throw GroupClientError.invalidResponse }
        let result = GroupJoinRequest(id: reply.requestID, invitationID: invitationID, personID: identity.personID, candidateDeviceID: try identity.deviceID,
            displayName: name, verificationPhrase: GroupWire.phrase(identity.personPublicKey), expiresAt: Date(timeIntervalSince1970: TimeInterval(reply.expiresAt)),
            state: reply.state, admissionPaused: reply.state == .pending ? reply.admissionPaused : false)
        try save(GroupLocalJoin(windowID: capability.windowID, request: result), "join:" + reply.requestID)
        var joins = try load([String: String].self, "join-index") ?? [:]
        joins[invitationID] = reply.requestID; try save(joins, "join-index")
        attempts.removeValue(forKey: invitationID); try save(attempts, "join-attempts")
        return result
    }
    private static func applyIntent(_ invitationID: String, _ name: String) -> String {
        "apply:\(invitationID):" + GroupWire.base64(GroupCanonical.hash(Data(name.utf8)))
    }
    func resumableJoin(invitationID: String) async throws -> GroupJoinRequest? {
        let actor = try identity()
        let index = try load([String: String].self, "join-index") ?? [:]
        let accounts = Set(try secrets.accounts(prefix: "join:") + index.values.map { "join:" + $0 })
        for account in accounts.sorted() {
            guard let saved = try load(GroupLocalJoin.self, account), saved.request.invitationID == invitationID else { continue }
            guard saved.request.personID == actor.personID, saved.request.candidateDeviceID == (try actor.deviceID) else { throw GroupProtocolError.invalidSignature }
            if [.pending, .approved].contains(saved.request.state) {
                let current = try await joinStatus(requestID: saved.request.id)
                if [.pending, .approved].contains(current.state) { return current }
            }
            // Resolved historical requests do not block a new explicit join.
            continue
        }
        return nil
    }
    private func ownsInvitation(_ cap: GroupInvitationCapability) throws -> Bool {
        if try secrets.read("owner-invite:" + cap.invitationID) != nil { return true }
        // Recover existing, locally created links without treating a staged guest link as authority.
        for account in try secrets.accounts(prefix: "invite-op:") {
            if let old = try load(GroupLocalInvitation.self, account), old.windowID == cap.windowID,
               old.invitationID == cap.invitationID, old.privateKey == cap.privateKey {
                try save(true, "owner-invite:" + cap.invitationID); return true
            }
        }
        return false
    }
    func reusableInvitation(windowID: String) async throws -> GroupInvitation? {
        try await reusableInvitation(windowID: windowID, current: try await window(id: windowID))
    }
    func reusableInvitation(windowID: String, current: GroupWindow) async throws -> GroupInvitation? {
        guard current.canManage, current.state == .active, !current.isDeliveryStopped else { return nil }
        let index = try load([String: String].self, "owner-invitation-index") ?? [:]
        let accounts = Set(try secrets.accounts(prefix: "invite:") + [index[windowID]].compactMap { $0 }.map { "invite:" + $0 })
        for account in accounts.sorted() {
            guard let cap = try load(GroupInvitationCapability.self, account), cap.windowID == windowID, cap.expiresAt > Date() else { continue }
            // Only invitations made by this owner iPhone are reshared. A staged guest link is never an owner authority.
            guard try ownsInvitation(cap) else { continue }
            let status = try GroupWire.decode(GroupAPIModel.InvitationStatus.self,
                await signed("/v3/group-windows/\(windowID)/invitations/status", GroupAPIModel.InvitationInput(invitationID: cap.invitationID)))
            guard status.invitationID == cap.invitationID, status.proofPublicKey == (try Curve25519.Signing.PrivateKey(rawRepresentation: cap.privateKey).publicKey.rawRepresentation),
                  status.expiresAt == Int(cap.expiresAt.timeIntervalSince1970) else { throw GroupProtocolError.invalidSignature }
            guard status.revokedAt == nil, status.expiresAt > status.serverNow else { continue }
            return .init(id: cap.invitationID, windowID: windowID, expiresAt: cap.expiresAt, revoked: false,
                         shareText: try cap.shareURL().absoluteString)
        }
        return nil
    }
    private func verifyAutomaticAdmission(_ row: GroupAPIModel.PendingJoin, windowID: String) throws {
        guard let cap = try load(GroupInvitationCapability.self, "invite:" + row.invitationID), try ownsInvitation(cap) else { throw GroupProtocolError.invalidSignature }
        try GroupAdmissionProofVerifier.verify(row, capability: cap, windowID: windowID)
    }
    func reconcileAdmissions() async throws -> [GroupAdmissionResult] {
        guard !reconcilingAdmissions else { return [] }
        reconcilingAdmissions = true; defer { reconcilingAdmissions = false }
        var results = try load([GroupAdmissionResult].self, "admission-results") ?? []
        func remember(_ result: GroupAdmissionResult) throws {
            if !results.contains(where: { $0.id == result.id }) { results.append(result) }
            results = Array(results.suffix(100)); try save(results, "admission-results")
        }
        var approvals = try load([String: GroupAdmissionResult].self, "auto-approval-index") ?? [:]
        for (requestID, result) in approvals {
            do {
                guard let row = try load(GroupAPIModel.PendingJoin.self, "candidate:\(result.windowID):\(requestID)"),
                      let op = try load(GroupOperation.self, "auto-approve:" + requestID) else { continue }
                let current = try await window(id: result.windowID)
                if current.activeMembers.contains(where: { $0.personID == row.personID && $0.devices.contains(where: { $0.id == row.candidateDeviceID }) }) {
                    try remember(result); approvals.removeValue(forKey: requestID)
                } else if current.canManage, current.state == .active, !current.isDeliveryStopped {
                    // Reuse the exact persisted HTTP body on response loss; server CAS/pause checks remain authoritative.
                    _ = try await approve(requestID: requestID, windowID: result.windowID, operation: op)
                    try remember(result); approvals.removeValue(forKey: requestID)
                }
            } catch GroupClientError.staleRevision { try? secrets.remove("auto-approve:" + requestID); approvals.removeValue(forKey: requestID) }
            catch GroupClientError.requestNotPending { approvals.removeValue(forKey: requestID) }
            catch GroupClientError.invitationExpired { approvals.removeValue(forKey: requestID) }
            catch GroupClientError.invitationRevoked { approvals.removeValue(forKey: requestID) }
            catch { continue }
        }
        try save(approvals, "auto-approval-index")
        // Retry even an application whose response was lost before its request ID was saved.
        let attempts = try load([String: GroupJoinAttempt].self, "join-attempts") ?? [:]
        for attempt in attempts.values {
            if Task.isCancelled { break }
            do { _ = try await apply(invitationID: attempt.invitationID, displayName: attempt.displayName, operationID: attempt.operationID) }
            catch { continue }
        }
        let index = try load([String: String].self, "join-index") ?? [:]
        for account in Set(try secrets.accounts(prefix: "join:") + index.values.map { "join:" + $0 }).sorted() {
            if Task.isCancelled { break }
            do {
                guard let saved = try load(GroupLocalJoin.self, account), [.pending, .approved].contains(saved.request.state),
                      !results.contains(where: { $0.id == saved.request.id && $0.joinedLocally }) else { continue }
                let request = try await joinStatus(requestID: saved.request.id)
                if request.state == .approved {
                    try remember(.init(id: request.id, windowID: saved.windowID, displayName: request.displayName, joinedLocally: true))
                }
            } catch { continue }
        }
        // 11/21e: a window waiting for its key after someone left goes on first.
        var listed = try await windows()
        let renewedKeys = await renewPendingKeys(listed: listed)
        if !renewedKeys.isEmpty {
            listed = listed.map { item in renewedKeys.first(where: { $0.id == item.id }) ?? item }
        }
        for item in listed where item.canManage && item.state == .active && !item.isDeliveryStopped {
            if Task.isCancelled { break }
            do {
                for request in try await pendingRequests(windowID: item.id) where request.admissionPaused != true {
                    if Task.isCancelled { break }
                    do {
                        guard let candidate = try load(GroupAPIModel.PendingJoin.self, "candidate:\(item.id):\(request.id)") else { continue }
                        try verifyAutomaticAdmission(candidate, windowID: item.id)
                        let current = try await window(id: item.id)
                        guard current.canManage, current.state == .active, !current.isDeliveryStopped,
                              current.memberCount < 6 || current.activeMembers.contains(where: { $0.personID == request.personID }) else { continue }
                        let key = "auto-approve:" + request.id
                        let op = try load(GroupOperation.self, key) ?? GroupOperation(expectedRevision: current.revision)
                        try save(op, key)
                        approvals[request.id] = .init(id: request.id, windowID: item.id, displayName: request.displayName, joinedLocally: false)
                        try save(approvals, "auto-approval-index")
                        do {
                            _ = try await approve(requestID: request.id, windowID: item.id, operation: op)
                            try remember(.init(id: request.id, windowID: item.id, displayName: request.displayName, joinedLocally: false))
                            approvals.removeValue(forKey: request.id); try save(approvals, "auto-approval-index")
                        } catch GroupClientError.staleRevision { try secrets.remove(key) }
                    } catch { continue }
                }
            } catch { continue }
        }
        return results
    }
    func hasLocalGroupState() throws -> Bool {
        guard try secrets.read("identity") != nil, try !usualRevoked() else { return false }
        return !(try secrets.accounts(prefix: "window:")).isEmpty
    }
    /// Notification routes are hints only. No route can pin a new window or import a key.
    func acceptsNotification(windowID: String, requestID: String?, kind: String) throws -> Bool {
        if try usualRevoked() { return false }
        if kind == "join_approved" {
            guard let requestID, let saved = try load(GroupLocalJoin.self, "join:" + requestID) else { return false }
            let currentPerson = try identity().personID
            return saved.windowID == windowID && saved.request.personID == currentPerson
        }
        guard let record = try load(GroupLocalWindow.self, "window:" + windowID), !record.left, record.closed != true,
              let roster = try record.verified(),
              let member = roster.roster.members.first(where: { $0.personID == (try? identity().personID) }) else { return false }
        return kind != "join_requested" || member.role == .owner
    }
    func updatePushSubscriptions(deviceToken: Data?, environment: String) async throws {
        struct Registration: Codable { let digest: Data; let environment: String; let renewAt: Date; var language: String? }
        // 1115s: the admission check just read the list; use that read.
        let windows = try await recentOrFreshWindows()
        var scopes = Set(windows.map { $0.id + "/push-subscription" })
        let joins = try load([String: String].self, "join-index") ?? [:]
        for account in Set(try secrets.accounts(prefix: "join:") + joins.values.map { "join:" + $0 }) {
            if let saved = try load(GroupLocalJoin.self, account), [.pending, .approved].contains(saved.request.state), saved.request.expiresAt > Date() {
                scopes.insert(saved.windowID + "/join-push-subscription")
            }
        }
        for scope in scopes.sorted() {
            if Task.isCancelled { return }
            do {
                let cache = "push-registration:" + scope
                if let deviceToken {
                    let language = GroupHTTPRequest.notificationLanguage
                    let digest = GroupCanonical.hash(deviceToken)
                    if let saved = try load(Registration.self, cache), saved.digest == digest,
                       saved.environment == environment, saved.language == language, saved.renewAt > Date() { continue }
                    let op = UUID()
                    _ = try await signed("/v3/group-windows/" + scope,
                        GroupAPIModel.PushInput(operationID: op.uuidString.lowercased(), token: deviceToken, environment: environment, language: nil))
                    try save(Registration(digest: digest, environment: environment, renewAt: Date().addingTimeInterval(3600), language: language), cache)
                } else {
                    _ = try await signed("/v3/group-windows/" + scope + "/remove", GroupAPIModel.PushRemoval(operationID: UUID().uuidString.lowercased()))
                    try secrets.remove(cache)
                }
            } catch { continue } // Push is optional; registration must never block admission.
        }
    }
    func joinStatus(requestID: String) async throws -> GroupJoinRequest {
        guard var saved = try load(GroupLocalJoin.self, "join:" + requestID) else { throw GroupClientError.requestNotPending }
        let reply = try GroupWire.decode(GroupAPIModel.JoinReply.self, await signed("/v3/group-windows/\(saved.windowID)/join-status",
            GroupAPIModel.JoinStatusInput(requestID: requestID)))
        guard reply.requestID == requestID, reply.personID == saved.request.personID, reply.candidateDeviceID == saved.request.candidateDeviceID,
              reply.windowID == saved.windowID, reply.invitationID == saved.request.invitationID else { throw GroupClientError.invalidResponse }
        saved.request.state = reply.state
        saved.request.admissionPaused = reply.state == .pending ? reply.admissionPaused : false
        try save(saved, "join:" + requestID)
        if reply.state == .approved {
            guard var record = try load(GroupLocalWindow.self, "window:" + saved.windowID), let revision = reply.resultRevision,
                  revision >= record.minimumAdmissionRevision else { throw GroupClientError.invalidResponse }
            record.left = false; record.minimumAdmissionRevision = max(record.minimumAdmissionRevision, revision)
            try save(record, "window:" + saved.windowID)
            _ = try await window(id: saved.windowID)
        }
        return saved.request
    }
    func pendingRequests(windowID: String) async throws -> [GroupJoinRequest] {
        try await pendingRequests(windowID: windowID, current: try await window(id: windowID))
    }
    func pendingRequests(windowID: String, current: GroupWindow) async throws -> [GroupJoinRequest] {
        let identity = try identity()
        guard current.canManage else { throw GroupClientError.ownerRequired }
        let rows = try await page(GroupAPIModel.PendingJoin.self, path: "/v3/group-windows/\(windowID)/join-requests/list")
        guard rows.count <= 100, Set(rows.map(\.id)).count == rows.count else { throw GroupClientError.invalidResponse }
        var result: [GroupJoinRequest] = []
        for row in rows {
            guard row.personID == GroupWire.base64(GroupCanonical.hash(row.identityPublicKey)),
                  row.candidateDeviceID == GroupWire.base64(GroupCanonical.hash(try GroupCanonical.fields([row.signingPublicKey, row.hpkePublicKey])))
            else { throw GroupProtocolError.invalidSignature }
            let device = GroupRosterDevice(id: row.candidateDeviceID, signingPublicKey: row.signingPublicKey, hpkePublicKey: row.hpkePublicKey, personAuthorization: row.personAuthorization)
            guard try Curve25519.Signing.PublicKey(rawRepresentation: row.identityPublicKey).isValidSignature(row.personAuthorization,
                for: device.authorizationBytes(windowID: windowID, personID: row.personID)) else { throw GroupProtocolError.invalidSignature }
            let name = try GroupNameCrypto.openJoin(row.encryptedDisplayName, windowID: windowID, invitationID: row.invitationID,
                personID: row.personID, deviceID: row.candidateDeviceID, candidateSigningKey: row.signingPublicKey,
                ownerDeviceID: identity.deviceID, agreementKey: identity.agreementKey)
            try save(row, "candidate:\(windowID):\(row.id)")
            result.append(.init(id: row.id, invitationID: row.invitationID, personID: row.personID, candidateDeviceID: row.candidateDeviceID,
                displayName: name, verificationPhrase: GroupWire.phrase(row.identityPublicKey), expiresAt: Date(timeIntervalSince1970: TimeInterval(row.expiresAt)),
                state: row.state, admissionPaused: row.state == .pending ? row.admissionPaused : false))
        }
        return result
    }
    private func changeMembership(windowID: String, kind: String, targetID: String, operation: GroupOperation,
                                  candidate: GroupAPIModel.PendingJoin? = nil) async throws -> GroupWindow {
        guard GroupCanonical.validID(windowID), GroupCanonical.validID(targetID) else { throw GroupClientError.invalidResponse }
        let intent = "membership:\(windowID):\(kind):\(targetID):\(operation.expectedRevision)"
        let suffix = kind == "admit" ? "join-requests/\(targetID)/approve" : kind == "remove" ? "members/\(targetID)/remove" : kind == "addDevice" ? "devices/admit" : "rotate"
        let path = "/v3/group-windows/\(windowID)/" + suffix, body: Data
        if let stored = try pending(operation.id, intent: intent) { body = stored.body }
        else {
            let current = try await window(id: windowID), identity = try identity(), record = try local(windowID)
            guard current.canManage else { throw GroupClientError.ownerRequired }
            guard current.revision == operation.expectedRevision, let previous = try record.verified() else { throw GroupClientError.staleRevision(current: current.revision) }
            let activeIDs = Set(current.activeMembers.map(\.id))
            var members = previous.roster.members.filter { activeIDs.contains($0.participantID) }
            var names = Dictionary(uniqueKeysWithValues: current.activeMembers.map { ($0.id, $0.displayName) })
            if kind == "remove" {
                guard let member = members.first(where: { $0.participantID == targetID }), member.role != .owner else { throw GroupClientError.cannotRemoveOwner }
                members.removeAll { $0.participantID == targetID }; names.removeValue(forKey: targetID)
            } else if let candidate {
                let device = GroupRosterDevice(id: candidate.candidateDeviceID, signingPublicKey: candidate.signingPublicKey,
                    hpkePublicKey: candidate.hpkePublicKey, personAuthorization: candidate.personAuthorization)
                guard candidate.expiresAt > Int(Date().timeIntervalSince1970), candidate.state == .pending else { throw GroupClientError.invitationExpired }
                if let index = members.firstIndex(where: { $0.personID == candidate.personID }) {
                    let old = members[index]
                    members[index] = .init(participantID: old.participantID, personID: old.personID, identityPublicKey: old.identityPublicKey,
                        role: old.role, devices: old.devices + [device])
                } else {
                    let history = try await page(GroupAPIModel.MemberRow.self, path: "/v3/group-windows/\(windowID)/members/list")
                    let participant = history.first(where: { $0.personID == candidate.personID })?.id ?? GroupWire.randomID()
                    members.append(.init(participantID: participant, personID: candidate.personID, identityPublicKey: candidate.identityPublicKey, role: .member, devices: [device]))
                    names[participant] = try GroupNameCrypto.openJoin(candidate.encryptedDisplayName, windowID: windowID, invitationID: candidate.invitationID,
                        personID: candidate.personID, deviceID: candidate.candidateDeviceID, candidateSigningKey: candidate.signingPublicKey,
                        ownerDeviceID: identity.deviceID, agreementKey: identity.agreementKey)
                }
            }
            let roster = GroupRoster(windowID: windowID, revision: current.revision + 1, keyEpoch: current.keyEpoch + 1, previousHash: previous.hash,
                ownerPersonID: previous.roster.ownerPersonID, members: members)
            let material = try material(roster: roster, names: names, windowName: current.name, identity: identity, previous: previous, anchor: record.anchor)
            var input = GroupAPIModel.Transition(operationID: operation.id.uuidString.lowercased(), expectedRevision: operation.expectedRevision,
                kind: kind, targetID: targetID, packet: material.packet, envelopes: material.envelopes, encryptedName: material.encryptedName,
                encryptedMemberNames: material.encryptedMemberNames, personSponsorSignature: kind == "addDevice" ? candidate?.personAuthorization : nil)
            input.participationProofs = try await recoveryBoundaries(packet: material.packet, anchor: record.anchor, previous: previous, identity: identity,
                newAdmissions: Set(candidate.map { c in current.activeMembers.contains(where: { $0.personID == c.personID }) ? [] : [c.personID] } ?? []))
            body = try GroupWire.encode(input)
        }
        let reply = try GroupWire.decode(GroupAPIModel.MutationReply.self, await mutation(operationID: operation.id, intent: intent, path: path, body: body))
        guard reply.operationID == operation.id.uuidString.lowercased(), reply.revision == operation.expectedRevision + 1 else { throw GroupClientError.invalidResponse }
        return try await window(id: windowID)
    }
    func approve(requestID: String, windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        if try pending(operation.id, intent: "membership:\(windowID):admit:\(requestID):\(operation.expectedRevision)") != nil {
            return try await changeMembership(windowID: windowID, kind: "admit", targetID: requestID, operation: operation)
        }
        _ = try await pendingRequests(windowID: windowID)
        guard let row = try load(GroupAPIModel.PendingJoin.self, "candidate:\(windowID):\(requestID)") else { throw GroupClientError.requestNotPending }
        // Recheck the exact freshly loaded candidate that will receive the key; a preflight row is not authority.
        try verifyAutomaticAdmission(row, windowID: windowID)
        return try await changeMembership(windowID: windowID, kind: "admit", targetID: requestID, operation: operation, candidate: row)
    }
    func reject(requestID: String, windowID: String, operation: GroupOperation) async throws {
        guard GroupCanonical.validID(requestID), GroupCanonical.validID(windowID) else { throw GroupClientError.invalidResponse }
        _ = try await mutation(operationID: operation.id, intent: "reject:\(windowID):\(requestID):\(operation.expectedRevision)",
            path: "/v3/group-windows/\(windowID)/join-requests/\(requestID)/reject", body: GroupWire.encode(GroupAPIModel.Mutation(operationID: operation.id.uuidString.lowercased(), expectedRevision: operation.expectedRevision)))
    }
    func cancel(requestID: String, operationID: UUID) async throws {
        guard var saved = try load(GroupLocalJoin.self, "join:" + requestID) else { throw GroupClientError.requestNotPending }
        _ = try await mutation(operationID: operationID, intent: "cancel:\(requestID)", path: "/v3/group-windows/\(saved.windowID)/join-requests/\(requestID)/cancel",
            body: GroupWire.encode(GroupAPIModel.CancelInput(operationID: operationID.uuidString.lowercased())))
        saved.request.state = .cancelled; try save(saved, "join:" + requestID)
    }
    /// Extra phones must first submit a root-authorized request. No device is
    /// inferred from its display name or automatically given a historical key.
    func addDevice(participantID: String, windowID: String, displayName: String, operation: GroupOperation) async throws -> GroupWindow {
        _ = try GroupWire.name(displayName)
        let current = try await window(id: windowID)
        guard let member = current.members.first(where: { $0.id == participantID && $0.state == .active }) else { throw GroupClientError.notMember }
        let requests = try await pendingRequests(windowID: windowID).filter { $0.personID == member.personID }
        guard requests.count == 1 else { throw GroupClientError.requestNotPending }
        return try await approve(requestID: requests[0].id, windowID: windowID, operation: operation)
    }
    func removeMember(participantID: String, windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        try await changeMembership(windowID: windowID, kind: "remove", targetID: participantID, operation: operation)
    }
    func rotate(windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        try await changeMembership(windowID: windowID, kind: "rotate", targetID: windowID, operation: operation)
    }
    /// 11/21e: after someone leaves, the relay holds photos and hearts until
    /// the creator's iPhone renews the key. Every window this iPhone created
    /// is renewed here (coming to the front, the list, a notification), not
    /// only the one opened. Only the creator renews (`canManage`, and the
    /// signed roster is checked again in `changeMembership`). Nothing is sent
    /// for a window that is not waiting. A newer revision reads the window
    /// again, at most three tries. Failures stay quiet: the next pass retries.
    @discardableResult
    func renewPendingKeys(listed: [GroupWindow]? = nil) async -> [GroupWindow] {
        guard !renewingKeys else { return [] }
        renewingKeys = true; defer { renewingKeys = false }
        let candidates: [GroupWindow]
        if let listed { candidates = listed }
        else { guard let fresh = try? await recentOrFreshWindows() else { return [] }; candidates = fresh }
        var renewed: [GroupWindow] = []
        for item in candidates where item.canManage && item.state == .rotationRequired {
            if Task.isCancelled { break }
            if let window = await renewKey(windowID: item.id, revision: item.revision) { renewed.append(window) }
        }
        if !renewed.isEmpty { recentWindows = nil }
        return renewed
    }
    private func renewKey(windowID: String, revision: Int) async -> GroupWindow? {
        var expected = revision
        for _ in 0..<3 {
            if Task.isCancelled { return nil }
            do {
                return try await rotate(windowID: windowID, operation: GroupOperation(expectedRevision: expected))
            } catch GroupClientError.staleRevision {
                // Another pass (or the open window) may have renewed it already.
                guard let latest = try? await window(id: windowID) else { return nil }
                guard latest.canManage, latest.state == .rotationRequired else {
                    return latest.state == .active ? latest : nil
                }
                // 11/21s: the same revision again means this iPhone's own
                // roster could not be read, not a newer one: retrying spends
                // calls on every pass and cannot succeed. The next pass asks again.
                guard latest.revision != expected else { return nil }
                expected = latest.revision
            } catch {
                return nil
            }
        }
        return nil
    }
    func renameWindow(windowID: String, name: String, expectedNameRevision: Int,
                      operation: GroupOperation) async throws -> GroupWindow {
        let text: String
        do { text = try GroupWire.name(name) } catch { throw GroupWindowManagementError.invalidName }
        guard GroupCanonical.validID(windowID), operation.expectedRevision > 0,
              (0...9_007_199_254_740_990).contains(expectedNameRevision) else { throw GroupClientError.invalidResponse }
        guard managementInFlight.insert(operation.id).inserted else { throw GroupClientError.unavailable }
        defer { managementInFlight.remove(operation.id) }
        let intent = "rename:\(windowID):\(operation.expectedRevision):\(expectedNameRevision):" + GroupWire.base64(GroupCanonical.hash(Data(text.utf8)))
        let body: Data
        if let stored = try pending(operation.id, intent: intent) {
            try requireManagementRetry(stored)
            body = stored.body
        } else {
            let current = try await managementWindow(windowID, operation: operation)
            guard current.state == .active else { throw GroupClientError.rotationPending }
            guard current.nameRevision == expectedNameRevision else { throw GroupWindowManagementError.staleNameRevision }
            let identity = try identity(), record = try local(windowID)
            guard let roster = try record.verified(), let rawKey = record.keys[String(current.keyEpoch)], rawKey.count == 32 else {
                throw GroupClientError.invalidResponse
            }
            let ciphertext = try GroupNameCrypto.seal(text, slot: "window", key: SymmetricKey(data: rawKey), roster: roster,
                signerID: identity.deviceID, signingKey: identity.signingKey)
            let proof = try GroupManagementCanonical.rename(windowID: windowID, revision: current.revision, keyEpoch: current.keyEpoch,
                rosterHash: roster.hash, nameRevision: expectedNameRevision + 1, operationID: operation.id.uuidString.lowercased(),
                ciphertextHash: GroupCanonical.hash(ciphertext))
            body = try GroupWire.encode(GroupAPIModel.RenameWindowInput(operationID: operation.id.uuidString.lowercased(),
                expectedRevision: operation.expectedRevision, keyEpoch: current.keyEpoch, expectedNameRevision: expectedNameRevision,
                encryptedName: ciphertext, ownerSignature: identity.signingKey.signature(for: proof)))
        }
        let input = try GroupWire.decode(GroupAPIModel.RenameWindowInput.self, body)
        guard input.operationID == operation.id.uuidString.lowercased(), input.expectedRevision == operation.expectedRevision,
              input.expectedNameRevision == expectedNameRevision, input.keyEpoch > 0 else { throw GroupClientError.invalidResponse }
        _ = try await mutation(operationID: operation.id, intent: intent, path: "/v3/group-windows/\(windowID)/name", body: body,
            preserveBody: true, validateResponse: { data in
                let reply = try GroupWire.decode(GroupAPIModel.RenameWindowReply.self, data)
                guard reply.operationID == input.operationID, reply.windowID == windowID, reply.revision == input.expectedRevision,
                      reply.keyEpoch == input.keyEpoch, reply.nameRevision == input.expectedNameRevision + 1 else { throw GroupClientError.invalidResponse }
            })
        verifiedWindows.removeValue(forKey: windowID); verifiedListEntries.removeValue(forKey: windowID)
        do {
            var record = try local(windowID)
            if record.pinnedRevision == input.expectedRevision {
                let hash = GroupCanonical.hash(input.encryptedName), next = input.expectedNameRevision + 1
                if let pin = record.nameCheckpoint, pin.rosterRevision == input.expectedRevision, pin.nameRevision >= next {
                    guard pin.nameRevision != next || pin.ciphertextHash == hash else { throw GroupClientError.invalidResponse }
                } else {
                    record.nameCheckpoint = .init(rosterRevision: input.expectedRevision, nameRevision: next, ciphertextHash: hash)
                    try save(record, "window:" + windowID)
                }
            }
            return try await window(id: windowID)
        } catch {
            // The receipt is already durable. Repeat the SAME operation to
            // refresh state; never turn this into a second rename request.
            throw GroupWindowManagementError.stateRefreshRequired
        }
    }

    func closeWindow(windowID: String, operation: GroupOperation) async throws -> GroupWindowClosure {
        guard GroupCanonical.validID(windowID), operation.expectedRevision > 0 else { throw GroupClientError.invalidResponse }
        guard managementInFlight.insert(operation.id).inserted else { throw GroupClientError.unavailable }
        defer { managementInFlight.remove(operation.id) }
        let intent = "close:\(windowID):\(operation.expectedRevision)", body: Data
        if let stored = try pending(operation.id, intent: intent) {
            try requireManagementRetry(stored)
            body = stored.body
        } else {
            let current = try await managementWindow(windowID, operation: operation), identity = try identity()
            guard let roster = try local(windowID).verified() else { throw GroupClientError.invalidResponse }
            let transcript = try GroupManagementCanonical.close(windowID: windowID, revision: current.revision,
                keyEpoch: current.keyEpoch, rosterHash: roster.hash, operationID: operation.id.uuidString.lowercased())
            body = try GroupWire.encode(GroupAPIModel.CloseWindowInput(operationID: operation.id.uuidString.lowercased(),
                expectedRevision: operation.expectedRevision, keyEpoch: current.keyEpoch,
                ownerSignature: identity.signingKey.signature(for: transcript)))
        }
        let input = try GroupWire.decode(GroupAPIModel.CloseWindowInput.self, body)
        guard input.operationID == operation.id.uuidString.lowercased(), input.expectedRevision == operation.expectedRevision,
              input.keyEpoch > 0 else { throw GroupClientError.invalidResponse }
        _ = try await mutation(operationID: operation.id, intent: intent, path: "/v3/group-windows/\(windowID)/close", body: body,
            preserveBody: true, validateResponse: { data in
                let reply = try GroupWire.decode(GroupAPIModel.CloseWindowReply.self, data)
                guard reply.operationID == input.operationID, reply.windowID == windowID, reply.revision == input.expectedRevision,
                      reply.keyEpoch == input.keyEpoch, reply.state == "closed" else { throw GroupClientError.invalidResponse }
            })
        closedWindows.insert(windowID)
#if os(iOS)
        GroupDeliverySuggestions.left(windowID)
#endif
        verifiedWindows.removeValue(forKey: windowID); verifiedListEntries.removeValue(forKey: windowID)
        do {
            guard var record = try load(GroupLocalWindow.self, "window:" + windowID), record.anchor.windowID == windowID else {
                throw GroupClientError.invalidResponse
            }
            record.closed = true; record.left = true
            try save(record, "window:" + windowID)
        } catch { throw GroupWindowManagementError.stateRefreshRequired }
        // Retain keys, received photos, report drafts and unsent local copies.
        return .init(windowID: windowID, operationID: operation.id, revision: input.expectedRevision, keyEpoch: input.keyEpoch)
    }

    private func requireManagementRetry(_ stored: GroupPendingHTTP) throws {
        if stored.response == nil, Date().timeIntervalSince(stored.createdAt) >= 172_800 {
            throw GroupWindowManagementError.reconciliationRequired
        }
    }
    private func managementWindow(_ windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        if closedWindows.contains(windowID) { throw GroupWindowManagementError.closed }
        if try load(GroupLocalWindow.self, "window:" + windowID)?.closed == true { throw GroupWindowManagementError.closed }
        let current = try await window(id: windowID)
        guard current.myRole == .owner else { throw GroupClientError.ownerRequired }
        guard current.revision == operation.expectedRevision else { throw GroupClientError.staleRevision(current: current.revision) }
        guard current.nameRevision != nil else { throw GroupWindowManagementError.unavailable }
        return current
    }

    func leave(windowID: String, operation: GroupOperation) async throws {
        let intent = "leave:\(windowID):\(operation.expectedRevision)"
        if try pending(operation.id, intent: intent)?.response != nil {
            guard var saved = try load(GroupLocalWindow.self, "window:" + windowID) else { throw GroupClientError.notMember }
#if os(iOS)
            GroupDeliverySuggestions.left(windowID)
#endif
            saved.left = true; saved.minimumAdmissionRevision = max(saved.minimumAdmissionRevision, operation.expectedRevision + 1)
            try save(saved, "window:" + windowID); return
        }
        let identity = try await registeredIdentity(), record = try local(windowID)
        guard let current = try record.verified(), let me = current.device(id: try identity.deviceID), me.member.role != .owner else { throw GroupClientError.ownerCannotLeave }
        let transcript = try GroupCanonical.fields(["NW3.LEAVE", windowID, me.member.participantID, String(operation.expectedRevision), operation.id.uuidString.lowercased()].map(GroupCanonical.text))
        let payload = try GroupAPIModel.LeaveInput(operationID: operation.id.uuidString.lowercased(), expectedRevision: operation.expectedRevision,
            selfSignature: identity.signingKey.signature(for: transcript))
        _ = try await mutation(operationID: operation.id, intent: intent, path: "/v3/group-windows/\(windowID)/leave", body: GroupWire.encode(payload))
#if os(iOS)
        GroupDeliverySuggestions.left(windowID)
#endif
        var latest = try local(windowID); latest.left = true
        latest.minimumAdmissionRevision = max(latest.minimumAdmissionRevision, operation.expectedRevision + 1)
        try save(latest, "window:" + windowID)
    }
}

struct GroupVerifiedIncomingPhoto: Sendable {
    let photo: GroupPhoto
    let jpeg: Data
    let ciphertextSHA256: Data
    let clientMomentID: String
    fileprivate let recipientDeviceID: String
    fileprivate init(photo: GroupPhoto, jpeg: Data, ciphertextSHA256: Data, clientMomentID: String, recipientDeviceID: String) {
        self.photo = photo; self.jpeg = jpeg; self.ciphertextSHA256 = ciphertextSHA256
        self.clientMomentID = clientMomentID; self.recipientDeviceID = recipientDeviceID
    }
}
private struct GroupPreparedPhoto: Codable {
    let operationID: UUID; let commitOperationID: UUID; let windowID: String
    let sourceHash: Data; let keyEpoch: Int; let rosterRevision: Int; let rosterHash: Data
    let packet: SignedGroupRoster
    let photo: GroupEncryptedPhoto
    var caption: GroupEncryptedCaption? = nil
    /// 11/20: set when the photo was sealed again after the relay refused its
    /// reservation for good. `operationID` stays the person's one send (the
    /// file's name); the new reservation has its own operation.
    var stagedParticipantID: String? = nil
    var reserveOperationID: UUID? = nil
    var reservation: UUID { reserveOperationID ?? operationID }
}

/// 11/20: the relay refused this photo's reservation for good (the members
/// changed, it ran out, or it was cleaned up) before any commit: nothing was
/// delivered, so it is sealed against the current members and reserved again.
private struct GroupReservationEnded: Error {}

enum GroupPhotoAcknowledgement: Sendable { case acknowledged, awaitingConnection, authenticationRequired, accessEnded }

@available(iOS 17.0, macOS 14.0, *)
extension ProductionGroupWindowClient {
    /// The extension may be closed after an uncertain response. Selecting the
    /// same window/photo/caption again reuses its durable, encrypted operation.
    func sharePhotoOperation(jpeg: Data, caption: String?, windowID: String, proposed: UUID) throws -> UUID {
        let normalized = try GroupPhotoCaption.normalized(caption)
        guard FileManager.default.fileExists(atPath: outboxDirectory.path) else { return proposed }
        let candidates = try FileManager.default.contentsOfDirectory(at: outboxDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey])
        let hash = GroupCanonical.hash(jpeg), now = Date()
        for file in candidates where file.pathExtension == "json" {
            // 11/20: the extension's own outbox is cleared too: copies older
            // than the app's 30 days, and copies the relay already committed.
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > Self.outboxRetention { try? FileManager.default.removeItem(at: file); continue }
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  let prepared = try? GroupWire.decode(GroupPreparedPhoto.self, data), prepared.operationID == id else { continue }
            if let committed = try? load(GroupPendingHTTP.self, "op:" + prepared.commitOperationID.uuidString.lowercased()),
               committed.response != nil { try? FileManager.default.removeItem(at: file); continue }
            guard prepared.windowID == windowID, prepared.sourceHash == hash else { continue }
            // A copy whose reservation the relay refused is sealed again by sendPhoto.
            if (try? recoverPendingCaption(operationID: id)) == normalized { return id }
        }
        return proposed
    }

    /// Only the extension's private encrypted temporary copy is removed. No
    /// acknowledgement/delete is sent; the host can still receive the photo.
    func finishSharePhoto(operationID: UUID, photoID: String) throws {
        let file = outboxDirectory.appendingPathComponent(operationID.uuidString.lowercased() + ".json")
        guard let data = try? Data(contentsOf: file), let prepared = try? GroupWire.decode(GroupPreparedPhoto.self, data),
              prepared.operationID == operationID,
              let reservation = try load(GroupPendingHTTP.self, "op:" + prepared.reservation.uuidString.lowercased()),
              let response = reservation.response,
              try GroupWire.decode(GroupAPIModel.PhotoReservation.self, response).momentID == photoID,
              let committed = try load(GroupPendingHTTP.self, "op:" + prepared.commitOperationID.uuidString.lowercased()),
              committed.response != nil else { throw GroupClientError.invalidResponse }
        try? FileManager.default.removeItem(at: file)
        // Compact receipts are retained for exact idempotent replies.
    }

    private func photoRow(windowID: String, photoID: String) async throws -> GroupAPIModel.PhotoRow {
        guard GroupCanonical.validID(windowID), GroupCanonical.validID(photoID) else { throw GroupClientError.invalidResponse }
        if let cached = photoMetadata[windowID + ":" + photoID] { return cached }
        let identity = try await registeredIdentity()
        let reply = try GroupWire.decode(GroupAPIModel.OnePhoto.self,
            await raw("/v3/group-windows/\(windowID)/moments/\(photoID)", body: nil, identity: identity))
        guard reply.moment.id == photoID else { throw GroupClientError.invalidResponse }
        photoMetadata[windowID + ":" + photoID] = reply.moment
        return reply.moment
    }
    private func historicalMaterial(windowID: String, epoch: Int, revision: Int, hash: Data) async throws -> (VerifiedGroupRoster, SymmetricKey) {
        var record = try local(windowID)
        guard record.rosterHashes[String(revision)] == hash else { throw GroupProtocolError.staleRevision }
        let cacheID = "\(windowID):\(epoch)", roster: VerifiedGroupRoster
        if let cached = historicalRosters[cacheID] { roster = cached }
        else if let head = try record.verified(), head.roster.keyEpoch == epoch { roster = head }
        else {
            let identity = try await registeredIdentity()
            let reply = try GroupWire.decode(GroupAPIModel.KeyReply.self,
                await raw("/v3/group-windows/\(windowID)/keys/\(epoch)", body: nil, identity: identity))
            roster = try GroupRosterVerifier.restoreLocalCheckpoint(reply.roster, anchor: record.anchor, pinnedRevision: revision, pinnedHash: hash)
            let key = try GroupHPKE.unwrap(reply.envelopeForThisDevice, deviceID: identity.deviceID, agreementKey: identity.agreementKey, roster: roster)
            record = try local(windowID); record.keys[String(epoch)] = key.withUnsafeBytes { Data($0) }
            try save(record, "window:" + windowID)
        }
        guard roster.roster.keyEpoch == epoch, roster.roster.revision == revision, roster.hash == hash,
              let key = try local(windowID).keys[String(epoch)], key.count == 32 else { throw GroupClientError.invalidResponse }
        historicalRosters[cacheID] = roster
        return (roster, SymmetricKey(data: key))
    }
    private func heartBytes(windowID: String, photoID: String, participantID: String, deviceID: String, active: Bool,
                            operationID: String, epoch: Int, rosterHash: Data) throws -> Data {
        try GroupCanonical.fields(["NW3.HEART", windowID, photoID, participantID, deviceID, active ? "1" : "0", operationID, String(epoch)].map(GroupCanonical.text) + [rosterHash])
    }
    private func displayPhoto(_ row: GroupAPIModel.PhotoRow, current: GroupWindow) async throws -> GroupPhoto {
        guard GroupCanonical.validID(row.id), GroupCanonical.validID(row.clientMomentID), row.kind == "photo",
              (29...1_048_576).contains(row.ciphertextSize), row.ciphertextSHA256.count == 32, row.senderSignature.count == 64,
              row.hearts.count <= 6, Set(row.hearts.map(\.reactorParticipantID)).count == row.hearts.count else { throw GroupClientError.invalidResponse }
        var hearts: [GroupHeart] = []
        for heart in row.hearts {
            let (roster, _) = try await historicalMaterial(windowID: current.id, epoch: heart.keyEpoch, revision: heart.rosterRevision, hash: heart.rosterHash)
            // setHeart relies on this throw to refetch validated metadata;
            // the list in photos() skips such a row on its own.
            guard let reactor = roster.device(id: heart.reactorDeviceID), reactor.member.participantID == heart.reactorParticipantID,
                  try Curve25519.Signing.PublicKey(rawRepresentation: reactor.device.signingPublicKey).isValidSignature(heart.reactorSignature,
                    for: heartBytes(windowID: current.id, photoID: row.id, participantID: heart.reactorParticipantID, deviceID: heart.reactorDeviceID,
                      active: heart.active, operationID: heart.operationID, epoch: heart.keyEpoch, rosterHash: heart.rosterHash))
            else { throw GroupProtocolError.invalidSignature }
            hearts.append(.init(participantID: heart.reactorParticipantID,
                displayName: current.members.first(where: { $0.id == heart.reactorParticipantID })?.displayName ?? NSLocalizedString("以前のメンバー", comment: ""),
                active: heart.active, updatedAt: Date(timeIntervalSince1970: TimeInterval(heart.updatedAt))))
        }
        return .init(id: row.id, windowID: current.id, senderParticipantID: row.senderParticipantID,
            senderDisplayName: current.members.first(where: { $0.id == row.senderParticipantID })?.displayName ?? NSLocalizedString("以前のメンバー", comment: ""),
            createdAt: Date(timeIntervalSince1970: TimeInterval(row.createdAt)), fixtureAssetName: nil, hearts: hearts)
    }
    /// Relay inventory only. Claude's app repository merges it with durable
    /// local received records; absence/expiry here must NEVER delete a photo.
    func photos(windowID: String) async throws -> [GroupPhoto] {
        let current = try await window(id: windowID)
        let rows = try await page(GroupAPIModel.PhotoRow.self, path: "/v3/group-windows/\(windowID)/moments/list")
        var result: [GroupPhoto] = []
        for row in rows {
            // One malformed row must not hide the whole window. Errors that
            // mean the relay could not be read still propagate.
            let photo: GroupPhoto
            do { photo = try await displayPhoto(row, current: current) }
            catch GroupClientError.invalidResponse { continue }
            catch GroupProtocolError.invalidSignature { continue }
            photoMetadata[windowID + ":" + row.id] = row
            result.append(photo)
        }
        return result
    }
    /// 11/21s: until when the relay holds each of these photos for this
    /// iPhone, from the list `photos(windowID:)` just read (GroupWidgetCache.noteListedPhotos).
    func listedUntil(windowID: String, photoIDs: Set<String>) -> [String: Date] {
        var result: [String: Date] = [:]
        for photoID in photoIDs {
            guard let row = photoMetadata[windowID + ":" + photoID], row.accessExpiresAt > 0 else { continue }
            result[photoID] = Date(timeIntervalSince1970: TimeInterval(row.accessExpiresAt))
        }
        return result
    }
    func setHeart(photoID: String, windowID: String, active: Bool, operationID: UUID) async throws -> GroupPhoto {
        guard GroupCanonical.validID(photoID) else { throw GroupClientError.invalidResponse }
        guard heartOperations.insert(operationID).inserted else { throw GroupClientError.unavailable }
        defer { heartOperations.remove(operationID) }
        let intent = "heart:\(windowID):\(photoID):\(active ? 1 : 0)"
        let path = "/v3/group-windows/\(windowID)/moments/\(photoID)/hearts"
        var current: GroupWindow
        let stored = try local(windowID)
        if let cached = verifiedWindows[windowID], cached.revision == stored.pinnedRevision,
           cached.keyEpoch == (try stored.verified())?.roster.keyEpoch {
            current = cached
        } else { current = try await window(id: windowID) }
        var response: Data
        do {
            let body = try heartBody(current, photoID: photoID, active: active, operationID: operationID)
            response = try await mutation(operationID: operationID, intent: intent, path: path, body: body)
        } catch GroupClientError.staleEpoch {
            // This explicit rejection precedes the server's mutation commit.
            // Only it permits re-signing the SAME operation ID. A timeout or
            // unknown result must keep the original body for exact replay.
            current = try await window(id: windowID)
            guard let rejected = try pending(operationID, intent: intent), rejected.response == nil,
                  rejected.path == path, Date().timeIntervalSince(rejected.createdAt) < 172_800
            else { throw GroupClientError.unavailable }
            let body = try heartBody(current, photoID: photoID, active: active, operationID: operationID)
            let rebased = GroupPendingHTTP(operationID: rejected.operationID, path: rejected.path, body: body,
                intentHash: rejected.intentHash, createdAt: rejected.createdAt, response: nil)
            try save(rebased, "op:" + operationID.uuidString.lowercased())
            response = try await mutation(operationID: operationID, intent: intent, path: path, body: body)
        }
        // Old relays/receipts and invalid inline snapshots use the existing
        // read route. Neither a malformed list nor an invalid signature is
        // allowed into the photo cache or UI.
        if let reply = try? GroupWire.decode(GroupAPIModel.HeartReply.self, response),
           reply.momentID == photoID, let row = reply.moment, row.id == photoID,
           let photo = try? await displayPhoto(row, current: current) {
            photoMetadata[windowID + ":" + photoID] = row
            return photo
        }
        photoMetadata.removeValue(forKey: windowID + ":" + photoID)
        let row = try await photoRow(windowID: windowID, photoID: photoID)
        return try await displayPhoto(row, current: current)
    }
    private func heartBody(_ current: GroupWindow, photoID: String, active: Bool, operationID: UUID) throws -> Data {
        let identity = try identity(), stored = try local(current.id)
        guard current.state == .active, let roster = try stored.verified(),
              roster.roster.revision == current.revision, roster.roster.keyEpoch == current.keyEpoch,
              roster.device(id: try identity.deviceID)?.member.participantID == current.myParticipantID
        else { throw GroupClientError.rotationPending }
        let signature = try identity.signingKey.signature(for: heartBytes(windowID: current.id, photoID: photoID,
            participantID: current.myParticipantID, deviceID: identity.deviceID, active: active,
            operationID: operationID.uuidString.lowercased(), epoch: current.keyEpoch, rosterHash: roster.hash))
        return try GroupWire.encode(GroupAPIModel.HeartInput(operationID: operationID.uuidString.lowercased(), active: active,
            keyEpoch: current.keyEpoch, rosterRevision: current.revision, reactorSignature: signature))
    }
    /// 11/20: the window this process verified moments ago (the same sync),
    /// while its pin is unchanged; else read and verified again. Only names
    /// come from it: each photo is still checked against its own pinned roster.
    private func recentlyVerifiedWindow(_ windowID: String) async throws -> GroupWindow {
        if let cached = verifiedWindows[windowID], let at = verifiedWindowAt[windowID],
           Date().timeIntervalSince(at) < SharingForegroundGap.seconds,
           let stored = try? local(windowID), cached.revision == stored.pinnedRevision,
           cached.keyEpoch == (try? stored.verified())?.roster.keyEpoch {
            return cached
        }
        return try await window(id: windowID)
    }
    func downloadPhoto(photoID: String, windowID: String) async throws -> GroupVerifiedIncomingPhoto {
        // 11/20: not a fresh window read per photo (about 5 calls each, so a
        // sync stopped at about 10 photos a minute).
        let current = try await recentlyVerifiedWindow(windowID), identity = try await registeredIdentity()
        let row = try await photoRow(windowID: windowID, photoID: photoID)
        let (roster, key) = try await historicalMaterial(windowID: windowID, epoch: row.keyEpoch, revision: row.rosterRevision, hash: row.rosterHash)
        guard roster.device(id: row.senderDeviceID)?.member.participantID == row.senderParticipantID else { throw GroupProtocolError.invalidSignature }
        let request = try GroupHTTPRequest.make(endpoint: endpoint, path: "/v3/group-windows/\(windowID)/moments/\(photoID)/ciphertext", body: nil, identity: identity)
        let cipher = try GroupHTTPRequest.check(await transport.send(request, maximumBytes: 1_048_576))
        guard cipher.count == row.ciphertextSize, GroupCanonical.hash(cipher) == row.ciphertextSHA256 else { throw GroupProtocolError.invalidPhoto }
        let jpeg = try GroupPhotoCrypto.open(.init(clientMomentID: row.clientMomentID, senderDeviceID: row.senderDeviceID, ciphertext: cipher, signature: row.senderSignature), roomKey: key, roster: roster)
        try GroupJPEG.validate(jpeg)
        var photo = try await displayPhoto(row, current: current)
        if let descriptor = row.caption {
            guard (29...4_124).contains(descriptor.ciphertextSize), descriptor.ciphertextSHA256.count == 32,
                  descriptor.senderSignature.count == 64 else { throw GroupClientError.invalidResponse }
            let bytes = try await raw("/v3/group-windows/\(windowID)/moments/\(photoID)/caption-ciphertext", body: nil, identity: identity)
            guard bytes.count == descriptor.ciphertextSize, GroupCanonical.hash(bytes) == descriptor.ciphertextSHA256 else { throw GroupProtocolError.invalidPhoto }
            // 11/20: signed and decrypted as before; a ひとこと this iOS counts
            // differently (new emoji) leaves the photo without it, not dropped.
            photo.caption = try GroupCaptionCrypto.openForDisplay(.init(ciphertext: bytes, signature: descriptor.senderSignature),
                photo: .init(clientMomentID: row.clientMomentID, senderDeviceID: row.senderDeviceID, ciphertext: cipher, signature: row.senderSignature),
                roomKey: key, roster: roster)
        }
        return try .init(photo: photo, jpeg: jpeg, ciphertextSHA256: row.ciphertextSHA256,
                         clientMomentID: row.clientMomentID, recipientDeviceID: identity.deviceID)
    }
    /// ACK follows the caller's successful DURABLE app-store write. Decrypting
    /// bytes or drawing a screen alone never shortens the server's retention.
    func storeAndAcknowledge(_ incoming: GroupVerifiedIncomingPhoto, outgoingOperationID: UUID? = nil,
                             persist: @Sendable (GroupVerifiedIncomingPhoto) async throws -> Void) async throws -> GroupPhotoAcknowledgement {
        let identity = try await registeredIdentity()
        guard incoming.recipientDeviceID == (try identity.deviceID) else { throw GroupClientError.invalidResponse }
        try await persist(incoming)
        // Local success stays success even if the receipt cannot be sent now.
        // This deletes only a matched temporary encrypted outbox copy AFTER
        // the app repository has durably stored the received/sent photo.
        if let outgoingOperationID {
            let file = outboxDirectory.appendingPathComponent(outgoingOperationID.uuidString.lowercased() + ".json")
            if let bytes = try? Data(contentsOf: file), let prepared = try? GroupWire.decode(GroupPreparedPhoto.self, bytes),
               prepared.operationID == outgoingOperationID, prepared.windowID == incoming.photo.windowID,
               GroupCanonical.hash(prepared.photo.ciphertext) == incoming.ciphertextSHA256 {
                try? FileManager.default.removeItem(at: file)
            }
        }
        // 11/20: kept until the relay has it, then sent again by later syncs.
        let pending = PendingAcknowledgement(windowID: incoming.photo.windowID, photoID: incoming.photo.id,
                                             ciphertextSHA256: incoming.ciphertextSHA256)
        if let bytes = try? GroupWire.encode(pending) { try? operations.write(bytes, account: pending.account, createOnly: false) }
        return await acknowledge(pending)
    }

    /// A receipt the relay has not had yet. Opaque IDs and a hash only.
    private struct PendingAcknowledgement: Codable {
        let windowID: String; let photoID: String; let ciphertextSHA256: Data
        static func prefix(_ windowID: String) -> String { "op:ack:" + windowID + ":" }
        var account: String { Self.prefix(windowID) + photoID }
    }
    private func acknowledge(_ pending: PendingAcknowledgement) async -> GroupPhotoAcknowledgement {
        do {
            _ = try await signed("/v3/group-windows/\(pending.windowID)/moments/\(pending.photoID)/ack",
                GroupAPIModel.AckPhoto(operationID: UUID().uuidString.lowercased(), ciphertextSHA256: pending.ciphertextSHA256))
            try? operations.remove(pending.account)
            return .acknowledged
        } catch GroupClientError.notMember {
            try? operations.remove(pending.account); return .accessEnded
        } catch GroupClientError.deliveryExpired {
            try? operations.remove(pending.account); return .accessEnded
        } catch GroupClientError.authenticationRequired { return .authenticationRequired }
        catch { return .awaitingConnection }
    }
    /// 11/20: receipts that did not reach the relay, sent again for photos it
    /// still lists for this iPhone; one it no longer lists needs none. At
    /// most 10 a sync, and it stops at the first that cannot go now.
    func retryAcknowledgements(windowID: String, listed: Set<String>) async {
        guard GroupCanonical.validID(windowID),
              let accounts = try? operations.accounts(prefix: PendingAcknowledgement.prefix(windowID)) else { return }
        var sent = 0
        for account in accounts {
            guard let bytes = try? operations.read(account),
                  let pending = try? GroupWire.decode(PendingAcknowledgement.self, bytes),
                  pending.account == account else { try? operations.remove(account); continue }
            guard listed.contains(pending.photoID) else { try? operations.remove(account); continue }
            guard sent < 10 else { return }
            sent += 1
            switch await acknowledge(pending) {
            case .acknowledged, .accessEnded: continue
            case .awaitingConnection, .authenticationRequired: return
            }
        }
    }

    /// A sender's interrupted encrypted outbox remains recoverable locally,
    /// even after server expiry or leaving the window. It never grants access
    /// to another sender or fetches a newly unauthorized server key.
    func recoverPendingPhoto(operationID: UUID) throws -> Data {
        let file = outboxDirectory.appendingPathComponent(operationID.uuidString.lowercased() + ".json")
        let prepared = try GroupWire.decode(GroupPreparedPhoto.self, Data(contentsOf: file)), identity = try identity()
        guard prepared.operationID == operationID,
              let record = try load(GroupLocalWindow.self, "window:" + prepared.windowID),
              record.rosterHashes[String(prepared.rosterRevision)] == prepared.rosterHash,
              let raw = record.keys[String(prepared.keyEpoch)], raw.count == 32,
              prepared.photo.senderDeviceID == (try identity.deviceID) else { throw GroupClientError.invalidResponse }
        let roster = try GroupRosterVerifier.restoreLocalCheckpoint(prepared.packet, anchor: record.anchor,
            pinnedRevision: prepared.rosterRevision, pinnedHash: prepared.rosterHash)
        if let participant = prepared.stagedParticipantID,
           roster.device(id: prepared.photo.senderDeviceID)?.member.participantID != participant {
            throw GroupClientError.notMember
        }
        let jpeg = try GroupPhotoCrypto.open(prepared.photo, roomKey: SymmetricKey(data: raw), roster: roster)
        guard GroupCanonical.hash(jpeg) == prepared.sourceHash else { throw GroupProtocolError.invalidPhoto }
        try GroupJPEG.validate(jpeg); return jpeg
    }

    /// Companion to recoverPendingPhoto for a sender's own durable outbox only.
    func recoverPendingCaption(operationID: UUID) throws -> String? {
        _ = try recoverPendingPhoto(operationID: operationID)
        let file = outboxDirectory.appendingPathComponent(operationID.uuidString.lowercased() + ".json")
        let prepared = try GroupWire.decode(GroupPreparedPhoto.self, Data(contentsOf: file))
        guard let caption = prepared.caption else { return nil }
        guard let record = try load(GroupLocalWindow.self, "window:" + prepared.windowID),
              let raw = record.keys[String(prepared.keyEpoch)] else { throw GroupClientError.authenticationRequired }
        let roster = try GroupRosterVerifier.restoreLocalCheckpoint(prepared.packet, anchor: record.anchor,
            pinnedRevision: prepared.rosterRevision, pinnedHash: prepared.rosterHash)
        return try GroupCaptionCrypto.open(caption, photo: prepared.photo, roomKey: SymmetricKey(data: raw), roster: roster)
    }

    /// Caller supplies a copy from the existing JPEG normalization pipeline.
    /// Encrypted outbox bytes are durable before any reservation/upload.
    func sendPhoto(normalizedJPEG: Data, windowID: String, operationID: UUID) async throws -> GroupPhoto {
        try await sendPhoto(normalizedJPEG: normalizedJPEG, caption: nil, windowID: windowID, operationID: operationID)
    }
    func sendPhoto(normalizedJPEG: Data, caption: String?, windowID: String, operationID: UUID) async throws -> GroupPhoto {
        try await sendSharePhoto(normalizedJPEG: normalizedJPEG, caption: caption, windowID: windowID,
                                 operationID: operationID, onReservation: nil)
    }

    func sendSharePhoto(normalizedJPEG: Data, caption: String?, windowID: String, operationID: UUID,
                        stagedParticipantID: String? = nil, onReservation: (@Sendable (String) -> Void)?) async throws -> GroupPhoto {
        let caption = try GroupPhotoCaption.normalized(caption)
        try GroupJPEG.validate(normalizedJPEG)
        do {
            return try await sendPhotoOnce(normalizedJPEG, caption: caption, windowID: windowID, operationID: operationID, reseal: false, stagedParticipantID: stagedParticipantID, onReservation: onReservation)
        } catch is GroupReservationEnded {
            // 11/20: once per send. Still refused after that: said as an
            // ordinary failure, and 「もう一度届ける」 seals anew.
            do {
                return try await sendPhotoOnce(normalizedJPEG, caption: caption, windowID: windowID, operationID: operationID, reseal: true, stagedParticipantID: stagedParticipantID, onReservation: onReservation)
            } catch is GroupReservationEnded { throw GroupClientError.reservationExpired }
        }
    }
    /// Save a retryable envelope using the last verified membership, without a relay round trip.
    func stagePhoto(normalizedJPEG: Data, caption: String?, windowID: String, participantID: String, operationID: UUID) throws {
        guard let current = verifiedWindows[windowID], try !usualRevoked() else { throw GroupClientError.notMember }
        try checkStagedDestination(current, participantID: participantID)
        try GroupJPEG.validate(normalizedJPEG)
        _ = try sealedPhoto(normalizedJPEG, caption: GroupPhotoCaption.normalized(caption), windowID: windowID,
            operationID: operationID, current: current, identity: identity(), reseal: false, stagedParticipantID: participantID)
    }

    private func checkStagedDestination(_ current: GroupWindow, participantID: String) throws {
        guard current.myParticipantID == participantID,
              current.activeMembers.contains(where: { $0.id == participantID }) else { throw GroupClientError.notMember }
        // 12/26: before a first window's first photo, only its owner delivers,
        // and only once someone else is in it.
        guard !current.isDeliveryStopped, !current.awaitsFirstPhoto || current.canManage else { throw GroupSubscriptionError.windowPaused }
        guard !current.awaitsFirstPhoto || current.memberCount > 1 else { throw GroupSubscriptionError.firstPhotoNeedsMember }
        guard current.state == .active, !current.hasUnknownDelivery else { throw GroupClientError.rotationPending }
    }

    private func sealedPhoto(_ normalizedJPEG: Data, caption: String?, windowID: String, operationID: UUID,
                             current: GroupWindow, identity: GroupDeviceIdentity, reseal: Bool,
                             stagedParticipantID: String?) throws -> GroupPreparedPhoto {
        let record = try local(windowID)
        guard current.state == .active, let roster = try record.verified(),
              roster.roster.revision == current.revision, roster.roster.keyEpoch == current.keyEpoch,
              roster.device(id: try identity.deviceID)?.member.participantID == current.myParticipantID,
              let rawKey = record.keys[String(current.keyEpoch)] else { throw GroupClientError.rotationPending }
        let file = outboxDirectory.appendingPathComponent(operationID.uuidString.lowercased() + ".json")
        let prepared: GroupPreparedPhoto
        if !reseal, FileManager.default.fileExists(atPath: file.path) {
            prepared = try GroupWire.decode(GroupPreparedPhoto.self, Data(contentsOf: file))
            guard prepared.operationID == operationID, prepared.windowID == windowID,
                  prepared.sourceHash == GroupCanonical.hash(normalizedJPEG),
                  prepared.stagedParticipantID == stagedParticipantID else { throw GroupClientError.idempotencyConflict }
            let previousCaption: String?
            if let encrypted = prepared.caption {
                guard let raw = record.keys[String(prepared.keyEpoch)] else { throw GroupClientError.authenticationRequired }
                let savedRoster = try GroupRosterVerifier.restoreLocalCheckpoint(prepared.packet, anchor: record.anchor,
                    pinnedRevision: prepared.rosterRevision, pinnedHash: prepared.rosterHash)
                previousCaption = try GroupCaptionCrypto.open(encrypted, photo: prepared.photo, roomKey: SymmetricKey(data: raw), roster: savedRoster)
            } else { previousCaption = nil }
            guard previousCaption == caption else { throw GroupClientError.idempotencyConflict }
        } else {
            if reseal {
                // Only over the copy just refused: the same photo the person chose.
                guard let data = try? Data(contentsOf: file),
                      let earlier = try? GroupWire.decode(GroupPreparedPhoto.self, data), earlier.operationID == operationID,
                      earlier.windowID == windowID, earlier.sourceHash == GroupCanonical.hash(normalizedJPEG) else {
                    throw GroupClientError.idempotencyConflict
                }
            }
            let photo = try GroupPhotoCrypto.seal(normalizedJPEG, clientMomentID: GroupWire.randomID(), senderDeviceID: identity.deviceID,
                roomKey: SymmetricKey(data: rawKey), signingKey: identity.signingKey, roster: roster)
            prepared = .init(operationID: operationID, commitOperationID: UUID(), windowID: windowID, sourceHash: GroupCanonical.hash(normalizedJPEG),
                keyEpoch: current.keyEpoch, rosterRevision: current.revision, rosterHash: roster.hash,
                packet: record.packet!, photo: photo,
                caption: try GroupCaptionCrypto.seal(caption, photo: photo, roomKey: SymmetricKey(data: rawKey), signingKey: identity.signingKey, roster: roster),
                stagedParticipantID: stagedParticipantID, reserveOperationID: reseal ? UUID() : nil)
            try FileManager.default.createDirectory(at: outboxDirectory, withIntermediateDirectories: true)
            // Atomic: the earlier sealed copy is replaced, never lost in between.
#if os(iOS)
            try GroupWire.encode(prepared).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
#else
            try GroupWire.encode(prepared).write(to: file, options: .atomic)
#endif
        }
        return prepared
    }

    private func sendPhotoOnce(_ normalizedJPEG: Data, caption: String?, windowID: String, operationID: UUID,
                               reseal: Bool, stagedParticipantID: String?, onReservation: (@Sendable (String) -> Void)?) async throws -> GroupPhoto {
        let current = try await window(id: windowID), identity = try identity()
        if let stagedParticipantID {
            try checkStagedDestination(current, participantID: stagedParticipantID)
            // An erased or discarded outbox must never be recreated by a late task.
            guard FileManager.default.fileExists(atPath: outboxDirectory.appendingPathComponent(operationID.uuidString.lowercased() + ".json").path) else {
                throw GroupClientError.unavailable
            }
        }
        let prepared = try sealedPhoto(normalizedJPEG, caption: caption, windowID: windowID, operationID: operationID,
            current: current, identity: identity, reseal: reseal, stagedParticipantID: stagedParticipantID)
        let root = "/v3/group-windows/\(windowID)/moments", hash = GroupCanonical.hash(prepared.photo.ciphertext)
        let reserve = GroupAPIModel.ReservePhoto(operationID: prepared.reservation.uuidString.lowercased(), clientMomentID: prepared.photo.clientMomentID,
            keyEpoch: prepared.keyEpoch, rosterRevision: prepared.rosterRevision, ciphertextSize: prepared.photo.ciphertext.count,
            ciphertextSHA256: hash, senderSignature: prepared.photo.signature, kind: "photo",
            caption: prepared.caption.map { .init(ciphertextSize: $0.ciphertext.count, ciphertextSHA256: GroupCanonical.hash($0.ciphertext), senderSignature: $0.signature) })
        let reserveIntent = "reserve:\(windowID):\(prepared.photo.clientMomentID)"
        // 11/20: a reserve never answered within the relay's 48-hour receipt
        // cannot be replayed; without its answer no commit was ever sent.
        if let stored = try pending(prepared.reservation, intent: reserveIntent), stored.response == nil,
           Date().timeIntervalSince(stored.createdAt) >= 172_800 { throw GroupReservationEnded() }
        let reservation: GroupAPIModel.PhotoReservation
        do {
            reservation = try await GroupDeliveryFailure.perform(.reserve) {
                let data = try await self.mutation(operationID: prepared.reservation, intent: reserveIntent,
                    path: root + "/reserve", body: GroupWire.encode(reserve))
                let value = try GroupWire.decode(GroupAPIModel.PhotoReservation.self, data)
                guard GroupCanonical.validID(value.momentID) else { throw GroupClientError.invalidResponse }
                return value
            }
        } catch let error as GroupClientError where [.staleEpoch, .reservationExpired].contains(error) || Self.isStaleRevision(error) {
            // Refused before anything was reserved.
            throw GroupReservationEnded()
        }
        onReservation?(reservation.momentID)
        let commitIntent = "commit:\(windowID):\(reservation.momentID)"
        // Once commit was attempted, both uploads already succeeded. Retry only
        // that exact persisted commit; never PUT again over a committed photo.
        let commitAttempted = try pending(prepared.commitOperationID, intent: commitIntent) != nil
        if !commitAttempted {
            do {
                let moment = root + "/\(reservation.momentID)"
                try await putCiphertext(prepared.photo.ciphertext, path: moment + "/ciphertext", identity: identity, stage: .photoPUT)
                if let encrypted = prepared.caption {
                    try await putCiphertext(encrypted.ciphertext, path: moment + "/caption-ciphertext", identity: identity, stage: .captionPUT)
                }
            } catch let error as GroupClientError {
                // No commit was ever sent for this reservation, so nothing was delivered.
                if try await reservationEnded(error, windowID: windowID) { throw GroupReservationEnded() }
                throw error
            }
        }
        let commit = GroupAPIModel.CommitPhoto(operationID: prepared.commitOperationID.uuidString.lowercased(), expectedRevision: prepared.rosterRevision,
            keyEpoch: prepared.keyEpoch, ciphertextSHA256: hash)
        let receipt: GroupPhotoCommitReceipt
        do {
            receipt = try await GroupDeliveryFailure.perform(.commit) {
                let response = try await self.mutation(operationID: prepared.commitOperationID, intent: commitIntent,
                    path: root + "/\(reservation.momentID)/commit", body: GroupWire.encode(commit), validateResponse: { data in
                        try GroupWire.decode(GroupPhotoCommitReceipt.self, data).validate(
                            operationID: prepared.commitOperationID, windowID: windowID, photoID: reservation.momentID,
                            participantID: current.myParticipantID, deviceID: prepared.photo.senderDeviceID,
                            revision: prepared.rosterRevision, epoch: prepared.keyEpoch)
                    })
                return try GroupWire.decode(GroupPhotoCommitReceipt.self, response)
            }
        } catch {
            // 11/20: the relay answers these only for a photo it did not commit
            // (a committed one is answered as committed), so it is sealed again.
            if let refused = error as? GroupClientError,
               [.staleEpoch, .reservationExpired].contains(refused) || Self.isStaleRevision(refused) {
                throw GroupReservationEnded()
            }
            // Its reservation is gone, and no earlier commit could have made it.
            if !commitAttempted, error as? GroupClientError == .notMember,
               try await reservationEnded(.notMember, windowID: windowID) { throw GroupReservationEnded() }
            if error is URLError || error is CancellationError
                || error as? GroupClientError == .offline || error as? GroupClientError == .unavailable
                || error as? GroupClientError == .invalidResponse || error is DecodingError {
                throw GroupDeliveryConfirmationPending(photoID: reservation.momentID,
                    connectionInterrupted: SendAfterLeaving.isCutByLeaving(error, leftDuringSend: true))
            }
            throw error
        }
        photoMetadata.removeValue(forKey: windowID + ":" + reservation.momentID)
        // Commit is authoritative. A later list/download failure cannot undo it.
        return GroupPhoto(id: receipt.momentID, windowID: windowID,
            senderParticipantID: current.myParticipantID,
            senderDisplayName: current.members.first { $0.id == current.myParticipantID }?.displayName ?? NSLocalizedString("自分", comment: ""),
            createdAt: Date(timeIntervalSince1970: TimeInterval(receipt.createdAt)),
            fixtureAssetName: nil, hearts: [], caption: caption)
    }

    private func putCiphertext(_ bytes: Data, path: String, identity: GroupDeviceIdentity,
                               stage: GroupDeliveryFailure.Stage) async throws {
        try await GroupDeliveryFailure.perform(stage) {
            // Sign each attempt with a fresh nonce. The reservation and sealed body stay identical.
            var request = try GroupHTTPRequest.make(endpoint: endpoint, path: path, body: bytes, identity: identity, method: "PUT")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            _ = try GroupHTTPRequest.check(await transport.send(request, maximumBytes: 4096))
        }
    }

}

@available(iOS 17.0, macOS 14.0, *)
extension ProductionGroupWindowClient {
    static func isStaleRevision(_ error: GroupClientError) -> Bool {
        if case .staleRevision = error { return true }
        return false
    }
    /// 11/20: whether an upload/commit refusal means the reservation itself
    /// is over. `not_found` is that only while this iPhone is still a member
    /// (the relay cleaned the reservation up); otherwise it stays notMember.
    fileprivate func reservationEnded(_ error: GroupClientError, windowID: String) async throws -> Bool {
        if [.staleEpoch, .reservationExpired].contains(error) || Self.isStaleRevision(error) { return true }
        guard error == .notMember else { return false }
        do { _ = try await window(id: windowID); return true }
        catch GroupClientError.notMember { return false }
    }
}

/// Independent invitation-holder proof, in addition to roster and device identity verification.
enum GroupAdmissionProofVerifier {
    static func verify(_ row: GroupAPIModel.PendingJoin, capability cap: GroupInvitationCapability, windowID: String, now: Date = Date()) throws {
        guard let proof = row.admissionProof, cap.windowID == windowID, cap.invitationID == row.invitationID,
              cap.expiresAt > now, row.expiresAt > Int(now.timeIntervalSince1970), row.expiresAt <= Int(cap.expiresAt.timeIntervalSince1970),
              row.state == .pending, row.admissionPaused != true,
              proof.challengeExpiresAt <= row.expiresAt, proof.challengeExpiresAt > 0,
              UUID(uuidString: proof.operationID) != nil, UUID(uuidString: proof.challengeID) != nil,
              (try? GroupWire.bytes(proof.challenge, count: 32)) != nil,
              row.personID == GroupWire.base64(GroupCanonical.hash(row.identityPublicKey)),
              row.candidateDeviceID == GroupWire.base64(GroupCanonical.hash(try GroupCanonical.fields([row.signingPublicKey, row.hpkePublicKey])))
        else { throw GroupProtocolError.invalidSignature }
        let device = GroupRosterDevice(id: row.candidateDeviceID, signingPublicKey: row.signingPublicKey,
            hpkePublicKey: row.hpkePublicKey, personAuthorization: row.personAuthorization)
        guard try Curve25519.Signing.PublicKey(rawRepresentation: row.identityPublicKey).isValidSignature(row.personAuthorization,
            for: device.authorizationBytes(windowID: windowID, personID: row.personID)) else { throw GroupProtocolError.invalidSignature }
        let transcript = try GroupCanonical.fields(["NW3.JOIN", "3", windowID, row.invitationID, proof.challengeID, proof.challenge,
            String(proof.challengeExpiresAt), proof.operationID, row.personID, row.candidateDeviceID].map(GroupCanonical.text)
            + [GroupCanonical.hash(row.encryptedDisplayName), row.personAuthorization])
        guard try Curve25519.Signing.PrivateKey(rawRepresentation: cap.privateKey).publicKey.isValidSignature(proof.inviteProof, for: transcript),
              try Curve25519.Signing.PublicKey(rawRepresentation: row.signingPublicKey).isValidSignature(proof.deviceSignature, for: transcript)
        else { throw GroupProtocolError.invalidSignature }
    }
}

/// 「まどのデータと ID を削除」(A1). Kept on this iPhone before it is sent, and
/// kept after the group keys are gone, so its state can still be asked.
struct GroupIdentityDeletion: Codable, Sendable, Equatable {
    let operationID: UUID
    let receipt: String
    var acceptedAt: Date?
    var completedAt: Date?
    /// 11/20: the deleted identity (public IDs only), so its notebook scope
    /// and the person key it put into iCloud Keychain can still be found
    /// after its keys are gone. nil in a record from before 11/20.
    var personID: String? = nil
    var deviceID: String? = nil
    /// 11/20: when the rest of its sharing state on this iPhone was removed
    /// (GroupIdentityDeletionLocalData); nil until every step went.
    var localDataRemovedAt: Date? = nil
}

@available(iOS 17.0, macOS 14.0, *)
extension ProductionGroupWindowClient {
    private static let deletionAccount = "identity-deletion"
    private static let deletionPath = "/v3/group-identities/deletion-requests"
    private struct DeletionInput: Encodable { let operationID: String; let receipt: String }
    private struct DeletionReply: Decodable {
        let protocolVersion: Int; let requestID: String; let state: String; let acceptedAt: Int; let completedAt: Int?
    }

    func identityDeletion() throws -> GroupIdentityDeletion? {
        try load(GroupIdentityDeletion.self, Self.deletionAccount)
    }

    /// The windows this iPhone holds keys for, so the app can take them off the Widget.
    func localWindowIDs() throws -> [String] {
        try secrets.accounts(prefix: "window:").map { String($0.dropFirst("window:".count)) }
    }

    /// The same operation and receipt until the relay accepts it: a lost reply
    /// is answered by the receipt, never by a second request. Once accepted,
    /// this iPhone's window and family keys no longer work and are removed;
    /// the deletion record stays. Received photos are not touched here.
    func requestIdentityDeletion() async throws -> GroupIdentityDeletion {
        var record: GroupIdentityDeletion
        // 11/21s: also an accepted deletion of the person this iPhone's
        // identity still names (its recovered device deleted that person,
        // requestDeletion(of:in:)): done, and never sent again.
        if let saved = try identityDeletion(), saved.completedAt == nil || deletesCurrentPerson(saved) { record = saved }
        else {
            try? secrets.remove(Self.deletionAccount)
            record = .init(operationID: UUID(),
                           receipt: GroupWire.base64(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }))
            if let current = try? load(GroupDeviceIdentity.self, "identity") {
                record.personID = current.personID; record.deviceID = try? current.deviceID
            }
            try save(record, Self.deletionAccount, createOnly: true)
        }
        if record.acceptedAt == nil {
            do {
                let input = DeletionInput(operationID: record.operationID.uuidString.lowercased(), receipt: record.receipt)
                try apply(GroupWire.decode(DeletionReply.self, await signed(Self.deletionPath, input)), to: &record)
            } catch {
                guard let answered = try? await identityDeletionStatus(), answered.acceptedAt != nil else { throw error }
                record = answered
            }
        }
        // 11/20: accepted; a Keychain error here never makes it look failed.
        // What is left is removed by identityDeletionNeedingLocalCleanup.
        _ = removeGroupKeys()
        return record
    }

    /// 11/21: after 機種変更 the family notebook can use the recovered person
    /// (FamilyNotebookIdentityChoice), another person on the relay than this
    /// client's usual one. Deleting this person's data deletes that person
    /// too, signed by its own device, with its own receipt kept in its own
    /// store (`store`, the recovery root's Keychain): a lost reply is answered
    /// by the same operation, never a second one. Once accepted, its keys in
    /// that store are removed; the record stays.
    func requestDeletion(of recovered: GroupDeviceIdentity, in store: any GroupSecretStore) async throws -> GroupIdentityDeletion {
        var record: GroupIdentityDeletion
        if let bytes = try store.read(Self.deletionAccount) {
            record = try GroupWire.decode(GroupIdentityDeletion.self, bytes)
        } else {
            record = .init(operationID: UUID(),
                           receipt: GroupWire.base64(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }))
            record.personID = recovered.personID; record.deviceID = try? recovered.deviceID
            try store.write(GroupWire.encode(record), account: Self.deletionAccount, createOnly: true)
        }
        if record.acceptedAt == nil {
            do {
                guard recovered.registered, try !isRevoked(recovered) else { throw GroupClientError.authenticationRequired }
                let input = DeletionInput(operationID: record.operationID.uuidString.lowercased(), receipt: record.receipt)
                record = try answered(GroupWire.decode(DeletionReply.self,
                    await raw(Self.deletionPath, body: GroupWire.encode(input), identity: recovered)), record)
            } catch {
                // 11/21s: a lost reply (or the person already gone, so its
                // device can no longer sign) is answered by this record's own
                // receipt, never by a second request. Not accepted there: the
                // first failure is said, and the next try asks again.
                guard let latest = try? await deletionAnswer(record), latest.acceptedAt != nil else { throw error }
                record = latest
            }
            try store.write(GroupWire.encode(record), account: Self.deletionAccount, createOnly: false)
        }
        adoptDeletion(record, of: recovered)
        // Accepted: the recovered device's keys go; a Keychain error here is
        // tried again by the next deletion, never shown as a failure.
        for account in (try? store.accounts(prefix: "")) ?? [] where account != Self.deletionAccount {
            try? store.remove(account)
        }
        return record
    }

    /// 11/20: an accepted deletion whose local clean-up has not finished (the
    /// app closed, or a Keychain error, after the relay accepted it), with
    /// this store's keys removed again. nil when there is none, when it was
    /// finished, or when this iPhone now holds another person's identity.
    func identityDeletionNeedingLocalCleanup() throws -> GroupIdentityDeletion? {
        guard let record = try identityDeletion(), record.acceptedAt != nil, record.localDataRemovedAt == nil else { return nil }
        // identity() moves the record to its history before making a new
        // identity; a device link writes one without doing so. Never clean up
        // a person other than the deleted one.
        if try secrets.read("device-link") != nil { return nil }
        if let current = try load(GroupDeviceIdentity.self, "identity"),
           record.personID == nil || current.personID != record.personID { return nil }
        _ = removeGroupKeys()
        return record
    }

    /// 11/20: the deleted identity's まど outbox (photos it sealed but never
    /// finished sending) and its HTTP journal (requests kept for an exact
    /// resend), under Application Support `GroupTransport-v3/<hash>/outbox`.
    /// Only for an accepted deletion while this iPhone holds no other
    /// person's identity (the same check as identityDeletionNeedingLocalCleanup):
    /// this namespace's outbox and journal are that identity's alone. The
    /// journal's database stays open in this process, so its rows go, not
    /// its file. Whether everything went; the next resume tries again.
    func removeDeletedIdentityTransport() -> Bool {
        guard let record = try? identityDeletion(), record.acceptedAt != nil else { return false }
        do {
            guard try secrets.read("device-link") == nil else { return false }
            if let current = try load(GroupDeviceIdentity.self, "identity"),
               record.personID == nil || current.personID != record.personID { return false }
        } catch { return false }
        var complete = true
        do {
            for account in try operations.accounts(prefix: "op:") {
                do { try operations.remove(account) } catch { complete = false }
            }
        } catch { complete = false }
        let files: [URL]
        do {
            files = FileManager.default.fileExists(atPath: outboxDirectory.path)
                ? try FileManager.default.contentsOfDirectory(at: outboxDirectory, includingPropertiesForKeys: nil) : []
        } catch { return false }
        for file in files where file.pathExtension == "json" {
            do { try FileManager.default.removeItem(at: file) } catch { complete = false }
        }
        return complete
    }

    /// 11/21s: the share extension's HTTP journal (requests kept for an exact
    /// resend, with their encrypted bodies), cleared when the app says it
    /// holds no まど (「データを消す」): called only by GroupShareService, whose
    /// client has the extension's own `share-outbox`. Whether everything went.
    @discardableResult
    func removeShareExtensionOperations() -> Bool {
        guard let accounts = try? operations.accounts(prefix: "") else { return false }
        var complete = true
        for account in accounts {
            do { try operations.remove(account) } catch { complete = false }
        }
        return complete
    }

    /// 11/20: the local clean-up of the accepted deletion is done.
    func markIdentityDeletionLocalCleanupDone() throws {
        guard var record = try identityDeletion(), record.acceptedAt != nil, record.localDataRemovedAt == nil else { return }
        record.localDataRemovedAt = Date()
        try save(record, Self.deletionAccount)
    }

    /// Asks with the receipt alone; no device key is needed or sent.
    func identityDeletionStatus() async throws -> GroupIdentityDeletion? {
        guard let record = try identityDeletion() else { return nil }
        let latest = try await deletionAnswer(record)
        try save(latest, Self.deletionAccount)
        return latest
    }

    /// The relay's answer about `record`, asked with its receipt alone.
    private func deletionAnswer(_ record: GroupIdentityDeletion) async throws -> GroupIdentityDeletion {
        var request = try GroupHTTPRequest.make(endpoint: endpoint,
            path: Self.deletionPath + "/" + record.operationID.uuidString.lowercased() + "/status", body: nil, identity: nil)
        request.setValue("Bearer " + record.receipt, forHTTPHeaderField: "Authorization")
        let reply = try GroupHTTPRequest.check(await transport.send(request, maximumBytes: 4096))
        return try answered(GroupWire.decode(DeletionReply.self, reply), record)
    }

    private func answered(_ reply: DeletionReply, _ record: GroupIdentityDeletion) throws -> GroupIdentityDeletion {
        guard reply.protocolVersion == 3, reply.requestID == record.operationID.uuidString.lowercased(),
              ["processing", "completed"].contains(reply.state),
              (reply.state == "completed") == (reply.completedAt != nil) else { throw GroupClientError.invalidResponse }
        var next = record
        next.acceptedAt = Date(timeIntervalSince1970: TimeInterval(reply.acceptedAt))
        next.completedAt = reply.completedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return next
    }

    private func apply(_ reply: DeletionReply, to record: inout GroupIdentityDeletion) throws {
        record = try answered(reply, record)
        try save(record, Self.deletionAccount)
    }

    /// 11/21s: `record` is an accepted deletion of the person this client's
    /// identity still names.
    private func deletesCurrentPerson(_ record: GroupIdentityDeletion) -> Bool {
        guard record.acceptedAt != nil, let personID = record.personID,
              let current = try? load(GroupDeviceIdentity.self, "identity") else { return false }
        return current.personID == personID
    }

    /// 11/21s: the recovered device deleted the same person as this client's
    /// identity (its usual device was taken off and can no longer sign).
    /// The relay's accepted answer, with its receipt, becomes this client's
    /// own deletion record, so requestIdentityDeletion() finishes from it and
    /// the status is asked with that receipt. An earlier record of this
    /// client the relay never accepted is kept in its history.
    private func adoptDeletion(_ record: GroupIdentityDeletion, of recovered: GroupDeviceIdentity) {
        guard record.acceptedAt != nil,
              let current = try? load(GroupDeviceIdentity.self, "identity"),
              current.personID == recovered.personID else { return }
        var adopted = record
        adopted.personID = recovered.personID
        if let own = try? identityDeletion() {
            if own.acceptedAt != nil { return }
            if own.operationID != adopted.operationID {
                try? save(own, "identity-deletion-history:" + own.operationID.uuidString.lowercased())
            }
        }
        try? save(adopted, Self.deletionAccount)
    }

    /// Every item is tried (11/20); false: one could not be listed or removed.
    @discardableResult
    private func removeGroupKeys() -> Bool {
        verifiedWindows = [:]; verifiedListEntries = [:]; historicalRosters = [:]
        photoMetadata = [:]; closedWindows = []; registrationTask = nil
        guard let accounts = try? secrets.accounts(prefix: "") else { return false }
        var removed = true
        for account in accounts where account != Self.deletionAccount
            && !account.hasPrefix("identity-deletion-history:") {
            do { try secrets.remove(account) } catch { removed = false }
        }
#if os(iOS) && !NEKO_SHARE_EXTENSION
        // 11/21m: the share extension's copy goes at once too, not only the
        // records mirrored from this store.
#if os(iOS)
        GroupDeliverySuggestions.clear()
#endif
        (secrets as? GroupSharePublishingStore)?.clearSnapshot()
#endif
        return removed
    }
}

/// A sender's own sealed photo, opened again from this iPhone's outbox.
struct GroupPendingDelivery: Sendable, Equatable {
    let operationID: UUID
    let jpeg: Data
    let caption: String?
    var confirmationPhotoID: String? = nil
    var stagedParticipantID: String? = nil
    var createdAt: Date = .now
}

// Older staged files marked a daily-limit refusal for a next-day retry.
// Read the old key only when reopening the outbox so those copies can be discarded.
private struct RecoveredOutboxFile: Decodable {
    let prepared: GroupPreparedPhoto
    let refusedByDailyLimit: Bool

    private enum LegacyKey: String, CodingKey { case refusedAt = "dailyLimitAt" }

    init(from decoder: Decoder) throws {
        prepared = try GroupPreparedPhoto(from: decoder)
        let oldFields = try decoder.container(keyedBy: LegacyKey.self)
        refusedByDailyLimit = try oldFields.decodeIfPresent(Date.self, forKey: .refusedAt) != nil
    }
}

@available(iOS 17.0, macOS 14.0, *)
extension ProductionGroupWindowClient {
    /// Sealed copies older than this are removed without being offered again.
    static let outboxRetention: TimeInterval = 30 * 24 * 60 * 60

    /// The oldest photo this iPhone sealed for the window but never finished
    /// sending, for example because the app closed mid-send. A copy the relay
    /// already committed is skipped: the next sync brings that photo back.
    func pendingDelivery(windowID: String) -> GroupPendingDelivery? {
        pendingDelivery(windowID: windowID, now: Date())
    }

    func pendingDelivery(windowID: String, now: Date) -> GroupPendingDelivery? {
        pendingPhotos(windowID: windowID, now: now, staged: false).first
    }

    func stagedDeliveries(windowID: String) -> [GroupPendingDelivery] {
        pendingPhotos(windowID: windowID, now: .now, staged: true)
    }

    private func pendingPhotos(windowID: String, now: Date, staged: Bool) -> [GroupPendingDelivery] {
        guard GroupCanonical.validID(windowID),
              let files = try? FileManager.default.contentsOfDirectory(
                at: outboxDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var recovered: [GroupPendingDelivery] = []
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  file.lastPathComponent == id.uuidString.lowercased() + ".json" else { continue }
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? now
            if now.timeIntervalSince(modified) > Self.outboxRetention {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            guard let data = try? Data(contentsOf: file),
                  let saved = try? GroupWire.decode(RecoveredOutboxFile.self, data) else { continue }
            let prepared = saved.prepared
            guard prepared.operationID == id, prepared.windowID == windowID,
                  (prepared.stagedParticipantID != nil) == staged else { continue }
            if staged, saved.refusedByDailyLimit {
                discardPendingDelivery(operationID: id)
#if os(iOS) && !NEKO_SHARE_EXTENSION
                UsageCounter.shared.forgetWindowPhoto(operation: id)
#endif
                continue
            }
            if let committed = try? load(GroupPendingHTTP.self, "op:" + prepared.commitOperationID.uuidString.lowercased()),
               committed.response != nil { continue }
            guard let jpeg = try? recoverPendingPhoto(operationID: id) else { continue }
            let caption: String?
            do { caption = try recoverPendingCaption(operationID: id) } catch { continue }
            let attempted = try? load(GroupPendingHTTP.self, "op:" + prepared.commitOperationID.uuidString.lowercased())
            let reservation = try? pending(prepared.reservation, intent: "reserve:\(windowID):\(prepared.photo.clientMomentID)")
            let photoID = reservation?.response.flatMap { try? GroupWire.decode(GroupAPIModel.PhotoReservation.self, $0).momentID }
            recovered.append(.init(operationID: id, jpeg: jpeg, caption: caption,
                confirmationPhotoID: attempted == nil ? nil : photoID, stagedParticipantID: prepared.stagedParticipantID,
                createdAt: modified))
        }
        return recovered.sorted { $0.createdAt < $1.createdAt }
    }

    /// Removes only this iPhone's sealed copy. Nothing is sent to the relay.
    func discardPendingDelivery(operationID: UUID) {
        let file = outboxDirectory.appendingPathComponent(operationID.uuidString.lowercased() + ".json")
        try? FileManager.default.removeItem(at: file)
    }
}
