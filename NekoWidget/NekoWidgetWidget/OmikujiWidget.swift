import ImageIO
import SwiftUI
import UIKit
import WidgetKit

/// 12/30: the newest slip received from the web's 猫おみくじ. Its own Widget, so
/// the photo Widget's sources, timeline and membership rules are untouched.
/// Registered only where `OmikujiInlet.isEnabled` (see `NekoWidgetBundle`).
/// 1/1: a slip is a tall sheet, and whole it left the sides of every size
/// empty. Each size sets the sheet's pieces out again to fill its own shape
/// (`OmikujiSlipLayout.WidgetSize`), on the sheet's own ground: small, the
/// upper part; medium, the photo and the fortune; large, those, the one line
/// and the three sayings.
struct OmikujiWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OmikujiInlet.widgetKind, provider: OmikujiWidgetProvider()) { entry in
            OmikujiWidgetView(entry: entry)
        }
        .configurationDisplayName("猫おみくじ")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

/// Carries the slip's id only; the view decodes the picture.
struct OmikujiWidgetEntry: TimelineEntry {
    let date: Date
    let slipID: String?
}

/// One entry. The app reloads this kind when a slip is received.
struct OmikujiWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> OmikujiWidgetEntry {
        OmikujiWidgetEntry(date: Date(), slipID: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (OmikujiWidgetEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OmikujiWidgetEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> OmikujiWidgetEntry {
        OmikujiWidgetEntry(date: Date(), slipID: OmikujiSlipStore.shared?.latest?.rawValue)
    }
}

struct OmikujiWidgetView: View {
    let entry: OmikujiWidgetEntry
    @Environment(\.widgetFamily) private var family

    private static let paper = Color(red: OmikujiSlipLayout.paper.red, green: OmikujiSlipLayout.paper.green,
                                     blue: OmikujiSlipLayout.paper.blue)
    private static let ink = Color(red: OmikujiSlipLayout.ink.red, green: OmikujiSlipLayout.ink.green,
                                   blue: OmikujiSlipLayout.ink.blue)

    var body: some View {
        let face = self.face
        return content(face)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(OmikujiLink.latestURL)
            .containerBackground(for: .widget) { face.ground }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("猫おみくじ")
    }

    @ViewBuilder
    private func content(_ face: OmikujiWidgetFace) -> some View {
        if !face.pieces.isEmpty {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    ForEach(face.placed(in: proxy.size)) { item in
                        Image(uiImage: item.image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: item.cell.width, height: item.cell.height)
                            .offset(x: item.cell.minX, y: item.cell.minY)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
            .overlay {
                if let inset = size.ruleInset {
                    ContainerRelativeShape()
                        .inset(by: inset)
                        .stroke(face.rule, lineWidth: OmikujiSlipLayout.ruleWidth)
                }
            }
        } else if let whole = face.whole {
            // Not the 2:3 sheet: the picture as it is.
            Image(uiImage: whole)
                .resizable()
                .scaledToFit()
                .padding(6)
        } else {
            Text("猫おみくじ")
                .font(.headline)
                .foregroundStyle(Self.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var size: OmikujiSlipLayout.WidgetSize {
        switch family {
        case .systemSmall: .small
        case .systemMedium: .medium
        default: .large
        }
    }

    /// The newest slip's pieces for this size.
    private var face: OmikujiWidgetFace {
        let empty = OmikujiWidgetFace(size: size, pieces: [:], whole: nil, ground: Self.paper, rule: Self.ink)
        guard let raw = entry.slipID, let id = OmikujiSlipID(raw),
              let store = OmikujiSlipStore.shared,
              let data = try? Data(contentsOf: store.imageURL(for: id), options: .mappedIfSafe),
              OmikujiSlipImage.isAcceptable(data),
              let sheet = OmikujiSlipPieces.decoded(data) else { return empty }
        let whole = UIImage(cgImage: sheet)
        guard let ground = OmikujiSlipPieces.colour(at: OmikujiSlipLayout.groundSpot, of: sheet),
              let rule = OmikujiSlipPieces.colour(at: OmikujiSlipLayout.ruleSpot, of: sheet) else {
            return OmikujiWidgetFace(size: size, pieces: [:], whole: whole, ground: Self.paper, rule: Self.ink)
        }
        var pieces: [OmikujiSlipLayout.Piece: UIImage] = [:]
        for placement in size.cells {
            guard let image = OmikujiSlipPieces.image(placement.piece, of: sheet, ground: ground) else {
                return OmikujiWidgetFace(size: size, pieces: [:], whole: whole, ground: Self.paper, rule: Self.ink)
            }
            pieces[placement.piece] = image
        }
        let tone = OmikujiSlipLayout.ruleIsGold(red: rule.red, green: rule.green)
            ? OmikujiSlipLayout.ruleGold : OmikujiSlipLayout.ruleRed
        return OmikujiWidgetFace(
            size: size, pieces: pieces, whole: whole,
            ground: Color(.sRGB, red: Double(ground.red) / 255, green: Double(ground.green) / 255,
                          blue: Double(ground.blue) / 255),
            rule: Color(.sRGB, red: tone.red, green: tone.green, blue: tone.blue))
    }
}

/// What one Widget shows: the pieces cut from the sheet, or the picture whole
/// when it is not the slip's sheet.
struct OmikujiWidgetFace {
    struct Placed: Identifiable {
        let id: Int
        let image: UIImage
        let cell: CGRect
    }

    let size: OmikujiSlipLayout.WidgetSize
    let pieces: [OmikujiSlipLayout.Piece: UIImage]
    let whole: UIImage?
    let ground: Color
    let rule: Color

    func placed(in frame: CGSize) -> [Placed] {
        size.cells(in: frame).enumerated().compactMap { index, placement in
            pieces[placement.piece].map { Placed(id: index, image: $0, cell: placement.cell) }
        }
    }
}

/// Cuts the pieces out of the decoded sheet. The same steps, with the same
/// numbers, as the picture the layout was checked on before it was written.
enum OmikujiSlipPieces {
    struct RGB {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
    }

    private static var colourSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// The sheet at its own size (1080 x 1620): the sayings are shown larger
    /// than the photo Widget's 1100-pixel pictures would allow.
    static func decoded(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(OmikujiSlipLayout.sheetHeight),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// One spot of the sheet as one colour; nil when the picture is not the sheet.
    static func colour(at spot: CGRect, of sheet: CGImage) -> RGB? {
        guard let place = OmikujiSlipLayout.pixelRect(spot, pixelWidth: sheet.width, pixelHeight: sheet.height),
              let sample = sheet.cropping(to: place),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: colourSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return RGB(red: bytes[0], green: bytes[1], blue: bytes[2])
    }

    /// One piece: cut out, its covered places painted with the ground, then
    /// either faded into the ground at its edges or kept as ink alone.
    static func image(_ piece: OmikujiSlipLayout.Piece, of sheet: CGImage, ground: RGB) -> UIImage? {
        let rect = piece.sheetRect
        guard let place = OmikujiSlipLayout.pixelRect(rect, pixelWidth: sheet.width, pixelHeight: sheet.height),
              let cut = sheet.cropping(to: place) else { return nil }
        let width = cut.width, height = cut.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colourSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(cut, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Sheet pixels to this piece's pixels; a bitmap context counts y from the bottom.
        let scale = CGFloat(width) / rect.width
        context.setFillColor(red: CGFloat(ground.red) / 255, green: CGFloat(ground.green) / 255,
                             blue: CGFloat(ground.blue) / 255, alpha: 1)
        for covered in piece.coveredRects {
            let x = (covered.minX - rect.minX) * scale, y = (covered.minY - rect.minY) * scale
            let w = covered.width * scale, h = covered.height * scale
            context.fill(CGRect(x: x.rounded(.down), y: (CGFloat(height) - y - h).rounded(.down),
                                width: w.rounded(.up), height: h.rounded(.up)))
        }

        guard let base = context.data else { return nil }
        let rowBytes = context.bytesPerRow
        let bytes = base.bindMemory(to: UInt8.self, capacity: rowBytes * height)
        if piece.isInkOnly {
            let ink = OmikujiSlipLayout.ink
            let red = Int((ink.red * 255).rounded()), green = Int((ink.green * 255).rounded())
            let blue = Int((ink.blue * 255).rounded())
            for row in 0..<height {
                for column in 0..<width {
                    let at = row * rowBytes + column * 4
                    let luminance = (Int(bytes[at]) * 77 + Int(bytes[at + 1]) * 150 + Int(bytes[at + 2]) * 29) >> 8
                    let amount = OmikujiSlipLayout.inkAmount(luminance: luminance)
                    bytes[at] = UInt8(red * amount / 255)
                    bytes[at + 1] = UInt8(green * amount / 255)
                    bytes[at + 2] = UInt8(blue * amount / 255)
                    bytes[at + 3] = UInt8(amount)
                }
            }
        } else if piece.fade > 0 {
            let fade = piece.fade * scale
            let band = Int(fade.rounded(.up))
            for row in 0..<height {
                let down = OmikujiSlipLayout.fadeAmount(at: row, length: height, fade: fade)
                for column in 0..<width {
                    // Only the band along the four edges changes.
                    if down >= 1, column >= band, column < width - band { continue }
                    let amount = down * OmikujiSlipLayout.fadeAmount(at: column, length: width, fade: fade)
                    if amount >= 1 { continue }
                    let at = row * rowBytes + column * 4
                    for channel in 0..<4 {
                        bytes[at + channel] = UInt8((CGFloat(bytes[at + channel]) * amount).rounded())
                    }
                }
            }
        }
        return context.makeImage().map { UIImage(cgImage: $0) }
    }
}
