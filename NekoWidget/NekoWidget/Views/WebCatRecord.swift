import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One personal snapshot, never an instruction to change a profile, a shared
/// notebook, a search incident or a medical record. All labels are app-owned.
struct WebCatRecord: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case report, lost, vet, care, kit, profile
        var title: String {
            switch self {
            case .report: return NSLocalizedString("猫の連絡帳", comment: "")
            case .lost: return NSLocalizedString("迷子ポスター", comment: "")
            case .vet: return NSLocalizedString("通院メモ", comment: "")
            case .care: return NSLocalizedString("お留守番メモ", comment: "")
            case .kit: return NSLocalizedString("防災持ち物リスト", comment: "")
            case .profile: return NSLocalizedString("プロフィールカード", comment: "")
            }
        }

        var keys: [String] {
            switch self {
            case .report: return ["period","question","story","food","urine","stool","water","medicine","other"]
            case .lost: return ["location","when","features","collar","advice","contact"]
            case .vet: return ["symptoms","onset","changes","medicine","question"]
            case .care: return ["period","food","water","litter","medicine","other","contact"]
            case .kit: return ["carrier","supplies","toilet","medicine","papers","other"]
            case .profile: return ["about","features","story","likes","other"]
            }
        }

        func label(_ key: String) -> String {
            switch key {
            case "period": return self == .report ? NSLocalizedString("様子を見た時間帯", comment: "") : NSLocalizedString("お願いする日時", comment: "")
            case "question": return self == .vet ? NSLocalizedString("先生に聞きたいこと", comment: "") : NSLocalizedString("保護主さんへの相談", comment: "")
            case "story": return self == .report ? NSLocalizedString("今日の様子", comment: "") : NSLocalizedString("家での様子", comment: "")
            case "food": return NSLocalizedString("ごはん", comment: "")
            case "urine": return NSLocalizedString("おしっこ", comment: "")
            case "stool": return NSLocalizedString("うんち", comment: "")
            case "water": return NSLocalizedString("お水", comment: "")
            case "medicine": return NSLocalizedString("お薬", comment: "")
            case "location": return NSLocalizedString("最後に見た場所", comment: "")
            case "when": return NSLocalizedString("日時", comment: "")
            case "features": return NSLocalizedString("毛色・目印", comment: "")
            case "collar": return NSLocalizedString("首輪", comment: "")
            case "advice": return NSLocalizedString("見かけた方へ", comment: "")
            case "contact": return NSLocalizedString("連絡先", comment: "")
            case "symptoms": return NSLocalizedString("気になっていること", comment: "")
            case "onset": return NSLocalizedString("いつから・何回", comment: "")
            case "changes": return NSLocalizedString("その後の様子", comment: "")
            case "litter": return NSLocalizedString("トイレ", comment: "")
            case "carrier": return NSLocalizedString("キャリー・移動用品", comment: "")
            case "supplies": return NSLocalizedString("フード・水", comment: "")
            case "toilet": return NSLocalizedString("トイレ用品", comment: "")
            case "papers": return NSLocalizedString("書類・写真", comment: "")
            case "about": return NSLocalizedString("年齢・性別", comment: "")
            case "likes": return NSLocalizedString("好きなもの", comment: "")
            default: return NSLocalizedString("その他", comment: "")
            }
        }
    }

    let format: String
    let version: Int
    let id: UUID
    let kind: Kind
    let name: String
    let day: String
    let fields: [String: String]
    let jpeg: Data?

    static let limit = 4_194_304
    enum Problem: Error { case invalid, duplicate, changed }

    var lines: [String] { kind.keys.filter { fields[$0] != nil } }
    var text: String {
        ([name, kind.title, day] + lines.map { kind.label($0) + "  " + (fields[$0] ?? "") })
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "nekomado" else { throw Problem.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let size = attrs.fileSize, (1...limit).contains(size) else { throw Problem.invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1), data.count == size else { throw Problem.invalid }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw Problem.invalid }
        let item = try JSONDecoder().decode(Self.self, from: data)
        try item.check()
        return item
    }

    func check() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard format == "jp.nekowidget.web-record", version == 1,
              day.utf8.count == 10, parts.count == 3, (1...9999).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]),
              String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2]) == day,
              DateComponents(calendar: cal, year: parts[0], month: parts[1], day: parts[2]).isValidDate,
              name.count <= 24, name.utf8.count <= 512, !name.contains(where: \.isNewline),
              Set(fields.keys).isSubset(of: Set(kind.keys)), jpeg != nil || !fields.isEmpty,
              fields.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.count <= 256 && $0.utf8.count <= 8192 }) else { throw Problem.invalid }
        if let jpeg {
            guard jpeg.count <= 3_000_000,
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int,
                  (1...1600).contains(w), (1...1600).contains(h),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Problem.invalid }
        }
    }
}

/// Separate from shared records, PhotoKit and the paid backup. One atomic
/// file per item. The document never supplies a path to read or write.
actor WebRecordLibrary {
    static let shared = WebRecordLibrary()
    struct Row: Identifiable, Sendable {
        let id: UUID
        let day: String
        let name: String
        let kind: WebCatRecord.Kind
    }
    struct Listing: Sendable {
        var rows: [Row] = []
        var hasUnreadable = false
    }
    private let root: URL
    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("WebCatRecords", isDirectory: true)) {
        self.root = root
    }
    private func path(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".nekomado") }

    private func prepare() throws {
        var directory = root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    func list() throws -> Listing {
        try prepare()
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var listing = Listing()
        for file in files where file.pathExtension == "nekomado" {
            do {
                let row = try autoreleasepool { () throws -> Row in
                    let item = try WebCatRecord.read(file)
                    guard item.id.uuidString == file.deletingPathExtension().lastPathComponent else { throw WebCatRecord.Problem.invalid }
                    return Row(id: item.id, day: item.day, name: item.name, kind: item.kind)
                }
                listing.rows.append(row)
            } catch { listing.hasUnreadable = true }
        }
        listing.rows.sort { $0.day == $1.day ? $0.id.uuidString < $1.id.uuidString : $0.day > $1.day }
        return listing
    }

    func load(_ id: UUID) throws -> WebCatRecord {
        let record = try WebCatRecord.read(path(id))
        guard record.id == id else { throw WebCatRecord.Problem.changed }
        return record
    }

    func add(_ item: WebCatRecord) throws {
        try item.check()
        try prepare()
        let url = path(item.id)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw WebCatRecord.Problem.duplicate }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(item)
        guard data.count <= WebCatRecord.limit else { throw WebCatRecord.Problem.invalid }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    func remove(_ snapshot: WebCatRecord) throws {
        guard try load(snapshot.id) == snapshot else { throw WebCatRecord.Problem.changed }
        try FileManager.default.removeItem(at: path(snapshot.id))
    }
}
