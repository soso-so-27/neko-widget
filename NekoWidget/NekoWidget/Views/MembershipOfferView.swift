import SwiftUI
import UIKit

/// The one Plus screen (ADR-027 5章). Presentation only: the host owns product
/// eligibility, purchases, restoration, and navigation. Opening this view never
/// starts a trial or a network request, and every price or trial string comes
/// from `MembershipOfferPresentation`, which is built from StoreKit's values.
struct MembershipOfferView: View {
    let context: PlusOfferContext
    let photo: UIImage?
    /// One of the person's own cat photos, read from Photos only when shown.
    let photoAsset: PlusOfferPhoto?
    let offer: MembershipOfferPresentation?
    let isWorking: Bool
    let canPurchase: Bool
    let canRestore: Bool
    /// 11/24: a new purchase cannot start (unknown, or Apple holds one); the main button restores.
    let purchaseRestores: Bool
    let message: String?
    /// 11/15 (TestFlight 378): the message says to press 「購入を復元」, so the
    /// one 「購入を復元」 moves from the links to right under it.
    let restoreNearMessage: Bool
    let isMember: Bool
    /// 「11月9日まで使えます」 in place of 「Plusを利用中です」 when Plus will not renew.
    let memberEndLine: String?
    let purchaseTitle: String?
    let canRefresh: Bool
    let onRefresh: (() -> Void)?
    /// No price could be read: 「もう一度読み込む」 reads it again (11/12, review 8).
    let canReloadOffer: Bool
    let onReloadOffer: (() -> Void)?
    let onManageSubscription: (() -> Void)?
    let onPurchase: () -> Void
    let onRestore: () -> Void
    let onClose: () -> Void
    /// The first run's last page is this screen itself, with its own
    /// 「あとで」: no close button there (11/7).
    let showsClose: Bool
    /// In place of the context's own reason line (the year's work, 11/12).
    let reasonOverride: String?
    /// 11/20: お問い合わせ under the message, after a restore failure that
    /// waiting cannot fix (the same link as Settings). nil hides it.
    let supportURL: URL?
    /// False on the first offer when no work can be opened yet (11/22, ④).
    let worksFirst: Bool
    let onboardingPhoto: PhotoPresentation?
    let isGuideReplay: Bool
    /// 「購入を復元」 was pressed, so its spinner sits on that link, not on the
    /// purchase button (11/6). Cleared when the work ends.
    @State private var running: String?
    /// A short screen (iPhone SE): the pinned block is tighter (11/12: it
    /// took a third of the screen there).
    @State private var isShortScreen = false
    @ScaledMetric(relativeTo: .subheadline) private var valueIconWidth: CGFloat = 28
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var featureIconWidth: CGFloat = 26

    /// 11/12: 「続ける」 read as if the free days stop without Plus.
    static let heading = "うちの子との毎日を、もっと残す"
    /// The first automatic offer's explicit exit. A resumed onboarding
    /// page already has its own skip button. 12/25: shown under 「今は見送る」.
    static let staysFreeLine = "Plusにしなくても、このまま無料で使えます。"
    /// What Plus is, in the LP's words, plus saving (part of the 980 yen since 10/20).
    /// The daily Widget photo is free since 11/11 and a new memo since 11/13,
    /// so neither is listed.
    static let values = [
        // 11/22: the seasonal movie is not in 1.0; the year's work is Plus too.
        (SeasonalMovieRelease.isAvailable ? "月の作品、季節のムービー" : "月の作品、1年の作品", "rectangle.stack"),
        ("まどを作って、家族と写真を届け合う", "person.2"),
        ("家族の手帳を作って、家族と一緒に書く", "book.closed"),
        (String(format: NSLocalizedString("%@を保存して、新しいiPhoneに戻せる", comment: ""), "\(AutoSaveWording.contents)"), "icloud"),
    ]
    /// 11/22 (④): with no work to open yet (a kitten just met), the works'
    /// row goes last, after what Plus already does today. Same rows, same words.
    static func values(worksFirst: Bool, context: PlusOfferContext = .onboarding) -> [(String, String)] {
        if context == .createWindow { return [values[1], values[0]] + values.dropFirst(2) }
        if context == .createFamily || context == .continueFamily {
            return [values[2], values[1], values[0], values[3]]
        }
        if context == .preservation { return [values[3]] + values.dropLast() }
        if context == .continueWindow { return [values[1], values[0]] + values.dropFirst(2) }
        return worksFirst ? values : Array(values.dropFirst()) + values.prefix(1)
    }
    static let reassurances = [
        "いつでも解約できます",
        // 11/14: only what this iPhone keeps; the auto-save copy ends 12 months later.
        "解約しても、このiPhoneの写真・メモ・まどの写真は消えません",
        "招待した家族は無料で参加できます",
    ]
    /// Apple's own instructions; the app never cancels on the person's behalf.
    static let cancellationHelpURL = NekoDisplayLocale.usesEnglish
        ? URL(string: "https://support.apple.com/en-us/118428") : URL(string: "https://support.apple.com/ja-jp/118428")
    /// The privacy page under the purchase button (App Review). A build that
    /// can sell always has it: the live storefront does not load an offer
    /// without it (`MembershipStoreKitClient.load`), and release overlays set it.
    static var privacyURL: URL? {
#if DEBUG
        // The no-charge preview fixture stands in for such a build. Debug
        // leaves the release overlay's links empty, which hid this link there.
        if CommandLine.arguments.contains("--membership-offer-ui-fixture") {
            return AppPublicLinksConfiguration.current.privacyURL ?? URL(string: "https://nekonomado.com/privacy/")
        }
#endif
        return AppPublicLinksConfiguration.current.privacyURL
    }

    init(
        context: PlusOfferContext,
        photo: UIImage? = nil,
        photoAsset: PlusOfferPhoto? = nil,
        offer: MembershipOfferPresentation?,
        isWorking: Bool,
        canPurchase: Bool,
        canRestore: Bool,
        purchaseRestores: Bool = false,
        message: String?,
        restoreNearMessage: Bool = false,
        isMember: Bool = false,
        memberEndLine: String? = nil,
        purchaseTitle: String? = nil,
        canRefresh: Bool = false,
        onRefresh: (() -> Void)? = nil,
        canReloadOffer: Bool = false,
        onReloadOffer: (() -> Void)? = nil,
        onManageSubscription: (() -> Void)? = nil,
        onPurchase: @escaping () -> Void,
        onRestore: @escaping () -> Void,
        onClose: @escaping () -> Void,
        showsClose: Bool = true,
        reasonOverride: String? = nil,
        supportURL: URL? = nil,
        onboardingPhoto: PhotoPresentation? = nil,
        isGuideReplay: Bool = false,
        worksFirst: Bool = true
    ) {
        self.context = context
        self.photo = photo
        self.photoAsset = photoAsset
        self.offer = offer
        self.isWorking = isWorking
        self.canPurchase = canPurchase
        self.canRestore = canRestore
        self.purchaseRestores = purchaseRestores
        self.message = message
        self.restoreNearMessage = restoreNearMessage
        self.isMember = isMember
        self.memberEndLine = memberEndLine
        self.purchaseTitle = purchaseTitle
        self.canRefresh = canRefresh
        self.onRefresh = onRefresh
        self.canReloadOffer = canReloadOffer
        self.onReloadOffer = onReloadOffer
        self.onManageSubscription = onManageSubscription
        self.onPurchase = onPurchase
        self.onRestore = onRestore
        self.onClose = onClose
        self.showsClose = showsClose
        self.reasonOverride = reasonOverride
        self.supportURL = supportURL
        self.worksFirst = worksFirst
        self.onboardingPhoto = onboardingPhoto
        self.isGuideReplay = isGuideReplay
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                photoHeader
                valueRows
                // At the largest text sizes a pinned bar would cover most of
                // the screen, so the purchase block scrolls with the rows there.
                if !pinsPurchase { purchaseBlock }
                if !isGuideReplay {
                    reassurance
                    footerLinks
                }
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            // Room for the fade above the pinned bar, so the last row reads in
            // full and no card ends under the bar's edge.
            .padding(.bottom, pinsPurchase ? Self.fadeHeight + 20 : 20)
            .frame(maxWidth: .infinity)
        }
        // 11/11: the button, the price and the renewal sentence stay at the
        // bottom, visible on the first screen even on iPhone SE (3.1.2).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinsPurchase { pinnedPurchaseBar }
        }
        .background(Color(uiColor: .systemBackground))
        // The whole screen under the title, so the pinned block's own size
        // never feeds back into this.
        .onGeometryChange(for: Bool.self) { $0.size.height < 640 } action: { isShortScreen = $0 }
        .navigationTitle("ねこのまど Plus")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if showsClose {
                    SheetCloseButton(action: onClose)
                        .disabled(blocksExit)
                        .accessibilityIdentifier("membership-offer-close")
                }
            }
        }
        .accessibilityIdentifier("membership-offer")
        .onChange(of: isWorking) { _, working in if !working { running = nil } }
    }

    private var pinsPurchase: Bool { !dynamicTypeSize.isAccessibilitySize }

    /// Rows fade out over this height just above the pinned bar, so a card
    /// running under it fades instead of being sliced at the edge.
    private static let fadeHeight: CGFloat = 36

    /// The first offer, whether opened from the sample or on a later visit.
    private var showsStaysFreeLine: Bool { context == .onboarding && showsClose && !isMember }

    // The initial price lookup must not hold up free Widget setup. Keep both
    // exits locked during a purchase or a restore, including Apple's sheet.
    private var blocksExit: Bool {
        isWorking && (onboardingPhoto == nil || running != nil)
    }

    private var staysFree: some View {
        VStack(spacing: 0) {
            Button(action: onClose) {
                Text("今は見送る")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(blocksExit)
            .accessibilityHint(NSLocalizedString(Self.staysFreeLine, comment: ""))
            .accessibilityIdentifier("membership-offer-stays-free")
            // 12/25: everyone meets this screen on the first day, so the
            // free way on is said on it. VoiceOver hears it as the hint above.
            Text(NSLocalizedString(Self.staysFreeLine, comment: ""))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(pinsPurchase ? (isShortScreen ? 1 : 2) : nil)
                .minimumScaleFactor(pinsPurchase ? 0.8 : 1)
                .frame(maxWidth: .infinity)
                // On a Home-button iPhone the bar ends 2pt above the screen
                // edge, which suited a 44pt button and crowds a footnote.
                .padding(.bottom, isShortScreen ? 6 : 0)
                .accessibilityHidden(true)
        }
    }

    private var leadsWithBook: Bool {
        switch context {
        case let .monthlySummary(month): return month != nil || !SeasonalMovieRelease.isAvailable
        case .onboarding, .settings: return worksFirst
        default: return false
        }
    }

    // On the first offer or directly after a sample, one concrete benefit
    // replaces the generic title and the duplicate highlighted feature card.
    private var storyHeading: String? {
        guard !isMember, !purchaseRestores else { return nil }
        switch context {
        case .monthlySummary where leadsWithBook:
            return canPurchase && offer?.trialPeriod != nil
                ? NSLocalizedString("無料体験で、最後のページまで", comment: "") : NSLocalizedString("この一冊を、最後まで読む", comment: "")
        case .onboarding:
            return worksFirst ? NSLocalizedString("ひと月の写真を、一冊の本に", comment: "") : NSLocalizedString("家族のホーム画面に、今日の一枚を", comment: "")
        default: return nil
        }
    }

    /// Lead with the action the person came here to try. The product
    /// price and eligibility still come only from the displayed offer.
    private var featuredBenefit: String {
        switch context {
        case .monthlySummary:
            return leadsWithBook ? NSLocalizedString("ページをめくって、あの日の続きを。", comment: "") : NSLocalizedString("季節ごとの思い出を、もう一度。", comment: "")
        case .createFamily, .continueFamily:
            return NSLocalizedString("「ごはん、もうあげた？」を、ひと目で。", comment: "")
        case .preservation:
            return NSLocalizedString("機種を変えても、お世話の記録を手元に。", comment: "")
        case .createWindow, .continueWindow:
            return NSLocalizedString("招待した家族は、無料で参加できます。", comment: "")
        case .onboarding, .settings:
            return worksFirst ? NSLocalizedString("撮りためた写真が、月ごとに一冊の本に。", comment: "") : NSLocalizedString("家族のホーム画面に、今日の一枚を。", comment: "")
        }
    }

    private var valueRows: some View {
        let lead = Self.values(worksFirst: worksFirst, context: context).first?.0
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Self.values(worksFirst: worksFirst, context: context), id: \.0) { value in
                if value.0 == lead && storyHeading == nil {
                    HStack(spacing: 12) {
                        if value.1 == "rectangle.stack" {
                            ZStack {
                                Image("album-year-linen").resizable().scaledToFit()
                                    .rotationEffect(.degrees(-9)).offset(x: -6, y: -2)
                                Image("album-month-linen").resizable().scaledToFit()
                                    .rotationEffect(.degrees(6)).offset(x: 5, y: 2)
                            }
                            .frame(width: 37, height: 48).padding(.horizontal, 6)
                            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                            .accessibilityHidden(true)
                        } else {
                            Image(systemName: value.1).font(.title2).foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(featuredBenefit).font(.system(.body, design: .serif)).fontWeight(.medium)
                            Text(NSLocalizedString(value.0, comment: "")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                } else {
                    Label {
                        Text(NSLocalizedString(value.0, comment: "")).font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: value.1)
                            .foregroundStyle(.tint)
                            .frame(width: featureIconWidth)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("membership-offer-values")
    }

    /// The trial or member line, the button, the price and the renewal sentence.
    private var purchaseBlock: some View {
        VStack(spacing: isShortScreen ? 4 : 8) {
            if isGuideReplay {
                Text("初回案内の見本です。ここでは申し込めません。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding-read-only")
                if !isMember, let quote = offer {
                    if let trial = quote.trialText { Text(trial).font(.headline) }
                    Text(quote.billingLine).font(.subheadline)
                    Text(quote.renewalText).font(.subheadline).foregroundStyle(.primary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                offerDetails
                actions
            }
            if showsStaysFreeLine { staysFree }
        }
    }

    private var pinnedPurchaseBar: some View {
        purchaseBlock
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.top, isShortScreen ? 6 : 12)
            .padding(.bottom, isShortScreen ? 2 : 8)
            .frame(maxWidth: .infinity)
            // 11/11: in dark mode the bar and the page were the same grey and
            // the hairline could not be seen, so a card looked cut in half.
            // The page's own colour, with the rows fading out just above it.
            .background(Color(uiColor: .systemBackground))
            .overlay(alignment: .top) {
                LinearGradient(colors: [Color(uiColor: .systemBackground).opacity(0),
                                        Color(uiColor: .systemBackground)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fadeHeight)
                    .offset(y: -Self.fadeHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("membership-offer-purchase-bar")
    }

    private var photoHeader: some View {
        VStack(spacing: 12) {
            // 11/10: the photo fills a fixed box as an overlay. Sized by
            // itself, a scaledToFill photo wider than the screen made the
            // whole stack wider, so the rows, the button and the box below
            // ran past both edges (TestFlight 354).
            if let onboardingPhoto, let date = onboardingPhoto.creationDate {
                OnboardingAlbumSample(photo: onboardingPhoto, date: date)
            } else if let photo {
                Self.photoBox {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                }
            } else if let photoAsset {
                Self.photoBox {
                    PhotoAssetImageView(localIdentifier: photoAsset.localIdentifier,
                                        catBoundingBox: photoAsset.catBoundingBox,
                                        targetPixelSize: CGSize(width: 1_200, height: 600),
                                        targetAspectRatio: 2.5)
                }
            } else if leadsWithBook {
                // No photo has been selected. Show the same illustration as
                // the first shelf, never a sample photo of someone else's cat.
                Image("album-first-volume")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                // No photo of the person's cat: のわ, in a box like the photo's
                // (11/12: a stock line drawing of a cat stood here).
                Self.nowaBox
            }

            if context != .createWindow, let reason = reasonOverride ?? context.reason {
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("membership-offer-reason")
            }

            Group {
                if context == .createWindow {
                    windowOfferText(PlusOfferContext.windowHeading, breaks: [[3], [1, 3]])
                } else if let storyHeading {
                    Text(storyHeading)
                        .font(.system(.title3, design: .serif, weight: .semibold))
                } else {
                    Text(NSLocalizedString(Self.heading, comment: ""))
                }
            }
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("membership-offer-heading")
            if context == .createWindow {
                windowOfferText(PlusOfferContext.windowSubtitle, breaks: [[]])
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("membership-offer-reason")
            }
        }
    }

    /// Try the longer lines at their full Dynamic Type size. At narrow widths
    /// each phrase gets its own line, including the entire final verb.
    private func windowOfferText(_ phrases: [String], breaks: [[Int]]) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(breaks.indices, id: \.self) { choice in
                Text(verbatim: phrases.enumerated().map { index, phrase in
                    (breaks[choice].contains(index) ? "\n" : "") + phrase
                }.joined())
                .fixedSize()
            }
            VStack(spacing: 0) {
                ForEach(phrases, id: \.self) { phrase in
                    Text(verbatim: phrase).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phrases.joined())
        .accessibilityAddTraits(.isStaticText)
    }

    /// The header box: its size comes from the margins, never from the photo.
    private static func photoBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 164)
            .overlay { content() }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel("あなたの猫の写真")
            .accessibilityIdentifier("membership-offer-photo")
    }

    /// のわ looking in from the bottom of a warm window, the photo's size.
    /// Decorative; the cream keeps the black cat visible in dark mode.
    private static var nowaBox: some View {
        NekoPalette.cream
            .frame(maxWidth: .infinity)
            .frame(height: 164)
            .overlay(alignment: .bottom) {
                Image("Nowa-peek")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: 124)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityHidden(true)
    }

    private var offerDetails: some View {
        VStack(spacing: 6) {
            if isMember {
                // 11/9: cancelled but still usable is one line, its end date.
                Label(memberEndLine ?? PlusRenewalPresentation.renewingOfferTitle, systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .accessibilityIdentifier("membership-offer-active")
                if memberEndLine == nil {
                    Text("新しく申し込む必要はありません。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let offer {
                // The trial is the button's own words and the price is said
                // once, right under it (11/10).
                // 11/25: not on the App Store's purchase review capture, which
                // shows the sheet as a release build does.
                if offer.isPreview, !CommandLine.arguments.contains("--seasonal-movie-hidden"),
                   !CommandLine.arguments.contains("--english-review-capture") {
                    Text("操作の確認用です。請求されません")
                        .font(.footnote.weight(.semibold))
                        .accessibilityIdentifier("membership-offer-preview-notice")
                }
            } else if !isWorking, let reloadAction {
                // While loading, the button shows the spinner; with no product
                // after loading, the one message line says so (11/10) and
                // this reads it again (11/12, review 8: App Review often
                // meets a store that has not answered yet).
                // A button, not small blue words (11/12: the grey disabled
                // button below looked like the only thing to do).
                Button("もう一度読み込む", action: reloadAction)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("membership-offer-reload")
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// refresh() is a no-op unless the model can refresh, and reloadOffer()
    /// unless no price was found; only then is a reload button honest.
    private var reloadAction: (() -> Void)? {
        if canRefresh, let onRefresh { return onRefresh }
        if canReloadOffer, let onReloadOffer { return onReloadOffer }
        return nil
    }

    private var actions: some View {
        VStack(spacing: 8) {
            // 11/7: a member sees 「Plusを利用中です」 as words above, not as a
            // big blue button that cannot be pressed.
            if !isMember {
                Button {
                    // 11/24: no new purchase can start here: the one button is 「購入を復元」.
                    running = NSLocalizedString("購入", comment: "")
                    if purchaseRestores { onRestore() } else { onPurchase() }
                } label: {
                    HStack(spacing: 8) {
                        if isWorking && running != "購入を復元" { ProgressView().tint(.white) }
                        Text(purchaseTitle ?? offer?.purchaseTitle
                             ?? (isWorking ? NSLocalizedString("料金を確認中…", comment: "") : MembershipOfferPresentation.startTitle))
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .nekoPrimaryButton()
                .disabled(isWorking || (!purchaseRestores && (!canPurchase || offer == nil)))
                .accessibilityIdentifier("membership-offer-purchase")
            }

            // The billed amount stays as prominent as the trial: it is the
            // headline directly under the button, never a footnote.
            // Nothing is bought while the button restores, so no price under it.
            if !isMember, !purchaseRestores, let offer {
                Text(offer.billingLine)
                    .font(.headline)
                    .fontWeight(.bold)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("membership-offer-price")
                Text(offer.renewalText)
                    .font(.subheadline).foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("membership-offer-renewal")
            }

            if let message, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("membership-offer-message")
                    .announcesWhenShown(message)
            }

            // 11/15: right under the line that asks for it, in the pinned
            // bar, never also among the links (one place).
            // 11/24: not while the main button itself is 「購入を復元」.
            if restoreNearMessage && !purchaseRestores {
                restoreButton
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
            }

            // 11/20: a paying person whose purchase cannot be matched here is
            // never left with only 「購入を復元」 again: the Settings route.
            if let supportURL, !isMember {
                Link("お問い合わせ", destination: supportURL)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("membership-offer-support")
            }

            // No separate re-check: 「購入を復元」 does both (11/5).
            // 11/24: not while the one button is 「購入を復元」 (one state, one button).
            if let onManageSubscription, isMember || (canRefresh && !purchaseRestores) {
                Button("サブスクリプションを管理", action: onManageSubscription)
                    .frame(minHeight: 44)
                    .disabled(isWorking)
                    .accessibilityIdentifier("membership-offer-manage")
            }
        }
    }

    private var reassurance: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.reassurances, id: \.self) { line in
                Label(NSLocalizedString(line, comment: ""), systemImage: "checkmark")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("membership-offer-reassurance")
    }

    /// One row when it fits, else two rows of two (11/12: four rows on
    /// iPhone SE). One link per row only at the accessibility text sizes.
    private var footerLinks: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { footerLinkContent }
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) { footerLinkContent }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                          spacing: 0) { footerLinkContent }
            }
        }
        .font(.footnote)
    }

    @ViewBuilder private var footerLinkContent: some View {
        if !restoreNearMessage && !purchaseRestores { restoreButton }
        if let cancellationHelpURL = Self.cancellationHelpURL {
            Link("解約のしかた", destination: cancellationHelpURL)
                .frame(minHeight: 44)
                .accessibilityIdentifier("membership-offer-cancel-help")
        }
        if let termsURL = AppPublicLinksConfiguration.termsOfUseURL {
            Link("利用規約", destination: termsURL)
                .frame(minHeight: 44)
                .accessibilityIdentifier("membership-offer-terms")
        }
        if let privacyURL = Self.privacyURL {
            Link("プライバシーポリシー", destination: privacyURL)
                .frame(minHeight: 44)
                .accessibilityIdentifier("membership-offer-privacy")
        }
    }

    /// The screen's one 「購入を復元」: among the links, or under the line
    /// that asks for it (`restoreNearMessage`), never both.
    private var restoreButton: some View {
        Button {
            running = "購入を復元"
            onRestore()
        } label: {
            WorkingLabel(title: NSLocalizedString("購入を復元", comment: ""), workingTitle: NSLocalizedString("確認しています…", comment: ""), working: running == "購入を復元" && isWorking)
        }
            .frame(minHeight: 44)
            .disabled(isWorking || !canRestore)
            .accessibilityIdentifier("membership-offer-restore")
    }
}

/// 11/12 (review 1): bought where nothing was waiting (Settings, the first
/// offer). One line and the one next step, inside the same sheet.
struct PlusStartedView: View {
    let nextTitle: String?
    let onNext: () -> Void
    let onClose: () -> Void
    /// 11/26: the free trial's last day, as StoreKit tells it (none: no line).
    @ObservedObject private var purchases = PlusPurchaseStore.productionShared

    static let line = "Plusが始まりました。"

    private var trialEndLine: String? {
        guard let end = purchases.renewal?.trialEndsAt, end > .now else { return nil }
        return String(format: NSLocalizedString("%@まで無料です。", comment: ""), PlusRenewalPresentation.monthDay(end, calendar: .nekoGregorian))
    }

    var body: some View {
        VStack(spacing: 24) {
            Text(NSLocalizedString(Self.line, comment: ""))
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("membership-offer-started")
                // The purchase screen was replaced in place: say so once.
                .onAppear { AccessibilityNotification.Announcement(Self.line).post() }
            if let trialEndLine {
                Text(trialEndLine)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("membership-offer-started-trial-end")
            }
            Button(action: onNext) {
                Text(nextTitle ?? NSLocalizedString("閉じる", comment: ""))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .nekoPrimaryButton()
            .accessibilityIdentifier("membership-offer-next-step")
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("ねこのまど Plus")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SheetCloseButton(action: onClose)
                    .accessibilityIdentifier("membership-offer-close")
            }
        }
    }
}
