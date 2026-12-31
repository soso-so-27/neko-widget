import CoreGraphics
import Foundation
import ImageIO

/// 12/30: the way in for a slip drawn at the web's 猫おみくじ
/// (play.nekonomado.com/omikuji). The web page opens
/// `nekowidget://omikuji?c=<id>`; the app fetches that one slip's picture from
/// the one fixed address below, keeps it in the App Group, and the 猫おみくじ
/// Widget shows the newest one. Nothing here reads the photo library, a cat
/// profile, an account or a membership.
enum OmikujiInlet {
    /// On in Release builds from 474 (the owner's TestFlight candidate reads the
    /// production servers, so a media-staging build is not the place to try it
    /// on an iPhone that holds real records). Off in DEBUG so simulator checks
    /// and the Widget Gallery pages stay as they are. Before an App Store
    /// submission, decide again whether this stays on (the web's button and the
    /// privacy policy go with it).
    static var isEnabled: Bool {
#if DEBUG
        false
#else
        true
#endif
    }

    /// 1/2: 猫おみくじ is one of the まど. The photo Widget shows the newest
    /// slip when its 「表示する写真」 is this id (it was a Widget of its own,
    /// which nobody looked for). The id is kept by every placed Widget that
    /// chose it, so it never changes.
    static let widgetSourceID = "omikuji-slips"
    /// The photo Widget's kind, reloaded when the slips change.
    static let photoWidgetKind = "NekoWidget"

    /// The newest kept slip, when the way in is on: the one test for showing
    /// the まど tab's card, listing the source in the Widget, and resolving it.
    static func newestSlip(enabled: Bool = isEnabled,
                           store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> OmikujiSlipID? {
        enabled ? store?.latest : nil
    }

    /// 1/2: what is kept, for the Widget. After a restart and before the
    /// iPhone's first unlock the list is there but cannot be read; that is not
    /// "no slip" (the Widget keeps its choice and looks again a little later).
    enum Kept: Equatable, Sendable {
        case nothing
        case unreadable
        case newest(OmikujiSlipID)
    }

    static func kept(enabled: Bool = isEnabled,
                     store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Kept {
        guard enabled, let store else { return .nothing }
        guard let ids = store.readableIDs() else { return .unreadable }
        return ids.first.map(Kept.newest) ?? .nothing
    }

    /// How long the Widget waits before it reads an unreadable list again.
    static let unreadableRetryInterval: TimeInterval = 15 * 60
}

/// The web's slip id: 22 URL-safe characters today. Letters, digits, `-` and
/// `_` only, so it can be a path component and a file name as it is.
struct OmikujiSlipID: Equatable, Hashable, Sendable {
    static let minimumLength = 16
    static let maximumLength = 64

    let rawValue: String

    init?(_ rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count >= Self.minimumLength, bytes.count <= Self.maximumLength,
              bytes.allSatisfy(Self.isAllowed) else { return nil }
        self.rawValue = rawValue
    }

    private static func isAllowed(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
            || byte == 45 || byte == 95
    }
}

/// `nekowidget://omikuji?c=<id>` (from the web page) and `nekowidget://omikuji`
/// (the Widget's tap: the newest kept slip). Anything else is not a link.
enum OmikujiLink: Equatable, Sendable {
    case slip(OmikujiSlipID)
    case latest

    static let latestURL = URL(string: "nekowidget://omikuji")!

    /// Every `nekowidget://omikuji…` address, well formed or not, so a broken
    /// one ends here quietly instead of reaching another screen's handling.
    static func claims(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "nekowidget" && url.host?.lowercased() == "omikuji"
    }

    init?(url: URL) {
        guard Self.claims(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path.isEmpty, components.fragment == nil,
              components.user == nil, components.password == nil, components.port == nil
        else { return nil }
        guard let items = components.queryItems else {
            self = .latest
            return
        }
        guard items.count == 1, items[0].name == "c",
              let value = items[0].value, let id = OmikujiSlipID(value),
              components.percentEncodedQuery == "c=" + id.rawValue
        else { return nil }
        self = .slip(id)
    }
}

/// The only address the app asks for a slip. The id is the single variable
/// part, and it is already limited to URL-safe characters.
enum OmikujiSlipSource {
    static let host = "play.nekonomado.com"

    static func imageURL(for id: OmikujiSlipID) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/omikuji/c/" + id.rawValue + ".jpg"
        return components.url
    }
}

enum OmikujiSlipImage {
    /// The web keeps slips up to 600 KB.
    static let maximumByteCount = 2 * 1_024 * 1_024

    /// One still JPEG, the web's sheet and no other size (1080 x 1620).
    /// Checked before a slip is kept and before the Widget cuts it. 1/2: a
    /// picture of another shape was kept and shown whole; it is not a slip.
    static func isAcceptable(_ data: Data) -> Bool {
        guard data.count >= 4, data.count <= maximumByteCount,
              data.prefix(3).elementsEqual([0xFF, 0xD8, 0xFF]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source).map({ $0 as String }) == "public.jpeg",
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width == Int(OmikujiSlipLayout.sheetWidth), height == Int(OmikujiSlipLayout.sheetHeight)
        else { return false }
        return true
    }
}

/// 1/1: where things are on the web's slip, for the Widget. The web draws
/// every slip, Japanese and English, on one 1080 x 1620 sheet: the heading
/// down to y 150, the photo (x 62-652, y 176-860, a little turned) beside the
/// fortune (x 688-1010, y 190-838), one line at y 906, a rule at y 958, then
/// the three sayings.
enum OmikujiSlipLayout {
    static let sheetWidth: CGFloat = 1_080
    static let sheetHeight: CGFloat = 1_620
    /// The sheet's own ground (#fbf7ee), for the room around a slip.
    static let paper: (red: Double, green: Double, blue: Double) = (0.984, 0.969, 0.933)
    static let ink: (red: Double, green: Double, blue: Double) = (0.165, 0.141, 0.125)

    /// 1/1: the pieces of the sheet the Widget sets out again, each size in
    /// its own way (the tall sheet whole left the sides of every size empty).
    enum Piece: Equatable, CaseIterable {
        /// The title in the heading (the year and the number beside it are
        /// left out: a small Widget has no room for them).
        case heading
        /// The photo card (a little turned) with its shadow.
        case photo
        /// The fortune's box, to its outer rule.
        case fortune
        /// The one line under them.
        case line
        /// The three sayings: columns on a Japanese sheet, rows on an English one.
        case sayings

        /// The piece's place on the 1080 x 1620 sheet.
        var sheetRect: CGRect {
            switch self {
            case .heading: CGRect(x: 370, y: 72, width: 340, height: 72)
            case .photo: CGRect(x: 56, y: 164, width: 612, height: 720)
            case .fortune: CGRect(x: 688, y: 190, width: 322, height: 648)
            case .line: CGRect(x: 90, y: 882, width: 900, height: 50)
            case .sayings: CGRect(x: 96, y: 980, width: 888, height: 558)
            }
        }

        /// Places on the sheet painted over with the ground before the piece
        /// is shown: the corner ornaments of a 大吉 sheet that reach into the
        /// sayings.
        var coveredRects: [CGRect] {
            switch self {
            case .sayings: [CGRect(x: 96, y: 1_496, width: 26, height: 42), CGRect(x: 958, y: 1_496, width: 26, height: 42)]
            case .heading, .photo, .fortune, .line: []
            }
        }

        /// How far in from its edges the piece fades into the ground, in
        /// sheet pixels: the sheet's paper has a grain, the ground is one colour.
        var fade: CGFloat {
            switch self {
            case .photo: 8
            case .heading, .fortune, .line, .sayings: 0
            }
        }

        /// The one line lies in the photo card's shadow, so only its strokes
        /// are kept (as ink on the ground), not the paper under them.
        var isInkOnly: Bool { self == .line }

        /// 1/2: the sayings showed on an iPhone as a square a little lighter
        /// than the ground around it (the paper's grain against one colour).
        /// Only what is drawn on the paper is kept: the words, the thin rules
        /// between them, the gold flakes. The paper itself is let through.
        /// The title is kept the same way.
        var keepsMarksOnly: Bool { self == .sayings || self == .heading }
    }

    struct Placement: Equatable {
        let piece: Piece
        let cell: CGRect
    }

    enum WidgetSize: Equatable, CaseIterable {
        case small, medium, large

        /// The size the cells below are measured on, in points. Another
        /// iPhone's Widget has nearly the same shape; the cells scale with it.
        var reference: CGSize {
            switch self {
            case .small: CGSize(width: 170, height: 170)
            case .medium: CGSize(width: 364, height: 170)
            case .large: CGSize(width: 364, height: 382)
            }
        }

        /// Where each piece goes, on `reference`. A piece is fitted inside its
        /// cell and centred. Small (1/2, after an iPhone showed the fortune's
        /// gold rule cut by the round corner: the sheet's upper part filled
        /// the square edge to edge): the title, the photo beside the fortune,
        /// the one line, with 9.5 points (5.6%) left at both sides, as medium
        /// and large have. The fortune keeps its size; the photo is 15%
        /// smaller and the one line 6% smaller to make that room. Medium:
        /// the photo and the fortune at full height, with equal room left,
        /// between and right. Large: the same pair, the one line, the sayings.
        var cells: [Placement] {
            switch self {
            case .small:
                [Placement(piece: .heading, cell: CGRect(x: 54.65, y: 7, width: 60.7, height: 12.9)),
                 Placement(piece: .photo, cell: CGRect(x: 8.6, y: 28, width: 93.3, height: 109.8)),
                 Placement(piece: .fortune, cell: CGRect(x: 103, y: 25, width: 57.5, height: 115.7)),
                 Placement(piece: .line, cell: CGRect(x: 9.5, y: 146.5, width: 151, height: 8.4))]
            case .medium:
                [Placement(piece: .photo, cell: CGRect(x: 54, y: 10, width: 127.5, height: 150)),
                 Placement(piece: .fortune, cell: CGRect(x: 235.5, y: 10, width: 74.5, height: 150))]
            case .large:
                [Placement(piece: .photo, cell: CGRect(x: 46, y: 13, width: 141.1, height: 166)),
                 Placement(piece: .fortune, cell: CGRect(x: 235, y: 13, width: 82.5, height: 166)),
                 Placement(piece: .line, cell: CGRect(x: 77, y: 184.5, width: 210, height: 11.7)),
                 Placement(piece: .sayings, cell: CGRect(x: 50, y: 203, width: 264, height: 166))]
            }
        }

        /// A rule along the Widget's edge, this far in (the sheet's own outer
        /// rule is not among the pieces); nil for the small Widget, where it
        /// would crowd the fortune's own rule.
        var ruleInset: CGFloat? {
            switch self {
            case .small: nil
            case .medium: 5
            case .large: 6
            }
        }

        /// The cells in a Widget of this size.
        func cells(in size: CGSize) -> [Placement] {
            let x = size.width / reference.width, y = size.height / reference.height
            return cells.map { item in
                Placement(piece: item.piece,
                          cell: CGRect(x: item.cell.minX * x, y: item.cell.minY * y,
                                       width: item.cell.width * x, height: item.cell.height * y))
            }
        }
    }

    /// 1/2: the まど tab's card (16:10, drawn 960 x 600): the photo itself
    /// (inside its white card, clear of the name written under it, where the
    /// card's own title goes) fills the left square, the fortune the rest.
    static let windowCardSize = CGSize(width: 960, height: 600)
    static let windowCardPhoto = CGRect(x: 124, y: 232, width: 474, height: 474)
    static let windowCardPhotoCell = CGRect(x: 0, y: 0, width: 600, height: 600)
    static let windowCardFortune = CGRect(x: 668, y: 216, width: 356, height: 596)
    static let windowCardFortuneCell = CGRect(x: 600, y: 0, width: 360, height: 600)

    static let ruleWidth: CGFloat = 1.5
    static let ruleGold: (red: Double, green: Double, blue: Double) = (0.788, 0.600, 0.184)
    static let ruleRed: (red: Double, green: Double, blue: Double) = (0.749, 0.165, 0.122)
    /// A spot on the sheet's outer rule (top, middle): gold on a 大吉 or 猫吉
    /// sheet, red on the others.
    static let ruleSpot = CGRect(x: 536, y: 24, width: 8, height: 5)

    static func ruleIsGold(red: UInt8, green: UInt8) -> Bool {
        Int(green) * 2 > Int(red)
    }

    /// The one line's ink: how much of a stroke a pixel of this brightness
    /// (0...255) is. The paper, the card's shadow on it and a gold flake are none.
    static func inkAmount(luminance: Int) -> Int {
        max(0, min(255, ((150 - luminance) * 255 + 45) / 90))
    }

    /// What is drawn on the paper: how much of a pixel is kept (0...255),
    /// by how far its colour is from the sheet's ground (the largest of the
    /// three channels' differences). The paper's grain is within 10 of the
    /// ground; a rule between the sayings is 20 to 36 away, a stroke 200.
    static func markAmount(difference: Int) -> Int {
        max(0, min(255, (difference - 11) * 255 / 14))
    }

    /// How much of a piece is left at this pixel of a row or column of
    /// `length` pixels, fading over `fade` pixels at both ends (0...1).
    static func fadeAmount(at index: Int, length: Int, fade: CGFloat) -> CGFloat {
        guard fade > 0 else { return 1 }
        let fromEdge = CGFloat(min(index, length - 1 - index)) + 0.5
        return max(0, min(1, fromEdge / fade))
    }

    /// A plain spot of the sheet's ground: in the heading's band, between
    /// the year and the title (no word, and no gold flake is drawn there).
    /// A 大吉 sheet's ground is a little more golden than `paper`.
    static let groundSpot = CGRect(x: 292, y: 122, width: 12, height: 12)

    /// A place on the sheet, in a decoded picture of this size; nil when the
    /// picture is not the slip's 2:3 sheet.
    static func pixelRect(_ rect: CGRect, pixelWidth: Int, pixelHeight: Int) -> CGRect? {
        guard pixelWidth >= 90, pixelHeight >= 135,
              abs(CGFloat(pixelWidth) * sheetHeight - CGFloat(pixelHeight) * sheetWidth)
                <= 0.01 * CGFloat(pixelHeight) * sheetWidth
        else { return nil }
        let scale = CGFloat(pixelWidth) / sheetWidth
        let placed = CGRect(x: (rect.minX * scale).rounded(), y: (rect.minY * scale).rounded(),
                            width: max(1, (rect.width * scale).rounded()),
                            height: max(1, (rect.height * scale).rounded()))
            .intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        return placed.isEmpty ? nil : placed
    }
}

/// Slips kept on this iPhone, newest first. One file per id, so the same slip
/// received again is the same one slip (it only becomes the newest again).
struct OmikujiSlipStore {
    static let maximumCount = 30
    private static let maximumManifestByteCount = 64 * 1_024

    private struct Manifest: Codable {
        struct Slip: Codable {
            var id: String
            var receivedAt: Date
        }
        var slips: [Slip] = []
    }

    let directory: URL

    static var shared: OmikujiSlipStore? {
        SharedContainer.containerURL.map {
            OmikujiSlipStore(directory: $0.appendingPathComponent("omikuji-slips", isDirectory: true))
        }
    }

    func imageURL(for id: OmikujiSlipID) -> URL {
        directory.appendingPathComponent(id.rawValue + ".jpg", isDirectory: false)
    }

    /// Newest first. An entry whose picture is gone is left out. Empty also
    /// while the list cannot be read (`readableIDs()` tells the two apart).
    func ids() -> [OmikujiSlipID] { readableIDs() ?? [] }

    /// Newest first; nil when the list is there but cannot be read (after a
    /// restart, before the iPhone's first unlock).
    func readableIDs() -> [OmikujiSlipID]? {
        guard let manifest = readManifest() else { return nil }
        var seen = Set<OmikujiSlipID>()
        return manifest.slips.compactMap { slip in
            guard let id = OmikujiSlipID(slip.id), seen.insert(id).inserted,
                  FileManager.default.fileExists(atPath: imageURL(for: id).path) else { return nil }
            return id
        }
    }

    var latest: OmikujiSlipID? { ids().first }

    func contains(_ id: OmikujiSlipID) -> Bool { ids().contains(id) }

    /// Keeps the picture once. A slip already kept is not written again; it
    /// becomes the newest. Returns false when nothing was kept or changed.
    @discardableResult
    func save(_ id: OmikujiSlipID, jpeg: Data, now: Date = Date()) -> Bool {
        guard let current = readableIDs() else { return false }
        if current.contains(id) { return moveToFront(id, now: now) }
        guard OmikujiSlipImage.isAcceptable(jpeg) else { return false }
        do {
            try prepareDirectory()
            try jpeg.write(to: imageURL(for: id), options: Self.writingOptions)
        } catch {
            return false
        }
        guard write(order: [id] + current.filter { $0 != id }, now: now, newest: id) else {
            try? FileManager.default.removeItem(at: imageURL(for: id))
            return false
        }
        return true
    }

    @discardableResult
    func moveToFront(_ id: OmikujiSlipID, now: Date = Date()) -> Bool {
        let current = ids()
        guard current.contains(id) else { return false }
        if current.first == id { return true }
        return write(order: [id] + current.filter { $0 != id }, now: now, newest: id)
    }

    /// 1/2: one slip, taken off this iPhone (its picture and its line in the
    /// list). The others keep their order. False when it was not kept or is
    /// still there afterwards.
    @discardableResult
    func remove(_ id: OmikujiSlipID, now: Date = Date()) -> Bool {
        let current = ids()
        guard current.contains(id) else { return false }
        let rest = current.filter { $0 != id }
        if rest.isEmpty { return removeAll() }
        // The list first: a picture without a line is never shown again, a
        // line without its picture is left out by `ids()`.
        guard let newest = rest.first, write(order: rest, now: now, newest: newest, keepsDates: true) else { return false }
        try? FileManager.default.removeItem(at: imageURL(for: id))
        return !FileManager.default.fileExists(atPath: imageURL(for: id).path)
    }

    /// 12/31 (設定 → 「アカウントとデータを消す」): every kept slip and the list of
    /// them. Returns false when something is still there afterwards.
    @discardableResult
    func removeAll() -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return true }
        try? files.removeItem(at: directory)
        if !files.fileExists(atPath: directory.path) { return true }
        // The folder could not go at once: the pictures and the list, one by one.
        for file in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            try? files.removeItem(at: file)
        }
        return ((try? files.contentsOfDirectory(atPath: directory.path)) ?? []).isEmpty
    }

    /// 1/2: slips kept before this check that are not the web's sheet (the
    /// web drew 1080 x 1350 until 12/30) leave the list with their pictures.
    /// A picture that cannot be read now is left alone. True when one left.
    @discardableResult
    func removeOtherShapes() -> Bool {
        var removed = false
        for id in ids() {
            guard let data = try? Data(contentsOf: imageURL(for: id), options: .mappedIfSafe),
                  !OmikujiSlipImage.isAcceptable(data) else { continue }
            if remove(id) { removed = true }
        }
        return removed
    }

    /// 1/2: the folder, the list and the pictures can be read while the
    /// iPhone is locked (after its first unlock), as the photo Widget's own
    /// pictures are. Files kept before this was set get it here.
    func keepReadableWhileLocked() {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return }
        for url in [directory, manifestURL] + ids().map(imageURL(for:)) where files.fileExists(atPath: url.path) {
            try? files.setAttributes(Self.protection, ofItemAtPath: url.path)
        }
    }

    private static let protection: [FileAttributeKey: Any] =
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    private static let writingOptions: Data.WritingOptions =
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes(Self.protection, ofItemAtPath: directory.path)
    }

    /// The list; empty when there is none (or it is not a list); nil when the
    /// file is there and its bytes cannot be read.
    private func readManifest() -> Manifest? {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return Manifest() }
        guard let size = try? manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        guard size <= Self.maximumManifestByteCount else { return Manifest() }
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        return (try? JSONDecoder().decode(Manifest.self, from: data)) ?? Manifest()
    }

    private var manifestURL: URL {
        directory.appendingPathComponent("slips.json", isDirectory: false)
    }

    /// Writes the new order, then removes the pictures past the limit.
    private func write(order: [OmikujiSlipID], now: Date, newest: OmikujiSlipID, keepsDates: Bool = false) -> Bool {
        // An unreadable list is never written over.
        guard let before = readManifest() else { return false }
        let previous = Dictionary(before.slips.map { ($0.id, $0.receivedAt) },
                                  uniquingKeysWith: { first, _ in first })
        let kept = Array(order.prefix(Self.maximumCount))
        let manifest = Manifest(slips: kept.map { id in
            Manifest.Slip(id: id.rawValue,
                          receivedAt: id == newest && !keepsDates ? now : (previous[id.rawValue] ?? now))
        })
        do {
            try prepareDirectory()
            try JSONEncoder().encode(manifest).write(to: manifestURL, options: Self.writingOptions)
        } catch {
            return false
        }
        for dropped in order.dropFirst(Self.maximumCount) {
            try? FileManager.default.removeItem(at: imageURL(for: dropped))
        }
        return true
    }
}
