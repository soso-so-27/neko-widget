import CryptoKit
import Foundation

/// A delivered photo and its shared record use the same explicit identity.
/// It never guesses a relationship to older randomly identified photo records.
enum FamilyRecordSourceIdentity {
    static func recordID(spaceID: String, momentID: String) throws -> String {
        guard PairingValidation.isOpaqueIdentifier(spaceID), PairingValidation.isOpaqueIdentifier(momentID) else {
            throw FamilyRecordError.invalid
        }
        let context = try PairingCanonicalEncoder.encode(["NW.FAMILY-RECORD.MOMENT.1", spaceID, momentID])
        var bytes = Array(SHA256.hash(data: context).prefix(16))
        // The existing relay accepts only the UUID-v4 spelling. This is an
        // opaque deterministic record key, never an authentication capability.
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
            .uuidString.lowercased()
    }

    static func existingPhoto(in catalog: FamilyRecordCatalog, momentID: String) throws -> FamilyRecordRow? {
        let id = try recordID(spaceID: catalog.spaceID, momentID: momentID)
        guard let row = catalog.records.first(where: { $0.id == id }) else { return nil }
        guard row.kind == .photo, row.entryID == id else { throw FamilyRecordError.invalid }
        // A tombstone is still an existing photo. It must never become a new upload.
        return row
    }
}

/// Prepared once and persisted before delivery commit. Retrying must reuse the
/// exact ciphertext: the relay binds its idempotency key to the request bytes.
struct FamilyRecordCommitPayload: Codable, Equatable, Sendable {
    let photoID: String
    let photoCiphertext: String
    let wordsID: String?
    let wordsCiphertext: String?

    static func captionID(spaceID: String, photoID: String) throws -> String {
        try FamilyRecordSourceIdentity.recordID(spaceID: spaceID, momentID: "memo-" + photoID)
    }

    static func prepare(jpeg: Data, capturedAt: Date?, caption: String?,
                        spaceID: String, momentID: String, authorID: String,
                        roomKey: Data) throws -> Self {
        let photoID = try FamilyRecordSourceIdentity.recordID(spaceID: spaceID, momentID: momentID)
        let photo = FamilyRecordPayload(schemaVersion: 1, text: nil, jpeg: jpeg, capturedAt: capturedAt)
        let photoCiphertext = try FamilyRecordCrypto.seal(photo, roomKey: roomKey, spaceID: spaceID,
            id: photoID, entryID: photoID, kind: .photo, authorID: authorID, revision: 1)
            .base64URLEncodedString()
        let text = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let wordsID = text.isEmpty ? nil : try captionID(spaceID: spaceID, photoID: photoID)
        let wordsCiphertext = try wordsID.map { id in
            try FamilyRecordCrypto.seal(.words(text), roomKey: roomKey, spaceID: spaceID,
                id: id, entryID: photoID, kind: .words, authorID: authorID, revision: 1)
                .base64URLEncodedString()
        }
        return Self(photoID: photoID, photoCiphertext: photoCiphertext,
                    wordsID: wordsID, wordsCiphertext: wordsCiphertext)
    }
}

enum FamilyRecordError: Error, LocalizedError {
    case unavailable, changed, invalid, textTooLong
    var errorDescription: String? {
        switch self {
        case .unavailable: return NSLocalizedString("いまはメモを開けません。少し待ってから、もう一度お試しください。", comment: "")
        case .changed: return NSLocalizedString("写真かまどに変更がありました。内容を確かめて、もう一度お試しください。", comment: "")
        case .invalid: return NSLocalizedString("写真とメモを読み込めませんでした。", comment: "")
        case .textTooLong: return NSLocalizedString("メモは500文字以内にしてください。", comment: "")
        }
    }
}

struct FamilyRecordRow: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, words }
    enum State: String, Codable, Sendable { case active, withdrawn }
    let id: String
    let entryID: String
    let kind: Kind
    let authorID: String
    let revision: Int
    let state: State
    let keyEpoch: Int
    let ciphertext: String?
    let createdAt: Double
    let updatedAt: Double

    func validated() throws -> Self {
        guard UUID(uuidString: id) != nil, UUID(uuidString: entryID) != nil,
              PairingValidation.isOpaqueIdentifier(authorID), revision > 0,
              keyEpoch == 1, createdAt.isFinite, updatedAt.isFinite, updatedAt >= createdAt,
              kind != .photo || entryID == id,
              state != .withdrawn || ciphertext == nil else { throw FamilyRecordError.invalid }
        return self
    }
}

struct FamilyRecordCatalog: Decodable, Sendable {
    let schemaVersion: Int
    let spaceID: String
    let participantID: String
    let maximumPhotos: Int
    let records: [FamilyRecordRow]

    func validated(spaceID: String, participantID: String) throws -> Self {
        guard schemaVersion == 1, self.spaceID == spaceID, self.participantID == participantID,
              records.count <= 1100, Set(records.map(\.id)).count == records.count,
              maximumPhotos == 100 else { throw FamilyRecordError.invalid }
        let photoIDs = Set(records.filter { $0.kind == .photo }.map(\.id))
        for row in records {
            _ = try row.validated()
            guard row.kind != .words || photoIDs.contains(row.entryID) else { throw FamilyRecordError.invalid }
        }
        return self
    }
}

struct FamilyRecordPayload: Codable, Sendable {
    let schemaVersion: Int
    let text: String?
    let jpeg: Data?
    let capturedAt: Date?

    static func words(_ text: String) throws -> Self {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw FamilyRecordError.invalid }
        guard value.count <= 500 else { throw FamilyRecordError.textTooLong }
        return Self(schemaVersion: 1, text: value, jpeg: nil, capturedAt: nil)
    }
    func validated(kind: FamilyRecordRow.Kind) throws -> Self {
        guard schemaVersion == 1 else { throw FamilyRecordError.invalid }
        switch kind {
        case .photo:
            guard text == nil, let jpeg, !jpeg.isEmpty, jpeg.count <= 1024 * 1024,
                  capturedAt?.timeIntervalSince1970.isFinite != false else { throw FamilyRecordError.invalid }
        case .words:
            guard jpeg == nil, capturedAt == nil, let text,
                  try Self.words(text).text == text else { throw FamilyRecordError.invalid }
        }
        return self
    }
}

struct FamilyRecordPhotoContent: Sendable {
    let jpeg: Data
    let capturedAt: Date?
}

enum FamilyRecordPortableFiles {
    static func files(index: Int, photo: FamilyRecordRow, records: [FamilyRecordRow],
                      words: [String: String], participantID: String,
                      image: FamilyRecordPhotoContent?) throws -> [(name: String, data: Data)] {
        guard photo.kind == .photo, (photo.state == .active) == (image != nil), index >= 0 else {
            throw FamilyRecordError.invalid
        }
        // ASCII member names work with older ZIP readers; the text remains Japanese.
        let prefix = String(format: "%03d/", index + 1)
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func stamp(_ seconds: Double) -> String { date.string(from: Date(timeIntervalSince1970: seconds)) }
        var lines = [String(format: NSLocalizedString("写真 %@", comment: ""), "\(index + 1)")]
        lines.append(String(format: NSLocalizedString("写真を追加した人: %@", comment: ""), "\(photo.authorID == participantID ? NSLocalizedString("自分", comment: "") : NSLocalizedString("相手", comment: ""))"))
        lines.append(String(format: NSLocalizedString("写真の追加日: %@", comment: ""), "\(stamp(photo.createdAt))"))
        if photo.updatedAt > photo.createdAt { lines.append(String(format: NSLocalizedString("写真の更新日: %@", comment: ""), "\(stamp(photo.updatedAt))")) }
        var files: [(name: String, data: Data)] = []
        if let image {
            if let capturedAt = image.capturedAt { lines.append(String(format: NSLocalizedString("撮影日: %@", comment: ""), "\(date.string(from: capturedAt))")) }
            files.append((prefix + "photo.jpg", image.jpeg))
        } else { lines.append(NSLocalizedString("写真: 取り下げ済み（画像は含まれません）", comment: "")) }
        let notes = records.filter { $0.kind == .words && $0.entryID == photo.id && $0.state == .active }
            .sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
        for (number, note) in notes.enumerated() {
            guard let text = words[note.id] else { throw FamilyRecordError.invalid }
            lines.append(String(format: NSLocalizedString("\nメモ %@", comment: ""), "\(number + 1)"))
            lines.append(String(format: NSLocalizedString("書いた人: %@", comment: ""), "\(note.authorID == participantID ? NSLocalizedString("自分", comment: "") : NSLocalizedString("相手", comment: ""))"))
            lines.append(String(format: NSLocalizedString("書いた日: %@", comment: ""), "\(stamp(note.createdAt))"))
            if note.updatedAt > note.createdAt { lines.append(String(format: NSLocalizedString("更新日: %@", comment: ""), "\(stamp(note.updatedAt))")) }
            lines.append(text)
        }
        files.append((prefix + "memo.txt", Data((lines.joined(separator: "\n") + "\n").utf8)))
        return files
    }
}

enum FamilyRecordCrypto {
    private static func key(roomKey: Data, spaceID: String) throws -> SymmetricKey {
        guard roomKey.count == 32, PairingValidation.isOpaqueIdentifier(spaceID) else { throw FamilyRecordError.invalid }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: roomKey),
            salt: Data(spaceID.utf8), info: Data("NW.FAMILY-RECORD.1".utf8), outputByteCount: 32)
    }
    private static func context(spaceID: String, id: String, entryID: String,
                                kind: FamilyRecordRow.Kind, authorID: String, revision: Int) throws -> Data {
        try PairingCanonicalEncoder.encode(["NW.FAMILY-RECORD.1", spaceID, id, entryID,
            kind.rawValue, authorID, String(revision)])
    }
    static func seal(_ payload: FamilyRecordPayload, roomKey: Data, spaceID: String, id: String,
                     entryID: String, kind: FamilyRecordRow.Kind, authorID: String, revision: Int) throws -> Data {
        let encoded = try JSONEncoder().encode(payload.validated(kind: kind))
        guard let result = try AES.GCM.seal(encoded, using: key(roomKey: roomKey, spaceID: spaceID),
            authenticating: context(spaceID: spaceID, id: id, entryID: entryID, kind: kind,
                authorID: authorID, revision: revision)).combined else { throw FamilyRecordError.invalid }
        return result
    }
    static func open(_ data: Data, row: FamilyRecordRow, roomKey: Data, spaceID: String) throws -> FamilyRecordPayload {
        _ = try row.validated()
        guard row.state == .active, data.count <= 2 * 1024 * 1024 else { throw FamilyRecordError.invalid }
        let decoded = try AES.GCM.open(AES.GCM.SealedBox(combined: data),
            using: key(roomKey: roomKey, spaceID: spaceID),
            authenticating: context(spaceID: spaceID, id: row.id, entryID: row.entryID, kind: row.kind,
                authorID: row.authorID, revision: row.revision))
        return try JSONDecoder().decode(FamilyRecordPayload.self, from: decoded).validated(kind: row.kind)
    }
}

/// Withdrawn photo IDs that the server last confirmed for one window.
/// Tombstones are irreversible, so a remembered set can only hide more photos.
/// It lets already-delivered local photos stay visible while the catalog
/// cannot be refreshed (for example offline), as the Widget already does.
/// Only opaque record IDs are stored: never photo bytes, words or the window ID.
struct FamilyRecordTombstoneCache {
    static let maximumCount = 1100
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Nil means "never confirmed" (or unreadable): callers keep failing closed.
    func load(spaceID: String) -> Set<String>? {
        guard let key = Self.key(spaceID: spaceID),
              let values = defaults.array(forKey: key) as? [String],
              values.count <= Self.maximumCount else { return nil }
        let ids = Set(values.filter { UUID(uuidString: $0) != nil })
        return ids.count == values.count ? ids : nil
    }

    /// Call only with a catalog already validated for the expected window.
    func remember(_ catalog: FamilyRecordCatalog) {
        guard let key = Self.key(spaceID: catalog.spaceID) else { return }
        let withdrawn = catalog.records.filter { $0.kind == .photo && $0.state == .withdrawn }.map(\.id)
        let merged = (load(spaceID: catalog.spaceID) ?? []).union(withdrawn)
        guard merged.count <= Self.maximumCount else {
            // Too many to keep exactly: forget, so the next open waits for the server.
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(merged.sorted(), forKey: key)
    }

    func forget(spaceID: String) {
        guard let key = Self.key(spaceID: spaceID) else { return }
        defaults.removeObject(forKey: key)
    }

    private static func key(spaceID: String) -> String? {
        guard PairingValidation.isOpaqueIdentifier(spaceID) else { return nil }
        let digest = SHA256.hash(data: Data("NW.FAMILY-RECORD.TOMBSTONES.1|\(spaceID)".utf8))
        return "familyRecord.tombstones.v1." + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
