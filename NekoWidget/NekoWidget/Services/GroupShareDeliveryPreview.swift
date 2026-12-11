import Foundation

/// A short-lived, display-only copy of the sender's checked photo. Only the
/// extension sends; the host's normal receive path still verifies and acknowledges.
struct GroupShareDeliveryPreview: Codable, Equatable, Sendable {
    enum Phase: String, Codable { case sending, delivered, unconfirmed, failed }
    let operationID: UUID
    let windowID: String
    let participantID: String
    let jpeg: Data
    var createdAt: Date
    var phase: Phase = .sending
    var photoID: String?

    var nextChangeAt: Date {
        switch phase {
        case .sending: createdAt.addingTimeInterval(120)
        case .unconfirmed: createdAt.addingTimeInterval(600)
        case .delivered: createdAt.addingTimeInterval(GroupSharePreviewStore.lifetime)
        case .failed: createdAt
        }
    }

    func begin(in store: GroupSharePreviewStore?, current: GroupWindow) throws {
        guard current.id == windowID, current.myParticipantID == participantID else { throw GroupClientError.notMember }
        guard current.state == .active, current.deliveryStatus == .active else {
            throw GroupSubscriptionError.windowPaused
        }
        // The display cache is optional; only the window checks can block sending.
        try? store?.begin(self)
    }

    func handleSendError(_ error: Error, in store: GroupSharePreviewStore?) {
        if let pending = error as? GroupDeliveryConfirmationPending {
            var uncertain = self
            uncertain.photoID = pending.photoID
            uncertain.phase = .unconfirmed
            store?.update(uncertain)
        } else {
            store?.remove(self)
        }
    }
}

struct GroupSharePreviewStore: Sendable {
    let root: URL
    static let notification = "jp.nekowidget.group-share-preview-changed"
    fileprivate static let lifetime: TimeInterval = 86_400

#if os(iOS)
    static var current: Self? {
#if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--share-preview-fixture") {
            return Self(root: FileManager.default.temporaryDirectory.appendingPathComponent("fixture-share-preview"))
        }
#endif
        guard let mode = Bundle.main.object(forInfoDictionaryKey: "SharingReleaseMode") as? String,
              ["production", "media-staging"].contains(mode),
              let installation = try? GroupShareInstallation.existingForShare(),
              let container = SharedContainer.containerURL else { return nil }
        return Self(root: container.appendingPathComponent("group-share-previews-v1")
            .appendingPathComponent(mode).appendingPathComponent(installation))
    }

    static func forHost(windowID: String) -> Self? {
        guard let store = current, GroupCanonical.validID(windowID),
              FileManager.default.fileExists(atPath: store.folder(windowID).path) else { return nil }
#if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--share-preview-fixture") { return store }
#endif
        let installation = store.root.lastPathComponent
        guard GroupShareInstallation.isCurrentHost(installation),
              let accessGroup = GroupShareAccess.accessGroup else { return nil }
        let mode = store.root.deletingLastPathComponent().lastPathComponent
        let namespace = "jp.nekowidget.app.group-v3." + (mode == "production" ? "production" : "staging")
        let snapshot = GroupShareKeychain(namespace: namespace + "." + installation, accessGroup: accessGroup)
        guard (try? snapshot.read("identity")) != nil, (try? snapshot.read("window:" + windowID)) != nil else { return nil }
        return store
    }

    static func pruneForHost() async {
        await Task.detached(priority: .utility) {
            guard let store = current else { return }
            store.prune()
        }.value
    }
#endif

    private func folder(_ windowID: String) -> URL { root.appendingPathComponent(windowID, isDirectory: true) }
    private func file(_ preview: GroupShareDeliveryPreview) -> URL {
        folder(preview.windowID).appendingPathComponent(preview.operationID.uuidString + ".plist")
    }

    func begin(_ preview: GroupShareDeliveryPreview) throws {
        guard GroupCanonical.validID(preview.windowID), GroupCanonical.validID(preview.participantID) else {
            throw GroupClientError.invalidResponse
        }
        // Keep only short-lived local copies even when a window is never reopened.
        let fm = FileManager.default
        prune()
        var directory = folder(preview.windowID)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try write(preview)
    }

    func update(_ preview: GroupShareDeliveryPreview) {
        // Leaving a window or erasing the account removes its directory. A
        // delayed response from the extension must not recreate that directory.
        guard FileManager.default.fileExists(atPath: file(preview).path) else { return }
        try? write(preview)
    }

    private func changed() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.notification as CFString), nil, nil, true)
    }

    private func write(_ preview: GroupShareDeliveryPreview) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
#if os(iOS)
        try encoder.encode(preview).write(to: file(preview), options: [.atomic, .completeFileProtection])
#else
        try encoder.encode(preview).write(to: file(preview), options: .atomic)
#endif
        changed()
    }

    private func files(in directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }

    private func read(_ url: URL, windowID: String, now: Date) -> GroupShareDeliveryPreview? {
        guard url.pathExtension == "plist",
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        if now.timeIntervalSince(date) >= Self.lifetime {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard let data = try? Data(contentsOf: url),
              var value = try? PropertyListDecoder().decode(GroupShareDeliveryPreview.self, from: data),
              value.windowID == windowID, url.deletingPathExtension().lastPathComponent == value.operationID.uuidString
        else { return nil }
        if value.phase == .sending && now >= value.nextChangeAt { value.phase = .unconfirmed }
        // Older extension versions persisted .failed. A killed extension may
        // leave .sending without a reservation ID, even after verified receipt.
        guard value.phase != .failed, now < value.nextChangeAt else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return value
    }

    func prune(now: Date = .now) {
        for window in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for url in files(in: window) {
                _ = read(url, windowID: window.lastPathComponent, now: now)
            }
        }
    }

    func previews(windowID: String, participantID: String?, now: Date = .now) -> [GroupShareDeliveryPreview] {
        guard GroupCanonical.validID(windowID) else { return [] }
        return files(in: folder(windowID)).compactMap { url -> GroupShareDeliveryPreview? in
            guard let value = read(url, windowID: windowID, now: now),
                  participantID == nil || value.participantID == participantID else { return nil }
            return value
        }.sorted { $0.createdAt > $1.createdAt }
    }

    func windowIDsWithPreviews() -> [String] {
        files(in: root).map(\.lastPathComponent).filter(GroupCanonical.validID)
    }

    func deliveredReceipts(windowID: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for preview in previews(windowID: windowID, participantID: nil) where preview.phase == .delivered {
            if let id = preview.photoID { result[preview.participantID, default: []].append(id) }
        }
        return result
    }

    func remove(_ preview: GroupShareDeliveryPreview) {
        guard GroupCanonical.validID(preview.windowID) else { return }
        guard (try? FileManager.default.removeItem(at: file(preview))) != nil else { return }
        changed()
    }

    func clear(windowID: String? = nil) {
        if let windowID, !GroupCanonical.validID(windowID) { return }
        let directory = windowID.map(folder) ?? root
        guard (try? FileManager.default.removeItem(at: directory)) != nil else { return }
        changed()
    }
}
