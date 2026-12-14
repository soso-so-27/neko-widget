import CoreGraphics
import Foundation

// 迷子のとき, round 2 (11/8): the saved draft, the offices contacted, the
// 「見つかりました」 post and the sizes of what the tool makes. Foundation only,
// so ci/verify-tool-outputs.swift runs these rules on macOS.

/// A private, local draft. The key is a profile identifier or a generated guest identifier.
struct LostCatDraft: Codable, Equatable {
    static let schemaVersion = 1
    var schemaVersion = Self.schemaVersion
    var faceFileName: String?
    var bodyFileName: String?
    var name = ""
    var features = ""
    var collar = ""
    var approachAdvice = ""
    var contact = ""
    var lastSeenNear = ""
    var lastSeenAt: Date?
    var lastSeenTimeZoneID: String?
    var eventZone: TimeZone { lastSeenTimeZoneID.flatMap { TimeZone(identifier: $0) } ?? .current }
    var updatedAt = Date()
    // Optional for existing drafts. These are real editable values, not placeholders.
    var prefilledFields: Set<String>?
    /// Round 2 (11/8): offices contacted, the next day to check and the
    /// 「見つかりました」 message. Optional, so drafts saved before still decode.
    var incident: LostCatIncidentLog? = nil
    /// 11/13: when a flyer, an image or the post's text was last made for
    /// this cat (保存・共有する or 「投稿する文章をコピー」). Optional, so drafts
    /// and backups saved before still decode; cleared by `endingIncident()`.
    var flyerMadeAt: Date? = nil

    /// The cat is being searched for (11/13): a flyer, image or post was
    /// made, or an office was contacted, and no 「見つかりました」 message is
    /// written. A place or a day typed alone (trying the flyer) is not a
    /// search. The 「この子」 page's 「○○を探しています」 reads this.
    var isSearching: Bool {
        guard (incident?.foundMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return flyerMadeAt != nil || !(incident?.contactedOffices ?? []).isEmpty
    }

    /// Something has happened: a place, a day or a contacted office. Only
    /// then is 「見つかりました」 offered.
    var hasIncident: Bool {
        !lastSeenNear.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || lastSeenAt != nil || incident != nil
    }

    /// The log to edit; an emptied log is saved as nothing.
    var incidentLog: LostCatIncidentLog {
        get { incident ?? LostCatIncidentLog() }
        set { incident = newValue.isEmpty ? nil : newValue }
    }

    var foundMessage: String {
        get { incident?.foundMessage ?? "" }
        set { incidentLog.foundMessage = newValue.isEmpty ? nil : newValue }
    }

    /// 「この迷子の記録を終える」: the place, the day and the log go; the
    /// cat's photos, name, features, collar, advice and contact stay for next time.
    func endingIncident() -> LostCatDraft {
        var next = self
        next.lastSeenNear = ""
        next.lastSeenAt = nil
        next.lastSeenTimeZoneID = nil
        next.incident = nil
        next.flyerMadeAt = nil
        return next
    }
}

/// The offices step 2 of the guide names. The raw value is what is saved.
enum LostCatOffice: String, CaseIterable, Identifiable, Sendable {
    case animalCenter, healthCenter, police, nearbyVet
    var id: String { rawValue }
    var title: String {
        switch self {
        case .animalCenter: return NSLocalizedString("動物愛護センター", comment: "")
        case .healthCenter: return NSLocalizedString("保健所", comment: "")
        case .police: return NSLocalizedString("警察", comment: "")
        case .nearbyVet: return NSLocalizedString("近くの動物病院", comment: "")
        }
    }
}

struct LostCatContactedOffice: Codable, Equatable, Sendable {
    var office: String
    var contactedAt: Date
    /// 11/21: the calendar day shown when it was marked (yyyy-MM-dd), so the
    /// day stays the same in another time zone. Absent on older drafts.
    var contactedOn: String? = nil
}

/// What happened since the cat went missing. Every field is optional, so a
/// later field can be added the same way.
struct LostCatIncidentLog: Codable, Equatable, Sendable {
    var searchRegion: String? = nil
    var region: String {
        if let searchRegion { return searchRegion }
        let choice = UserDefaults.standard.string(forKey: "LostCatSearchRegion")
        if let choice, ["JP", "US", "other"].contains(choice) { return choice }
        let code = Locale.current.region?.identifier ?? ""
        return ["JP", "US"].contains(code) ? code : "other"
    }
    var offices: [LostCatOffice] {
        LostCatOffice.allCases.filter {
            region == "JP" || $0 == .animalCenter || $0 == .nearbyVet || contactedAt($0) != nil
        }
    }
    var contactedOffices: [LostCatContactedOffice]? = nil
    /// Saved under "nextCheckAt" as before. Read through `nextCheckAt`.
    var savedNextCheckAt: Date? = nil
    /// 11/21: the day chosen (yyyy-MM-dd), so it stays that day in another
    /// time zone. Absent on older drafts: the saved instant is used.
    var nextCheckOn: String? = nil
    var foundMessage: String? = nil

    private enum CodingKeys: String, CodingKey {
        case searchRegion, contactedOffices, savedNextCheckAt = "nextCheckAt", nextCheckOn, foundMessage
    }

    /// The next day to check, as a day on this iPhone's calendar.
    var nextCheckAt: Date? {
        get { savedNextCheckAt.map { LostCatText.shownDay($0, savedDay: nextCheckOn) } }
        set {
            savedNextCheckAt = newValue
            nextCheckOn = newValue.map { LostCatText.dayKey($0) }
        }
    }

    var isEmpty: Bool {
        searchRegion == nil && (contactedOffices ?? []).isEmpty && savedNextCheckAt == nil && (foundMessage ?? "").isEmpty
    }

    func contactedAt(_ office: LostCatOffice) -> Date? {
        guard let entry = contactedOffices?.last(where: { $0.office == office.rawValue }) else { return nil }
        return LostCatText.shownDay(entry.contactedAt, savedDay: entry.contactedOn)
    }

    /// Offices this version knows; a code saved by a later version is kept, not counted.
    var contactedCount: Int { offices.filter { contactedAt($0) != nil }.count }

    /// Marks (a day) or unmarks (nil) one office. The first office marked
    /// sets the next day to check to tomorrow, unless one is already chosen.
    mutating func setContacted(_ office: LostCatOffice, on day: Date?, now: Date,
                               calendar: Calendar = LostCatText.calendar) {
        if day != nil, searchRegion == nil { searchRegion = region }
        let first = contactedCount == 0
        var list = (contactedOffices ?? []).filter { $0.office != office.rawValue }
        if let day {
            list.append(LostCatContactedOffice(office: office.rawValue, contactedAt: day, contactedOn: LostCatText.dayKey(day)))
        }
        contactedOffices = list.isEmpty ? nil : list
        if first, day != nil, nextCheckAt == nil {
            nextCheckAt = Self.nextDay(after: now, calendar: calendar)
        }
    }

    static func nextDay(after now: Date, calendar: Calendar = LostCatText.calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
    }

    /// 「連絡済み 3/4・次に確かめる日 11月9日」 on the guide row; nil when nothing is recorded.
    func stateLine(now: Date, calendar: Calendar = LostCatText.calendar) -> String? {
        var parts: [String] = []
        if contactedCount > 0 { parts.append(String(format: NSLocalizedString("連絡済み %@/%@", comment: ""), "\(contactedCount)", "\(offices.count)")) }
        if let next = nextCheckAt {
            let day = calendar.isDate(next, inSameDayAs: now) ? NSLocalizedString("今日", comment: "") : LostCatText.day(next, calendar: calendar)
            parts.append(String(format: NSLocalizedString("次に確かめる日 %@", comment: ""), "\(day)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: NSLocalizedString("・", comment: ""))
    }
}

enum LostCatText {
    static let hashtags = NSLocalizedString("#迷子猫 #迷い猫", comment: "")
    static let foundTitle = NSLocalizedString("見つかりました", comment: "")
    static let foundThanks = NSLocalizedString("ご協力ありがとうございました", comment: "")
    static let foundMessageLimit = 80
    /// The one line after the 「見つかりました」 post is shared.
    static let takeDownFlyers = NSLocalizedString("貼ったチラシをはがしに行きましょう", comment: "")

    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "ja_JP")
        return value
    }

    /// 11/21: the day a date shows on this iPhone, as yyyy-MM-dd.
    static func dayKey(_ date: Date, calendar: Calendar = LostCatText.calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The saved instant while it still falls on the saved day here; after a
    /// time-zone change, the start of the saved day on this calendar. A
    /// missing or unreadable day keeps the instant (older drafts).
    static func shownDay(_ instant: Date, savedDay: String?, calendar: Calendar = LostCatText.calendar) -> Date {
        guard let savedDay, dayKey(instant, calendar: calendar) != savedDay else { return instant }
        let parts = savedDay.split(separator: "-", omittingEmptySubsequences: false)
        guard savedDay.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return instant }
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components),
              dayKey(date, calendar: calendar) == savedDay else { return instant }
        return date
    }

    /// 「11月9日」, whatever the iPhone's region.
    static func day(_ date: Date, calendar: Calendar = LostCatText.calendar) -> String {
        let parts = calendar.dateComponents([.month, .day], from: date)
        if NekoDisplayLocale.usesEnglish, let month = parts.month, let day = parts.day {
            return NekoDisplayLocale.englishDay(month: month, day: day)
        }
        return String(format: NSLocalizedString("%@月%@日", comment: ""), "\(parts.month ?? 0)", "\(parts.day ?? 0)")
    }

    /// The post that closes the earlier ones, with the same hashtags. A
    /// message that was not written is left out.
    static func foundPost(name: String, message: String) -> String {
        var parts = ["\(foundTitle)。"]
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { parts.append(name) }
        parts.append("\(foundThanks)。")
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !message.isEmpty { parts.append(message) }
        parts.append(hashtags)
        return parts.joined(separator: "\n")
    }
}

/// What the できあがり screen makes. Images are in pixels, PDFs in points.
enum LostCatOutput: Int, CaseIterable, Identifiable, Hashable, Sendable {
    static let paperKey = "LostCatFlyerPaper"
    static var usesLetter: Bool {
        switch UserDefaults.standard.string(forKey: paperKey) {
        case "letter": return true
        case "a4": return false
        default: return NekoDisplayLocale.inUS
        }
    }
    case social, story, paper, smallPaper
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .social: return NSLocalizedString("SNS・LINE", comment: "")
        case .story: return NSLocalizedString("ストーリー", comment: "")
        case .paper: return Self.usesLetter ? NSLocalizedString("レターサイズのチラシ", comment: "") : NSLocalizedString("A4判のチラシ", comment: "")
        case .smallPaper: return NSLocalizedString("小さいチラシ", comment: "")
        }
    }

    var shortTitle: String {
        switch self {
        case .paper: return NSLocalizedString("チラシ", comment: "")
        case .smallPaper: return NSLocalizedString("ミニ版", comment: "")
        default: return title
        }
    }

    var isPDF: Bool { self == .paper || self == .smallPaper }
    /// The post goes with the SNS image only. A story and the flyers are the file alone.
    var sharesPost: Bool { self == .social }

    /// Named in 「…に入りきりません」.
    var issueName: String {
        switch self {
        case .social: return NSLocalizedString("SNSの画像", comment: "")
        case .story: return NSLocalizedString("ストーリーの画像", comment: "")
        case .paper: return title
        case .smallPaper: return NSLocalizedString("小さいチラシ", comment: "")
        }
    }

    var fileName: String {
        switch self {
        case .social: return NSLocalizedString("迷子の猫.png", comment: "")
        case .story: return NSLocalizedString("迷子の猫_ストーリー.png", comment: "")
        case .paper: return NSLocalizedString("迷子の猫.pdf", comment: "")
        case .smallPaper: return NSLocalizedString("迷子の猫_小さいチラシ.pdf", comment: "")
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .social: return "lost-cat-share-image"
        case .story: return "lost-cat-share-story"
        case .paper: return "lost-cat-share-pdf"
        case .smallPaper: return "lost-cat-share-small"
        }
    }

    /// SNS 4:5, story 9:16, both flyers one printed page in points.
    var canvas: CGSize {
        switch self {
        case .social: return CGSize(width: 1080, height: 1350)
        case .story: return CGSize(width: 1080, height: 1920)
        case .paper, .smallPaper:
            return Self.usesLetter ? CGSize(width: 612, height: 792) : CGSize(width: 595.2, height: 841.8)
        }
    }

    /// A story keeps the title and the contact clear of Instagram's own bars.
    var safeInsets: (top: CGFloat, bottom: CGFloat) {
        self == .story ? (top: 160, bottom: 200) : (top: 0, bottom: 0)
    }

    static let foundFileName = NSLocalizedString("見つかりました.png", comment: "")
    /// Every file the tool writes; only these are removed after sharing.
    static var exportFileNames: Set<String> { Set(allCases.map(\.fileName)).union([foundFileName]) }
}

/// The small flyer: four copies on one A4 page (2 x 2), to cut apart for
/// mailboxes and shops. Each copy is A6, the same shape as the page.
enum LostCatSmallFlyer {
    static let columns = 2
    static let rows = 2

    static func cells(page: CGSize) -> [CGRect] {
        let width = page.width / CGFloat(columns)
        let height = page.height / CGFloat(rows)
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in
                CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height, width: width, height: height)
            }
        }
    }
}
