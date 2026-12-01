import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// Private, explicit snapshots for one consultation. Never a sharing/Widget
/// payload and never reconstructed by name, image recognition or old medication.
struct VeterinaryVisitEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceNoteID: UUID
    let sourceRevision: String
    let text: String
    let capturedAt: Date?
    let writtenAt: Date?
    let weight: PhotoMemoWeightValue?
    let photoFile: String?
    var sourcePhotoIdentifier: String? = nil
    var familyRetained: Bool? = nil
    var familyPhotoLink: String? = nil
}

struct VeterinaryDetachedPhoto: Codable, Identifiable, Equatable, Sendable {
    var id: UUID { entry.id }
    let visitID: UUID
    let catID: UUID
    let entry: VeterinaryVisitEntry
    var familyPhotoLink: String? = nil
}

struct VeterinaryVisit: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let catID: UUID
    let catName: String
    var revision: UUID
    var startedOn: String?
    var observations: String
    var questions: String
    var entries: [VeterinaryVisitEntry]
    var completedAt: Date?
    var familyRecordID: UUID? = nil
    var familyDetached: Bool? = nil
    var familyPhotoLink: String? = nil
    /// After the consultation (11/8): what the vet said, the medicine given and
    /// the next visit day. Optional, so memos saved before them still read;
    /// the only fields that stay editable once the memo is 「診察済み」.
    var doctorNote: String? = nil
    var prescription: String? = nil
    var nextVisitOn: String? = nil
    /// When the memo was started and last edited. Absent on older memos.
    var createdAt: Date? = nil
    var updatedAt: Date? = nil
    /// 11/21: the calendar day the memo was started, written with
    /// `createdAt`, so 「書き始めた日」 stays that day in another time zone.
    /// Absent on older memos: `createdDay` falls back to the instant.
    var createdOn: String? = nil

    /// The day the memo was last edited, or started when never edited.
    var lastEditedAt: Date? { updatedAt ?? createdAt }

    var hasResults: Bool {
        !(doctorNote ?? "").isEmpty || !(prescription ?? "").isEmpty || nextVisitOn != nil
    }

    var orderedEntries: [VeterinaryVisitEntry] {
        entries.sorted {
            let first = $0.weight?.measuredOn ?? $0.capturedAt.map(Self.day) ?? $0.writtenAt.map(Self.day)
            let second = $1.weight?.measuredOn ?? $1.capturedAt.map(Self.day) ?? $1.writtenAt.map(Self.day)
            if first != second { return (first ?? "9999-12-31") < (second ?? "9999-12-31") }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
    /// 「書き始めた日」 as yyyy-MM-dd: the stored day, else the instant's day here.
    var createdDay: String? {
        if let createdOn, PhotoMemoWeightValue.validDay(createdOn) { return createdOn }
        return createdAt.map(Self.day)
    }
    /// Whole seconds, so a saved time reads back exactly the same.
    static func now() -> Date { Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.down)) }
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

extension VeterinaryVisitEntry {
    /// A video's length as it reads on its badge: 「0:12」「1:05」「1:02:03」.
    static func durationText(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
    /// A length a video can have: a finite number of seconds up to a day.
    static func validVideoSeconds(_ seconds: Double) -> Bool { seconds.isFinite && seconds >= 0 && seconds <= 86_400 }
}

/// その日の体重 (11/9): the weight is kept in 「この子のこと」, its one place.
/// A memo shows the newest one measured on or before its day, so a past memo
/// shows the weight of its time, never one measured later.
enum VeterinaryVisitWeight {
    static func latest(_ weights: [(day: String, grams: Int)], onOrBefore day: String) -> (day: String, grams: Int)? {
        weights.filter { PhotoMemoWeightValue.validDay($0.day) && $0.day <= day }
            .max { $0.day == $1.day ? $0.grams < $1.grams : $0.day < $1.day }
    }
}

enum VeterinaryVisitError: Error, LocalizedError {
    case storage, corrupted, changed, wrongCat, confirmationRequired, invalidName, visitLimit, tooLarge
    var errorDescription: String? {
        switch self {
        case .storage: NSLocalizedString("保存できませんでした。空き容量を確かめて、もう一度お試しください（前の内容は残っています）。", comment: "")
        case .corrupted: NSLocalizedString("診察メモを開けませんでした。アプリを開き直してください（前の内容は残っています）。", comment: "")
        case .changed: NSLocalizedString("内容が変わっていました。開き直して、もう一度お試しください。", comment: "")
        case .wrongCat: NSLocalizedString("この体重は別の猫のものです。どの猫の体重か確かめてください。", comment: "")
        case .confirmationRequired: NSLocalizedString("どの猫の記録か確かめてください。", comment: "")
        case .invalidName: NSLocalizedString("猫の名前を1〜200文字で入力してください。", comment: "")
        case .visitLimit: NSLocalizedString("診察メモは1,000件までです。", comment: "") // maximumFinishedPerCat
        case .tooLarge: String(format: NSLocalizedString("1回の診察で見せる記録は%@件までです。写真が大きすぎるときは、別の写真を選んでください。", comment: ""), "\(VeterinaryVisitStore.maximumEntries)")
        }
    }
}

actor VeterinaryVisitStore {
    #if os(iOS)
    private static let sharedCache = VeterinaryVisitStoreCache()
    static var shared: VeterinaryVisitStore { sharedCache.current() }
#else
    static let shared = VeterinaryVisitStore()
#endif
    private static let lock = NSLock()
    private struct State: Codable {
        var schema = 1
        var visits: [VeterinaryVisit] = []
        var retiredPhotoFiles: [String]? = nil
        var detachedPhotos: [VeterinaryDetachedPhoto]? = nil
        /// Videos (11/9): an entry's length in seconds, by entry ID. Beside the
        /// visits, not in them: an older version still reads the memo (the
        /// first frame shows as a photo), and a change received from the
        /// family keeps it as it was. Entries no longer there are dropped.
        var videoSeconds: [String: Double]? = nil
        /// 11/14: memos this build could not read (a newer format, a broken
        /// one, or more than an older limit allowed). They stay in the file
        /// as they were, after the readable ones; never shown, changed or
        /// deleted, so a newer build still finds them.
        var unreadVisits: [Any] = []
        /// Their entries' IDs (video lengths stay) and photo files (never deleted).
        var unreadEntryIDs: Set<String> = []
        var unreadPhotoFiles: Set<String> = []
        private enum CodingKeys: String, CodingKey {
            case schema, visits, retiredPhotoFiles, detachedPhotos, videoSeconds
        }
    }
    /// 11/14: one memo shows at most 20 photos and records.
    nonisolated static let maximumEntries = 20
    /// 11/14: a cat keeps up to 1,000 finished memos; then no new one starts.
    /// There is no limit on reading: a file with more still opens.
    nonisolated static let maximumFinishedPerCat = 1_000
    private let directory: URL

    init(directory: URL? = nil) {
        #if os(iOS)
        self.directory = directory ?? AppRecordDataset.directory("VeterinaryVisits")
#else
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
            in: .userDomainMask)[0].appendingPathComponent("VeterinaryVisits", isDirectory: true)
#endif
    }

    func visits() throws -> [VeterinaryVisit] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try load().visits
    }

    nonisolated static func personalBackup(_ data: Data) throws -> Data {
        typealias Object = FamilyNotebookRecordOrigin.Object
        var state = try FamilyNotebookRecordOrigin.personalObject(data, tool: "VeterinaryVisits")
        let live = try FamilyNotebookRecordOrigin.decode(data)["visits"] as? [Object] ?? []
        guard let visits = state["visits"] as? [Object] else { throw VeterinaryVisitError.corrupted }
        var detached = state["detachedPhotos"] as? [Object] ?? []
        state["visits"] = visits.compactMap { input -> Object? in
            var visit = input
            let liveVisit = live.first { $0["id"] as? String == input["id"] as? String }
            let liveEntries = liveVisit?["entries"] as? [Object] ?? []
            let isPartial = input["catName"] == nil
            let catName = (input["catName"] as? String) ?? NSLocalizedString("猫", comment: "")
            visit.merge(["catName": catName, "observations": "", "questions": ""]) { value, _ in value }
            if isPartial { visit["familyRecordID"] = input["id"] }
            visit["entries"] = (input["entries"] as? [Object] ?? []).compactMap { inputEntry -> Object? in
                var entry = inputEntry
                entry["sourcePhotoIdentifier"] = nil
                if entry["sourceNoteID"] == nil { entry["sourceNoteID"] = entry["id"] }
                if entry["sourceRevision"] == nil { entry["sourceRevision"] = entry["id"] }
                if entry["text"] == nil { entry["text"] = "" }
                if var weight = entry["weight"] as? Object, weight["catName"] as? String != catName {
                    weight["catName"] = nil; entry["weight"] = weight
                }
                let hasText = !((entry["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if isPartial, !hasText, entry["weight"] == nil, entry["photoFile"] != nil,
                   let id = entry["id"] as? String, let visitID = visit["id"], let catID = visit["catID"] {
                    detached.removeAll { ($0["entry"] as? Object)?["id"] as? String == id }
                    entry["familyPhotoLink"] = liveEntries.first { $0["id"] as? String == id }?["familyPhotoLink"]
                    var photo: Object = ["visitID": visitID, "catID": catID, "entry": entry]
                    photo["familyPhotoLink"] = liveVisit?["familyPhotoLink"]
                    detached.append(photo); return nil
                }
                return entry
            }
            if isPartial, (visit["entries"] as? [Object])?.isEmpty == true,
               Set(input.keys).isSubset(of: ["id", "catID", "revision", "updatedAt", "entries"]) { return nil }
            return visit
        }
        detached = detached.map { input in
            var copy = input
            if var entry = copy["entry"] as? Object { entry["sourcePhotoIdentifier"] = nil; copy["entry"] = entry }
            return copy
        }
        if !detached.isEmpty { state["detachedPhotos"] = detached }
        let visible = (state["visits"] as? [Object] ?? []).flatMap { $0["entries"] as? [Object] ?? [] }
        let all = visible + detached.compactMap { $0["entry"] as? Object }
        let ids = Set(all.compactMap { $0["id"] as? String })
        state["videoSeconds"] = (state["videoSeconds"] as? Object)?.filter { ids.contains($0.key) }
        state["retiredPhotoFiles"] = nil
        let bytes = try FamilyNotebookRecordOrigin.encode(state)
        _ = try JSONDecoder().decode(State.self, from: bytes)
        return bytes
    }

    func detachedPhotos() throws -> [VeterinaryDetachedPhoto] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try load().detachedPhotos ?? []
    }

    func image(for photo: VeterinaryDetachedPhoto) throws -> Data? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard try load().detachedPhotos?.contains(photo) == true else { throw VeterinaryVisitError.changed }
        return try imageBytes(photo.entry.photoFile)
    }

    func removeDetachedPhoto(_ photo: VeterinaryDetachedPhoto) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load()
        guard state.detachedPhotos?.contains(photo) == true, let file = photo.entry.photoFile else { throw VeterinaryVisitError.changed }
        state.detachedPhotos?.removeAll { $0 == photo }
        state.retiredPhotoFiles = (state.retiredPhotoFiles ?? []) + [file]
        try commit(state); try? cleanup(&state)
    }
    /// Which entries are videos, and how long each is.
    func videoDurations() throws -> [UUID: Double] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let state = try load()
        let live = Set(state.visits.flatMap { $0.entries.map(\.id) })
        var result: [UUID: Double] = [:]
        for (key, seconds) in state.videoSeconds ?? [:] {
            if let id = UUID(uuidString: key), live.contains(id) { result[id] = seconds }
        }
        return result
    }
    #if os(iOS)
    func receiveFamilyChanges() throws {
        try receiveFamilyChanges(project: FamilyNotebookToolSharing.visitsReceived)
    }
    #endif

    /// Apply the family projection under the same persistence boundary on every
    /// platform, so isolated model checks exercise the real sidecar write.
    func receiveFamilyChanges(project: ([VeterinaryVisit]) throws -> [VeterinaryVisit]) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        #if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        guard directory.standardizedFileURL == AppRecordDataset.directory("VeterinaryVisits").standardizedFileURL else { return }
        #endif
        var state = try load()
        let next = Self.keepingLocalResults(try project(state.visits), from: state.visits)
        var connected = state
        connected.visits = next
        if let detached = state.detachedPhotos {
            connected.detachedPhotos = detached.filter { photo in
                let visits = connected.visits.indices.filter { index in
                    let visit = connected.visits[index]
                    guard visit.familyDetached != true else { return false }
                    if let link = photo.familyPhotoLink { return visit.familyPhotoLink == link }
                    return visit.id == photo.visitID && visit.catID == photo.catID && visit.familyRecordID != nil
                }
                guard visits.count == 1, let i = visits.first else { return true }
                let entries = connected.visits[i].entries.indices.filter { index in
                    let entry = connected.visits[i].entries[index]
                    if let link = photo.entry.familyPhotoLink { return entry.familyPhotoLink == link }
                    return entry.id == photo.entry.id
                }
                if entries.isEmpty, photo.entry.familyPhotoLink == nil, photo.familyPhotoLink != nil,
                   connected.visits[i].entries.count < Self.maximumEntries,
                   !connected.visits[i].entries.contains(where: { $0.sourceNoteID == photo.entry.sourceNoteID }) {
                    connected.visits[i].entries.append(photo.entry)
                    return false
                }
                guard entries.count == 1, let j = entries.first, connected.visits[i].entries[j].familyRetained != true,
                      connected.visits[i].entries[j].photoFile == nil else { return true }
                let old = connected.visits[i].entries[j]
                connected.visits[i].entries[j] = .init(id: old.id, sourceNoteID: old.sourceNoteID, sourceRevision: old.sourceRevision,
                    text: old.text, capturedAt: old.capturedAt, writtenAt: old.writtenAt, weight: old.weight,
                    photoFile: photo.entry.photoFile, sourcePhotoIdentifier: photo.entry.sourcePhotoIdentifier,
                    familyPhotoLink: old.familyPhotoLink)
                return false
            }
        }
        guard connected.visits != state.visits || connected.detachedPhotos != state.detachedPhotos else { return }
        for visit in connected.visits { try validate(visit) }
        state.visits = next
        try commit(connected, familyProjection: true, projectedBeforeReconnecting: state)
    }

    /// Keep device-local memo dates. Consultation results now come from the
    /// field-scoped family projection (including explicit clears).
    static func keepingLocalResults(_ received: [VeterinaryVisit], from local: [VeterinaryVisit]) -> [VeterinaryVisit] {
        received.map { visit in
            guard let old = local.first(where: { $0.id == visit.id }) else { return visit }
            var kept = visit
            kept.createdAt = old.createdAt; kept.updatedAt = old.updatedAt; kept.createdOn = old.createdOn
            var unchanged = kept; unchanged.revision = old.revision
            return unchanged == old ? old : kept
        }
    }

    /// The UI supplies a live membership boundary around a new commit. This
    /// Foundation-only store does not depend on SwiftUI or grant membership.
    /// Returning an existing draft never invokes the creation boundary.
    func current(catID: UUID, catName: String,
                 create: @Sendable (_ commit: () throws -> Void) throws -> Void) throws -> VeterinaryVisit {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load()
        if let existing = state.visits.first(where: { $0.catID == catID && $0.completedAt == nil }) { return existing }
        guard Self.isValidCatName(catName) else { throw VeterinaryVisitError.invalidName }
        guard state.visits.filter({ $0.catID == catID && $0.completedAt != nil }).count < Self.maximumFinishedPerCat else {
            throw VeterinaryVisitError.visitLimit
        }
        var visit = VeterinaryVisit(id: UUID(), catID: catID, catName: catName, revision: UUID(),
            startedOn: nil, observations: "", questions: "", entries: [], completedAt: nil, createdAt: VeterinaryVisit.now())
        visit.createdOn = visit.createdAt.map(VeterinaryVisit.day)
        try create {
            state.visits.append(visit); try commit(state)
        }
        return visit
    }

    func save(_ draft: VeterinaryVisit, expectedRevision: UUID, base: VeterinaryVisit? = nil) throws -> VeterinaryVisit {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load()
        guard let index = state.visits.firstIndex(where: { $0.id == draft.id }),
              state.visits[index].catID == draft.catID, state.visits[index].completedAt == nil else { throw VeterinaryVisitError.changed }
        let current = state.visits[index]
        var next = draft
        if current.revision != expectedRevision {
            guard let base, base.id == draft.id, base.catID == draft.catID, base.revision == expectedRevision,
                  base.entries == draft.entries, base.catName == draft.catName else { throw VeterinaryVisitError.changed }
            // An open editor owns only the fields it actually changed. Keep
            // newly received entries and edits to the other fields.
            next = current
            if draft.observations != base.observations { next.observations = draft.observations }
            if draft.questions != base.questions { next.questions = draft.questions }
            if draft.startedOn != base.startedOn { next.startedOn = draft.startedOn }
            if draft.completedAt != base.completedAt { next.completedAt = draft.completedAt }
            if draft.doctorNote != base.doctorNote { next.doctorNote = draft.doctorNote }
            if draft.prescription != base.prescription { next.prescription = draft.prescription }
            if draft.nextVisitOn != base.nextVisitOn { next.nextVisitOn = draft.nextVisitOn }
        } else {
            guard current.entries == draft.entries, current.catName == draft.catName else { throw VeterinaryVisitError.changed }
        }
        next.createdAt = current.createdAt; next.createdOn = current.createdOn
        next.revision = UUID(); next.updatedAt = VeterinaryVisit.now()
        try validate(next); state.visits[index] = next; try commit(state)
        return next
    }

    /// A memo marked 「診察済み」 keeps everything it showed. Only what came
    /// after the consultation (先生の話・出た薬・次に行く日) can still change.
    func saveResults(_ draft: VeterinaryVisit, expectedRevision: UUID, base: VeterinaryVisit? = nil) throws -> VeterinaryVisit {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load()
        guard let index = state.visits.firstIndex(where: { $0.id == draft.id }),
              state.visits[index].catID == draft.catID, state.visits[index].completedAt != nil else { throw VeterinaryVisitError.changed }
        let current = state.visits[index]
        var next = current
        if current.revision == expectedRevision {
            next.doctorNote = draft.doctorNote; next.prescription = draft.prescription; next.nextVisitOn = draft.nextVisitOn
        } else {
            guard let base, base.id == draft.id, base.revision == expectedRevision else { throw VeterinaryVisitError.changed }
            if draft.doctorNote != base.doctorNote { next.doctorNote = draft.doctorNote }
            if draft.prescription != base.prescription { next.prescription = draft.prescription }
            if draft.nextVisitOn != base.nextVisitOn { next.nextVisitOn = draft.nextVisitOn }
        }
        guard next != current else { return current }
        next.revision = UUID(); next.updatedAt = VeterinaryVisit.now()
        try validate(next); state.visits[index] = next; try commit(state)
        return next
    }

    /// Caller freezes and rechecks the source after preparing an optional copy.
    /// Existing selections change only through an explicit Replace action.
    /// A video (11/9) comes with its first frame as `jpeg` and its length;
    /// it plays from the iPhone's photo library by its identifier.
    func add(source: PhotoMemoryNoteRecord, jpeg: Data?, to visitID: UUID,
             expectedRevision: UUID, confirmedTarget: Bool, replace: Bool = false,
             videoSeconds: Double? = nil) throws -> VeterinaryVisit {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard confirmedTarget else { throw VeterinaryVisitError.confirmationRequired }
        var state = try load()
        guard let index = state.visits.firstIndex(where: { $0.id == visitID }),
              state.visits[index].revision == expectedRevision, state.visits[index].completedAt == nil else { throw VeterinaryVisitError.changed }
        var visit = state.visits[index]
        if let owner = source.note.weight?.catID, owner != visit.catID { throw VeterinaryVisitError.wrongCat }
        guard !source.note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || source.note.weight != nil || jpeg != nil else { throw VeterinaryVisitError.changed }
        let old = visit.entries.first { $0.sourceNoteID == source.id }
        guard old == nil || replace else { throw VeterinaryVisitError.changed }
        guard old != nil || visit.entries.count < Self.maximumEntries else { throw VeterinaryVisitError.tooLarge }
        if let jpeg { try Self.validateJPEG(jpeg) }
        if let videoSeconds {
            guard VeterinaryVisitEntry.validVideoSeconds(videoSeconds), jpeg != nil,
                  !source.photoIdentifier.isEmpty else { throw VeterinaryVisitError.changed }
        }
        let file = jpeg.map { _ in UUID().uuidString + ".jpg" }
        let weight = source.note.weight.map { PhotoMemoWeightValue(grams: $0.value.grams,
            measuredOn: $0.value.measuredOn, catName: visit.catName) }
        let entry = VeterinaryVisitEntry(id: old?.id ?? UUID(), sourceNoteID: source.id,
            sourceRevision: source.note.revision, text: source.note.text,
            capturedAt: source.note.context?.capturedAt, writtenAt: source.note.writtenAt,
            weight: weight, photoFile: file, sourcePhotoIdentifier: source.photoIdentifier)
        visit.entries.removeAll { $0.sourceNoteID == source.id }; visit.entries.append(entry); visit.revision = UUID()
        visit.updatedAt = VeterinaryVisit.now()
        try validate(visit)
        var intent = state
        if let file {
            // Record the owned filename before any bytes are created, so a
            // crash or failed final commit has a durable cleanup target.
            intent.retiredPhotoFiles = (intent.retiredPhotoFiles ?? []) + [file]
            try commit(intent)
        }
        state.visits[index] = visit
        var videos = state.videoSeconds ?? [:]
        videos[entry.id.uuidString] = videoSeconds
        state.videoSeconds = videos.isEmpty ? nil : videos
        if let file = old?.photoFile { state.retiredPhotoFiles = (state.retiredPhotoFiles ?? []) + [file] }
        do {
            if let jpeg, let file { try write(jpeg, to: directory.appendingPathComponent(file)) }
            try commit(state)
        }
        catch {
            try? cleanup(&intent)
            throw error
        }
        try? cleanup(&state)
        return visit
    }

    func remove(entryID: UUID, from visitID: UUID, expectedRevision: UUID) throws -> VeterinaryVisit {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load()
        guard let index = state.visits.firstIndex(where: { $0.id == visitID }),
              state.visits[index].revision == expectedRevision, state.visits[index].completedAt == nil,
              let entry = state.visits[index].entries.first(where: { $0.id == entryID }) else { throw VeterinaryVisitError.changed }
        state.visits[index].entries.removeAll { $0.id == entryID }; state.visits[index].revision = UUID()
        state.visits[index].updatedAt = VeterinaryVisit.now()
        if let file = entry.photoFile { state.retiredPhotoFiles = (state.retiredPhotoFiles ?? []) + [file] }
        try commit(state)
        try? cleanup(&state)
        return state.visits[index]
    }

    func image(for entry: VeterinaryVisitEntry, visitID: UUID) throws -> Data? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard try load().visits.first(where: { $0.id == visitID })?.entries.contains(entry) == true else { throw VeterinaryVisitError.changed }
        return try imageBytes(entry.photoFile)
    }

    private func imageBytes(_ file: String?) throws -> Data? {
        guard let file else { return nil }
        do {
            let url = directory.appendingPathComponent(file)
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 6 * 1024 * 1024 else { throw VeterinaryVisitError.tooLarge }
            let bytes = try Data(contentsOf: url); try Self.validateJPEG(bytes); return bytes
        }
        catch { throw VeterinaryVisitError.storage }
    }

    /// Deletes only this private consultation and its owned copies.
    func delete(visitID: UUID, expectedRevision: UUID) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load()
        guard let visit = state.visits.first(where: { $0.id == visitID }), visit.revision == expectedRevision else { throw VeterinaryVisitError.changed }
        state.visits.removeAll { $0.id == visitID }
        state.retiredPhotoFiles = (state.retiredPhotoFiles ?? []) + visit.entries.compactMap(\.photoFile)
        try commit(state); try? cleanup(&state)
    }

    /// 11/21: a family cat whose profile was deleted lives on under the
    /// family's cat ID (CatProfileDeletionCleanup). Every memo and detached
    /// photo filed under `from` moves to `to` in one write, each with a new
    /// revision, so an editor still open on the old cat cannot save over it.
    /// Text, photos and dates stay as they were. Two open memos (one per
    /// cat): an empty one gives way; when both have writing, the one edited
    /// earlier is kept as finished (これまでの診察メモ). The family sees only
    /// that, never the move itself: the memos are compared as if they had
    /// always been filed under `to`, so nothing old is sent again.
    /// Memos this build cannot read stay as they were. Returns how many moved.
    @discardableResult
    func refile(from old: UUID, to new: UUID) throws -> Int {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard old != new else { return 0 }
        var state = try load()
        let moving = Set(state.visits.filter { $0.catID == old }.map(\.id))
        let photos = (state.detachedPhotos ?? []).filter { $0.catID == old }
        guard !moving.isEmpty || !photos.isEmpty else { return 0 }
        // What the family compares against: the same memos, already here.
        let unchanged = state.visits.map { moving.contains($0.id) ? Self.filed($0, under: new, revision: $0.revision) : $0 }
        var next = state.visits.map { moving.contains($0.id) ? Self.filed($0, under: new, revision: UUID()) : $0 }
        func isOpen(_ visit: VeterinaryVisit) -> Bool { visit.completedAt == nil && visit.familyRecordID == nil }
        let open = next.filter { $0.catID == new && isOpen($0) }
        if open.count > 1 {
            // At most one from each cat: the store allows one open memo per cat.
            if let blank = open.first(where: Self.isBlank) {
                next.removeAll { $0.id == blank.id }
            } else if let earlier = open.min(by: { ($0.lastEditedAt ?? .distantPast) < ($1.lastEditedAt ?? .distantPast) }),
                      let index = next.firstIndex(where: { $0.id == earlier.id }) {
                next[index].completedAt = VeterinaryVisit.now(); next[index].revision = UUID()
            }
        }
        for visit in next where visit.catID == new { try validate(visit) }
        state.visits = next
        if state.detachedPhotos != nil {
            state.detachedPhotos = state.detachedPhotos?.map { photo in
                guard photo.catID == old else { return photo }
                return VeterinaryDetachedPhoto(visitID: photo.visitID, catID: new, entry: photo.entry,
                                               familyPhotoLink: photo.familyPhotoLink)
            }
        }
        try commit(state, familyBefore: unchanged)
        return moving.count + photos.count
    }

    /// For CatProfileDeletionCleanup (a family cat's profile deleted): its
    /// memos follow the family's cat. True when nothing is left to move.
    static func refile(fromProfileID profileID: String, toCatID catID: UUID,
                       store: VeterinaryVisitStore = .shared) async -> Bool {
        guard let old = UUID(uuidString: profileID) else { return true }
        do { _ = try await store.refile(from: old, to: catID); return true } catch { return false }
    }

    /// A memo nothing was written in yet (no row, no photo, no day).
    nonisolated static func isBlank(_ visit: VeterinaryVisit) -> Bool {
        visit.entries.isEmpty && visit.observations.isEmpty && visit.questions.isEmpty
            && visit.startedOn == nil && !visit.hasResults && visit.familyRecordID == nil
    }

    /// The same memo under another cat: every saved field is carried over.
    nonisolated static func filed(_ visit: VeterinaryVisit, under catID: UUID, revision: UUID) -> VeterinaryVisit {
        var moved = VeterinaryVisit(id: visit.id, catID: catID, catName: visit.catName, revision: revision,
            startedOn: visit.startedOn, observations: visit.observations, questions: visit.questions,
            entries: visit.entries, completedAt: visit.completedAt)
        moved.familyRecordID = visit.familyRecordID
        moved.familyDetached = visit.familyDetached
        moved.familyPhotoLink = visit.familyPhotoLink
        moved.doctorNote = visit.doctorNote
        moved.prescription = visit.prescription
        moved.nextVisitOn = visit.nextVisitOn
        moved.createdAt = visit.createdAt
        moved.updatedAt = visit.updatedAt
        moved.createdOn = visit.createdOn
        return moved
    }

    func cleanupPending() throws -> Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var state = try load(); try cleanup(&state)
        return !(state.retiredPhotoFiles ?? []).isEmpty
    }

    private func cleanup(_ state: inout State) throws {
        let pending = state.retiredPhotoFiles ?? []
        guard !pending.isEmpty else { return }
        var remaining: [String] = []
        for file in pending {
            // A photo that a memo this build could not read still uses is kept.
            if state.unreadPhotoFiles.contains(file) { continue }
            // All names were validated before accepting state. No PhotoKit,
            // original memo, cloud or outside directory is a deletion target.
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(file)) }
            catch {
                let ns = error as NSError
                if !(ns.domain == NSCocoaErrorDomain && [CocoaError.Code.fileReadNoSuchFile.rawValue, CocoaError.Code.fileNoSuchFile.rawValue].contains(ns.code)) { remaining.append(file) }
            }
        }
        if remaining != pending { state.retiredPhotoFiles = remaining; try commit(state) }
    }

    private func load() throws -> State {
        let data: Data
        do {
            let url = directory.appendingPathComponent("state.json")
            data = try AppRecordJSON.read(url)
        }
        catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && [CocoaError.Code.fileReadNoSuchFile.rawValue, CocoaError.Code.fileNoSuchFile.rawValue].contains(ns.code) {
                // A missing ledger is a new store only when no saved files remain.
                // Never overwrite an orphaned photo directory with an empty ledger.
                guard Self.canInitializeMissingManifest(in: directory) else { throw VeterinaryVisitError.storage }
                return State()
            }
            throw VeterinaryVisitError.storage
        }
        // 11/14: the whole file first; when a memo in it cannot be read, the
        // readable ones open and the rest is kept as it is (no count cap).
        if let state = try? strictState(data) { return state }
        return try tolerantState(data)
    }

    private func strictState(_ data: Data) throws -> State {
        do {
            let state = try JSONDecoder().decode(State.self, from: data)
            guard [1,2].contains(state.schema),
                  Set(state.visits.map(\.id)).count == state.visits.count,
                  Set(state.visits.filter { $0.completedAt == nil && $0.familyRecordID == nil }.map(\.catID)).count == state.visits.filter({ $0.completedAt == nil && $0.familyRecordID == nil }).count else { throw VeterinaryVisitError.corrupted }
            var photoFiles = Set<String>()
            for visit in state.visits {
                try validate(visit)
                for file in visit.entries.compactMap(\.photoFile) { guard photoFiles.insert(file).inserted else { throw VeterinaryVisitError.corrupted } }
            }
            try Self.validateAttachments(state, photoFiles: photoFiles, unreadEntries: 0)
            return state
        } catch { throw VeterinaryVisitError.corrupted }
    }

    /// Detached photos, files waiting to be deleted and video lengths: the
    /// same checks on both ways of reading. Any failure here is the whole file.
    private static func validateAttachments(_ state: State, photoFiles: Set<String>, unreadEntries: Int) throws {
        var photoFiles = photoFiles
        let detached = state.detachedPhotos ?? []
        guard Set(detached.map(\.id)).count == detached.count else { throw VeterinaryVisitError.corrupted }
        for photo in detached {
            guard let file = photo.entry.photoFile, validPhotoFile(file), photoFiles.insert(file).inserted else { throw VeterinaryVisitError.corrupted }
        }
        let retired = state.retiredPhotoFiles ?? []
        guard retired.count <= 2000, Set(retired).count == retired.count,
              retired.allSatisfy({ validPhotoFile($0) && !photoFiles.contains($0) }) else { throw VeterinaryVisitError.corrupted }
        let videos = state.videoSeconds ?? [:]
        guard videos.count <= state.visits.reduce(detached.count + unreadEntries, { $0 + $1.entries.count }),
              videos.allSatisfy({ UUID(uuidString: $0.key) != nil && VeterinaryVisitEntry.validVideoSeconds($0.value) }) else { throw VeterinaryVisitError.corrupted }
    }

    /// 11/14: one memo that cannot be read no longer closes every memo.
    /// Each memo is read on its own; one that fails (or repeats an ID, a
    /// photo, or a second open memo for a cat) is set aside, unchanged.
    private func tolerantState(_ data: Data) throws -> State {
        do {
            guard var top = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = top["visits"] as? [Any] else { throw VeterinaryVisitError.corrupted }
            top["visits"] = [Any]()
            var state = try JSONDecoder().decode(State.self, from: JSONSerialization.data(withJSONObject: top))
            guard [1,2].contains(state.schema) else { throw VeterinaryVisitError.corrupted }
            var ids = Set<UUID>(), openCats = Set<UUID>(), photoFiles = Set<String>()
            var unreadEntries = 0
            for item in raw {
                if let visit = readableVisit(item), !ids.contains(visit.id),
                   visit.completedAt != nil || visit.familyRecordID != nil || !openCats.contains(visit.catID) {
                    let files = visit.entries.compactMap(\.photoFile)
                    if Set(files).count == files.count, photoFiles.isDisjoint(with: files) {
                        ids.insert(visit.id)
                        if visit.completedAt == nil && visit.familyRecordID == nil { openCats.insert(visit.catID) }
                        photoFiles.formUnion(files)
                        state.visits.append(visit)
                        continue
                    }
                }
                state.unreadVisits.append(item)
                let entries = ((item as? [String: Any])?["entries"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
                unreadEntries += entries.count
                state.unreadEntryIDs.formUnion(entries.compactMap { $0["id"] as? String })
                state.unreadPhotoFiles.formUnion(entries.compactMap { $0["photoFile"] as? String })
            }
            try Self.validateAttachments(state, photoFiles: photoFiles, unreadEntries: unreadEntries)
            return state
        } catch { throw VeterinaryVisitError.corrupted }
    }

    private func readableVisit(_ item: Any) -> VeterinaryVisit? {
        guard JSONSerialization.isValidJSONObject(item),
              let bytes = try? JSONSerialization.data(withJSONObject: item),
              let visit = try? JSONDecoder().decode(VeterinaryVisit.self, from: bytes) else { return nil }
        do { try validate(visit) } catch { return nil }
        return visit
    }

    private static func canInitializeMissingManifest(in directory: URL) -> Bool {
        do { return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).isEmpty }
        catch {
            let ns = error as NSError
            return ns.domain == NSCocoaErrorDomain
                && [CocoaError.Code.fileReadNoSuchFile.rawValue, CocoaError.Code.fileNoSuchFile.rawValue].contains(ns.code)
        }
    }

    private static func validName(_ name: String) -> Bool { !name.isEmpty && name.count <= 200 && !name.contains("\0") }

    nonisolated static func isValidCatName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 200 && !name.contains("\0")
    }
    private static func validPhotoFile(_ file: String) -> Bool { file.hasSuffix(".jpg") && UUID(uuidString: String(file.dropLast(4))) != nil }
    private func validate(_ visit: VeterinaryVisit) throws {
        guard Self.validName(visit.catName), visit.observations.count <= 500, visit.questions.count <= 500,
              visit.startedOn.map(PhotoMemoWeightValue.validDay) ?? true,
              visit.completedAt?.timeIntervalSince1970.isFinite ?? true,
              (visit.doctorNote?.count ?? 0) <= 500, (visit.prescription?.count ?? 0) <= 500,
              visit.nextVisitOn.map(PhotoMemoWeightValue.validDay) ?? true,
              visit.createdAt?.timeIntervalSince1970.isFinite ?? true,
              visit.updatedAt?.timeIntervalSince1970.isFinite ?? true,
              visit.entries.count <= Self.maximumEntries, Set(visit.entries.map(\.id)).count == visit.entries.count,
              Set(visit.entries.map(\.sourceNoteID)).count == visit.entries.count else { throw VeterinaryVisitError.corrupted }
        for entry in visit.entries {
            try entry.weight?.validate()
            guard !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.weight != nil || entry.photoFile != nil,
                  entry.text.count <= 500, entry.weight?.catName == nil || entry.weight?.catName == visit.catName,
                  UUID(uuidString: entry.sourceRevision) != nil,
                  entry.sourcePhotoIdentifier.map({ !$0.isEmpty && $0.utf8.count <= 1024 && !$0.contains("\0") }) ?? true,
                  entry.capturedAt?.timeIntervalSince1970.isFinite ?? true,
                  entry.writtenAt?.timeIntervalSince1970.isFinite ?? true,
                  entry.photoFile.map(Self.validPhotoFile) ?? true else { throw VeterinaryVisitError.corrupted }
        }
    }

    private static func validateJPEG(_ bytes: Data) throws {
        guard bytes.count >= 5, bytes.count <= 6 * 1024 * 1024,
              bytes.starts(with: [0xff, 0xd8, 0xff]), bytes.suffix(2).elementsEqual([0xff, 0xd9]) else { throw VeterinaryVisitError.tooLarge }
#if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) == 1,
              CGImageSourceGetType(source) as String? == "public.jpeg", CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) != nil else { throw VeterinaryVisitError.corrupted }
#endif
    }
    /// `familyBefore`: what the family compares this write against, when it
    /// is not the file as it was (a refile, which moves no shared value).
    private func commit(_ state: State, familyProjection: Bool = false, projectedBeforeReconnecting: State? = nil,
                        familyBefore: [VeterinaryVisit]? = nil) throws {
        var state = state
        // Only entries still in a memo keep their video length.
        if let videos = state.videoSeconds {
            let live = Set(state.visits.flatMap { $0.entries.map(\.id.uuidString) } + (state.detachedPhotos ?? []).map(\.id.uuidString))
                .union(state.unreadEntryIDs)
            let kept = videos.filter { live.contains($0.key) }
            state.videoSeconds = kept.isEmpty ? nil : kept
        }
        if state.visits.contains(where: { $0.familyRecordID != nil || $0.familyDetached != nil || $0.entries.contains(where: { $0.familyRetained != nil }) }) { state.schema = 2 }
        #if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        try AppRecordDataset.requireWritable(directory.appendingPathComponent("state.json"))
        #endif
        let retired = state.retiredPhotoFiles ?? []
        let live = Set(state.visits.flatMap { $0.entries.compactMap(\.photoFile) } + (state.detachedPhotos ?? []).compactMap(\.entry.photoFile))
        guard retired.count <= 2000, Set(retired).count == retired.count,
              retired.allSatisfy({ Self.validPhotoFile($0) && !live.contains($0) }) else { throw VeterinaryVisitError.storage }
        let url = directory.appendingPathComponent("state.json")
        let previous = FileManager.default.fileExists(atPath: url.path) ? try AppRecordJSON.read(url) : nil
        let displayed = try Self.keepingUnread(state.unreadVisits, in: JSONEncoder().encode(state))
        let bytes: Data
        if let projectedBeforeReconnecting {
            let projected = try FamilyNotebookRecordOrigin.recording(
                Self.keepingUnread(projectedBeforeReconnecting.unreadVisits, in: JSONEncoder().encode(projectedBeforeReconnecting)),
                over: previous,
                tool: "VeterinaryVisits", family: true)
            bytes = try FamilyNotebookRecordOrigin.recording(displayed, over: projected, tool: "VeterinaryVisits", family: false)
        } else {
            bytes = try FamilyNotebookRecordOrigin.recording(displayed, over: previous, tool: "VeterinaryVisits", family: familyProjection)
        }
        guard bytes.count <= AppRecordJSON.maximumBytes else { throw VeterinaryVisitError.storage }
        #if os(iOS)
        if !familyProjection { try FamilyNotebookToolSharing.visitsChanged(before: familyBefore ?? load().visits, after: state.visits, directory: directory) }
        #endif
        try write(bytes, to: url)
        NotificationCenter.default.post(name: Notification.Name("neko.app-records.committed.v1"), object: directory)
    }
    /// The memos this build could not read go back after the readable ones,
    /// as they were read. An older build reads the same file as before.
    private static func keepingUnread(_ unread: [Any], in encoded: Data) throws -> Data {
        guard !unread.isEmpty else { return encoded }
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { throw VeterinaryVisitError.storage }
        object["visits"] = (object["visits"] as? [Any] ?? []) + unread
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    private func write(_ data: Data, to url: URL) throws {
#if os(iOS)
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        try AppRecordDataset.requireWritable(url)
#endif
        do {
            guard directory.isFileURL else { throw VeterinaryVisitError.storage }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
#if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
            if url.lastPathComponent == "state.json" { try AppRecordJSON.write(data, to: url, options: [.atomic, .completeFileProtection]) }
            else { try data.write(to: url, options: [.atomic, .completeFileProtection]) }
#else
            if url.lastPathComponent == "state.json" { try AppRecordJSON.write(data, to: url) }
            else { try data.write(to: url, options: .atomic) }
#endif
        } catch { throw VeterinaryVisitError.storage }
    }
}

#if os(iOS)
private final class VeterinaryVisitStoreCache: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (String, VeterinaryVisitStore)?
    func current() -> VeterinaryVisitStore {
        lock.lock(); defer { lock.unlock() }
        let root = AppRecordDataset.directory("VeterinaryVisits")
        let key = AppRecordDataset.sharedStoreKey(root)
        if let value, value.0 == key { return value.1 }
        let store = VeterinaryVisitStore(directory: root); value = (key, store); return store
    }
}
#endif
