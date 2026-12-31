import ImageIO
import SwiftUI
import UIKit
import WidgetKit

/// 1/2: 猫おみくじ's face in the photo Widget (`NekoWidget` shows it when
/// 「表示する写真」 is 猫おみくじ and a slip is kept). It was a Widget of its own.
/// A slip is a tall sheet, and whole it left the sides of every size empty.
/// Each size sets the sheet's pieces out again to fill its own shape
/// (`OmikujiSlipLayout.WidgetSize`), on the sheet's own ground: small, the
/// upper part; medium, the photo and the fortune; large, those, the one line
/// and the three sayings.
/// 1/2: on iOS 18's tinted and clear Home Screens the pieces that are paper
/// and picture keep their colours, as the photo Widget's photo does; the
/// pieces that are ink alone (the one line, the sayings) are left to the
/// system's tint, so the words stay readable on the dark glass. The ground
/// is the Widget's background, which those modes take away, and the rule is
/// a stroke: neither becomes a filled square.
struct OmikujiWidgetView: View {
    /// Nil while the kept slips cannot be read: the plain ground.
    let slipID: String?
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
            .accessibilityValue("このまどに届いた最新の一枚")
    }

    @ViewBuilder
    private func content(_ face: OmikujiWidgetFace) -> some View {
        if !face.pieces.isEmpty {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    ForEach(face.placed(in: proxy.size)) { item in
                        picture(item)
                            .aspectRatio(item.fillsCell ? item.cell.size : item.image.size, contentMode: .fit)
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
        } else if face.isBlank {
            Color.clear
        } else {
            Text("猫おみくじ")
                .font(.headline)
                .foregroundStyle(Self.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder
    private func picture(_ item: OmikujiWidgetFace.Placed) -> some View {
        let image = Image(uiImage: item.image).resizable().interpolation(.high)
        if item.isInkAlone {
            image
        } else {
            image.widgetFullColorPhoto()
        }
    }

    private var size: OmikujiSlipLayout.WidgetSize {
        switch family {
        case .systemSmall: .small
        case .systemMedium: .medium
        default: .large
        }
    }

    /// The newest slip's pieces for this size. The decoded sheet (1080 x
    /// 1620, 7 MB) lives only inside this call: the face keeps the pieces
    /// alone (large: under 5 MB), so the sheet is gone before WidgetKit
    /// archives the view.
    private var face: OmikujiWidgetFace {
        let size = self.size
        let named = OmikujiWidgetFace(size: size, pieces: [:], isBlank: false, ground: Self.paper, rule: Self.ink)
        let blank = OmikujiWidgetFace(size: size, pieces: [:], isBlank: true, ground: Self.paper, rule: Self.ink)
        guard let slipID else { return blank }
        guard let id = OmikujiSlipID(slipID), let store = OmikujiSlipStore.shared else { return named }
        return autoreleasepool { () -> OmikujiWidgetFace in
            // The picture is there but its bytes cannot be read: the plain ground.
            guard let data = try? Data(contentsOf: store.imageURL(for: id), options: .mappedIfSafe) else {
                return blank
            }
            guard OmikujiSlipImage.isAcceptable(data),
                  let sheet = OmikujiSlipPieces.decoded(data),
                  let ground = OmikujiSlipPieces.colour(at: OmikujiSlipLayout.groundSpot, of: sheet),
                  let rule = OmikujiSlipPieces.colour(at: OmikujiSlipLayout.ruleSpot, of: sheet) else { return named }
            var pieces: [OmikujiSlipLayout.Piece: UIImage] = [:]
            for placement in size.cells {
                guard let image = OmikujiSlipPieces.image(placement.piece, of: sheet, ground: ground) else {
                    return named
                }
                pieces[placement.piece] = image
            }
            let tone = OmikujiSlipLayout.ruleIsGold(red: rule.red, green: rule.green)
                ? OmikujiSlipLayout.ruleGold : OmikujiSlipLayout.ruleRed
            return OmikujiWidgetFace(
                size: size, pieces: pieces, isBlank: false,
                ground: Color(.sRGB, red: Double(ground.red) / 255, green: Double(ground.green) / 255,
                              blue: Double(ground.blue) / 255),
                rule: Color(.sRGB, red: tone.red, green: tone.green, blue: tone.blue))
        }
    }
}

/// What one Widget shows: the pieces cut from the sheet; or nothing but the
/// ground (`isBlank`); or, with neither, the name.
struct OmikujiWidgetFace {
    struct Placed: Identifiable {
        let id: Int
        let image: UIImage
        let cell: CGRect
        /// Drawn to the cell's own shape (the square Widget's one piece).
        let fillsCell: Bool
        /// Ink on nothing: tinted by the system where the Home Screen is tinted.
        let isInkAlone: Bool
    }

    let size: OmikujiSlipLayout.WidgetSize
    let pieces: [OmikujiSlipLayout.Piece: UIImage]
    let isBlank: Bool
    let ground: Color
    let rule: Color

    func placed(in frame: CGSize) -> [Placed] {
        size.cells(in: frame).enumerated().compactMap { index, placement in
            pieces[placement.piece].map {
                Placed(id: index, image: $0, cell: placement.cell, fillsCell: placement.piece.fillsCell,
                       isInkAlone: placement.piece.isInkOnly || placement.piece.keepsMarksOnly)
            }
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
    /// either faded into the ground at its edges or kept as ink alone. The
    /// piece's own bitmap is the only new memory: every step works in it.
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
        } else if piece.keepsMarksOnly {
            let paper = (Int(ground.red), Int(ground.green), Int(ground.blue))
            for row in 0..<height {
                for column in 0..<width {
                    let at = row * rowBytes + column * 4
                    let difference = max(abs(Int(bytes[at]) - paper.0),
                                         max(abs(Int(bytes[at + 1]) - paper.1), abs(Int(bytes[at + 2]) - paper.2)))
                    let amount = OmikujiSlipLayout.markAmount(difference: difference)
                    if amount >= 255 { continue }
                    bytes[at] = UInt8(Int(bytes[at]) * amount / 255)
                    bytes[at + 1] = UInt8(Int(bytes[at + 1]) * amount / 255)
                    bytes[at + 2] = UInt8(Int(bytes[at + 2]) * amount / 255)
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
