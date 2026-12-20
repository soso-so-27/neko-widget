import Foundation

private enum Failure: Error { case check(String), injectedWrite }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw Failure.check(message) }
}
private func rejects(_ message: String, _ action: () throws -> Void) throws {
    do { try action() } catch { return }
    throw Failure.check(message)
}

private final class Writer: @unchecked Sendable {
    var fail = false
    func write(_ data: Data, _ url: URL) throws {
        if fail { throw Failure.injectedWrite }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

@main
struct VerifyFamilyNotebook {
    static let family = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    static let cat = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    static let a = FamilyNotebookAuthor(personID: "person-a", displayName: "あめ")
    static let b = FamilyNotebookAuthor(personID: "person-b", displayName: "むぎ")
    static let day = Date(timeIntervalSince1970: 1_792_992_000)
    static var name: FamilyNotebookTarget { .init(familyCatID: cat, field: .name) }
    static var water: FamilyNotebookTarget { .init(familyCatID: cat, field: .water) }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("family-notebook-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try convergence(root.appendingPathComponent("convergence"))
        try newerOfflineEdit(root.appendingPathComponent("newer-offline"))
        try deletion(root.appendingPathComponent("deletion"))
        try acknowledgements(root.appendingPathComponent("ack"))
        try persistence(root.appendingPathComponent("persistence"))
        try mappingOwnership(root.appendingPathComponent("mapping-ownership"))
        try participationEnd(root.appendingPathComponent("participation-end"))
        try endReasons(root.appendingPathComponent("end-reasons"))
        try payerStateContract()
        try boundaries(root.appendingPathComponent("boundaries"))
        try farewellConsent(root.appendingPathComponent("farewell"))
        try backup(root.appendingPathComponent("backup"))
        try backupByteStability(root.appendingPathComponent("backup-stability"))
        print("Family notebook: convergence, offline restart, conflicts, tombstones, ACK, persistence and retained exit checks passed")
    }

    private static func mappingOwnership(_ path: URL) throws {
        typealias Link = FamilyNotebookLocalMapping
        let other = UUID(), local = UUID(), tool = UUID()
        let old = Link(sourceKey: "old", familyCatID: cat, profileID: local, toolCatID: tool)
        let next = Link(sourceKey: "next", familyCatID: other, profileID: local)
        let record = Link(sourceKey: "record", familyCatID: cat, recordID: local)
        var state = FamilyNotebookStore.State(familyID: family)
        func verify(_ links: [Link], _ expected: FamilyNotebookError? = nil) throws {
            var candidate = state
            candidate.mappings = links
            do {
                try FamilyNotebookStore.validate(candidate, familyID: family)
                try check(expected == nil, "accepted conflicting mappings")
            } catch let error as FamilyNotebookError {
                try check(expected == error, "unexpected mapping error \(error)")
            }
        }
        try verify([old, next], .mappingConflict)
        try verify([Link(sourceKey: "tool", familyCatID: other, toolCatID: tool), old], .mappingConflict)
        try verify([record, Link(sourceKey: "other", familyCatID: other, recordID: local)], .mappingConflict)
        try verify([old, record, Link(sourceKey: "alias", familyCatID: cat, profileID: local),
                    Link(sourceKey: "separate", familyCatID: other, toolCatID: local)])
        let reuse = Link(sourceKey: "old", familyCatID: other, profileID: local)
        try verify([old, reuse], .corruptStorage)
        state.schemaVersion = 2
        state.sharingEnded = true
        try verify([old, next], .mappingConflict)

        let deleted = try store(path.appendingPathComponent("deletion"), "device-a")
        let deletion = try deleted.edit(target: .init(familyCatID: cat, field: nil), value: nil, author: a)
        state = FamilyNotebookStore.State(familyID: family, clock: deletion.version.clock, operations: [deletion])
        try verify([old, next], .mappingConflict)

        let live = try store(path, "device-a")
        try live.applyLocalChanges(.init(familyID: family, entries: [], mappings: [old]), author: a)
        let file = path.appendingPathComponent("family-notebook.json")
        let original = try Data(contentsOf: file)
        do {
            try live.applyLocalChanges(.init(familyID: family, entries: [], mappings: [next]), author: a)
            throw Failure.check("accepted another cat's local profile")
        } catch FamilyNotebookError.mappingConflict {}
        try check(try Data(contentsOf: file) == original, "conflict must preserve original bytes")
        _ = try live.edit(target: .init(familyCatID: cat, field: .sharingEnded), value: nil, author: a)
        state = try JSONDecoder().decode(FamilyNotebookStore.State.self, from: Data(contentsOf: file))
        try verify([old, reuse])
        try verify([reuse, old])
        try verify([old, old], .corruptStorage)
        try verify([Link(sourceKey: "bad", familyCatID: cat, recordID: local, profileID: tool)], .mappingConflict)
        try live.applyLocalChanges(.init(familyID: family, entries: [], mappings: [reuse]), author: a)
        let reopened = try store(path, "device-b").snapshot()
        try check(reopened.mappings == [old, reuse] && reopened.activeMappings == [reuse], "retain old links as history only")
    }

    private static func backupByteStability(_ path: URL) throws {
        let live = try store(path, "device-a")
        for index in 0..<16 {
            _ = try live.edit(target: water, value: .text("synthetic-\(index)"), author: a)
        }
        let original = try Data(contentsOf: path.appendingPathComponent("family-notebook.json"))
        var state = try JSONDecoder().decode(FamilyNotebookStore.State.self, from: original)
        state.ledgerKeys = Set((0..<16).map { "synthetic-ledger-\($0)" })
        let manifest = FamilyNotebookBackup.Manifest(copies: [.init(id: UUID(), state: state)])
        let baseline = try FamilyNotebookBackup.encode(manifest)
        for _ in 0..<64 {
            let decoded = try FamilyNotebookBackup.decode(baseline)
            try check(decoded.copies[0].state == state, "backup round trip preserves all state")
            let encoded = try FamilyNotebookBackup.encode(decoded)
            try check(encoded == baseline, "unchanged backup must keep identical fingerprint bytes")
        }
        var legacy = try JSONSerialization.jsonObject(with: baseline) as! [String: Any]
        var copies = legacy["copies"] as! [[String: Any]]
        var legacyState = copies[0]["state"] as! [String: Any]
        legacyState["outboxIDs"] = Array((legacyState["outboxIDs"] as! [String]).reversed())
        legacyState["ledgerKeys"] = Array((legacyState["ledgerKeys"] as! [String]).reversed())
        copies[0]["state"] = legacyState; legacy["copies"] = copies
        let oldOrder = try FamilyNotebookBackup.decode(JSONSerialization.data(withJSONObject: legacy))
        try check(oldOrder.copies[0].state == state, "legacy unordered arrays remain readable")
        try check(try FamilyNotebookBackup.encode(oldOrder) == baseline, "legacy order canonicalizes without losing state")
        for count in [0, 1] {
            var small = manifest
            small.copies[0].state.outboxIDs = Set(state.outboxIDs.prefix(count))
            small.copies[0].state.ledgerKeys = Set(state.ledgerKeys.prefix(count))
            let bytes = try FamilyNotebookBackup.encode(small)
            try check(try FamilyNotebookBackup.encode(FamilyNotebookBackup.decode(bytes)) == bytes, "empty and single-entry sets stay stable")
        }
        var edited = manifest
        edited.copies[0].state.ledgerKeys.insert("new-synthetic-ledger")
        try check(try FamilyNotebookBackup.encode(edited) != baseline, "actual ledger change still changes fingerprint bytes")
        edited = manifest
        edited.copies[0].state.outboxIDs.remove(state.outboxIDs.first!)
        try check(try FamilyNotebookBackup.encode(edited) != baseline, "outbox acknowledgement still changes fingerprint bytes")
        edited = manifest
        edited.copies[0].state.operations.reverse()
        try check(try FamilyNotebookBackup.encode(edited) != baseline, "operation order is preserved, not normalized")
        try check(try Data(contentsOf: path.appendingPathComponent("family-notebook.json")) == original, "stability check leaves source untouched")
    }

    private static func backup(_ path: URL) throws {
        let live = try store(path, "device-a")
        _ = try live.edit(target: name, value: .text("あめ"), author: a)
        _ = try live.edit(target: water, value: .text("まだ送っていない内容"), author: a)
        let original = try Data(contentsOf: path.appendingPathComponent("family-notebook.json"))
        let state = try JSONDecoder().decode(FamilyNotebookStore.State.self, from: original)
        let id = UUID()
        let bytes = try FamilyNotebookBackup.encode(.init(copies: [.init(id: id, state: state)]))
        let restored = try FamilyNotebookBackup.decode(FamilyNotebookBackup.restored(bytes))
        try check(restored.copies.count == 1 && restored.copies[0].id != id, "restored copy has independent identity")
        let copy = restored.copies[0]
        let again = try FamilyNotebookBackup.decode(FamilyNotebookBackup.restored(FamilyNotebookBackup.encode(restored)))
        try check(again.copies[0].id == copy.id, "repeated restoration does not multiply retained copies")
        try check(copy.state.operations == state.operations && copy.state.outboxIDs == state.outboxIDs, "unsent text and history retained")
        try check(copy.state.sharingEnded == true && copy.state.schemaVersion == 2, "restoration cannot resume sharing")
        let dest = path.appendingPathComponent("private-copy")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        try JSONEncoder().encode(copy.state).write(to: dest.appendingPathComponent("family-notebook.json"))
        let opened = try store(dest, "device-b")
        try check(try opened.pendingOperations().isEmpty, "restored outbox cannot be sent")
        try check(try Data(contentsOf: path.appendingPathComponent("family-notebook.json")) == original, "source untouched")
        let support = path.appendingPathComponent("new-container/Library/Application Support")
        let relative = String(repeating: "a", count: 43) + "/notebooks/" + family.uuidString + "/1"
        let binding = try FamilyNotebookLocalBinding(directory: support.appendingPathComponent("FamilyNotebook-v1/" + relative),
            support: support, familyID: family, deviceID: "device-a", author: a)
        let encoded = try JSONEncoder().encode(binding)
        try check(!String(decoding: encoded, as: UTF8.self).contains(support.path), "binding has no absolute container path")
        let relocated = path.appendingPathComponent("other-container/Library/Application Support")
        try check(try binding.directory(support: relocated).path.hasPrefix(relocated.path + "/"), "binding follows the current container")
        let defaults = UserDefaults(suiteName: "notebook-backup-" + UUID().uuidString)!
        defer { defaults.removeObject(forKey: FamilyNotebookLocalBinding.key); defaults.removeObject(forKey: FamilyNotebookLocalBinding.legacyKey) }
        let legacy: [String:Any] = ["directory":support.appendingPathComponent("FamilyNotebook-v1/" + relative).absoluteString,
            "familyID":family.uuidString,"deviceID":"device-a","author":["personID":a.personID,"displayName":a.displayName]]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: FamilyNotebookLocalBinding.legacyKey)
        let migrated = try FamilyNotebookLocalBinding.load(support: relocated, defaults: defaults)
        try check(migrated?.relativeDirectory == relative, "old relocated absolute reference migrates")
        try rejects("binding rejects paths outside owned scope") {
            _ = try FamilyNotebookLocalBinding(directory: path, support: support, familyID: family, deviceID: "device-a", author: a)
        }
        var object = try JSONSerialization.jsonObject(with: encoded) as! [String:Any]
        object["relativeDirectory"] = "../outside/notebooks/" + family.uuidString + "/1"
        let invalid = try JSONDecoder().decode(FamilyNotebookLocalBinding.self, from: JSONSerialization.data(withJSONObject: object))
        try rejects("decoded traversal is rejected") { _ = try invalid.directory(support: support) }
    }

    private static func farewellConsent(_ path: URL) throws {
        let writer = Writer(), local = try store(path, "device-a", writer: writer), tool = UUID(), profile = UUID()
        let target = FamilyNotebookTarget(familyCatID: cat, field: .farewellDay)
        let mapping = FamilyNotebookLocalMapping(sourceKey: "cat-local", familyCatID: cat, profileID: profile, toolCatID: tool)
        let plan = FamilyNotebookImportPlan(familyID: family, entries: [
            .init(ledgerKey: "farewell-private", target: target, value: .day("2026-10-28"), editedAt: day)
        ], mappings: [mapping])
        try rejects("generic edit cannot grant consent") { _ = try local.edit(target: target, value: .day("2026-10-28"), author: a) }
        try rejects("import cannot grant consent") { _ = try local.applyImport(plan, author: a) }
        try rejects("automatic delta cannot grant consent") { try local.applyLocalChanges(plan, author: a) }
        try check(try local.snapshot().operations.isEmpty, "no private date persisted before consent")
        try local.applyLocalChanges(.init(familyID: family, entries: [], mappings: [mapping]), author: a)
        let action = UUID(), preview = UUID()
        writer.fail = true
        try rejects("failed atomic consent") {
            try local.consentFarewell(cat: cat, day: "2026-10-28", author: a, previewID: preview,
                expectedSharedOperationID: nil, actionID: action)
        }
        writer.fail = false
        try check(try local.snapshot().farewellDecisions.isEmpty && local.pendingOperations().isEmpty, "failed write saves neither decision nor send")
        let first = try local.consentFarewell(cat: cat, day: "2026-10-28", author: a, previewID: preview,
            expectedSharedOperationID: nil, actionID: action)
        let firstOp = try local.pendingOperations()[0]
        let reopened = try store(path, "device-a")
        try check(try reopened.farewellDecision(actionID: action) == first, "durable exact decision")
        try check(try reopened.consentFarewell(cat: cat, day: "2026-10-28", author: a, previewID: preview,
            expectedSharedOperationID: nil, actionID: action) == first, "same action is idempotent after restart")
        try rejects("action ID cannot change day") {
            try reopened.consentFarewell(cat: cat, day: "2026-10-29", author: a, previewID: preview,
                expectedSharedOperationID: firstOp.id, actionID: action)
        }
        try rejects("another cat needs its own mapping and consent") {
            try reopened.consentFarewell(cat: UUID(), day: "2026-10-28", author: a, previewID: UUID(), expectedSharedOperationID: nil, actionID: UUID())
        }
        try rejects("stale preview does not replace a date") {
            try reopened.consentFarewell(cat: cat, day: "2026-10-29", author: a, previewID: UUID(), expectedSharedOperationID: nil, actionID: UUID())
        }
        let revoked = try reopened.revokeFarewell(cat: cat, author: a, actionID: UUID())
        try check(try !reopened.pendingOperations().contains(where: { $0.id == firstOp.id }), "unsent date canceled")
        try check(try reopened.pendingOperations().map(\.value) == [.clear], "only removal remains pending")
        _ = try reopened.revokeFarewell(cat: cat, author: a, actionID: UUID())
        try check(try reopened.pendingOperations().map(\.id) == [revoked.sharedOperationID!], "repeated revoke keeps pending removal")
        try rejects("revoked history cannot be re-enqueued") { _ = try reopened.enqueue(operationID: firstOp.id) }
        _ = try reopened.consentFarewell(cat: cat, day: "2026-10-28", author: a, previewID: preview,
            expectedSharedOperationID: nil, actionID: action)
        try check(try reopened.pendingOperations().map(\.value) == [.clear], "retry old consent never reactivates it")
        _ = try reopened.consentFarewell(cat: cat, day: "2026-10-29", author: a, previewID: UUID(),
            expectedSharedOperationID: revoked.sharedOperationID, actionID: UUID())
        let other = try store(path.appendingPathComponent("other"), "device-b")
        try other.applyLocalChanges(.init(familyID: family, entries: [], mappings: [mapping]), author: b)
        _ = try other.receive(reopened.snapshot().operations)
        try other.consentFarewell(cat: cat, day: "2026-10-27", author: b, previewID: UUID(),
            expectedSharedOperationID: other.snapshot().fieldState(for: target)?.operation.id, actionID: UUID())
        _ = try reopened.receive(other.pendingOperations())
        _ = try reopened.revokeFarewell(cat: cat, author: a, actionID: UUID())
        try check(try reopened.snapshot().fieldState(for: target)?.operation.value == .day("2026-10-27"), "revocation preserves another person's newer date")
        try check(try reopened.pendingOperations().isEmpty, "old own date not sent after another member wins")
        try check(try reopened.snapshot().operations.contains(firstOp), "history is retained, not falsely recalled")
        _ = try reopened.endSharing(reason: .left)
        try rejects("ended participation cannot consent") {
            try reopened.consentFarewell(cat: cat, day: "2026-10-29", author: a, previewID: UUID(), expectedSharedOperationID: nil, actionID: UUID())
        }
        let json = "{\"\(profile.uuidString)\":{\"year\":2026,\"month\":10,\"day\":28}}"
        try check(try FamilyNotebookPrivateFarewell.day(json: json, toolCatID: tool, profileID: profile) == "2026-10-28", "read exact mapped private date")
        try check(try FamilyNotebookPrivateFarewell.day(json: json, toolCatID: UUID(), profileID: UUID()) == nil, "no name-based private cat matching")
        try rejects("malformed local source is not an empty date") { _ = try FamilyNotebookPrivateFarewell.day(json: "broken", toolCatID: tool, profileID: profile) }
        let ambiguous = "{\"\(profile.uuidString)\":{\"year\":2026,\"month\":10,\"day\":28},\"tool-\(tool.uuidString)\":{\"year\":2026,\"month\":10,\"day\":29}}"
        try rejects("different aliases require reconfirming source") { _ = try FamilyNotebookPrivateFarewell.day(json: ambiguous, toolCatID: tool, profileID: profile) }
        print("Farewell: pre-consent send blocked, atomic failure, exact retry, revocation, other author, retained history and private ID mapping passed")
    }

    private static func payerStateContract() throws {
        let base: [String: Any] = ["schemaVersion": 1, "familyId": "family-fixture", "generation": 3,
            "sharingStatus": "paused", "pauseReason": "no_payer", "payerPersonId": NSNull(),
            "role": "member", "nominationPending": false, "canClaimPayer": true,
            "canRemoveMember": false, "canDissolve": false]
        func read(_ changes: [String: Any] = [:], family: String = "family-fixture",
                  person: String = "person-a", minimum: Int64 = 3) throws -> FamilyNotebookPayerState {
            let body = base.merging(changes) { _, new in new }
            return try JSONDecoder().decode(FamilyNotebookPayerState.self,
                from: JSONSerialization.data(withJSONObject: body))
                .validated(family: family, person: person, minimumGeneration: minimum)
        }
        let absent = try read()
        try check(absent.pauseReason == .noPayer && absent.canClaimPayer && !absent.canDissolve,
                  "absent payer is paused without local administrative authority")
        let active: [String: Any] = ["sharingStatus": "active", "pauseReason": NSNull(),
            "payerPersonId": "person-a", "role": "payer", "canClaimPayer": false,
            "canRemoveMember": true, "canDissolve": true]
        try check(try read(active).role == .payer, "confirmed payer state")
        let winnerElsewhere = active.merging(["role": "member", "canRemoveMember": false, "canDissolve": false]) { _, new in new }
        try check(try read(winnerElsewhere, person: "person-b").role == .member,
                  "another Plus member stays an ordinary member")
        let paused = active.merging(["sharingStatus": "paused", "pauseReason": "payer_plus_unverified"]) { _, new in new }
        try check(try read(paused).canDissolve, "temporary Plus uncertainty does not vacate payer role")
        _ = try read(["nominationPending": true, "canClaimPayer": false])
        let invalid: [[String: Any]] = [
            ["sharingStatus": "active"], ["role": "payer"], ["canDissolve": true],
            ["nominationPending": true], ["payerPersonId": "person-b"], ["generation": 0],
            ["schemaVersion": 2], ["pauseReason": "new_unknown_reason"]
        ]
        for change in invalid {
            try rejects("inconsistent or unknown payer state") { _ = try read(change) }
        }
        try rejects("cross-family state") { _ = try read(family: "other-family") }
        try rejects("stale generation") { _ = try read(minimum: 4) }
        try rejects("other person's payer authority") { _ = try read(active, person: "person-b") }
    }

    /// 11/18 (TestFlight 389): only an end without proof (`family: null`, or
    /// one saved before reasons were kept) can be reopened, and reopening never
    /// sends what was waiting by itself. Leaving, ending and a newer admission stay final.
    private static func endReasons(_ root: URL) throws {
        func prepared(_ folder: String) throws -> (FamilyNotebookStore, FamilyNotebookOperation, FamilyNotebookOperation) {
            let value = try store(root.appendingPathComponent(folder), "device-a")
            let sent = try value.edit(target: water, value: .text("届いた"), author: a, editedAt: day)
            _ = try value.acknowledge(.init(familyID: family, operationID: sent.id, version: sent.version))
            let queued = try value.edit(target: name, value: .text("送る前"), author: a, editedAt: day)
            return (value, sent, queued)
        }
        for reason in [FamilyNotebookEndReason.left, .dissolved, .superseded] {
            let (value, _, _) = try prepared("final-" + reason.rawValue)
            let ended = try value.endSharing(reason: reason)
            try check(ended.endedReason == reason && !FamilyNotebookEndReason.mayResume(reason), "final end is recorded: " + reason.rawValue)
            try rejects("final end cannot reopen: " + reason.rawValue) { _ = try value.resumeSharingAfterUnconfirmedEnd() }
            try check(try store(root.appendingPathComponent("final-" + reason.rawValue), "device-a").snapshot() == ended,
                      "refused reopening leaves the ended copy as it was: " + reason.rawValue)
            try check(try value.endSharing(reason: .absentFromDirectory).endedReason == reason,
                      "a later end never turns a final end into one that may come back")
        }
        let (active, _, _) = try prepared("active")
        try rejects("an active notebook has nothing to reopen") { _ = try active.resumeSharingAfterUnconfirmedEnd() }
        try check(try active.snapshot().endedReason == nil, "an active notebook has no end reason")

        let (absent, sent, queued) = try prepared("absent")
        let before = try absent.snapshot()
        let ended = try absent.endSharing(reason: .absentFromDirectory)
        try check(ended.endedReason == .absentFromDirectory && ended.outbox.map(\.id) == [queued.id], "absence end keeps the queued edit")
        let reopenedFile = try store(root.appendingPathComponent("absent"), "device-a")
        try check(try reopenedFile.snapshot().endedReason == .absentFromDirectory, "the end reason survives restart")
        let resumed = try reopenedFile.resumeSharingAfterUnconfirmedEnd()
        try check(!resumed.sharingEnded && resumed.endedReason == nil, "absence end reopens")
        try check(resumed.operations == before.operations && resumed.mappings == before.mappings
                  && resumed.acknowledgements == before.acknowledgements && resumed.clock == before.clock,
                  "reopening keeps history, links, receipts and clock")
        try check(resumed.acknowledgements.contains { $0.operationID == sent.id }, "reopening keeps what was confirmed")
        try check(resumed.outbox.map(\.id) == [queued.id] && (try reopenedFile.pendingOperations().map(\.id)) == [queued.id],
                  "reopening keeps what was waiting to be sent (11/21)")
        struct Header: Decodable { let schemaVersion: Int }
        try check(try JSONDecoder().decode(Header.self, from: Data(contentsOf: root.appendingPathComponent("absent/family-notebook.json"))).schemaVersion == 1,
                  "a reopened notebook is an active schema-1 file again")
        // 11/21 (1121r): from the end on, what 「この子のこと」 got is taken in
        // once (recordEditsWhileEnded), and the mark goes with it.
        try check(ended.endedEditsSince == nil && resumed.endedEditsSince != nil && resumed.endedEditsSince! <= Date(),
                  "a reopened copy marks from when it ended")
        try reopenedFile.recordEditsWhileEnded(.init(familyID: family, entries: [.init(ledgerKey: "while-ended",
            target: name, value: .text("終わっている間に"), editedAt: day.addingTimeInterval(60))], mappings: []), author: a)
        let taken = try reopenedFile.snapshot()
        try check(taken.endedEditsSince == nil && taken.fieldState(for: name)?.operation.value == .text("終わっている間に")
                  && taken.outbox.count == 2, "the writing while ended goes in as a normal edit, once")
        try reopenedFile.recordEditsWhileEnded(.init(familyID: family, entries: [.init(ledgerKey: "again",
            target: name, value: .text("二度目"), editedAt: day.addingTimeInterval(90))], mappings: []), author: a)
        try check(try reopenedFile.snapshot() == taken, "without the mark nothing more is taken in")
        let fresh = try reopenedFile.edit(target: water, value: .text("戻ってから"), author: a, editedAt: day)
        try check(try reopenedFile.pendingOperations().map(\.id).count == 3 && reopenedFile.pendingOperations().first?.id == queued.id
                  && reopenedFile.pendingOperations().last?.id == fresh.id, "new writing after reopening is sent")

        // Ended before 11/18: no reason saved. The same rule as an absence end.
        let (legacy, _, _) = try prepared("legacy")
        _ = try legacy.endSharing(reason: .left)
        let file = root.appendingPathComponent("legacy/family-notebook.json")
        var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        try check(raw["endedReason"] as? String == "left", "the reason is saved beside the end")
        raw.removeValue(forKey: "endedReason")
        try JSONSerialization.data(withJSONObject: raw, options: .sortedKeys).write(to: file)
        let old = try store(root.appendingPathComponent("legacy"), "device-a")
        try check(try old.snapshot().sharingEnded && old.snapshot().endedReason == nil, "an end saved without a reason still reads")
        try check(try !old.resumeSharingAfterUnconfirmedEnd().sharingEnded, "an end saved without a reason may reopen")

        // A reason on an active file is malformed, never a silent repair.
        var activeRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        activeRaw["endedReason"] = "left"
        try JSONSerialization.data(withJSONObject: activeRaw, options: .sortedKeys).write(to: file)
        try rejects("a reason without an end is refused") { _ = try store(root.appendingPathComponent("legacy"), "device-a") }
        print("Family notebook end reasons: final ends stay final, absence and older ends reopen without resending queued edits")
    }

    private static func store(_ path: URL, _ device: String, writer: Writer = Writer()) throws -> FamilyNotebookStore {
        do {
            return try FamilyNotebookStore(directory: path, familyID: family, deviceID: device,
                write: { data, url in try writer.write(data, url) })
        } catch FamilyNotebookError.unsafePath {
            // Synthetic fixture paths only. No production logging is added.
            print("Fixture path rejected: \(path.path); resolved: \(path.resolvingSymlinksInPath().path)")
            var parent = path
            while parent.path != "/" && !parent.path.isEmpty {
                let attributes = try? FileManager.default.attributesOfItem(atPath: parent.path)
                print("Fixture ancestor \(parent.path): \(String(describing: attributes?[.type]))")
                parent = parent.deletingLastPathComponent()
            }
            throw FamilyNotebookError.unsafePath
        }
    }

    static func convergence(_ path: URL) throws {
        let left = try store(path.appendingPathComponent("a"), "device-a")
        let right = try store(path.appendingPathComponent("b"), "device-b")
        // A wildly different wall clock must not dominate the conflict order.
        let first = try left.edit(target: name, value: .text("左の名前"), author: a, editedAt: day.addingTimeInterval(999_999))
        let second = try right.edit(target: name, value: .text("右の名前"), author: b, editedAt: day)
        let leftState = try left.receive([second])
        let rightState = try right.receive([first])
        try check(leftState.fieldState(for: name)?.operation.id == rightState.fieldState(for: name)?.operation.id,
                  "concurrent edits converge regardless of delivery direction")
        try check(leftState.fieldState(for: name)?.operation.id == second.id, "stable device tie-break, not wall clock")
        try check(leftState.fieldState(for: name)?.status == .conflict, "conflicting edit is visible")
        try check(leftState.fieldState(for: name)?.history.contains(where: { $0.operation.id == first.id }) == true,
                  "losing local value remains recoverable")
        let replayed = try left.receive([second, first, second])
        try check(replayed.operations.count == leftState.operations.count, "replay does not duplicate history")
        let later = try left.edit(target: name, value: .text("相談して決めた名前"), author: a, editedAt: day)
        try check(later.version.clock > second.version.clock, "observed change precedes a later local edit")
        _ = try right.receive([later])
        try check(try right.snapshot().fieldState(for: name)?.operation.id == later.id, "causal edit wins")
        try check(try right.snapshot().fieldState(for: name)?.status != .conflict,
                  "an explicit edit after seeing both values resolves the conflict")
        let drink = try right.edit(target: water, value: .text("朝夕に交換"), author: b, editedAt: day)
        _ = try left.receive([drink])
        try check(try left.snapshot().fieldState(for: name)?.operation.id == later.id, "different field keeps the name")
        try check(try left.snapshot().fieldState(for: water)?.operation.id == drink.id, "different field keeps water")
        let cleared = try left.edit(target: water, value: .clear, author: a, editedAt: day)
        _ = try right.receive([cleared])
        try check(try right.snapshot().fieldState(for: water)?.operation.value == .clear, "explicit blank survives merge")
    }

    /// 11/21: an offline edit of this iPhone, newer than one written on an
    /// iPhone that had seen more (a higher clock), is not lost when that
    /// older one arrives through the real receive path: this iPhone writes
    /// it again, and both iPhones settle on it.
    static func newerOfflineEdit(_ path: URL) throws {
        let left = try store(path.appendingPathComponent("a"), "device-a")
        let right = try store(path.appendingPathComponent("b"), "device-b")
        for index in 0..<5 { _ = try right.edit(target: water, value: .text("水 \(index)"), author: b, editedAt: day) }
        let older = try right.edit(target: name, value: .text("古い名前"), author: b, editedAt: day)
        let newer = try left.edit(target: name, value: .text("新しい名前"), author: a, editedAt: day.addingTimeInterval(600))
        try check(older.version.clock > newer.version.clock, "the older edit has the higher clock")
        try left.receiveRetaining(right.snapshot().operations.map { .known($0) })
        let settled = try left.snapshot().fieldState(for: name)
        try check(settled?.operation.value == .text("新しい名前") && settled?.status != .conflict,
                  "the newer offline edit stays and has seen the older one")
        try check(try left.pendingOperations().contains { $0.id == settled?.operation.id }, "the newer value is sent again")
        try check(try left.snapshot().operations.contains { $0.id == older.id }, "the older value stays in history")
        let sent = try left.pendingOperations(), before = try right.snapshot().operations.count
        try right.receiveRetaining(sent.map { .known($0) })
        try check(try right.snapshot().fieldState(for: name)?.operation.id == settled?.operation.id, "both iPhones settle on the newer edit")
        try check(try right.snapshot().operations.count == before + sent.count, "the other iPhone writes nothing again")
        // Received again: nothing more is written.
        let count = try left.snapshot().operations.count
        try left.receiveRetaining(right.snapshot().operations.map { .known($0) })
        try check(try left.snapshot().operations.count == count, "a replay writes nothing again")

        // 11/21 (1121r): a copy of old writing (an import) counts from its
        // source date, never from when it was copied in.
        let importer = try store(path.appendingPathComponent("c"), "device-c")
        let other = try store(path.appendingPathComponent("d"), "device-d")
        for index in 0..<5 { _ = try other.edit(target: water, value: .text("水 \(index)"), author: b, editedAt: day) }
        let family0 = try other.edit(target: name, value: .text("家族の名前"), author: b, editedAt: day)
        _ = try importer.applyImport(.init(familyID: family, entries: [.init(ledgerKey: "old-source-name", target: name,
            value: .text("古い取り込み"), editedAt: day.addingTimeInterval(-86_400))], mappings: []), author: a,
            now: day.addingTimeInterval(600))
        try importer.receiveRetaining(other.snapshot().operations.map { .known($0) })
        try check(try importer.snapshot().fieldState(for: name)?.operation.id == family0.id,
                  "an old source copied in later does not win over a newer edit")
        try check(try importer.snapshot().operations.filter { $0.target == name && $0.version.deviceID == "device-c" }.count == 1,
                  "the old copy is not written again")
        // A value cleared here later is what stays newer: the clear, not the old text.
        let clearer = try store(path.appendingPathComponent("e"), "device-e")
        _ = try clearer.edit(target: name, value: .text("消す前"), author: a, editedAt: day.addingTimeInterval(500))
        let cleared = try clearer.edit(target: name, value: .clear, author: a, editedAt: day.addingTimeInterval(700))
        try clearer.receiveRetaining(other.snapshot().operations.map { .known($0) })
        try check(try clearer.snapshot().fieldState(for: name)?.operation.value == .clear
                  && clearer.snapshot().fieldState(for: name)?.operation.id != cleared.id,
                  "a later clear is written again, never the text before it")
    }

    static func deletion(_ path: URL) throws {
        let value = try store(path, "device-a")
        let original = try value.edit(target: name, value: .text("猫"), author: a, editedAt: day)
        let deleted = try value.edit(target: .init(familyCatID: cat, field: nil), value: nil, author: a, editedAt: day)
        let stale = FamilyNotebookOperation(familyID: family, target: name, value: .text("古い端末"),
            version: .init(clock: deleted.version.clock + 100, deviceID: "offline", operationID: UUID()),
            author: b, editedAt: day.addingTimeInterval(91 * 86_400))
        _ = try value.receive([stale, original])
        try check(try value.snapshot().fieldState(for: name)?.isDeleted == true, "old device cannot resurrect a deleted cat")
        try rejects("local edits cannot resurrect a deleted cat") {
            _ = try value.edit(target: name, value: .text("復活"), author: a)
        }
        let reopened = try store(path, "device-a")
        try check(try reopened.snapshot().operations.contains(where: { $0.id == deleted.id }),
                  "tombstone survives restart and more than 90 days")

        let otherCat = UUID(), visit = UUID(), entry = UUID()
        let visitTarget = FamilyNotebookTarget(familyCatID: otherCat, collection: .visit, recordID: visit, field: .observations)
        let entryTarget = FamilyNotebookTarget(familyCatID: otherCat, collection: .visitEntry, recordID: entry,
                                              parentRecordID: visit, field: .text)
        _ = try value.edit(target: visitTarget, value: .text("通院"), author: a)
        _ = try value.edit(target: entryTarget, value: .text("食欲"), author: a)
        _ = try value.edit(target: .init(familyCatID: otherCat, collection: .visit, recordID: visit, field: nil), value: nil, author: a)
        try check(try value.snapshot().fieldState(for: entryTarget)?.isDeleted == true, "visit deletion hides its children")
    }

    static func acknowledgements(_ path: URL) throws {
        let value = try store(path, "device-a")
        let local = try value.edit(target: name, value: .text("端末だけ"), author: a, enqueue: false)
        try check(try value.pendingOperations().isEmpty, "local-only edit is not queued")
        try check(try value.snapshot().fieldState(for: name)?.status == .localSaved, "local saved state is distinct")
        let pending = try value.edit(target: name, value: .text("共有待ち"), author: a)
        try check(try value.snapshot().fieldState(for: name)?.status == .pendingShared, "pending state before ACK")
        try rejects("another family's ACK is refused") {
            _ = try value.acknowledge(.init(familyID: UUID(), operationID: pending.id, version: pending.version))
        }
        try rejects("wrong version cannot mark current contents shared") {
            _ = try value.acknowledge(.init(familyID: family, operationID: pending.id, version: local.version))
        }
        _ = try value.acknowledge(.init(familyID: family, operationID: pending.id, version: pending.version))
        try check(try value.snapshot().fieldState(for: name)?.status == .shared, "matching ACK confirms only that edit")
        try check(try value.pendingOperations().isEmpty, "confirmed edit leaves outbox")
        let newest = try value.edit(target: name, value: .text("再び未送信"), author: a)
        _ = try value.acknowledge(.init(familyID: family, operationID: pending.id, version: pending.version))
        try check(try value.snapshot().fieldState(for: name)?.status == .pendingShared, "old ACK cannot confirm new edit")
        let reopened = try store(path, "device-a")
        try check(try reopened.pendingOperations().contains(where: { $0.id == newest.id }), "outbox survives process restart")
    }

    static func persistence(_ path: URL) throws {
        let writer = Writer()
        let value = try store(path, "device-a", writer: writer)
        let before = try value.edit(target: name, value: .text("前の値"), author: a)
        let snapshot = try value.snapshot()
        writer.fail = true
        try rejects("failed commit is surfaced") {
            _ = try value.edit(target: name, value: .text("失敗した値"), author: a)
        }
        writer.fail = false
        let reopened = try store(path, "device-a")
        try check(try reopened.snapshot().fieldState(for: name)?.operation.id == before.id, "failed save keeps committed value")
        try check(try reopened.pendingOperations().map(\.id) == [before.id], "failed save adds no outbox item")
        _ = try reopened.edit(target: water, value: .text("別の画面で変更"), author: a)
        try rejects("stale writer cannot overwrite a newer commit") {
            _ = try value.edit(target: name, value: .text("古い画面"), author: a, expectedRevision: snapshot.revision)
        }
        let files = try FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
        guard let stateFile = files.first(where: { $0.pathExtension == "json" }) else { throw Failure.check("state file exists") }
        let broken = Data("{ broken state".utf8)
        try broken.write(to: stateFile, options: .atomic)
        try rejects("corrupt file is never bootstrapped as empty") { _ = try store(path, "device-a") }
        try check(try Data(contentsOf: stateFile) == broken, "corrupt source bytes remain untouched")
    }

    static func participationEnd(_ path: URL) throws {
        let payer = FamilyMembership(role: .payer), member = FamilyMembership(role: .member)
        try check(payer.canLeave && member.canLeave, "payer and member can both leave themselves")
        try check(payer.canDissolve && payer.canRemoveMember && !member.canDissolve && !member.canRemoveMember,
                  "leaving does not grant another person's removal or family dissolution")
        let writer = Writer()
        let value = try store(path, "device-a", writer: writer)
        let mapping = FamilyNotebookLocalMapping(sourceKey: "cat:local", familyCatID: cat, toolCatID: UUID())
        _ = try value.applyImport(.init(familyID: family,
            entries: [.init(ledgerKey: "name:initial", target: name, value: .text("残す名前"), editedAt: day)],
            mappings: [mapping]), author: a, now: day)
        let acknowledged = try value.edit(target: water, value: .text("確認済み"), author: a, editedAt: day)
        _ = try value.acknowledge(.init(familyID: family, operationID: acknowledged.id, version: acknowledged.version))
        let pending = try value.edit(target: name, value: .text("送らずに残す"), author: a, editedAt: day)
        let otherCat = UUID()
        let tombstone = try value.edit(target: .init(familyCatID: otherCat, field: nil), value: nil, author: a, editedAt: day)
        let before = try value.snapshot()
        let stateFile = path.appendingPathComponent("family-notebook.json")
        let beforeBytes = try Data(contentsOf: stateFile)
        struct Header: Decodable { let schemaVersion: Int }
        try check(try JSONDecoder().decode(Header.self, from: beforeBytes).schemaVersion == 1,
                  "active stores retain the original schema")
        // Open before departure to exercise an already-existing caller, not
        // only a newly initialized reader of the persisted stop.
        let otherInstance = try store(path, "device-a")
        writer.fail = true
        try rejects("failed departure save is surfaced") { _ = try value.endSharing(reason: .left) }
        try check(try Data(contentsOf: stateFile) == beforeBytes, "failed departure preserves original bytes")
        try check(try otherInstance.snapshot() == before, "failed departure does not mark sharing stopped")
        try check(try otherInstance.pendingOperations() == before.outbox, "failed departure preserves pending work")
        writer.fail = false
        let ended = try value.endSharing(reason: .left)
        try check(ended.sharingEnded && ended.revision == before.revision + 1, "departure commits once")
        try check(ended.operations == before.operations && ended.outbox == before.outbox
                  && ended.mappings == before.mappings && ended.ledgerKeys == before.ledgerKeys
                  && ended.acknowledgements == before.acknowledgements && ended.clock == before.clock,
                  "departure preserves history, unsent work, identity links, imports, receipts and clock")
        try check(ended.operations.contains(where: { $0.id == tombstone.id }), "departure retains deletion evidence")
        try check(ended.outbox.contains(where: { $0.id == pending.id }), "unacknowledged work remains recoverable")
        try check(try otherInstance.pendingOperations().isEmpty, "an existing caller cannot send the retained outbox")
        let endedBytes = try Data(contentsOf: stateFile)
        // Released readers accept schemaVersion == 1 only. An ended file must
        // be outside that accepted version, never an ignorable optional flag.
        try check(try JSONDecoder().decode(Header.self, from: endedBytes).schemaVersion == 2,
                  "original schema-1 readers refuse ended notebooks")
        let restarted = try store(path, "device-a")
        try check(try restarted.snapshot() == ended, "departure and the full notebook survive restart")
        try check(try restarted.pendingOperations().isEmpty, "restart cannot resume transmission")
        try check(try restarted.endSharing(reason: .left) == ended, "repeated departure is idempotent")
        let delayed = FamilyNotebookOperation(familyID: family, target: name, value: .text("遅れて到着"),
            version: .init(clock: ended.clock + 100, deviceID: "device-b", operationID: UUID()), author: b, editedAt: day)
        do {
            _ = try otherInstance.receive([delayed])
            throw Failure.check("delayed receive after departure must fail")
        } catch FamilyNotebookError.sharingEnded { }
        do {
            _ = try otherInstance.enqueue(operationID: pending.id)
            throw Failure.check("retained operations cannot be queued again")
        } catch FamilyNotebookError.sharingEnded { }
        try check(try Data(contentsOf: stateFile) == endedBytes, "rejected late work leaves retained bytes untouched")
        let local = try restarted.edit(target: water, value: .text("この端末の変更"), author: a, editedAt: day)
        let localState = try restarted.snapshot()
        try check(localState.operations.contains(local) && localState.outbox == ended.outbox,
                  "later local edits persist without joining the retained outbox")
        try check(localState.fieldState(for: water)?.status == .localSaved, "later local edits are not reported shared")
        let localImportTarget = FamilyNotebookTarget(familyCatID: cat, field: .litter)
        _ = try restarted.applyImport(.init(familyID: family,
            entries: [.init(ledgerKey: "litter:after-exit", target: localImportTarget, value: .text("端末だけ"), editedAt: day)],
            mappings: []), author: a, now: day)
        try check(try restarted.snapshot().outbox == ended.outbox, "later local imports do not resume transmission")
        // A missing/false stop cannot turn a schema-2 notebook into an active
        // family. Refuse malformed state without repairing or resetting it.
        let malformedFlags: [Bool?] = [nil, false]
        for flag in malformedFlags {
            var malformed = try JSONSerialization.jsonObject(with: endedBytes) as! [String: Any]
            if let flag { malformed["sharingEnded"] = flag }
            else { malformed.removeValue(forKey: "sharingEnded") }
            let bytes = try JSONSerialization.data(withJSONObject: malformed, options: .sortedKeys)
            try bytes.write(to: stateFile, options: .atomic)
            do {
                _ = try store(path, "device-a")
                throw Failure.check("schema 2 requires a durable sharing stop")
            } catch FamilyNotebookError.corruptStorage { }
            try check(try Data(contentsOf: stateFile) == bytes, "malformed stopped notebook is preserved")
        }
    }

    static func boundaries(_ path: URL) throws {
        let value = try store(path, "device-a")
        let original = try value.edit(target: name, value: .text("守る値"), author: a)
        let changed = FamilyNotebookOperation(familyID: family, target: name, value: .text("同じIDで別の内容"),
            version: original.version, author: original.author, editedAt: original.editedAt)
        try rejects("operation ID cannot be reused for another payload") { _ = try value.receive([changed]) }
        let other = FamilyNotebookOperation(familyID: UUID(), target: name, value: .text("別家族"),
            version: .init(clock: 99, deviceID: "device-z", operationID: UUID()), author: b, editedAt: day)
        try rejects("other family's data is refused") { _ = try value.receive([other]) }
        try rejects("existing file cannot be reopened as a different family") {
            _ = try FamilyNotebookStore(directory: path, familyID: UUID(), deviceID: "device-a", write: { data, url in
                try data.write(to: url, options: .atomic)
            })
        }
        try check(try value.snapshot().fieldState(for: name)?.operation.id == original.id, "rejected input keeps old data")
        let stateFile = path.appendingPathComponent("family-notebook.json")
        let futureSchema = Data("{\"schemaVersion\":999}".utf8)
        try futureSchema.write(to: stateFile, options: .atomic)
        try rejects("a future schema is never reset to an empty notebook") { _ = try store(path, "device-a") }
        try check(try Data(contentsOf: stateFile) == futureSchema, "unsupported source bytes remain untouched")
        let linkDirectory = path.appendingPathComponent("linked-state")
        try FileManager.default.createDirectory(at: linkDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkDirectory.appendingPathComponent("family-notebook.json"),
                                                  withDestinationURL: stateFile)
        try rejects("a state-file symlink cannot be opened or replaced") {
            _ = try FamilyNotebookStore(directory: linkDirectory, familyID: family, deviceID: "device-a")
        }
        try check(try Data(contentsOf: stateFile) == futureSchema, "rejected link leaves its destination untouched")
        let encoded = try JSONEncoder().encode(original)
        let text = String(decoding: encoded, as: UTF8.self)
        for forbidden in ["profileID", "toolCatID", "photoFile", "sourceNoteID", "ownerContact", "meetingPlace"] {
            try check(!text.contains(forbidden), "operation contains no private field: " + forbidden)
        }
    }
}
