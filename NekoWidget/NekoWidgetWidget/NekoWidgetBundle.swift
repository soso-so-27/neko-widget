import Foundation
import SwiftUI
import WidgetKit

/// 12/30: a WidgetBundle cannot leave a Widget out by an ordinary condition,
/// so the build's bundle is chosen here. Public builds run `NekoWidgetBundle`
/// exactly as before; the 猫おみくじ Widget exists only in
/// `NekoWidgetOmikujiBundle`.
@main
enum NekoWidgetExtensionEntry {
    @MainActor
    static func main() {
        if OmikujiInlet.isEnabled {
            NekoWidgetOmikujiBundle.main()
        } else {
            NekoWidgetBundle.main()
        }
    }
}

struct NekoWidgetBundle: WidgetBundle {
    init() {
        SharedLog.widget.info(
            "lifecycle",
            "Widget extension process initialized",
            metadata: [
                "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            ]
        )
    }

    var body: some Widget {
        NekoWidget()
        ShowcaseWidget()
        if #available(iOS 18.0, *) {
            ShowcaseControl()
        }
    }
}

/// The same Widgets, and the 猫おみくじ Widget after them.
struct NekoWidgetOmikujiBundle: WidgetBundle {
    var body: some Widget {
        NekoWidgetBundle().body
        OmikujiWidget()
    }
}
