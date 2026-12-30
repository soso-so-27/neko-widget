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

    static let widgetKind = "jp.nekowidget.omikuji"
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
    static let maximumPixelDimension = 4_096

    /// One still JPEG of a bounded size. Checked before a slip is kept.
    static func isAcceptable(_ data: Data) -> Bool {
        guard data.count >= 4, data.count <= maximumByteCount,
              data.prefix(3).elementsEqual([0xFF, 0xD8, 0xFF]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source).map({ $0 as String }) == "public.jpeg",
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width >= 1, width <= maximumPixelDimension,
              height >= 1, height <= maximumPixelDimension
        else { return false }
        return true
    }
}

/// 1/1: where things are on the web's slip, for the Widget. The web draws
/// every slip, Japanese and English, on one 1080 x 1620 sheet: the heading
/// down to y 150, the photo (x 62-652, y 176-860, a little turned) beside the
/// fortune (x 688-1010, y 190-838), one line at y 906, a rule at y 958, then
/// the three sayings. A picture of another shape is shown whole.
enum OmikujiSlipLayout {
    static let sheetWidth: CGFloat = 1_080
    static let sheetHeight: CGFloat = 1_620
    /// The sheet's own ground (#fbf7ee), for the room around a slip.
    static let paper: (red: Double, green: Double, blue: Double) = (0.984, 0.969, 0.933)
    static let ink: (red: Double, green: Double, blue: Double) = (0.165, 0.141, 0.125)

    enum Part: Equatable {
        /// The whole sheet.
        case whole
        /// A square frame: the heading, the photo and the fortune, and the one line.
        case photoAndFortuneWithHeading
        /// A wide frame: the photo and the fortune alone.
        case photoAndFortune
    }

    /// The part's place on the 1080 x 1620 sheet.
    static func sheetRect(for part: Part) -> CGRect {
        switch part {
        case .whole: CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight)
        case .photoAndFortuneWithHeading: CGRect(x: 60, y: 54, width: 952, height: 932)
        case .photoAndFortune: CGRect(x: 60, y: 168, width: 952, height: 704)
        }
    }

    /// A plain spot of the sheet's ground: in the heading's band, between
    /// the year and the title (no word, and no gold flake is drawn there).
    /// A 大吉 sheet's ground is a little more golden than `paper`.
    static let groundSpot = CGRect(x: 292, y: 122, width: 12, height: 12)

    /// The part's place in a decoded picture of this size, in whole pixels;
    /// nil when the picture is not the slip's 2:3 sheet (or is the whole).
    static func crop(for part: Part, pixelWidth: Int, pixelHeight: Int) -> CGRect? {
        part == .whole ? nil : pixelRect(sheetRect(for: part), pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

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

    /// Newest first. An entry whose picture is gone is left out.
    func ids() -> [OmikujiSlipID] {
        var seen = Set<OmikujiSlipID>()
        return readManifest().slips.compactMap { slip in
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
        if contains(id) { return moveToFront(id, now: now) }
        guard OmikujiSlipImage.isAcceptable(jpeg) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try jpeg.write(to: imageURL(for: id), options: .atomic)
        } catch {
            return false
        }
        guard write(order: [id] + ids().filter { $0 != id }, now: now, newest: id) else {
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

    private func readManifest() -> Manifest {
        guard let size = try? manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= Self.maximumManifestByteCount,
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return Manifest() }
        return manifest
    }

    private var manifestURL: URL {
        directory.appendingPathComponent("slips.json", isDirectory: false)
    }

    /// Writes the new order, then removes the pictures past the limit.
    private func write(order: [OmikujiSlipID], now: Date, newest: OmikujiSlipID) -> Bool {
        let previous = Dictionary(readManifest().slips.map { ($0.id, $0.receivedAt) },
                                  uniquingKeysWith: { first, _ in first })
        let kept = Array(order.prefix(Self.maximumCount))
        let manifest = Manifest(slips: kept.map { id in
            Manifest.Slip(id: id.rawValue,
                          receivedAt: id == newest ? now : (previous[id.rawValue] ?? now))
        })
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        } catch {
            return false
        }
        for dropped in order.dropFirst(Self.maximumCount) {
            try? FileManager.default.removeItem(at: imageURL(for: dropped))
        }
        return true
    }
}
