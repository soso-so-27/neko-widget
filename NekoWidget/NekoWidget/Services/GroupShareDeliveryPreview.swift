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
}

struct GroupSharePreviewStore: Sendable {
    let root: URL
    static let notification = "jp.nekowidget.group-share-preview-changed"
    private static let lifetime: TimeInterval = 86_400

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
        for window in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            _ = recentFiles(in: window, now: .now)
        }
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

    private func recentFiles(in directory: URL, now: Date) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { url in
            guard url.pathExtension == "plist",
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            if now.timeIntervalSince(date) < Self.lifetime { return true }
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    func previews(windowID: String, participantID: String?, now: Date = .now) -> [GroupShareDeliveryPreview] {
        guard GroupCanonical.validID(windowID) else { return [] }
        return recentFiles(in: folder(windowID), now: now).compactMap { url -> GroupShareDeliveryPreview? in
            guard let data = try? Data(contentsOf: url),
                  var value = try? PropertyListDecoder().decode(GroupShareDeliveryPreview.self, from: data),
                  value.windowID == windowID, participantID == nil || value.participantID == participantID,
                  url.deletingPathExtension().lastPathComponent == value.operationID.uuidString else { return nil }
            // If iOS killed the extension, it cannot report the result.
            if value.phase == .sending && now.timeIntervalSince(value.createdAt) >= 120 { value.phase = .unconfirmed }
            return value
        }.sorted { $0.createdAt > $1.createdAt }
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
