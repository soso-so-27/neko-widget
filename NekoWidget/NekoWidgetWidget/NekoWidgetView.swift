import SwiftUI
import WidgetKit
#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE
import Foundation
import ImageIO
import UIKit
#if CLOUDY_DAY_WORDS_WIDGET_FIXTURE
import CoreImage
#endif
#endif

#if APP_STORE_SCREENSHOT_WIDGET_FIXTURE && !DEBUG
#error("The App Store Widget screenshot fixture must never compile outside Debug.")
#endif
#if WIDGET_VISUAL_REVIEW_FIXTURE && (!DEBUG || !APP_STORE_SCREENSHOT_WIDGET_FIXTURE)
#error("Widget visual review requires Debug and the dedicated screenshot fixture.")
#endif
#if (WIDGET_VISUAL_REVIEW_GROUP_WINDOW || WIDGET_VISUAL_REVIEW_LONG_CAPTION || WIDGET_VISUAL_REVIEW_NO_CAPTION || WIDGET_VISUAL_REVIEW_WHITE_BACKGROUND || WIDGET_VISUAL_REVIEW_LARGE_TEXT) && !WIDGET_VISUAL_REVIEW_FIXTURE
#error("Widget review scenarios require the dedicated visual review fixture.")
#endif
#if WIDGET_VISUAL_REVIEW_LONG_CAPTION && WIDGET_VISUAL_REVIEW_NO_CAPTION
#error("Choose one Widget caption review scenario per build.")
#endif
#if OFFICIAL_WINDOW_WIDGET_FIXTURE && (!DEBUG || !APP_STORE_SCREENSHOT_WIDGET_FIXTURE)
#error("Official Widget review requires Debug and the dedicated screenshot fixture.")
#endif
#if OFFICIAL_WINDOW_WIDGET_FIXTURE && WIDGET_VISUAL_REVIEW_FIXTURE
#error("Choose either the official or private-window Widget review fixture.")
#endif
#if PERSONAL_REDISCOVERY_WIDGET_FIXTURE && (!DEBUG || !APP_STORE_SCREENSHOT_WIDGET_FIXTURE)
#error("Personal rediscovery review requires Debug and the dedicated screenshot fixture.")
#endif
#if PERSONAL_REDISCOVERY_WIDGET_FIXTURE && (OFFICIAL_WINDOW_WIDGET_FIXTURE || WIDGET_VISUAL_REVIEW_FIXTURE)
#error("Choose one photo source for the Widget review fixture.")
#endif
#if PERSONAL_REDISCOVERY_WIDGET_USED_FIXTURE && !PERSONAL_REDISCOVERY_WIDGET_FIXTURE
#error("The used state requires the personal rediscovery Widget fixture.")
#endif
#if CLOUDY_DAY_WORDS_WIDGET_FIXTURE && (!DEBUG || !APP_STORE_SCREENSHOT_WIDGET_FIXTURE)
#error("The cloudy day-words review requires Debug and the dedicated screenshot fixture.")
#endif
#if CLOUDY_DAY_WORDS_WIDGET_FIXTURE && (OFFICIAL_WINDOW_WIDGET_FIXTURE || WIDGET_VISUAL_REVIEW_FIXTURE || PERSONAL_REDISCOVERY_WIDGET_FIXTURE)
#error("Choose one photo source for the Widget review fixture.")
#endif

struct NekoWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let entry: NekoWidgetEntry

    var body: some View {
        // Only the capsule reveals a cloudy window (11/3: a stray tap used to
        // clear it). Elsewhere a cloudy tap does nothing (11/5); the URL is nil
        // while cloudy, so the photo itself is never opened before the reveal.
        photoContent.widgetURL(entry.photoURL)
#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE && CLOUDY_DAY_WORDS_WIDGET_FIXTURE
        // Review-only: which state this capture shows and the tag's forms.
        .overlay(alignment: .top) {
            GeometryReader { proxy in
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppStoreWidgetPreviewFixture.dayWordsDebugLabel(entry)
                         + " w=\(Int(proxy.size.width)) avail=\(Int(proxy.size.width - 24))")
                        .font(.system(size: 8, weight: .medium)).foregroundStyle(.yellow)
                        .lineLimit(4).padding(2).background(.black.opacity(0.8))
                    if family == .systemLarge { dayWordsProbePanel(width: proxy.size.width - 24) }
                }
            }
        }
#endif
        .containerBackground(for: .widget) {
            Color(red: 0.12, green: 0.10, blue: 0.09)
        }
        // The whole window clears at once: the capsule answers the tap first,
        // the fog thins evenly where it is, and the clear photo dissolves in
        // over the cloudy one at the same size, edge to edge. WidgetKit
        // animates only transitions (two seconds at most), so each part
        // leaves with its own transition; the reveal settles within 1.9 s.
        .animation(reduceMotion ? nil : CloudyRevealMotion.photo, value: entry.cloudyWindowSelection?.revealedAt)
    }

    /// A cloudy window's clear photo fades in on top of the cloudy one, which
    /// stays fully opaque underneath until the end (its removal is a scale so
    /// small it cannot be seen, only so it is kept for the whole animation).
    /// No blur and no visible scale: a blur picks up the transparent edge and
    /// thins the frame first, letting the dark ground show as a border.
    /// Every other photo change keeps the plain blur replace.
    private var photoTransition: AnyTransition {
        if reduceMotion { return .opacity }
        if entry.cloudyWindowSelection != nil {
            return .asymmetric(insertion: .opacity, removal: .scale(scale: 0.999))
        }
        return AnyTransition(.blurReplace)
    }

    /// The clear photo sits above the cloudy one it replaces. A removed view
    /// keeps its last zIndex, so the outgoing cloudy photo stays at 0.
    private var photoZIndex: Double {
        entry.cloudyWindowSelection?.revealedAt == nil ? 0 : 1
    }

    private var photoContent: some View {
        Group {
            if
                let cacheFilename = entry.cacheFilename,
                let variant = entry.imageVariant,
                let image = WidgetCacheImageLoader.image(
                    cacheFilename: cacheFilename,
                    photoSourceIdentifier: entry.photoSourceIdentifier,
                    maximumPixelSize: maximumPixelSize(for: variant)
                )
            {
                GeometryReader { proxy in
                    ZStack {
                        Color(red: 0.12, green: 0.10, blue: 0.09)

                        // Every photo fills the Widget, including a legacy cache
                        // briefly retained while the app and extension update.
                        // Keep the source ratio and crop only the overflow.
                        // iOS 18 tinted and clear Home Screens: the photo keeps
                        // its colours instead of becoming one flat tinted square.
                        // Own stack, so the photo's zIndex orders only the old
                        // and new photo and never lifts it above the fog.
                        ZStack {
                            Image(uiImage: image)
                                .resizable()
                                .interpolation(.high)
                                .widgetFullColorPhoto()
                                .scaledToFill()
                                .frame(
                                    width: proxy.size.width,
                                    height: proxy.size.height
                                )
                                .clipped()
                                .id(entry.cacheFilename)
                                .zIndex(photoZIndex)
                                .transition(photoTransition)
                        }

                        if entry.cloudyWindowSelection != nil {
                            CloudyFogPuffs(isCloudy: entry.cloudyWindowSelection?.revealedAt == nil,
                                           size: proxy.size, reduceMotion: reduceMotion)
                        }

                        // While cloudy, a tap beside the capsule stays on the
                        // Home Screen instead of opening the app (11/5).
                        if let selection = entry.cloudyWindowSelection, selection.revealedAt == nil {
                            Button(intent: CloudyWindowIdleTapIntent()) {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHidden(true)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loadedPhotoAccessibilityLabel)
                    .overlay(alignment: .bottom) {
                        if let selection = entry.cloudyWindowSelection {
                            ZStack {
                                if selection.revealedAt == nil {
                                    // Says what you get, not the verb: 「晴らす」 alone was unclear.
                                    // A 節目 day says whose day it is (11/15). Every tag shows
                                    // the longest form that fits on one line, never a cut
                                    // word; then the last form a little smaller; then the
                                    // hand alone. VoiceOver keeps the whole sentence.
                                    // 11/22: a 節目 or a work's day leads with its own
                                    // symbol (CloudyWindowDayText.tagSymbol), and drops it
                                    // first when space is short, before any smaller size.
                                    Button(intent: RevealCloudyWindowIntent(selection: selection)) {
                                        let forms = CloudyWindowDayText.revealForms(selection)
                                        let symbol = CloudyWindowDayText.tagSymbol(selection)
                                        let daySymbol = symbol != CloudyWindowDayText.tapSymbol
                                        ViewThatFits(in: .horizontal) {
                                            ForEach(forms.indices, id: \.self) { revealCapsule(forms[$0], symbol: symbol).dayWordsProbe($0) }
                                            if daySymbol {
                                                revealCapsuleChrome(Text(forms[forms.count - 1])
                                                    .font(.caption.weight(.semibold))).dayWordsProbe(3)
                                            }
                                            revealCapsuleChrome(ReducedRevealLabel(text: forms[forms.count - 1], showsSymbol: !daySymbol)
                                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)).dayWordsProbe(4)
                                            revealCapsuleChrome(Image(systemName: "hand.tap.fill")
                                                .font(.caption.weight(.semibold))).dayWordsProbe(5)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .padding(12)
                                    .accessibilityLabel(CloudyWindowDayText.spokenTagPrefix(selection) + (selection.albumPeriod == nil
                                        ? NSLocalizedString("くもりを晴らして、きょうの1枚を見る", comment: "") : NSLocalizedString("くもりを晴らして、作品を見る", comment: "")))
                                    .accessibilityIdentifier("cloudy-window-reveal")
                                    // Answers the tap: a short shrink and fade, ahead of the fog.
                                    .transition(reduceMotion ? AnyTransition.opacity
                                        : .scale(scale: 0.82).combined(with: .opacity))
                                } else if let lines = CloudyWindowDayText.revealedLine(selection) {
                                    // 11/15: 「1年前のきょう」 or 「むぎ 5歳」, as an official
                                    // window's name, coming in once the tag has gone.
                                    footerName {
                                        ViewThatFits(in: .horizontal) {
                                            Text(lines[0]).lineLimit(1)
                                            if lines.count > 1 { Text(lines[1]).lineLimit(1) }
                                        }
                                    }
                                    .transition(reduceMotion ? AnyTransition.opacity
                                        : AnyTransition.opacity.animation(CloudyRevealMotion.line))
                                }
                            }
                            .animation(reduceMotion ? nil : CloudyRevealMotion.capsule,
                                       value: selection.revealedAt)
                        } else if let photo = entry.officialPhoto {
                            // Same type, colour, inset and alignment as a window's
                            // name (left in Small, centred in Medium and Large), so
                            // an official and a private Widget side by side line up.
                            footerName {
                                Text(photo.displayCatName)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else if family == .systemSmall, let groupPhoto = entry.groupWindowPhoto, let caption = groupPhoto.caption {
                            smallGroupCaptionFooter(caption, photo: groupPhoto)
                        } else if isWindowPhoto {
                            familyPhotoFooter
                        } else {
                            photoActionButtons()
                                .padding(actionButtonInset)
                        }
                    }
                }
            } else {
                emptyState
            }
        }
#if WIDGET_VISUAL_REVIEW_LARGE_TEXT
        // Use the normal shipping text-size limits, with the environment at
        // its largest setting; this never changes ordinary or Release Widgets.
        .environment(\.dynamicTypeSize, .accessibility5)
#elseif DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE && CLOUDY_DAY_WORDS_WIDGET_FIXTURE
        // Review-only: two of the day-words states at the largest text size.
        .environment(\.dynamicTypeSize, AppStoreWidgetPreviewFixture.dayWordsTextSize(at: entry.date))
#endif
        // A photo is always navigation, never an implicit memory action.
        // The photo opens its detail; only the separate heart sends a reaction.
        // A received photo's bookmark only opens the app's save confirmation.
        // Personal-library memory stays explicit.
    }

    /// An official window's cat name, and a cloudy window's one line after
    /// clearing (11/15): the same type, colour, inset, alignment and band.
    private func footerName<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.caption2)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.white.opacity(0.92))
            .multilineTextAlignment(footerTextLineAlignment)
            .padding(.bottom, footerTextBottomInset)
            .padding(.horizontal, footerInset)
            .padding(.bottom, footerInset)
            .frame(maxWidth: .infinity, alignment: footerTextAlignment)
            .background { footerBand(fadeHeight: 16) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The cloudy window's tag: what clearing shows, one line, after the
    /// hand or the day's own symbol (11/22) at the same size and colour.
    private func revealCapsule(_ text: String, symbol: String = CloudyWindowDayText.tapSymbol) -> some View {
        revealCapsuleChrome(Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold)))
    }

    private func revealCapsuleChrome<Content: View>(_ content: Content) -> some View {
        content
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.black.opacity(0.35), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE && CLOUDY_DAY_WORDS_WIDGET_FIXTURE
    /// Review-only (Large): each sample tag's own size when fixed, and which
    /// child ViewThatFits picks at the tag's available width (stroke colour).
    @ViewBuilder private func dayWordsProbePanel(width: CGFloat) -> some View {
        let samples = ["そらが来て 4年", "そらが来て 4 年", "そらが来て ４年", "そらが来て 5年",
                       "そらが来て 14年", "そらが来て 1年", "うちに来た日"]
        VStack(alignment: .leading, spacing: 0) {
            ForEach(samples.indices, id: \.self) { index in
                revealCapsule(samples[index]).fixedSize()
                    .background(GeometryReader { size in
                        Text("\(Int(size.size.width))x\(Int(size.size.height))")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.yellow)
                            .padding(1).background(.black)
                            .fixedSize().offset(x: size.size.width + 2)
                    })
            }
            ForEach(["そらが来て 4年", "そらが来て 1年"], id: \.self) { first in
                ViewThatFits(in: .horizontal) {
                    revealCapsule(first).dayWordsProbe(0)
                    revealCapsule("うちに来た日").dayWordsProbe(2)
                }
                .frame(width: width, alignment: .leading)
            }
            ViewThatFits(in: .horizontal) {
                Text("そらが来て 4年").lineLimit(1).foregroundStyle(.white).dayWordsProbe(0)
                Text("うちに来た日").foregroundStyle(.white).dayWordsProbe(2)
            }
            .frame(width: width, alignment: .leading)
        }
        .scaleEffect(0.75, anchor: .topLeading)
    }
#endif

    /// Used only inside the successfully decoded photo branch above. The
    /// optional text never gives an empty or personal-library Widget a caption.
    /// A two-person or group window photo; both use the window footer.
    private var isWindowPhoto: Bool {
        WidgetPhotoSource.isFamilyWindowSourceID(entry.photoSourceIdentifier)
            || GroupWidgetCache.isGroupSourceID(entry.photoSourceIdentifier)
    }

    private var familyCaption: String? {
        guard isWindowPhoto,
              let text = entry.familyCaption?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    /// 12/11: Small has room for the sender only; a cut date (「ママから・12月…」)
    /// says nothing, so Small drops it. Medium and Large keep 「ママから・12月8日」.
    private func groupSender(_ photo: GroupWindowPhotoReference) -> String? {
        family == .systemSmall ? photo.senderName : photo.senderLine
    }

    private var footerHeadline: String? {
        if let photo = entry.groupWindowPhoto { return photo.caption ?? groupSender(photo) }
        return familyCaption
    }

    /// With a ひとこと the sender is the second line; this iPhone's own photo
    /// has no sender, so its window's name keeps the second line.
    private var footerSubtitle: String? {
        if let photo = entry.groupWindowPhoto, photo.caption != nil {
            return groupSender(photo) ?? entry.windowDisplayName
        }
        return entry.windowDisplayName
    }

    /// What the photo is, never how to tap it (VoiceOver says that itself).
    /// While cloudy only the state; the capsule says what clearing shows.
    private var loadedPhotoAccessibilityLabel: String {
        if let selection = entry.cloudyWindowSelection, selection.revealedAt == nil {
            return selection.albumPeriod == nil ? NSLocalizedString("くもりのまど", comment: "") : NSLocalizedString("くもりのまど。作品がとどきました", comment: "")
        }
        if let photo = entry.officialPhoto { return String(format: NSLocalizedString("%@。%@の写真", comment: ""), "\(entry.windowDisplayName)", "\(photo.displayCatName)") }
        guard isWindowPhoto
        else { return NSLocalizedString("このiPhoneで見つけた猫の写真", comment: "") + CloudyWindowDayText.spokenPhotoSuffix(entry.cloudyWindowSelection) }
        let photo = String(format: NSLocalizedString("%@に届いた猫の写真", comment: ""), "\(entry.windowDisplayName)")
        if GroupWidgetCache.isGroupSourceID(entry.photoSourceIdentifier) {
            guard let group = entry.groupWindowPhoto else { return photo }
            if NekoDisplayLocale.usesEnglish {
                let detail = group.senderLine.map { "\(entry.windowDisplayName). \($0)" }
                    ?? String(format: NSLocalizedString("%@。自分が届けた写真", comment: ""), entry.windowDisplayName)
                return group.caption.map { String(format: NSLocalizedString("%@。ひとこと、%@", comment: ""), detail, $0) } ?? detail
            }
            let description = group.senderLine.map { "\(entry.windowDisplayName)。\($0)の写真" }
                ?? "\(entry.windowDisplayName)。自分が届けた写真"
            return group.caption.map { "\(description)。ひとこと、\($0)" } ?? description
        }
        return familyCaption.map { String(format: NSLocalizedString("%@。ひとこと、%@", comment: ""), "\(photo)", "\($0)") } ?? photo
    }

    /// One quiet footer for shared photos. Its background covers the full
    /// width and fades into the image, without adding separate text panels.
    /// The heart sits bottom-left and the bookmark bottom-right, where the
    /// personal Widget keeps its own bookmark. A Small Widget has no bookmark,
    /// so its name sits bottom-left like the official window's and the heart
    /// takes the free right side; the name then never shifts with the heart.
    private var familyPhotoFooter: some View {
        ZStack(alignment: .bottom) {
            // The band is only as tall as the text, never as tall as the
            // 44pt controls, which carry their own dark circles. A hidden
            // copy of the text sizes it across the full width.
            familyFooterText
                .hidden()
                .padding(.horizontal, footerInset)
                .padding(.bottom, footerInset)
                .background { footerBand(fadeHeight: footerHeadline == nil ? 16 : 26) }

            HStack(alignment: .bottom, spacing: 6) {
                if family == .systemSmall {
                    familyFooterText
                    familyHeartShortcut
                } else {
                    familyHeartShortcut
                    familyFooterText
                    familyMemoryShortcut
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, footerInset)
            .padding(.bottom, footerInset)
        }
    }

    private var familyFooterText: some View {
        VStack(alignment: footerTextAlignment.horizontal, spacing: 4) {
            if let headline = footerHeadline {
                footerHeadlineText(headline)
            }
            if let subtitle = footerSubtitle {
                footerSubtitleText(subtitle)
            }
        }
        // Bottom-aligned with the control circles, not with their 44pt frames.
        .padding(.bottom, footerTextBottomInset)
        .frame(maxWidth: .infinity, alignment: footerTextAlignment)
        // Only the text is decorative. Hiding or disabling the entire
        // footer would also hide the controls from touch and VoiceOver.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func smallGroupCaptionFooter(_ caption: String, photo: GroupWindowPhotoReference) -> some View {
        let second = groupSender(photo) ?? entry.windowDisplayName
        return ZStack(alignment: .bottom) {
            // As in familyPhotoFooter, the band is only as tall as the text
            // and the 30pt heart circle, never the heart's 44pt frame.
            VStack(alignment: .leading, spacing: 0) {
                footerHeadlineText(caption)
                Color.clear.frame(height: 30)
            }
            .hidden()
            .padding(.horizontal, footerInset)
            .padding(.bottom, footerInset + footerTextBottomInset)
            .background { footerBand(fadeHeight: 16) }

            // The ひとこと spans the full width; the sender and the heart share
            // the row under it. -7 lifts the row's 44pt frame to its circle.
            VStack(alignment: .leading, spacing: -footerTextBottomInset) {
                footerHeadlineText(caption)
                HStack(alignment: .center, spacing: 6) {
                    footerSubtitleText(second)
                    groupHeartControl(photo)
                }
            }
            .padding(.horizontal, footerInset)
            .padding(.bottom, footerInset)
        }
    }

    /// Fades in over the photo, then stays dark directly under the text so
    /// a name stays readable on a white photo. Shared by window and official
    /// Widgets so two of them side by side carry the same band.
    private func footerBand(fadeHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.clear, .black.opacity(0.60)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: fadeHeight)
            LinearGradient(
                colors: [.black.opacity(0.60), .black.opacity(0.63)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .padding(.top, -fadeHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Edge inset of the footer, and the 7pt a 30pt control circle sits
    /// inside its 44pt frame: text bottoms align with the circle bottoms.
    private let footerInset: CGFloat = 12
    private let footerTextBottomInset: CGFloat = 7

    /// Small: left, beside the photo edge. Larger: centred between the controls.
    private var footerTextAlignment: Alignment {
        family == .systemSmall ? .leading : .center
    }

    private var footerTextLineAlignment: TextAlignment {
        family == .systemSmall ? .leading : .center
    }

    @ViewBuilder
    private var familyHeartShortcut: some View {
        if let groupPhoto = entry.groupWindowPhoto {
            groupHeartControl(groupPhoto)
        } else if let sourceDigest = entry.familySourceDigest,
           let localWindowID = WidgetPhotoSource.localWindowID(
               from: entry.photoSourceIdentifier
           ), entry.isBookmarkInteractionEnabled {
            familyHeartControl(
                sourceDigest: sourceDigest,
                localWindowID: localWindowID
            )
        } else {
            // Inactive or legacy sources retain photo navigation but must not
            // offer a reaction against an unvalidated target.
            unavailableHeartSlot
        }
    }

    /// A group window photo's heart: the app sends it in the background.
    @ViewBuilder
    private func groupHeartControl(_ photo: GroupWindowPhotoReference) -> some View {
        if photo.isOwn {
            unavailableHeartSlot
        } else if entry.familyHeartStatus == .serverAccepted {
            heartMark(status: .serverAccepted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("ハートを送りました")
        } else {
            Button(intent: SendGroupWidgetHeartIntent(windowID: photo.windowID, photoID: photo.photoID)) {
                heartMark(status: .ready)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("ハートを送る")
            .accessibilityHint("アプリを開かずに送ります")
        }
    }

    @ViewBuilder
    private func familyHeartControl(
        sourceDigest: String,
        localWindowID: String
    ) -> some View {
        switch entry.familyHeartStatus {
        case .ready:
            Button(
                intent: SendFamilyWidgetHeartIntent(
                    sourceDigest: sourceDigest,
                    localWindowID: localWindowID
                )
            ) {
                heartMark(status: .ready)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("ハートを送る")
            .accessibilityHint("アプリを開かずに送ります")
        case .pending:
            Button(
                intent: SendFamilyWidgetHeartIntent(
                    sourceDigest: sourceDigest,
                    localWindowID: localWindowID
                )
            ) {
                heartMark(status: .pending)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("ハートはまだ送れていません")
            .accessibilityHint("押すと、もう一度送ります")
        case .serverAccepted:
            heartMark(status: .serverAccepted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("ハートを送りました")
                .accessibilityHint("相手が見たかどうかは分かりません")
        case .hidden:
            unavailableHeartSlot
        }
    }

    private var unavailableHeartSlot: some View {
        // Keep the text and action position stable when a heart expires.
        Color.clear
            .frame(width: 44, height: 44)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func heartMark(status: FamilyWidgetHeartStatus) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: status == .serverAccepted ? "heart.fill" : "heart")
                .invalidatableContent()

            if status == .pending {
                Image(systemName: "clock.fill")
                    .font(.caption2.weight(.bold))
                    .padding(1.5)
                    .background(Color.black.opacity(0.82), in: Circle())
                    .offset(x: 2, y: 2)
            }
        }
        .font(.footnote.weight(.medium))
        // Sent: red, as in the app. Not yet: white outline.
        .foregroundStyle(status == .serverAccepted ? Color.red : .white)
        .frame(width: 30, height: 30)
        .background(Color.black.opacity(0.64), in: Circle())
        .overlay {
            Circle()
                .stroke(Color.white.opacity(0.20), lineWidth: 0.5)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    /// A received photo is copied to Photos when it becomes a favorite, so
    /// the Widget never saves it directly. The bookmark opens the exact
    /// window/photo pair, and the app asks before copying. A Small Widget has
    /// no Link targets; its whole surface keeps opening the photo instead.
    @ViewBuilder
    private var familyMemoryShortcut: some View {
        if family != .systemSmall {
            if entry.isBookmarkInteractionEnabled, entry.isBookmarked {
                memoryMark(isSelected: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("お気に入りの写真")
                    .accessibilityHint("アプリのお気に入りから外せます")
            } else if entry.isBookmarkInteractionEnabled,
                      let memoryActionURL = entry.memoryActionURL {
                Link(destination: memoryActionURL) {
                    memoryMark(isSelected: false)
                }
                .accessibilityLabel("お気に入りに追加")
                .accessibilityHint("アプリを開いて、お気に入りに追加します")
            } else {
                // Keep the caption centered when the target cannot be checked.
                unavailableHeartSlot
            }
        }
    }

    /// A ひとこと is bolder than the sender line; Large gives it one size more.
    private var headlineFont: Font {
        guard entry.groupWindowPhoto?.caption != nil else { return .caption }
        return family == .systemLarge ? .footnote.weight(.semibold) : .caption.weight(.semibold)
    }

    private func footerHeadlineText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(headlineFont)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.white)
            .multilineTextAlignment(footerTextLineAlignment)
            .lineLimit(family == .systemLarge ? 2 : 1)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: footerTextAlignment)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func photoActionButtons() -> some View {
        if let localIdentifier = entry.localIdentifier,
           entry.photoSourceIdentifier == WidgetPhotoSource.personalLibraryID {
            actionTray {
                if entry.isLikeInteractionEnabled {
                    if entry.isLiked {
                        memoryMark(isSelected: true)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("お気に入りの写真")
                            .accessibilityHint("アプリのお気に入りから外せます")
                    } else {
                        Button(
                            intent: ToggleWidgetLikeIntent(
                                localIdentifier: localIdentifier,
                                fallbackIsLiked: false
                            )
                        ) {
                            memoryMark(isSelected: false, invalidatesContent: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("お気に入りに追加")
                        .accessibilityHint("アプリを開かず、自分のお気に入りに追加します")
                    }
                }
            }
        }
    }

    private func actionTray<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: actionButtonSpacing) {
            dailyPersonalPhotoControl
            Spacer(minLength: 0)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// While membership selection is stopped the entry arrives with
    /// `.unavailable`, so the Widget shows the photo alone: no pause, lock or
    /// grey mark (ADR-027). Tapping the photo opens the app, which explains.
    @ViewBuilder
    private var dailyPersonalPhotoControl: some View {
        switch entry.personalRediscoveryAction {
        case let .available(token):
            Button(intent: DailyPersonalPhotoIntent(token: token)) {
                dailyPersonalPhotoMark(isUsed: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("もう一枚")
            .accessibilityHint("1日に1回、このiPhoneの猫写真を切り替えます")
            .accessibilityIdentifier("personal-widget-another-photo")
        case .used:
            Button(intent: DailyPersonalPhotoIntent()) {
                dailyPersonalPhotoMark(isUsed: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("きょうはめくりました")
            .accessibilityHint("あしたまで、この写真を表示します")
            .accessibilityIdentifier("personal-widget-turned")
        case .unavailable:
            EmptyView()
        }
    }

    private func dailyPersonalPhotoMark(isUsed: Bool) -> some View {
        // 「もう一枚」 is shuffle: arrow.clockwise means 「読み込み直す」 in the app.
        Image(systemName: isUsed ? "checkmark" : "shuffle")
        .font(.footnote.weight(.medium))
        .invalidatableContent()
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(Color.black.opacity(0.64), in: Circle())
        .overlay { Circle().stroke(Color.white.opacity(0.20), lineWidth: 0.5) }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    /// The private-memory control stays in exactly the same place before and
    /// after selection. Its visible label is intentionally omitted so the cat
    /// photo remains primary; VoiceOver continues to announce the full action.
    private func memoryMark(
        isSelected: Bool,
        invalidatesContent: Bool = false
    ) -> some View {
        Group {
            if invalidatesContent {
                Image(systemName: isSelected ? "bookmark.fill" : "bookmark")
                    .invalidatableContent()
            } else {
                Image(systemName: isSelected ? "bookmark.fill" : "bookmark")
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(Color.black.opacity(0.64), in: Circle())
        .overlay {
            Circle()
                .stroke(Color.white.opacity(0.20), lineWidth: 0.5)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    private func footerSubtitleText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(.white.opacity(0.92))
            .multilineTextAlignment(footerTextLineAlignment)
            .frame(maxWidth: .infinity, alignment: footerTextAlignment)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var actionButtonSpacing: CGFloat {
        family == .systemSmall ? 2 : 4
    }

    private var actionButtonInset: CGFloat {
        family == .systemSmall ? 8 : 10
    }

    private func maximumPixelSize(for variant: WidgetImageVariant) -> Int {
        variant.maximumPixelDimension
    }

    /// An empty Widget names only a cause the app wrote down (photo access,
    /// no cat photos) or one the extension saw itself (unreadable, a reveal
    /// that was not saved); anything else stays "being prepared" (11/14).
    private var emptyState: some View {
        ZStack {
            LinearGradient(
                colors: [
                    QuietWindowPalette.backgroundTop,
                    QuietWindowPalette.backgroundBottom,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    QuietWindowPalette.cream.opacity(0.09),
                    .clear,
                ],
                center: .topLeading,
                startRadius: 0,
                endRadius: family == .systemLarge ? 280 : 170
            )

            VStack(spacing: family == .systemSmall ? 9 : 12) {
                QuietWindowMark()
                    .frame(
                        width: emptyStateMarkSize,
                        height: emptyStateMarkSize
                    )

                Text(emptyStateTitle)
                    .font(
                        family == .systemSmall
                            ? .subheadline.weight(.semibold)
                            : .headline.weight(.semibold)
                    )
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(QuietWindowPalette.cream.opacity(0.96))

                Text(emptyStateSubtitle)
                    .font(family == .systemSmall ? .caption2 : .caption)
                    .foregroundStyle(QuietWindowPalette.cream.opacity(0.62))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
            }
            .padding(family == .systemSmall ? 14 : 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(emptyStateTitle)。\(emptyStateSubtitle)")
    }

    private var emptyStateTitle: String {
        if let windowID = PublicWindowDefinition.windowID(from: entry.photoSourceIdentifier) {
            guard let definition = OfficialWindowConfiguration.definition(for: windowID) else { return NSLocalizedString("このまどは終わりました", comment: "") }
            if definition.endpoint == nil { return NSLocalizedString("公式のまどを準備中", comment: "") }
            return OfficialWindowStore.forWindow(definition).snapshot().isSubscribed ? NSLocalizedString("いま届いている写真はありません", comment: "") : definition.displayName
        }
        if let state = personalStuckState {
            // 11/10: not an error. Seen right after placing, before the app ran.
            if state == .preparing, isCloudyProfileSource { return NSLocalizedString("くもりのまどを準備しています", comment: "") }
            return state.title
        }
        if effectiveEmptyStateReason == .sourceUnavailable {
            return NSLocalizedString("このまどは終わりました", comment: "")
        }
        if effectiveEmptyStateReason == .needsApp {
            return WidgetStuckState.preparing.title
        }
        if WidgetPhotoSource.isFamilyWindowSourceID(entry.photoSourceIdentifier) {
            // Waiting also follows the expiry of a previously displayed photo.
            return NSLocalizedString("写真を待っています", comment: "")
        }
        if let windowID = GroupWidgetCache.windowID(fromSourceID: entry.photoSourceIdentifier) {
            // A group window says why it is empty: stopped, nothing sent yet,
            // or a photo the app has not drawn here yet.
            let cached = GroupWidgetCache.entry(windowID: windowID)
            if cached?.isPaused == true { return NSLocalizedString("このまどは止まっています", comment: "") }
            return cached?.photoID != nil ? NSLocalizedString("アプリを開くと写真が出ます", comment: "") : NSLocalizedString("まだ写真が届いていません", comment: "")
        }
        return WidgetStuckState.preparing.title
    }

    private var emptyStateSubtitle: String {
        if let windowID = PublicWindowDefinition.windowID(from: entry.photoSourceIdentifier) {
            // A retired official window says the same as its title (E2).
            guard OfficialWindowConfiguration.definition(for: windowID) != nil else { return NSLocalizedString("長押しして、別のまどを選んでください", comment: "") }
            return NSLocalizedString("タップしてまどを開く", comment: "")
        }
        if let state = personalStuckState {
            if state == .preparing, isCloudyProfileSource { return NSLocalizedString("アプリを一度開くと始まります", comment: "") }
            return state.subtitle
        }
        if effectiveEmptyStateReason == .sourceUnavailable {
            return NSLocalizedString("長押しして、別のまどを選んでください", comment: "")
        }
        if effectiveEmptyStateReason == .needsApp {
            return WidgetStuckState.preparing.subtitle
        }
        if WidgetPhotoSource.isFamilyWindowSourceID(entry.photoSourceIdentifier)
            || GroupWidgetCache.isGroupSourceID(entry.photoSourceIdentifier) {
            return entry.windowDisplayName
        }
        return WidgetStuckState.preparing.subtitle
    }

    private var isCloudyProfileSource: Bool {
        entry.photoSourceIdentifier.hasPrefix(CloudyWindowStore.profilePrefix)
    }

    /// This iPhone's photos and the cloudy windows say why they are empty
    /// (11/14, A1/A2/A8): the provider's cause, or an image that the provider
    /// found but could not be drawn here.
    private var personalStuckState: WidgetStuckState? {
        let source = entry.photoSourceIdentifier
        guard source == WidgetPhotoSource.personalLibraryID || isCloudyProfileSource else { return nil }
        if let state = entry.personalStuckState { return state }
        if entry.emptyStateReason == .none, entry.cacheFilename != nil { return .unreadable }
        if entry.emptyStateReason == .sourceUnavailable, isCloudyProfileSource { return .catRemoved }
        return .preparing
    }

    private var effectiveEmptyStateReason: WidgetEmptyStateReason {
        if entry.emptyStateReason == .none, entry.cacheFilename != nil {
            // The provider validated a file but image decoding failed while
            // rendering. This is actionable and must not look like "not yet".
            return .needsApp
        }
        return entry.emptyStateReason
    }

    private var emptyStateMarkSize: CGFloat {
        if family == .systemLarge {
            return 58
        }
        if family == .systemMedium {
            return 46
        }
        return 38
    }
}

private enum QuietWindowPalette {
    static let backgroundTop = Color(red: 0.12, green: 0.10, blue: 0.09)
    static let backgroundBottom = Color(red: 0.075, green: 0.067, blue: 0.06)
    static let cream = Color(red: 0.95, green: 0.91, blue: 0.84)
}

/// A quiet, reduced version of the app icon's window. The warm neutral frame
/// keeps an empty Widget recognizable without turning it into a bright tile.
private extension View {
    /// Review-only: a stroke whose colour says which tag branch ViewThatFits
    /// chose (forms 0-3 red/green/blue/cyan, smaller purple, hand orange).
    /// Ordinary and Release builds return the view unchanged.
    @ViewBuilder func dayWordsProbe(_ index: Int) -> some View {
#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE && CLOUDY_DAY_WORDS_WIDGET_FIXTURE
        overlay(Capsule().stroke([Color.red, .green, .blue, .cyan, .purple, .orange][index % 6], lineWidth: 3))
#else
        self
#endif
    }
}

/// The cloudy tag's last form when no form fits at full size (the largest
/// text in Small): 0.8 of the caption size. Widgets stop growing text a
/// little above the default, so the caller caps this one at xxxLarge.
private struct ReducedRevealLabel: View {
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 12
    let text: String
    /// False on a 節目 or a work's day: its symbol has already gone (11/22).
    var showsSymbol = true

    var body: some View {
        Group {
            if showsSymbol {
                Label(text, systemImage: CloudyWindowDayText.tapSymbol)
            } else {
                Text(text)
            }
        }
        .font(.system(size: size * 0.8, weight: .semibold))
    }
}

private struct QuietWindowMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(QuietWindowPalette.cream.opacity(0.025))

            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(QuietWindowPalette.cream.opacity(0.68), lineWidth: 1.25)

            QuietWindowOpening()
                .fill(QuietWindowPalette.cream.opacity(0.08))
                .padding(6)

            QuietWindowOpening()
                .stroke(QuietWindowPalette.cream.opacity(0.32), lineWidth: 0.75)
                .padding(6)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Mirrors the app icon's softly notched opening instead of using a generic
/// four-pane window or a primary-color app tile.
private struct QuietWindowOpening: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.minX + (rect.width * x),
                y: rect.minY + (rect.height * y)
            )
        }

        var path = Path()
        path.move(to: point(0, 0.08))
        path.addCurve(
            to: point(0.20, 0.08),
            control1: point(0, 0.025),
            control2: point(0.12, 0)
        )
        path.addLine(to: point(0.80, 0.08))
        path.addCurve(
            to: point(1, 0.08),
            control1: point(0.88, 0),
            control2: point(1, 0.025)
        )
        path.addLine(to: point(1, 0.84))
        path.addCurve(
            to: point(0.84, 1),
            control1: point(1, 0.93),
            control2: point(0.93, 1)
        )
        path.addLine(to: point(0.16, 1))
        path.addCurve(
            to: point(0, 0.84),
            control1: point(0.07, 1),
            control2: point(0, 0.93)
        )
        path.closeSubpath()
        return path
    }
}

#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE
/// A workflow-gated Widget Gallery preview. It is compiled only in Debug and
/// only when a screenshot run injects its dedicated compiler
/// condition. Ordinary Debug and every Release archive omit these pixels.
enum AppStoreWidgetPreviewFixture {
    static let cacheFilename = "app-store-widget-gallery-preview.fixture"

    static func image(maximumPixelSize: Int) -> UIImage? {
        if let root = ownerCaptureDirectory {
            let name = maximumPixelSize == WidgetImageVariant.medium.maximumPixelDimension ? "medium" : "large"
            guard let data = try? Data(contentsOf: root.appendingPathComponent(name + ".jpg")) else { return nil }
            return WidgetCacheImageLoader.decodedImage(data: data, maximumPixelSize: maximumPixelSize,
                fileHash: SharedLog.shortHash(cacheFilename))
        }
#if WIDGET_VISUAL_REVIEW_FIXTURE
#if WIDGET_VISUAL_REVIEW_WHITE_BACKGROUND
        // Uniform white is a worst-case text-contrast control, not a cat photo
        // or resolution evidence. Other scenarios retain the injected photos.
        let size = CGSize(width: 32, height: 32)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
#else
        let encoded: String
#if WIDGET_VISUAL_REVIEW_GROUP_WINDOW
        encoded = "__GROUP_WIDGET_REVIEW_JPEG_BASE64__"
#else
        // The family review uses the three production buildFamilyWindow crops.
        switch maximumPixelSize {
        case WidgetImageVariant.small.maximumPixelDimension:
            encoded = "__W1_WIDGET_SMALL_CACHE_JPEG_BASE64__"
        case WidgetImageVariant.medium.maximumPixelDimension:
            encoded = "__W1_WIDGET_MEDIUM_CACHE_JPEG_BASE64__"
        case WidgetImageVariant.large.maximumPixelDimension:
            encoded = "__W1_WIDGET_LARGE_CACHE_JPEG_BASE64__"
        default:
            return nil
        }
#endif
        guard let data = Data(base64Encoded: encoded),
              data.starts(with: [0xff, 0xd8])
        else { return nil }
        return WidgetCacheImageLoader.decodedImage(
            data: data,
            maximumPixelSize: maximumPixelSize,
            fileHash: SharedLog.shortHash(cacheFilename)
        )
#endif
#else
        return image
#endif
    }

    static func entry(at date: Date, variant: WidgetImageVariant) -> NekoWidgetEntry {
        if ownerCaptureDirectory != nil {
            var entry = NekoWidgetEntry(date: date, localIdentifier: nil, cacheFilename: cacheFilename,
                imageVariant: variant, photoSourceIdentifier: WidgetPhotoSource.personalLibraryID,
                familySourceDigest: nil, usesFamilySpecificImage: true,
                windowDisplayName: variant == .medium ? "むぎ" : "あめ",
                isLiked: false, isLikeInteractionEnabled: false, isBookmarked: false,
                isBookmarkInteractionEnabled: false, familyHeartStatus: .hidden,
                familyActionsRequireApp: false, emptyStateReason: .none)
            if variant == .medium {
                entry.cloudyWindowSelection = CloudyWindowSelection(scopeID: "fixture-owner-cloudy",
                    day: date, photoID: "fixture-owner-mugi", profileID: nil)
            }
            return entry
        }
#if CLOUDY_DAY_WORDS_WIDGET_FIXTURE
        return dayWordsEntry(at: date, variant: variant)
#elseif OFFICIAL_WINDOW_WIDGET_FIXTURE
        // Exercise the shipping official-photo footer and hidden-action branch.
        // These existing illustration pixels bypass feed/cache I/O only in this
        // explicit Debug capture; they are not evidence of real-photo quality.
        let photo = OfficialCatPhoto(
            id: "widget-review-photo", catID: "widget-review-cat",
            catName: "確認用の猫", credit: "コードで描いた確認用イラスト",
            caption: nil, photographedOn: nil,
            publishedAt: date.addingTimeInterval(-60),
            expiresAt: date.addingTimeInterval(86400),
            imageFilename: String(repeating: "a", count: 64) + ".jpg",
            sha256: String(repeating: "a", count: 64), width: 1000, height: 1000
        )
        return NekoWidgetEntry(
            date: date, localIdentifier: nil, cacheFilename: cacheFilename,
            imageVariant: variant, photoSourceIdentifier: OfficialWindowCatalog.sourceID,
            familySourceDigest: nil, usesFamilySpecificImage: false,
            windowDisplayName: OfficialWindowCatalog.displayName,
            isLiked: false, isLikeInteractionEnabled: false,
            isBookmarked: false, isBookmarkInteractionEnabled: false,
            familyHeartStatus: .hidden, familyActionsRequireApp: false,
            emptyStateReason: .none, officialPhoto: photo
        )
#elseif WIDGET_VISUAL_REVIEW_GROUP_WINDOW
        let cached = GroupWidgetCache.Entry(windowID: "review-window", windowName: "マイファミリー",
            photoID: "review-photo", imageFileName: cacheFilename, senderDisplayName: "ママ",
            capturedAt: date.addingTimeInterval(-3 * 86_400), isPaused: false, caption: caption(for: variant))
        return NekoWidgetTimelineProvider.groupPhotoEntry(cached, now: date, variant: variant)
#elseif WIDGET_VISUAL_REVIEW_FIXTURE
        // Fixed display-only identities; no catalog, room key, Photos or relay.
        // The Gallery capture never invokes these production action controls.
        return NekoWidgetEntry(
            date: date,
            localIdentifier: nil,
            cacheFilename: cacheFilename,
            imageVariant: variant,
            photoSourceIdentifier: WidgetPhotoSource.familyWindowIDPrefix
                + "00000000-0000-4000-8000-000000000001",
            familySourceDigest: String(repeating: "a", count: 64),
            usesFamilySpecificImage: true,
            windowDisplayName: NSLocalizedString("みんなのねこと毎日の写真のまど", comment: ""),
            isLiked: false,
            isLikeInteractionEnabled: false,
            isBookmarked: false,
            isBookmarkInteractionEnabled: true,
            familyHeartStatus: .ready,
            familyActionsRequireApp: false,
            emptyStateReason: .none,
            familyCaption: caption(for: variant)
        )
#elseif PERSONAL_REDISCOVERY_WIDGET_FIXTURE
        // Display-only identities exercise the production photo/save/turn
        // layout in WidgetKit's real size gallery. Tests do not invoke these
        // controls or treat these illustration pixels as photo-quality proof.
        var entry = NekoWidgetEntry(
            date: date, localIdentifier: "personal-widget-review-photo",
            cacheFilename: cacheFilename, imageVariant: variant,
            photoSourceIdentifier: WidgetPhotoSource.personalLibraryID,
            familySourceDigest: nil, usesFamilySpecificImage: false,
            windowDisplayName: PrivateWindowDisplayName.fallback,
            isLiked: false, isLikeInteractionEnabled: true,
            isBookmarked: false, isBookmarkInteractionEnabled: false,
            familyHeartStatus: .hidden, familyActionsRequireApp: false,
            emptyStateReason: .none
        )
#if PERSONAL_REDISCOVERY_WIDGET_USED_FIXTURE
        entry.personalRediscoveryAction = .used(grantID: "personal-widget-review-grant")
        // The existing three-size capture includes one paused example (photo
        // only, no control) without opening another Gallery session.
        // Small/Medium keep the used control.
        if variant == .large {
            entry.personalSelectionPaused = true
            entry.personalRediscoveryAction = .unavailable
        }
#else
        entry.personalRediscoveryAction = .available(token: PersonalRediscoveryEntryToken(
            id: "personal-widget-review-token", createdAt: date, eligibilityDay: "fixture-day",
            sourceID: WidgetPhotoSource.personalLibraryID, photoID: "personal-widget-review-photo",
            scopeRevision: "personal-widget-review-scope"
        ))
#endif
        return entry
#else
        return NekoWidgetEntry(
            date: date,
            localIdentifier: nil,
            cacheFilename: cacheFilename,
            imageVariant: variant,
            photoSourceIdentifier: WidgetPhotoSource.personalLibraryID,
            familySourceDigest: nil,
            usesFamilySpecificImage: true,
            windowDisplayName: PrivateWindowDisplayName.fallback,
            isLiked: false,
            isLikeInteractionEnabled: false,
            isBookmarked: false,
            isBookmarkInteractionEnabled: false,
            familyHeartStatus: .hidden,
            familyActionsRequireApp: false,
            emptyStateReason: .none
        )
#endif
    }

    private static var ownerCaptureDirectory: URL? {
        guard let root = SharedContainer.containerURL?.appendingPathComponent("owner-store-capture"),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("medium.jpg").path),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("large.jpg").path) else { return nil }
        return root
    }

#if WIDGET_VISUAL_REVIEW_FIXTURE
    /// Additional flags use the existing Widget-only fixture build setting:
    /// LONG_CAPTION or NO_CAPTION selects the same case for all three sizes;
    /// WHITE_BACKGROUND and LARGE_TEXT can be combined with either text case.
    private static func caption(for variant: WidgetImageVariant) -> String? {
#if WIDGET_VISUAL_REVIEW_NO_CAPTION
        return nil
#elseif WIDGET_VISUAL_REVIEW_LONG_CAPTION
        return longCaption
#else
        switch variant {
        case .small:
            return "おひるねのあと 🐾"
        case .medium:
            return "窓辺でのんびり。\nきょうもいっしょ 🐈"
        case .large:
            return longCaption
        }
#endif
    }

    private static var longCaption: String {
        // 100 Swift Characters, two line breaks, and emoji; the original text
        // remains available to VoiceOver even when the small preview truncates.
        String(repeating: "あたたかい窓辺でのんびり。", count: 6)
            + "\n今日もいっしょにいようね。\nおやすみ 🐾。"
    }
#endif

#if CLOUDY_DAY_WORDS_WIDGET_FIXTURE
    /// Review-only (11/15): the cloudy window's day words in every state, on
    /// two sample photos from ci/fixtures/cats, one state per fixed wall-clock
    /// slot so one Home Screen capture photographs each in turn. The capture
    /// workflow injects both JPEGs; without them the Widget shows no photo.
    /// Sample names only; never a user's cat, photo or Photos library.
    struct DayWordsState {
        let id: String
        let revealed: Bool
        let dayKind: CloudyWindowDayKind
        var dateYearsAgo: Int? = nil
        var dateSameDay: Bool? = nil
        var milestone: CloudyWindowMilestone? = nil
        var largeText = false
        var albumPeriod: String? = nil
    }

    static let dayWordsSlotSeconds: TimeInterval = 8
    static let dayWordsCachePrefix = "day-words-"
    /// Slots run through every state on the bright photo, then on the dark one.
    static let dayWordsPhotos = ["bright", "dark"]

    static let dayWordsStates: [DayWordsState] = { () -> [DayWordsState] in
        func cats(_ kind: CloudyWindowMilestoneKind, _ list: [(String, Int)]) -> CloudyWindowMilestone {
            CloudyWindowMilestone(kind: kind.rawValue, cats: list.enumerated().map {
                CloudyWindowMilestone.Cat(id: "fixture-cat-\($0.offset)", name: $0.element.0, years: $0.element.1, inPhoto: true)
            })
        }
        // Twenty characters each, the longest name a cat can have.
        let longA = "きなこもちだいふくまるのすけみたらしあん"
        let longB = "こむぎおはぎさくらもちまるのすけみたらし"
        return [
            .init(id: "cloudy-ordinary", revealed: false, dayKind: .ordinary),
            .init(id: "cloudy-birthday-one", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5)])),
            .init(id: "cloudy-birthday-long-name", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [(longA, 5)])),
            .init(id: "cloudy-birthday-two", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5), ("こむぎ", 3)])),
            .init(id: "cloudy-adoption-one", revealed: false, dayKind: .milestone,
                  milestone: cats(.adoption, [("そら", 4)])),
            .init(id: "clear-date-same-day", revealed: true, dayKind: .date, dateYearsAgo: 1, dateSameDay: true),
            .init(id: "clear-date-near", revealed: true, dayKind: .date, dateYearsAgo: 3, dateSameDay: false),
            .init(id: "clear-birthday-one", revealed: true, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5)])),
            .init(id: "clear-birthday-two", revealed: true, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5), ("こむぎ", 3)])),
            .init(id: "clear-birthday-two-long", revealed: true, dayKind: .milestone,
                  milestone: cats(.birthday, [(longA, 5), (longB, 3)])),
            .init(id: "clear-adoption-one", revealed: true, dayKind: .milestone,
                  milestone: cats(.adoption, [("そら", 4)])),
            .init(id: "clear-ordinary", revealed: true, dayKind: .ordinary),
            .init(id: "large-text-cloudy-birthday-two", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5), ("こむぎ", 3)]), largeText: true),
            .init(id: "large-text-clear-birthday-two", revealed: true, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5), ("こむぎ", 3)]), largeText: true),
            .init(id: "cloudy-album", revealed: false, dayKind: .ordinary, albumPeriod: "2026-10"),
            .init(id: "cloudy-adoption-one-year", revealed: false, dayKind: .milestone,
                  milestone: cats(.adoption, [("そら", 1)])),
            .init(id: "cloudy-adoption-two-same", revealed: false, dayKind: .milestone,
                  milestone: cats(.adoption, [("そら", 4), ("こむぎ", 4)])),
            .init(id: "cloudy-birthday-three", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [("そら", 5), ("こむぎ", 3), ("もち", 2)])),
            .init(id: "cloudy-birthday-name-years", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [("4年", 5)])),
            .init(id: "cloudy-birthday-name-kite", revealed: false, dayKind: .milestone,
                  milestone: cats(.birthday, [(NSLocalizedString("来て", comment: ""), 5)])),
        ]
    }()

    private static func dayWordsSlot(at date: Date) -> Int {
        let count = dayWordsStates.count * dayWordsPhotos.count
        let slot = Int((date.timeIntervalSince1970 / dayWordsSlotSeconds).rounded(.down))
        return ((slot % count) + count) % count
    }

    static func dayWordsDebugLabel(_ entry: NekoWidgetEntry) -> String {
        let slot = dayWordsSlot(at: entry.date)
        let state = dayWordsStates[slot % dayWordsStates.count]
        guard let selection = entry.cloudyWindowSelection else { return "#\(slot) \(state.id) no selection" }
        let cats: String = selection.milestone.map { m in
            m.kind + ":" + m.cats.map { "\($0.name),\($0.years),\($0.inPhoto)" }.joined(separator: ";")
        } ?? "-"
        return "#\(slot) \(state.id) kind=\(selection.dayKind ?? "nil") \(cats)\n"
            + CloudyWindowDayText.revealForms(selection).joined(separator: " / ")
    }

    static func dayWordsTextSize(at date: Date) -> DynamicTypeSize {
        dayWordsStates[dayWordsSlot(at: date) % dayWordsStates.count].largeText ? .accessibility5 : .large
    }

    /// One full round of slots, from the current slot's start.
    static func dayWordsEntries(from now: Date, variant: WidgetImageVariant) -> [NekoWidgetEntry] {
        let start = (now.timeIntervalSince1970 / dayWordsSlotSeconds).rounded(.down) * dayWordsSlotSeconds
        let count = dayWordsStates.count * dayWordsPhotos.count
        return (0...count).map {
            dayWordsEntry(at: Date(timeIntervalSince1970: start + Double($0) * dayWordsSlotSeconds), variant: variant)
        }
    }

    private static func dayWordsEntry(at date: Date, variant: WidgetImageVariant) -> NekoWidgetEntry {
        let slot = dayWordsSlot(at: date)
        let state = dayWordsStates[slot % dayWordsStates.count]
        let photo = dayWordsPhotos[slot / dayWordsStates.count]
        var entry = NekoWidgetEntry(
            date: date, localIdentifier: nil,
            cacheFilename: dayWordsCachePrefix + photo + (state.revealed ? "-clear" : "-cloudy") + ".fixture",
            imageVariant: variant, photoSourceIdentifier: WidgetPhotoSource.personalLibraryID,
            familySourceDigest: nil, usesFamilySpecificImage: true,
            windowDisplayName: PrivateWindowDisplayName.fallback,
            isLiked: false, isLikeInteractionEnabled: false, isBookmarked: false,
            isBookmarkInteractionEnabled: false, familyHeartStatus: .hidden,
            familyActionsRequireApp: false, emptyStateReason: .none
        )
        var selection = CloudyWindowSelection(scopeID: "fixture-day-words", day: date,
            photoID: "fixture-day-words-" + photo, profileID: nil)
        selection.revealedAt = state.revealed ? date.addingTimeInterval(-60) : nil
        selection.dayKind = state.dayKind.rawValue
        selection.dateYearsAgo = state.dateYearsAgo
        selection.dateSameDay = state.dateSameDay
        selection.milestone = state.milestone
        selection.albumPeriod = state.albumPeriod
        entry.cloudyWindowSelection = selection
        return entry
    }

    /// The injected sample photo, blurred for the cloudy states with the
    /// shipping preparer's default strength and edge clamping.
    static func dayWordsImage(cacheFilename: String, maximumPixelSize: Int) -> UIImage? {
        let encoded: String
        if cacheFilename.hasPrefix(dayWordsCachePrefix + "bright-") {
            encoded = "__DAY_WORDS_BRIGHT_JPEG_BASE64__"
        } else if cacheFilename.hasPrefix(dayWordsCachePrefix + "dark-") {
            encoded = "__DAY_WORDS_DARK_JPEG_BASE64__"
        } else {
            return nil
        }
        guard let data = Data(base64Encoded: encoded), data.starts(with: [0xff, 0xd8]),
              let image = WidgetCacheImageLoader.decodedImage(data: data, maximumPixelSize: maximumPixelSize,
                  fileHash: SharedLog.shortHash(cacheFilename))
        else { return nil }
        guard cacheFilename.hasSuffix("-cloudy.fixture") else { return image }
        guard let cg = image.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        let radius = CloudyWindowConfiguration().strength.radius * Double(cg.width) / 500
        let blurred = input.clampedToExtent().applyingFilter("CIGaussianBlur",
            parameters: [kCIInputRadiusKey: radius]).cropped(to: input.extent)
        guard let output = CIContext().createCGImage(blurred, from: input.extent) else { return nil }
        return UIImage(cgImage: output)
    }
#endif

    /// Original code-defined pixels only: no Photos input, account, network,
    /// EXIF/GPS, face, text, logo, or third-party asset lineage.
    static let image: UIImage = {
        let artboard = CGSize(width: 1_200, height: 1_200)
        let canvas = CGSize(width: 1_000, height: 1_000)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let background = UIColor(red: 0.875, green: 0.741, blue: 0.827, alpha: 1)
        let fur = UIColor(red: 0.510, green: 0.361, blue: 0.451, alpha: 1)
        let cream = UIColor(red: 0.949, green: 0.890, blue: 0.800, alpha: 1)
        let accent = UIColor(red: 0.376, green: 0.525, blue: 0.690, alpha: 1)

        return UIGraphicsImageRenderer(size: canvas, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(
                x: canvas.width / artboard.width,
                y: canvas.height / artboard.height
            )
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [background.cgColor, accent.withAlphaComponent(0.72).cgColor] as CFArray,
                locations: [0, 1]
            )!
            context.drawLinearGradient(
                gradient,
                start: .zero,
                end: CGPoint(x: artboard.width, y: artboard.height),
                options: []
            )

            UIColor.white.withAlphaComponent(0.28).setFill()
            UIBezierPath(ovalIn: CGRect(x: 95, y: 90, width: 310, height: 310)).fill()
            UIColor.white.withAlphaComponent(0.16).setFill()
            UIBezierPath(ovalIn: CGRect(x: 840, y: 170, width: 225, height: 225)).fill()

            cream.withAlphaComponent(0.88).setFill()
            UIBezierPath(
                roundedRect: CGRect(x: 90, y: 760, width: 1_020, height: 370),
                cornerRadius: 170
            ).fill()
            fur.setFill()
            UIBezierPath(ovalIn: CGRect(x: 285, y: 455, width: 630, height: 610)).fill()

            for points in [
                [CGPoint(x: 340, y: 500), CGPoint(x: 385, y: 220), CGPoint(x: 545, y: 455)],
                [CGPoint(x: 655, y: 455), CGPoint(x: 815, y: 220), CGPoint(x: 860, y: 500)],
            ] {
                let ear = UIBezierPath()
                ear.move(to: points[0])
                ear.addLine(to: points[1])
                ear.addLine(to: points[2])
                ear.close()
                ear.fill()
            }

            UIColor.systemPink.withAlphaComponent(0.42).setFill()
            for points in [
                [CGPoint(x: 385, y: 430), CGPoint(x: 410, y: 295), CGPoint(x: 490, y: 430)],
                [CGPoint(x: 710, y: 430), CGPoint(x: 790, y: 295), CGPoint(x: 815, y: 430)],
            ] {
                let innerEar = UIBezierPath()
                innerEar.move(to: points[0])
                innerEar.addLine(to: points[1])
                innerEar.addLine(to: points[2])
                innerEar.close()
                innerEar.fill()
            }

            fur.setFill()
            UIBezierPath(ovalIn: CGRect(x: 315, y: 365, width: 570, height: 520)).fill()
            cream.withAlphaComponent(0.90).setFill()
            UIBezierPath(ovalIn: CGRect(x: 430, y: 590, width: 340, height: 250)).fill()

            UIColor(red: 0.89, green: 0.75, blue: 0.30, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 430, y: 535, width: 105, height: 82)).fill()
            UIBezierPath(ovalIn: CGRect(x: 665, y: 535, width: 105, height: 82)).fill()
            UIColor.black.withAlphaComponent(0.82).setFill()
            UIBezierPath(ovalIn: CGRect(x: 475, y: 545, width: 22, height: 62)).fill()
            UIBezierPath(ovalIn: CGRect(x: 710, y: 545, width: 22, height: 62)).fill()

            UIColor.systemPink.withAlphaComponent(0.78).setFill()
            let nose = UIBezierPath()
            nose.move(to: CGPoint(x: 570, y: 670))
            nose.addLine(to: CGPoint(x: 630, y: 670))
            nose.addLine(to: CGPoint(x: 600, y: 710))
            nose.close()
            nose.fill()

            UIColor.white.withAlphaComponent(0.80).setStroke()
            for offset in [CGFloat(-42), 0, 42] {
                let left = UIBezierPath()
                left.move(to: CGPoint(x: 545, y: 715 + offset * 0.35))
                left.addLine(to: CGPoint(x: 245, y: 700 + offset))
                left.lineWidth = 7
                left.stroke()

                let right = UIBezierPath()
                right.move(to: CGPoint(x: 655, y: 715 + offset * 0.35))
                right.addLine(to: CGPoint(x: 955, y: 700 + offset))
                right.lineWidth = 7
                right.stroke()
            }

            cream.setFill()
            UIBezierPath(ovalIn: CGRect(x: 345, y: 875, width: 235, height: 185)).fill()
            UIBezierPath(ovalIn: CGRect(x: 620, y: 875, width: 235, height: 185)).fill()
        }
    }()
}
#endif

/// Timing of the cloudy window's reveal. Built-in transitions and curves
/// only: those are what WidgetKit documents for widgets (two seconds at most).
/// easeInOut: a fade that starts and ends gently reads as fog thinning on
/// its own, where an ease-out jumps at the start.
private enum CloudyRevealMotion {
    static let capsule = Animation.easeOut(duration: 0.25)
    /// 11/15: a date day's or 節目's line comes in after the tag has gone.
    static let line = Animation.easeInOut(duration: 0.6).delay(0.3)
    static let photo = Animation.easeInOut(duration: 1.9)
    static let fog = Animation.easeInOut(duration: 1.7)
}

/// Soft white fog over the cloudy window, reaching past every edge (the
/// Widget's frame trims the overflow) so it never gathers inside the frame.
/// When the window clears, the whole layer thins evenly where it is: no
/// movement, no spreading, no order.
private struct CloudyFogPuffs: View {
    let isCloudy: Bool
    let size: CGSize
    let reduceMotion: Bool

    private struct Puff: Identifiable {
        let id: Int
        let x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat
    }

    /// The four corner puffs cover their corners even after the blur.
    private let puffs: [Puff] = [
        Puff(id: 0, x: 0.20, y: 0.22, w: 1.15, h: 0.75),
        Puff(id: 1, x: 0.82, y: 0.20, w: 1.10, h: 0.75),
        Puff(id: 2, x: 0.50, y: 0.52, w: 1.30, h: 0.75),
        Puff(id: 3, x: 0.18, y: 0.80, w: 1.10, h: 0.75),
        Puff(id: 4, x: 0.84, y: 0.82, w: 1.10, h: 0.75),
    ]

    var body: some View {
        ZStack {
            if isCloudy {
                ZStack {
                    ForEach(puffs) { puff in
                        Ellipse()
                            .fill(Color.white.opacity(0.42))
                            .frame(width: size.width * puff.w, height: size.height * puff.h)
                            .blur(radius: min(size.width, size.height) * 0.12)
                            .position(x: size.width * puff.x, y: size.height * puff.y)
                    }
                }
                .frame(width: size.width, height: size.height)
                .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .animation(reduceMotion ? nil : CloudyRevealMotion.fog, value: isCloudy)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Image {
    /// A photo on the Home Screen stays in full colour in iOS 18's tinted and
    /// clear modes. Without it the system keeps only the photo's shape and
    /// fills it with the tint, so the cat disappears. iOS 17 has no such mode.
    @ViewBuilder func widgetFullColorPhoto() -> some View {
        if #available(iOS 18.0, *) {
            self.widgetAccentedRenderingMode(.fullColor)
        } else {
            self
        }
    }
}
