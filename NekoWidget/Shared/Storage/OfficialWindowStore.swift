import CryptoKit
import Darwin
import Foundation
import Combine
import ImageIO

enum OfficialWindowConfiguration {
    static var feedURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "OfficialWindowFeedURL") as? String,
              let url = URL(string: raw) else { return nil }
        return validatedEndpoint(url)
    }

    /// The windows this build offers, then the windows this iPhone receives
    /// from people who made their own (12/29). The second part is empty until
    /// a person opens such a window's link and chooses to receive it.
    static var definitions: [PublicWindowDefinition] {
        definitions(baseFeedURL: feedURL) + PublicWindowRegistry.definitions(baseFeedURL: feedURL)
    }

    /// Public feeds stay on the configured origin, below its catalog directory.
    static func publicEndpoint(_ id: String, baseFeedURL: URL?) -> URL? {
        guard OfficialWindowCatalog.isIdentifier(id) else { return nil }
        return validatedEndpoint(validatedEndpoint(baseFeedURL)?.deletingLastPathComponent()
            .appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent("catalog.json"))
    }

    static func definitions(baseFeedURL: URL?,
                            blackCatDailyEnabled: Bool = Version1.isOn) -> [PublicWindowDefinition] {
        let endpoint = validatedEndpoint(baseFeedURL)
        // Keep public feeds on the configured origin and below its catalog directory.
        func publicEndpoint(_ id: String) -> URL? {
            validatedEndpoint(endpoint?.deletingLastPathComponent()
                .appendingPathComponent("windows", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
                .appendingPathComponent("catalog.json"))
        }
        if blackCatDailyEnabled {
            return [PublicWindowDefinition(id: "black-cats", displayName: "のわのまど",
                subtitle: "1日1枚、きょうののわ", endpoint: publicEndpoint("black-cats"), hasPage: true)]
        }
        // Public builds keep the shipped discovery and existing subscriptions.
        return [
            PublicWindowDefinition(id: OfficialWindowCatalog.sourceID,
                                   displayName: OfficialWindowCatalog.displayName,
                                   subtitle: "運営から届く猫の写真", endpoint: endpoint),
            PublicWindowDefinition(id: "nap-cats", displayName: "おひるね",
                                   subtitle: "お昼寝中の猫の写真", endpoint: publicEndpoint("nap-cats")),
            PublicWindowDefinition(id: "cat-tabby-nap", displayName: "キジ白のまど",
                                   subtitle: "この猫の写真", endpoint: publicEndpoint("cat-tabby-nap"),
                                   catID: "generated-tabby-nap")
        ]
    }

    // Existing subscriptions and Widget source IDs remain resolvable. New
    // discovery offers only the black-cat window without rewriting old data.
    private static var legacyDefinitions: [PublicWindowDefinition] {
        func publicEndpoint(_ id: String) -> URL? {
            validatedEndpoint(feedURL?.deletingLastPathComponent().appendingPathComponent("windows")
                .appendingPathComponent(id).appendingPathComponent("catalog.json"))
        }
        return [
            PublicWindowDefinition(id: "black-cats", displayName: "のわのまど",
                                   subtitle: "1日1枚、きょうののわ", endpoint: publicEndpoint("black-cats"), hasPage: true),
            PublicWindowDefinition(id: OfficialWindowCatalog.sourceID,
                                   displayName: OfficialWindowCatalog.displayName,
                                   subtitle: "運営から届く猫の写真", endpoint: feedURL),
            PublicWindowDefinition(id: "weekly-theme", displayName: "今週のテーマ",
                                   subtitle: "毎週月曜に変わる猫の写真", endpoint: publicEndpoint("weekly-theme")),
            PublicWindowDefinition(id: "nap-cats", displayName: "おひるね",
                                   subtitle: "お昼寝中の猫の写真", endpoint: publicEndpoint("nap-cats")),
            PublicWindowDefinition(id: "cat-tabby-nap", displayName: "キジ白のまど",
                                   subtitle: "この猫の写真", endpoint: publicEndpoint("cat-tabby-nap"),
                                   catID: "generated-tabby-nap")
        ]
    }

    static func definition(for windowID: String) -> PublicWindowDefinition? {
        (definitions(baseFeedURL: feedURL) + legacyDefinitions).first { $0.id == windowID }
            ?? PublicWindowRegistry.definition(for: windowID, baseFeedURL: feedURL)
    }

    static func definition(forCatID catID: String) -> PublicWindowDefinition? {
        (definitions + legacyDefinitions).first { $0.catID == catID }
    }

    static func validatedEndpoint(_ url: URL?) -> URL? {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.hasSuffix("/catalog.json") else { return nil }
        return parts.url
    }
}

/// 12/29 (みんなに公開するまど): the name and one line of a window somebody
/// made, as this iPhone remembers it. Nothing here identifies who made it or
/// who receives it.
struct ReceivedPublicWindow: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String

    init?(id: String, name: String, subtitle: String) {
        guard PublicWindowRegistry.isMadeByPerson(id), Self.isLine(name, limit: 30),
              Self.isLine(subtitle, limit: 60) else { return nil }
        self.id = id
        self.name = name
        self.subtitle = subtitle
    }

    private enum CodingKeys: String, CodingKey { case id, name, subtitle }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = try values.decode(String.self, forKey: .id)
        let name = try values.decode(String.self, forKey: .name)
        let subtitle = try values.decode(String.self, forKey: .subtitle)
        guard let window = ReceivedPublicWindow(id: id, name: name, subtitle: subtitle) else {
            throw OfficialWindowError.invalidCatalog
        }
        self = window
    }

    /// One line as its maker wrote it: no control characters, no edge spaces.
    static func isLine(_ text: String, limit: Int) -> Bool {
        !text.isEmpty && text.count <= limit
            && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
}

/// The windows made by people that this iPhone receives. The app writes the
/// list when a person starts or stops receiving one; the Widget only reads it.
enum PublicWindowRegistry {
    static let maximumWindows = 50

    /// `w-` and sixteen lowercase hex digits: the only IDs the service gives
    /// to windows people make. Build-owned windows never use this shape.
    static func isMadeByPerson(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        return bytes.count == 18 && bytes[0] == 119 && bytes[1] == 45
            && bytes.dropFirst(2).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func fileURL(_ containerURL: URL?) -> URL? {
        containerURL?.appendingPathComponent("public-windows.v1", isDirectory: true)
            .appendingPathComponent("received.json")
    }

    static func all(containerURL: URL? = SharedContainer.containerURL) -> [ReceivedPublicWindow] {
        // Most iPhones have no such file: one failed lookup and nothing is read.
        guard let url = fileURL(containerURL), FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url), data.count <= 64 * 1024,
              let windows = try? JSONDecoder().decode([ReceivedPublicWindow].self, from: data),
              windows.count <= maximumWindows, Set(windows.map(\.id)).count == windows.count else { return [] }
        return windows
    }

    static func remember(_ window: ReceivedPublicWindow, containerURL: URL? = SharedContainer.containerURL) throws {
        var windows = all(containerURL: containerURL).filter { $0.id != window.id }
        guard windows.count < maximumWindows else { throw OfficialWindowError.unavailableStorage }
        windows.append(window)
        try write(windows, containerURL: containerURL)
    }

    static func forget(_ id: String, containerURL: URL? = SharedContainer.containerURL) throws {
        let windows = all(containerURL: containerURL)
        guard windows.contains(where: { $0.id == id }) else { return }
        try write(windows.filter { $0.id != id }, containerURL: containerURL)
    }

    private static func write(_ windows: [ReceivedPublicWindow], containerURL: URL?) throws {
        guard let url = fileURL(containerURL) else { throw OfficialWindowError.unavailableStorage }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(windows).write(to: url, options: .atomic)
    }

    static func definition(_ window: ReceivedPublicWindow, baseFeedURL: URL?) -> PublicWindowDefinition {
        PublicWindowDefinition(receivedID: window.id, name: window.name, subtitle: window.subtitle,
                               endpoint: OfficialWindowConfiguration.publicEndpoint(window.id, baseFeedURL: baseFeedURL))
    }

    static func definitions(baseFeedURL: URL?, containerURL: URL? = SharedContainer.containerURL) -> [PublicWindowDefinition] {
        all(containerURL: containerURL).map { definition($0, baseFeedURL: baseFeedURL) }
    }

    static func definition(for id: String, baseFeedURL: URL?,
                           containerURL: URL? = SharedContainer.containerURL) -> PublicWindowDefinition? {
        guard isMadeByPerson(id) else { return nil }
        return all(containerURL: containerURL).first { $0.id == id }.map { definition($0, baseFeedURL: baseFeedURL) }
    }

    /// The card the service shows for one window. Only its name and line are
    /// kept; a paused or mismatched card is not a window to offer.
    static func card(from data: Data, expectedID: String) throws -> ReceivedPublicWindow {
        struct Card: Decodable {
            let schemaVersion: Int
            let windowID: String
            let name: String
            let subtitle: String
            let paused: Bool
        }
        guard data.count <= 8 * 1024, let card = try? JSONDecoder().decode(Card.self, from: data),
              card.schemaVersion == 1, card.windowID == expectedID, !card.paused,
              let window = ReceivedPublicWindow(id: card.windowID, name: card.name, subtitle: card.subtitle)
        else { throw OfficialWindowError.invalidResponse }
        return window
    }
}

struct OfficialWindowState: Codable, Sendable {
    var windowID: String = OfficialWindowCatalog.sourceID
    var subscriptionID: UUID?
    var endpoint: URL?
    var catalog: OfficialWindowCatalog?
    var checkedAt: Date?
    var imageRevision: UUID?
    // Never encoded or trusted from disk. The reading store supplies its build-owned constraint.
    var expectedCatID: String? = nil

    static let empty = Self()
    var isSubscribed: Bool {
        subscriptionID != nil && endpoint != nil
    }
    var photos: [OfficialCatPhoto] {
        guard isSubscribed, let catalog,
              (try? catalog.validate(at: Date(), expectedChannelID: windowID, expectedCatID: expectedCatID)) != nil else { return [] }
        return catalog.availablePhotos(at: Date())
    }
    /// Today's photos plus the next day's prefetched photo. Never a display list.
    var retainedPhotos: [OfficialCatPhoto] {
        guard isSubscribed, let catalog,
              (try? catalog.validate(at: Date(), expectedChannelID: windowID, expectedCatID: expectedCatID)) != nil else { return [] }
        return catalog.retainedPhotos(at: Date())
    }
    func widgetPhotos(at date: Date) -> [OfficialCatPhoto] {
        guard isSubscribed, let catalog,
              (try? catalog.validate(at: date, expectedChannelID: windowID, expectedCatID: expectedCatID)) != nil else { return [] }
        return catalog.widgetPhotos(at: date)
    }
    /// 11/21m: every photo the current catalog allows at `date` (newest
    /// first), for a Widget whose newest image has not arrived yet.
    func availablePhotos(at date: Date) -> [OfficialCatPhoto] {
        guard isSubscribed, let catalog,
              (try? catalog.validate(at: date, expectedChannelID: windowID, expectedCatID: expectedCatID)) != nil else { return [] }
        return catalog.availablePhotos(at: date)
    }

    private enum CodingKeys: String, CodingKey {
        case windowID, subscriptionID, endpoint, catalog, checkedAt, imageRevision
    }
}

extension OfficialWindowState {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Only records written before public-window scoping omit this field.
        windowID = try values.decodeIfPresent(String.self, forKey: .windowID) ?? OfficialWindowCatalog.sourceID
        subscriptionID = try values.decodeIfPresent(UUID.self, forKey: .subscriptionID)
        endpoint = try values.decodeIfPresent(URL.self, forKey: .endpoint)
        catalog = try values.decodeIfPresent(OfficialWindowCatalog.self, forKey: .catalog)
        checkedAt = try values.decodeIfPresent(Date.self, forKey: .checkedAt)
        imageRevision = try values.decodeIfPresent(UUID.self, forKey: .imageRevision)
    }
}

/// One atomic state file and a cross-process lock isolate this opt-in feed from
/// private sharing. A subscription generation prevents an in-flight refresh
/// from restoring content after the person stops receiving it.
struct OfficialWindowStore: Sendable {
    static var shared: Self {
        Self(directory: SharedContainer.containerURL?.appendingPathComponent("official-window.v1", isDirectory: true),
             endpoint: OfficialWindowConfiguration.feedURL)
    }
    private static let processLock = NSLock()
    let directory: URL?
    let definition: PublicWindowDefinition
    var windowID: String { definition.id }
    var displayName: String { definition.displayName }
    var endpoint: URL? { OfficialWindowConfiguration.validatedEndpoint(definition.endpoint) }

    init(directory: URL?, endpoint: URL?) {
        self.init(directory: directory, definition: PublicWindowDefinition(
            id: OfficialWindowCatalog.sourceID, displayName: OfficialWindowCatalog.displayName,
            subtitle: "運営から届く猫の写真", endpoint: endpoint
        ))
    }

    init(directory: URL?, definition: PublicWindowDefinition) {
        self.directory = OfficialWindowCatalog.isIdentifier(definition.id)
            && (definition.catID.map(OfficialWindowCatalog.isIdentifier) ?? true) ? directory : nil
        self.definition = definition
    }

    static func forWindow(_ definition: PublicWindowDefinition,
                          containerURL: URL? = SharedContainer.containerURL) -> Self {
        let directory: URL?
        if !OfficialWindowCatalog.isIdentifier(definition.id) {
            directory = nil
        } else if definition.id == OfficialWindowCatalog.sourceID {
            directory = containerURL?.appendingPathComponent("official-window.v1", isDirectory: true)
        } else {
            directory = containerURL?.appendingPathComponent("public-windows.v1", isDirectory: true)
                .appendingPathComponent(definition.id, isDirectory: true)
        }
        return Self(directory: directory, definition: definition)
    }

    func snapshot() -> OfficialWindowState {
        (try? locked { root in
            var state = try read(root)
            if let catalog = state.catalog,
               (try? catalog.validate(at: Date(), expectedChannelID: windowID, expectedCatID: definition.catID)) == nil {
                state.catalog = nil
            }
            return state
        }) ?? OfficialWindowState(windowID: windowID)
    }

    func setSubscribed(_ subscribed: Bool) throws {
        guard !subscribed || endpoint != nil else { throw OfficialWindowError.notConfigured }
        // 12/29: a window a person made is listed on this iPhone exactly while
        // it is received. Listed first, so a received window is never unnamed;
        // unlisted last, so a stopped one is never left receiving.
        let container = PublicWindowRegistry.isMadeByPerson(windowID)
            ? directory?.deletingLastPathComponent().deletingLastPathComponent() : nil
        if subscribed, PublicWindowRegistry.isMadeByPerson(windowID) {
            guard let container, let window = ReceivedPublicWindow(id: windowID, name: definition.displayName,
                                                                   subtitle: definition.subtitle) else {
                throw OfficialWindowError.notConfigured
            }
            try PublicWindowRegistry.remember(window, containerURL: container)
        }
        do {
            try locked { root in
                let state = OfficialWindowState(windowID: windowID, subscriptionID: subscribed ? UUID() : nil, endpoint: endpoint)
                try SuspensionSafeFileLock.checkExpiration()
                try AtomicJSON.write(state, to: root.appendingPathComponent("state.json"))
                try purgeImages(in: root, keeping: [])
            }
        } catch {
            if subscribed, let container, snapshot().isSubscribed == false {
                try? PublicWindowRegistry.forget(windowID, containerURL: container)
            }
            throw error
        }
        if !subscribed, let container { try PublicWindowRegistry.forget(windowID, containerURL: container) }
    }

    func imageURL(for photo: OfficialCatPhoto) -> URL? {
        try? locked { root -> URL? in
            let state = try read(root)
            // A Widget may render the 00:00 entry ahead of time, so the
            // prefetched next-day image is readable; lists still use photos.
            guard state.retainedPhotos.contains(photo) else { return nil }
            let url = root.appendingPathComponent(photo.imageFilename)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    func imageURL(filename: String) -> URL? {
        try? locked { root -> URL? in
            let state = try read(root)
            guard state.retainedPhotos.contains(where: { $0.imageFilename == filename }) else { return nil }
            let url = root.appendingPathComponent(filename)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    func accept(_ catalog: OfficialWindowCatalog, for request: OfficialWindowState) throws {
        try catalog.validate(at: Date(), expectedChannelID: windowID, expectedCatID: definition.catID)
        try locked { root in
            var state = try read(root)
            guard state.isSubscribed, state.subscriptionID == request.subscriptionID,
                  state.windowID == windowID, request.windowID == windowID,
                  state.endpoint == endpoint, request.endpoint == endpoint else { throw OfficialWindowError.subscriptionChanged }
            // A slow, older request must not undo a withdrawal or a newer edition.
            guard state.catalog.map({ $0.generatedAt < catalog.generatedAt || $0 == catalog }) ?? true
            else { throw OfficialWindowError.invalidCatalog }
            state.catalog = catalog
            state.checkedAt = Date()
            try SuspensionSafeFileLock.checkExpiration()
            try AtomicJSON.write(state, to: root.appendingPathComponent("state.json"))
            try purgeImages(in: root, keeping: Set(state.retainedPhotos.map(\.imageFilename)))
        }
    }

    func saveImage(_ data: Data, photo: OfficialCatPhoto, for request: OfficialWindowState) throws {
        try OfficialWindowImageValidator.validate(data, photo: photo)
        try locked { root in
            var state = try read(root)
            guard state.isSubscribed, state.subscriptionID == request.subscriptionID,
                  state.windowID == windowID, request.windowID == windowID,
                  state.endpoint == endpoint, request.endpoint == endpoint,
                  state.retainedPhotos.contains(photo) else { throw OfficialWindowError.subscriptionChanged }
            let url = root.appendingPathComponent(photo.imageFilename)
            try SuspensionSafeFileLock.checkExpiration()
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path
            )
            state.imageRevision = UUID()
            try AtomicJSON.write(state, to: root.appendingPathComponent("state.json"))
        }
    }

    private func read(_ root: URL) throws -> OfficialWindowState {
        let url = root.appendingPathComponent("state.json")
        do {
            var state = try AtomicJSON.read(OfficialWindowState.self, from: url)
            guard state.windowID == windowID, state.endpoint == endpoint else {
                return OfficialWindowState(windowID: windowID)
            }
            guard state.catalog.map({ $0.channelID == windowID }) ?? true else { throw OfficialWindowError.invalidCatalog }
            state.expectedCatID = definition.catID
            return state
        }
        catch {
            if SharingFileReadFailureClassifier.disposition(error) == .missing { return OfficialWindowState(windowID: windowID) }
            throw error
        }
    }

    private func purgeImages(in root: URL, keeping names: Set<String>) throws {
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            guard name.hasSuffix(".jpg"), OfficialWindowCatalog.isSHA256(String(name.dropLast(4))),
                  !names.contains(name), url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL
            else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func locked<T>(_ operation: (URL) throws -> T) throws -> T {
        Self.processLock.lock()
        defer { Self.processLock.unlock() }
        guard let root = directory else { throw OfficialWindowError.unavailableStorage }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let descriptor = Darwin.open(root.appendingPathComponent("store.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw OfficialWindowError.unavailableStorage }
        defer { Darwin.close(descriptor) }
        return try SuspensionSafeFileLock.withExclusive(descriptor, failure: { _ in OfficialWindowError.unavailableStorage }) {
            return try operation(root)
        }
    }
}

enum OfficialWindowImageValidator {
    static func validate(_ data: Data, photo: OfficialCatPhoto) throws {
        guard data.count <= 4 * 1024 * 1024,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == photo.sha256,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == photo.width,
              properties[kCGImagePropertyPixelHeight] as? Int == photo.height
        else { throw OfficialWindowError.invalidImage }
    }
}

/// A single public preview lives only in the browsing screen's memory. It is
/// never accepted by the subscription store or exposed to a Widget timeline.
struct OfficialWindowPreview: Sendable {
    let catalog: OfficialWindowCatalog
    let photo: OfficialCatPhoto?
    let imageData: Data?

    func availablePhoto(at date: Date = Date()) -> OfficialCatPhoto? {
        guard let photo, imageData != nil,
              catalog.availablePhotos(at: date).contains(photo) else { return nil }
        return photo
    }
}

@MainActor
final class OfficialWindowPreviewModel: ObservableObject {
    let windowID: String
    private let expectedCatID: String?
    @Published private(set) var content: OfficialWindowPreview?
    @Published private(set) var isLoading = false
    @Published private(set) var hasChecked = false
    @Published private(set) var failed = false
    private var generation = UUID()
    private var loadingTask: Task<Void, Never>?

    init(windowID: String = OfficialWindowCatalog.sourceID, catID: String? = nil) {
        self.windowID = windowID
        self.expectedCatID = OfficialWindowConfiguration.definition(for: windowID)?.catID ?? catID
    }

    func load(force: Bool = false, using fetch: @escaping () async throws -> OfficialWindowPreview) async {
        if let loadingTask { await loadingTask.value; return }
        guard force || !hasChecked else { return }
        let request = generation
        isLoading = true
        // Moving from discovery into the photo must not cancel its preview or
        // start a second download. Both screens await this one memory-only task.
        let task = Task { await self.performLoad(request: request, using: fetch) }
        loadingTask = task
        await task.value
    }

    private func performLoad(request: UUID, using fetch: () async throws -> OfficialWindowPreview) async {
        defer {
            if request == generation {
                isLoading = false
                hasChecked = true
                loadingTask = nil
            }
        }
        do {
            let next = try await fetch()
            try Task.checkCancellation()
            guard request == generation else { return }
            try next.catalog.validate(at: Date(), expectedChannelID: windowID, expectedCatID: expectedCatID)
            guard content.map({ $0.catalog.generatedAt < next.catalog.generatedAt || $0.catalog == next.catalog }) ?? true else {
                throw OfficialWindowError.invalidCatalog
            }
            content = next
            failed = next.availablePhoto() == nil && !next.catalog.availablePhotos(at: Date()).isEmpty
        } catch is CancellationError {
            return
        } catch {
            if request == generation { failed = true }
        }
    }

    func clear() {
        generation = UUID()
        loadingTask?.cancel()
        loadingTask = nil
        content = nil
        isLoading = false
        hasChecked = false
        failed = false
    }
}

private final class OfficialWindowRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Public feed URLs are pinned by the build. Do not follow third-party,
        // authentication, or downgraded redirects, even for image requests.
        completionHandler(nil)
    }
}

actor OfficialWindowClient {
    static let shared = OfficialWindowClient()
    private struct StoreKey: Hashable {
        let windowID: String
        let endpoint: URL?
        let directory: URL?
        let catID: String?

        init(_ store: OfficialWindowStore) {
            windowID = store.windowID
            endpoint = store.endpoint
            directory = store.directory?.standardizedFileURL
            catID = store.definition.catID
        }
    }
    private struct Pending {
        let id: UUID
        let subscription: UUID
        let imageCount: Int
        let task: Task<Void, Error>
    }
    private var pending: [StoreKey: Pending] = [:]
    private let previewEndpoint: URL?
    #if OFFICIAL_WINDOW_CHECKS
    private var previewProtocolClasses: [AnyClass]? = nil
    #endif

    init() { previewEndpoint = nil }

    #if OFFICIAL_WINDOW_CHECKS
    // The standalone boundary runner supplies only an in-process URLProtocol.
    // Release builds cannot override the configured endpoint or transport.
    init(previewEndpoint: URL, protocolClasses: [AnyClass]) {
        self.previewEndpoint = previewEndpoint
        self.previewProtocolClasses = protocolClasses
    }
    #endif

    func refresh(store: OfficialWindowStore = .shared, maximumImages: Int = 1) async throws {
        let request = store.snapshot()
        guard request.isSubscribed, let subscription = request.subscriptionID else { return }
        let key = StoreKey(store)
        let imageCount = max(1, min(6, maximumImages))
        if let existing = pending[key] {
            let result = await existing.task.result
            if pending[key]?.id == existing.id { pending[key] = nil }
            if existing.subscription != subscription || existing.imageCount < imageCount {
                try await refresh(store: store, maximumImages: imageCount)
            } else {
                try result.get()
            }
            return
        }
        let id = UUID()
        let task = Task { try await self.performRefresh(store: store, request: request, maximumImages: imageCount) }
        pending[key] = Pending(id: id, subscription: subscription, imageCount: imageCount, task: task)
        defer { if pending[key]?.id == id { pending[key] = nil } }
        try await task.value
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        #if OFFICIAL_WINDOW_CHECKS
        if let previewProtocolClasses { configuration.protocolClasses = previewProtocolClasses }
        #endif
        return URLSession(configuration: configuration, delegate: OfficialWindowRedirectPolicy(), delegateQueue: nil)
    }

    /// Read only the build-configured public endpoint. Browsing does not create
    /// a subscription, write a cache, or change any existing received content.
    func preview(store: OfficialWindowStore = .shared) async throws -> OfficialWindowPreview {
        var configuredEndpoint = store.endpoint
        #if OFFICIAL_WINDOW_CHECKS
        // Preserve the old standalone preview test initializer. Explicit
        // scoped stores always use their own endpoint, including window B.
        if configuredEndpoint == nil, store.windowID == OfficialWindowCatalog.sourceID {
            configuredEndpoint = OfficialWindowConfiguration.validatedEndpoint(previewEndpoint)
        }
        #endif
        guard OfficialWindowCatalog.isIdentifier(store.windowID), let endpoint = configuredEndpoint else {
            throw OfficialWindowError.notConfigured
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let catalog = try await fetchCatalog(endpoint, expectedChannelID: store.windowID, expectedCatID: store.definition.catID, session: session)
        guard let photo = catalog.availablePhotos(at: Date()).first else {
            return OfficialWindowPreview(catalog: catalog, photo: nil, imageData: nil)
        }
        let url = endpoint.deletingLastPathComponent().appendingPathComponent(photo.imageFilename)
        do {
            let data = try await fetch(url, session: session, limit: 4 * 1024 * 1024, contentType: "image/jpeg")
            try OfficialWindowImageValidator.validate(data, photo: photo)
            try catalog.validate(at: Date(), expectedChannelID: store.windowID, expectedCatID: store.definition.catID)
            return OfficialWindowPreview(catalog: catalog, photo: photo, imageData: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A known new allowlist must replace the preview even if its image
            // fails. Never keep showing a photo removed by this catalog.
            try catalog.validate(at: Date(), expectedChannelID: store.windowID, expectedCatID: store.definition.catID)
            return OfficialWindowPreview(catalog: catalog, photo: nil, imageData: nil)
        }
    }

    /// 12/29 (みんなに公開するまど): read the name and line of a window a person
    /// made, from the configured origin only. Nothing is stored and nothing
    /// about this iPhone is sent; the window is kept only once it is received.
    func card(windowID: String, baseFeedURL: URL? = OfficialWindowConfiguration.feedURL) async throws -> ReceivedPublicWindow {
        guard PublicWindowRegistry.isMadeByPerson(windowID),
              let catalog = OfficialWindowConfiguration.publicEndpoint(windowID, baseFeedURL: baseFeedURL) else {
            throw OfficialWindowError.notConfigured
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let data = try await fetch(catalog.deletingLastPathComponent().appendingPathComponent("window.json"),
                                   session: session, limit: 8 * 1024, contentType: "application/json")
        return try PublicWindowRegistry.card(from: data, expectedID: windowID)
    }

    /// 12/29 (みんなに公開するまど): tell the service that this iPhone starts
    /// or stops receiving a window a person made, or reports it. The body is
    /// only what the caller hands in; the answer's status is all that is read.
    func send(_ method: String, windowID: String, action: String, body: [String: String],
              baseFeedURL: URL? = OfficialWindowConfiguration.feedURL) async throws -> Int {
        guard PublicWindowRegistry.isMadeByPerson(windowID), action == "receivers" || action == "reports",
              method == "POST" || (method == "DELETE" && action == "receivers"),
              let catalog = OfficialWindowConfiguration.publicEndpoint(windowID, baseFeedURL: baseFeedURL) else {
            throw OfficialWindowError.notConfigured
        }
        // <base>/windows/<id>/catalog.json → <base>/v1/windows/<id>/<action>
        let url = catalog.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("v1").appendingPathComponent("windows")
            .appendingPathComponent(windowID).appendingPathComponent(action)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw OfficialWindowError.invalidResponse }
        return http.statusCode
    }

    private func fetchCatalog(_ endpoint: URL, expectedChannelID: String, expectedCatID: String?, session: URLSession) async throws -> OfficialWindowCatalog {
        let data = try await fetch(endpoint, session: session, limit: 256 * 1024, contentType: "application/json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let catalog = try decoder.decode(OfficialWindowCatalog.self, from: data)
        try catalog.validate(at: Date(), expectedChannelID: expectedChannelID, expectedCatID: expectedCatID)
        return catalog
    }

    private func performRefresh(store: OfficialWindowStore, request: OfficialWindowState, maximumImages: Int) async throws {
        guard request.windowID == store.windowID, let endpoint = request.endpoint,
              endpoint == store.endpoint else { throw OfficialWindowError.subscriptionChanged }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let catalog = try await fetchCatalog(endpoint, expectedChannelID: store.windowID, expectedCatID: store.definition.catID, session: session)
        // Persist the new allowlist before media downloads: removal/pause works
        // even when a new photo subsequently fails to download.
        try store.accept(catalog, for: request)
        for photo in catalog.availablePhotos(at: Date()).prefix(max(1, min(6, maximumImages))) {
            try Task.checkCancellation()
            if store.imageURL(for: photo) != nil { continue }
            let url = endpoint.deletingLastPathComponent().appendingPathComponent(photo.imageFilename)
            let image = try await fetch(url, session: session, limit: 4 * 1024 * 1024, contentType: "image/jpeg")
            try store.saveImage(image, photo: photo, for: request)
        }
        // Hold the next day's photo now, so the Widget can switch at 00:00 JST
        // without a network refresh. A failure here retries on the next refresh.
        if let upcoming = catalog.nextPublication(after: Date()),
           store.imageURL(for: upcoming) == nil {
            try Task.checkCancellation()
            let url = endpoint.deletingLastPathComponent().appendingPathComponent(upcoming.imageFilename)
            if let image = try? await fetch(url, session: session, limit: 4 * 1024 * 1024, contentType: "image/jpeg") {
                try? store.saveImage(image, photo: upcoming, for: request)
            }
        }
    }

    private func fetch(_ url: URL, session: URLSession, limit: Int, contentType: String) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(contentType, forHTTPHeaderField: "Accept")
        if OfficialWindowCatalog.usesDeviceDay && url.deletingLastPathComponent().lastPathComponent == "black-cats" {
            request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Window-Time-Zone")
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == url, http.mimeType == contentType,
              http.expectedContentLength <= Int64(limit) else { throw OfficialWindowError.invalidResponse }
        var result = Data()
        for try await byte in bytes {
            guard result.count < limit else { throw OfficialWindowError.invalidResponse }
            result.append(byte)
        }
        return result
    }
}
