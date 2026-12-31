import SwiftUI
import WidgetKit

struct NekoWidget: Widget {
    static let kind = "NekoWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: NekoWidgetConfigurationIntent.self,
            provider: NekoWidgetTimelineProvider()
        ) { entry in
            // 1/2: 猫おみくじ's newest slip has its own face; every other
            // source, and 猫おみくじ without a slip, is the photo Widget as it was.
            if entry.photoSourceIdentifier == OmikujiInlet.widgetSourceID, let slipID = entry.omikujiSlipID {
                OmikujiWidgetView(slipID: slipID)
            } else {
                NekoWidgetView(entry: entry)
            }
        }
        .configurationDisplayName("ねこのまど")
        .description("このiPhoneの猫写真、またはまどに届いた一枚を表示します。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
