import SwiftUI
import UIKit
import WidgetKit

/// 12/30: the newest slip received from the web's 猫おみくじ, whole (never
/// cropped: a slip is a tall sheet of words and one photo). Its own Widget, so
/// the photo Widget's sources, timeline and membership rules are untouched.
/// Registered only where `OmikujiInlet.isEnabled` (see `NekoWidgetBundle`).
struct OmikujiWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: OmikujiInlet.widgetKind, provider: OmikujiWidgetProvider()) { entry in
            OmikujiWidgetView(entry: entry)
        }
        .configurationDisplayName("猫おみくじ")
        .supportedFamilies([.systemSmall, .systemLarge])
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

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(OmikujiLink.latestURL)
            .containerBackground(for: .widget) {
                Color(red: 0.12, green: 0.10, blue: 0.09)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("猫おみくじ")
    }

    @ViewBuilder
    private var content: some View {
        if let image = slipImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .padding(6)
        } else {
            Text("猫おみくじ")
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var slipImage: UIImage? {
        guard let raw = entry.slipID, let id = OmikujiSlipID(raw),
              let store = OmikujiSlipStore.shared,
              let data = try? Data(contentsOf: store.imageURL(for: id), options: .mappedIfSafe),
              OmikujiSlipImage.isAcceptable(data) else { return nil }
        return WidgetCacheImageLoader.decodedImage(
            data: data, maximumPixelSize: 1_100, fileHash: SharedLog.shortHash(raw))
    }
}
