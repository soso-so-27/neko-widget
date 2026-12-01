import Foundation
import CryptoKit

/// Immutable content chunks and one atomic pointer. Old raw JSON remains readable.
/// Missing/corrupt chunks are never reported as a missing root (empty store).
enum AppRecordJSON {
    enum Failure: Error { case corrupt, capacity }
    struct Chunk: Codable, Equatable { let file: String; let bytes: Int; let sha256: String }
    struct Manifest: Codable { let bytes: Int; let sha256: String; let chunks: [Chunk] }
    static let maximumBytes = 128 * 1024 * 1024
    private static let magic = Data("NEKO-JSON-CHUNKS-1\n".utf8)
    private static let lock = NSRecursiveLock()
    private static let gear: [UInt64] = (0..<256).map { value in
        var x = UInt64(value) &+ 0x9e3779b97f4a7c15
        x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
        x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
        return x ^ (x >> 31)
    }
    static func hash(_ data: Data) -> String {
        let hex = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: data).flatMap { [hex[Int($0 >> 4)], hex[Int($0 & 15)]] }, as: UTF8.self)
    }
    static func name(_ digest: String) -> String {
        let s = Array(digest.prefix(32))
        return String(s[0..<8]) + "-" + String(s[8..<12]) + "-" + String(s[12..<16]) + "-" + String(s[16..<20]) + "-" + String(s[20..<32]) + ".json"
    }
    static func manifest(_ raw: Data) throws -> Manifest? {
        guard raw.starts(with: magic) else { return nil }
        guard raw.count <= 8 * 1024 * 1024,
              let value = try? JSONDecoder().decode(Manifest.self, from: raw.dropFirst(magic.count)),
              value.bytes > 0, value.bytes <= maximumBytes, !value.chunks.isEmpty, value.chunks.count <= 16_384,
              value.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw Failure.corrupt }
        var total = 0
        for chunk in value.chunks {
            guard chunk.bytes > 0, chunk.bytes <= 32 * 1024,
                  chunk.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  chunk.file == name(chunk.sha256) else { throw Failure.corrupt }
            total += chunk.bytes
            guard total <= maximumBytes else { throw Failure.capacity }
        }
        guard total == value.bytes else { throw Failure.corrupt }
        return value
    }
    private static func raw(_ url: URL, maximum: Int) throws -> Data {
        var fresh = url; fresh.removeAllCachedResourceValues()
        let values = try fresh.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= maximum else { throw Failure.corrupt }
        let data = try Data(contentsOf: fresh)
        guard data.count == size else { throw Failure.corrupt }
        return data
    }
    static func read(_ url: URL) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        let bytes = try raw(url, maximum: maximumBytes)
        guard let value = try manifest(bytes) else { return bytes }
        do {
            var result = Data(); result.reserveCapacity(value.bytes)
            for chunk in value.chunks {
                let data = try raw(url.deletingLastPathComponent().appendingPathComponent(chunk.file), maximum: 32 * 1024)
                guard data.count == chunk.bytes, hash(data) == chunk.sha256 else { throw Failure.corrupt }
                result.append(data)
            }
            guard hash(result) == value.sha256 else { throw Failure.corrupt }
            return result
        } catch { throw Failure.corrupt }
    }
    static func write(_ data: Data, to url: URL, options: Data.WritingOptions = .atomic) throws {
        lock.lock(); defer { lock.unlock() }
        guard !data.isEmpty, data.count <= maximumBytes else { throw Failure.capacity }
        let previous: Manifest?
        if FileManager.default.fileExists(atPath: url.path) { previous = try manifest(raw(url, maximum: maximumBytes)) }
        else { previous = nil }
        var chunks: [Chunk] = []
        if data.count > 32 * 1024 {
            var start = 0, rolling: UInt64 = 0
            let bytes = [UInt8](data)
            for offset in bytes.indices {
                // Deterministic content boundaries regain alignment after a local edit.
                rolling = (rolling << 1) &+ gear[Int(bytes[offset])]
                let size = offset + 1 - start
                // Repeated JSON text needs denser anchors to avoid fixed-offset
                // fallback amplifying an insertion across the remaining file.
                if size >= 32 * 1024 || (size >= 8 * 1024 && rolling & 0xff == 0) || offset == bytes.count - 1 {
                    let chunk = data.subdata(in: start..<(offset + 1)), digest = hash(chunk)
                    let descriptor = Chunk(file: name(digest), bytes: chunk.count, sha256: digest)
                    let destination = url.deletingLastPathComponent().appendingPathComponent(descriptor.file)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        guard try raw(destination, maximum: 32 * 1024) == chunk else { throw Failure.corrupt }
                    } else { try chunk.write(to: destination, options: options) }
                    chunks.append(descriptor); start = offset + 1; rolling = 0
                }
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let pointer = magic + (try encoder.encode(Manifest(bytes: data.count, sha256: hash(data), chunks: chunks)))
            _ = try manifest(pointer)
            try pointer.write(to: url, options: options.union(.atomic))
        } else { try data.write(to: url, options: options.union(.atomic)) }
        // Delete only verified old chunks after pointer publication. Cleanup failure
        // does not undo a successful commit or turn it into an apparent failure.
        let retained = Set(chunks.map(\.file))
        for chunk in previous?.chunks ?? [] where !retained.contains(chunk.file) {
            let old = url.deletingLastPathComponent().appendingPathComponent(chunk.file)
            if let contents = try? raw(old, maximum: 32 * 1024), hash(contents) == chunk.sha256 { try? FileManager.default.removeItem(at: old) }
        }
    }
}

/// Reading failure is never evidence that the photo has no saved memo.
enum PhotoMemoryNoteReadState: Equatable, Sendable {
    case idle, loading, loaded, failed

    func actionTitle(hasNote: Bool) -> String {
        switch self {
        case .idle, .loading: NSLocalizedString("メモを読み込み中", comment: "")
        case .loaded: hasNote ? NSLocalizedString("メモを編集", comment: "") : NSLocalizedString("メモを書く", comment: "")
        case .failed: NSLocalizedString("メモを開く", comment: "")
        }
    }

    var isLoading: Bool { self == .idle || self == .loading }
}

/// A read-only request reducer. Older completions cannot publish another
/// photo's memo, and cancellation is distinct from an empty successful read.
struct PhotoMemoryNoteReadingState: Equatable, Sendable {
    private(set) var identifier: String?
    private(set) var note: PhotoMemoryNote?
    private(set) var phase: PhotoMemoryNoteReadState = .idle
    private var request = UUID()

    mutating func begin(for identifier: String) -> UUID {
        request = UUID()
        self.identifier = identifier
        note = nil
        phase = .loading
        return request
    }

    mutating func complete(_ note: PhotoMemoryNote?, token: UUID) {
        guard request == token, phase == .loading else { return }
        self.note = note
        phase = .loaded
    }

    mutating func fail(token: UUID) {
        guard request == token, phase == .loading else { return }
        note = nil
        phase = .failed
    }

    mutating func cancel(token: UUID) {
        guard request == token, phase == .loading else { return }
        note = nil
        phase = .idle
    }
}

/// A measured value, not a diagnosis. A civil day is never inferred from a photo
/// or the memo's writing date. Device identity is kept out of portable data.
struct PhotoMemoWeightValue: Codable, Equatable, Sendable {
    let grams: Int
    let measuredOn: String?
    let catName: String?
    private enum CodingKeys: String, CodingKey { case grams, measuredOn, catName }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(grams, forKey: .grams)
        try values.encode(measuredOn, forKey: .measuredOn)
        try values.encode(catName, forKey: .catName)
    }

    func validate() throws {
        guard (1...100_000).contains(grams),
              catName.map({ !$0.isEmpty && $0.count <= 200 && $0.utf8.count <= 800 && !$0.contains("\0") }) ?? true,
              measuredOn.map(Self.validDay) ?? true else { throw PhotoMemoryNoteStoreError.invalidContext }
    }

    static func validDay(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard value.count == 10, parts.count == 3, parts[0].count == 4,
              parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return false }
        return calendar.dateComponents([.year, .month, .day], from: date) == components
    }

    var kilogramsText: String { String(format: "%.3f", Double(grams) / 1000).replacingOccurrences(of: "0+$", with: "", options: .regularExpression).replacingOccurrences(of: "\\.$", with: "", options: .regularExpression) }

    static func grams(from input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard text.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3})?$", options: .regularExpression) != nil,
              let value = Double(text), value > 0, value <= 100 else { return nil }
        return Int((value * 1000).rounded())
    }
}

struct PhotoMemoWeight: Codable, Equatable, Sendable {
    let value: PhotoMemoWeightValue
    /// Nil after portable restore. Never recover this by matching a name.
    let catID: UUID?
}

enum PhotoMemoWeightChange: Sendable {
    case unchanged
    case set(PhotoMemoWeight?)
    func applying(to old: PhotoMemoWeight?) -> PhotoMemoWeight? {
        switch self { case .unchanged: old; case .set(let value): value }
    }
}

struct PhotoMemoryNoteCat: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
}

/// A snapshot of a known capture date and the user's explicit cat assignments.
/// The store never derives identities or refreshes these names from Photos.
struct PhotoMemoryNoteContext: Codable, Equatable, Sendable {
    let capturedAt: Date?
    let cats: [PhotoMemoryNoteCat]
}

/// Private, device-local text. It is not a sharing caption or Widget payload.
struct PhotoMemoryNote: Codable, Equatable, Sendable {
    let id: UUID
    let text: String
    let updatedAt: Date
    let revision: String
    /// Nil for legacy notes: their original writing date was never stored.
    let writtenAt: Date?
    let context: PhotoMemoryNoteContext?
    var weight: PhotoMemoWeight? = nil
    var photoFile: String? = nil
    /// iCloud Photos identity, stored only inside the private encrypted backup.
    var photoCloudIdentifier: String? = nil

    init(
        id: UUID = UUID(),
        text: String,
        updatedAt: Date,
        revision: String,
        writtenAt: Date? = nil,
        context: PhotoMemoryNoteContext? = nil,
        weight: PhotoMemoWeight? = nil
    ) {
        self.id = id
        self.text = text
        self.updatedAt = updatedAt
        self.revision = revision
        self.writtenAt = writtenAt
        self.context = context
        self.weight = weight
    }
}

struct PhotoMemoryNoteRecord: Identifiable, Equatable, Sendable {
    let photoIdentifier: String
    let note: PhotoMemoryNote
    var id: UUID { note.id }
}

/// Portable payload deliberately omits device/account-specific archive bindings.
struct PhotoMemoryNoteSnapshot: Codable {
    let schemaVersion: Int
    var notes: [String: PhotoMemoryNote]
}

/// Exact identity only. Missing/ambiguous Photos mappings keep the saved JPEG
/// and note together under the saved key; they never attach to a guessed photo.
enum PhotoMemoryNoteRelink {
    static func apply(_ remote: PhotoMemoryNoteSnapshot, local: PhotoMemoryNoteSnapshot?,
                      resolved: [String: String]) -> PhotoMemoryNoteSnapshot {
        var result = remote, notes: [String: PhotoMemoryNote] = [:]
        let localIDs = Dictionary((local?.notes ?? [:]).filter { !$0.key.hasPrefix("saved:") }.map { ($0.value.id, $0.key) },
                                  uniquingKeysWith: { _, _ in "" })
        for (key, note) in remote.notes.sorted(by: { $0.key < $1.key }) {
            let target = localIDs[note.id].flatMap { $0.isEmpty ? nil : $0 }
                ?? note.photoCloudIdentifier.flatMap { resolved[$0] }
            if let target, !target.isEmpty, notes[target] == nil,
               remote.notes[target] == nil || target == key {
                notes[target] = note
            } else { notes[key] = note }
        }
        result.notes = notes
        return result
    }
}

/// Explicit consent and an outbox are device-local. Neither identifiers nor
/// consent are inferred from matching text or uploaded to CloudKit.
struct PhotoMemoryNoteReflection: Codable, Equatable, Sendable {
    let operationID: UUID
    let text: String
    let revision: String
    let writtenAt: Date?
    let updatedAt: Date
    let context: PhotoMemoryNoteContext?
    var conflictLocalRevision: String? = nil
    var conflictRemoteRevision: String? = nil
    var weight: PhotoMemoWeight? = nil
}

struct PhotoMemoryNoteArchiveBinding: Codable, Equatable, Sendable {
    let photoIdentifier: String
    let noteID: UUID
    let recordID: UUID
    let accountKey: String
    var archiveRevision: String
    var pending: PhotoMemoryNoteReflection? = nil
    var inFlight: PhotoMemoryNoteReflection? = nil
}

enum PhotoMemoryNoteStoreError: Error, LocalizedError, Equatable {
    case invalidIdentifier
    case tooLong
    case invalidRevision
    case invalidContext
    case conflict
    case unsupportedSchema(Int)
    case corruptedState
    case storageUnavailable
    /// 11/14: a new memo past `PhotoMemoryNoteStore.maximumNotes`.
    case limitReached

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier:
            NSLocalizedString("この写真のメモを開けません。", comment: "")
        case .tooLong:
            NSLocalizedString("メモは500文字以内で入力してください。", comment: "")
        case .invalidRevision, .conflict:
            NSLocalizedString("メモが先に変更されていました。書いた文をコピーしてから、開き直してください。", comment: "")
        case .invalidContext:
            NSLocalizedString("撮影日や写っている猫を保存できませんでした。写真を開き直してから、もう一度お試しください。", comment: "")
        case .unsupportedSchema:
            NSLocalizedString("このメモは新しいバージョンのアプリで書かれています。App Storeでアプリを最新にしてください。", comment: "")
        case .corruptedState:
            NSLocalizedString("メモを読み込めませんでした。書いたメモは消えていません。", comment: "")
        case .storageUnavailable:
            NSLocalizedString("メモを読み込んだり保存したりできませんでした。もう一度お試しください。", comment: "")
        case .limitReached:
            NSLocalizedString("写真のメモは3,000件までです。", comment: "") // maximumNotes
        }
    }
}

/// App-only persistence, separate from scan snapshots and shared favorites.
/// User-authored memories are eligible for the user's OS-managed backup.
/// This is not app-level sync or a guarantee of restoring PhotoKit links on a
/// different device. No code exports this store to sharing or diagnostics.
actor PhotoMemoryNoteStore {
    #if os(iOS)
    private static let sharedCache = PhotoMemoryNoteStoreCache()
    static var shared: PhotoMemoryNoteStore { sharedCache.current() }
#else
    static let shared = PhotoMemoryNoteStore()
#endif
    nonisolated static let maximumCharacters = 500
    /// 11/14: every memo is one JSON file read whole, so new memos stop at
    /// 3,000. Only adding stops: a file with more still opens and each memo
    /// in it can be changed or deleted. The file format is unchanged.
    nonisolated static let maximumNotes = 3_000

    private struct Header: Decodable {
        let schemaVersion: Int
    }

    private struct State: Codable {
        var schemaVersion = 2
        var notes: [String: PhotoMemoryNote] = [:]
        var archiveBindings: [String: PhotoMemoryNoteArchiveBinding]? = nil
    }

    private struct LegacyState: Decodable {
        var notes: [String: LegacyNote]
    }

    private struct LegacyNote: Decodable {
        var text: String
        var updatedAt: Date
        var revision: String
    }

    // There is one live shared actor. Also serialize injected instances in the
    // same app process so reopening a store cannot lose another photo's edit.
    private static let commitLock = NSLock()
    private let fileURLOverride: URL?

    init(fileURL: URL? = nil) {
#if os(iOS)
        fileURLOverride = fileURL ?? AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
#else
        fileURLOverride = fileURL
#endif
    }

    func note(for identifier: String) throws -> PhotoMemoryNote? {
        try Self.validate(identifier: identifier)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        return try load(from: resolvedFileURL()).notes[identifier]
    }

    /// True when a memo for a photo without one cannot be added (11/14).
    func isFull() throws -> Bool {
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        return try load(from: resolvedFileURL()).notes.count >= Self.maximumNotes
    }

    func photoURL(for id: UUID) throws -> URL? {
        guard let record = try record(id: id) else { return nil }
        guard let name = Self.photoName(of: record.note) else { throw PhotoMemoryNoteStoreError.corruptedState }
        let url = try resolvedFileURL().deletingLastPathComponent().appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The copied photo's file name, or nil when the stored name is not one
    /// this store writes (`<UUID>.jpg`, no folder).
    nonisolated static func photoName(of note: PhotoMemoryNote) -> String? {
        let name = note.photoFile ?? note.id.uuidString + ".jpg"
        guard name.hasSuffix(".jpg"), UUID(uuidString: String(name.dropLast(4))) != nil,
              name == URL(fileURLWithPath: name).lastPathComponent else { return nil }
        return name
    }

    /// 11/21: the memo list reads the file once. A memo whose photo name is
    /// broken is still listed, without its photo; the others are unaffected.
    func recordsWithPhotos() throws -> (records: [PhotoMemoryNoteRecord], photos: [UUID: URL]) {
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        let records = Self.sortedRecords(try load(from: url))
        let directory = url.deletingLastPathComponent()
        var photos: [UUID: URL] = [:]
        for record in records {
            guard let name = Self.photoName(of: record.note) else { continue }
            let file = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { photos[record.id] = file }
        }
        return (records, photos)
    }

    /// These APIs need no photo access. A missing original never deletes text.
    func records() throws -> [PhotoMemoryNoteRecord] {
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        return Self.sortedRecords(try load(from: resolvedFileURL()))
    }

    private static func sortedRecords(_ state: State) -> [PhotoMemoryNoteRecord] {
        state.notes.map {
            PhotoMemoryNoteRecord(photoIdentifier: $0.key, note: $0.value)
        }.sorted {
            if $0.note.updatedAt != $1.note.updatedAt {
                return $0.note.updatedAt > $1.note.updatedAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// 11/20: memos restored before their photo was on this iPhone stay under
    /// `saved:<id>` with the photo's iCloud identifier. These are the
    /// identifiers still waiting; none is dropped because a lookup failed.
    func waitingPhotoCloudIdentifiers() throws -> [String] {
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        let state = try load(from: resolvedFileURL())
        var waiting = Set<String>()
        for (key, note) in state.notes where key.hasPrefix("saved:") && state.archiveBindings?[key] == nil {
            if let cloud = note.photoCloudIdentifier, !cloud.isEmpty { waiting.insert(cloud) }
        }
        return waiting.sorted()
    }

    /// Moves a waiting memo onto its photo once the photo is here (`resolved`:
    /// iCloud identifier to a local identifier present in the library). Exact
    /// identity only; a photo that already has a memo keeps it, and the saved
    /// memo stays waiting. Returns how many memos moved.
    @discardableResult
    func relinkWaitingNotes(resolved: [String: String]) throws -> Int {
        guard !resolved.isEmpty else { return 0 }
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        var moved = 0
        for (key, note) in state.notes.sorted(by: { $0.key < $1.key }) {
            guard key.hasPrefix("saved:"), state.archiveBindings?[key] == nil,
                  let cloud = note.photoCloudIdentifier, let target = resolved[cloud],
                  !target.hasPrefix("saved:"), (try? Self.validate(identifier: target)) != nil,
                  state.notes[target] == nil, state.archiveBindings?[target] == nil else { continue }
            state.notes[key] = nil
            state.notes[target] = note
            moved += 1
        }
        if moved > 0 { try commit(state, to: url) }
        return moved
    }

    func record(id: UUID) throws -> PhotoMemoryNoteRecord? {
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let entry = try load(from: resolvedFileURL()).notes.first(where: { $0.value.id == id }) else {
            return nil
        }
        return PhotoMemoryNoteRecord(photoIdentifier: entry.key, note: entry.value)
    }

    func save(
        text: String,
        for identifier: String,
        expectedRevision: String?,
        context: PhotoMemoryNoteContext? = nil,
        weightChange: PhotoMemoWeightChange = .unchanged
    ) throws -> PhotoMemoryNote? {
        try Self.validate(identifier: identifier)
        let normalized = try Self.normalizedText(text)
        try Self.validate(revision: expectedRevision)
        let context = try Self.normalizedContext(context)

        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }

        let url = try resolvedFileURL()
        var state = try load(from: url)
        let existing = state.notes[identifier]
        guard existing?.revision == expectedRevision else {
            throw PhotoMemoryNoteStoreError.conflict
        }
        return try save(normalized: normalized, for: identifier, existing: existing,
                        context: context, weightChange: weightChange, state: &state, to: url)
    }

    func save(
        text: String,
        recordID: UUID,
        expectedRevision: String,
        weightChange: PhotoMemoWeightChange = .unchanged
    ) throws -> PhotoMemoryNoteRecord? {
        let normalized = try Self.normalizedText(text)
        try Self.validate(revision: expectedRevision)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        guard let entry = state.notes.first(where: { $0.value.id == recordID }),
              entry.value.revision == expectedRevision else {
            throw PhotoMemoryNoteStoreError.conflict
        }
        guard let note = try save(normalized: normalized, for: entry.key, existing: entry.value,
                                  context: nil, weightChange: weightChange, state: &state, to: url) else { return nil }
        return PhotoMemoryNoteRecord(photoIdentifier: entry.key, note: note)
    }

    func delete(id: UUID, expectedRevision: String) throws {
        _ = try save(text: "", recordID: id, expectedRevision: expectedRevision, weightChange: .set(nil))
    }

    func archiveBinding(for identifier: String) throws -> PhotoMemoryNoteArchiveBinding? {
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        return try load(from: resolvedFileURL()).archiveBindings?[identifier]
    }

    func archiveBindings() throws -> [PhotoMemoryNoteArchiveBinding] {
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        return Array((try load(from: resolvedFileURL()).archiveBindings ?? [:]).values)
    }

    /// Consent is committed only against the exact note the user confirmed.
    func bindArchive(record: PhotoMemoryNoteRecord, recordID: UUID, accountKey: String,
                     archiveRevision: String, replacingDeletedRecordID: UUID? = nil) throws {
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        guard state.notes[record.photoIdentifier] == record.note,
              Self.validDigest(accountKey), Self.validDigest(archiveRevision) else {
            throw PhotoMemoryNoteStoreError.conflict
        }
        if let old = state.archiveBindings?[record.photoIdentifier],
           old.recordID != recordID || old.accountKey != accountKey {
            // Do not move an existing consent/outbox to another account.
            guard old.accountKey == accountKey, old.recordID == replacingDeletedRecordID else { throw PhotoMemoryNoteStoreError.conflict }
        }
        var bindings = state.archiveBindings ?? [:]
        if let old = bindings[record.photoIdentifier] {
            guard old.recordID == replacingDeletedRecordID || (old.pending == nil && old.inFlight == nil) else { throw PhotoMemoryNoteStoreError.conflict }
        }
        bindings[record.photoIdentifier] = PhotoMemoryNoteArchiveBinding(
            photoIdentifier: record.photoIdentifier, noteID: record.id, recordID: recordID,
            accountKey: accountKey, archiveRevision: archiveRevision)
        state.archiveBindings = bindings; state.schemaVersion = max(3, state.schemaVersion)
        try commit(state, to: url)
    }

    /// Once promoted, the payload/operation ID stays fixed across interruption.
    /// Later edits replace only pending, never the request already in flight.
    func beginReflection(for identifier: String, accountKey: String) throws -> PhotoMemoryNoteArchiveBinding? {
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        guard var binding = state.archiveBindings?[identifier], binding.accountKey == accountKey else { return nil }
        if binding.inFlight == nil, let pending = binding.pending {
            binding.inFlight = pending; binding.pending = nil
            state.archiveBindings?[identifier] = binding
            try commit(state, to: url)
        }
        return binding
    }

    func finishReflection(for identifier: String, accountKey: String, operationID: UUID,
                          archiveRevision: String) throws {
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        guard var binding = state.archiveBindings?[identifier], binding.accountKey == accountKey,
              Self.validDigest(archiveRevision) else {
            throw PhotoMemoryNoteStoreError.conflict
        }
        if binding.inFlight == nil, binding.archiveRevision == archiveRevision { return }
        guard binding.inFlight?.operationID == operationID else { throw PhotoMemoryNoteStoreError.conflict }
        binding.archiveRevision = archiveRevision; binding.inFlight = nil
        state.archiveBindings?[identifier] = binding
        try commit(state, to: url)
    }

    /// Accept an already fetched version only while no local edit is queued.
    /// This never makes a new PhotoKit relationship or calls the network.
    func acceptArchiveText(binding expected: PhotoMemoryNoteArchiveBinding, text: String,
                           writtenAt: Date?, updatedAt: Date, archiveRevision: String,
                           weightValue: PhotoMemoWeightValue? = nil, memoSchema: Int = 1) throws -> PhotoMemoryNoteRecord? {
        let text = try Self.normalizedText(text)
        try weightValue?.validate()
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        guard var binding = state.archiveBindings?[expected.photoIdentifier], binding == expected,
              binding.pending == nil, binding.inFlight == nil,
              Self.validDigest(archiveRevision), updatedAt.timeIntervalSinceReferenceDate.isFinite,
              writtenAt?.timeIntervalSinceReferenceDate.isFinite ?? true else { throw PhotoMemoryNoteStoreError.conflict }
        let old = state.notes[binding.photoIdentifier]
        guard memoSchema == 1 || memoSchema == 2,
              weightValue == nil || memoSchema == 2,
              memoSchema == 2 || old?.weight == nil else { throw PhotoMemoryNoteStoreError.conflict }
        let weight = weightValue.map { PhotoMemoWeight(value: $0, catID: old?.weight?.value == $0 ? old?.weight?.catID : nil) }
        if binding.archiveRevision == archiveRevision, (old?.text ?? "") == text, old?.weight == weight {
            return old.map { PhotoMemoryNoteRecord(photoIdentifier: binding.photoIdentifier, note: $0) }
        }
        let note: PhotoMemoryNote?
        if text.isEmpty && weight == nil { note = nil }
        else if old?.text == text && old?.weight == weight { note = old }
        else {
            note = PhotoMemoryNote(id: binding.noteID, text: text, updatedAt: updatedAt,
                revision: UUID().uuidString, writtenAt: old?.writtenAt ?? writtenAt, context: old?.context, weight: weight)
        }
        state.notes[binding.photoIdentifier] = note
        binding.archiveRevision = archiveRevision
        state.archiveBindings?[binding.photoIdentifier] = binding
        if weight != nil || old?.weight != nil { state.schemaVersion = 4 }
        try commit(state, to: url)
        if note == nil { removePhotoIfUnnamed(of: old, at: url) }
        return note.map { PhotoMemoryNoteRecord(photoIdentifier: binding.photoIdentifier, note: $0) }
    }

    func stageConflictResolution(binding expected: PhotoMemoryNoteArchiveBinding, expectedNoteRevision: String?,
                                 text: String, operationID: UUID, localRevision: String, remoteRevision: String,
                                 weightChange: PhotoMemoWeightChange = .unchanged) throws {
        let text = try Self.normalizedText(text)
        Self.commitLock.lock(); defer { Self.commitLock.unlock() }
        let url = try resolvedFileURL()
        var state = try load(from: url)
        guard var binding = state.archiveBindings?[expected.photoIdentifier], binding == expected,
              state.notes[binding.photoIdentifier]?.revision == expectedNoteRevision,
              Self.validDigest(localRevision), Self.validDigest(remoteRevision) else { throw PhotoMemoryNoteStoreError.conflict }
        let old = state.notes[binding.photoIdentifier], now = Date(), revision = UUID().uuidString
        let weight = weightChange.applying(to: old?.weight)
        try weight?.value.validate()
        var note = text.isEmpty && weight == nil ? nil : PhotoMemoryNote(id: binding.noteID, text: text, updatedAt: now,
            revision: revision, writtenAt: old?.writtenAt, context: old?.context, weight: weight)
        state.notes[binding.photoIdentifier] = note
        binding.inFlight = PhotoMemoryNoteReflection(operationID: operationID, text: text, revision: revision,
            writtenAt: old?.writtenAt, updatedAt: now, context: old?.context,
            conflictLocalRevision: localRevision, conflictRemoteRevision: remoteRevision, weight: weight)
        binding.pending = nil
        state.archiveBindings?[binding.photoIdentifier] = binding
        if weight != nil || old?.weight != nil { state.schemaVersion = 4 }
        try commit(state, to: url)
    }

    private static func validDigest(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Called only inside the shared commit lock, after reading current state.
    private func save(
        normalized text: String,
        for identifier: String,
        existing: PhotoMemoryNote?,
        context: PhotoMemoryNoteContext?,
        weightChange: PhotoMemoWeightChange,
        state: inout State,
        to url: URL
    ) throws -> PhotoMemoryNote? {
        let preservedContext = existing?.context ?? context
        let weight = weightChange.applying(to: existing?.weight)
        try weight?.value.validate()
        // Same text with newly available context is still a real mutation.
        if existing?.text == text, existing?.context == preservedContext, existing?.weight == weight { return existing }
        if existing == nil, text.isEmpty, weight == nil { return nil }
        if existing == nil, state.notes.count >= Self.maximumNotes { throw PhotoMemoryNoteStoreError.limitReached }

        let now = Date()
        var note = text.isEmpty && weight == nil ? nil : PhotoMemoryNote(
            id: existing?.id ?? state.archiveBindings?[identifier]?.noteID ?? UUID(),
            text: text,
            updatedAt: now,
            revision: UUID().uuidString,
            writtenAt: existing == nil ? now : existing?.writtenAt,
            context: preservedContext, weight: weight
        )
        note?.photoFile = existing?.photoFile
        note?.photoCloudIdentifier = existing?.photoCloudIdentifier
        state.notes[identifier] = note
        if var binding = state.archiveBindings?[identifier] {
            binding.pending = PhotoMemoryNoteReflection(operationID: UUID(), text: text,
                revision: note?.revision ?? UUID().uuidString,
                writtenAt: note?.writtenAt ?? existing?.writtenAt, updatedAt: now, context: preservedContext, weight: weight)
            state.archiveBindings?[identifier] = binding
        }
        if weight != nil || existing?.weight != nil { state.schemaVersion = 4 }
        try commit(state, to: url)
        if note == nil { removePhotoIfUnnamed(of: existing, at: url) }
        // Do not expose a new revision until the atomic write succeeds.
        return note
    }

    /// 11/21: a deleted memo's copied photo leaves this iPhone with it, only
    /// when the saved file, read again after the deletion, names it nowhere
    /// (another memo, or the copy 保存 carries). Unreadable: nothing is removed.
    /// Called inside commitLock, after a successful commit.
    private func removePhotoIfUnnamed(of deleted: PhotoMemoryNote?, at url: URL) {
        guard let deleted, let name = Self.photoName(of: deleted),
              let saved = try? load(from: url) else { return }
        guard !saved.notes.values.contains(where: { $0.photoFile == name || $0.id.uuidString + ".jpg" == name }) else { return }
        let file = url.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
    }

    private static func normalizedText(_ text: String) throws -> String {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count <= maximumCharacters else {
            throw PhotoMemoryNoteStoreError.tooLong
        }
        return normalized
    }

    private static func validate(revision: String?) throws {
        if let revision, UUID(uuidString: revision) == nil {
            throw PhotoMemoryNoteStoreError.invalidRevision
        }
    }

    private static func normalizedContext(_ context: PhotoMemoryNoteContext?) throws -> PhotoMemoryNoteContext? {
        guard let context else { return nil }
        guard context.capturedAt?.timeIntervalSinceReferenceDate.isFinite ?? true,
              Set(context.cats.map(\.id)).count == context.cats.count else {
            throw PhotoMemoryNoteStoreError.invalidContext
        }
        let cats = try context.cats.map { cat in
            let name = cat.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.contains("\0") else {
                throw PhotoMemoryNoteStoreError.invalidContext
            }
            return PhotoMemoryNoteCat(id: cat.id, name: name)
        }
        if context.capturedAt == nil, cats.isEmpty { return nil }
        return PhotoMemoryNoteContext(capturedAt: context.capturedAt, cats: cats)
    }

    private static func validate(identifier: String) throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              identifier.utf8.count <= 1_024,
              !identifier.contains("\0") else {
            throw PhotoMemoryNoteStoreError.invalidIdentifier
        }
    }

    private func resolvedFileURL() throws -> URL {
        if let fileURLOverride {
            guard fileURLOverride.isFileURL else {
                throw PhotoMemoryNoteStoreError.storageUnavailable
            }
            return fileURLOverride
        }
#if os(iOS)
        return AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
#else
        do {
            return try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: false
            )
            .appendingPathComponent("PhotoMemoryNotes", isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
        } catch {
            throw PhotoMemoryNoteStoreError.storageUnavailable
        }
#endif
    }

    private func load(from url: URL) throws -> State {
        let data: Data
        do {
            data = try AppRecordJSON.read(url)
        } catch {
            let failure = error as NSError
            // Only an explicit missing-file result can bootstrap empty state.
            // Permission, Data Protection and other read failures must not.
            if failure.domain == NSCocoaErrorDomain,
               failure.code == CocoaError.Code.fileReadNoSuchFile.rawValue
                || failure.code == CocoaError.Code.fileNoSuchFile.rawValue {
                return State()
            }
            throw PhotoMemoryNoteStoreError.storageUnavailable
        }

        let decoder = JSONDecoder()
        let header: Header
        do {
            header = try decoder.decode(Header.self, from: data)
        } catch {
            throw PhotoMemoryNoteStoreError.corruptedState
        }
        guard (1...4).contains(header.schemaVersion) else {
            throw PhotoMemoryNoteStoreError.unsupportedSchema(header.schemaVersion)
        }
        let state: State
        do {
            if header.schemaVersion == 1 {
                let legacy = try decoder.decode(LegacyState.self, from: data)
                // Keep revision and updatedAt exactly as stored. UUIDs become
                // observable only after the one atomic migration succeeds.
                state = State(notes: legacy.notes.mapValues {
                    PhotoMemoryNote(text: $0.text, updatedAt: $0.updatedAt, revision: $0.revision)
                })
            } else {
                state = try decoder.decode(State.self, from: data)
            }
            guard Set(state.notes.values.map(\.id)).count == state.notes.count else {
                throw PhotoMemoryNoteStoreError.corruptedState
            }
            for (identifier, note) in state.notes {
                try Self.validate(identifier: identifier)
                try note.weight?.value.validate()
                guard !note.text.isEmpty || note.weight != nil else { throw PhotoMemoryNoteStoreError.corruptedState }
                guard note.weight == nil || state.schemaVersion == 4,
                      note.text == note.text.trimmingCharacters(in: .whitespacesAndNewlines),
                      note.text.count <= Self.maximumCharacters,
                      note.photoCloudIdentifier.map({ !$0.isEmpty && $0.utf8.count <= 4096 }) ?? true,
                      UUID(uuidString: note.revision) != nil,
                      note.updatedAt.timeIntervalSinceReferenceDate.isFinite,
                      note.writtenAt?.timeIntervalSinceReferenceDate.isFinite ?? true,
                      try Self.normalizedContext(note.context) == note.context else {
                    throw PhotoMemoryNoteStoreError.corruptedState
                }
            }
            guard state.archiveBindings == nil || state.schemaVersion >= 3 else {
                throw PhotoMemoryNoteStoreError.corruptedState
            }
            let bindings = Array((state.archiveBindings ?? [:]).values)
            guard Set(bindings.map(\.noteID)).count == bindings.count,
                  Set(bindings.map { $0.accountKey + ":" + $0.recordID.uuidString }).count == bindings.count else {
                throw PhotoMemoryNoteStoreError.corruptedState
            }
            for (identifier, binding) in state.archiveBindings ?? [:] {
                try Self.validate(identifier: identifier)
                guard binding.photoIdentifier == identifier, Self.validDigest(binding.accountKey),
                      Self.validDigest(binding.archiveRevision),
                      state.notes[identifier].map({ $0.id == binding.noteID }) ?? true else {
                    throw PhotoMemoryNoteStoreError.corruptedState
                }
                for operation in [binding.pending, binding.inFlight].compactMap({ $0 }) {
                    try operation.weight?.value.validate()
                    guard operation.weight == nil || state.schemaVersion == 4 else { throw PhotoMemoryNoteStoreError.corruptedState }
                    guard try Self.normalizedText(operation.text) == operation.text,
                          UUID(uuidString: operation.revision) != nil,
                          operation.updatedAt.timeIntervalSinceReferenceDate.isFinite,
                          operation.writtenAt?.timeIntervalSinceReferenceDate.isFinite ?? true,
                          operation.conflictLocalRevision.map(Self.validDigest) ?? true,
                          operation.conflictRemoteRevision.map(Self.validDigest) ?? true,
                          (operation.conflictLocalRevision == nil) == (operation.conflictRemoteRevision == nil),
                          try Self.normalizedContext(operation.context) == operation.context else {
                        throw PhotoMemoryNoteStoreError.corruptedState
                    }
                }
            }
        } catch {
            throw PhotoMemoryNoteStoreError.corruptedState
        }
        // Every caller holds commitLock, including reads. Migration write
        // errors must remain storage errors and leave the v1 bytes untouched.
        if header.schemaVersion == 1 { try commit(state, to: url) }
        return state
    }

    private func commit(_ state: State, to url: URL) throws {
        do {
#if os(iOS)
            AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
            try AppRecordDataset.requireWritable(url)
#endif
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(state)
            var directory = url.deletingLastPathComponent()
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
#if os(iOS)
            try manager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: directory.path
            )
#endif
            var values = URLResourceValues()
            values.isExcludedFromBackup = false
            try directory.setResourceValues(values)
            guard try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
                .isExcludedFromBackup == false else {
                throw PhotoMemoryNoteStoreError.storageUnavailable
            }
#if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtection]
#else
            let options: Data.WritingOptions = [.atomic]
#endif
            // Foundation writes an auxiliary file and replaces the original
            // only after a successful write. Protection applies during writing;
            // the parent has already been protected. User-authored text is
            // eligible for OS backup. No fallible mutation follows the commit.
            try AppRecordJSON.write(data, to: url, options: options)
            NotificationCenter.default.post(name: Notification.Name("neko.app-records.committed.v1"), object: url)
        } catch {
            throw PhotoMemoryNoteStoreError.storageUnavailable
        }
    }
}

/// Read-only library presentation. Current explicit membership overrides saved
/// history; absent authoritative membership means unassigned, never name matching.
enum PhotoMemoryNoteLibraryPolicy {
    static func identifiers(photoIdentifier: String?, saved: Set<String>,
                            current: [String: Set<String>]?, registered: Set<String>) -> Set<String> {
        let identifiers: Set<String>
        if let photoIdentifier, let current { identifiers = current[photoIdentifier] ?? [] }
        else { identifiers = saved }
        return identifiers.intersection(registered)
    }

    static func includes(selected: String?, identifiers: Set<String>) -> Bool {
        guard let selected else { return true }
        return selected == "unassigned" ? identifiers.isEmpty : identifiers.contains(selected)
    }

    enum Sort: String, CaseIterable {
        case captured, updated
        var title: String { self == .captured ? NSLocalizedString("撮影順", comment: "") : NSLocalizedString("更新順", comment: "") }
        func date(captured: Date, updated: Date) -> Date { self == .captured ? captured : updated }
    }
}

#if os(iOS)
private final class PhotoMemoryNoteStoreCache: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (String, PhotoMemoryNoteStore)?
    func current() -> PhotoMemoryNoteStore {
        lock.lock(); defer { lock.unlock() }
        let url = AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
        let key = AppRecordDataset.sharedStoreKey(url)
        if let value, value.0 == key { return value.1 }
        let store = PhotoMemoryNoteStore(fileURL: url); value = (key, store); return store
    }
}
#endif
