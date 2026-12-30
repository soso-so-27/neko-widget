import SwiftUI
import UIKit
import WidgetKit

/// 12/30: the newest slip received from the web's 猫おみくじ. Its own Widget, so
/// the photo Widget's sources, timeline and membership rules are untouched.
/// Registered only where `OmikujiInlet.isEnabled` (see `NekoWidgetBundle`).
/// 1/1: a slip is a tall sheet, so each size shows the part that fits it
/// (small and medium: the photo and the fortune; large: the whole sheet), on
/// the sheet's own ground. It was the whole sheet between two black bands.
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
        let slip = self.slip
        return content(slip?.image)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(OmikujiLink.latestURL)
            .containerBackground(for: .widget) { slip?.ground ?? Self.paper }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("猫おみくじ")
    }

    @ViewBuilder
    private func content(_ image: UIImage?) -> some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .padding(family == .systemLarge ? 6 : 0)
        } else {
            Text("猫おみくじ")
                .font(.headline)
                .foregroundStyle(Self.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var part: OmikujiSlipLayout.Part {
        switch family {
        case .systemSmall: .photoAndFortuneWithHeading
        case .systemMedium: .photoAndFortune
        default: .whole
        }
    }

    /// The part of the newest slip for this size, and the colour of that
    /// sheet's own ground for the room around it.
    private var slip: (image: UIImage, ground: Color?)? {
        guard let raw = entry.slipID, let id = OmikujiSlipID(raw),
              let store = OmikujiSlipStore.shared,
              let data = try? Data(contentsOf: store.imageURL(for: id), options: .mappedIfSafe),
              OmikujiSlipImage.isAcceptable(data),
              let whole = WidgetCacheImageLoader.decodedImage(
                data: data, maximumPixelSize: 1_100, fileHash: SharedLog.shortHash(raw)) else { return nil }
        guard let pixels = whole.cgImage else { return (whole, nil) }
        let ground = Self.ground(of: pixels)
        guard let crop = OmikujiSlipLayout.crop(for: part, pixelWidth: pixels.width, pixelHeight: pixels.height),
              let cut = pixels.cropping(to: crop) else { return (whole, ground) }
        return (UIImage(cgImage: cut), ground)
    }

    /// One plain spot of the sheet, as one colour.
    private static func ground(of pixels: CGImage) -> Color? {
        guard let spot = OmikujiSlipLayout.pixelRect(OmikujiSlipLayout.groundSpot,
                                                     pixelWidth: pixels.width, pixelHeight: pixels.height),
              let sample = pixels.cropping(to: spot),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return Color(.sRGB, red: Double(bytes[0]) / 255, green: Double(bytes[1]) / 255, blue: Double(bytes[2]) / 255)
    }
}
