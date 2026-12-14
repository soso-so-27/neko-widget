import Foundation
import CryptoKit

/// Stable across a new local mapping of the same family. This is derived only
/// from random record IDs, never from names, notes, dates, or membership data.
enum FamilyNotebookAttachmentLink {
    static func key(_ snapshot: FamilyNotebookSnapshot, cat: UUID, kind: String, record: UUID, parent: UUID? = nil) -> String {
        let material = ["neko-family-attachment-v1", snapshot.familyID.uuidString, cat.uuidString,
                        kind, parent?.uuidString ?? "", record.uuidString].joined(separator: "/")
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// 11/19: where a family cat came from: who put it into the notebook, from
/// which page of their iPhone. Kept in the notebook as the predecessor link
/// is (FamilyNotebookCatRelink: an encrypted reserved vaccination row with
/// only `kind`, which older readers skip), as a hash of the family, the
/// person and the page's profile ID: no name, and no ID a member can read.
/// The person's own iPhone, also with an empty store after a reinstall or on
/// a new iPhone, finds its page again instead of adding the cat twice.
enum FamilyNotebookCatOrigin {
    static let prefix = "family-cat-origin:"
    static func recordID(cat: UUID) -> UUID {
        var bytes = cat.uuid; bytes.0 ^= 0x10; return UUID(uuid: bytes)
    }
    static func target(cat: UUID) -> FamilyNotebookTarget {
        .init(familyCatID: cat, collection: .vaccination, recordID: recordID(cat: cat), field: .kind)
    }
    static func marker(family: UUID, person: String, profile: UUID) -> String {
        let material = ["neko-family-cat-origin-v1", family.uuidString.lowercased(), person,
                        profile.uuidString.lowercased()].joined(separator: "/")
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The plan with an origin for each cat it puts into the notebook for
    /// the first time from a page (a profile). Older than every other entry
    /// of the import (its ledger key sorts first, its source time is 1970),
    /// so no reader takes it for a newer vaccination than a 「受けていない」.
    static func marking(_ plan: FamilyNotebookImportPlan, previous: FamilyNotebookSnapshot,
                        person: String) -> FamilyNotebookImportPlan {
        var entries = plan.entries
        for mapping in plan.mappings where mapping.recordID == nil && mapping.toolCatID != nil {
            guard let profile = mapping.profileID, !previous.mappings.contains(mapping),
                  !previous.operations.contains(where: { $0.target.familyCatID == mapping.familyCatID }),
                  plan.entries.contains(where: { $0.target.familyCatID == mapping.familyCatID }),
                  !entries.contains(where: { $0.target == Self.target(cat: mapping.familyCatID) }) else { continue }
            entries.append(.init(ledgerKey: "cat-origin:" + mapping.familyCatID.uuidString.lowercased(),
                target: target(cat: mapping.familyCatID),
                value: .text(prefix + marker(family: plan.familyID, person: person, profile: profile)),
                editedAt: Date(timeIntervalSince1970: 0)))
        }
        return .init(familyID: plan.familyID, entries: entries, mappings: plan.mappings)
    }

    /// The family cats in the notebook that this person put in from these
    /// pages: by profile. A removed cat is not one; for two, the first.
    static func cats(in snapshot: FamilyNotebookSnapshot, person: String, profiles: [UUID]) -> [UUID: UUID] {
        guard !profiles.isEmpty else { return [:] }
        let markers = Dictionary(profiles.map { (prefix + marker(family: snapshot.familyID, person: person, profile: $0), $0) },
                                 uniquingKeysWith: { first, _ in first })
        var result: [UUID: (cat: UUID, version: FamilyNotebookVersion)] = [:]
        let removed = snapshot.unsharedCatIDs
        for cat in Set(snapshot.operations.map(\.target.familyCatID)) where !removed.contains(cat) {
            guard snapshot.fieldState(for: .init(familyCatID: cat, field: nil))?.isDeleted != true,
                  let state = snapshot.fieldState(for: target(cat: cat)), !state.isDeleted,
                  state.operation.author.personID == person,
                  case .text(let text) = state.operation.value, let profile = markers[text] else { continue }
            if let known = result[profile], known.version < state.operation.version { continue }
            result[profile] = (cat, state.operation.version)
        }
        return result.mapValues { $0.cat }
    }
}

/// Local IDs stay local. Received cats never match an existing personal cat by
/// name, and family writes never change household-wide contacts or vet details.
enum FamilyNotebookCatCareBridge {
    static let fields: [FamilyNotebookField] = [
        .name, .sex, .neutered, .indoorOnly, .birthday, .adoptionDay, .coat, .marks, .microchip,
        .conditions, .allergyStatus, .allergyText, .specialDiet, .water, .litter, .temperament,
        .vetName, .vetPhone, .vetNote
    ]
    // Initial import never converts an unset profile to a deletion, and a
    // received family stamp wins over an old profile's private initial value.
    static func importingAdoptionDays(_ profiles: [CatProfile], into original: CatCareState, at now: Date) -> CatCareState {
        var state = original
        for profile in profiles {
            let dates = profile.resolvedLifeDates
            guard let date = dates.adoptionDay,
                  let day = CatCareDay(year: date.year, month: date.month, day: date.day) else { continue }
            let indices = state.cats.indices.filter { state.cats[$0].profileID == profile.id && state.cats[$0].deletedAt == nil }
            guard indices.count <= 1 else { continue }
            if let index = indices.first {
                guard state.cats[index].adoptionDay == nil else { continue }
                state.cats[index].adoptionDay = .init(value: .init(day: day, isApproximate: dates.adoptionDayIsApproximate), editedAt: now, editedBy: "import:Profile")
            } else {
                var record = CatCareRecord(catID: UUID(), profileID: profile.id)
                record.name = .init(value: profile.displayName, editedAt: now, editedBy: "import:Profile")
                record.adoptionDay = .init(value: .init(day: day, isApproximate: dates.adoptionDayIsApproximate), editedAt: now, editedBy: "import:Profile")
                state.cats.append(record)
            }
        }
        return state
    }

    static func projectingAdoptionDays(_ care: CatCareState, into original: CatHouseholdIdentityState) -> CatHouseholdIdentityState {
        var state = original
        for index in state.profiles.indices {
            let matches = care.cats.filter { $0.profileID == state.profiles[index].id && $0.deletedAt == nil }
            guard matches.count == 1, let stamp = matches[0].adoptionDay else { continue }
            var dates = state.profiles[index].resolvedLifeDates
            if let value = stamp.value, let date = value.day.date(), let life = CatLifeDate(date: date) {
                dates.adoptionDay = life; dates.adoptionDayIsApproximate = value.isApproximate
            } else { dates.adoptionDay = nil; dates.adoptionDayIsApproximate = false }
            state.profiles[index].setLifeDates(dates, preferredPrimaryKind: state.profiles[index].lifeReference?.kind)
        }
        return state
    }

    static let lists: [FamilyNotebookCollection] = [.weight, .medication, .vaccination, .meal]

    /// 11/16: what one save of 「この子のこと」 puts into the notebook (the app's
    /// CatCareStore.willSave): the items of the family's cats that changed, a
    /// linked cat and a cat this iPhone shows only as the family's alike.
    /// `initial`: an 迎えた日 first copied from the cat's profile (an import,
    /// so the family's own value is not replaced); `changes`: everything else.
    struct LocalChanges: Equatable, Sendable {
        let initial: FamilyNotebookImportPlan?
        let changes: FamilyNotebookImportPlan
    }

    static func localChanges(_ before: CatCareState, _ after: CatCareState,
                             snapshot: FamilyNotebookSnapshot) throws -> LocalChanges {
        let linked = Set(snapshot.activeMappings.filter { $0.recordID == nil }.compactMap(\.toolCatID))
        var selectedBefore = before, selectedAfter = after
        selectedBefore.cats = before.cats.filter { linked.contains($0.catID) }
        selectedAfter.cats = after.cats.filter { linked.contains($0.catID) }
        func plan(_ state: CatCareState, _ mappings: [FamilyNotebookLocalMapping]) throws -> FamilyNotebookImportPlan {
            let source = try FamilyNotebookMigrationSource(catCare: CatCareDecoding.Result(state: state, unreadableCatCount: 0))
            return try FamilyNotebookMigration.prepare(source: source, familyID: snapshot.familyID, mappings: mappings).plan
        }
        let now = try plan(selectedAfter, snapshot.activeMappings)
        let then = try plan(selectedBefore, now.mappings)
        let entries = now.entries.filter { entry in
            guard let previous = then.entries.first(where: { $0.target == entry.target }) else { return true }
            return previous.value != entry.value
        }
        let initialAdoption = entries.filter { entry in
            guard entry.target.field == .adoptionDay,
                  let mapping = snapshot.activeMappings.first(where: { $0.familyCatID == entry.target.familyCatID && $0.recordID == nil }),
                  let local = mapping.toolCatID,
                  let stamp = after.cats.first(where: { $0.catID == local })?.adoptionDay else { return false }
            return stamp.editedBy == "import:Profile"
        }
        let initialTargets = Set(initialAdoption.map(\.target))
        return LocalChanges(
            initial: initialAdoption.isEmpty ? nil : .init(familyID: snapshot.familyID, entries: initialAdoption, mappings: now.mappings),
            changes: .init(familyID: snapshot.familyID, entries: entries.filter { !initialTargets.contains($0.target) }, mappings: now.mappings))
    }

    /// 11/21: what was written in 「この子のこと」 while the notebook was ended
    /// by mistake (FamilyNotebookStore.resumeSharingAfterUnconfirmedEnd keeps
    /// `since`, when it ended). Nothing reached the notebook then, and the next
    /// projection (`apply`) put the family's values over it. Compared with the
    /// family's values as `apply` would put them, every item changed here
    /// since the end becomes a normal edit with its own edit time, except one
    /// the family wrote later (its value stays) and one the notebook already
    /// has. Items added here meanwhile go in; ones deleted here go as deleted
    /// unless the family deleted them. Linked cats only, as `localChanges`.
    static func editsWhileEnded(_ care: CatCareState, snapshot: FamilyNotebookSnapshot,
                                since: Date) throws -> FamilyNotebookImportPlan {
        var projected = try apply(snapshot, to: care)
        for mapping in snapshot.activeMappings where mapping.recordID == nil {
            guard let local = mapping.toolCatID,
                  let index = projected.cats.firstIndex(where: { $0.catID == local && $0.deletedAt == nil }) else { continue }
            let cat = mapping.familyCatID
            projected.cats[index].weights = familyItems(projected.cats[index].weights, .weight, cat: cat, local: local, snapshot: snapshot)
            projected.cats[index].medications = familyItems(projected.cats[index].medications, .medication, cat: cat, local: local, snapshot: snapshot)
            projected.cats[index].vaccinations = familyItems(projected.cats[index].vaccinations, .vaccination, cat: cat, local: local, snapshot: snapshot)
            projected.cats[index].meals = familyItems(projected.cats[index].meals, .meal, cat: cat, local: local, snapshot: snapshot)
        }
        let changes = try localChanges(projected, care, snapshot: snapshot).changes
        let entries = changes.entries.filter { entry in
            guard entry.editedAt >= since, entry.target.field != .farewellDay else { return false }
            if snapshot.operations.contains(where: {
                $0.target == entry.target && $0.value == entry.value && $0.editedAt == entry.editedAt
            }) { return false }
            guard let current = snapshot.fieldState(for: entry.target) else { return true }
            return !current.isDeleted && entry.editedAt > (current.operation.importedSourceEditedAt ?? current.operation.editedAt)
        }
        return .init(familyID: changes.familyID, entries: entries, mappings: changes.mappings)
    }

    /// The items of one list as the family has them: an item without a
    /// notebook record was made here; one deleted here but not by the family
    /// is still the family's.
    private static func familyItems<T: CatCareListEntry>(_ items: [T], _ collection: FamilyNotebookCollection, cat: UUID,
                                                         local: UUID, snapshot: FamilyNotebookSnapshot) -> [T] {
        var records: [UUID: UUID] = [:]
        for mapping in snapshot.activeMappings where mapping.familyCatID == cat {
            if let record = mapping.recordID, let id = localRecordID(mapping, cat: local, collection: collection) { records[id] = record }
        }
        return items.compactMap { item -> T? in
            guard let record = records[item.id] else { return nil }
            var copy = item
            if copy.deletedAt != nil, snapshot.fieldState(for: .init(familyCatID: cat, collection: collection,
                                                                      recordID: record, field: nil))?.isDeleted != true {
                copy.deletedAt = nil
            }
            return copy
        }
    }

    /// `person` and `profiles`: this iPhone's person and its cats' pages. A
    /// family cat this person put in from one of these pages
    /// (FamilyNotebookCatOrigin) comes back as that page, not as a second cat.
    static func mappings(for snapshot: FamilyNotebookSnapshot, existingLocalIDs: Set<UUID> = [],
                         person: String? = nil, profiles: [UUID] = [],
                         makeID: () -> UUID = UUID.init) throws -> [FamilyNotebookLocalMapping] {
        var result = snapshot.activeMappings
        let own = person.map { FamilyNotebookCatOrigin.cats(in: snapshot, person: $0, profiles: profiles) } ?? [:]
        for cat in Set(snapshot.operations.map { $0.target.familyCatID }).sorted(by: { $0.uuidString < $1.uuidString }) {
            if !result.contains(where: { $0.familyCatID == cat && $0.recordID == nil && $0.toolCatID != nil }) {
                // A tombstone without a local copy need not create an empty cat.
                if snapshot.fieldState(for: .init(familyCatID: cat, field: nil))?.isDeleted == true { continue }
                let previous = FamilyNotebookCatRelink.previousCat(cat, in: snapshot).flatMap { prior in
                    snapshot.mappings.first { $0.familyCatID == prior && $0.recordID == nil && $0.toolCatID != nil }
                }
                var profile = previous?.profileID
                if previous == nil, let page = own.first(where: { $0.value == cat })?.key,
                   !result.contains(where: { $0.recordID == nil && ($0.profileID == page || $0.toolCatID == page) }) {
                    profile = page
                }
                let local = previous?.toolCatID ?? makeID()
                guard (previous != nil || !existingLocalIDs.contains(local)),
                      !result.contains(where: { $0.toolCatID == local }) else { throw FamilyNotebookError.mappingConflict }
                result.append(.init(sourceKey: "cat:" + local.uuidString.lowercased(), familyCatID: cat,
                                    profileID: profile, toolCatID: local))
            }
            guard let local = result.first(where: { $0.familyCatID == cat && $0.recordID == nil && $0.toolCatID != nil })?.toolCatID else { continue }
            for collection in lists {
                let ids = Set(snapshot.operations.filter { $0.target.familyCatID == cat && $0.target.collection == collection }.compactMap { $0.target.recordID })
                for record in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
                    if collection == .vaccination && [FamilyNotebookVaccinationAnswer.recordID(cat: cat), FamilyNotebookMicrochipAnswer.recordID(cat: cat), FamilyNotebookCatRelink.recordID(cat: cat), FamilyNotebookCatOrigin.recordID(cat: cat)].contains(record) { continue }
                    let prefix = sourcePrefix(local, collection)
                    if result.contains(where: { $0.familyCatID == cat && $0.recordID == record && $0.sourceKey.hasPrefix(prefix) }) { continue }
                    let retained = try FamilyNotebookCatRelink.retainedMapping(cat: cat, record: record, in: snapshot)
                    let source = retained?.sourceKey.hasPrefix(prefix) == true ? retained!.sourceKey : prefix + makeID().uuidString.lowercased()
                    guard !result.contains(where: { $0.sourceKey == source }) else { throw FamilyNotebookError.mappingConflict }
                    result.append(.init(sourceKey: source, familyCatID: cat, recordID: record))
                }
            }
        }
        return result
    }
    /// FamilyNotebookPrototype.attachReal: this iPhone's links for the
    /// family's cats (`mappings`), written only when they changed.
    static func linkFamilyCats(_ store: FamilyNotebookStore, snapshot: FamilyNotebookSnapshot, existingLocalIDs: Set<UUID>,
                               author: FamilyNotebookAuthor, profiles: [UUID]) throws {
        let links = try Self.mappings(for: snapshot, existingLocalIDs: existingLocalIDs, person: author.personID, profiles: profiles)
        if links != snapshot.activeMappings {
            _ = try store.applyImport(.init(familyID: snapshot.familyID, entries: [], mappings: links), author: author)
        }
    }
    /// The notebook's 「猫」 list (FamilyNotebookPrototype.familyCats): one
    /// row per family cat linked to a cat on this iPhone, removed cats left out.
    static func listedCats(in snapshot: FamilyNotebookSnapshot) -> [(familyCatID: UUID, toolCatID: UUID)] {
        var seen = Set<UUID>()
        return snapshot.activeMappings.compactMap { mapping -> (familyCatID: UUID, toolCatID: UUID)? in
            guard mapping.recordID == nil, let toolID = mapping.toolCatID, seen.insert(mapping.familyCatID).inserted,
                  snapshot.fieldState(for: .init(familyCatID: mapping.familyCatID, field: nil))?.isDeleted != true else { return nil }
            return (mapping.familyCatID, toolID)
        }
    }
    private static func sourcePrefix(_ cat: UUID, _ collection: FamilyNotebookCollection) -> String {
        "migration:v1:cat-care:" + cat.uuidString.lowercased() + ":" + collection.rawValue + ":"
    }
    static func localRecordID(_ mapping: FamilyNotebookLocalMapping, cat: UUID, collection: FamilyNotebookCollection) -> UUID? {
        let prefix = sourcePrefix(cat, collection)
        guard mapping.sourceKey.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(mapping.sourceKey.dropFirst(prefix.count)))
    }
    static func apply(_ snapshot: FamilyNotebookSnapshot, to original: CatCareState) throws -> CatCareState {
        var state = original
        for mapping in snapshot.activeMappings where mapping.recordID == nil {
            guard let local = mapping.toolCatID else { continue }
            let cat = mapping.familyCatID
            let removed = snapshot.fieldState(for: .init(familyCatID: cat, field: nil))
            if removed?.isDeleted == true {
                if let i = state.cats.firstIndex(where: { $0.catID == local }) { state.cats[i].deletedAt = removed!.operation.editedAt }
                continue
            }
            if !state.cats.contains(where: { $0.catID == local }) { state.cats.append(.init(catID: local, profileID: mapping.profileID)) }
            guard let index = state.cats.firstIndex(where: { $0.catID == local }), state.cats[index].deletedAt == nil else { continue }
            let household = state.household.vet?.value
            for field in fields {
                guard let resolved = snapshot.fieldState(for: .init(familyCatID: cat, field: field)), !resolved.isDeleted,
                      let value = resolved.operation.value else { continue }
                try put(value, field, into: &state.cats[index], operation: resolved.operation, household: household)
            }
            // 11/21: an own vet that this projection made only because the
            // family had the household's 病院 (older apps did so on adding the
            // cat) is let go while it still equals it, so the 病院 page's later
            // changes reach this cat again instead of staying frozen.
            if let household, let own = state.cats[index].vetOverride, own.editedBy.hasPrefix("family:"),
               own.value == household {
                state.cats[index].vetOverride = nil
            }
            for collection in lists {
                for item in snapshot.activeMappings where item.familyCatID == cat && item.recordID != nil {
                    guard let record = item.recordID, let localID = localRecordID(item, cat: local, collection: collection) else { continue }
                    if collection == .vaccination && [FamilyNotebookVaccinationAnswer.recordID(cat: cat), FamilyNotebookMicrochipAnswer.recordID(cat: cat), FamilyNotebookCatRelink.recordID(cat: cat), FamilyNotebookCatOrigin.recordID(cat: cat)].contains(record) { continue }
                    let values = Values(snapshot: snapshot, cat: cat, collection: collection, record: record)
                    try apply(values, localID: localID, into: &state.cats[index])
                }
            }
            if let answer = snapshot.fieldState(for: FamilyNotebookMicrochipAnswer.target(cat: cat)), !answer.isDeleted {
                var status: CatCareAbsenceAnswer
                switch answer.operation.value {
                case .text(FamilyNotebookMicrochipAnswer.noneText): status = .none
                case .clear: status = .unknown
                default: throw FamilyNotebookError.invalidValue
                }
                if let number = snapshot.fieldState(for: .init(familyCatID: cat, field: .microchip)) {
                    let newer: Bool
                    if let n = number.operation.importedSourceEditedAt, let a = answer.operation.importedSourceEditedAt,
                       number.operation.editedAt == answer.operation.editedAt {
                        newer = n > a
                    } else { newer = number.operation.version > answer.operation.version }
                    if newer { status = .unknown }
                }
                state.cats[index].microchipAnswer = .init(value: .init(status: status, numberEdit: state.cats[index].microchip),
                    editedAt: answer.operation.editedAt, editedBy: "family:" + answer.operation.author.personID)
            }
            if let answer = snapshot.fieldState(for: FamilyNotebookVaccinationAnswer.target(cat: cat)), !answer.isDeleted {
                var value: CatCareAbsenceAnswer
                switch answer.operation.value {
                case .text(CatCareVaccinationStatus.noneText): value = .none
                case .clear: value = .unknown
                default: throw FamilyNotebookError.invalidValue
                }
                // A deleted entry may never have been projected on this phone.
                // Inspect its operations too, so a fresh phone cannot revive a
                // negative answer after an older app added/deleted a vaccine.
                let invalidatingEdit = snapshot.operations.filter { operation in
                    guard operation.target.familyCatID == cat, operation.target.collection == .vaccination,
                          operation.target.recordID != FamilyNotebookVaccinationAnswer.recordID(cat: cat),
                          operation.target.recordID != FamilyNotebookMicrochipAnswer.recordID(cat: cat),
                          operation.target.recordID != FamilyNotebookCatOrigin.recordID(cat: cat) else { return false }
                    if let source = operation.importedSourceEditedAt, let answerSource = answer.operation.importedSourceEditedAt,
                       operation.editedAt == answer.operation.editedAt {
                        return source > answerSource
                    }
                    return operation.version > answer.operation.version
                }.max { $0.version < $1.version }
                if value == .none && invalidatingEdit != nil { value = .unknown }
                state.cats[index].vaccinationAnswer = .init(value: .init(status: value,
                    observedVaccinationIDs: state.cats[index].vaccinations.map(\.id).sorted { $0.uuidString < $1.uuidString }),
                    editedAt: max(answer.operation.editedAt, invalidatingEdit?.editedAt ?? answer.operation.editedAt),
                    editedBy: "family:" + (invalidatingEdit?.author.personID ?? answer.operation.author.personID))
            }
        }
        return state
    }
    private static func text(_ value: FamilyNotebookValue) throws -> String {
        switch value { case .text(let text): return text; case .clear: return ""; default: throw FamilyNotebookError.invalidValue }
    }
    private static func day(_ value: FamilyNotebookValue) throws -> CatCareDay? {
        if case .clear = value { return nil }
        guard case .day(let text) = value, let date = CatCareDay(isoDay: text) else { throw FamilyNotebookError.invalidValue }
        return date
    }
    private static func put(_ value: FamilyNotebookValue, _ field: FamilyNotebookField, into record: inout CatCareRecord,
                            operation: FamilyNotebookOperation, household: CatCareVet? = nil) throws {
        func stamp<T: Codable & Equatable & Sendable>(_ value: T) -> CatCareStamped<T> {
            .init(value: value, editedAt: operation.editedAt, editedBy: "family:" + operation.author.personID)
        }
        switch field {
        case .name: record.name = try stamp(text(value))
        case .coat: record.coat = try stamp(text(value))
        case .marks: record.marks = try stamp(text(value))
        case .microchip: record.microchip = try stamp(text(value))
        case .conditions:
            // Family v1 has one reserved negative answer. Keep the wire value,
            // including on older devices, and bind its meaning to this edit.
            record.conditions = try stamp(text(value))
            record.conditionsNoneEdit = record.conditions?.value == CatCareConditionsStatus.noneText ? record.conditions : nil
        case .specialDiet: record.specialDiet = try stamp(text(value))
        case .water: record.water = try stamp(text(value))
        case .litter: record.litter = try stamp(text(value))
        case .temperament: record.temperament = try stamp(text(value))
        case .birthday: record.birthday = try stamp(day(value))
        case .adoptionDay:
            let date = try FamilyNotebookAdoptionDate.decode(value)
            let converted: CatCareAdoptionDay?
            if let date {
                guard let day = CatCareDay(isoDay: date.day) else { throw FamilyNotebookError.invalidValue }
                converted = .init(day: day, isApproximate: date.isApproximate)
            } else { converted = nil }
            record.adoptionDay = stamp(converted)
        case .sex:
            let name = try text(value)
            guard let result = CatCareSex(rawValue: name.isEmpty ? "unknown" : name) else { throw FamilyNotebookError.invalidValue }
            record.sex = stamp(result)
        case .neutered, .indoorOnly:
            let name = try text(value)
            guard let result = CatCareTriState(rawValue: name.isEmpty ? "unknown" : name) else { throw FamilyNotebookError.invalidValue }
            if field == .neutered { record.neutered = stamp(result) } else { record.indoorOnly = stamp(result) }
        case .allergyStatus, .allergyText:
            var result = record.allergy?.value ?? .init()
            let name = try text(value)
            if field == .allergyText { result.text = name }
            else {
                guard let status = CatCareAllergy.Status(rawValue: name.isEmpty ? "unknown" : name) else { throw FamilyNotebookError.invalidValue }
                result.status = status
            }
            record.allergy = stamp(result)
        case .vetName, .vetPhone, .vetNote:
            // 11/21: a cat that follows the household's 病院 keeps following
            // it while the family's value is the same; only a different one
            // becomes this cat's own (it used to always, freezing the value
            // the cat had when it was added to the notebook).
            let follows = record.vetOverride?.value == nil
            var vet = record.vetOverride?.value ?? household ?? CatCareVet()
            if field == .vetName { vet.name = try text(value) }
            if field == .vetPhone { vet.phone = try text(value) }
            if field == .vetNote { vet.note = try text(value) }
            if follows && vet == (household ?? CatCareVet()) { break }
            record.vetOverride = stamp(Optional(vet))
        default: break
        }
    }
    private struct Values {
        let snapshot: FamilyNotebookSnapshot, cat: UUID, collection: FamilyNotebookCollection, record: UUID
        func state(_ field: FamilyNotebookField?) -> FamilyNotebookFieldState? {
            snapshot.fieldState(for: .init(familyCatID: cat, collection: collection, recordID: record, field: field))
        }
        var deleted: FamilyNotebookOperation? { state(nil).flatMap { $0.isDeleted ? $0.operation : nil } }
        var latest: FamilyNotebookOperation? {
            let fields = Set(snapshot.operations.filter { $0.target.familyCatID == cat && $0.target.collection == collection && $0.target.recordID == record }.compactMap { $0.target.field })
            return fields.compactMap { state($0)?.operation }.max { $0.version < $1.version }
        }
        func text(_ field: FamilyNotebookField) throws -> String? { try state(field)?.operation.value.map(FamilyNotebookCatCareBridge.text) }
        func date(_ field: FamilyNotebookField) throws -> CatCareDay? { try state(field)?.operation.value.flatMap(FamilyNotebookCatCareBridge.day) }
        func number(_ field: FamilyNotebookField) throws -> Int? {
            guard let value = state(field)?.operation.value else { return nil }
            guard case .integer(let number) = value else { throw FamilyNotebookError.invalidValue }; return number
        }
    }
    private static func apply(_ values: Values, localID: UUID, into record: inout CatCareRecord) throws {
        if let removed = values.deleted {
            switch values.collection {
            case .weight: record.weights.markDeleted(localID, at: removed.editedAt, by: "family:" + removed.author.personID)
            case .medication: record.medications.markDeleted(localID, at: removed.editedAt, by: "family:" + removed.author.personID)
            case .vaccination: record.vaccinations.markDeleted(localID, at: removed.editedAt, by: "family:" + removed.author.personID)
            case .meal: record.meals.markDeleted(localID, at: removed.editedAt, by: "family:" + removed.author.personID)
            default: break
            }
            return
        }
        guard let latest = values.latest else { return }
        let at = latest.editedAt, by = "family:" + latest.author.personID
        switch values.collection {
        case .weight:
            guard let date = try values.date(.measuredOn), let grams = try values.number(.grams) else { return }
            var item = record.weights.first { $0.id == localID } ?? .init(id: localID, measuredOn: date, grams: grams, editedAt: at, editedBy: by)
            guard item.deletedAt == nil else { return }
            item.measuredOn = date; item.grams = grams; item.editedAt = at; item.editedBy = by
            replace(item, in: &record.weights)
        case .medication:
            guard let name = try values.text(.medicationName) else { return }
            var item = record.medications.first { $0.id == localID } ?? .init(id: localID, name: name, editedAt: at, editedBy: by)
            guard item.deletedAt == nil else { return }
            item.name = name; item.dose = try values.text(.dose) ?? item.dose; item.schedule = try values.text(.schedule) ?? item.schedule
            item.note = try values.text(.note) ?? item.note
            if values.state(.startedOn) != nil { item.startedOn = try values.date(.startedOn) }
            if values.state(.endedOn) != nil { item.endedOn = try values.date(.endedOn) }
            item.editedAt = at; item.editedBy = by; replace(item, in: &record.medications)
        case .vaccination:
            guard let kind = try values.text(.kind), let date = try values.date(.givenOn) else { return }
            var item = record.vaccinations.first { $0.id == localID } ?? .init(id: localID, kind: kind, givenOn: date, editedAt: at, editedBy: by)
            guard item.deletedAt == nil else { return }
            item.kind = kind; item.givenOn = date
            item.familyPhotoLink = FamilyNotebookAttachmentLink.key(values.snapshot, cat: values.cat,
                kind: "vaccination", record: values.record)
            if values.state(.nextDueOn) != nil { item.nextDueOn = try values.date(.nextDueOn) }
            item.editedAt = at; item.editedBy = by; replace(item, in: &record.vaccinations)
        case .meal:
            guard let order = try values.number(.order) else { return }
            var item = record.meals.first { $0.id == localID } ?? .init(id: localID, order: order, editedAt: at, editedBy: by)
            guard item.deletedAt == nil else { return }
            item.time = try values.text(.time) ?? item.time; item.food = try values.text(.food) ?? item.food; item.amount = try values.text(.amount) ?? item.amount
            item.order = order; item.editedAt = at; item.editedBy = by; replace(item, in: &record.meals)
        default: break
        }
    }
    private static func replace<T: CatCareListEntry>(_ item: T, in items: inout [T]) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
    }
}
