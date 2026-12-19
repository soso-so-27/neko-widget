import Foundation

// 「この子のこと」: one place for each cat's information that every tool reads.
// Stored on this iPhone only. The shape is ready for family sharing later
// (encrypted to a family window's members, never readable by the developer):
// single values carry who/when edited them, and growing lists (weights,
// medications, vaccinations, meals) only ever add records or mark them
// deleted, so two iPhones editing at once never lose each other's changes.
// Foundation only, so the merge and validation rules run in CI on macOS.

// MARK: - Values

/// A calendar day without a time zone, so a birthday never shifts by a day.
struct CatCareDay: Codable, Equatable, Comparable, Hashable, Sendable {
    var year: Int
    var month: Int
    var day: Int

    init?(year: Int, month: Int, day: Int) {
        guard (1900...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        guard let date = Calendar(identifier: .gregorian).date(from: components),
              Calendar(identifier: .gregorian).component(.day, from: date) == day
        else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    /// Always 西暦, in `calendar`'s time zone: a 和暦 calendar still gives 2026.
    init?(date: Date, calendar: Calendar = .nekoGregorian) {
        let values = Calendar.nekoGregorian(in: calendar).dateComponents([.year, .month, .day], from: date)
        guard let year = values.year, let month = values.month, let day = values.day else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// The start of this day on the iPhone (西暦), for a DatePicker.
    func date(calendar: Calendar = .nekoGregorian) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// "2026-10-20" (the photo memo's weight date format).
    init?(isoDay: String) {
        let parts = isoDay.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// A value plus who and when last edited it. The newer edit wins a merge;
/// the same instant is broken by `editedBy`, so both iPhones agree.
struct CatCareAdoptionDay: Codable, Equatable, Sendable {
    var day: CatCareDay
    var isApproximate: Bool
}

struct CatCareStamped<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var value: Value
    var editedAt: Date
    var editedBy: String

    func merged(with other: Self) -> Self {
        if other.editedAt != editedAt { return other.editedAt > editedAt ? other : self }
        return other.editedBy > editedBy ? other : self
    }
}

enum CatCareTriState: String, Codable, Equatable, Sendable { case unknown, yes, no }
enum CatCareSex: String, Codable, Equatable, Sendable { case unknown, male, female }

/// Presentation/editing state derived from the existing string. Do not add a
/// second persisted flag: an older app can edit the string without updating it.
enum CatCareConditionsStatus: String, CaseIterable, Sendable {
    case unknown, none, recorded

    /// An ordinary, readable value for old apps and the existing family field.
    static let noneText = "なし"

    static func reading(_ text: String?) -> Self {
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .unknown }
        return text == noneText ? .none : .recorded
    }
}

struct CatCareAllergy: Codable, Equatable, Sendable {
    enum Status: String, Codable, Equatable, Sendable { case unknown, none, recorded }
    var status: Status = .unknown
    var text: String = ""
}

struct CatCareVet: Codable, Equatable, Sendable {
    var name: String = ""
    var phone: String = ""
    var note: String = ""
    var isEmpty: Bool { [name, phone, note].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    var vetStatus: CatCareVetStatus {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let phone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == CatCareConditionsStatus.noneText && phone.isEmpty { return .none }
        return name.isEmpty && phone.isEmpty ? .unknown : .recorded
    }

    static func answer(status: CatCareVetStatus, name: String, phone: String, note: String) -> Self? {
        func clean(_ value: String) -> String {
            CatCareLimits.clippedText(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        switch status {
        case .unknown: return .init(note: clean(note))
        case .none: return .init(name: CatCareConditionsStatus.noneText, note: clean(note))
        case .recorded:
            let name = clean(name)
            guard !name.isEmpty, name != CatCareConditionsStatus.noneText else { return nil }
            return .init(name: name, phone: clean(phone), note: clean(note))
        }
    }
}

/// An answer about an empty history is not a vaccination with an invented date.
/// Old CatCare readers ignore this optional metadata; actual entries always win.
enum CatCareAbsenceAnswer: String, Codable, Equatable, Sendable { case unknown, none }
struct CatCareVaccinationAnswer: Codable, Equatable, Sendable {
    var status: CatCareAbsenceAnswer
    /// Binds an answer to the retained history, including tombstones. An old
    /// app adding/deleting a new ID invalidates it even within the same second.
    var observedVaccinationIDs: [UUID]
}
enum CatCareVaccinationStatus: String, CaseIterable, Sendable {
    case unknown, none, recorded
    static let noneText = "受けていない"
}
enum CatCareMicrochipStatus: String, CaseIterable, Sendable { case unknown, none, recorded }
struct CatCareMicrochipAnswer: Codable, Equatable, Sendable {
    var status: CatCareAbsenceAnswer
    var numberEdit: CatCareStamped<String>?
}
typealias CatCareVetStatus = CatCareConditionsStatus

struct CatCarePhotoRef: Codable, Equatable, Sendable {
    /// A copy inside the app's CatCare folder, so it survives Photos deletions.
    var fileName: String
    /// The Photos asset it came from, if any (to avoid copying twice).
    var sourceAssetID: String?
    /// How it was added: chosen from Photos, or taken in the app.
    var origin: Origin = .photos

    enum Origin: String, Codable, Equatable, Sendable { case photos, camera, importedFromTool }
}

// MARK: - Growing lists (add or mark deleted; never overwrite)

protocol CatCareListEntry: Codable, Equatable, Identifiable, Sendable where ID == UUID {
    var id: UUID { get }
    var editedAt: Date { get set }
    var editedBy: String { get set }
    var deletedAt: Date? { get set }
}

extension Array where Element: CatCareListEntry {
    /// Marks a record deleted instead of removing it, so a shared copy
    /// can never bring it back.
    mutating func markDeleted(_ id: UUID, at now: Date, by: String) {
        guard let index = firstIndex(where: { $0.id == id }) else { return }
        self[index].deletedAt = now
        self[index].editedAt = now
        self[index].editedBy = by
    }
}

struct CatCareWeight: CatCareListEntry {
    enum Source: Codable, Equatable, Sendable {
        case manual
        case photoMemo(noteID: String)
    }
    var id: UUID = UUID()
    var measuredOn: CatCareDay
    var grams: Int
    var source: Source = .manual
    var editedAt: Date
    var editedBy: String
    var deletedAt: Date? = nil
}

struct CatCareMedication: CatCareListEntry {
    var id: UUID = UUID()
    var name: String
    var dose: String = ""
    var schedule: String = ""
    var startedOn: CatCareDay? = nil
    var endedOn: CatCareDay? = nil
    var note: String = ""
    var editedAt: Date
    var editedBy: String
    var deletedAt: Date? = nil
}

struct CatCareVaccination: CatCareListEntry {
    var id: UUID = UUID()
    var kind: String
    var givenOn: CatCareDay
    var nextDueOn: CatCareDay? = nil
    var proof: CatCarePhotoRef? = nil
    var familyPhotoLink: String? = nil
    var editedAt: Date
    var editedBy: String
    var deletedAt: Date? = nil
}

/// The local row ID is enough to reconnect a photo after the same vaccination
/// returns. A proof never needs a fabricated vaccine name or date to be read.
struct CatCareDetachedVaccination: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var proof: CatCarePhotoRef?
    var familyPhotoLink: String?
    var kind: String?
    var givenOn: CatCareDay?
    var nextDueOn: CatCareDay?
    var editedAt: Date?
    var editedBy: String?
    var deletedAt: Date?
    var displayKey: String { id.uuidString + "/" + (familyPhotoLink ?? "") }
}

/// An edit of only one field of a received measurement has no complete
/// private measurement to display. Keep its written fields without filling
/// the other field from the shared value or inventing a measurement.
struct CatCarePartialWeight: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var measuredOn: CatCareDay?
    var grams: Int?
    var source: CatCareWeight.Source?
    var editedAt: Date?
    var editedBy: String?
    var deletedAt: Date?
}

struct CatCareMeal: CatCareListEntry {
    var id: UUID = UUID()
    var time: String = ""
    var food: String = ""
    var amount: String = ""
    var order: Int
    var editedAt: Date
    var editedBy: String
    var deletedAt: Date? = nil
}

// MARK: - Records

struct CatCareHousehold: Codable, Equatable, Sendable {
    var ownerContact: CatCareStamped<String>?
    var backupContact: CatCareStamped<String>?
    var vet: CatCareStamped<CatCareVet>?
    var meetingPlace: CatCareStamped<String>?

    var vetStatus: CatCareVetStatus { vet?.value.vetStatus ?? .unknown }

    @discardableResult
    mutating func setVet(status: CatCareVetStatus, name: String = "", phone: String = "", note: String = "",
                         editedAt: Date, editedBy: String) -> Bool {
        guard let value = CatCareVet.answer(status: status, name: name, phone: phone, note: note) else { return false }
        if vet?.value != value { vet = .init(value: value, editedAt: editedAt, editedBy: editedBy) }
        return true
    }
}

struct CatCareRecord: Codable, Equatable, Identifiable, Sendable {
    /// The household cat ID shared by every tool (`toolCatID`). Never a name.
    var catID: UUID
    /// The cat-recognition profile this cat is linked to, if any.
    var profileID: UUID?

    var name: CatCareStamped<String>?
    var sex: CatCareStamped<CatCareSex>?
    var neutered: CatCareStamped<CatCareTriState>?
    var birthday: CatCareStamped<CatCareDay?>?
    var adoptionDay: CatCareStamped<CatCareAdoptionDay?>?
    var coat: CatCareStamped<String>?
    var marks: CatCareStamped<String>?
    /// 15 digits or empty. Never put a negative answer in the number slot:
    /// older public-flyer readers treat every nonempty string as implanted.
    /// Shown in full on screen and on paper (owner decision 10/20).
    var microchip: CatCareStamped<String>?
    var microchipAnswer: CatCareStamped<CatCareMicrochipAnswer>?
    var indoorOnly: CatCareStamped<CatCareTriState>?

    var facePhoto: CatCareStamped<CatCarePhotoRef?>?
    var bodyPhoto: CatCareStamped<CatCarePhotoRef?>?

    var conditions: CatCareStamped<String>?
    var allergy: CatCareStamped<CatCareAllergy>?
    var weights: [CatCareWeight] = []
    var partialWeights: [CatCarePartialWeight]? = nil
    var medications: [CatCareMedication] = []
    var vaccinations: [CatCareVaccination] = []
    var detachedVaccinations: [CatCareDetachedVaccination]? = nil
    var vaccinationAnswer: CatCareStamped<CatCareVaccinationAnswer>?

    var meals: [CatCareMeal] = []
    var specialDiet: CatCareStamped<String>?
    var water: CatCareStamped<String>?
    var litter: CatCareStamped<String>?
    var temperament: CatCareStamped<String>?

    var vetOverride: CatCareStamped<CatCareVet?>?
    /// Reserved for family sharing; always empty in the first public version.
    var sharedWindowIDs: [String] = []
    var reviewedAt: Date?
    var deletedAt: Date?

    var id: UUID { catID }

    func vaccinationProof(_ id: UUID) -> CatCarePhotoRef? {
        let row = vaccinations.first(where: { $0.id == id })
        return detachedVaccinations?.first(where: { $0.id == id && ($0.familyPhotoLink == nil || $0.familyPhotoLink == row?.familyPhotoLink) })?.proof
            ?? row?.proof
    }

    var unmatchedVaccinationProofs: [CatCareDetachedVaccination] {
        let attached = Dictionary(grouping: activeVaccinations, by: \.id)
        return (detachedVaccinations ?? []).filter { item in
            item.proof != nil && !(attached[item.id] ?? []).contains { item.familyPhotoLink == nil || item.familyPhotoLink == $0.familyPhotoLink }
        }
    }

    mutating func replaceVaccinationProof(_ proof: CatCarePhotoRef?, for id: UUID) {
        let active = vaccinations.first { $0.id == id }
        if let index = detachedVaccinations?.firstIndex(where: {
            $0.id == id && ($0.familyPhotoLink == nil || $0.familyPhotoLink == active?.familyPhotoLink)
        }) {
            detachedVaccinations?[index].proof = proof
        }
        if let index = vaccinations.firstIndex(where: { $0.id == id }) { vaccinations[index].proof = proof }
    }

    mutating func removeUnmatchedVaccinationProof(_ photo: CatCareDetachedVaccination) {
        guard unmatchedVaccinationProofs.contains(photo),
              let index = detachedVaccinations?.firstIndex(of: photo) else { return }
        detachedVaccinations?[index].proof = nil
    }

    var conditionsStatus: CatCareConditionsStatus {
        CatCareConditionsStatus.reading(conditions?.value)
    }

    var microchipStatus: CatCareMicrochipStatus {
        let text = (microchip?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let digits = CatCareLimits.normalizedMicrochip(text), !digits.isEmpty { return .recorded }
        guard text.isEmpty, let answer = microchipAnswer,
              answer.value.status == .none, answer.value.numberEdit == microchip else { return .unknown }
        return .none
    }

    @discardableResult
    mutating func setMicrochip(status: CatCareMicrochipStatus, number: String = "",
                               editedAt: Date, editedBy: String) -> Bool {
        let value: String
        switch status {
        case .unknown: value = ""
        case .none: value = ""
        case .recorded:
            guard let digits = CatCareLimits.normalizedMicrochip(number), !digits.isEmpty else { return false }
            value = digits
        }
        if microchip?.value != value { microchip = .init(value: value, editedAt: editedAt, editedBy: editedBy) }
        let answer = CatCareMicrochipAnswer(status: status == .none ? .none : .unknown, numberEdit: microchip)
        if microchipAnswer?.value != answer {
            microchipAnswer = .init(value: answer, editedAt: editedAt, editedBy: editedBy)
        }
        return true
    }

    var vaccinationStatus: CatCareVaccinationStatus {
        if !activeVaccinations.isEmpty { return .recorded }
        guard let answer = vaccinationAnswer, answer.value.status == .none else { return .unknown }
        // An older app may add and later delete a vaccination without knowing
        // about the answer. Such edits must not resurrect an earlier "none".
        let fresh = answer.value.observedVaccinationIDs == vaccinations.map(\.id).sorted { $0.uuidString < $1.uuidString }
        return fresh ? .none : .unknown
    }

    @discardableResult
    mutating func setVaccinationStatus(_ status: CatCareVaccinationStatus,
                                       editedAt: Date, editedBy: String) -> Bool {
        if status == .recorded { return !activeVaccinations.isEmpty }
        guard activeVaccinations.isEmpty else { return false }
        if status == .none && vaccinationStatus == .none { return true }
        let value = CatCareVaccinationAnswer(status: status == .none ? .none : .unknown,
            observedVaccinationIDs: vaccinations.map(\.id).sorted { $0.uuidString < $1.uuidString })
        if vaccinationAnswer?.value != value || status == .none {
            vaccinationAnswer = .init(value: value, editedAt: editedAt, editedBy: editedBy)
        }
        return true
    }

    func vetStatus(household: CatCareHousehold) -> CatCareVetStatus {
        (vetOverride?.value ?? household.vet?.value)?.vetStatus ?? .unknown
    }

    @discardableResult
    mutating func setVetOverride(status: CatCareVetStatus, name: String = "", phone: String = "", note: String = "",
                                 editedAt: Date, editedBy: String) -> Bool {
        guard let value = CatCareVet.answer(status: status, name: name, phone: phone, note: note) else { return false }
        if vetOverride?.value != value { vetOverride = .init(value: value, editedAt: editedAt, editedBy: editedBy) }
        return true
    }

    /// Preserve the v1 string wire format, its author/time, and one merge unit.
    /// An empty description cannot claim a recorded condition; callers retain
    /// their draft and ask for details. A literal "なし" uses the none choice.
    @discardableResult
    mutating func setConditions(status: CatCareConditionsStatus, text: String = "",
                                editedAt: Date, editedBy: String) -> Bool {
        let value: String
        switch status {
        case .unknown: value = ""
        case .none: value = CatCareConditionsStatus.noneText
        case .recorded:
            let details = CatCareLimits.clippedText(text.trimmingCharacters(in: .whitespacesAndNewlines))
            guard CatCareConditionsStatus.reading(details) == .recorded else { return false }
            value = details
        }
        if conditions?.value != value {
            conditions = .init(value: value, editedAt: editedAt, editedBy: editedBy)
        }
        return true
    }

    init(catID: UUID, profileID: UUID? = nil) {
        self.catID = catID
        self.profileID = profileID
    }

    /// Records not marked deleted, newest day first.
    var activeWeights: [CatCareWeight] {
        weights.filter { $0.deletedAt == nil }.sorted { $0.measuredOn > $1.measuredOn }
    }
    var activeMedications: [CatCareMedication] { medications.filter { $0.deletedAt == nil } }
    var activeVaccinations: [CatCareVaccination] {
        vaccinations.filter { $0.deletedAt == nil }.sorted { $0.givenOn > $1.givenOn }
    }
    var activeMeals: [CatCareMeal] { meals.filter { $0.deletedAt == nil }.sorted { $0.order < $1.order } }
}

struct CatCareState: Codable, Equatable, Sendable {
    mutating func reconnectVaccinationProofs() {
        let matches = cats.enumerated().flatMap { i, cat in
            cat.activeVaccinations.compactMap { row in row.familyPhotoLink.map { (key: $0, index: i, id: row.id) } }
        }
        let groups = Dictionary(grouping: matches, by: \.key)
        let detached = cats.enumerated().flatMap { i, cat in (cat.detachedVaccinations ?? []).map { (index: i, item: $0) } }
        for (index, original) in detached {
            guard let key = original.familyPhotoLink, let matched = groups[key], matched.count == 1,
                  let match = matched.first, match.index != index || match.id != original.id,
                  cats[match.index].vaccinationProof(match.id) == nil,
                  !(cats[match.index].detachedVaccinations ?? []).contains(where: { $0.id == match.id }) else { continue }
            var moved = original; moved.id = match.id
            cats[index].detachedVaccinations?.removeAll { $0 == original }
            cats[match.index].detachedVaccinations = (cats[match.index].detachedVaccinations ?? []) + [moved]
        }
    }
    static let currentSchemaVersion = 1

    var schemaVersion = Self.currentSchemaVersion
    /// Advanced once per successful save (compare-and-swap in the store).
    var mutationRevision = 0
    /// Opaque ID of this iPhone, made on first use. No name or Apple ID.
    var deviceID: String
    var household = CatCareHousehold()
    var cats: [CatCareRecord] = []
    var createdAt: Date
    var updatedAt: Date

    init(deviceID: String = UUID().uuidString.lowercased(), now: Date = Date()) {
        self.deviceID = deviceID
        self.createdAt = now
        self.updatedAt = now
    }

    func record(catID: UUID) -> CatCareRecord? {
        cats.first { $0.catID == catID && $0.deletedAt == nil }
    }

    /// 11/21: every lookup of a cat's record agrees: the live one only. A
    /// deleted record is never shown or written into.
    func liveIndex(catID: UUID) -> Int? {
        cats.firstIndex { $0.catID == catID && $0.deletedAt == nil }
    }

    func liveIndex(profileID: UUID) -> Int? {
        cats.firstIndex { $0.profileID == profileID && $0.deletedAt == nil }
    }

    func record(profileID: UUID) -> CatCareRecord? {
        liveIndex(profileID: profileID).map { cats[$0] }
    }

    /// 11/21: the one way a cat's record is made for a page the owner
    /// opened. A deleted record with the same ID starts again empty in its
    /// place (two records with one ID made every 保存 fail); what it held
    /// was deleted and stays so. A live one is returned as it is.
    @discardableResult
    mutating func liveRecordIndex(catID: UUID, profileID: UUID?) -> Int {
        if let live = liveIndex(catID: catID) { return live }
        let fresh = CatCareRecord(catID: catID, profileID: profileID)
        if let deleted = cats.firstIndex(where: { $0.catID == catID }) {
            cats[deleted] = fresh
            cats.removeAll { $0.catID == catID && $0.deletedAt != nil }
            return cats.firstIndex { $0.catID == catID }!
        }
        cats.append(fresh)
        return cats.count - 1
    }
}

// MARK: - Limits

enum CatCareLimits {
    static let textCharacters = 500
    /// 11/14: one rule for a cat's name, the same as CatNameText (20; an
    /// emoji is one). Names written before may be longer and are kept up to
    /// `storedNameCharacters` when copied in from a tool.
    static let nameCharacters = 20
    static let storedNameCharacters = 80
    /// 11/14: a telephone number: digits, spaces, ＋, －, ( and ), at most 20.
    /// A value saved before is kept as it is.
    static let phoneCharacters = 20

    static func isPhoneCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x30...0x39, 0xFF10...0xFF19: return true // 0-9, ０-９
        case 0x20, 0x3000, 0x2B, 0xFF0B, 0x2D, 0xFF0D, 0x2212, 0x30FC, 0x28, 0x29, 0xFF08, 0xFF09: return true
        default: return false
        }
    }
    static let maximumWeights = 500
    static let maximumMedications = 100
    static let maximumVaccinations = 100
    static let maximumMeals = 8
    static let gramsRange = 1...30_000

    static func clippedText(_ value: String, limit: Int = textCharacters) -> String {
        String(value.prefix(limit))
    }

    /// Digits only, exactly 15, or empty. Spaces and hyphens are removed.
    static func normalizedMicrochip(_ value: String) -> String? {
        // 11/21: ０–９ (pasted from a vet's paper) count as digits, as in
        // the weight and the telephone number.
        let half = value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value
        let digits = half.filter { !$0.isWhitespace && !["-", "ー", "ｰ"].contains($0) }
        if digits.isEmpty { return "" }
        guard digits.count == 15, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return digits
    }

    static func isValidWeight(grams: Int, on day: CatCareDay, today: CatCareDay) -> Bool {
        gramsRange.contains(grams) && day <= today
    }
}

// MARK: - Merging two copies of the same household (family sharing later)

enum CatCareMerge {
    static func merge(_ local: CatCareState, _ remote: CatCareState) -> CatCareState {
        var result = local
        result.household = merge(local.household, remote.household)
        var byID = Dictionary(uniqueKeysWithValues: local.cats.map { ($0.catID, $0) })
        for cat in remote.cats {
            byID[cat.catID] = byID[cat.catID].map { merge($0, cat) } ?? cat
        }
        result.cats = local.cats.map { byID[$0.catID]! }
            + remote.cats.filter { cat in !local.cats.contains { $0.catID == cat.catID } }
        return result
    }

    static func merge(_ a: CatCareHousehold, _ b: CatCareHousehold) -> CatCareHousehold {
        CatCareHousehold(
            ownerContact: pick(a.ownerContact, b.ownerContact),
            backupContact: pick(a.backupContact, b.backupContact),
            vet: pick(a.vet, b.vet),
            meetingPlace: pick(a.meetingPlace, b.meetingPlace)
        )
    }

    static func merge(_ a: CatCareRecord, _ b: CatCareRecord) -> CatCareRecord {
        precondition(a.catID == b.catID)
        var r = a
        r.profileID = a.profileID ?? b.profileID
        r.name = pick(a.name, b.name)
        r.sex = pick(a.sex, b.sex)
        r.neutered = pick(a.neutered, b.neutered)
        r.birthday = pick(a.birthday, b.birthday)
        r.adoptionDay = pick(a.adoptionDay, b.adoptionDay)
        r.coat = pick(a.coat, b.coat)
        r.marks = pick(a.marks, b.marks)
        r.microchip = pick(a.microchip, b.microchip)
        if let x = a.microchipAnswer, let y = b.microchipAnswer,
           x.editedAt == y.editedAt, x.value != y.value {
            var conservative = x.editedBy >= y.editedBy ? x : y
            conservative.value = .init(status: .unknown, numberEdit: nil)
            r.microchipAnswer = conservative
        } else { r.microchipAnswer = pick(a.microchipAnswer, b.microchipAnswer) }
        r.indoorOnly = pick(a.indoorOnly, b.indoorOnly)
        r.facePhoto = pick(a.facePhoto, b.facePhoto)
        r.bodyPhoto = pick(a.bodyPhoto, b.bodyPhoto)
        r.conditions = pick(a.conditions, b.conditions)
        r.allergy = pick(a.allergy, b.allergy)
        r.weights = union(a.weights, b.weights)
        r.medications = union(a.medications, b.medications)
        r.vaccinations = union(a.vaccinations, b.vaccinations)
        // Projection can invalidate a negative answer when it observes a newer
        // clinical edit. At an identical timestamp, unknown is the conservative
        // deterministic winner, independent of merge direction or author order.
        if let x = a.vaccinationAnswer, let y = b.vaccinationAnswer,
           x.editedAt == y.editedAt, x.value != y.value {
            var conservative = x.editedBy >= y.editedBy ? x : y
            conservative.value = .init(status: .unknown, observedVaccinationIDs: [])
            r.vaccinationAnswer = conservative
        } else {
            r.vaccinationAnswer = pick(a.vaccinationAnswer, b.vaccinationAnswer)
        }
        r.meals = union(a.meals, b.meals)
        r.specialDiet = pick(a.specialDiet, b.specialDiet)
        r.water = pick(a.water, b.water)
        r.litter = pick(a.litter, b.litter)
        r.temperament = pick(a.temperament, b.temperament)
        r.vetOverride = pick(a.vetOverride, b.vetOverride)
        r.sharedWindowIDs = Array(Set(a.sharedWindowIDs).union(b.sharedWindowIDs)).sorted()
        r.reviewedAt = [a.reviewedAt, b.reviewedAt].compactMap { $0 }.max()
        r.deletedAt = [a.deletedAt, b.deletedAt].compactMap { $0 }.max()
        return r
    }

    static func pick<V>(_ a: CatCareStamped<V>?, _ b: CatCareStamped<V>?) -> CatCareStamped<V>? {
        switch (a, b) {
        case let (a?, b?): a.merged(with: b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
    }

    /// Every record from both sides by ID. For the same ID, a deletion wins;
    /// otherwise the newer edit wins (same instant: higher `editedBy`).
    static func union<E: CatCareListEntry>(_ a: [E], _ b: [E]) -> [E] {
        var byID: [UUID: E] = [:]
        var order: [UUID] = []
        for entry in a + b {
            guard let existing = byID[entry.id] else {
                byID[entry.id] = entry; order.append(entry.id); continue
            }
            byID[entry.id] = preferred(existing, entry)
        }
        return order.compactMap { byID[$0] }
    }

    private static func preferred<E: CatCareListEntry>(_ x: E, _ y: E) -> E {
        switch (x.deletedAt, y.deletedAt) {
        case (nil, _?): return y
        case (_?, nil): return x
        default:
            if x.editedAt != y.editedAt { return y.editedAt > x.editedAt ? y : x }
            return y.editedBy > x.editedBy ? y : x
        }
    }
}

// MARK: - Filling empty fields from existing tool records

/// What a tool already knows about one cat. The store builds these from the
/// tool records; the rules here only fill fields that are still empty and
/// never overwrite anything the owner typed in 「この子のこと」.
struct CatCareImportSource: Equatable, Sendable {
    var tool: String                 // "CareHandoff", "Evacuation", "Preparedness", "PhotoMemo"
    var catID: UUID
    var profileID: UUID?
    var name: String?
    var marks: String?
    var conditions: String?
    var allergy: CatCareAllergy?
    var water: String?
    var litter: String?
    var temperament: String?
    var meals: [(time: String, food: String, amount: String)] = []
    var weights: [(noteID: String, day: CatCareDay, grams: Int)] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tool == rhs.tool && lhs.catID == rhs.catID && lhs.profileID == rhs.profileID
            && lhs.name == rhs.name && lhs.marks == rhs.marks && lhs.conditions == rhs.conditions
            && lhs.allergy == rhs.allergy && lhs.water == rhs.water && lhs.litter == rhs.litter
            && lhs.temperament == rhs.temperament
            && lhs.meals.map { [$0.time, $0.food, $0.amount] } == rhs.meals.map { [$0.time, $0.food, $0.amount] }
            && lhs.weights.map { "\($0.noteID)|\($0.grams)" } == rhs.weights.map { "\($0.noteID)|\($0.grams)" }
    }
}

struct CatCareHouseholdImportSource: Equatable, Sendable {
    var tool: String
    var ownerContact: String?
    var backupContact: String?
    var vet: CatCareVet?
    var meetingPlace: String?
}

enum CatCareImport {
    /// Fills only empty fields; running it again changes nothing.
    static func apply(_ source: CatCareImportSource, to state: inout CatCareState, now: Date,
                      calendar: Calendar = .nekoGregorian) {
        let by = "import:" + source.tool
        let index: Int
        // 11/21: the live record first. A deleted one is never filled, and a
        // tool does not make a deleted cat again (only the owner's page can).
        if let found = state.liveIndex(catID: source.catID) {
            index = found
        } else if state.cats.contains(where: { $0.catID == source.catID }) {
            return
        } else if let profileID = source.profileID, let found = state.liveIndex(profileID: profileID) {
            // The same recognized cat seen by a tool without a shared cat ID.
            index = found
        } else if let profileID = source.profileID, state.cats.contains(where: { $0.profileID == profileID }) {
            return
        } else {
            state.cats.append(CatCareRecord(catID: source.catID, profileID: source.profileID))
            index = state.cats.count - 1
        }
        var r = state.cats[index]
        guard r.deletedAt == nil else { return }
        if r.profileID == nil { r.profileID = source.profileID }
        fill(&r.name, source.name, by: by, now: now, limit: CatCareLimits.storedNameCharacters)
        fill(&r.marks, source.marks, by: by, now: now)
        fill(&r.conditions, source.conditions, by: by, now: now)
        fill(&r.water, source.water, by: by, now: now)
        fill(&r.litter, source.litter, by: by, now: now)
        fill(&r.temperament, source.temperament, by: by, now: now)
        if r.allergy == nil, let allergy = source.allergy, allergy.status != .unknown {
            r.allergy = .init(value: .init(status: allergy.status,
                                           text: CatCareLimits.clippedText(allergy.text)),
                              editedAt: now, editedBy: by)
        }
        // Only into a cat that never had meals here: deleting them all is a choice.
        if r.meals.isEmpty {
            let meals = source.meals
                .filter { ![$0.time, $0.food, $0.amount].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
                .prefix(CatCareLimits.maximumMeals)
            for (order, meal) in meals.enumerated() {
                r.meals.append(.init(time: CatCareLimits.clippedText(meal.time),
                                     food: CatCareLimits.clippedText(meal.food),
                                     amount: CatCareLimits.clippedText(meal.amount),
                                     order: order, editedAt: now, editedBy: by))
            }
        }
        // One weight per photo memo, ever. 11/21: one taken away here by the
        // memo itself (the memo moved to another cat or lost its weight) may come
        // back when the memo does; one the owner deleted never does.
        let known = Set(r.weights.compactMap { entry -> String? in
            if entry.deletedAt != nil, entry.editedBy == by { return nil }
            if case let .photoMemo(noteID) = entry.source { return noteID }
            return nil
        })
        // 11/21: never a day after today; a memo corrected later corrects the
        // weight it brought, unless the weight was changed here.
        let today = CatCareDay(date: now, calendar: calendar)
        for weight in source.weights {
            let valid = CatCareLimits.gramsRange.contains(weight.grams) && today.map { weight.day <= $0 } ?? true
            if let i = r.weights.firstIndex(where: { entry in
                if case let .photoMemo(noteID) = entry.source { return noteID == weight.noteID && entry.deletedAt == nil }
                return false
            }) {
                guard r.weights[i].editedBy == by else { continue }
                // Moving west can put an unchanged measurement a day ahead of
                // the local clock. Keep its ID and wait for that day to arrive.
                guard CatCareLimits.gramsRange.contains(weight.grams) else { continue }
                if !valid {
                    guard r.weights[i].measuredOn != weight.day else { continue }
                    r.weights.markDeleted(r.weights[i].id, at: now, by: by)
                } else if r.weights[i].measuredOn != weight.day || r.weights[i].grams != weight.grams {
                    r.weights[i].measuredOn = weight.day
                    r.weights[i].grams = weight.grams
                    r.weights[i].editedAt = now
                }
                continue
            }
            guard !known.contains(weight.noteID), valid,
                  r.activeWeights.count < CatCareLimits.maximumWeights else { continue }
            r.weights.append(.init(measuredOn: weight.day, grams: weight.grams,
                                   source: .photoMemo(noteID: weight.noteID),
                                   editedAt: now, editedBy: by))
        }
        if r != state.cats[index] {
            state.cats[index] = r
            state.updatedAt = now
        }
    }

    static func apply(_ source: CatCareHouseholdImportSource, to state: inout CatCareState, now: Date) {
        let by = "import:" + source.tool
        var h = state.household
        fill(&h.ownerContact, source.ownerContact, by: by, now: now)
        fill(&h.backupContact, source.backupContact, by: by, now: now)
        fill(&h.meetingPlace, source.meetingPlace, by: by, now: now)
        if h.vet == nil, let vet = source.vet, !vet.isEmpty {
            h.vet = .init(value: vet, editedAt: now, editedBy: by)
        }
        if h != state.household {
            state.household = h
            state.updatedAt = now
        }
    }

    /// Only a field never set here. One the owner cleared stays cleared.
    private static func fill(_ field: inout CatCareStamped<String>?, _ value: String?,
                             by: String, now: Date, limit: Int = CatCareLimits.textCharacters) {
        guard field == nil,
              let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        field = .init(value: CatCareLimits.clippedText(value, limit: limit), editedAt: now, editedBy: by)
    }
}

// MARK: - Weights from photo memos

/// A weight the owner wrote in a photo memo. `catID` is the cat chosen in the
/// memo (a profile ID or a tool's shared cat ID); nil after a portable restore.
struct CatCareMemoWeight: Equatable, Sendable {
    var noteID: String
    var catID: UUID?
    var grams: Int
    /// "2026-10-20" when the owner gave the day.
    var measuredOn: String?
    /// When the photo was taken, else when the memo was written.
    var fallbackDate: Date?
}

enum CatCareMemoWeights {
    /// One source per cat that has memo weights. A memo without a chosen cat is
    /// skipped; a name never decides the cat. Deleted cats get nothing.
    static func sources(_ weights: [CatCareMemoWeight], cats: [CatCareRecord],
                        calendar: Calendar = .nekoGregorian) -> [CatCareImportSource] {
        cats.filter { $0.deletedAt == nil }.compactMap { cat in
            // A capture timestamp has no measurement time zone. Once assigned,
            // keep its civil day across travel. An explicit measurement wins.
            var existingDays: [String: CatCareDay] = [:]
            for entry in cat.weights where entry.deletedAt == nil {
                if case let .photoMemo(noteID) = entry.source { existingDays[noteID] = entry.measuredOn }
            }
            let mine = weights.compactMap { weight -> (noteID: String, day: CatCareDay, grams: Int)? in
                guard let id = weight.catID, id == cat.catID || id == cat.profileID else { return nil }
                guard let day = weight.measuredOn.flatMap(CatCareDay.init(isoDay:))
                    ?? existingDays[weight.noteID]
                    ?? weight.fallbackDate.flatMap({ CatCareDay(date: $0, calendar: calendar) }) else { return nil }
                return (weight.noteID, day, weight.grams)
            }
            guard !mine.isEmpty else { return nil }
            return CatCareImportSource(tool: "PhotoMemo", catID: cat.catID, profileID: cat.profileID, weights: mine)
        }
    }

    /// 11/21: a weight a memo brought that the memo no longer gives this cat:
    /// the memo's weight was cleared (`cleared`: memos read with no weight),
    /// or the memo now names another cat that has a record here. Only a
    /// weight not changed here; a memo not read, one with no cat chosen, or
    /// one naming an ID no live cat has (a deleted profile) takes nothing away.
    static func stale(_ weights: [CatCareMemoWeight], cleared: Set<String>,
                      cats: [CatCareRecord]) -> [(catID: UUID, weightID: UUID)] {
        let live = cats.filter { $0.deletedAt == nil }
        let named = Dictionary(weights.compactMap { weight in weight.catID.map { (weight.noteID, $0) } },
                               uniquingKeysWith: { first, _ in first })
        return live.flatMap { cat in
            cat.weights.compactMap { entry -> (catID: UUID, weightID: UUID)? in
                guard entry.deletedAt == nil, entry.editedBy == "import:PhotoMemo",
                      case let .photoMemo(noteID) = entry.source else { return nil }
                if cleared.contains(noteID) { return (cat.catID, entry.id) }
                guard let owner = named[noteID], owner != cat.catID, owner != cat.profileID else { return nil }
                let movedToAnother = live.contains { other in
                    other.catID != cat.catID && (other.catID == owner || other.profileID == owner)
                }
                return movedToAnother ? (cat.catID, entry.id) : nil
            }
        }
    }
}

// MARK: - 見分ける写真 (one place to choose them, 11/9)

/// The two photos that tell a cat apart: its face and its whole body.
enum CatCarePhotoRole: String, CaseIterable, Sendable { case face, body }

extension CatCareRecord {
    func identifyingPhoto(_ role: CatCarePhotoRole) -> CatCareStamped<CatCarePhotoRef?>? {
        role == .face ? facePhoto : bodyPhoto
    }

    mutating func setIdentifyingPhoto(_ role: CatCarePhotoRole, _ ref: CatCarePhotoRef?, editedAt: Date, editedBy: String) {
        let value = CatCareStamped<CatCarePhotoRef?>(value: ref, editedAt: editedAt, editedBy: editedBy)
        if role == .face { facePhoto = value } else { bodyPhoto = value }
    }
}

/// A photo one tool kept for a cat before 「この子のこと」 chose them (迷子・避難・
/// 預ける each had their own). `face` and `body` are that tool's own file names.
struct CatCareToolPhotos: Equatable, Sendable {
    var tool: String
    var catID: UUID?
    var profileID: UUID?
    var face: String?
    var body: String?
}

/// 見分ける写真 are chosen in 「この子のこと」 only; the tools show them. A
/// tool's older photo is taken in once, never deleted, and still read until
/// 「この子のこと」 has been set.
enum CatCareIdentifyingPhotos {
    /// When two tools have a photo, the first in this order is taken.
    static let adoptionOrder = ["LostCat", "Evacuation", "CareHandoff"]

    struct Adoption: Equatable, Sendable {
        var catID: UUID?
        var profileID: UUID?
        var role: CatCarePhotoRole
        var tool: String
        var file: String
    }

    enum Choice<Legacy: Equatable>: Equatable {
        case catCare(CatCarePhotoRef)
        case legacy(Legacy)
        case missing
    }

    /// What a tool shows: 「この子のこと」 once its photo has been set there (one
    /// taken off there stays off), else the tool's own older photo.
    static func choice<Legacy: Equatable>(_ field: CatCareStamped<CatCarePhotoRef?>?, legacy: Legacy?) -> Choice<Legacy> {
        if let field { return field.value.map { Choice<Legacy>.catCare($0) } ?? .missing }
        return legacy.map { Choice<Legacy>.legacy($0) } ?? .missing
    }

    /// The record a tool's cat belongs to: the shared tool ID first, then the profile.
    static func recordIndex(in state: CatCareState, catID: UUID?, profileID: UUID?,
                            includingDeleted: Bool = false) -> Int? {
        if let catID, let found = state.cats.firstIndex(where: {
            $0.catID == catID && (includingDeleted || $0.deletedAt == nil) }) {
            return found
        }
        if let profileID {
            return state.cats.firstIndex { $0.profileID == profileID && (includingDeleted || $0.deletedAt == nil) }
        }
        return nil
    }

    /// A cat whose 「この子のこと」 was deleted is not made again by a tool's photo.
    private static func isDeleted(in state: CatCareState, catID: UUID?, profileID: UUID?) -> Bool {
        recordIndex(in: state, catID: catID, profileID: profileID) == nil
            && recordIndex(in: state, catID: catID, profileID: profileID, includingDeleted: true) != nil
    }

    /// For each cat and role never set in 「この子のこと」, the photo to take in:
    /// the first tool in `adoptionOrder` that has one. A role set here, even
    /// taken off, is never filled again.
    static func adoptions(_ sources: [CatCareToolPhotos], state: CatCareState) -> [Adoption] {
        let ordered = sources.enumerated()
            .filter { $0.element.catID != nil || $0.element.profileID != nil }
            .sorted { a, b in
                let x = adoptionOrder.firstIndex(of: a.element.tool) ?? adoptionOrder.count
                let y = adoptionOrder.firstIndex(of: b.element.tool) ?? adoptionOrder.count
                return x != y ? x < y : a.offset < b.offset
            }
            .map(\.element)
        var taken = Set<String>()
        var result: [Adoption] = []
        for source in ordered where !isDeleted(in: state, catID: source.catID, profileID: source.profileID) {
            let index = recordIndex(in: state, catID: source.catID, profileID: source.profileID)
            // The same cat seen by two tools shares one key: its record, else its profile.
            let key = index.map { "record-\($0)" }
                ?? source.profileID.map { "profile-\($0.uuidString)" }
                ?? "tool-\(source.catID?.uuidString ?? "")"
            for role in CatCarePhotoRole.allCases {
                guard let file = role == .face ? source.face : source.body, !file.isEmpty,
                      !taken.contains(key + role.rawValue) else { continue }
                if let index, state.cats[index].identifyingPhoto(role) != nil { continue }
                taken.insert(key + role.rawValue)
                result.append(Adoption(catID: index.map { state.cats[$0].catID } ?? source.catID,
                                       profileID: index.flatMap { state.cats[$0].profileID } ?? source.profileID,
                                       role: role, tool: source.tool, file: file))
            }
        }
        return result
    }

    /// Takes in one copied photo, only while the role is still unset. A cat
    /// with no record yet gets one, as opening 「この子のこと」 would make.
    static func apply(_ adoption: Adoption, ref: CatCarePhotoRef, to state: inout CatCareState, now: Date) {
        guard !isDeleted(in: state, catID: adoption.catID, profileID: adoption.profileID) else { return }
        let index: Int
        if let found = recordIndex(in: state, catID: adoption.catID, profileID: adoption.profileID) {
            index = found
        } else {
            state.cats.append(CatCareRecord(catID: adoption.catID ?? UUID(), profileID: adoption.profileID))
            index = state.cats.count - 1
        }
        guard state.cats[index].identifyingPhoto(adoption.role) == nil else { return }
        var adopted = ref
        adopted.origin = .importedFromTool
        state.cats[index].setIdentifyingPhoto(adoption.role, adopted, editedAt: now, editedBy: "import:" + adoption.tool)
        state.updatedAt = now
    }
}

// MARK: - 迷子のとき

enum CatCareLostCat {
    /// One short line the owner may add to the flyer with a tap, such as
    /// 「オス・3歳・室内飼い・マイクロチップあり」. The chip number stays off it.
    static func publicLine(_ record: CatCareRecord?,
                           today: CatCareDay? = CatCareDay(date: Date())) -> String? {
        var parts: [String] = []
        switch record?.sex?.value ?? .unknown {
        case .male: parts.append(NSLocalizedString("オス", comment: ""))
        case .female: parts.append(NSLocalizedString("メス", comment: ""))
        case .unknown: break
        }
        if let age = age(record?.birthday?.value, today: today) { parts.append(age) }
        if record?.indoorOnly?.value == .yes { parts.append(NSLocalizedString("室内飼い", comment: "")) }
        if record?.microchipStatus == .recorded { parts.append(NSLocalizedString("マイクロチップあり", comment: "")) }
        return parts.isEmpty ? nil : parts.joined(separator: NSLocalizedString("・", comment: ""))
    }

    /// 「3歳」, or 「5か月」 under one year. Nil for an unknown or future birthday.
    static func age(_ birthday: CatCareDay?, today: CatCareDay?) -> String? {
        guard let birthday, let today, birthday <= today else { return nil }
        var months = (today.year - birthday.year) * 12 + (today.month - birthday.month)
        if today.day < birthday.day { months -= 1 }
        if NekoOutput.english {
            let count = months < 12 ? max(0, months) : months / 12
            return "\(count) " + (months < 12 ? "month" : "year") + (count == 1 ? "" : "s")
        }
        return months < 12 ? "\(max(months, 0))か月" : "\(months / 12)歳"
    }
}

// MARK: - Reading a file where one broken cat must not hide the others

enum CatCareDecoding {
    static func personalBackup(_ data: Data) throws -> Data {
        typealias Object = FamilyNotebookRecordOrigin.Object
        var state = try FamilyNotebookRecordOrigin.personalObject(data, tool: "CatCare")
        let liveCats = try FamilyNotebookRecordOrigin.decode(data)["cats"] as? [Object] ?? []
        let liveByID = Dictionary(grouping: liveCats, by: { $0["catID"] as? String ?? "" })
        func fields(_ input: Object, _ defaults: Object) -> Object { input.merging(defaults) { value, _ in value } }
        func stamped(_ cat: inout Object, _ key: String, _ defaults: Object) {
            guard var stamp = cat[key] as? Object, let value = stamp["value"] as? Object else { return }
            stamp["value"] = fields(value, defaults); cat[key] = stamp
        }
        if var household = state["household"] as? Object {
            stamped(&household, "vet", ["name": "", "phone": "", "note": ""])
            state["household"] = household
        }
        guard let cats = state["cats"] as? [Object] else { throw CocoaError(.fileReadCorruptFile) }
        state["cats"] = cats.map { input -> Object in
            var cat = fields(input, ["weights": [Object](), "medications": [Object](), "vaccinations": [Object](),
                                     "meals": [Object](), "sharedWindowIDs": [String]()])
            let allergyValue = (cat["allergy"] as? Object)?["value"] as? Object
            let allergyStatus = (allergyValue?["text"] as? String)?.isEmpty == false ? "recorded" : "unknown"
            stamped(&cat, "allergy", ["status": allergyStatus, "text": ""])
            stamped(&cat, "vetOverride", ["name": "", "phone": "", "note": ""])
            stamped(&cat, "microchipAnswer", ["status": "unknown"])
            stamped(&cat, "vaccinationAnswer", ["status": "unknown", "observedVaccinationIDs": [String]()])
            cat["medications"] = (cat["medications"] as? [Object] ?? []).map {
                fields($0, ["name": "", "dose": "", "schedule": "", "note": ""])
            }
            cat["meals"] = (cat["meals"] as? [Object] ?? []).map {
                fields($0, ["time": "", "food": "", "amount": "", "order": 0])
            }
            var partialWeights = cat["partialWeights"] as? [Object] ?? []
            cat["weights"] = (cat["weights"] as? [Object] ?? []).filter { row in
                guard row["measuredOn"] != nil, row["grams"] != nil else {
                    if let index = partialWeights.firstIndex(where: { $0["id"] as? String == row["id"] as? String }) {
                        partialWeights[index].merge(row) { _, latest in latest }
                    } else { partialWeights.append(row) }
                    return false
                }
                return true
            }.map { fields($0, ["source": ["manual": Object()]]) }
            if !partialWeights.isEmpty { cat["partialWeights"] = partialWeights }
            var detached = cat["detachedVaccinations"] as? [Object] ?? []
            let live = liveByID[cat["catID"] as? String ?? ""]?.first?["vaccinations"] as? [Object] ?? []
            cat["vaccinations"] = (cat["vaccinations"] as? [Object] ?? []).filter { row in
                guard row["kind"] != nil, row["givenOn"] != nil else {
                    var row = row
                    let id = row["id"] as? String
                    row["familyPhotoLink"] = live.first { $0["id"] as? String == id }?["familyPhotoLink"]
                    if let index = detached.firstIndex(where: {
                        $0["id"] as? String == id && $0["familyPhotoLink"] as? String == row["familyPhotoLink"] as? String
                    }) {
                        detached[index].merge(row) { _, latest in latest }
                    } else { detached.append(row) }
                    return false
                }
                return true
            }
            if !detached.isEmpty { cat["detachedVaccinations"] = detached }
            return cat
        }
        return try portable(FamilyNotebookRecordOrigin.encode(state))
    }

    static func backupState(_ data: Data) throws -> CatCareState {
        let result = try decode(data)
        guard result.unreadableCatCount == 0, result.state.mutationRevision >= 0,
              Set(result.state.cats.map(\.catID)).count == result.state.cats.count else { throw CocoaError(.fileReadCorruptFile) }
        return result.state
    }
    static func portable(_ data: Data, deviceID: String? = nil) throws -> Data {
        var state = try backupState(data)
        if let deviceID { state.deviceID = deviceID }
        for i in state.cats.indices {
            state.cats[i].facePhoto?.value?.sourceAssetID = nil
            state.cats[i].bodyPhoto?.value?.sourceAssetID = nil
            for j in state.cats[i].vaccinations.indices { state.cats[i].vaccinations[j].proof?.sourceAssetID = nil }
            if var detached = state.cats[i].detachedVaccinations {
                for j in detached.indices { detached[j].proof?.sourceAssetID = nil }
                state.cats[i].detachedVaccinations = detached
            }
        }
        return try encode(state)
    }
    static func backupPhotoNames(_ data: Data) throws -> Set<String> {
        let state = try backupState(data)
        let names = state.cats.flatMap { cat in
            [cat.facePhoto?.value?.fileName,cat.bodyPhoto?.value?.fileName].compactMap { $0 }
                + cat.vaccinations.compactMap { $0.proof?.fileName }
                + (cat.detachedVaccinations ?? []).compactMap { $0.proof?.fileName }
        }
        guard names.allSatisfy({ $0.hasSuffix(".jpg") && UUID(uuidString: String($0.dropLast(4))) != nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Set(names)
    }
    private struct Lenient: Decodable {
        var schemaVersion: Int
        var mutationRevision: Int
        var deviceID: String
        var household: CatCareHousehold?
        var cats: [FailableRecord]
        var createdAt: Date
        var updatedAt: Date
    }

    private struct FailableRecord: Decodable {
        var record: CatCareRecord?
        init(from decoder: Decoder) throws {
            record = try? CatCareRecord(from: decoder)
        }
    }

    struct Result: Equatable {
        var state: CatCareState
        /// Cats that could not be read; their data stays in the file.
        var unreadableCatCount: Int
    }

    static func decode(_ data: Data) throws -> Result {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lenient = try decoder.decode(Lenient.self, from: data)
        guard (1...CatCareState.currentSchemaVersion).contains(lenient.schemaVersion) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var state = CatCareState(deviceID: lenient.deviceID, now: lenient.createdAt)
        state.schemaVersion = lenient.schemaVersion
        state.mutationRevision = lenient.mutationRevision
        state.household = lenient.household ?? CatCareHousehold()
        state.cats = lenient.cats.compactMap(\.record)
        state.updatedAt = lenient.updatedAt
        return Result(state: state, unreadableCatCount: lenient.cats.filter { $0.record == nil }.count)
    }

    static func encode(_ state: CatCareState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }
}

enum ReportUnits {
    static let weightKey = "report.weightUnit.v1"
    static let temperatureKey = "report.temperatureUnit.v1"
    static var english: Bool { NekoOutput.english }
    static var weight: String {
        if ["kg", "lb"].contains(NekoOutput.weight) { return NekoOutput.weight }
        if let value = UserDefaults.standard.string(forKey: weightKey), ["kg","lb"].contains(value) { return value }
        return deviceWeight
    }
    static var deviceWeight: String {
        Locale.current.measurementSystem == .us ? "lb" : "kg"
    }
    static var temperature: String {
        if ["°C", "°F"].contains(NekoOutput.temperature) { return NekoOutput.temperature }
        if let value = UserDefaults.standard.string(forKey: temperatureKey), ["°C","°F"].contains(value) { return value }
        return deviceTemperature
    }
    static var deviceTemperature: String {
        let formatter = MeasurementFormatter()
        formatter.locale = .current
        formatter.unitOptions = .naturalScale
        formatter.unitStyle = .short
        let sample = formatter.string(from: Measurement(value: 20, unit: UnitTemperature.celsius))
        if sample.contains("68") || sample.contains("℉") { return "°F" }
        if sample.contains("20") || sample.contains("℃") { return "°C" }
        return Locale.current.region?.identifier == "US" ? "°F" : "°C"
    }
    static func displayWeight(_ grams: Int) -> String {
        let unit = weight
        let digits = unit == "lb" ? 2...2 : 0...3
        return weightValue(grams: grams, unit: unit).formatted(.number.precision(.fractionLength(digits))) + " " + unit
    }

    static func inputText(_ grams: Int, unit: String) -> String {
        String(format: "%.3f", locale: Locale.current, weightValue(grams: grams, unit: unit))
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[.,]$", with: "", options: .regularExpression)
    }
    static func inputGrams(_ input: String, unit: String) -> Int? {
        let number = (input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input)
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard number.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3})?$", options: .regularExpression) != nil,
              let value = Double(number) else { return nil }
        let grams = Int((value * (unit == "lb" ? 453.59237 : 1000)).rounded())
        return (1...100000).contains(grams) ? grams : nil
    }
    static func weightValue(grams: Int, unit: String) -> Double {
        Double(grams) / (unit == "lb" ? 453.59237 : 1000)
    }
    static func displayTemperature(_ celsius: Double, unit: String) -> Double {
        unit == "°F" ? celsius * 9 / 5 + 32 : celsius
    }
    static func celsius(_ reading: Double, unit: String) -> Double {
        unit == "°F" ? (reading - 32) * 5 / 9 : reading
    }
}
