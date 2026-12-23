import Foundation

// Anonymous usage counts (spec 11/7, 利用状況の分析). Foundation only, so
// ci/verify-usage-report.swift compiles this file alone. The app side
// (counting, the file, sending) is UsageCounter.swift.
//
// The complete day and the smaller first-reach summary use the same day,
// random daily batch, app and iOS versions. Only the full day has bucketed
// state. Both use closed names only. No photo, text, name, window ID, place,
// advertising ID or device ID exists in these types.

/// Where the one Plus screen was opened from (`PlusOfferContext`), as a short
/// stable name. UsageCounter.swift maps every context case exhaustively.
enum UsagePlusEntry: String, CaseIterable, Sendable {
    case onboarding
    case monthlySummary = "monthly-summary"
    case createWindow = "create-window"
    case continueWindow = "continue-window"
    case createFamily = "create-family"
    case continueFamily = "continue-family"
    case preservation
    case settings
}

enum WindowPhotoSource: String {
    case camera, library

    var deliveredEvent: UsageEvent {
        switch self {
        case .camera: .madoCameraDelivered
        case .library: .madoLibraryDelivered
        }
    }
}

enum UsagePurchaseOutcome: String, CaseIterable, Sendable {
    case completed, cancelled, pending, failed
}

/// Exactly the spec's names, plus `app_opened` (once a day, so the days a
/// device was used can be counted even when nothing else happened).
enum UsageEvent: Hashable, Sendable {
    case appOpened, firstOpen, trialReady, trialTapped, trialVerified
    // 始める
    case onboardingCompleted, photoAccessGranted, catsFound, widgetGuideOpened
    // 楽しむ
    case albumWorkOpened, seasonalMovieOpened, nineExported, showcaseOpened
    case photoFavorited, photoMemoWritten, relatedPhotosOpened
    // まど
    case madoTabEmpty, madoTabPopulated, madoCreateOpened, madoCreateSubmitted, nowaOpened
    case madoCameraTapped, madoLibraryTapped, madoCameraDelivered, madoLibraryDelivered
    case madoOpened, madoPhotoSent, madoHeart, officialWindowStarted, madoCloudyCleared
    // 記録する
    case catCareEdited, toolCareHandoff, toolVetVisit, toolLostCat, toolEvacuation
    // 広げる
    case madoCreated, madoInviteShared, madoJoined
    case familyCreated, familyInviteShared, familyJoined, appRecommended
    // 稼ぐ
    case plusOfferShown(UsagePlusEntry)
    case plusPurchaseTapped(UsagePlusEntry)
    case plusPurchaseResult(UsagePlusEntry, UsagePurchaseOutcome)
    case plusPurchased(UsagePlusEntry)
    case plusRestored, autosaveStarted

    var name: String {
        switch self {
        case .appOpened: "app_opened"
        case .firstOpen: "first_open"
        case .trialReady: "trial_ready"
        case .trialTapped: "trial_tapped"
        case .trialVerified: "trial_verified"
        case .onboardingCompleted: "onboarding_completed"
        case .photoAccessGranted: "photo_access_granted"
        case .catsFound: "cats_found"
        case .widgetGuideOpened: "widget_guide_opened"
        case .albumWorkOpened: "album_work_opened"
        case .seasonalMovieOpened: "seasonal_movie_opened"
        case .nineExported: "nine_exported"
        case .showcaseOpened: "showcase_opened"
        case .photoFavorited: "photo_favorited"
        case .photoMemoWritten: "photo_memo_written"
        case .relatedPhotosOpened: "related_photos_opened"
        case .madoTabEmpty: "mado_tab_empty"
        case .madoTabPopulated: "mado_tab_populated"
        case .madoCreateOpened: "mado_create_opened"
        case .madoCreateSubmitted: "mado_create_submitted"
        case .nowaOpened: "nowa_opened"
        case .madoCameraTapped: "mado_camera_tapped"
        case .madoLibraryTapped: "mado_library_tapped"
        case .madoCameraDelivered: "mado_camera_delivered"
        case .madoLibraryDelivered: "mado_library_delivered"
        case .madoOpened: "mado_opened"
        case .madoPhotoSent: "mado_photo_sent"
        case .madoHeart: "mado_heart"
        case .officialWindowStarted: "official_window_started"
        case .madoCloudyCleared: "mado_cloudy_cleared"
        case .catCareEdited: "cat_care_edited"
        case .toolCareHandoff: "tool_care_handoff"
        case .toolVetVisit: "tool_vet_visit"
        case .toolLostCat: "tool_lost_cat"
        case .toolEvacuation: "tool_evacuation"
        case .madoCreated: "mado_created"
        case .madoInviteShared: "mado_invite_shared"
        case .madoJoined: "mado_joined"
        case .familyCreated: "family_created"
        case .familyInviteShared: "family_invite_shared"
        case .familyJoined: "family_joined"
        case .appRecommended: "app_recommended"
        case let .plusOfferShown(entry): "plus_offer_shown." + entry.rawValue
        case let .plusPurchaseTapped(entry): "plus_purchase_tapped." + entry.rawValue
        case let .plusPurchaseResult(entry, result): "plus_purchase_" + result.rawValue + "." + entry.rawValue
        case let .plusPurchased(entry): "plus_purchased." + entry.rawValue
        case .plusRestored: "plus_restored"
        case .autosaveStarted: "autosave_started"
        }
    }

    static let all: [UsageEvent] = [
        .appOpened, .firstOpen, .trialReady, .trialTapped, .trialVerified,
        .onboardingCompleted, .photoAccessGranted, .catsFound, .widgetGuideOpened,
        .albumWorkOpened, .seasonalMovieOpened, .nineExported, .showcaseOpened,
        .photoFavorited, .photoMemoWritten, .relatedPhotosOpened,
        .madoTabEmpty, .madoTabPopulated, .madoCreateOpened, .madoCreateSubmitted, .nowaOpened,
        .madoCameraTapped, .madoLibraryTapped, .madoCameraDelivered, .madoLibraryDelivered,
        .madoOpened, .madoPhotoSent, .madoHeart, .officialWindowStarted, .madoCloudyCleared,
        .catCareEdited, .toolCareHandoff, .toolVetVisit, .toolLostCat, .toolEvacuation,
        .madoCreated, .madoInviteShared, .madoJoined,
        .familyCreated, .familyInviteShared, .familyJoined, .appRecommended,
        .plusRestored, .autosaveStarted,
    ] + UsagePlusEntry.allCases.map(UsageEvent.plusOfferShown)
      + UsagePlusEntry.allCases.map(UsageEvent.plusPurchased)
      + UsagePlusEntry.allCases.map(UsageEvent.plusPurchaseTapped)
      + UsagePlusEntry.allCases.flatMap { entry in
          UsagePurchaseOutcome.allCases.map { UsageEvent.plusPurchaseResult(entry, $0) }
      }

    /// The only keys `counts` can hold. A stored file is filtered by this too.
    static let allNames: Set<String> = Set(all.map(\.name))
}

enum UsagePhotoAccess: String, Sendable {
    case full, limited, none
}

/// The day's state, bucketed (spec: cats "0"/"1"/"2"/"3+", windows "0"/"1-2"/"3+").
struct UsageState: Codable, Equatable, Sendable {
    let plus: Bool
    let widget: Bool
    let cats: String
    let windows: String
    let family: Bool
    let photoAccess: String

    init(plus: Bool, widget: Bool, catCount: Int, windowCount: Int, family: Bool, photoAccess: UsagePhotoAccess) {
        self.plus = plus
        self.widget = widget
        cats = Self.catsBucket(catCount)
        windows = Self.windowsBucket(windowCount)
        self.family = family
        self.photoAccess = photoAccess.rawValue
    }

    /// A stored state is read back only through the same buckets.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plus = try container.decode(Bool.self, forKey: .plus)
        widget = try container.decode(Bool.self, forKey: .widget)
        let cats = try container.decode(String.self, forKey: .cats)
        let windows = try container.decode(String.self, forKey: .windows)
        let photoAccess = try container.decode(String.self, forKey: .photoAccess)
        guard ["0", "1", "2", "3+"].contains(cats), ["0", "1-2", "3+"].contains(windows),
              UsagePhotoAccess(rawValue: photoAccess) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .cats, in: container, debugDescription: "bucket")
        }
        self.cats = cats
        self.windows = windows
        family = try container.decode(Bool.self, forKey: .family)
        self.photoAccess = photoAccess
    }

    static func catsBucket(_ count: Int) -> String {
        count <= 0 ? "0" : count == 1 ? "1" : count == 2 ? "2" : "3+"
    }

    static func windowsBucket(_ count: Int) -> String {
        count <= 0 ? "0" : count <= 2 ? "1-2" : "3+"
    }
}

/// One local day: its own random batch ID (a resend uses the same one), the
/// counts and the last state seen that day.
struct UsageDayRecord: Codable, Equatable, Sendable {
    let day: String
    let batch: UUID
    var counts: [String: Int]
    var state: UsageState?
    // Local only. Older files have no acknowledgement.
    var dailyAccepted: Bool? = nil
}

/// Anonymous first reaches, separate from the full daily totals. Reuse the
/// same daily batch, but never include a join key for any other day.
struct UsageReachPayload: Encodable, Equatable, Sendable {
    let schema: Int = 2
    let day: String
    let batch: String
    let app: String
    let os: String
    let counts: [String: Int]

    static let allowed: Set<String> = [
        "first_open", "photo_access_granted", "cats_found", "widget_guide_opened",
        "widget_placed", "onboarding_completed", "returned", "offer_seen",
        "trial_ready", "trial_tapped", "trial_verified"
    ]

    func body() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

/// Exactly the spec's version 1 body. Nothing else is encoded.
struct UsageReportPayload: Encodable, Equatable {
    let schema: Int
    let day: String
    let batch: String
    let app: String
    let os: String
    let state: UsageState
    let counts: [String: Int]

    init(record: UsageDayRecord, fallbackState: UsageState, app: String, os: String) {
        schema = 1
        day = record.day
        batch = record.batch.uuidString.lowercased()
        self.app = app
        self.os = os
        state = record.state ?? fallbackState
        counts = record.counts.filter { UsageEvent.allNames.contains($0.key) && $0.value > 0 }
    }

    func body() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

/// Local day keys ("yyyy-MM-dd") in the device's time zone, Gregorian digits.
enum UsageDayKey {
    static func calendar(timeZone: TimeZone = .autoupdatingCurrent) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func string(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04ld-%02ld-%02ld", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Whole days from `day` to `today`; nil for a malformed key.
    static func days(from day: String, to today: String, calendar: Calendar) -> Int? {
        guard let start = date(day, calendar: calendar), let end = date(today, calendar: calendar) else { return nil }
        return calendar.dateComponents([.day], from: start, to: end).day
    }

    private static func date(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-")
        guard key.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard let date = calendar.date(from: components),
              string(for: date, calendar: calendar) == key else { return nil }
        return date
    }
}

/// The days kept on this iPhone. Only `record(_:day:)` adds counts, so a
/// name outside `UsageEvent` cannot be counted; loading drops any such name.
struct UsageLedger: Codable, Equatable, Sendable {
    static let retentionDays = 7
    private(set) var days: [UsageDayRecord] = []
    /// 11/23: the newest くもりのまど clear already counted. Kept only on this
    /// iPhone, in the same file as the counts, so a count and its mark are
    /// saved (or lost) together. Never part of the payload.
    private(set) var cloudyClearedThrough: Date?

    // A day is retained only while its random batch is pending. An empty
    // string thereafter is a local "already reached" flag, never sent.
    private(set) var firstReaches: [String: String] = [:]
    // Local rollout marker, never a payload field. A missing value is an
    // earlier install, even when an older build left pending daily batches.
    private(set) var openingBuild: String?
    static let measuredBuild = "1.0.4 (452)"

    init() { }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try container.decode([UsageDayRecord].self, forKey: .days)
        var seen = Set<String>()
        days = stored.compactMap { record in
            guard seen.insert(record.day).inserted else { return nil }
            var record = record
            record.counts = record.counts.filter { UsageEvent.allNames.contains($0.key) && $0.value > 0 }
            return record
        }
        cloudyClearedThrough = try container.decodeIfPresent(Date.self, forKey: .cloudyClearedThrough)
        let marks = try container.decodeIfPresent([String: String].self, forKey: .firstReaches) ?? [:]
        firstReaches = marks.filter { UsageReachPayload.allowed.contains($0.key) }
        openingBuild = try container.decodeIfPresent(String.self, forKey: .openingBuild)
        forgetOldDates()
    }

    var isEmpty: Bool { days.isEmpty && cloudyClearedThrough == nil && firstReaches.isEmpty }

    private mutating func forgetOldDates() {
        let pending = Set(days.map(\.day))
        firstReaches = firstReaches.mapValues { pending.contains($0) ? $0 : "" }
    }

    private mutating func reach(_ name: String, day: String) {
        guard firstReaches[name] == nil,
              firstReaches["first_open"] != nil || name == "first_open" else { return }
        firstReaches[name] = day
    }

    func snapshot(for record: UsageDayRecord, app: String, os: String) -> UsageReachPayload? {
        guard app == Self.measuredBuild, openingBuild == app else { return nil }
        guard days.contains(where: { $0.day == record.day && $0.batch == record.batch }) else { return nil }
        let counts = firstReaches.filter { $0.value == record.day }.mapValues { _ in 1 }
        guard !counts.isEmpty else { return nil }
        return UsageReachPayload(day: record.day, batch: record.batch.uuidString.lowercased(),
                                 app: app, os: os, counts: counts)
    }

    mutating func record(_ event: UsageEvent, day: String, openingApp: String? = nil) {
        let position = slot(for: day)
        days[position].counts[event.name, default: 0] &+= 1
        if event == .firstOpen, firstReaches["first_open"] == nil, openingApp == Self.measuredBuild {
            openingBuild = openingApp
        }
        switch event {
        case .firstOpen, .photoAccessGranted, .catsFound, .widgetGuideOpened, .onboardingCompleted:
            reach(event.name, day: day)
        case .plusOfferShown:
            reach("offer_seen", day: day)
        case .trialReady:
            reach("offer_seen", day: day)
            reach(event.name, day: day)
        case .trialTapped:
            reach("offer_seen", day: day)
            reach("trial_ready", day: day)
            reach(event.name, day: day)
        case .trialVerified where firstReaches["trial_tapped"] != nil:
            reach(event.name, day: day)
        default: break
        }
    }

    /// 11/23 `mado_cloudy_cleared`: every clear time (`revealedAt`, never
    /// rewritten by a repeated tap) newer than the mark is counted once, on
    /// the local day it happened. The first look only sets the mark, so
    /// clears from before counting began are not counted. A time after
    /// `now` (a clock set back) waits until it has passed.
    mutating func recordCloudyClears(_ times: [Date], now: Date, calendar: Calendar) {
        guard let mark = cloudyClearedThrough else {
            cloudyClearedThrough = now
            return
        }
        let new = times.filter { $0 > mark && $0 <= now }
        for time in new {
            record(.madoCloudyCleared, day: UsageDayKey.string(for: time, calendar: calendar))
        }
        if let latest = new.max() { cloudyClearedThrough = latest }
    }

    /// `app_opened` is 1 on any day the app was opened, however often.
    mutating func markOpened(day: String) {
        let position = slot(for: day)
        days[position].counts[UsageEvent.appOpened.name] = 1
        if let start = firstReaches["first_open"], start != day { reach("returned", day: day) }
    }

    mutating func setState(_ state: UsageState, day: String) {
        let position = slot(for: day)
        days[position].state = state
        if state.widget { reach("widget_placed", day: day) }
        if state.photoAccess != UsagePhotoAccess.none.rawValue { reach("photo_access_granted", day: day) }
    }

    /// Drops days more than `retentionDays` before today (and malformed keys).
    mutating func prune(today: String, calendar: Calendar) {
        days.removeAll { record in
            guard let age = UsageDayKey.days(from: record.day, to: today, calendar: calendar) else { return true }
            return age > Self.retentionDays
        }
        forgetOldDates()
    }

    /// Days before today and within the retention window, oldest first.
    func pending(today: String, calendar: Calendar) -> [UsageDayRecord] {
        days.filter { record in
            guard let age = UsageDayKey.days(from: record.day, to: today, calendar: calendar) else { return false }
            return age >= 1 && age <= Self.retentionDays
        }.sorted { $0.day < $1.day }
    }

    /// Do not retry a successful daily report while its smaller summary is pending.
    mutating func acknowledgeDaily(_ record: UsageDayRecord) {
        guard let index = days.firstIndex(where: { $0.day == record.day && $0.batch == record.batch }) else { return }
        days[index].dailyAccepted = true
    }

    /// After the server took a day. The batch must match: a day sent and then
    /// cleared by turning the setting off and on is never removed by mistake.
    mutating func remove(day: String, batch: UUID) {
        days.removeAll { $0.day == day && $0.batch == batch }
        forgetOldDates()
    }

    private mutating func slot(for day: String) -> Int {
        if let index = days.firstIndex(where: { $0.day == day }) { return index }
        days.append(UsageDayRecord(day: day, batch: UUID(), counts: [:], state: nil))
        return days.count - 1
    }
}

/// Local only. A restored preference alone, a legacy ledger or a stale file
/// left behind after withdrawal can never authorize a later upload.
struct UsageConsentRecord: Codable {
    let revision: UUID
    let ledger: UsageLedger

    static func restore(preference: String?, data: Data?) -> Self? {
        guard let preference, let data,
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.revision.uuidString == preference else { return nil }
        return saved
    }
}

/// One object per opt-in. Starting a request and revoking permission share
/// a lock. Never run cancellation callbacks while holding that lock.
final class UsagePermission: @unchecked Sendable {
    typealias Cancel = @Sendable () -> Void
    let revision: UUID
    private let lock = NSLock()
    private var active = true
    private var pending: [UUID: Cancel] = [:]

    init(revision: UUID) { self.revision = revision }

    func start(_ id: UUID, launch: () -> Cancel) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active, !Task.isCancelled else { return false }
        pending[id] = launch()
        return true
    }

    func finish(_ id: UUID, cancel: Bool = false) {
        lock.lock()
        let action = pending.removeValue(forKey: id)
        lock.unlock()
        if cancel { action?() }
    }

    func revoke() {
        lock.lock()
        active = false
        let actions = Array(pending.values)
        pending.removeAll()
        lock.unlock()
        for action in actions { action() }
    }
}
