import Foundation

// Stage 1 is a local model, not a transport, authenticated roster or E2EE implementation.
// Only the explicit Operation DTO is eligible for a future sharing boundary. Local
// mappings and migration receipts deliberately live outside that DTO.
enum FamilyNotebookError: Error, Equatable {
    case invalidValue, invalidTarget, invalidOperation, operationCollision
    case familyMismatch, mappingConflict, staleRevision, clockOverflow
    case unsupportedSchema, corruptStorage, unsafePath, storageUnavailable, invalidAcknowledgement, deletedTarget, sharingEnded
    case consentRequired, staleConsent, consentOperationConflict
}

/// Reads only explicitly mapped local identifiers. Reading is not consent and
/// this helper neither writes the private source nor constructs an operation.
enum FamilyNotebookPrivateFarewell {
    private struct Parts: Decodable { let year: Int, month: Int, day: Int }
    static func day(json: String, toolCatID: UUID, profileID: UUID?) throws -> String? {
        guard !json.isEmpty else { return nil }
        let values: [String: Parts]
        do { values = try JSONDecoder().decode([String: Parts].self, from: Data(json.utf8)) }
        catch { throw FamilyNotebookError.corruptStorage }
        let keys = Set(["tool-" + toolCatID.uuidString.lowercased()] + (profileID.map { [$0.uuidString.lowercased()] } ?? []))
        var days = Set<String>()
        for (key, value) in values where keys.contains(key.lowercased()) {
            let day = String(format: "%04d-%02d-%02d", value.year, value.month, value.day)
            try FamilyNotebookCore.validate(target: .init(familyCatID: toolCatID, field: .farewellDay), value: .day(day))
            days.insert(day)
        }
        guard days.count <= 1 else { throw FamilyNotebookError.staleConsent }
        return days.first
    }
}

/// Everyone may leave their own family. Leaving is independent from the
/// payer's authority to remove someone else or dissolve the family (#543).
enum FamilyRole: Equatable, Sendable {
    case payer, member
}

struct FamilyMembership: Equatable, Sendable {
    var role: FamilyRole
    var canInvite: Bool { true }
    var canRemoveMember: Bool { role == .payer }
    var canDissolve: Bool { role == .payer }
    var canLeave: Bool { true }
}

/// Read-only contract for the future authenticated family service. This is
/// neither a locally assignable role nor an authorization token. Mutations must
/// recheck membership, Plus and generation on the server. The local prototype
/// deliberately does not apply this DTO to FamilyMembership or its outbox.
struct FamilyNotebookPayerState: Decodable, Equatable, Sendable {
    enum SharingStatus: String, Decodable, Sendable { case active, paused }
    enum PauseReason: String, Decodable, Sendable { case noPayer = "no_payer", payerPlusUnverified = "payer_plus_unverified" }
    enum Role: String, Decodable, Sendable { case payer, member }
    let schemaVersion: Int
    let familyId: String
    let generation: Int64
    let sharingStatus: SharingStatus
    let pauseReason: PauseReason?
    let payerPersonId: String?
    let role: Role
    let nominationPending: Bool
    let canClaimPayer: Bool
    let canRemoveMember: Bool
    let canDissolve: Bool

    func validated(family expectedFamily: String, person currentPerson: String,
                   minimumGeneration: Int64 = 0) throws -> Self {
        func validID(_ value: String) -> Bool {
            (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }
        guard schemaVersion == 1, validID(familyId), validID(expectedFamily), validID(currentPerson),
              (1...1_000_000_001).contains(generation), minimumGeneration >= 0,
              payerPersonId.map(validID) ?? true else { throw FamilyNotebookError.invalidValue }
        guard familyId == expectedFamily else { throw FamilyNotebookError.familyMismatch }
        guard generation >= minimumGeneration else { throw FamilyNotebookError.staleRevision }
        let isPayer = payerPersonId == currentPerson
        guard (role == .payer) == isPayer, canRemoveMember == isPayer, canDissolve == isPayer else {
            throw FamilyNotebookError.invalidValue
        }
        switch (sharingStatus, pauseReason) {
        case (.active, nil):
            guard payerPersonId != nil, !canClaimPayer else { throw FamilyNotebookError.invalidValue }
        case (.paused, .noPayer):
            guard payerPersonId == nil, role == .member, !canClaimPayer || !nominationPending else {
                throw FamilyNotebookError.invalidValue
            }
        case (.paused, .payerPlusUnverified):
            guard payerPersonId != nil, !canClaimPayer else { throw FamilyNotebookError.invalidValue }
        default: throw FamilyNotebookError.invalidValue
        }
        return self
    }
}

enum FamilyNotebookCollection: String, Codable, CaseIterable, Hashable, Sendable {
    case cat, weight, medication, vaccination, meal, visit, visitEntry, handoff, handoffMeal
}

enum FamilyNotebookField: String, Codable, CaseIterable, Hashable, Sendable {
    // Old clients reject this unknown field before applying the packet. A
    // shared removal must never look like deletion of someone's personal cat.
    case sharingEnded
    case representativePhoto
    case farewellDay, adoptionDay
    /// 11/15: the cat's place in the family's order (an integer). Unknown to
    /// older apps, which keep it as an opaque operation, as with adoptionDay.
    case position
    case name, sex, neutered, birthday, coat, marks, microchip, indoorOnly
    case conditions, allergyStatus, allergyText, specialDiet, water, litter, temperament
    case vetName, vetPhone, vetNote, measuredOn, grams, medicationName, dose, schedule
    case startedOn, endedOn, note, kind, givenOn, nextDueOn, time, food, amount, order
    case catName, observations, questions, completedAt, text, capturedAt, writtenAt
    case doctorNote, prescription, nextVisitOn
    case recipient, period, request, usualFood, meals, toilet, handling, important
    case callWhen, healthStatus, healthDetails
}

extension FamilyNotebookField {
    /// Fields an older app does not know. Received, they stay opaque until a
    /// store promotes them; on disk they stay in the old reader's opaque array.
    static let compatibility: Set<FamilyNotebookField> = [.adoptionDay, .position, .representativePhoto]
    /// The family's order of cats: 0 first. Ties are broken by the cat's ID.
    static let positionRange = 0...100_000
}

enum FamilyNotebookValue: Codable, Equatable, Sendable {
    case text(String), integer(Int), decimal(Double), date(Date), day(String), clear
}

/// One operation keeps the date and its approximate flag together in a conflict.
struct FamilyNotebookAdoptionDate: Codable, Equatable, Sendable {
    let day: String
    let isApproximate: Bool
    var value: FamilyNotebookValue { .text(day + (isApproximate ? "|1" : "|0")) }
    static func decode(_ value: FamilyNotebookValue) throws -> Self? {
        if value == .clear { return nil }
        guard case .text(let text) = value else { throw FamilyNotebookError.invalidValue }
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, FamilyNotebookCore.validDay(String(parts[0])),
              parts[1] == "0" || parts[1] == "1" else { throw FamilyNotebookError.invalidValue }
        return .init(day: String(parts[0]), isApproximate: parts[1] == "1")
    }
}

struct FamilyNotebookTarget: Codable, Hashable, Sendable {
    let familyCatID: UUID
    let collection: FamilyNotebookCollection
    let recordID: UUID?
    let parentRecordID: UUID?
    // A nil field deletes the entire cat or stable record ID. Clear is a value,
    // not a tombstone: users can fill that field again with an explicit new edit.
    let field: FamilyNotebookField?

    init(familyCatID: UUID, collection: FamilyNotebookCollection = .cat,
         recordID: UUID? = nil, parentRecordID: UUID? = nil, field: FamilyNotebookField?) {
        self.familyCatID = familyCatID; self.collection = collection
        self.recordID = recordID; self.parentRecordID = parentRecordID; self.field = field
    }

    func removes(_ other: Self) -> Bool {
        guard (field == nil || field == .sharingEnded), familyCatID == other.familyCatID else { return false }
        if collection == .cat { return true }
        if collection == .visit, other.collection == .visitEntry, recordID == other.parentRecordID { return true }
        if collection == .handoff, other.collection == .handoffMeal, recordID == other.parentRecordID { return true }
        return collection == other.collection && recordID == other.recordID && parentRecordID == other.parentRecordID
    }
}

struct FamilyNotebookAuthor: Codable, Equatable, Sendable {
    let personID: String
    let displayName: String
}

/// 11/20: the name shown for who wrote something. A member whose name this
/// iPhone lost writes as `unnamed` (ProductionFamilyNotebookSharingService.author);
/// that word never hides a name the family already knows.
enum FamilyNotebookAuthorName {
    /// The members list's word for a member without a known name.
    static let unnamed = "家族の人"

    /// `author`'s own name, unless it is `unnamed`: then the newest other name
    /// of their writing, then the name the family's admission gave (`known`).
    static func shown(_ author: FamilyNotebookAuthor, operations: [FamilyNotebookOperation],
                      known: [String: String] = [:]) -> String {
        guard author.displayName == unnamed else { return author.displayName }
        if let real = operations.filter({ $0.author.personID == author.personID && $0.author.displayName != unnamed })
            .max(by: { $0.version < $1.version }) {
            return real.author.displayName
        }
        if let name = known[author.personID], !name.isEmpty, name != unnamed { return name }
        return NSLocalizedString(unnamed, comment: "")
    }

    static func shownAuthor(_ author: FamilyNotebookAuthor, operations: [FamilyNotebookOperation],
                            known: [String: String] = [:]) -> FamilyNotebookAuthor {
        .init(personID: author.personID, displayName: shown(author, operations: operations, known: known))
    }
}

struct FamilyNotebookVersion: Codable, Equatable, Comparable, Sendable {
    let clock: UInt64
    let deviceID: String
    let operationID: UUID

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.clock != rhs.clock { return lhs.clock < rhs.clock }
        if lhs.deviceID != rhs.deviceID { return lhs.deviceID < rhs.deviceID }
        return lhs.operationID.uuidString < rhs.operationID.uuidString
    }
}

struct FamilyNotebookOperation: Codable, Equatable, Identifiable, Sendable {
    let familyID: UUID
    let target: FamilyNotebookTarget
    let value: FamilyNotebookValue?
    let version: FamilyNotebookVersion
    let author: FamilyNotebookAuthor
    // Display provenance only. Wall-clock time never selects the winner.
    let editedAt: Date
    let observedOperationIDs: [UUID]
    // Import provenance is separate from the importing person's edit time.
    let importedSourceEditedAt: Date?
    var id: UUID { version.operationID }

    init(familyID: UUID, target: FamilyNotebookTarget, value: FamilyNotebookValue?,
         version: FamilyNotebookVersion, author: FamilyNotebookAuthor, editedAt: Date,
         observedOperationIDs: [UUID] = [], importedSourceEditedAt: Date? = nil) {
        self.familyID = familyID; self.target = target; self.value = value
        self.version = version; self.author = author; self.editedAt = editedAt
        self.observedOperationIDs = observedOperationIDs
        self.importedSourceEditedAt = importedSourceEditedAt
    }
}

struct FamilyNotebookAcknowledgement: Codable, Equatable, Sendable {
    let familyID: UUID
    let operationID: UUID
    let version: FamilyNotebookVersion
}

enum FamilyNotebookStatus: String, Codable, Equatable, Sendable {
    case localSaved, pendingShared, shared, conflict
}

struct FamilyNotebookHistoryEntry: Equatable, Sendable {
    let operation: FamilyNotebookOperation
    let isConcurrentConflict: Bool
}

struct FamilyNotebookFieldState: Equatable, Sendable {
    let operation: FamilyNotebookOperation
    let status: FamilyNotebookStatus
    let history: [FamilyNotebookHistoryEntry]
    var isDeleted: Bool { operation.target.field == nil || operation.target.field == .sharingEnded }
}

// These IDs are local reconciliation aids. They are never part of Operation.
struct FamilyNotebookLocalMapping: Codable, Equatable, Sendable {
    let sourceKey: String
    let familyCatID: UUID
    let recordID: UUID?
    let profileID: UUID?
    let toolCatID: UUID?

    init(sourceKey: String, familyCatID: UUID, recordID: UUID? = nil,
         profileID: UUID? = nil, toolCatID: UUID? = nil) {
        self.sourceKey = sourceKey; self.familyCatID = familyCatID; self.recordID = recordID
        self.profileID = profileID; self.toolCatID = toolCatID
    }
}

struct FamilyNotebookImportEntry: Equatable, Sendable {
    let ledgerKey: String
    let target: FamilyNotebookTarget
    let value: FamilyNotebookValue?
    let editedAt: Date
    /// Local edit intent only, never part of the encrypted Operation DTO.
    /// Reconfirming an empty history must advance its causal answer even when
    /// the text is unchanged after a different (vaccination) target was edited.
    var reassertSameValue = false
}

struct FamilyNotebookImportPlan: Equatable, Sendable {
    let familyID: UUID
    let entries: [FamilyNotebookImportEntry]
    let mappings: [FamilyNotebookLocalMapping]
}

/// Private local decisions, never part of an encrypted operation or a roster.
/// A nil day revokes this person's consent; it does not erase other phones.
struct FamilyNotebookFarewellDecision: Codable, Equatable, Sendable {
    let actionID: UUID
    let previewID: UUID?
    let personID: String
    let familyCatID: UUID
    let day: String?
    let sharedOperationID: UUID?
    let decidedAt: Date
}

/// 11/18: why this iPhone stopped sharing a notebook. Only this iPhone's
/// own leaving or ending, or a newer admission, is final. A directory that
/// stopped listing the family (`family: null`) is not authenticated proof:
/// a server mistake must not end every member's notebook for good (TestFlight
/// 389, staging), so that end can come back (`mayResume`).
enum FamilyNotebookEndReason: String, Codable, Equatable, Sendable {
    /// This person left, acknowledged by the server.
    case left
    /// The payer ended the family, acknowledged by the server.
    case dissolved
    /// A newer admission (another family or generation) replaced this copy.
    case superseded
    /// The directory kept answering `family: null` across two checks apart in
    /// time (removal by the payer looks like this; so does a server mistake).
    case absentFromDirectory

    /// Whether the same family, listing this person and device again in a
    /// roster that verifies against this iPhone's pin, may reopen it. An end
    /// saved before 11/18 has no reason; it follows the same rule.
    static func mayResume(_ reason: Self?) -> Bool { reason == nil || reason == .absentFromDirectory }
}

struct FamilyNotebookSnapshot: Equatable, Sendable {
    let familyID: UUID
    let revision: UInt64
    let clock: UInt64
    let operations: [FamilyNotebookOperation]
    let mappings: [FamilyNotebookLocalMapping]
    let ledgerKeys: Set<String>
    let outbox: [FamilyNotebookOperation]
    let acknowledgements: [FamilyNotebookAcknowledgement]
    /// Local transmission boundary, not proof of a server-confirmed exit.
    let sharingEnded: Bool
    var farewellDecisions: [FamilyNotebookFarewellDecision] = []
    var opaqueOperations: [FamilyNotebookOpaqueOperation] = []
    /// Set only together with `sharingEnded` (nil: active, or ended before 11/18).
    var endedReason: FamilyNotebookEndReason? = nil
    /// 11/21: a mistaken end came back; 「この子のこと」 writing from this time
    /// on is taken in before the family's values are projected (nil: none).
    var endedEditsSince: Date? = nil
    var retainedOperationCount: Int { operations.count + opaqueOperations.count }

    var unsharedCatIDs: Set<UUID> {
        Set(operations.filter { $0.target.collection == .cat && $0.target.field == .sharingEnded }.map { $0.target.familyCatID })
    }
    /// Retain old mappings for history/consent, but never use them for new local writes.
    var activeMappings: [FamilyNotebookLocalMapping] {
        let ended = unsharedCatIDs
        return mappings.filter { !ended.contains($0.familyCatID) }
    }

    func fieldState(for target: FamilyNotebookTarget) -> FamilyNotebookFieldState? {
        FamilyNotebookCore.resolve(target: target, operations: operations,
                                   outboxIDs: Set(outbox.map(\.id)), acknowledgements: acknowledgements)
    }
}

enum FamilyNotebookCore {
    // No prune API: 90 days is a minimum, not permission to discard deletion
    // evidence. A checkpoint/re-bootstrap protocol does not exist in stage 1.
    static let minimumRetentionDays = 90

    static func validate(target: FamilyNotebookTarget, value: FamilyNotebookValue?) throws {
        guard (target.collection == .cat) == (target.recordID == nil),
              ([FamilyNotebookCollection.visitEntry, .handoffMeal].contains(target.collection)) == (target.parentRecordID != nil),
              target.recordID == nil || target.recordID != target.familyCatID,
              target.parentRecordID == nil || (target.parentRecordID != target.recordID && target.parentRecordID != target.familyCatID)
        else { throw FamilyNotebookError.invalidTarget }
        if target.field == .sharingEnded {
            guard target.collection == .cat, value == nil else { throw FamilyNotebookError.invalidTarget }
            return
        }
        guard let field = target.field else {
            guard value == nil else { throw FamilyNotebookError.invalidValue }; return
        }
        let allowed: Set<FamilyNotebookField>
        switch target.collection {
        case .cat: allowed = [.name, .sex, .neutered, .birthday, .adoptionDay, .coat, .marks, .microchip, .indoorOnly,
                              .conditions, .allergyStatus, .allergyText, .specialDiet, .water, .litter,
                              .temperament, .vetName, .vetPhone, .vetNote, .farewellDay, .position, .representativePhoto]
        case .weight: allowed = [.measuredOn, .grams]
        case .medication: allowed = [.medicationName, .dose, .schedule, .startedOn, .endedOn, .note]
        case .vaccination: allowed = [.kind, .givenOn, .nextDueOn]
        case .meal, .handoffMeal: allowed = [.time, .food, .amount, .order]
        case .visit: allowed = [.catName, .startedOn, .observations, .questions, .completedAt, .doctorNote, .prescription, .nextVisitOn]
        case .visitEntry: allowed = [.text, .capturedAt, .writtenAt, .grams, .measuredOn, .catName]
        case .handoff: allowed = [.recipient, .period, .request, .name, .catName, .usualFood, .water,
                                  .toilet, .handling, .important, .callWhen, .healthStatus, .healthDetails]
        }
        guard allowed.contains(field), let value else { throw FamilyNotebookError.invalidTarget }
        if value == .clear { return }
        if field == .representativePhoto {
            guard case .text(let reference) = value, reference.utf8.count <= 4096,
                  let data = reference.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
            else { throw FamilyNotebookError.invalidValue }
            return
        }
        if field == .adoptionDay { _ = try FamilyNotebookAdoptionDate.decode(value); return }
        let days: Set<FamilyNotebookField> = [.birthday, .measuredOn, .startedOn, .endedOn, .givenOn, .nextDueOn, .farewellDay, .nextVisitOn]
        let dates: Set<FamilyNotebookField> = [.completedAt, .capturedAt, .writtenAt]
        switch value {
        case .text(let text):
            if field == .doctorNote || field == .prescription {
                guard text.count <= 500 else { throw FamilyNotebookError.invalidValue }
            }
            guard !days.contains(field), !dates.contains(field), field != .grams, field != .order, field != .position,
                  text.utf8.count <= 65_536, !text.contains("\u{0000}") else { throw FamilyNotebookError.invalidValue }
        case .integer(let number):
            guard (field == .grams && (0...1_000_000).contains(number)) || (field == .order && (0...100_000).contains(number))
                    || (field == .position && FamilyNotebookField.positionRange.contains(number))
            else { throw FamilyNotebookError.invalidValue }
        case .decimal:
            // Reserved in the value algebra; no stage-1 field authorizes a decimal yet.
            throw FamilyNotebookError.invalidValue
        case .date(let date):
            guard date.timeIntervalSince1970.isFinite,
                  dates.contains(field) || (target.collection == .visit && field == .startedOn)
            else { throw FamilyNotebookError.invalidValue }
        case .day(let day):
            guard days.contains(field), validDay(day) else { throw FamilyNotebookError.invalidValue }
        case .clear: break
        }
    }

    static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func validate(_ operation: FamilyNotebookOperation) throws {
        try validate(target: operation.target, value: operation.value)
        guard operation.version.clock > 0, validIdentifier(operation.version.deviceID),
              operation.familyID != operation.target.familyCatID,
              operation.familyID != operation.target.recordID, operation.familyID != operation.target.parentRecordID,
              validIdentifier(operation.author.personID), validIdentifier(operation.author.displayName),
              operation.editedAt.timeIntervalSince1970.isFinite,
              operation.importedSourceEditedAt.map({ $0.timeIntervalSince1970.isFinite }) ?? true,
              Set(operation.observedOperationIDs).count == operation.observedOperationIDs.count,
              !operation.observedOperationIDs.contains(operation.id)
        else { throw FamilyNotebookError.invalidOperation }
    }

    static func merge(_ existing: [FamilyNotebookOperation], _ incoming: [FamilyNotebookOperation]) throws -> [FamilyNotebookOperation] {
        var byID: [UUID: FamilyNotebookOperation] = [:]
        var family: UUID?
        var records: [UUID: FamilyNotebookTarget] = [:]
        for operation in existing + incoming {
            try validate(operation)
            if let family, family != operation.familyID { throw FamilyNotebookError.familyMismatch }
            family = operation.familyID
            if let prior = byID[operation.id], prior != operation { throw FamilyNotebookError.operationCollision }
            if let recordID = operation.target.recordID {
                if let old = records[recordID], old.familyCatID != operation.target.familyCatID
                    || old.collection != operation.target.collection || old.parentRecordID != operation.target.parentRecordID {
                    throw FamilyNotebookError.invalidTarget
                }
                records[recordID] = operation.target
            }
            byID[operation.id] = operation
        }
        for operation in byID.values {
            if let parentID = operation.target.parentRecordID, let parent = records[parentID] {
                let expected: FamilyNotebookCollection = operation.target.collection == .visitEntry ? .visit : .handoff
                guard parent.familyCatID == operation.target.familyCatID, parent.collection == expected
                else { throw FamilyNotebookError.invalidTarget }
            }
            for id in operation.observedOperationIDs {
                if let observed = byID[id] {
                    guard (observed.target == operation.target || operation.target.removes(observed.target)),
                          observed.version.clock < operation.version.clock
                    else { throw FamilyNotebookError.invalidOperation }
                }
            }
        }
        let catIDs = Set(byID.values.map(\.target.familyCatID))
        guard Set(records.keys).isDisjoint(with: catIDs) else { throw FamilyNotebookError.invalidTarget }
        return byID.values.sorted { $0.version < $1.version }
    }

    /// New edits name the causal frontier, not a growing copy of every old ID.
    /// History remains intact and resolve follows these references transitively.
    static func observedFrontier(target: FamilyNotebookTarget, operations: [FamilyNotebookOperation]) -> [UUID] {
        let candidates = operations.filter { $0.target == target || target.removes($0.target) }
        let observed = Set(candidates.flatMap(\.observedOperationIDs))
        return candidates.filter { !observed.contains($0.id) }.sorted { $0.version < $1.version }.map(\.id)
    }

    static func resolve(target: FamilyNotebookTarget, operations: [FamilyNotebookOperation],
                        outboxIDs: Set<UUID> = [], acknowledgements: [FamilyNotebookAcknowledgement] = []) -> FamilyNotebookFieldState? {
        let candidates = operations.filter { $0.target == target || $0.target.removes(target) }
        let tombstones = candidates.filter { $0.target.field == nil || $0.target.field == .sharingEnded }
        guard let winner = (tombstones.isEmpty ? candidates : tombstones).max(by: { $0.version < $1.version }) else { return nil }
        let byID = Dictionary(operations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<UUID>(), remaining = winner.observedOperationIDs
        while let id = remaining.popLast() {
            if seen.insert(id).inserted, let observed = byID[id] { remaining += observed.observedOperationIDs }
        }
        let history = candidates.filter { $0.id != winner.id }.sorted { $0.version > $1.version }.map {
            FamilyNotebookHistoryEntry(operation: $0, isConcurrentConflict: !seen.contains($0.id) && $0.value != winner.value)
        }
        let status: FamilyNotebookStatus
        if history.contains(where: \.isConcurrentConflict) { status = .conflict }
        else if acknowledgements.contains(where: { $0.familyID == winner.familyID && $0.operationID == winner.id && $0.version == winner.version }) { status = .shared }
        else if outboxIDs.contains(winner.id) { status = .pendingShared }
        else { status = .localSaved }
        return .init(operation: winner, status: status, history: history)
    }

    fileprivate static func validDay(_ day: String) -> Bool {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              day.utf8.allSatisfy({ (48...57).contains($0) || $0 == 45 }),
              let year = Int(parts[0]), let month = Int(parts[1]), let value = Int(parts[2]), (1900...2200).contains(year)
        else { return false }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: value)) else { return false }
        let result = calendar.dateComponents([.year, .month, .day], from: date)
        return result.year == year && result.month == month && result.day == value
    }
}

/// A future operation is authenticated by Crypto before it reaches Store.
/// Keep the exact plaintext bytes, never project or put it in this client's outbox.
/// The identity header is the stable protocol boundary for future payloads.
struct FamilyNotebookOpaqueOperation: Codable, Equatable, Sendable {
    let plaintext: Data
    static func preserving(_ operation: FamilyNotebookOperation) throws -> Self {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.keyEncodingStrategy = .custom { path in
            let key = path.last!.stringValue
            return Key(key.hasSuffix("ID") ? String(key.dropLast(2)) + "Id" : key)
        }
        return .init(plaintext: try encoder.encode(operation))
    }
    struct Header: Decodable {
        struct Target: Decodable {
            let familyCatID: UUID
            let collection: String
            let recordID: UUID?
            let parentRecordID: UUID?
            let field: String?
        }
        let familyID: UUID
        let target: Target
        let version: FamilyNotebookVersion
        let author: FamilyNotebookAuthor
        let editedAt: Date
        let observedOperationIDs: [UUID]
        let importedSourceEditedAt: Date?
    }
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ value: String) { stringValue = value }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let key = path.last!.stringValue
            return Key(key.hasSuffix("Id") ? String(key.dropLast(2)) + "ID" : key)
        }
        return decoder
    }
    func header() throws -> Header {
        guard !plaintext.isEmpty, plaintext.count <= 1_048_548 else { throw FamilyNotebookError.invalidOperation }
        let h = try Self.decoder().decode(Header.self, from: plaintext)
        let t = h.target
        guard FamilyNotebookCore.validIdentifier(t.collection),
              t.field.map(FamilyNotebookCore.validIdentifier) ?? true,
              t.familyCatID != t.recordID, t.familyCatID != t.parentRecordID,
              t.recordID == nil || t.recordID != t.parentRecordID,
              h.familyID != t.recordID, h.familyID != t.parentRecordID else { throw FamilyNotebookError.invalidTarget }
        // Only validate common identity/causality here. Unknown semantics are
        // NOT authorized for application, deletion, projection or transmission.
        let common = FamilyNotebookOperation(familyID: h.familyID,
            target: .init(familyCatID: t.familyCatID, field: .name), value: .text(""),
            version: h.version, author: h.author, editedAt: h.editedAt,
            observedOperationIDs: h.observedOperationIDs, importedSourceEditedAt: h.importedSourceEditedAt)
        try FamilyNotebookCore.validate(common)
        return h
    }
}

enum FamilyNotebookReceivedOperation: Sendable {
    case known(FamilyNotebookOperation)
    case opaque(FamilyNotebookOpaqueOperation)

    static func decode(_ plaintext: Data, promoteAdoption: Bool = false) throws -> Self {
        let retained = FamilyNotebookOpaqueOperation(plaintext: plaintext)
        let header = try retained.header()
        guard let root = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
              let target = root["target"] as? [String: Any],
              let version = root["version"] as? [String: Any],
              let author = root["author"] as? [String: Any] else { throw FamilyNotebookError.invalidOperation }
        func extra(_ object: [String: Any], _ allowed: Set<String>) -> Bool {
            !Set(object.keys).isSubset(of: allowed)
        }
        let futureTarget = FamilyNotebookCollection(rawValue: header.target.collection) == nil
            || header.target.field.map { FamilyNotebookField(rawValue: $0) == nil } == true
        if let collection = FamilyNotebookCollection(rawValue: header.target.collection) {
            let fallback: FamilyNotebookField
            switch collection {
            case .cat: fallback = .name
            case .weight: fallback = .grams
            case .medication: fallback = .medicationName
            case .vaccination: fallback = .kind
            case .meal, .handoffMeal: fallback = .time
            case .visit: fallback = .observations
            case .visitEntry: fallback = .text
            case .handoff: fallback = .recipient
            }
            let field = header.target.field.map { FamilyNotebookField(rawValue: $0) ?? fallback }
            try FamilyNotebookCore.validate(target: .init(familyCatID: header.target.familyCatID, collection: collection,
                recordID: header.target.recordID, parentRecordID: header.target.parentRecordID, field: field),
                value: field == nil || field == .sharingEnded ? nil : .clear)
        }
        var futureValue = false
        var extendedValue = false
        if let value = root["value"], !(value is NSNull) {
            guard let object = value as? [String: Any], object.count == 1, let kind = object.keys.first,
                  FamilyNotebookCore.validIdentifier(kind), let body = object[kind] as? [String: Any]
            else { throw FamilyNotebookError.invalidValue }
            futureValue = !["text", "integer", "decimal", "date", "day", "clear"].contains(kind)
            if !futureValue {
                extendedValue = extra(body, kind == "clear" ? [] : ["_0"])
                let decoded = try FamilyNotebookOpaqueOperation.decoder().decode(FamilyNotebookValue.self,
                    from: JSONSerialization.data(withJSONObject: object))
                switch decoded {
                case .text(let text):
                    guard text.utf8.count <= 65_536, !text.contains("\u{0000}") else { throw FamilyNotebookError.invalidValue }
                case .date(let date):
                    guard date.timeIntervalSince1970.isFinite else { throw FamilyNotebookError.invalidValue }
                case .decimal(let number):
                    guard number.isFinite else { throw FamilyNotebookError.invalidValue }
                case .day(let day):
                    guard FamilyNotebookCore.validDay(day) else { throw FamilyNotebookError.invalidValue }
                default: break
                }
            }
        }
        if futureTarget || futureValue { return .opaque(retained) }
        // Never downgrade a malformed KNOWN operation to opaque on decode or
        // validation failure, even if an attacker adds an extension key.
        let operation = try FamilyNotebookOpaqueOperation.decoder().decode(FamilyNotebookOperation.self, from: plaintext)
        try FamilyNotebookCore.validate(operation)
        if extendedValue || extra(root, ["familyId", "target", "value", "version", "author", "editedAt", "observedOperationIDs", "importedSourceEditedAt"])
            || extra(target, ["familyCatId", "collection", "recordId", "parentRecordId", "field"])
            || extra(version, ["clock", "deviceId", "operationId"])
            || extra(author, ["personId", "displayName"]) { return .opaque(retained) }
        if let field = operation.target.field, FamilyNotebookField.compatibility.contains(field), !promoteAdoption {
            return .opaque(retained)
        }
        return .known(operation)
    }
}


enum FamilyNotebookRepresentativePhotoState: Equatable, Sendable {
    case empty
    case selected(selectionID: UUID)
    case preparing(selectionID: UUID)
    case sending(operationID: UUID)
    case delivered(assetID: UUID, revision: Int)
    case waitingForKeys
    case waitingForRetry(until: Date)
    case limited(reason: LimitReason, retryAt: Date?)
    case failed(Failure)
    case reported, hidden, unavailable, upgradeRequired
    enum LimitReason: String, Equatable, Sendable { case slots, daily, cleanup }
    enum Failure: String, Equatable, Sendable {
        case authentication, conflict, invalidPayload, tooLarge, network, storage, untrusted
    }
}
