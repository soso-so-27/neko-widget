import Foundation
import Photos
import WidgetKit

/// Anonymous daily usage counts (spec 11/7). Main app only.
///
/// `count` changes memory only. The file (Application Support, excluded from
/// backup) is written when the app goes to the background or when the day
/// changes, never per tap or while scrolling. On becoming active, the earlier
/// days (up to 7) are sent once each to Info.plist `UsageReportURL`; an empty
/// or non-https value sends nothing. `setEnabled(false)` stops counting and
/// deletes what is kept; 設定 has no switch since 11/8 (the policy tells it),
/// and an earlier 「オフ」 stays off.
final class UsageCounter: @unchecked Sendable {
    static let shared = UsageCounter()
    /// Settings' toggle. Absent means on (the spec's default).
    static let enabledKey = "usageReporting.enabled"

    private let lock = NSLock()
    private var ledger: UsageLedger?
    private var enabled: Bool
    private var lastDay: String?
    private var sending = false
    private var widgetPlaced = false
    private var deliveredReach: UsageReachPayload?
    private let calendar = UsageDayKey.calendar()

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func count(_ event: UsageEvent) {
        lock.lock(); defer { lock.unlock() }
        guard enabled else { return }
        let today = UsageDayKey.string(for: .now, calendar: calendar)
        loadLocked()
        ledger?.record(event, day: today)
        noteDayLocked(today)
    }

    // Only local retry attribution. The random send-operation ID never enters a usage report.
    private static let pendingPhotoSources = "usageReporting.pendingWindowPhotoSources"

    func rememberWindowPhoto(_ source: WindowPhotoSource?, operation: UUID) {
        guard let source else { return }
        locked {
            guard enabled else { return }
            var records = pendingWindowPhotos()
            records[operation.uuidString] = [source.rawValue, String(Date.now.timeIntervalSince1970)]
            UserDefaults.standard.set(records, forKey: Self.pendingPhotoSources)
        }
    }

    private func pendingWindowPhotos() -> [String: [String]] {
        let stored = UserDefaults.standard.dictionary(forKey: Self.pendingPhotoSources) as? [String: [String]] ?? [:]
        let cutoff = Date.now.addingTimeInterval(-ProductionGroupWindowClient.outboxRetention).timeIntervalSince1970
        return stored.filter { $0.value.count == 2 && (Double($0.value[1]) ?? 0) >= cutoff }
    }

    func windowPhotoSource(operation: UUID) -> WindowPhotoSource? {
        locked { pendingWindowPhotos()[operation.uuidString]?.first.flatMap(WindowPhotoSource.init(rawValue:)) }
    }

    func forgetWindowPhoto(operation: UUID) {
        locked {
            var records = pendingWindowPhotos()
            records.removeValue(forKey: operation.uuidString)
            UserDefaults.standard.set(records, forKey: Self.pendingPhotoSources)
        }
    }

    func windowPhotoDelivered(operation: UUID) {
        count(.madoPhotoSent)
        if let source = windowPhotoSource(operation: operation) {
            count(source.deliveredEvent)
            forgetWindowPhoto(operation: operation)
        }
    }

    /// Counts `event` the first time it ever happens on this iPhone (cats_found).
    func countFirstTime(_ event: UsageEvent) {
        locked {
            guard enabled else { return }
            let key = "usageReporting.first." + event.name
            guard !UserDefaults.standard.bool(forKey: key) else { return }
            UserDefaults.standard.set(true, forKey: key)
            let today = UsageDayKey.string(for: .now, calendar: calendar)
            loadLocked()
            ledger?.record(event, day: today, openingApp: event == .firstOpen ? Self.appVersion() : nil)
            noteDayLocked(today)
        }
    }

    /// Settings calls this when the toggle changes. Off deletes the kept days.
    func setEnabled(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        enabled = value
        guard !value else { return }
        deliveredReach = nil
        ledger = UsageLedger()
        UserDefaults.standard.removeObject(forKey: Self.pendingPhotoSources)
        lastDay = nil
        if let url = Self.fileURL() { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Lifecycle (ProductionAppRootView)

    @MainActor
    func appBecameActive(viewModel: AppViewModel, plus: Bool) async {
        guard isEnabled else { return }
        // WidgetKit unable to answer keeps the last known value.
        let lastWidget = locked { widgetPlaced }
        let widget = await Self.anyWidgetPlaced() ?? lastWidget
        let state = Self.state(viewModel: viewModel, plus: plus, widget: widget)
        // 11/23: clears are made in the Widget, which cannot count; their
        // times are read here, before any day is sent (times only).
        let cleared = CloudyWindowStore.shared.clearedTimes()
        let now = Date.now
        let today = UsageDayKey.string(for: now, calendar: calendar)
        let endpoint = Self.endpoint()
        let jobs: [UsageDayRecord] = locked {
            widgetPlaced = widget
            guard enabled else { return [] }
            loadLocked()
            ledger?.recordCloudyClears(cleared, now: now, calendar: calendar)
            ledger?.markOpened(day: today)
            ledger?.setState(state, day: today)
            ledger?.prune(today: today, calendar: calendar)
            noteDayLocked(today)
            guard endpoint != nil, !sending else { return [] }
            let pending = ledger?.pending(today: today, calendar: calendar) ?? []
            sending = !pending.isEmpty
            return pending
        }
        guard let endpoint, !jobs.isEmpty else { return }
        // Not tied to the view's task: a short trip to Control Center must not
        // cancel the sends.
        Task.detached(priority: .utility) { await self.send(jobs, to: endpoint, fallbackState: state) }
    }

    private func send(_ jobs: [UsageDayRecord], to endpoint: URL, fallbackState state: UsageState) async {
        let sender = UsageReportSender(endpoint: endpoint)
        for record in jobs {
            let payload = UsageReportPayload(record: record, fallbackState: state,
                                             app: Self.appVersion(), os: Self.osVersion())
            if record.dailyAccepted != true {
                guard let body = try? payload.body(), await sender.post(body) else { continue }
                locked { ledger?.acknowledgeDaily(record) }
            }
            // If iOS suspended the first exit early, retry those same reaches
            // with their original batch. A normal report remains independent.
            if let snapshot = locked({ enabled ? ledger?.snapshot(for: record, app: payload.app, os: payload.os) : nil }) {
                guard let data = try? snapshot.body(), await sender.post(data) else { continue }
            }
            // Kept in memory until the next background write; a resend before
            // then carries the same batch, which the server counts once.
            locked { ledger?.remove(day: record.day, batch: record.batch) }
        }
        sender.finish()
        locked { sending = false }
    }

    /// Count an exit even when there is no second launch. Unchanged stages
    /// do not start a new request. No activity is recorded per photo or tap.
    @MainActor
    func appEnteredBackground(viewModel: AppViewModel, plus: Bool) -> (@Sendable () async -> Void)? {
        lock.lock(); defer { lock.unlock() }
        guard enabled, ledger != nil else { return nil }
        let today = UsageDayKey.string(for: .now, calendar: calendar)
        ledger?.setState(Self.state(viewModel: viewModel, plus: plus, widget: widgetPlaced), day: today)
        ledger?.prune(today: today, calendar: calendar)
        writeLocked()
        guard let endpoint = Self.endpoint(),
              let record = ledger?.days.first(where: { $0.day == today }),
              let snapshot = ledger?.snapshot(for: record, app: Self.appVersion(), os: Self.osVersion()),
              snapshot != deliveredReach else { return nil }
        return { [weak self] in
            guard let self, self.isEnabled, !Task.isCancelled, let data = try? snapshot.body() else { return }
            let sender = UsageReportSender(endpoint: endpoint)
            defer { sender.finish() }
            if await sender.post(data) {
                self.locked { if self.enabled { self.deliveredReach = snapshot } }
            }
        }
    }

    private var isEnabled: Bool { locked { enabled } }

    /// Synchronous, so it is never held across an await.
    @discardableResult
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    // MARK: State

    @MainActor
    private static func state(viewModel: AppViewModel, plus: Bool, widget: Bool) -> UsageState {
        let access: UsagePhotoAccess = switch viewModel.authorizationStatus {
        case .authorized: .full
        case .limited: .limited
        default: UsagePhotoAccess.none
        }
        return UsageState(plus: plus, widget: widget, catCount: viewModel.catProfiles.count,
                          windowCount: GroupWidgetCache.entries().count,
                          family: FamilyNotebookSharing.shared.state.membership != nil,
                          photoAccess: access)
    }

    /// Any of this app's widgets on the Home or Lock Screen; nil if unknown.
    /// Nil when WidgetKit cannot answer. Also read by the review prompt.
    static func anyWidgetPlaced() async -> Bool? {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                guard case let .success(configurations) = result else {
                    continuation.resume(returning: nil); return
                }
                continuation.resume(returning: !configurations.isEmpty)
            }
        }
    }

    // MARK: File

    private func noteDayLocked(_ today: String) {
        if let lastDay, lastDay != today { writeLocked() }
        lastDay = today
    }

    private func loadLocked() {
        guard ledger == nil else { return }
        guard let url = Self.fileURL(), let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(UsageLedger.self, from: data) else {
            ledger = UsageLedger(); return
        }
        ledger = stored
    }

    private func writeLocked() {
        guard let ledger, let url = Self.fileURL() else { return }
        if ledger.isEmpty {
            try? FileManager.default.removeItem(at: url); return
        }
        do {
            var directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
            try JSONEncoder().encode(ledger).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var file = url
            try? file.setResourceValues(values)
        } catch {
            // Counts are best effort; the next background write tries again.
        }
    }

    private static func fileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("UsageCounts", isDirectory: true)
            .appendingPathComponent("days.json")
    }

    // MARK: Report fields

    /// Info.plist `UsageReportURL`; only an https URL with a host is used.
    static func endpoint() -> URL? {
        guard let value = (Bundle.main.object(forInfoDictionaryKey: "UsageReportURL") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, let url = URL(string: value),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    // Use the archive's reviewed environment, never a URL from the book.
    // A missing endpoint disables the survey. No fallback to production.
    static func paperEndpoint(from base: URL?) -> URL? {
        guard let base, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host?.isEmpty == false, parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath == "/v1/usage" else { return nil }
        parts.path = "/v1/paper-a5-20p-5980"
        return parts.url
    }

    // Only the explicit survey button calls this. No ledger, background send
    // or automatic retry. Require a receipt from the dedicated route.
    static func submitPaper(_ ballot: PaperBallot) async -> Bool {
        guard PaperInterest.availableHere, let url = paperEndpoint(from: endpoint()),
              let data = try? JSONEncoder().encode(ballot) else { return false }
        let sender = UsageReportSender(endpoint: url)
        defer { sender.finish() }
        return await sender.statusCode(data) == 204
    }

    private static func appVersion() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(short) (\(build))"
    }

    private static func osVersion() -> String {
        String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }
}

/// The one network path of usage counts: POST the JSON body, nothing else.
/// Ephemeral session, no cookies, no cache, no redirects, 15 seconds.
private final class UsageReportSender: Sendable {
    private let endpoint: URL
    private let session: URLSession

    init(endpoint: URL) {
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        session = URLSession(configuration: configuration, delegate: UsageReportNoRedirect(), delegateQueue: nil)
    }

    /// True only for 200 or 204.
    func post(_ body: Data) async -> Bool {
        let status = await statusCode(body)
        return status == 200 || status == 204
    }

    func statusCode(_ body: Data) async -> Int? {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        guard let reply = try? await session.data(for: request) else { return nil }
        return (reply.1 as? HTTPURLResponse)?.statusCode
    }

    func finish() { session.finishTasksAndInvalidate() }
}

private final class UsageReportNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension UsagePlusEntry {
    /// Every Plus entry place by its short name; a new context must be named here.
    init(_ context: PlusOfferContext) {
        switch context {
        case .onboarding: self = .onboarding
        case .monthlySummary: self = .monthlySummary
        case .createWindow: self = .createWindow
        case .continueWindow: self = .continueWindow
        case .createFamily: self = .createFamily
        case .continueFamily: self = .continueFamily
        case .preservation: self = .preservation
        case .settings: self = .settings
        }
    }
}
