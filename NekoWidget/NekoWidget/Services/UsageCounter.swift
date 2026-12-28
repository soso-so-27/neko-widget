import Foundation
import Photos
import WidgetKit

/// Optional daily statistics, main app only. 12/27 (owner): a new install
/// starts with sharing on; an install from before collects nothing until its
/// person chooses. Off in Settings stops it at any time.
/// Save on consent, day change and background, never per tap.
final class UsageCounter: @unchecked Sendable {
    static let shared = UsageCounter(defaults: .standard, storageURL: fileURL())
    private let defaults: UserDefaults
    private let storageURL: URL?
    private static let consentKey = "usageReporting.consent.v1"
    /// 12/27: "on" or "off" once it is settled (a new install's default, the
    /// one-time question, or the Settings switch). Absent: not settled yet.
    private static let choiceKey = "usageReporting.choice.v1"
    private let lock = NSLock()
    private var ledger: UsageLedger?
    private var permission: UsagePermission?
    private var enabled: Bool { permission != nil }
    private var lastDay: String?
    private var sending = false
    private var widgetPlaced = false
    private var deliveredReach: UsageReachPayload?
    private let calendar = UsageDayKey.calendar()

    init(defaults: UserDefaults, storageURL: URL?) {
        self.defaults = defaults
        self.storageURL = storageURL
        // The legacy on value was a default, not an affirmative choice.
        defaults.removeObject(forKey: "usageReporting.enabled")
        let preference = defaults.string(forKey: Self.consentKey)
        if let preference, let url = storageURL,
           let record = UsageConsentRecord.restore(preference: preference, data: try? Data(contentsOf: url)) {
            permission = UsagePermission(revision: record.revision)
            ledger = record.ledger
        } else {
            clearLocalUsage()
        }
    }

    func count(_ event: UsageEvent) {
        lock.lock(); defer { lock.unlock() }
        guard enabled else { return }
        let today = UsageDayKey.string(for: .now, calendar: calendar)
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
            defaults.set(records, forKey: Self.pendingPhotoSources)
        }
    }

    private func pendingWindowPhotos() -> [String: [String]] {
        let stored = defaults.dictionary(forKey: Self.pendingPhotoSources) as? [String: [String]] ?? [:]
        let cutoff = Date.now.addingTimeInterval(-ProductionGroupWindowClient.outboxRetention).timeIntervalSince1970
        return stored.filter { $0.value.count == 2 && (Double($0.value[1]) ?? 0) >= cutoff }
    }

    func windowPhotoSource(operation: UUID) -> WindowPhotoSource? {
        locked {
            guard enabled else { return nil }
            return pendingWindowPhotos()[operation.uuidString]?.first.flatMap(WindowPhotoSource.init(rawValue:))
        }
    }

    func forgetWindowPhoto(operation: UUID) {
        locked {
            guard enabled else { return }
            var records = pendingWindowPhotos()
            records.removeValue(forKey: operation.uuidString)
            defaults.set(records, forKey: Self.pendingPhotoSources)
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
            guard !defaults.bool(forKey: key) else { return }
            defaults.set(true, forKey: key)
            let today = UsageDayKey.string(for: .now, calendar: calendar)
            ledger?.record(event, day: today, openingApp: event == .firstOpen ? Self.appVersion() : nil)
            noteDayLocked(today)
        }
    }

    /// 12/27 (owner): called once per opening, before anything is counted.
    /// A new install starts on. Someone who chose on before stays on. Anyone
    /// else from an earlier version stays off until they answer the question.
    func settleInitialChoice(isNewInstall: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard defaults.string(forKey: Self.choiceKey) == nil else { return }
        if !enabled {
            guard isNewInstall else { return }
            turnLocked(true)
            // A failed save stays unsettled, and is asked like an earlier install.
            guard enabled else { return }
        }
        noteChoiceLocked()
    }

    /// An install from before 12/27 whose person has not chosen yet.
    var awaitsChoice: Bool {
        lock.lock(); defer { lock.unlock() }
        return !enabled && defaults.string(forKey: Self.choiceKey) == nil
    }

    /// The Settings switch and the one-time question. A failed save stays off
    /// and unsettled.
    func setEnabled(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        turnLocked(value)
        if enabled == value { noteChoiceLocked() }
    }

    private func noteChoiceLocked() {
        defaults.set(enabled ? "on" : "off", forKey: Self.choiceKey)
    }

    private func turnLocked(_ value: Bool) {
        guard value != enabled else { return }
        if value {
            let next = UsagePermission(revision: UUID())
            let empty = UsageLedger()
            guard save(UsageConsentRecord(revision: next.revision, ledger: empty)) else { return }
            defaults.set(next.revision.uuidString, forKey: Self.consentKey)
            ledger = empty
            permission = next
        } else {
            permission?.revoke()
            permission = nil
            ledger = nil
            deliveredReach = nil
            lastDay = nil
            widgetPlaced = false
            sending = false
            clearLocalUsage()
        }
    }

    private func clearLocalUsage() {
        defaults.removeObject(forKey: Self.consentKey)
        defaults.removeObject(forKey: Self.pendingPhotoSources)
        // Leave every preference outside this feature alone.
        for name in UsageEvent.allNames {
            let key = "usageReporting.first." + name
            if defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
        }
        if let url = storageURL { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Lifecycle (ProductionAppRootView)

    @MainActor
    func appBecameActive(viewModel: AppViewModel, plus: Bool) async {
        guard let permit = locked({ permission }) else { return }
        // WidgetKit unable to answer keeps the last known value.
        let lastWidget = locked { widgetPlaced }
        let widget = await Self.anyWidgetPlaced() ?? lastWidget
        guard locked({ permission === permit }) else { return }
        let state = Self.state(viewModel: viewModel, plus: plus, widget: widget)
        // 11/23: clears are made in the Widget, which cannot count; their
        // times are read here, before any day is sent (times only).
        let cleared = CloudyWindowStore.shared.clearedTimes()
        let now = Date.now
        let today = UsageDayKey.string(for: now, calendar: calendar)
        let endpoint = Self.endpoint()
        let jobs: [UsageDayRecord] = locked {
            guard permission === permit else { return [] }
            widgetPlaced = widget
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
        Task.detached(priority: .utility) { await self.send(jobs, to: endpoint, fallbackState: state, under: permit) }
    }

    private func send(_ jobs: [UsageDayRecord], to endpoint: URL, fallbackState state: UsageState,
                      under permit: UsagePermission) async {
        let sender = UsageReportSender(endpoint: endpoint)
        for record in jobs {
            guard locked({ permission === permit }) else { break }
            let payload = UsageReportPayload(record: record, fallbackState: state,
                                             app: Self.appVersion(), os: Self.osVersion())
            if record.dailyAccepted != true {
                guard let body = try? payload.body(), await sender.post(body, under: permit) else { continue }
                locked { if permission === permit { ledger?.acknowledgeDaily(record) } }
            }
            // If iOS suspended the first exit early, retry those same reaches
            // with their original batch. A normal report remains independent.
            if let snapshot = locked({ permission === permit ? ledger?.snapshot(for: record, app: payload.app, os: payload.os) : nil }) {
                guard let data = try? snapshot.body(), await sender.post(data, under: permit) else { continue }
            }
            // Kept in memory until the next background write; a resend before
            // then carries the same batch, which the server counts once.
            locked { if permission === permit { ledger?.remove(day: record.day, batch: record.batch) } }
        }
        sender.finish()
        locked { if permission === permit { sending = false } }
    }

    /// Count an exit even when there is no second launch. Unchanged stages
    /// do not start a new request. No activity is recorded per photo or tap.
    @MainActor
    func appEnteredBackground(viewModel: AppViewModel, plus: Bool) -> (@Sendable () async -> Void)? {
        lock.lock(); defer { lock.unlock() }
        guard let permit = permission, ledger != nil else { return nil }
        let today = UsageDayKey.string(for: .now, calendar: calendar)
        ledger?.setState(Self.state(viewModel: viewModel, plus: plus, widget: widgetPlaced), day: today)
        ledger?.prune(today: today, calendar: calendar)
        writeLocked()
        guard let endpoint = Self.endpoint(),
              let record = ledger?.days.first(where: { $0.day == today }),
              let snapshot = ledger?.snapshot(for: record, app: Self.appVersion(), os: Self.osVersion()),
              snapshot != deliveredReach else { return nil }
        return { [weak self] in
            guard let self, self.locked({ self.permission === permit }), !Task.isCancelled, let data = try? snapshot.body() else { return }
            let sender = UsageReportSender(endpoint: endpoint)
            defer { sender.finish() }
            if await sender.post(data, under: permit) {
                self.locked { if self.permission === permit { self.deliveredReach = snapshot } }
            }
        }
    }

    var isEnabled: Bool { locked { enabled } }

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

    private func writeLocked() {
        guard let permission, let ledger else { return }
        _ = save(UsageConsentRecord(revision: permission.revision, ledger: ledger))
    }

    private func save(_ record: UsageConsentRecord) -> Bool {
        guard let url = storageURL else { return false }
        do {
            var directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            try JSONEncoder().encode(record).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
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

    /// Only automatic statistics use this path. Never start a revoked request.
    func post(_ body: Data, under permit: UsagePermission) async -> Bool {
        let id = UUID()
        let status: Int? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let started = permit.start(id) {
                    let task = session.dataTask(with: request(body)) { _, response, error in
                        permit.finish(id)
                        continuation.resume(returning: error == nil ? (response as? HTTPURLResponse)?.statusCode : nil)
                    }
                    task.resume()
                    return { task.cancel() }
                }
                if !started { continuation.resume(returning: nil) }
            }
        } onCancel: {
            permit.finish(id, cancel: true)
        }
        return status == 200 || status == 204
    }

    private func request(_ body: Data) -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// Explicit paper survey only. No automatic retry.
    func statusCode(_ body: Data) async -> Int? {
        guard let reply = try? await session.data(for: request(body)) else { return nil }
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
