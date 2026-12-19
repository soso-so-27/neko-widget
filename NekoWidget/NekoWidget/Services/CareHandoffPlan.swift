import Foundation

struct CareMeal: Codable, Equatable, Identifiable {
    var id = UUID()
    var time = ""
    var food = ""
    var amount = ""
}

/// A shared cat's request never replaces another cat's household defaults.
struct CareHandoffContext: Codable, Equatable {
    var recipient = ""
    var period = ""
    var request = ""
}

struct CareCat: Codable, Equatable, Identifiable {
    enum HealthStatus: String, Codable, CaseIterable {
        case unknown, none, recorded
        var title: String {
            switch self { case .unknown: NekoOutput.label("未確認", comment: ""); case .none: NekoOutput.label("なし", comment: ""); case .recorded: NekoOutput.label("あり", comment: "") }
        }
    }
    var id = UUID()
    var profileID: String?
    // Stable across tools, including cats without a household profile. Never match by name.
    var toolCatID: UUID?
    var familyContext: CareHandoffContext? = nil
    var familyDetached: Bool? = nil
    var familyPhotoLink: String? = nil
    var prefilledFields: Set<String>?
    var name = ""
    var photoName: String?
    // Preserve free-form food information without guessing meal times or doses.
    var usualFood: String?
    // Separate from the whole food section: editing a meal must not turn an
    // untouched imported paragraph into an authoritative source in reverse.
    var prefilledUsualFood: Bool?
    var meals = [CareMeal()]
    var water = ""
    var toilet = ""
    var handling = ""
    var important = ""
    /// 「こんな時は連絡を」: when the sitter should call. Optional so older memos still open.
    var callWhen: String?
    var healthStatus = HealthStatus.unknown
    var healthDetails = ""
    var updatedAt = Date()
    /// 11/8: true after 「このメモの写真を外す」, so the face photo from
    /// 「この子のこと」 is not put back. Optional so older memos still open.
    var photoRemoved: Bool? = nil
    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NekoOutput.label("名前未設定の猫", comment: "") : name }
    var reusableFood: String {
        var parts = [usualFood ?? ""].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for meal in meals {
            let fields = [("時間", meal.time), ("フード", meal.food), (NekoOutput.label("量", comment: ""), meal.amount)]
                .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !fields.isEmpty { parts.append(fields.map { String(format: NekoOutput.label("%@：%@", comment: ""), NekoOutput.label($0.0, comment: ""), $0.1) }.joined(separator: "\n")) }
        }
        return parts.joined(separator: "\n\n")
    }
    var foodForCandidateRefresh: String? {
        guard prefilledFields?.contains("food") != true else { return nil }
        // Older mixed records have no paragraph-level provenance. Keep them
        // local rather than guessing that the remaining paragraph was typed.
        if let usualFood, !usualFood.isEmpty, prefilledUsualFood != false { return nil }
        return reusableFood
    }
    var healthText: String {
        switch healthStatus {
        case .unknown: NekoOutput.label("薬・アレルギーは書いていません。飼い主に聞いてください。", comment: "")
        case .none: NekoOutput.label("薬・アレルギーはなし", comment: "")
        case .recorded: healthDetails.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? NekoOutput.label("薬・アレルギーがあります。くわしくは飼い主に聞いてください。", comment: "") : healthDetails
        }
    }
}

struct CareHandoffPlan: Codable, Equatable {
    /// What a saved memo may hold. Adding stops at the cat limit (10 living,
    /// CareHandoffStore, 11/14); memos saved before with more cats still open.
    static let storedMaximumCats = 20
    struct DetachedPhoto: Codable, Equatable, Identifiable {
        var id: UUID
        var photoName: String
        var familyPhotoLink: String? = nil
    }
    var schemaVersion = 1
    var cats: [CareCat] = []
    var recipient = ""
    var period = ""
    var request = ""
    var contact = ""
    var backupContact = ""
    var veterinarian = ""
    /// 11/8: what the last memo included, offered again next time. Nil until a
    /// memo is made; optional so older plans still open.
    var includesHealth: Bool? = nil
    var includesContacts: Bool? = nil
    /// 11/8: when the last memo was made. 14 days later the period and the
    /// request start empty, so an old trip is not handed over again.
    var lastMadeAt: Date? = nil
    /// 11/21: the period and the request as that memo handed them over. Only
    /// that text expires: what was typed after it (the next stay) is never
    /// emptied. Optional: older plans have none, and then nothing expires.
    var madePeriod: String? = nil
    var madeRequest: String? = nil
    /// Round 2 (11/8): 「家の中のこと」, once for the household, never per cat.
    /// No address or keys. Optional so older plans still open.
    var houseFoodPlace: String? = nil
    var houseCarrierPlace: String? = nil
    var houseHidingPlace: String? = nil
    var houseOther: String? = nil
    var detachedPhotos: [DetachedPhoto]? = nil
    var photoNames: Set<String> { Set(cats.compactMap(\.photoName) + (detachedPhotos ?? []).map(\.photoName)) }

    static func personalBackup(_ data: Data) throws -> Data {
        typealias Object = FamilyNotebookRecordOrigin.Object
        var plan = try FamilyNotebookRecordOrigin.personalObject(data, tool: "CareHandoff")
        let live = try FamilyNotebookRecordOrigin.decode(data)["cats"] as? [Object] ?? []
        guard let cats = plan["cats"] as? [Object] else { throw CareHandoffError.unreadable }
        var detached = plan["detachedPhotos"] as? [Object] ?? []
        plan["cats"] = cats.compactMap { input -> Object? in
            var row = input
            if let id = row["id"] as? String, let name = row["photoName"] as? String,
               Set(row.keys).isSubset(of: ["id", "toolCatID", "photoName", "photoRemoved", "prefilledFields", "updatedAt"]) {
                detached.removeAll { $0["id"] as? String == id }
                var photo: Object = ["id": id, "photoName": name]
                photo["familyPhotoLink"] = live.first { $0["id"] as? String == id }?["familyPhotoLink"]
                detached.append(photo); return nil
            }
            row.merge(["name": "", "water": "", "toilet": "", "handling": "", "important": "",
                       "healthStatus": "unknown", "healthDetails": "", "updatedAt": 0]) { value, _ in value }
            var meals = (row["meals"] as? [Object] ?? []).map {
                $0.merging(["time": "", "food": "", "amount": ""]) { value, _ in value }
            }
            if meals.isEmpty, row["familyContext"] == nil, let id = row["id"] { meals = [["id": id, "time": "", "food": "", "amount": ""]] }
            if let context = row["familyContext"] as? Object {
                row["familyContext"] = context.merging(["recipient": "", "period": "", "request": ""]) { value, _ in value }
            }
            row["meals"] = meals
            return row
        }
        if !detached.isEmpty { plan["detachedPhotos"] = detached }
        let bytes = try FamilyNotebookRecordOrigin.encode(plan)
        try JSONDecoder().decode(Self.self, from: bytes).validate()
        return bytes
    }

    mutating func reconnectPhotos() {
        guard let detachedPhotos else { return }
        self.detachedPhotos = detachedPhotos.filter { photo in
            let matches = cats.indices.filter { index in
                let cat = cats[index]
                guard cat.familyDetached != true else { return false }
                if let link = photo.familyPhotoLink { return cat.familyPhotoLink == link }
                return cat.id == photo.id && cat.familyContext != nil
            }
            guard matches.count == 1, let index = matches.first,
                  cats[index].photoName == nil else { return true }
            cats[index].photoName = photo.photoName
            return false
        }
    }

    /// Round 2 (11/8): cats with a profile but no care memo yet, in the
    /// profiles' order. They are offered in 「お願いする猫」; a tap makes the
    /// memo, the same way opening the cat in the tool does.
    func profileIDsWithoutMemo(_ profileIDs: [String]) -> [String] {
        var seen = Set<String>()
        return profileIDs.filter { id in seen.insert(id).inserted && !cats.contains { $0.profileID == id } }
    }

    static let staleRequestAge: TimeInterval = 14 * 24 * 60 * 60
    /// All local cats share the household's request. A family notebook cat
    /// always has its own request, even when the current wording is identical.
    struct RequestGroup: Identifiable {
        let id: UUID
        let cats: [CareCat]
        var ids: Set<UUID> { Set(cats.map(\.id)) }
        var label: String { cats.map(\.displayName).joined(separator: NekoOutput.label("・", comment: "")) }
    }
    func requestGroups(chosen: Set<UUID>) -> [RequestGroup] {
        let selected = cats.filter { chosen.contains($0.id) }
        let local = selected.filter { $0.familyContext == nil }
        var groups: [RequestGroup] = []
        if let first = local.first { groups.append(.init(id: first.id, cats: local)) }
        for cat in selected where cat.familyContext != nil {
            groups.append(.init(id: cat.id, cats: [cat]))
        }
        return groups
    }

    func requestText(_ key: WritableKeyPath<CareHandoffContext, String>,
                     _ planKey: WritableKeyPath<CareHandoffPlan, String>, chosen: Set<UUID>) -> String {
        let groups = requestGroups(chosen: chosen)
        guard groups.count == 1, let group = groups.first, group.ids == chosen else { return "" }
        return group.cats.first?.familyContext?[keyPath: key] ?? self[keyPath: planKey]
    }
    mutating func setRequestText(_ value: String, _ key: WritableKeyPath<CareHandoffContext, String>,
                                 _ planKey: WritableKeyPath<CareHandoffPlan, String>, chosen: Set<UUID>) {
        let groups = requestGroups(chosen: chosen)
        guard groups.count == 1, let group = groups.first, group.ids == chosen,
              let index = cats.firstIndex(where: { $0.id == group.id }) else { return }
        if cats[index].familyContext == nil { self[keyPath: planKey] = value }
        else { cats[index].familyContext?[keyPath: key] = value }
    }

    /// 14 days after the last memo, unless its period is a stay still ahead
    /// (a memo made early for a trip is not old yet).
    func requestIsStale(now: Date = Date(), calendar: Calendar = CareCheckTable.calendar) -> Bool {
        guard let lastMadeAt, now.timeIntervalSince(lastMadeAt) > Self.staleRequestAge else { return false }
        // A blank checklist is not evidence that the trip ended. Never expire
        // new text, an ambiguous date, or a request with no matching snapshot.
        guard madePeriod == period,
              let stay = CareCheckTable.range(period: period, now: lastMadeAt, calendar: calendar)
        else { return false }
        return stay.end < calendar.startOfDay(for: now)
    }
    /// 11/8, 11/21: empties the period and the request of an old trip, only
    /// where they are still the text the last memo handed over. Text typed
    /// since, and a plan saved before 11/21 (nothing recorded), stay as they
    /// are. A cat shared in the family notebook keeps its own. True if changed.
    @discardableResult
    mutating func clearStaleRequest(now: Date = Date(), calendar: Calendar = CareCheckTable.calendar) -> Bool {
        guard requestIsStale(now: now, calendar: calendar) else { return false }
        if let madePeriod, period == madePeriod { period = "" }
        if let madeRequest, request == madeRequest { request = "" }
        lastMadeAt = nil; madePeriod = nil; madeRequest = nil
        return true
    }

    func validate() throws {
        guard [1,2].contains(schemaVersion), cats.count <= Self.storedMaximumCats,
              Set(cats.map(\.id)).count == cats.count,
              cats.allSatisfy({ (!$0.meals.isEmpty || $0.familyContext != nil) && $0.meals.count <= 8
                  && Set($0.meals.map(\.id)).count == $0.meals.count }),
              Set((detachedPhotos ?? []).map(\.id)).count == (detachedPhotos ?? []).count,
              photoNames.count == cats.compactMap(\.photoName).count + (detachedPhotos ?? []).count,
              photoNames.allSatisfy(Self.isPhotoName) else { throw CareHandoffError.unreadable }
    }
    static func isPhotoName(_ name: String) -> Bool {
        guard name.hasSuffix(".jpg") else { return false }
        return UUID(uuidString: String(name.dropLast(4)))?.uuidString == String(name.dropLast(4))
    }
}

enum CareHandoffError: LocalizedError {
    case unreadable, photoUnavailable, tooLarge, noSelection
    var errorDescription: String? {
        switch self {
        case .unreadable: NekoOutput.label("お世話メモを開けませんでした。書いた内容は消えていません。", comment: "")
        case .photoUnavailable: NekoOutput.label("写真を開けません。写真を選び直してください。", comment: "")
        case .tooLarge: NekoOutput.label("メモが長すぎます。長い欄を短くしてから、もう一度お試しください。", comment: "")
        case .noSelection: NekoOutput.label("渡す猫を選んでください。", comment: "")
        }
    }
}

/// This repository exclusively owns CareHandoff. Never migrates other tools.
final class CareHandoffRepository {
    let directory: URL
    private let manifest: URL
    private let write: (Data, URL) throws -> Void
    private(set) var committed: CareHandoffPlan
    private(set) var pendingPhotoCleanup = 0

    init(directory: URL, write: @escaping (Data, URL) throws -> Void = { data, url in
#if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
#else
        try data.write(to: url, options: .atomic)
#endif
    }) throws {
        self.directory = directory
        manifest = directory.appendingPathComponent("plan.json")
        self.write = write
        if FileManager.default.fileExists(atPath: manifest.path) {
            let data = try Data(contentsOf: manifest)
            guard data.count <= 6_000_000 else { throw CareHandoffError.tooLarge }
            committed = try JSONDecoder().decode(CareHandoffPlan.self, from: data)
            try committed.validate()
        } else {
            if FileManager.default.fileExists(atPath: directory.path) {
                guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty
                else { throw CareHandoffError.unreadable }
            }
            committed = CareHandoffPlan()
        }
        reconcileOwnedPhotos()
    }

    func commit(_ projected: CareHandoffPlan, newPhotos: [String: Data] = [:], familyProjection: Bool = false) throws {
#if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        try AppRecordDataset.requireWritable(manifest)
#endif
        var plan = projected
        if familyProjection { plan.reconnectPhotos() }
        try plan.validate()
        let displayed = try JSONEncoder().encode(plan)
        guard displayed.count <= 3_000_000 else { throw CareHandoffError.tooLarge }
        let before = try manifestData()
        let data: Data
        if familyProjection && projected != plan {
            let marked = try FamilyNotebookRecordOrigin.recording(JSONEncoder().encode(projected), over: before, tool: "CareHandoff", family: true)
            data = try FamilyNotebookRecordOrigin.recording(displayed, over: marked, tool: "CareHandoff", family: false)
        } else {
            data = try FamilyNotebookRecordOrigin.recording(displayed, over: before, tool: "CareHandoff", family: familyProjection)
        }
        guard data.count <= 6_000_000 else { throw CareHandoffError.tooLarge }
        guard Set(newPhotos.keys).isSubset(of: plan.photoNames),
              newPhotos.allSatisfy({ CareHandoffPlan.isPhotoName($0.key) && !$0.value.isEmpty
                  && !FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.key).path) })
        else { throw CareHandoffError.unreadable }
#if os(iOS)
        if !familyProjection { try FamilyNotebookToolSharing.handoffChanged(before: committed, after: plan, directory: directory) }
#endif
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

    private func manifestData() throws -> Data? {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
        return try Data(contentsOf: manifest)
    }

    func personalPlanForImport() throws -> CareHandoffPlan {
        guard let bytes = try manifestData() else { return .init() }
        return try JSONDecoder().decode(CareHandoffPlan.self, from: CareHandoffPlan.personalBackup(bytes))
    }

    /// 11/8: a photo copy that could not be removed is tried again quietly,
    /// never shown as a task for the owner.
    func retryPhotoCleanup() {
        guard pendingPhotoCleanup > 0 else { return }
#if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
#endif
        reconcileOwnedPhotos()
    }

    private func reconcileOwnedPhotos() {
        pendingPhotoCleanup = 0
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            for file in try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                where CareHandoffPlan.isPhotoName(file.lastPathComponent)
                    && !committed.photoNames.contains(file.lastPathComponent) {
                do {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                    try FileManager.default.removeItem(at: file)
                } catch { pendingPhotoCleanup += 1 }
            }
        } catch { pendingPhotoCleanup += 1 }
    }

    func photoURL(_ name: String) throws -> URL {
        guard CareHandoffPlan.isPhotoName(name), committed.photoNames.contains(name)
        else { throw CareHandoffError.photoUnavailable }
        let url = directory.appendingPathComponent(name)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CareHandoffError.photoUnavailable }
        return url
    }
}

/// The only disclosure boundary; renderers receive neither the plan nor unselected cats.
/// 11/8: rows the owner has not written are left out of the handed memo; the
/// app says what is missing before it is made.
struct CareHandoffDisclosure {
    var catIDs: Set<UUID> = []
    var health = false
    var contacts = false

    private static func trimmed(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// A row with nothing written, or one that only says so (「未記入…」「未確認」).
    static func isUnwritten(_ text: String) -> Bool {
        let value = trimmed(text)
        return value.isEmpty
    }
    static func written(_ fields: [(String, String)]) -> [(String, String)] {
        fields.filter { !isUnwritten($0.1) }
    }

    /// A family cat's own request, printed with the cat when the memo carries
    /// one (any chosen cat is shared in the family notebook); else nothing.
    func requestFields(cat: CareCat, plan: CareHandoffPlan) -> [(String, String)] {
        guard plan.cats.contains(where: { catIDs.contains($0.id) && $0.familyContext != nil }) else { return [] }
        let context = cat.familyContext ?? .init(recipient: plan.recipient, period: plan.period, request: plan.request)
        return Self.written([(NekoOutput.label("お願いする相手", comment: ""), context.recipient), (NekoOutput.label("お願いする期間", comment: ""), context.period),
                             (NekoOutput.label("ほかにお願いしたいこと", comment: ""), context.request)])
    }

    func commonFields(plan: CareHandoffPlan) -> [(String, String)] {
        var fields: [(String, String)] = []
        func add(_ label: String, _ text: String) {
            if !Self.trimmed(text).isEmpty { fields.append((label, text)) }
        }
        // Mixed requests belong beside their own cat, never in one common
        // heading that could disclose an unselected cat's recipient.
        if !plan.cats.contains(where: { catIDs.contains($0.id) && $0.familyContext != nil }) {
            add(NekoOutput.label("お願いする相手", comment: ""), plan.recipient)
            add(NekoOutput.label("お願いする期間", comment: ""), plan.period)
            add(NekoOutput.label("ほかにお願いしたいこと", comment: ""), plan.request)
        }
        // Round 2: the house, once on page 1, only what is written.
        fields += Self.houseFields(plan: plan)
        if contacts {
            add(NekoOutput.label("飼い主の連絡先", comment: ""), plan.contact)
            add(NekoOutput.label("つながらないときの連絡先", comment: ""), plan.backupContact)
            add(NekoOutput.label("かかりつけの動物病院", comment: ""), plan.veterinarian)
        }
        return fields
    }

    /// Round 2 (11/8): 「家の中のこと」 as handed over, once for every cat.
    static func houseFields(plan: CareHandoffPlan) -> [(String, String)] {
        written([(NekoOutput.label("フードと砂の置き場所", comment: ""), trimmed(plan.houseFoodPlace)),
                 (NekoOutput.label("キャリーの場所", comment: ""), trimmed(plan.houseCarrierPlace)),
                 (NekoOutput.label("隠れる場所", comment: ""), trimmed(plan.houseHidingPlace)),
                 (NekoOutput.label("家の中のこと", comment: ""), trimmed(plan.houseOther))])
    }

    /// The closing lines of the handed memo when something was left out; the
    /// same words in the PDF, the image and the text.
    static func closingNotes(health: Bool, contacts: Bool) -> [String] {
        var notes: [String] = []
        if !health { notes.append(NekoOutput.label("薬・持病・アレルギーは載せていません。飼い主に聞いてください。", comment: "")) }
        if !contacts { notes.append(NekoOutput.label("連絡先は、このメモには載せていません。", comment: "")) }
        return notes
    }

    /// Round 2 (11/8): 「文字で送る」. The handed memo as plain text, sent with
    /// the PDF or image so it can be pasted into LINE: the common rows once,
    /// then each cat's rows under its name.
    static func plainText(heading: String, common: [(String, String)],
                          cats: [(name: String, fields: [(String, String)])], notes: [String]) -> String {
        func lines(_ fields: [(String, String)]) -> [String] {
            written(fields).map { field -> String in
                let value = trimmed(field.1)
                if ReportUnits.english {
                    let label = NekoOutput.label(field.0, comment: "")
                    return label + (value.contains("\n") ? ":\n" : ": ") + value
                }
                return value.contains("\n") ? "\(field.0)：\n\(value)" : "\(field.0)：\(value)"
            }
        }
        var blocks = [NekoOutput.label(heading, comment: "")]
        let commonLines = lines(common)
        if !commonLines.isEmpty { blocks.append(commonLines.joined(separator: "\n")) }
        for cat in cats { blocks.append(([ReportUnits.english ? cat.name : "【\(cat.name)】"] + lines(cat.fields)).joined(separator: "\n")) }
        if !notes.isEmpty { blocks.append(notes.joined(separator: "\n")) }
        return blocks.joined(separator: "\n\n")
    }

    /// The first rows of a cat: this time's notes, written in the tool.
    private func notes(cat: CareCat) -> [(String, String)] {
        var fields: [(String, String)] = []
        if !Self.trimmed(cat.important).isEmpty { fields.append((NekoOutput.label("まず伝えたいこと", comment: ""), cat.important)) }
        if let callWhen = cat.callWhen, !callWhen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields.append((NekoOutput.label("こんなときは連絡を", comment: ""), callWhen))
        }
        return fields
    }

    func fields(cat: CareCat) -> [(String, String)] {
        var fields = notes(cat: cat)
        if let food = cat.usualFood, !food.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields.append((NekoOutput.label("いつものごはん", comment: ""), food))
        }
        for (index, meal) in cat.meals.enumerated() {
            // Only what was written; an empty meal is not printed.
            let parts = [("時間", meal.time), ("フード", meal.food), (NekoOutput.label("量", comment: ""), meal.amount)]
                .filter { !Self.trimmed($0.1).isEmpty }
            if parts.isEmpty { continue }
            fields.append((String(format: NekoOutput.label("ごはん %@", comment: ""), "\(index + 1)"), parts.map { String(format: NekoOutput.label("%@：%@", comment: ""), NekoOutput.label($0.0, comment: ""), $0.1) }.joined(separator: "\n")))
        }
        fields += [(NekoOutput.label("水", comment: ""), cat.water), (NekoOutput.label("トイレ", comment: ""), cat.toilet), (NekoOutput.label("接し方・苦手なこと", comment: ""), cat.handling)]
        if health && cat.healthStatus != .unknown { fields.append((NekoOutput.label("薬・アレルギー", comment: ""), cat.healthText)) }
        return Self.written(fields)
    }

    /// The handed-over copy for one cat: this time's notes from the tool, then
    /// everyday care (and health, when chosen) from 「この子のこと」, and the
    /// cat's vet with the contacts.
    func fields(cat: CareCat, everyday: [(String, String)], health healthLines: [(String, String)],
                vet: [(String, String)] = []) -> [(String, String)] {
        var fields = notes(cat: cat)
        fields += everyday
        if health { fields += healthLines }
        if contacts { fields += vet }
        return Self.written(fields)
    }

    /// Contacts from 「この子のこと」's household; the tool's older entry only
    /// where that is still empty.
    func commonFields(plan: CareHandoffPlan, household: CatCareHousehold?) -> [(String, String)] {
        var withoutContacts = self
        withoutContacts.contacts = false
        var fields = withoutContacts.commonFields(plan: plan)
        guard contacts else { return fields }
        fields += Self.contactFields(plan: plan, household: household)
        return fields
    }

    /// The household contacts as handed over, once for every cat. 11/8: shown
    /// read-only where the memo is made; written only in 「この子のこと」.
    static func contactFields(plan: CareHandoffPlan, household: CatCareHousehold?) -> [(String, String)] {
        func pick(_ value: String?, _ legacy: String) -> String {
            let text = trimmed(value)
            return text.isEmpty ? trimmed(legacy) : text
        }
        return written([
            (NekoOutput.label("飼い主の連絡先", comment: ""), pick(household?.ownerContact?.value, plan.contact)),
            (NekoOutput.label("つながらないときの連絡先", comment: ""), pick(household?.backupContact?.value, plan.backupContact)),
        ])
    }

    /// 11/8: the cat's own vet first, then the household's, as 「病院で見せる」
    /// does; with the vet's note. The tool's older entry only when neither is set.
    static func vetFields(plan: CareHandoffPlan, household: CatCareHousehold?,
                          record: CatCareRecord?) -> [(String, String)] {
        let vet = record?.vetOverride?.value ?? household?.vet?.value
        var lines: [String] = []
        if let vet {
            if vet.vetStatus == CatCareVetStatus.none {
                lines.append(NekoOutput.label("まだない", comment: ""))
            } else {
                let head = [vet.name, vet.phone].map { trimmed($0) }.filter { !$0.isEmpty }.joined(separator: " ")
                if !head.isEmpty { lines.append(head) }
            }
            if !trimmed(vet.note).isEmpty { lines.append(trimmed(vet.note)) }
        }
        let text = lines.isEmpty ? trimmed(plan.veterinarian) : lines.joined(separator: "\n")
        return text.isEmpty ? [] : [(NekoOutput.label("かかりつけの動物病院", comment: ""), text)]
    }
}

/// Round 2 (11/8): 「日ごとのチェック表」 on the last page of the PDF. One row
/// a day when the period is a date range; else 7 blank rows to write the
/// date in. 「薬」 only when a chosen cat takes medicine and health is shown.
struct CareCheckTable: Equatable {
    let rowsByCat: [[String]]
    let columns: [String]
    let catNames: [String]

    static let blankRows = 7
    static let longestPeriod = 31

    init(stays: [(name: String, period: String)], medicine: Bool, now: Date = Date(),
         calendar: Calendar = CareCheckTable.calendar) {
        rowsByCat = stays.map { stay in
            Self.days(period: stay.period, now: now, calendar: calendar)
                ?? Array(repeating: "", count: Self.blankRows)
        }
        columns = Self.columns(medicine: medicine)
        catNames = stays.map { $0.name }
    }

    /// Always the Western calendar: 「11/3（月）」 even on an iPhone set to 和暦.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func columns(medicine: Bool) -> [String] {
        medicine ? [NekoOutput.label("ごはん", comment: ""), "薬", "トイレ", "様子"] : [NekoOutput.label("ごはん", comment: ""), "トイレ", "様子"]
    }

    /// A medicine written in 「この子のこと」: the same ones the memo prints
    /// under 「飲んでいる薬」.
    static func hasMedicine(_ record: CatCareRecord?) -> Bool {
        (record?.activeMedications ?? []).contains { medicine in
            [medicine.name, medicine.dose, medicine.schedule, medicine.note]
                .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    /// 「11/3（月）」 for each day from the first date in the period to the
    /// second, or nil when the period is not such a range (one date, no
    /// date, or longer than a month). A year left out is this year's; a date
    /// half a year back is next year's. The end may leave out the month, or be
    /// said as nights or days: 「11/3から2泊3日」, 「11/3から3日間」 (11/21).
    static func days(period: String, now: Date, calendar: Calendar) -> [String]? {
        guard let stay = range(period: period, now: now, calendar: calendar),
              let count = calendar.dateComponents([.day], from: stay.start, to: stay.end).day,
              (0..<longestPeriod).contains(count) else { return nil }
        let weekdays = ["日", "月", "火", "水", "木", "金", "土"]
        return (0...count).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: stay.start) else { return nil }
            if ReportUnits.english { return day.formatted(.dateTime.locale(Locale(identifier: "en_US")).month(.twoDigits).day(.twoDigits).weekday(.abbreviated)) }
            return "\(calendar.component(.month, from: day))/\(calendar.component(.day, from: day))"
                + "（\(weekdays[calendar.component(.weekday, from: day) - 1])）"
        }
    }

    /// The first and the last day of the stay the period names (the start of
    /// each day), or nil when the end is unclear. Only the printable table has a size limit.
    static func range(period: String, now: Date, calendar: Calendar) -> (start: Date, end: Date)? {
        var text = String(String.UnicodeScalarView(period.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.value {
            case 0xFF10...0xFF19: return Unicode.Scalar(scalar.value - 0xFF10 + 0x30) ?? scalar
            case 0xFF0F: return "/"
            case 0xFF0E: return "."
            default: return scalar
            }
        }))
        // Bring US-style dates into the same parser as existing saved periods.
        let months = ["January", "February", "March", "April", "May", "June",
                      "July", "August", "September", "October", "November", "December"]
        for (index, month) in months.enumerated() where text.localizedCaseInsensitiveContains(String(month.prefix(3))) {
            let pattern = #"(?i)\b(?:"# + month + "|" + String(month.prefix(3)) + #"\.?)\s+(\d{1,2})\b"#
            text = text.replacingOccurrences(of: pattern, with: "\(index + 1)/$1", options: .regularExpression)
        }
        // Resolve the shared month (and optional trailing year) before
        // looking for two full dates. Never take the hour in "to 5:30".
        text = text.replacingOccurrences(
            of: #"(?i)\b(\d{1,2}/\d{1,2})\s*(?:[-–—]|to\b|through\b)\s*(\d{1,2}),\s*(\d{4})\b"#,
            with: "$3/$1–$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\b(\d{1,2})/(\d{1,2})(?:/|,\s*)(\d{4})\b"#,
                                         with: "$3/$1/$2", options: .regularExpression)
        guard let full = try? NSRegularExpression(pattern: #"(?:(\d{4})\s*[年/.\-]\s*)?(\d{1,2})\s*([月/.\-])\s*(\d{1,2})"#),
              // 「3日」 as the last day, never the 「3日」 of 「2泊3日」 or 「3日間」.
              let lastDay = try? NSRegularExpression(pattern: #"(?i)^\s*(?:[-–—]|to\b|through\b)\s*(\d{1,2})\s*$"#),
              let duration = try? NSRegularExpression(pattern: #"(?i)^\s*(?:for\s+)?(\d{1,2})\s+(night|day)s?\s*$"#),
              let dayOnly = try? NSRegularExpression(pattern: #"(?<![泊\d.])(\d{1,2})\s*日(?!間)"#),
              let nights = try? NSRegularExpression(pattern: #"(?<![\d.])(\d{1,2})\s*泊"#),
              let dayCount = try? NSRegularExpression(pattern: #"(?<![\d.])(\d{1,2})\s*日間"#) else { return nil }
        let whole = text as NSString
        func number(_ match: NSTextCheckingResult, _ group: Int) -> Int? {
            let range = match.range(at: group)
            return range.location == NSNotFound ? nil : Int(whole.substring(with: range))
        }
        /// 11/21: 「1.5」 is a number, not January 5: a month and day joined by
        /// 「.」 (no year) count only when they stand alone, as in 「11.3〜11.5」.
        func isDate(_ match: NSTextCheckingResult) -> Bool {
            guard match.range(at: 1).location == NSNotFound, whole.substring(with: match.range(at: 3)) == "." else { return true }
            let before = match.range.location > 0 ? whole.substring(with: NSRange(location: match.range.location - 1, length: 1)) : ""
            if before.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789.")) != nil { return false }
            let after = whole.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces)
            return after.isEmpty || ["〜", "～", "~", "-", "ー", "–", "—", "(", "（", "、", ",", "・", "/", "から", "まで", "\n"]
                .contains { after.hasPrefix($0) }
        }
        func firstDate(in range: NSRange) -> NSTextCheckingResult? {
            full.matches(in: text, range: range).first(where: isDate)
        }
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day),
                  let value = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.month, from: value) == month, calendar.component(.day, from: value) == day
            else { return nil }
            return value
        }
        guard let first = firstDate(in: NSRange(location: 0, length: whole.length)),
              let startMonth = number(first, 2), let startDay = number(first, 4) else { return nil }
        let today = calendar.startOfDay(for: now)
        var startYear = number(first, 1) ?? calendar.component(.year, from: today)
        guard var start = date(startYear, startMonth, startDay) else { return nil }
        if number(first, 1) == nil, let back = calendar.date(byAdding: .day, value: -183, to: today), start < back {
            startYear += 1
            guard let next = date(startYear, startMonth, startDay) else { return nil }
            start = next
        }
        let rest = NSRange(location: NSMaxRange(first.range), length: whole.length - NSMaxRange(first.range))
        let tail = whole.substring(with: rest)
        let entireTail = NSRange(location: 0, length: rest.length)
        var end: Date?
        if let second = firstDate(in: rest), let month = number(second, 2), let day = number(second, 4) {
            let year = number(second, 1) ?? startYear
            end = date(year, month, day)
            if number(second, 1) == nil, let value = end, value < start { end = date(year + 1, month, day) }
        } else if let match = lastDay.firstMatch(in: tail, range: entireTail),
                  let day = Int((tail as NSString).substring(with: match.range(at: 1))), day >= startDay {
            end = date(startYear, startMonth, day)
        } else if let match = duration.firstMatch(in: tail, range: entireTail),
                  let count = Int((tail as NSString).substring(with: match.range(at: 1))), count > 0 {
            let nights = (tail as NSString).substring(with: match.range(at: 2)).lowercased() == "night"
            end = calendar.date(byAdding: .day, value: nights ? count : count - 1, to: start)
        } else if let second = dayOnly.firstMatch(in: text, range: rest), let day = number(second, 1) {
            end = date(startYear, startMonth, day)
            if end.map({ $0 < start }) ?? true, let nextMonth = calendar.date(byAdding: .month, value: 1, to: start) {
                end = date(calendar.component(.year, from: nextMonth), calendar.component(.month, from: nextMonth), day)
            }
        } else if let second = nights.firstMatch(in: text, range: rest), let count = number(second, 1), count > 0 {
            // 「2泊」: the day after the second night.
            end = calendar.date(byAdding: .day, value: count, to: start)
        } else if let second = dayCount.firstMatch(in: text, range: rest), let count = number(second, 1), count > 0 {
            // 「3日間」: the first day is one of them.
            end = calendar.date(byAdding: .day, value: count - 1, to: start)
        }
        guard let end, end >= start else { return nil }
        return (start, end)
    }
}
