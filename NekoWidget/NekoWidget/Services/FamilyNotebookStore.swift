import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// An opt-in, isolated local prototype. There is no singleton, network client,
// account lookup, Plus validation, encryption claim or automatic migration.
final class FamilyNotebookStore: @unchecked Sendable {
    typealias Writer = @Sendable (Data, URL) throws -> Void
    // Serialize reload + edit + commit across every instance in this process,
    // including different spellings of the same directory. No in-memory cache
    // can overwrite a newer committed state. Cross-process sync is future work.
    private static let transactionLock = NSLock()
    private let directory: URL
    private let stateURL: URL
    private let familyID: UUID
    private let deviceID: String
    private let write: Writer
    var localDirectory: URL { directory }
    var localDeviceID: String { deviceID }

    struct State: Codable, Equatable {
        var schemaVersion = 1
        var familyID: UUID
        var revision: UInt64 = 0
        var clock: UInt64 = 0
        var operations: [FamilyNotebookOperation] = []
        var outboxIDs: Set<UUID> = []
        var acknowledgements: [FamilyNotebookAcknowledgement] = []
        var mappings: [FamilyNotebookLocalMapping] = []
        var ledgerKeys: Set<String> = []
        // Absent in the original schema. Ending participation uses schema 2
        // so an older app refuses to reopen it as an active sharing outbox.
        var sharingEnded: Bool?
        var farewellDecisions: [FamilyNotebookFarewellDecision]?
        var opaqueOperations: [FamilyNotebookOpaqueOperation]?
        // 11/18: absent before; an older reader ignores it.
        var endedReason: FamilyNotebookEndReason?
        // 11/21: absent before; an older reader ignores both. When sharing
        // ended (kept while it stays ended), and after a mistaken end came
        // back, from when 「この子のこと」 may hold writing the notebook never
        // got (FamilyNotebookCatCareBridge.editsWhileEnded), until it is taken in.
        var endedAt: Date?
        var endedEditsSince: Date?
        // Runtime only. On disk these stay in the old reader's opaque array.
        var adoptionPlaintexts: [UUID: Data] = [:]
        static let pendingAdoptionPrefix = "compat-adoption-v1:pending:"
        static let acknowledgedAdoptionPrefix = "compat-adoption-v1:ack:"
        // 11/15: the order of cats. Its own prefixes: a reader that knows only
        // adoptionDay checks that no adoption key is left over after opening.
        static let pendingPositionPrefix = "compat-position-v1:pending:"
        static let acknowledgedPositionPrefix = "compat-position-v1:ack:"
        static func compatPrefixes(_ field: FamilyNotebookField?) -> (pending: String, acknowledged: String) {
            if field == .representativePhoto { return ("compat-photo-v1:pending:", "compat-photo-v1:ack:") }
            return field == .position ? (pendingPositionPrefix, acknowledgedPositionPrefix) : (pendingAdoptionPrefix, acknowledgedAdoptionPrefix)
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, familyID, revision, clock, operations, outboxIDs
            case acknowledgements, mappings, ledgerKeys, sharingEnded, farewellDecisions, opaqueOperations, endedReason
            case endedAt, endedEditsSince
        }

        // Backup fingerprints compare encoded bytes. Set iteration order can
        // change on decoding the same state, so serialize only these unordered
        // collections in a stable order. Keep operation/history order intact.
        func encode(to encoder: Encoder) throws {
            let adoption = operations.filter { $0.target.field.map { FamilyNotebookField.compatibility.contains($0) } == true }
            let adoptionIDs = Set(adoption.map(\.id))
            var retained = opaqueOperations ?? []
            var ledger = ledgerKeys
            for operation in adoption {
                let prefixes = Self.compatPrefixes(operation.target.field)
                retained.append(try adoptionPlaintexts[operation.id].map(FamilyNotebookOpaqueOperation.init(plaintext:))
                    ?? FamilyNotebookOpaqueOperation.preserving(operation))
                if outboxIDs.contains(operation.id) { ledger.insert(prefixes.pending + operation.id.uuidString) }
                if acknowledgements.contains(where: { $0.operationID == operation.id }) {
                    ledger.insert(prefixes.acknowledged + operation.id.uuidString)
                }
            }
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(adoption.isEmpty ? schemaVersion : 3, forKey: .schemaVersion)
            try values.encode(familyID, forKey: .familyID)
            try values.encode(revision, forKey: .revision)
            try values.encode(clock, forKey: .clock)
            try values.encode(operations.filter { !adoptionIDs.contains($0.id) }, forKey: .operations)
            try values.encode(outboxIDs.subtracting(adoptionIDs).sorted { $0.uuidString < $1.uuidString }, forKey: .outboxIDs)
            try values.encode(acknowledgements.filter { !adoptionIDs.contains($0.operationID) }, forKey: .acknowledgements)
            try values.encode(mappings, forKey: .mappings)
            try values.encode(ledger.sorted(), forKey: .ledgerKeys)
            try values.encodeIfPresent(sharingEnded, forKey: .sharingEnded)
            try values.encodeIfPresent(farewellDecisions, forKey: .farewellDecisions)
            try values.encodeIfPresent(retained.isEmpty ? opaqueOperations : retained, forKey: .opaqueOperations)
            try values.encodeIfPresent(endedReason, forKey: .endedReason)
            try values.encodeIfPresent(endedAt, forKey: .endedAt)
            try values.encodeIfPresent(endedEditsSince, forKey: .endedEditsSince)
        }

        func promotingAdoptionOperations() throws -> State {
            var state = self
            var remaining: [FamilyNotebookOpaqueOperation] = []
            for retained in state.opaqueOperations ?? [] {
                if case .known(let operation) = try FamilyNotebookReceivedOperation.decode(retained.plaintext, promoteAdoption: true),
                   operation.target.field.map { FamilyNotebookField.compatibility.contains($0) } == true {
                    state.operations = try FamilyNotebookCore.merge(state.operations, [operation])
                    state.adoptionPlaintexts[operation.id] = retained.plaintext
                    let prefixes = State.compatPrefixes(operation.target.field)
                    let pending = prefixes.pending + operation.id.uuidString
                    let acknowledged = prefixes.acknowledged + operation.id.uuidString
                    guard !(state.ledgerKeys.contains(pending) && state.ledgerKeys.contains(acknowledged)) else {
                        throw FamilyNotebookError.corruptStorage
                    }
                    if state.ledgerKeys.remove(pending) != nil { state.outboxIDs.insert(operation.id) }
                    if state.ledgerKeys.remove(acknowledged) != nil {
                        state.acknowledgements.append(.init(familyID: familyID, operationID: operation.id, version: operation.version))
                    }
                } else { remaining.append(retained) }
            }
            state.opaqueOperations = remaining.isEmpty ? nil : remaining
            guard !state.ledgerKeys.contains(where: { key in
                [State.pendingAdoptionPrefix, State.acknowledgedAdoptionPrefix, State.pendingPositionPrefix,
                 State.acknowledgedPositionPrefix].contains { key.hasPrefix($0) } })
            else { throw FamilyNotebookError.corruptStorage }
            try FamilyNotebookStore.validate(state, familyID: familyID)
            return state
        }

        var snapshot: FamilyNotebookSnapshot {
            .init(familyID: familyID, revision: revision, clock: clock, operations: operations,
                  mappings: mappings, ledgerKeys: ledgerKeys, outbox: operations.filter { outboxIDs.contains($0.id) },
                  acknowledgements: acknowledgements, sharingEnded: sharingEnded == true,
                  farewellDecisions: farewellDecisions ?? [], opaqueOperations: opaqueOperations ?? [],
                  endedReason: sharingEnded == true ? endedReason : nil,
                  endedEditsSince: sharingEnded == true ? nil : endedEditsSince)
        }
    }

    init(directory: URL, familyID: UUID, deviceID: String,
         write: @escaping Writer = { data, url in try FamilyNotebookStore.secureWrite(data, to: url) }) throws {
        guard directory.isFileURL, directory.path.hasPrefix("/"), FamilyNotebookCore.validIdentifier(deviceID)
        else { throw FamilyNotebookError.unsafePath }
        // Resolve an existing ancestor before restoring the missing suffix.
        // Resolving a not-yet-created full path is not a reliable way to turn
        // Apple's /var alias into /private/var.
        self.directory = try Self.canonicalDirectory(directory)
        self.stateURL = self.directory.appendingPathComponent("family-notebook.json")
        self.familyID = familyID; self.deviceID = deviceID; self.write = write
        // Validate any existing original before permitting an edit. Never
        // quarantine, reset, replace or delete an unreadable/unknown version.
        _ = try snapshot()
    }

    func snapshot() throws -> FamilyNotebookSnapshot {
        Self.transactionLock.lock(); defer { Self.transactionLock.unlock() }
        return try load().snapshot
    }

    func pendingOperations() throws -> [FamilyNotebookOperation] {
        let current = try snapshot()
        guard !current.sharingEnded else { return [] }
        // Keep superseded edits in the durable history, but do not start a
        // new transmission of them after this cat's sharing has ended.
        let ended = current.unsharedCatIDs
        return current.outbox.filter { !ended.contains($0.target.familyCatID) || $0.target.field == .sharingEnded }
    }

    /// Preserve the complete notebook, including its unsent operations. No
    /// transport or membership claim is made by this local prototype boundary.
    /// The first reason is kept: a later end never turns a final one into one
    /// that may come back (or the other way round).
    @discardableResult
    func endSharing(reason: FamilyNotebookEndReason) throws -> FamilyNotebookSnapshot {
        try transaction { state in
            if state.sharingEnded != true { state.endedReason = reason; state.endedAt = Date() }
            state.schemaVersion = state.opaqueOperations?.isEmpty == false ? 3 : 2
            state.sharingEnded = true
        }
        return try snapshot()
    }

    /// 11/18: reopen a copy that ended only because the directory stopped
    /// listing the family (or ended before reasons were kept). The caller has
    /// verified the family again (the same family and admission, a roster
    /// listing this device). History, mappings and acknowledgements stay.
    /// 11/21: so does what was waiting to be sent: the end was a mistake, and
    /// those edits are this person's writing (they used to stay unsent for
    /// good). Nothing was queued while it was ended.
    @discardableResult
    func resumeSharingAfterUnconfirmedEnd() throws -> FamilyNotebookSnapshot {
        try transaction { state in
            guard state.sharingEnded == true, FamilyNotebookEndReason.mayResume(state.endedReason)
            else { throw FamilyNotebookError.sharingEnded }
            state.sharingEnded = nil; state.endedReason = nil
            state.schemaVersion = state.opaqueOperations?.isEmpty == false ? 3 : 1
            // 11/21: 「この子のこと」 was saved on its own meanwhile; from the
            // end on, what differs is taken in before the family's values are
            // put over it (recordEditsWhileEnded). Ended before this was kept:
            // no lower bound (only writing newer than the family's counts).
            let since = state.endedAt ?? .distantPast
            state.endedEditsSince = min(state.endedEditsSince ?? since, since)
            state.endedAt = nil
        }
        return try snapshot()
    }

    /// 11/21: the writing 「この子のこと」 got while this copy was ended by
    /// mistake (`plan`, from FamilyNotebookCatCareBridge.editsWhileEnded),
    /// as normal edits with their own edit times, and the mark of that period
    /// goes in the same transaction. nil: nothing could be worked out, the
    /// mark goes (the family's values are projected as before).
    func recordEditsWhileEnded(_ plan: FamilyNotebookImportPlan?, author: FamilyNotebookAuthor) throws {
        if let plan {
            guard !plan.entries.contains(where: { $0.target.field == .farewellDay }) else { throw FamilyNotebookError.consentRequired }
        }
        try transaction { state in
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            guard state.endedEditsSince != nil else { return }
            if let plan { try applyLocal(plan, author: author, state: &state) }
            state.endedEditsSince = nil
        }
    }

    /// 11/15: which cat of this iPhone a family cat is (nil: none). Only the
    /// local mapping changes: no operation, no outbox, nothing is sent.
    @discardableResult
    func setLocalProfile(_ profile: UUID?, forFamilyCat cat: UUID) throws -> FamilyNotebookSnapshot {
        try transaction { state in
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            state.mappings = try Self.mappings(setting: profile, for: cat, in: state.snapshot)
        }
        return try snapshot()
    }

    /// The mapping list with only this family cat's local profile changed.
    /// Refuses a removed cat and a profile that is another family cat's.
    static func mappings(setting profile: UUID?, for cat: UUID,
                         in snapshot: FamilyNotebookSnapshot) throws -> [FamilyNotebookLocalMapping] {
        let current = snapshot.activeMappings.filter { $0.familyCatID == cat && $0.recordID == nil && $0.toolCatID != nil }
        guard !snapshot.sharingEnded, !snapshot.unsharedCatIDs.contains(cat), current.count == 1,
              profile != cat else { throw FamilyNotebookError.mappingConflict }
        if let profile, snapshot.activeMappings.contains(where: {
            $0.recordID == nil && $0.familyCatID != cat && ($0.profileID == profile || $0.toolCatID == profile)
        }) { throw FamilyNotebookError.mappingConflict }
        return snapshot.mappings.map { mapping in
            guard mapping == current[0] else { return mapping }
            return FamilyNotebookLocalMapping(sourceKey: mapping.sourceKey, familyCatID: mapping.familyCatID,
                                              recordID: nil, profileID: profile, toolCatID: mapping.toolCatID)
        }
    }

    @discardableResult
    func edit(target: FamilyNotebookTarget, value: FamilyNotebookValue?, author: FamilyNotebookAuthor,
              editedAt: Date = Date(), enqueue: Bool = true, expectedRevision: UInt64? = nil) throws -> FamilyNotebookOperation {
        guard target.field != .farewellDay else { throw FamilyNotebookError.consentRequired }
        return try transaction(expectedRevision: expectedRevision) { state in
            let operation = try makeOperation(state: state, target: target, value: value, author: author, editedAt: editedAt)
            state.operations = try FamilyNotebookCore.merge(state.operations, [operation])
            state.clock = operation.version.clock
            if enqueue && state.sharingEnded != true { state.outboxIDs.insert(operation.id) }
            return operation
        }
    }

    // Simulation seam only: the future authenticated/decrypted receiver must
    /// One local save becomes one durable notebook transaction before a tool
    /// projects it. A failed tool-file write can be recovered from this copy.
    func applyLocalChanges(_ plan: FamilyNotebookImportPlan, author: FamilyNotebookAuthor) throws {
        guard !plan.entries.contains(where: { $0.target.field == .farewellDay }) else { throw FamilyNotebookError.consentRequired }
        try transaction { state in
            guard plan.familyID == familyID else { throw FamilyNotebookError.familyMismatch }
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            try applyLocal(plan, author: author, state: &state)
        }
    }

    private func applyLocal(_ plan: FamilyNotebookImportPlan, author: FamilyNotebookAuthor, state: inout State) throws {
        guard plan.familyID == familyID else { throw FamilyNotebookError.familyMismatch }
        for mapping in plan.mappings {
            if state.mappings.contains(mapping) { continue }
            if let old = state.snapshot.activeMappings.first(where: { $0.sourceKey == mapping.sourceKey }) {
                guard old == mapping else { throw FamilyNotebookError.mappingConflict }
            } else { state.mappings.append(mapping) }
        }
        for entry in plan.entries {
            try FamilyNotebookCore.validate(target: entry.target, value: entry.value)
            if state.operations.contains(where: { $0.target.removes(entry.target) }) { continue }
            let current = state.snapshot.fieldState(for: entry.target)
            if let current, current.operation.value == entry.value,
               !entry.reassertSameValue || entry.editedAt <= current.operation.editedAt { continue }
            let operation = try makeOperation(state: state, target: entry.target, value: entry.value,
                author: author, editedAt: entry.editedAt)
            state.operations = try FamilyNotebookCore.merge(state.operations, [operation])
            state.clock = operation.version.clock; state.outboxIDs.insert(operation.id)
        }
    }

    // The authenticated/decrypted receiver establishes provenance before merge.
    // establish membership and provenance before calling a merge layer.
    @discardableResult
    func receive(_ operations: [FamilyNotebookOperation], expectedRevision: UInt64? = nil) throws -> FamilyNotebookSnapshot {
        try transaction(expectedRevision: expectedRevision) { state in
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            guard operations.allSatisfy({ $0.familyID == familyID }) else { throw FamilyNotebookError.familyMismatch }
            state.operations = try FamilyNotebookCore.merge(state.operations, operations)
            state.clock = max(state.clock, operations.map(\.version.clock).max() ?? 0)
        }
        return try snapshot()
    }

    /// One atomic page commit, including future payloads. Cursor is written by
    /// Sync only after this succeeds. Unknown payloads never enter the outbox.
    func receiveRetaining(_ incoming: [FamilyNotebookReceivedOperation]) throws {
        try transaction { state in
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            var known: [FamilyNotebookOperation] = []
            var opaque = state.opaqueOperations ?? []
            for item in incoming {
                switch item {
                case .known(let operation): known.append(operation)
                case .opaque(let operation):
                    let h = try operation.header()
                    guard h.familyID == familyID else { throw FamilyNotebookError.familyMismatch }
                    if case .known(let decoded) = try FamilyNotebookReceivedOperation.decode(operation.plaintext, promoteAdoption: true),
                       decoded.target.field.map { FamilyNotebookField.compatibility.contains($0) } == true {
                        if let old = state.adoptionPlaintexts[decoded.id], old != operation.plaintext {
                            throw FamilyNotebookError.operationCollision
                        }
                        known.append(decoded); state.adoptionPlaintexts[decoded.id] = operation.plaintext
                        continue
                    }
                    if let old = try opaque.first(where: { try $0.header().version.operationID == h.version.operationID }) {
                        guard old == operation else { throw FamilyNotebookError.operationCollision }
                    } else { opaque.append(operation) }
                    state.clock = max(state.clock, h.version.clock)
                }
            }
            guard known.allSatisfy({ $0.familyID == familyID }) else { throw FamilyNotebookError.familyMismatch }
            state.operations = try FamilyNotebookCore.merge(state.operations, known)
            state.clock = max(state.clock, known.map(\.version.clock).max() ?? 0)
            if !opaque.isEmpty { state.opaqueOperations = opaque; state.schemaVersion = 3 }
            try reassertNewerOwnEdits(touching: known, state: &state)
        }
    }

    /// 11/21: an edit of this iPhone made without seeing another one (offline)
    /// lost to it only because the other iPhone had seen more of the notebook
    /// (a higher clock), even when it was the older edit, and the tools took
    /// the older value without a word. Now this iPhone, and only it (the
    /// author of the newer edit), writes its value again as an edit that has
    /// seen both, so every iPhone settles on the newer one by the usual rule.
    /// The order of merge itself is unchanged (wall time never picks a winner
    /// there); equal times leave it to that order. Both values stay in history.
    ///
    /// 11/21 (点検): an imported value is as new as its source's date, not the
    /// moment it was copied in (Store.applyImport keeps both), so a copy of
    /// old writing never wins over a newer edit. One target that cannot be
    /// written again is skipped: it never stops the rest of what was received.
    private func reassertNewerOwnEdits(touching incoming: [FamilyNotebookOperation], state: inout State) throws {
        func written(_ operation: FamilyNotebookOperation) -> Date { operation.importedSourceEditedAt ?? operation.editedAt }
        let targets = Set(incoming.filter { $0.version.deviceID != deviceID }.map(\.target))
        for target in targets {
            guard let field = target.field, ![FamilyNotebookField.sharingEnded, .farewellDay, .representativePhoto].contains(field),
                  let current = state.snapshot.fieldState(for: target), !current.isDeleted,
                  current.operation.version.deviceID != deviceID,
                  let own = current.history.filter({ $0.operation.version.deviceID == deviceID })
                      .max(by: { $0.operation.version < $1.operation.version }),
                  own.isConcurrentConflict, written(own.operation) > written(current.operation),
                  let value = own.operation.value else { continue }
            do {
                let again = try makeOperation(state: state, target: target, value: value, author: own.operation.author,
                                              editedAt: own.operation.editedAt,
                                              importedSourceEditedAt: own.operation.importedSourceEditedAt)
                state.operations = try FamilyNotebookCore.merge(state.operations, [again])
                state.clock = again.version.clock; state.outboxIDs.insert(again.id)
            } catch { continue }
        }
    }

    // This models a matching receipt; it does not assert that a server exists
    // or that a Plus/member/cryptographic check has been implemented.
    @discardableResult
    func acknowledge(_ acknowledgement: FamilyNotebookAcknowledgement) throws -> FamilyNotebookSnapshot {
        try transaction { state in
            guard acknowledgement.familyID == familyID else { throw FamilyNotebookError.familyMismatch }
            guard let operation = state.operations.first(where: { $0.id == acknowledgement.operationID }),
                  operation.version == acknowledgement.version else { throw FamilyNotebookError.invalidAcknowledgement }
            if !state.acknowledgements.contains(acknowledgement) { state.acknowledgements.append(acknowledgement) }
            state.outboxIDs.remove(operation.id)
        }
        return try snapshot()
    }

    @discardableResult
    func enqueue(operationID: UUID) throws -> FamilyNotebookSnapshot {
        try transaction { state in
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            guard let operation = state.operations.first(where: { $0.id == operationID }) else { throw FamilyNotebookError.invalidOperation }
            guard Self.farewellSendAllowed(operation, state) else { throw FamilyNotebookError.consentRequired }
            if !state.acknowledgements.contains(where: { $0.operationID == operation.id && $0.version == operation.version }) {
                state.outboxIDs.insert(operationID)
            }
        }
        return try snapshot()
    }

    @discardableResult
    func applyImport(_ plan: FamilyNotebookImportPlan, author: FamilyNotebookAuthor, now: Date = Date()) throws -> FamilyNotebookSnapshot {
        guard !plan.entries.contains(where: { $0.target.field == .farewellDay }) else { throw FamilyNotebookError.consentRequired }
        try transaction { state in
            guard plan.familyID == familyID else { throw FamilyNotebookError.familyMismatch }
            guard now.timeIntervalSince1970.isFinite,
                  Set(plan.entries.map(\.ledgerKey)).count == plan.entries.count else { throw FamilyNotebookError.invalidValue }
            for mapping in plan.mappings {
                if state.mappings.contains(mapping) { continue }
                guard FamilyNotebookCore.validIdentifier(mapping.sourceKey) else { throw FamilyNotebookError.invalidValue }
                if let old = state.snapshot.activeMappings.first(where: { $0.sourceKey == mapping.sourceKey }) {
                    guard old == mapping else { throw FamilyNotebookError.mappingConflict }
                } else { state.mappings.append(mapping) }
            }
            // Tombstones first ensure source deletion suppresses all source
            // fields independent of input order. Never replace existing data.
            let entries = plan.entries.sorted { ($0.target.field == nil ? 0 : 1, $0.ledgerKey) < ($1.target.field == nil ? 0 : 1, $1.ledgerKey) }
            for entry in entries {
                guard FamilyNotebookCore.validIdentifier(entry.ledgerKey) else { throw FamilyNotebookError.invalidValue }
                try FamilyNotebookCore.validate(target: entry.target, value: entry.value)
                guard entry.editedAt.timeIntervalSince1970.isFinite else { throw FamilyNotebookError.invalidValue }
                if state.ledgerKeys.contains(entry.ledgerKey) { continue }
                let alreadyPresent = state.operations.contains { operation in
                    operation.target == entry.target || operation.target.removes(entry.target)
                        || (entry.target.field == nil && entry.target.removes(operation.target))
                }
                if !alreadyPresent {
                    let operation = try makeOperation(state: state, target: entry.target, value: entry.value,
                                                      author: author, editedAt: now, importedSourceEditedAt: entry.editedAt)
                    state.operations.append(operation)
                    state.clock = operation.version.clock
                    if state.sharingEnded != true { state.outboxIDs.insert(operation.id) }
                }
                state.ledgerKeys.insert(entry.ledgerKey)
            }
        }
        return try snapshot()
    }

    func farewellDecision(actionID: UUID) throws -> FamilyNotebookFarewellDecision? {
        try snapshot().farewellDecisions.first { $0.actionID == actionID }
    }

    @discardableResult
    func consentFarewell(cat: UUID, day: String, author: FamilyNotebookAuthor, previewID: UUID,
                         expectedSharedOperationID: UUID?, actionID: UUID, now: Date = Date()) throws -> FamilyNotebookFarewellDecision {
        try transaction { state in
            if let prior = state.farewellDecisions?.first(where: { $0.actionID == actionID }) {
                guard prior.personID == author.personID, prior.familyCatID == cat, prior.day == day,
                      prior.previewID == previewID else { throw FamilyNotebookError.consentOperationConflict }
                return prior
            }
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            guard state.mappings.contains(where: { $0.recordID == nil && $0.familyCatID == cat }) else { throw FamilyNotebookError.mappingConflict }
            let target = FamilyNotebookTarget(familyCatID: cat, field: .farewellDay)
            guard state.snapshot.fieldState(for: target)?.operation.id == expectedSharedOperationID else { throw FamilyNotebookError.staleConsent }
            let operation = try makeOperation(state: state, target: target, value: .day(day), author: author, editedAt: now)
            // Superseded, unacknowledged values remain in the local history but
            // are never sent just because a new day was confirmed.
            Self.cancelFarewellOutbox(cat: cat, person: author.personID, state: &state)
            state.operations = try FamilyNotebookCore.merge(state.operations, [operation])
            state.clock = operation.version.clock; state.outboxIDs.insert(operation.id)
            let decision = FamilyNotebookFarewellDecision(actionID: actionID, previewID: previewID, personID: author.personID,
                familyCatID: cat, day: day, sharedOperationID: operation.id, decidedAt: now)
            state.farewellDecisions = (state.farewellDecisions ?? []) + [decision]
            return decision
        }
    }

    @discardableResult
    func revokeFarewell(cat: UUID, author: FamilyNotebookAuthor, actionID: UUID, now: Date = Date()) throws -> FamilyNotebookFarewellDecision {
        try transaction { state in
            if let prior = state.farewellDecisions?.first(where: { $0.actionID == actionID }) {
                guard prior.personID == author.personID, prior.familyCatID == cat, prior.day == nil,
                      prior.previewID == nil else { throw FamilyNotebookError.consentOperationConflict }
                return prior
            }
            guard state.sharingEnded != true else { throw FamilyNotebookError.sharingEnded }
            guard state.mappings.contains(where: { $0.recordID == nil && $0.familyCatID == cat }) else { throw FamilyNotebookError.mappingConflict }
            let target = FamilyNotebookTarget(familyCatID: cat, field: .farewellDay)
            let current = state.snapshot.fieldState(for: target)
            let prior = state.farewellDecisions?.last { $0.familyCatID == cat && $0.personID == author.personID }
            let previousClear = prior?.day == nil ? prior?.sharedOperationID : nil
            let keepClearPending = previousClear.map { state.outboxIDs.contains($0) } ?? false
            Self.cancelFarewellOutbox(cat: cat, person: author.personID, state: &state)
            if let previousClear, keepClearPending { state.outboxIDs.insert(previousClear) }
            var clearedID = previousClear
            // Another person's newer date is not this person's consent to revoke.
            if let prior, prior.day != nil, current?.operation.id == prior.sharedOperationID, current?.isDeleted == false {
                let clear = try makeOperation(state: state, target: target, value: .clear, author: author, editedAt: now)
                state.operations = try FamilyNotebookCore.merge(state.operations, [clear]); state.clock = clear.version.clock
                state.outboxIDs.insert(clear.id); clearedID = clear.id
            }
            let decision = FamilyNotebookFarewellDecision(actionID: actionID, previewID: nil, personID: author.personID,
                familyCatID: cat, day: nil, sharedOperationID: clearedID, decidedAt: now)
            state.farewellDecisions = (state.farewellDecisions ?? []) + [decision]
            return decision
        }
    }

    private static func cancelFarewellOutbox(cat: UUID, person: String, state: inout State) {
        let ids = state.operations.filter { $0.target.familyCatID == cat && $0.target.field == .farewellDay && $0.author.personID == person }.map(\.id)
        state.outboxIDs.subtract(ids)
    }
    private static func farewellSendAllowed(_ operation: FamilyNotebookOperation, _ state: State) -> Bool {
        guard operation.target.field == .farewellDay else { return true }
        return state.farewellDecisions?.last(where: {
            $0.familyCatID == operation.target.familyCatID && $0.personID == operation.author.personID
        })?.sharedOperationID == operation.id
    }

    private func makeOperation(state: State, target: FamilyNotebookTarget, value: FamilyNotebookValue?,
                               author: FamilyNotebookAuthor, editedAt: Date, importedSourceEditedAt: Date? = nil) throws -> FamilyNotebookOperation {
        guard !state.operations.contains(where: { $0.target.removes(target) }) else { throw FamilyNotebookError.deletedTarget }
        guard state.clock < UInt64.max else { throw FamilyNotebookError.clockOverflow }
        let result = FamilyNotebookOperation(familyID: familyID, target: target, value: value,
            version: .init(clock: state.clock + 1, deviceID: deviceID, operationID: UUID()),
            author: author, editedAt: editedAt,
            observedOperationIDs: FamilyNotebookCore.observedFrontier(target: target, operations: state.operations),
            importedSourceEditedAt: importedSourceEditedAt)
        try FamilyNotebookCore.validate(result)
        return result
    }

    private func transaction<T>(expectedRevision: UInt64? = nil, _ body: (inout State) throws -> T) throws -> T {
        let (result, wrote) = try lockedTransaction(expectedRevision: expectedRevision, body)
        // 11/16: told only after both locks are released. The family sync (an
        // actor, off the main thread) writes here too; a listener that waits
        // for the main thread while this thread holds the locks, and a main
        // thread waiting for them, stopped the app for good.
        #if os(iOS)
        if wrote { AppRecordDataset.committed(stateURL) }
        #endif
        return result
    }

    private func lockedTransaction<T>(expectedRevision: UInt64?, _ body: (inout State) throws -> T) throws -> (T, Bool) {
        #if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        #endif
        Self.transactionLock.lock(); defer { Self.transactionLock.unlock() }
        let original = try load()
        if let expectedRevision, original.revision != expectedRevision { throw FamilyNotebookError.staleRevision }
        var next = original
        let result = try body(&next)
        guard next != original else { return (result, false) }
        guard original.revision < UInt64.max else { throw FamilyNotebookError.clockOverflow }
        next.revision = original.revision + 1
        try Self.validate(next, familyID: familyID)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(next)
        // A writer must either throw before commit (preserve the old file),
        // or commit atomically and return. Production uses that contract.
        try write(bytes, stateURL)
        return (result, true)
    }

    private func load() throws -> State {
        try checkPath()
        let bytes: Data
        do { bytes = try Data(contentsOf: stateURL) }
        catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                return State(familyID: familyID)
            }
            throw FamilyNotebookError.storageUnavailable
        }
        struct Header: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: bytes) else { throw FamilyNotebookError.corruptStorage }
        guard [1, 2, 3].contains(header.schemaVersion) else { throw FamilyNotebookError.unsupportedSchema }
        var state: State
        do { state = try decoder.decode(State.self, from: bytes) }
        catch { throw FamilyNotebookError.corruptStorage }
        try Self.validate(state, familyID: familyID)
        return try state.promotingAdoptionOperations()
    }

    static func validate(_ state: State, familyID: UUID) throws {
        guard [1, 2, 3].contains(state.schemaVersion) else { throw FamilyNotebookError.unsupportedSchema }
        guard (state.schemaVersion == 1 && state.sharingEnded == nil)
                || (state.schemaVersion == 2 && state.sharingEnded == true)
                || state.schemaVersion == 3
        else { throw FamilyNotebookError.corruptStorage }
        guard state.endedReason == nil || state.sharingEnded == true else { throw FamilyNotebookError.corruptStorage }
        guard state.familyID == familyID, state.operations.allSatisfy({ $0.familyID == familyID })
        else { throw FamilyNotebookError.familyMismatch }
        let opaque = state.opaqueOperations ?? []
        guard opaque.isEmpty || state.schemaVersion == 3 else { throw FamilyNotebookError.corruptStorage }
        var opaqueIDs = Set<UUID>()
        let knownIDs = Set(state.operations.map(\.id))
        for retained in opaque {
            let h = try retained.header()
            guard h.familyID == familyID, h.version.clock <= state.clock,
                  opaqueIDs.insert(h.version.operationID).inserted,
                  !knownIDs.contains(h.version.operationID) else { throw FamilyNotebookError.operationCollision }
        }
        let operations = try FamilyNotebookCore.merge([], state.operations)
        let activeMappings = state.snapshot.activeMappings
        guard operations.count == state.operations.count, state.clock >= (operations.map(\.version.clock).max() ?? 0),
              Set(activeMappings.map(\.sourceKey)).count == activeMappings.count,
              Set(state.mappings.map { $0.familyCatID.uuidString + ":" + $0.sourceKey }).count == state.mappings.count,
              state.mappings.allSatisfy({ FamilyNotebookCore.validIdentifier($0.sourceKey) }),
              state.ledgerKeys.allSatisfy(FamilyNotebookCore.validIdentifier),
              Set(state.acknowledgements.map(\.operationID)).count == state.acknowledgements.count,
              state.outboxIDs.isSubset(of: Set(operations.map(\.id))) else { throw FamilyNotebookError.corruptStorage }
        for acknowledgement in state.acknowledgements {
            guard acknowledgement.familyID == familyID,
                  operations.contains(where: { $0.id == acknowledgement.operationID && $0.version == acknowledgement.version }),
                  !state.outboxIDs.contains(acknowledgement.operationID) else { throw FamilyNotebookError.corruptStorage }
        }
        for mapping in state.mappings {
            guard mapping.familyCatID != familyID,
                  mapping.familyCatID != mapping.profileID, mapping.familyCatID != mapping.toolCatID,
                  mapping.recordID == nil || (mapping.recordID != mapping.familyCatID && mapping.recordID != familyID),
                  mapping.recordID == nil || (mapping.profileID == nil && mapping.toolCatID == nil)
            else { throw FamilyNotebookError.mappingConflict }
        }
        // Historical links must be well-formed too, but only active links
        // own local IDs. Keep each kind of ID in its own namespace.
        func register(_ id: UUID?, for cat: UUID, in owners: inout [UUID: UUID]) throws {
            guard let id else { return }
            if let owner = owners.updateValue(cat, forKey: id), owner != cat {
                throw FamilyNotebookError.mappingConflict
            }
        }
        var profiles: [UUID: UUID] = [:]
        var tools: [UUID: UUID] = [:]
        var records: [UUID: UUID] = [:]
        for mapping in activeMappings {
            try register(mapping.profileID, for: mapping.familyCatID, in: &profiles)
            try register(mapping.toolCatID, for: mapping.familyCatID, in: &tools)
            try register(mapping.recordID, for: mapping.familyCatID, in: &records)
        }
        let decisions = state.farewellDecisions ?? []
        guard Set(decisions.map(\.actionID)).count == decisions.count else { throw FamilyNotebookError.corruptStorage }
        for decision in decisions {
            guard FamilyNotebookCore.validIdentifier(decision.personID), decision.decidedAt.timeIntervalSince1970.isFinite,
                  state.mappings.contains(where: { $0.familyCatID == decision.familyCatID && $0.recordID == nil }),
                  (decision.day == nil) == (decision.previewID == nil) else { throw FamilyNotebookError.corruptStorage }
            if let id = decision.sharedOperationID {
                guard let operation = state.operations.first(where: { $0.id == id }),
                      operation.author.personID == decision.personID,
                      operation.target == FamilyNotebookTarget(familyCatID: decision.familyCatID, field: .farewellDay),
                      operation.value == (decision.day.map(FamilyNotebookValue.day) ?? .clear) else { throw FamilyNotebookError.corruptStorage }
            } else if decision.day != nil { throw FamilyNotebookError.corruptStorage }
        }
        guard state.operations.filter({ state.outboxIDs.contains($0.id) }).allSatisfy({ Self.farewellSendAllowed($0, state) }) else {
            throw FamilyNotebookError.consentRequired
        }
    }

    private func checkPath() throws {
        var current = stateURL
        var isStateFile = true
        while current.path != "/" && !current.path.isEmpty {
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: current.path)
                guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else { throw FamilyNotebookError.unsafePath }
                if isStateFile {
                    guard attributes[.type] as? FileAttributeType == .typeRegular else { throw FamilyNotebookError.unsafePath }
                } else {
                    guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw FamilyNotebookError.unsafePath }
                }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
                // Only missing components are allowed; all existing ancestors
                // are still inspected before treating state as uninitialized.
            }
            isStateFile = false
            current = current.deletingLastPathComponent()
        }
    }

    private static func canonicalDirectory(_ requested: URL) throws -> URL {
        var existing = requested.standardizedFileURL
        var missing: [String] = []
        while true {
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: existing.path)
                let type = attributes[.type] as? FileAttributeType
                // System ancestor aliases are resolved below. A supplied
                // directory that itself is a link remains outside the contract.
                guard type == .typeDirectory || (type == .typeSymbolicLink && !missing.isEmpty)
                else { throw FamilyNotebookError.unsafePath }
                // Foundation URL normalization can strip /private again on
                // Apple platforms. Keep the physical path returned by realpath
                // so the subsequent ancestor checks do not encounter /var.
#if canImport(Darwin) || canImport(Glibc)
                guard let physical = realpath(existing.path, nil) else { throw FamilyNotebookError.storageUnavailable }
                defer { free(physical) }
                var canonical = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
#else
                throw FamilyNotebookError.storageUnavailable
#endif
                let resolved = try FileManager.default.attributesOfItem(atPath: canonical.path)
                guard resolved[.type] as? FileAttributeType == .typeDirectory else { throw FamilyNotebookError.unsafePath }
                for component in missing.reversed() {
                    canonical.appendPathComponent(component, isDirectory: true)
                }
                return canonical
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
                // Only ENOENT-style errors mean an uncreated component.
                // Access failures and every other error propagate unchanged.
                guard existing.path != "/", !existing.lastPathComponent.isEmpty else { throw error }
                missing.append(existing.lastPathComponent)
                existing.deleteLastPathComponent()
            }
        }
    }

    static func secureWrite(_ data: Data, to url: URL) throws {
#if canImport(Darwin)
        try SharingSecureFile.write(data, to: url)
#else
        // The app is iOS-only. Non-Apple fixtures must provide an explicit
        // writer rather than silently claiming unavailable file protection.
        throw FamilyNotebookError.storageUnavailable
#endif
    }
}
