import Foundation

/// Photo-only configuration. Reporting recipients and the host's report
/// availability predicate are intentionally not part of the extension.
struct GroupShareConfiguration {
    let endpoint: URL
    let releaseMode: String
    static var current: Self? { Self(info: Bundle.main.infoDictionary ?? [:]) }

    init?(info: [String: Any]) {
        guard ["GroupShareExtensionEnabled", "GroupWindowsEnabled", "SharingFeatureEnabled", "SharingMediaEnabled"]
                .allSatisfy({ info[$0] as? String == "YES" }),
              info["SharingShareExtensionSendEnabled"] as? String == "NO",
              (info["SharingReviewPreviewEnabled"] as? String == "NO" || info["SharingReviewPreviewEnabled"] as? Bool == false),
              info["SharingInternalEncryptedReportEnabled"] as? Bool == false,
              info["SharingInternalEncryptedReportScope"] as? String == "",
              (info["GroupReportingProductionEnabled"] as? String ?? "NO") == "NO",
              ["SharingAPIBaseURL", "SharingModerationKeyID", "SharingModerationPublicKey"]
                .allSatisfy({ (info[$0] as? String ?? "").isEmpty }),
              let mode = info["SharingReleaseMode"] as? String,
              ["production", "media-staging"].contains(mode),
              let raw = info["GroupShareAPIBaseURL"] as? String,
              raw == raw.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", let host = parts.host, host.contains("."),
              !host.contains("$"), parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path)
        else { return nil }
        if mode == "media-staging" {
#if DEBUG || INTERNAL_PRESENTATION
            guard ["https://api-staging.nekonomado.com", "https://neko-window-sharing-staging.nakanishisoya.workers.dev"]
                .contains(raw) else { return nil }
#else
            return nil
#endif
        } else {
            guard !host.lowercased().contains("staging") else { return nil }
        }
        endpoint = url
        releaseMode = mode
    }
}

/// No billing/bootstrap/invitation/member-management/report endpoint is
/// reachable through the Share Extension's transport.
struct GroupShareTransport: GroupHTTPTransport {
    let transport: any GroupHTTPTransport
    static func allows(method: String, path: String) -> Bool {
        if method == "POST", path == "/v3/group-windows/list" { return true }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "v3", parts[1] == "group-windows",
              GroupCanonical.validID(parts[2]) else { return false }
        let suffix = Array(parts.dropFirst(3))
        if method == "GET" {
            if suffix.isEmpty { return true }
            if suffix.count == 2, suffix[0] == "keys", Int(suffix[1]).map({ $0 > 0 }) == true { return true }
            if suffix.count == 2, suffix[0] == "moments", GroupCanonical.validID(suffix[1]) { return true }
            if suffix.count == 3, suffix[0] == "moments", GroupCanonical.validID(suffix[1]), suffix[2] == "hearts" { return true }
        }
        if method == "POST" {
            if suffix == ["rosters", "list"] || suffix == ["members", "list"] || suffix == ["moments", "reserve"] { return true }
            if suffix.count == 3, suffix[0] == "moments", GroupCanonical.validID(suffix[1]), suffix[2] == "commit" { return true }
        }
        if method == "PUT", suffix.count == 3, suffix[0] == "moments", GroupCanonical.validID(suffix[1]),
           ["ciphertext", "caption-ciphertext"].contains(suffix[2]) { return true }
        return false
    }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        guard let url = request.url, Self.allows(method: request.httpMethod ?? "", path: url.path) else {
            throw GroupClientError.authenticationRequired
        }
        // 1115s: everything sent from the share sheet is the person's own action.
        return try await SharingPersonAction.run { try await transport.send(request, maximumBytes: maximumBytes) }
    }
}

#if os(iOS) || NEKO_TWO_DEVICE_E2E
enum GroupShareClientFactory {
    static func make(endpoint: URL, snapshot: any GroupSecretStore, checkpoints: any GroupSecretStore,
                     transport: any GroupHTTPTransport, outboxDirectory: URL) throws -> ProductionGroupWindowClient {
        let secrets = GroupShareReadingStore(snapshot: snapshot, checkpoints: checkpoints)
        // The reading store cannot access device revocation marks.
        let client = try ProductionGroupWindowClient(endpoint: endpoint, secrets: secrets,
            transport: GroupShareTransport(transport: transport), outboxDirectory: outboxDirectory,
            revocations: checkpoints)
        return client
    }

    /// The same sender path runs in the share sheet and the two-device test.
    static func deliver(jpeg: Data, caption: String?, window: GroupWindow, operationID: UUID,
                        client: ProductionGroupWindowClient, previews: GroupSharePreviewStore?) async throws -> GroupPhoto {
        let id = try await client.sharePhotoOperation(jpeg: jpeg, caption: caption, windowID: window.id, proposed: operationID)
        var preview = GroupShareDeliveryPreview(operationID: id, windowID: window.id,
            participantID: window.myParticipantID, jpeg: jpeg, createdAt: .now)
        // A display cache failure must not prevent the person's send.
        try? previews?.begin(preview)
        let initial = preview
        do {
            let current = try await client.window(id: window.id)
            guard current.myParticipantID == window.myParticipantID else { throw GroupClientError.notMember }
            guard current.state == .active, current.deliveryStatus == .active else {
                throw GroupSubscriptionError.windowPaused
            }
            let delivered = try await client.sendSharePhoto(normalizedJPEG: jpeg, caption: caption,
                windowID: window.id, operationID: id) { photoID in
                    var reserved = initial
                    reserved.photoID = photoID
                    previews?.update(reserved)
                }
            preview.photoID = delivered.id
            preview.createdAt = delivered.createdAt
            preview.phase = .delivered
            previews?.update(preview)
            try await client.finishSharePhoto(operationID: id, photoID: delivered.id)
            return delivered
        } catch {
            if preview.phase != .delivered {
                if let pending = error as? GroupDeliveryConfirmationPending {
                    preview.photoID = pending.photoID
                    preview.phase = .unconfirmed
                } else if error as? GroupClientError == .notMember || error as? GroupClientError == .authenticationRequired {
                    previews?.remove(preview)
                    throw error
                } else {
                    preview.phase = .failed
                }
                previews?.update(preview)
            }
            throw error
        }
    }
}
#endif

#if os(iOS)
actor GroupShareService: GroupShareServing {
    private let client: ProductionGroupWindowClient
    private let snapshot: any GroupSecretStore
    private var listedWindows: [GroupWindow] = []
    private var checkedJPEG: Data?
    private let moderation: any MomentModerating
    /// 11/21m: this extension's own copies, cleared once the app says it holds
    /// nothing (「データを消す」): its checkpoints and its unsent sealed photos.
    private let checkpoints: (any GroupSecretStore)?
    private let outbox: URL?

    init(client: ProductionGroupWindowClient, snapshot: any GroupSecretStore,
         moderation: any MomentModerating, checkpoints: (any GroupSecretStore)? = nil, outbox: URL? = nil) {
        self.client = client
        self.snapshot = snapshot
        self.moderation = moderation
        self.checkpoints = checkpoints
        self.outbox = outbox
    }

    static func live() throws -> GroupShareService {
        guard let configuration = GroupShareConfiguration.current,
              let accessGroup = GroupShareAccess.accessGroup else {
            throw GroupClientError.unavailable
        }
        let endpoint = configuration.endpoint
        let namespace = configuration.releaseMode == "production"
            ? "jp.nekowidget.app.group-v3.production" : "jp.nekowidget.app.group-v3.staging"
        guard let installation = try GroupShareInstallation.existingForShare() else {
            throw GroupClientError.authenticationRequired
        }
        let snapshot = GroupShareKeychain(namespace: namespace + "." + installation, accessGroup: accessGroup)
        let checkpoints = try GroupKeychainStore(namespace: namespace + "." + installation + ".share-checkpoints")
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw GroupClientError.unavailable
        }
        let outbox = root.appendingPathComponent(namespace + ".share-outbox", isDirectory: true)
        let client = try GroupShareClientFactory.make(endpoint: endpoint, snapshot: snapshot, checkpoints: checkpoints,
            transport: GroupURLSessionTransport(), outboxDirectory: outbox)
        return GroupShareService(client: client, snapshot: snapshot, moderation: MomentModerationService(),
                                 checkpoints: checkpoints, outbox: outbox)
    }

    func destinations() async throws -> [GroupWindow] {
        // A fresh app has not created any group identity yet. Never register an
        // identity or turn a leftover legacy pairing credential into authority.
        guard try snapshot.read("identity") != nil else {
            guard try snapshot.read("host-confirmed-empty") == Data([1]) else { throw GroupClientError.authenticationRequired }
            GroupDeliverySuggestions.clear()
            await clearOwnCopies()
            return []
        }
        let windows = try await client.windows()
        listedWindows = windows
        GroupDeliverySuggestions.reconcile(windows, unreadable: await client.unreadableWindowIDs())
        return windows
    }

    func send(jpeg: Data, caption: String?, windowID: String, operationID: UUID) async throws {
        _ = try GroupPhotoCaption.normalized(caption)
        guard let chosen = listedWindows.first(where: { $0.id == windowID }) else { throw GroupClientError.notMember }
        if checkedJPEG != jpeg { try await checkPhoto(jpeg) }
        _ = try await GroupShareClientFactory.deliver(jpeg: jpeg, caption: caption, window: chosen,
            operationID: operationID, client: client, previews: GroupSharePreviewStore.current)
    }

    /// Finish the sender's safety check before the delivery button is offered.
    func checkPhoto(_ jpeg: Data) async throws {
        try GroupJPEG.validate(jpeg)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try jpeg.write(to: file, options: [.atomic, .completeFileProtection])
        try await moderation.requireSafeImage(at: file)
        checkedJPEG = jpeg
    }

    /// 11/21m: the app holds no まど (a fresh app, or 「データを消す」): what
    /// this extension kept for them goes now, not after 30 days.
    private func clearOwnCopies() async {
        if let checkpoints {
            for account in (try? checkpoints.accounts(prefix: "")) ?? [] { try? checkpoints.remove(account) }
        }
        if let outbox, let files = try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" { try? FileManager.default.removeItem(at: file) }
        }
        // 11/21s: and its request records (share-outbox/http-operations, with
        // encrypted bodies), at the same moment, not after 30 days.
        if outbox != nil { await client.removeShareExtensionOperations() }
    }
}
#endif
