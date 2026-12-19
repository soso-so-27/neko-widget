import Foundation

struct EvacuationCat: Codable, Equatable, Identifiable {
    enum MedicalStatus: String, Codable, CaseIterable {
        case unknown, none, recorded
        var title: String {
            switch self { case .unknown: NekoOutput.label("不明・未確認", comment: ""); case .none: NekoOutput.label("なし", comment: ""); case .recorded: NekoOutput.label("あり", comment: "") }
        }
    }
    enum PhotoRole: String, CaseIterable, Identifiable { case reference, face, body, withOwner
        var id: String { rawValue }
        var title: String {
            switch self { case .reference: NekoOutput.label("いつもの写真", comment: ""); case .face: NekoOutput.label("顔が分かる写真", comment: ""); case .body: NekoOutput.label("全身・柄が分かる写真", comment: ""); case .withOwner: NekoOutput.label("飼い主と一緒の写真", comment: "") }
        }
    }
    var id = UUID()
    var profileID: String?
    var toolCatID: UUID?
    var prefilledFields: Set<String>?
    var name = ""
    var features = ""
    var food = ""
    var handling = ""
    var medicalStatus = MedicalStatus.unknown
    var medicalDetails = ""
    var photos: [String: String] = [:]
    var updatedAt = Date()
    /// Before 11/8 each cat had its own 「内容を確かめた日」. Kept so older plans
    /// still decode (and an owner-checked record stays out of candidate
    /// refresh); no longer set or shown: the plan has one 「最後に見直した日」.
    var reviewedAt: Date?
    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NekoOutput.label("名前未設定の猫", comment: "") : name }
    var medicalText: String {
        switch medicalStatus {
        case .unknown: NekoOutput.label("病歴・薬は書いていません", comment: "")
        case .none: NekoOutput.label("病歴・薬はなし", comment: "")
        case .recorded: medicalDetails.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? NekoOutput.label("病歴・薬があります。くわしくは飼い主に聞いてください。", comment: "") : medicalDetails
        }
    }
}

struct EvacuationSupply: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var quantity = ""
    var location = ""
    var catID: UUID?
    var isNeeded = true
    /// 「期限」 (round 2, 11/9). Optional so lists saved before still decode.
    /// 11/20: still written (the day's start here) so an older build reads
    /// the same day; `expiresOn` wins whenever it is present.
    var expiresAt: Date?
    /// 11/20: the 期限 as a calendar day, 西暦 "2027-05-20", so a time-zone
    /// change never moves the day or its notice. Absent in older files.
    var expiresOn: String?
    /// 11/21: when the 期限 was last set. A 期限 set less than 14 days ahead
    /// gets its one notice the next 9:00 after this (EvacuationPlan.notices).
    /// Absent in older files, which keep the 14-days-before notice only.
    var expirySetAt: Date?
    // Only follow values we generated. Legacy and edited rows remain user-owned.
    var generatedTitle: String?
    var generatedQuantity: String?
    var recommendationKey: String?
    var automaticCount: Int?
    var medicineNames: [String]?

    var displayTitle: String {
        guard generatedTitle == title else { return title }
        if let key = recommendationKey, EvacuationPlan.recommendedSupplies.contains(key) {
            return NekoOutput.label(key, comment: "")
        }
        if let names = medicineNames {
            return String(format: NekoOutput.label("薬：%@", comment: ""), names.joined(separator: NekoOutput.english ? ", " : "・"))
        }
        return title
    }
    var displayQuantity: String {
        guard generatedQuantity == quantity else { return quantity }
        if medicineNames != nil { return NekoOutput.label("5日分以上", comment: "") }
        guard let key = recommendationKey, let count = automaticCount else { return quantity }
        let label = EvacuationPlan.recommendedQuantity(key, cats: count)
        return label.isEmpty ? quantity : label
    }


    /// Sets (or clears) the 期限 to the day `date` falls on in `calendar`.
    mutating func setExpiry(_ date: Date?, calendar: Calendar = .current, now: Date = Date()) {
        guard let date else { expiresAt = nil; expiresOn = nil; expirySetAt = nil; return }
        let parts = Self.gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return }
        expiresOn = String(format: "%04d-%02d-%02d", year, month, day)
        expiresAt = calendar.startOfDay(for: date)
        expirySetAt = now
    }

    /// The start of the 期限 day in `calendar`: the stored day when there is
    /// one, else the day `expiresAt` falls on there (files saved before 11/20).
    func expiryDate(calendar: Calendar = .current) -> Date? {
        if let expiresOn {
            let parts = expiresOn.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3, (1900...2200).contains(parts[0]),
               let date = Self.gregorian(calendar).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) {
                return calendar.startOfDay(for: date)
            }
        }
        return expiresAt.map { calendar.startOfDay(for: $0) }
    }

    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = calendar.timeZone
        return value
    }

    /// Food, water, medicine and 療法食 have a 期限. An item that already has
    /// one keeps the field, so it can be taken off after a rename.
    var canHaveExpiry: Bool {
        expiresAt != nil || Self.expiryWords.contains { title.localizedCaseInsensitiveContains($0) }
    }
    static let expiryWords = ["フード", "水", "薬", "療法食", "ごはん", "おやつ", "缶", "food", "water", "medicine", "medication", "treat", "diet"]
    /// 「期限まであと〇日」 shows from 30 days before.
    static let expirySoonDays = 30

    /// Whole days from today to the 期限: 0 on the day, below 0 after it.
    func daysUntilExpiry(now: Date, calendar: Calendar = .current) -> Int? {
        guard let expiry = expiryDate(calendar: calendar) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: expiry).day
    }

    /// 「期限まであと〇日」 within 30 days, 「期限切れ」 after; nil otherwise.
    func expiryText(now: Date, calendar: Calendar = .current) -> String? {
        guard let days = daysUntilExpiry(now: now, calendar: calendar), days <= Self.expirySoonDays else { return nil }
        if days < 0 { return NSLocalizedString("期限切れ", comment: "") }
        if days == 0 { return NSLocalizedString("期限は今日", comment: "") }
        return String(format: NSLocalizedString("期限まであと%@日", comment: ""), "\(days)")
    }
}

struct EvacuationDestination: Codable, Equatable, Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case shelter, family, hotel
        var id: String { rawValue }
        var title: String {
            switch self { case .shelter: NekoOutput.label("避難所", comment: ""); case .family: NekoOutput.label("親戚・知人", comment: ""); case .hotel: NekoOutput.label("ペットホテル・病院", comment: "") }
        }
    }
    var id = UUID()
    var name = ""
    var conditions = ""
    var source = ""
    var telephone = ""
    /// Before 11/8 each place had its own 「確かめた日」. Kept so older plans
    /// still decode; no longer set or shown (one 「最後に見直した日」, 11/8).
    var checkedAt: Date?
    /// Added 11/8. Optional so places saved before still decode.
    var address: String?
    /// Kind.rawValue; a value this version does not know reads as not chosen.
    var kindValue: String?

    var kind: Kind? {
        get { kindValue.flatMap(Kind.init(rawValue:)) }
        set { kindValue = newValue?.rawValue }
    }
    /// Name and conditions are enough; where it was checked is optional (11/8).
    var canConfirm: Bool {
        ![name, conditions].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    /// Digits for a 「tel:」 link, or nil when there is no number to call.
    var telephoneURL: URL? {
        let digits = telephone.filter { "0123456789+".contains($0) }
        return digits.count >= 3 ? URL(string: "tel:" + digits) : nil
    }
    /// Opens Maps at the written address.
    var mapURL: URL? {
        let text = (address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let query = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: "https://maps.apple.com/?q=" + query)
    }
    /// Only a change to the conditions undoes 「確かめた」; a new phone number does not.
    mutating func setText(_ key: WritableKeyPath<EvacuationDestination, String>, _ value: String) {
        guard self[keyPath: key] != value else { return }
        self[keyPath: key] = value
        if key == \EvacuationDestination.conditions { checkedAt = nil }
    }
}

struct EvacuationPlan: Codable, Equatable {
    /// 11/14: the lists stop here, and say so where 「追加」 was.
    static let maximumSupplies = 200
    static let maximumDestinations = 30
    /// What a saved plan may hold. Adding stops at the cat limit (10 living,
    /// EvacuationStore); plans saved before with more cats still open.
    static let storedMaximumCats = 30
    var schemaVersion = 1
    var cats: [EvacuationCat] = []
    var supplies: [EvacuationSupply] = EvacuationPlan.recommendedSupplies.map {
        EvacuationSupply(title: NSLocalizedString($0, comment: ""), quantity: EvacuationPlan.recommendedQuantity($0, cats: 1),
            generatedTitle: NSLocalizedString($0, comment: ""), generatedQuantity: EvacuationPlan.recommendedQuantity($0, cats: 1),
            recommendationKey: $0, automaticCount: 1)
    }
    var destinations: [EvacuationDestination] = []
    var contact = ""
    var familyMeetingMemo = ""
    var carriedIDs: Set<UUID> = []
    var checkStartedAt: Date?
    /// Added 11/8, optional so older plans still decode. The half-year review
    /// counts from here; older plans use the earliest date they have.
    var createdAt: Date?
    /// The last time an item was checked: 「最後に見直した日」 (lastReadyDate).
    var lastCheckedAt: Date?
    /// 11/21: 「チェックをやり直す」 and 「見直しを始める」 start the half-year
    /// again from that day. Optional: older plans have none (older versions
    /// ignore it).
    var reviewRestartedAt: Date?
    /// 11/20: 「見直しの時期に知らせる」 (1: on, 2: turned off), kept with the
    /// plan so 保存 brings the choice back with the 期限 after a restore or a
    /// reinstall. Optional: plans saved before (and by older versions, which
    /// ignore it) have none, and the iPhone's own choice is used then.
    var noticeChoice: Int?

    /// The saved choice when it is one this version knows.
    var savedNoticeChoice: Int? { noticeChoice.flatMap { [1, 2].contains($0) ? $0 : nil } }

    var photoNames: Set<String> { Set(cats.flatMap { $0.photos.values }) }

    /// A starting point, not a judgement that the list is complete.
    static let recommendedSupplies = [
        "キャリー", "フード・水・食器", "トイレ用品", "この子の情報の控え",
        "猫砂・ペットシーツ", "薬・療法食", "ワクチン証明の控え", "首輪・迷子札",
        "ハーネス・リード", "洗濯ネット", "タオル・毛布", "ゴミ袋・ウェットティッシュ"
    ]

    /// Amounts scale with the number of cats: one carrier each, food for each.
    static func recommendedQuantity(_ title: String, cats: Int) -> String {
        switch title {
        case "キャリー": cats > 1 ? String(format: NekoOutput.label("%@個（1匹に1つ）", comment: ""), "\(cats)") : NekoOutput.label("1個", comment: "")
        case "フード・水・食器": cats > 1 ? String(format: NekoOutput.label("5日分以上×%@匹", comment: ""), "\(cats)") : NekoOutput.label("5日分以上", comment: "")
        case "猫砂・ペットシーツ": NekoOutput.label("5日分以上", comment: "")
        default: ""
        }
    }

    /// Adds recommended items that are not on the list yet. Existing items,
    /// their amounts and places are never changed. Returns how many were added.
    @discardableResult
    mutating func addRecommendedSupplies(departed: Set<String> = []) -> Int {
        let titles = Set(supplies.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) })
        let count = max(livingCats(departed: departed).count, 1)
        var added = 0
        let english = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap { Bundle(path: $0) }
        for title in Self.recommendedSupplies where supplies.count < Self.maximumSupplies {
            let englishTitle = english?.localizedString(forKey: title, value: title, table: nil) ?? title
            guard !titles.contains(title), !titles.contains(englishTitle) else { continue }
            let label = NSLocalizedString(title, comment: "")
            let amount = Self.recommendedQuantity(title, cats: count)
            supplies.append(EvacuationSupply(title: label, quantity: amount, generatedTitle: label,
                generatedQuantity: amount, recommendationKey: title, automaticCount: count))
            added += 1
        }
        return added
    }

    /// 11/21: the cats still to take along; one whose 旅立った日 is recorded
    /// (by its profile or as a tool cat) is not shown, printed or counted.
    /// The app passes CatFarewell.departedIdentifiers() (this file is also
    /// built alone by the CI checks, without the app's views).
    func livingCats(departed: Set<String>) -> [EvacuationCat] {
        cats.filter { !$0.isDeparted(departed) }
    }

    /// 11/21: the cats whose 旅立った日 is recorded, by their id in this plan.
    func departedCatIDs(departed: Set<String>) -> Set<UUID> {
        Set(cats.filter { $0.isDeparted(departed) }.map(\.id))
    }

    /// 11/21: the checklist: items on it, without those kept for a departed
    /// cat (they stay in the plan, only no longer shown, counted or reminded).
    func activeSupplies(departed: Set<String>) -> [EvacuationSupply] {
        let gone = departedCatIDs(departed: departed)
        return supplies.filter { $0.isNeeded && !($0.catID.map(gone.contains) ?? false) }
    }

    mutating func removeCat(_ id: UUID, departed: Set<String> = []) {
        cats.removeAll { $0.id == id }
        let removed = Set(supplies.filter { $0.catID == id }.map(\.id))
        supplies.removeAll { $0.catID == id }
        carriedIDs.subtract(removed)
        followCatCount(departed: departed)
    }

    /// Amounts this app wrote follow the number of cats (one carrier each, food
    /// for each). An amount the owner wrote is never changed. A changed amount
    /// is checked again, like an edited item.
    mutating func followCatCount(departed: Set<String> = []) {
        // 11/21: a cat whose 旅立った日 is recorded needs no carrier or food.
        let count = max(livingCats(departed: departed).count, 1)
        for index in supplies.indices where supplies[index].catID == nil {
            guard let key = supplies[index].recommendationKey,
                  supplies[index].generatedTitle == supplies[index].title,
                  supplies[index].generatedQuantity == supplies[index].quantity else { continue }
            guard let oldCount = supplies[index].automaticCount, oldCount != count,
                  ["キャリー", "フード・水・食器"].contains(key) else { continue }
            let current = Self.recommendedQuantity(key, cats: count)
            guard !current.isEmpty, current != supplies[index].quantity else { continue }
            supplies[index].quantity = current
            supplies[index].generatedQuantity = current
            supplies[index].automaticCount = count
            carriedIDs.remove(supplies[index].id)
        }
    }

    /// Each cat's medicines from 「この子のこと」 have one item. An item this app
    /// made (「薬：」) follows the current names; one the owner renamed stays.
    mutating func followMedicines(_ medicines: [UUID: [String]], departed: Set<String> = []) {
        // 11/21: a departed cat's medicine is not added (an item kept stays).
        for cat in livingCats(departed: departed) {
            let names = (medicines[cat.id] ?? []).filter { !$0.isEmpty }
            guard !names.isEmpty else { continue }
            let english = Bundle.main.localizations.contains("en") && Bundle.main.preferredLocalizations.first == "en"
            let title = String(format: NSLocalizedString("薬：%@", comment: ""), names.joined(separator: english ? ", " : "・"))
            if let index = supplies.firstIndex(where: { $0.catID == cat.id && $0.medicineNames != nil }) {
                guard supplies[index].generatedTitle == supplies[index].title,
                      supplies[index].medicineNames != names else { continue }
                supplies[index].title = title
                supplies[index].generatedTitle = title
                supplies[index].medicineNames = names
                carriedIDs.remove(supplies[index].id)
            } else if supplies.contains(where: { $0.catID == cat.id && ($0.title.hasPrefix("薬") || $0.title.hasPrefix("Medication: ")) }) {
                continue
            } else if supplies.count < Self.maximumSupplies {
                supplies.append(EvacuationSupply(title: title, quantity: NSLocalizedString("5日分以上", comment: ""), catID: cat.id, generatedTitle: title, generatedQuantity: NSLocalizedString("5日分以上", comment: ""), medicineNames: names))
            }
        }
    }

    /// Records the item as ready, or not, and the day it was last made ready.
    mutating func toggleCarried(_ id: UUID, now: Date = Date()) {
        if carriedIDs.contains(id) { carriedIDs.remove(id); return }
        carriedIDs.insert(id)
        if checkStartedAt == nil { checkStartedAt = now }
        lastCheckedAt = now
    }

    /// 「いま避難する」 (round 2): an item taken on the day is in hand, so the
    /// day is recorded; nothing else changes (the list's own checks stay).
    /// Opening and leaving that screen without a check records nothing.
    mutating func recordTaken(_ id: UUID, now: Date = Date()) {
        guard supplies.contains(where: { $0.id == id }) else { return }
        lastCheckedAt = now
    }

    /// 「見直しを始める」 and 「チェックをやり直す」: every item is checked again.
    mutating func clearChecks(now: Date = Date()) {
        carriedIDs = []
        checkStartedAt = nil
        lastCheckedAt = nil
        // 11/21: starting again is a review; the half-year counts from today.
        reviewRestartedAt = now
    }

    /// 「最後に見直した日」 (11/8): the one date shown, on the list, the memo and
    /// the PDF, and the half-year review counts from it. Plans saved before
    /// 11/8 only have the day checking began.
    var lastReadyDate: Date? { lastCheckedAt ?? checkStartedAt }

    /// The earliest day this plan knows about, for plans saved before createdAt.
    var earliestKnownDate: Date? {
        var dates: [Date] = cats.map(\.updatedAt)
        dates += cats.compactMap(\.reviewedAt)
        dates += destinations.compactMap(\.checkedAt)
        dates += [checkStartedAt, lastCheckedAt].compactMap { $0 }
        return dates.min()
    }

    /// Sets createdAt once, at the first save. Never moves it later.
    mutating func stampCreation(now: Date = Date()) {
        if createdAt == nil { createdAt = earliestKnownDate ?? now }
    }

    /// The half-year review counts from when the plan was first made, or from
    /// 「最後に見直した日」 when that is later (11/8: one date).
    func reviewIsDue(now: Date = Date(), dismissedAt: Date) -> Bool {
        let halfYear: TimeInterval = 182 * 24 * 60 * 60
        let made = createdAt ?? earliestKnownDate ?? now
        let start = max(made, lastReadyDate ?? made, reviewRestartedAt ?? made)
        return now.timeIntervalSince(start) > halfYear && now.timeIntervalSince(dismissedAt) > halfYear
    }

    /// The item on the list whose 期限 comes first, when it is within 30 days or past.
    func nearestExpiry(now: Date = Date(), calendar: Calendar = .current,
                       departed: Set<String> = []) -> EvacuationSupply? {
        activeSupplies(departed: departed).filter { $0.expiryText(now: now, calendar: calendar) != nil }
            .min { ($0.expiryDate(calendar: calendar) ?? .distantFuture) < ($1.expiryDate(calendar: calendar) ?? .distantFuture) }
    }

    /// The hub's step 1 line: 「フードの期限まであと12日」.
    func expiryState(now: Date = Date(), calendar: Calendar = .current, departed: Set<String> = []) -> String? {
        guard let item = nearestExpiry(now: now, calendar: calendar, departed: departed),
              let text = item.expiryText(now: now, calendar: calendar) else { return nil }
        let title = item.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? NSLocalizedString("持ち物", comment: "") : title
        return text == NSLocalizedString("期限切れ", comment: "") ? String(format: NSLocalizedString("%@が期限切れ", comment: ""), name) : String(format: NSLocalizedString("%@の%@", comment: ""), name, text)
    }

    /// When the half-year review falls due, as `reviewIsDue` counts it (the
    /// later of the start and the day the note was closed, plus half a year).
    /// Nil for a plan never saved.
    func reviewDueDate(dismissedAt: Date) -> Date? {
        guard let made = createdAt ?? earliestKnownDate else { return nil }
        let start = max(made, lastReadyDate ?? made, reviewRestartedAt ?? made, dismissedAt)
        return start.addingTimeInterval(182 * 24 * 60 * 60)
    }

    /// The notices 「見直しの時期に知らせる」 sets (round 2): the half-year review,
    /// and 14 days before each 期限 (one per day). Text only: no item and no
    /// cat's name, as the app's other notices. Only days still ahead.
    func notices(now: Date = Date(), dismissedAt: Date, calendar: Calendar = .current,
                 departed: Set<String> = []) -> [EvacuationScheduledNotice] {
        func nineOClock(onOrAfter date: Date) -> Date? {
            guard let day = calendar.date(bySettingHour: EvacuationScheduledNotice.hour, minute: 0, second: 0,
                                          of: date) else { return nil }
            return day >= date ? day : calendar.date(byAdding: .day, value: 1, to: day)
        }
        var result: [EvacuationScheduledNotice] = []
        if let due = reviewDueDate(dismissedAt: dismissedAt), let at = nineOClock(onOrAfter: due), at > now {
            result.append(EvacuationScheduledNotice(id: EvacuationScheduledNotice.reviewID, date: at,
                                                    body: NSLocalizedString("避難の備えを見直す時期です。", comment: "")))
        }
        // 11/21: an item kept for a departed cat sets no notice (activeSupplies).
        // 14 days before each 期限, at 9:00. A 期限 set less than 14 days
        // ahead gets one the next 9:00 after it was set, on or before its day
        // (it said 「14日前に知らせます」 and set none). One per day: the
        // nearest 期限 of the day is the one counted.
        var byDay: [Date: (at: Date, daysLeft: Int)] = [:]
        for item in activeSupplies(departed: departed) {
            guard let expiry = item.expiryDate(calendar: calendar),
                  let before = calendar.date(byAdding: .day, value: -EvacuationScheduledNotice.expiryDaysBefore, to: expiry),
                  var at = calendar.date(bySettingHour: EvacuationScheduledNotice.hour, minute: 0, second: 0, of: before)
            else { continue }
            if let set = item.expirySetAt, set > at, let late = nineOClock(onOrAfter: set) { at = late }
            // Days already past are dropped before the limit, so they never
            // take the places of the days still ahead; none after the 期限.
            guard at > now, let end = calendar.date(byAdding: .day, value: 1, to: expiry), at < end else { continue }
            let day = calendar.startOfDay(for: at)
            let left = max(calendar.dateComponents([.day], from: day, to: expiry).day ?? 0, 0)
            if let kept = byDay[day], kept.daysLeft <= left { continue }
            byDay[day] = (at, left)
        }
        let ahead = byDay.sorted { $0.key < $1.key }
        for (day, value) in ahead.prefix(EvacuationScheduledNotice.expiryLimit) {
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let id = EvacuationScheduledNotice.expiryPrefix
                + String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            result.append(EvacuationScheduledNotice(id: id, date: value.at,
                body: value.daysLeft == 0 ? NSLocalizedString("持ち出すものの期限は今日です。", comment: "")
                    : value.daysLeft == 1 ? NSLocalizedString("持ち出すものの期限まであと1日です。", comment: "")
                    : String(format: NSLocalizedString("持ち出すものの期限まであと%d日です。", comment: ""), value.daysLeft)))
        }
        return result
    }

    func validate() throws {
        guard schemaVersion == 1, cats.count <= Self.storedMaximumCats, supplies.count <= Self.maximumSupplies,
              destinations.count <= Self.maximumDestinations,
              Set(cats.map(\.id)).count == cats.count,
              Set(supplies.map(\.id)).count == supplies.count,
              Set(destinations.map(\.id)).count == destinations.count,
              carriedIDs.isSubset(of: Set(supplies.map(\.id))) else {
            throw EvacuationStorageError.invalidRecord
        }
        let catIDs = Set(cats.map(\.id))
        guard supplies.allSatisfy({ item in item.catID.map { catIDs.contains($0) } ?? true }),
              cats.allSatisfy({ cat in cat.photos.keys.allSatisfy { EvacuationCat.PhotoRole(rawValue: $0) != nil } }),
              photoNames.count == cats.reduce(0, { $0 + $1.photos.count }),
              photoNames.allSatisfy(Self.isPhotoName) else { throw EvacuationStorageError.invalidRecord }
    }

    static func isPhotoName(_ name: String) -> Bool {
        guard name.hasSuffix(".jpg") else { return false }
        let stem = String(name.dropLast(4))
        return UUID(uuidString: stem)?.uuidString == stem
    }
}

/// One local notice of 「避難に備える」 (round 2). The identifiers share the
/// 「evacuation.」 prefix, as the album's 「album-arrival.」, so every one can be
/// replaced or removed together.
struct EvacuationScheduledNotice: Equatable {
    static let prefix = "evacuation."
    static let reviewID = "evacuation.review"
    static let expiryPrefix = "evacuation.expiry."
    static let hour = 9
    static let expiryDaysBefore = 14
    /// iOS keeps 64 waiting notices for the whole app; this tool uses few.
    static let expiryLimit = 20
    let id: String
    let date: Date
    let body: String
}

enum EvacuationStorageError: LocalizedError {
    case invalidRecord, unreadable, photoUnavailable, proofUnavailable, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalidRecord, .unreadable: NSLocalizedString("避難の備えを開けませんでした。書いた内容は消えていません。", comment: "")
        case .proofUnavailable: NSLocalizedString("ワクチンの証明写真を読み込めませんでした。登録した写真を確認してからもう一度お試しください。", comment: "")
        case .photoUnavailable: NSLocalizedString("写真を開けませんでした。もう一度選んでください。", comment: "")
        case .tooLarge: NSLocalizedString("内容が長すぎます。長い欄を短くしてください。", comment: "")
        }
    }
}

/// Only owns EvacuationPreparation. Never reads or migrates lost-cat records.
/// All changes commit the manifest before removing obsolete, explicitly owned photos.
final class EvacuationRepository {
    let directory: URL
    private let manifest: URL
    private(set) var committed: EvacuationPlan
    private(set) var pendingPhotoCleanup = 0
    private let write: (Data, URL) throws -> Void

    init(directory: URL, write: @escaping (Data, URL) throws -> Void = { data, url in
#if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
#else
        try data.write(to: url, options: .atomic)
#endif
    }) throws {
        self.directory = directory
        self.manifest = directory.appendingPathComponent("plan.json")
        self.write = write
        if FileManager.default.fileExists(atPath: manifest.path) {
            let data = try Data(contentsOf: manifest)
            guard data.count <= 3_000_000 else { throw EvacuationStorageError.tooLarge }
            committed = try JSONDecoder().decode(EvacuationPlan.self, from: data)
            try committed.validate()
        } else {
            // Missing is only a fresh install if this exclusive folder is empty.
            // Never infer ownership from an empty/default manifest after data loss.
            if FileManager.default.fileExists(atPath: directory.path) {
                guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty else {
                    throw EvacuationStorageError.unreadable
                }
            }
            committed = EvacuationPlan()
        }
        reconcileOwnedPhotos()
    }

    func commit(_ plan: EvacuationPlan, newPhotos: [String: Data] = [:]) throws {
#if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        try AppRecordDataset.requireWritable(manifest)
#endif
        try plan.validate()
        let data = try JSONEncoder().encode(plan)
        guard data.count <= 3_000_000 else { throw EvacuationStorageError.tooLarge }
        guard Set(newPhotos.keys).isSubset(of: plan.photoNames),
              newPhotos.allSatisfy({ EvacuationPlan.isPhotoName($0.key) && !$0.value.isEmpty
                  && !FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.key).path) })
        else { throw EvacuationStorageError.invalidRecord }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var created: [URL] = []
        do {
            for (name, bytes) in newPhotos {
                let url = directory.appendingPathComponent(name)
                created.append(url)
                try write(bytes, url)
            }
            try write(data, manifest)
            NotificationCenter.default.post(name: Notification.Name("neko.app-records.committed.v1"), object: manifest)
        } catch {
            created.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
        committed = plan
        reconcileOwnedPhotos()
    }

    /// 11/8: a photo copy that could not be removed is tried again quietly,
    /// never shown as a task for the owner (as in CareHandoffRepository).
    func retryPhotoCleanup() {
        guard pendingPhotoCleanup > 0 else { return }
#if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
#endif
        reconcileOwnedPhotos()
    }

    /// The exclusive directory plus UUID.jpg filename is the ownership boundary.
    /// Rescanning retries failures after relaunch and also finds pre-commit crash
    /// leftovers. Never clean anything while the manifest is unreadable.
    private func reconcileOwnedPhotos() {
        pendingPhotoCleanup = 0
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            for file in files where EvacuationPlan.isPhotoName(file.lastPathComponent)
                && !committed.photoNames.contains(file.lastPathComponent) {
                do {
                    let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { continue }
                    try FileManager.default.removeItem(at: file)
                } catch { pendingPhotoCleanup += 1 }
            }
        } catch { pendingPhotoCleanup += 1 }
    }

    func photoURL(_ name: String) throws -> URL {
        guard EvacuationPlan.isPhotoName(name), committed.photoNames.contains(name) else {
            throw EvacuationStorageError.photoUnavailable
        }
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { throw EvacuationStorageError.photoUnavailable }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw EvacuationStorageError.photoUnavailable }
        return url
    }
}

/// The only text boundary used by screen, image and PDF. Private fields do not
/// reach a renderer when not selected. Never contains home location or identifiers.
struct EvacuationDisclosure: Equatable {
    var food = true
    var handling = true
    var medical = false
    var contact = false
    var withOwnerPhoto = false
    /// Vaccinations with their proofs and the microchip, from 「この子のこと」.
    /// Off at first: proofs often show the owner's name and address.
    var catCare = false

    func fields(cat: EvacuationCat, plan: EvacuationPlan) -> [(String, String)] {
        var result: [(String, String)] = []
        func add(_ title: String, _ value: String) {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append((title, text.isEmpty ? NSLocalizedString("未記入", comment: "") : text))
        }
        add(NSLocalizedString("見分ける特徴", comment: ""), cat.features)
        if food { add(NSLocalizedString("いつものごはん", comment: ""), cat.food) }
        if handling { add(NSLocalizedString("接し方・苦手なこと", comment: ""), cat.handling) }
        if medical { add(NSLocalizedString("病歴・薬", comment: ""), cat.medicalText) }
        if contact { add(NSLocalizedString("飼い主の連絡先", comment: ""), plan.contact) }
        return result
    }
}

extension EvacuationCat {
    /// 11/21: its 旅立った日 is recorded, under its profile or as a tool cat
    /// (the keys CatCareSubject uses).
    func isDeparted(_ departed: Set<String>) -> Bool {
        // Identifiers are UUID text; their case is not relied on.
        let keys = Set(departed.map { $0.lowercased() })
        if let profileID, keys.contains(profileID.lowercased()) { return true }
        return keys.contains("tool-" + (toolCatID ?? id).uuidString.lowercased())
    }
}
