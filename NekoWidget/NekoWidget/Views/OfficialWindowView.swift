import ImageIO
import CryptoKit
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

private extension OfficialCatPhoto {
    func displayCaption(in windowID: String) -> String? {
        guard let caption else { return nil }
        let text = NSLocalizedString(caption, comment: "Curated Nowa caption")
        return NekoDisplayLocale.usesEnglish && text == caption && caption.range(of: "[ぁ-んァ-ヶ一-龯]", options: .regularExpression) != nil ? nil : text
    }

    func displayCredit(in windowID: String) -> String {
        guard windowID == "black-cats" else { return credit }
        let label = NSLocalizedString("ねこのまど（AI で作った画像）", comment: "")
        if ["", "ねこのまど", "ねこのまど（AI で作った画像）", label].contains(credit) { return label }
        return credit + " · " + label
    }
}

/// Keep identity above the changing photo. Setup uses the same shelf footprint
/// without pretending that an unfinished connection already contains photos.
@MainActor
struct WindowPhotoCard<Photo: View>: View {
    enum Kind: Equatable { case shared, official, setup }
    @ScaledMetric(relativeTo: .subheadline) private var identityHeight = 38
    let title: String
    let kind: Kind
    let photo: Photo

    init(title: String, kind: Kind, @ViewBuilder photo: () -> Photo) {
        self.title = title
        self.kind = kind
        self.photo = photo()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(kind == .shared ? "ToolCat-snug" : "ToolCat-peek")
                    .resizable().scaledToFit()
                    .frame(width: 23, height: 23)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: identityHeight, alignment: .leading)
            Color(.secondarySystemGroupedBackground)
                .aspectRatio(4.0 / 4.65, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        photo.frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if kind != .setup {
                        Group {
                            if kind == .shared {
                                Image(systemName: "lock").font(.caption)
                            } else {
                                Text("公式").font(.caption2)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .padding(10)
                        .accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

@MainActor
struct PublicWindowPresentationSource: Identifiable {
    let store: OfficialWindowStore
    let refresh: () async throws -> Void
    let preview: () async throws -> OfficialWindowPreview
    var id: String { store.windowID }

    init(store: OfficialWindowStore,
         refresh: (() async throws -> Void)? = nil,
         preview: (() async throws -> OfficialWindowPreview)? = nil) {
        self.store = store
        self.refresh = refresh ?? { try await OfficialWindowClient.shared.refresh(store: store, maximumImages: 6) }
        self.preview = preview ?? { try await OfficialWindowClient.shared.preview(store: store) }
    }
}

/// Presentation only: delivery validation and photo retention stay in the store.
struct OfficialWindowStatusPresentation {
    enum Kind: Equatable {
        case preparing, stopped, checking, paused, verificationExpired, photosExpired
        case failed, noPublication, imageUnavailable, notChecked
    }
    let kind: Kind

    init(isConfigured: Bool, stopped: Bool = false, checking: Bool = false,
         failed: Bool = false, requiresVerification: Bool = false,
         catalog: OfficialWindowCatalog?, at now: Date) {
        if !isConfigured { kind = .preparing }
        else if stopped { kind = .stopped }
        else if checking && catalog == nil { kind = .checking }
        // snapshot() removes a catalog that fails today's validation, but
        // preserves checkedAt. Keep that need to recheck distinct from a first
        // failed fetch without making the rejected catalog displayable again.
        else if catalog == nil && requiresVerification { kind = .verificationExpired }
        else if catalog?.enabled == false { kind = .paused }
        else if let catalog, catalog.validUntil <= now { kind = .verificationExpired }
        else if let catalog, !catalog.photos.isEmpty,
                catalog.photos.allSatisfy({ $0.expiresAt <= now }) { kind = .photosExpired }
        else if failed { kind = .failed }
        else if let catalog {
            kind = catalog.availablePhotos(at: now).isEmpty ? .noPublication : .imageUnavailable
        } else { kind = .notChecked }
    }

    var title: String {
        switch kind {
        case .preparing: NSLocalizedString("公式のまどを準備しています", comment: "")
        case .stopped: NSLocalizedString("受け取りをやめました", comment: "")
        case .checking: NSLocalizedString("写真を読み込んでいます…", comment: "")
        case .paused: NSLocalizedString("いまは写真が届きません", comment: "")
        case .verificationExpired: NSLocalizedString("写真を読み込み直してください", comment: "")
        case .photosExpired: NSLocalizedString("写真の公開が終わりました", comment: "")
        case .failed: NSLocalizedString("写真を読み込めませんでした", comment: "")
        case .noPublication: NSLocalizedString("いまは見られる写真がありません", comment: "")
        case .imageUnavailable: NSLocalizedString("写真を表示できません", comment: "")
        case .notChecked: NSLocalizedString("どんな写真が届くか見られます", comment: "")
        }
    }

    var detail: String {
        switch kind {
        case .preparing: NSLocalizedString("写真の準備ができたら、このまどに届きます。", comment: "")
        case .stopped: NSLocalizedString("あとでまた受け取れます。", comment: "")
        case .checking: NSLocalizedString("少しお待ちください。", comment: "")
        case .paused: NSLocalizedString("また届くようになったら、ここで見られます。", comment: "")
        case .verificationExpired: NSLocalizedString("「もう一度確認」を押してください。", comment: "")
        case .photosExpired: NSLocalizedString("少し待ってから、もう一度お試しください。", comment: "")
        case .failed, .imageUnavailable: NSLocalizedString("少し待ってから、もう一度お試しください。", comment: "")
        case .noPublication: NSLocalizedString("新しい写真が出たら、このまどに届きます。", comment: "")
        case .notChecked: NSLocalizedString("受け取るかどうかは、見てから決められます。", comment: "")
        }
    }

    var showsDiscovery: Bool {
        [.paused, .verificationExpired, .photosExpired].contains(kind)
    }

    /// 11/22 (1122n): the app's one sentence for no connection (as the まど).
    static let offlineMessage = NSLocalizedString("接続できません。電波のあるところで、もう一度お試しください。", comment: "")

    /// Only a request that never reached the feed; a bad answer keeps its own words.
    static func isOffline(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                .cannotFindHost, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }
}

@MainActor
struct PublicWindowDiscoveryView: View {
    let sources: [PublicWindowPresentationSource]
    @Environment(\.scenePhase) private var scenePhase
    @State private var states: [String: OfficialWindowState]

    init(sources: [PublicWindowPresentationSource]) {
        self.sources = sources
        _states = State(initialValue: Dictionary(uniqueKeysWithValues:
            sources.map { ($0.id, $0.store.snapshot()) }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(sources) { source in
                    OfficialWindowEntryCard(state: states[source.id], store: source.store, refreshFeed: source.refresh,
                        presentation: Version1.isOn ? .row : .discovery,
                        previewFeed: source.preview, relatedWindows: sources)
                }
            }
            .padding(20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("公式のまど")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("window-discovery")
        .onReceive(NotificationCenter.default.publisher(for: .officialWindowPresentationDidChange)) { _ in
            reloadStates()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reloadStates() }
        }
    }

    private func reloadStates() {
        states = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.store.snapshot()) })
    }
}

@MainActor
struct OfficialWindowEntryCard: View {
    enum Presentation: Equatable { case list, discovery, row, wide }
    let state: OfficialWindowState
    let store: OfficialWindowStore
    let refreshFeed: () async throws -> Void
    let presentation: Presentation
    let previewFeed: () async throws -> OfficialWindowPreview
    let relatedWindows: [PublicWindowPresentationSource]
    let refreshFailed: Bool
    /// The row keeps its receive button separate from the navigation link.
    let rowAccessory: AnyView?
    /// 11/7: the same 「新着」 mark as a family window card.
    let showsNewMark: Bool
    /// 1/2: on the maker's own card, how many receive it, under the name
    /// where a family window says how many are in it. Its ＋ sits over the
    /// card's corner, so the text keeps clear of it.
    let wideReceivers: Int?
    @StateObject private var preview: OfficialWindowPreviewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The pale cream behind のわ on the cat page.
    private static let rowTileCream = Color(red: 0.96, green: 0.94, blue: 0.90)

    init(state: OfficialWindowState? = nil,
         store: OfficialWindowStore = .shared,
         refreshFeed: (() async throws -> Void)? = nil, presentation: Presentation = .list,
         previewFeed: (() async throws -> OfficialWindowPreview)? = nil,
         relatedWindows: [PublicWindowPresentationSource] = [], refreshFailed: Bool = false,
         rowAccessory: AnyView? = nil, showsNewMark: Bool = false,
         wideReceivers: Int? = nil) {
        let source = PublicWindowPresentationSource(store: store, refresh: refreshFeed, preview: previewFeed)
        self.state = state ?? store.snapshot()
        self.store = store
        self.refreshFeed = source.refresh
        self.refreshFailed = refreshFailed
        self.presentation = presentation
        self.previewFeed = source.preview
        self.relatedWindows = relatedWindows
        self.rowAccessory = rowAccessory
        self.showsNewMark = showsNewMark
        self.wideReceivers = wideReceivers
        _preview = StateObject(wrappedValue: OfficialWindowPreviewModel(windowID: store.windowID))
    }

    private var photoDeadlines: [Date] {
        let catalog = state.isSubscribed ? state.catalog : preview.content?.catalog
        return ([Date.now] + [catalog?.validUntil].compactMap { $0 }
                + (catalog?.photos.flatMap { [$0.publishedAt, $0.expiresAt] } ?? [])
                    .filter { $0 > Date.now }).sorted()
    }

    var body: some View {
        TimelineView(.explicit(photoDeadlines)) { context in
            entry(at: max(context.date, Date.now))
        }
    }

    @ViewBuilder
    private func entry(at now: Date) -> some View {
        if presentation == .row {
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                 : AnyLayout(HStackLayout(spacing: 10))
            layout {
                link(at: now)
                if let rowAccessory {
                    rowAccessory
                        .padding(stacked ? .horizontal : .trailing, 14)
                        .padding(.bottom, stacked ? 12 : 0)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        } else {
            link(at: now)
        }
    }

    private func link(at now: Date) -> some View {
        // The cover and its VoiceOver value use the same photo at this boundary.
        let photo = state.isSubscribed ? state.photos.first : preview.content?.availablePhoto(at: now)
        let status = OfficialWindowStatusPresentation(isConfigured: store.endpoint != nil,
            checking: preview.isLoading, failed: refreshFailed || preview.failed,
            requiresVerification: state.isSubscribed && state.checkedAt != nil,
            catalog: state.isSubscribed ? state.catalog : preview.content?.catalog, at: now)
        return NavigationLink {
            OfficialWindowView(store: store, refreshFeed: refreshFeed,
                               previewFeed: previewFeed, preview: preview, relatedWindows: relatedWindows)
        } label: {
            if presentation == .list {
                WindowPhotoCard(title: store.displayName, kind: .official) { cover(photo: photo, status: status) }
            } else if presentation == .wide {
                // The same card as a shared window (16:10, the name over the photo).
                ZStack(alignment: .bottomLeading) {
                    Color(uiColor: .secondarySystemGroupedBackground)
                        .aspectRatio(16 / 10, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay { cover(photo: photo, status: status) }
                        .clipped()
                        .overlay(alignment: .bottom) {
                            LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                                .frame(height: 96)
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.displayName).font(.title3.bold())
                        // The maker wrote the line themselves: on their own card the
                        // count takes its place, two lines like a family window.
                        if let wideReceivers {
                            Label(String(format: NSLocalizedString("%lld人に公開中", comment: ""), wideReceivers),
                                  systemImage: "globe")
                                .font(.footnote.weight(.semibold))
                                .accessibilityIdentifier("own-public-card-receivers")
                        } else {
                            Text(store.definition.subtitle).font(.footnote)
                        }
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                    .padding(14)
                    .padding(.trailing, wideReceivers == nil ? 0 : PublicWindowOwnCardActions.reserve)
                }
                .overlay(alignment: .topTrailing) {
                    // 11/7: the same mark as GroupWindowCard.
                    if showsNewMark {
                        Text("新着")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.red, in: Capsule())
                            .padding(10)
                            .accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else if presentation == .row {
                // 11/13: a 48pt soft tile, not a hard white square; the row
                // stays as tall as a two-line row (about 72pt).
                HStack(spacing: 12) {
                    cover(photo: photo, status: status)
                        .frame(width: 48, height: 48)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            if colorScheme == .light {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.displayName).font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : nil)
                        Text(store.definition.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    // 11/7: no chevron when the row has its own button; the row still opens the window.
                    if rowAccessory == nil {
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .padding(.trailing, rowAccessory == nil || typeSize.isAccessibilitySize ? 14 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 16))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Color(.tertiarySystemFill).aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay { GeometryReader { geometry in
                            cover(photo: photo, status: status)
                                .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        } }
                    HStack {
                        Text(store.displayName).font(.headline)
                        Spacer()
                        if state.isSubscribed {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                                .accessibilityLabel("受け取り中")
                        }
                    }.padding(12)
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 20))
                // Clipping a fill image does not constrain its hit region.
                // Keep each navigation card inside the frame the person sees.
                .contentShape(RoundedRectangle(cornerRadius: 20))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(store.windowID == OfficialWindowCatalog.sourceID ? "official-window-entry" : "public-window-entry-\(store.windowID)")
        .accessibilityLabel(String(format: NSLocalizedString("%@、写真を受け取るまど、公式", comment: ""), "\(store.displayName)"))
        .accessibilityValue([state.isSubscribed ? NSLocalizedString("受け取り中", comment: "") : NSLocalizedString("まだ受け取っていません", comment: ""),
                             photo?.displayCredit(in: store.windowID) ?? status.title,
                             showsNewMark ? NSLocalizedString("新着あり", comment: "") : nil]
            .compactMap { $0 }.joined(separator: "。"))
        .accessibilityHint(state.isSubscribed ? NSLocalizedString("受け取っている写真を開きます", comment: "") : NSLocalizedString("どんな写真か見られます", comment: ""))
        .task {
            guard presentation != .list, !state.isSubscribed, store.endpoint != nil else { return }
            await preview.load(using: previewFeed)
        }
    }

    /// 12/30: a window this iPhone made and holds the key to.
    private var isMakersOwn: Bool {
        PublicWindowMaking.isOn && PublicWindowRegistry.isMadeByPerson(store.windowID)
            && PublicWindowOwnerStore.isOwner(store.windowID)
    }

    @ViewBuilder
    private func cover(photo: OfficialCatPhoto?, status: OfficialWindowStatusPresentation) -> some View {
        if let photo {
            OfficialPhotoImage(photo: photo, maximumPixelSize: 650, store: store,
                               previewImageData: state.isSubscribed ? nil : preview.content?.imageData,
                               fillsFrame: true)
                .id("\(photo.imageFilename)-\(state.imageRevision?.uuidString ?? "preview")")
                .accessibilityHidden(true)
        } else if preview.isLoading {
            ProgressView().accessibilityLabel("写真を読み込んでいます")
        } else {
            // The 76pt row thumbnail has no room for the status line: the
            // icon alone, and VoiceOver still reads the status.
            let compact = presentation == .row
            VStack(spacing: 12) {
                if refreshFailed || preview.failed {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(compact ? .title2 : .largeTitle).foregroundStyle(.secondary)
                } else if compact {
                    // The mark fills the tile; its own pale ground is tinted to
                    // のわ's cream so the tile stays soft in dark mode.
                    Image("ToolCat-hide").resizable().scaledToFill()
                        .colorMultiply(Self.rowTileCream)
                        .accessibilityHidden(true)
                } else {
                    Image("ToolCat-hide").resizable().scaledToFit()
                        .frame(width: 58, height: 58).accessibilityHidden(true)
                }
                if !compact {
                    Text(isMakersOwn ? NSLocalizedString("あなたが作ったまどです", comment: "") : status.title)
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(compact ? 0 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// 「受け取る」 on an official window row (11/13): a small filled capsule in
/// the accent, the same in light and dark. The pill is about 32pt; the hit
/// area is 44pt tall without growing what is seen.
struct OfficialWindowReceiveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(Color.accentColor, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == OfficialWindowReceiveButtonStyle {
    static var officialWindowReceive: OfficialWindowReceiveButtonStyle { .init() }
}

extension Notification.Name {
    static let officialWindowPresentationDidChange = Notification.Name("officialWindowPresentationDidChange")
}

/// 「ウィジェットの置き方」 for one official window: the same guide as
/// everywhere else, with the window's name in its last line (11/7: it was a
/// second, different guide). Opens right after 「受け取る」 and from the まど list.
struct OfficialWindowWidgetGuide: View {
    let displayName: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WidgetPlacementGuideView(onComplete: { dismiss() }, onSkip: { dismiss() },
                                 closeTitle: NSLocalizedString("閉じる", comment: ""), windowName: displayName)
    }
}

@MainActor
struct OfficialWindowView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @State private var state: OfficialWindowState
    @State private var isRefreshing = false
    @State private var refreshAgain = false
    @State private var message: String?
    @State private var refreshFailed = false
    @State private var feedbackIsTransient = false
    @State private var feedbackRevision = UUID()
    @State private var selectedPhoto: OfficialCatPhoto?
    @State private var showsWidgetGuide = false
    @State private var showsAbout = false
    @State private var isReporting = false
    @State private var reportMessage: String?
    @State private var confirmsStop = false
    @State private var stoppedHere = false
    @State private var confirmsClose = false
    @State private var isClosing = false
    @State private var closeFailure: String?
    @State private var offersWidgetSetup = false
    @State private var arrivalNoticeOn = false
    @State private var arrivalNoticeBlocked = false
    @State private var countedOpen = false
    @State private var showsOverview = false
    @State private var hasCheckedFeed = false
    @State private var displayDate = Date()
    @StateObject private var preview: OfficialWindowPreviewModel
    let initialPhotoID: String?
    let store: OfficialWindowStore
    let refreshFeed: () async throws -> Void
    let previewFeed: () async throws -> OfficialWindowPreview
    let relatedWindows: [PublicWindowPresentationSource]

    init(initialPhotoID: String? = nil, store: OfficialWindowStore = .shared,
          refreshFeed: (() async throws -> Void)? = nil,
          previewFeed: (() async throws -> OfficialWindowPreview)? = nil,
          preview: OfficialWindowPreviewModel? = nil,
          relatedWindows: [PublicWindowPresentationSource] = []) {
        let source = PublicWindowPresentationSource(store: store, refresh: refreshFeed, preview: previewFeed)
        self.initialPhotoID = initialPhotoID
        self.store = store
        self.refreshFeed = source.refresh
        self.previewFeed = source.preview
        self.relatedWindows = relatedWindows
        _preview = StateObject(wrappedValue: preview ?? OfficialWindowPreviewModel(windowID: store.windowID))
        // The Widget already cached this photo. Resolve it before the first
        // frame, rather than opening the overview and then another sheet.
        let state = store.snapshot()
        _state = State(initialValue: state)
        // 12/31: a window reported from this iPhone opens with no photo of it,
        // until the person chooses to receive it again.
        _stoppedHere = State(initialValue: !state.isSubscribed && PublicWindowAttendance.isReported(store.windowID))
    }

    private var isPreviewing: Bool { !state.isSubscribed && !stoppedHere && (initialPhotoID == nil || showsOverview) }
    private var isChecking: Bool { isRefreshing || (isPreviewing && preview.isLoading) }
    private var hasRefreshFailure: Bool { refreshFailed || (isPreviewing && preview.failed) }
    private var feedbackText: String? {
        message ?? (isPreviewing && preview.failed ? NSLocalizedString("写真を読み込めませんでした。もう一度お試しください。", comment: "") : nil)
    }
    private var currentCatalog: OfficialWindowCatalog? { state.isSubscribed ? state.catalog : preview.content?.catalog }
    private var nextPhotoDeadline: Date? {
        guard let catalog = currentCatalog, catalog.enabled, catalog.validUntil > displayDate else { return nil }
        return ([catalog.validUntil] + catalog.photos.flatMap { [$0.publishedAt, $0.expiresAt] })
            .filter { $0 > displayDate }.min()
    }
    private var photos: [OfficialCatPhoto] {
        if store.windowID == "black-cats", Version1.isOn {
            return currentCatalog?.widgetPhotos(at: displayDate) ?? []
        }
        if state.isSubscribed { return state.catalog?.availablePhotos(at: displayDate) ?? [] }
        if isPreviewing, let photo = preview.content?.availablePhoto(at: displayDate) { return [photo] }
        return []
    }
    private func previewData(for photo: OfficialCatPhoto) -> Data? {
        guard isPreviewing, preview.content?.availablePhoto() == photo else { return nil }
        return preview.content?.imageData
    }

    var body: some View {
        Group {
            if let initialPhotoID, !showsOverview {
                if let photo = photos.first(where: { $0.id == initialPhotoID }) {
                    OfficialPhotoDetailView(photo: photo, store: store,
                                            imageRevision: state.imageRevision,
                                            isRefreshing: isChecking,
                                            previewImageData: previewData(for: photo),
                                            showsCloseButton: false,
                                            relatedWindows: relatedWindows,
                                            onRetry: { Task { await refresh(interactive: true) } })
                } else {
                    unavailableLinkedPhoto
                }
            } else {
                overview
            }
        }
        .onAppear {
            guard store.windowID == "black-cats", !countedOpen else { return }
            countedOpen = true
            UsageCounter.shared.count(.nowaOpened)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refresh()
        }
        .task {
            // 12/28: this window's notices led here, so they are taken away.
            arrivalNoticeOn = OfficialWindowArrivalNotice.preference(store.windowID) == true
            if state.isSubscribed { OfficialWindowArrivalNotice.windowOpened(store.windowID) }
            if arrivalNoticeOn { arrivalNoticeBlocked = await OfficialWindowArrivalNotice.isBlocked() }
        }
        .task(id: nextPhotoDeadline) {
            await observePhotoAvailability()
        }
        .fullScreenCover(item: $selectedPhoto) { photo in
            NavigationStack {
                OfficialPhotoDetailView(photo: photo, store: store,
                                        imageRevision: state.imageRevision, isRefreshing: isChecking,
                                        previewImageData: previewData(for: photo),
                                        relatedWindows: relatedWindows,
                                        onRetry: { Task { await refresh(interactive: true) } })
            }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .task(id: nextPhotoDeadline) {
                // A full-screen viewer owns its own display lease: its
                // presenting overview may disappear and cancel its task.
                await observePhotoAvailability()
            }
        }
        .sheet(isPresented: $showsWidgetGuide) {
            OfficialWindowWidgetGuide(displayName: store.displayName)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
        }
        .sheet(isPresented: $showsAbout) { about.environment(\.dynamicTypeSize, dynamicTypeSize) }
        .alert(String(format: NSLocalizedString("「%@」の受け取りをやめますか？", comment: ""), "\(store.displayName)"),
               isPresented: $confirmsStop) {
            Button("受け取りをやめる", role: .destructive) { changeSubscription(false) }
                .accessibilityIdentifier("official-window-stop-confirm")
            Button("受け取りを続ける", role: .cancel) {}
                .accessibilityIdentifier("official-window-stop-cancel")
        } message: {
            Text("このまどの写真が届かなくなり、ウィジェットにも出なくなります。")
        }
        .task(id: feedbackRevision) {
            // 11/14: read as it shows; a passing line goes in six seconds.
            if let message { AccessibilityNotification.Announcement(message).post() }
            guard feedbackIsTransient else { return }
            let revision = feedbackRevision
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard revision == feedbackRevision else { return }
            message = nil
            feedbackIsTransient = false
        }
        .onChange(of: state.subscriptionID) { _, _ in
            NotificationCenter.default.post(name: .officialWindowPresentationDidChange, object: nil)
        }
        .onChange(of: state.imageRevision) { _, _ in
            NotificationCenter.default.post(name: .officialWindowPresentationDidChange, object: nil)
        }
        .onChange(of: state.catalog?.generatedAt) { _, _ in
            NotificationCenter.default.post(name: .officialWindowPresentationDidChange, object: nil)
        }
    }

    private var unavailableLinkedPhoto: some View {
        VStack(spacing: 20) {
            if state.isSubscribed && !hasCheckedFeed {
                ProgressView("写真を読み込んでいます…")
            } else {
                ContentUnavailableView("この写真は表示できません", systemImage: "photo",
                                       description: Text(message ?? String(format: NSLocalizedString("「%@」で、いま届いている写真を見られます。", comment: ""), "\(store.displayName)")))
                Button(String(format: NSLocalizedString("%@を見る", comment: ""), "\(store.displayName)")) {
                    showsOverview = true
                    Task { await refresh() }
                }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("official-window-show-overview")
            }
        }
        .padding(20)
        .navigationTitle("写真")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let latest = photos.first {
                    photoButton(latest, latest: true)
                } else if !isMakersOwn {
                    // 12/30: the person who made the window is not waiting for
                    // photos to arrive; the maker's panel below says where it stands.
                    introduction
                }

                if !photos.isEmpty, let message = feedbackText {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message)
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("official-window-feedback")
                        if hasRefreshFailure {
                            Button("もう一度確認") { Task { await refresh(interactive: true) } }
                                .frame(minHeight: 44)
                                .disabled(isChecking)
                                .accessibilityIdentifier("official-window-refresh-retry")
                        }
                    }
                }

                // 12/28 (お店・団体のまど): the one part a のわのまど does not have.
                if let host = store.definition.host { hostRow(host) }

                // 12/29 (みんなに公開するまど): for the iPhone that made this window.
                if PublicWindowMaking.isOn, PublicWindowRegistry.isMadeByPerson(store.windowID) {
                    PublicWindowMakerPanel(windowID: store.windowID, photos: state.photos) {
                        Task { await refresh(interactive: true) }
                    }
                    if let closeFailure {
                        Text(closeFailure).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("public-window-close-failure")
                    }
                }

                if state.isSubscribed {
                    // 12/28: a photo is noticed without a Widget too. Right
                    // after 「受け取る」 the offer below asks with a button;
                    // from then on this switch is where it is changed.
                    if !offersWidgetSetup || arrivalNoticeOn { arrivalNoticeRow }
                    widgetSetupOffer

                    if photos.count > 1 {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("最近の写真").font(.headline)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top),
                                                     count: dynamicTypeSize >= .xxxLarge ? 1 : 2),
                                      alignment: .leading, spacing: 18) {
                                ForEach(photos.dropFirst().prefix(5)) { photo in
                                    photoButton(photo, latest: false)
                                }
                            }
                            .accessibilityIdentifier("official-window-recent-photos")
                        }
                    }
                } else if store.endpoint != nil {
                    Button {
                        changeSubscription(true)
                    } label: {
                        Text("このまどの写真を受け取る").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("official-window-subscribe")
                }

            }
            .padding(20)
        }
        .accessibilityIdentifier("public-window-overview-\(store.windowID)")
        .navigationTitle(store.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .toolbarBackground(Color(.systemGroupedBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // 11/8: one way to check again (pull to refresh), plus 「もう一度確認」
        // only when something went wrong; no ↻ button in the bar.
        .refreshable { await refresh(interactive: true) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if let url = store.definition.shareURL {
                        ShareLink(item: url) { Label("このまどを共有", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("official-window-share")
                    }
                    Button("このまどについて") { showsAbout = true }
                        .accessibilityIdentifier("official-window-about")
                    if state.isSubscribed, !isMakersOwn {
                        Button("受け取りをやめる", role: .destructive) { confirmsStop = true }
                            .accessibilityIdentifier("official-window-stop")
                    }
                    // 12/31 (5.1.1(v)): what a person made here, they can close here.
                    if isMakersOwn {
                        Button("このまどを閉じる", role: .destructive) { confirmsClose = true }
                            .disabled(isClosing)
                            .accessibilityIdentifier("public-window-close")
                    }
                } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel("その他")
                .accessibilityIdentifier("official-window-manage")
            }
        }
        // It cannot be undone, so it is asked once.
        .alert("このまどを閉じますか？", isPresented: $confirmsClose) {
            Button("このまどを閉じる", role: .destructive) { closeOwnWindow() }
                .accessibilityIdentifier("public-window-close-confirm")
            Button("キャンセル", role: .cancel) {}
                .accessibilityIdentifier("public-window-close-cancel")
        } message: {
            Text("受け取っている人には届かなくなります。")
        }
    }

    private var about: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(store.displayName).font(.title2.weight(.semibold))
                    // 11/8: one short line. のわのまど is one cat, so the
                    // generic 「運営が選んだ猫」 line does not apply to it.
                    Text(store.windowID == "black-cats"
                         ? NSLocalizedString("のわは、ねこのまどの黒猫です。毎日、現地の0時に新しい1枚に変わります。", comment: "")
                         : store.definition.subtitle)
                    // 12/29: a window a person made says so, and can be reported.
                    if PublicWindowRegistry.isMadeByPerson(store.windowID) { madeByPersonNote }
                }
                .padding(24)
            }
            .navigationTitle("このまどについて")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button { showsAbout = false } label: { Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("閉じる")
            } }
        }
    }

    private var widgetSetupOffer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if offersWidgetSetup {
                Label("受け取りを始めました", systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .accessibilityIdentifier("official-window-subscription-confirmation")
                // 12/28: the notice first: it needs no Home Screen change.
                if !arrivalNoticeOn {
                    Button {
                        setArrivalNotice(true)
                    } label: {
                        Label("新しい写真を通知で知らせる", systemImage: "bell")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("official-window-arrival-notice-start")
                }
                Button {
                    offersWidgetSetup = false
                    showsWidgetGuide = true
                } label: {
                    Label("ウィジェットの置き方", systemImage: "plus.rectangle.on.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("official-window-widget-guide")
                Button("あとで") { offersWidgetSetup = false }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("official-window-widget-later")
            }
            // No link here otherwise (11/7): the guide is in 設定 → ホーム画面.
        }
    }

    private var arrivalNoticeRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { arrivalNoticeOn }, set: { setArrivalNotice($0) })) {
                Label("新しい写真を通知で知らせる", systemImage: "bell")
            }
            .accessibilityIdentifier("official-window-arrival-notice")
            if arrivalNoticeOn {
                Text(arrivalNoticeBlocked
                     ? NSLocalizedString("iPhoneの設定で通知を許可すると届きます。", comment: "")
                     : NSLocalizedString("朝8時から夜9時のあいだに、1日1回まで届きます。", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("official-window-arrival-notice-detail")
            }
        }
    }

    /// Whose cats these are, and the page where a person can meet them.
    private func hostRow(_ host: PublicWindowHost) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name).font(.headline)
                    if let place = host.place {
                        Text(place).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: "mappin.and.ellipse")
            }
            .padding(16)
            .accessibilityElement(children: .combine)
            Divider().padding(.leading, 16)
            Link(destination: host.link) {
                HStack {
                    Text(host.linkTitle)
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("official-window-host-link")
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("official-window-host")
    }

    /// The switch is the one place this window asks for notifications.
    private func setArrivalNotice(_ on: Bool) {
        arrivalNoticeOn = on
        OfficialWindowArrivalNotice.setPreference(on, windowID: store.windowID)
        let window = self.store
        Task { @MainActor in
            if on { arrivalNoticeBlocked = !(await OfficialWindowArrivalNotice.askIfNeeded()) }
            await OfficialWindowArrivalNotice.sync(window)
        }
    }

    /// 12/30: a window this iPhone made and holds the key to.
    private var isMakersOwn: Bool {
        PublicWindowMaking.isOn && PublicWindowRegistry.isMadeByPerson(store.windowID)
            && PublicWindowOwnerStore.isOwner(store.windowID)
    }

    private var introduction: some View {
        let status = OfficialWindowStatusPresentation(isConfigured: store.endpoint != nil,
            stopped: stoppedHere, checking: isChecking, failed: hasRefreshFailure,
            requiresVerification: state.isSubscribed && state.checkedAt != nil,
            catalog: currentCatalog, at: displayDate)
        return VStack(alignment: .leading, spacing: 12) {
            Label(status.title, systemImage: "photo.on.rectangle")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("official-window-state-title")
            Text(status.detail).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let message = feedbackText {
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("official-window-feedback")
            }
            if isChecking { ProgressView() }
            if store.endpoint != nil, !stoppedHere {
                Button("もう一度確認") { Task { await refresh(interactive: true) } }
                    .frame(minHeight: 44)
                    .disabled(isChecking)
                    .accessibilityIdentifier("official-window-refresh-retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func photoButton(_ photo: OfficialCatPhoto, latest: Bool) -> some View {
        Button { selectedPhoto = photo } label: {
            VStack(alignment: .leading, spacing: 10) {
                OfficialPhotoImage(photo: photo, maximumPixelSize: latest ? 1100 : 650,
                                   store: store, isRefreshing: isChecking,
                                   previewImageData: previewData(for: photo), fillsFrame: !latest)
                    .id("\(photo.imageFilename)-\(state.imageRevision?.uuidString ?? "")")
                    .aspectRatio(latest ? CGFloat(photo.width) / CGFloat(photo.height) : 1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                Text(photo.displayCatName).font(.headline)
                if latest, let caption = photo.displayCaption(in: store.windowID) {
                    Text(caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("official-window-photo-\(photo.id)")
        .accessibilityLabel(String(format: NSLocalizedString("%@の写真。掲載日、%@", comment: ""), "\(photo.displayCatName)", "\(photo.publishedAt.formatted(date: .abbreviated, time: .omitted))"))
        .accessibilityValue(String(format: NSLocalizedString("提供元、%@。%@", comment: ""), "\(photo.displayCredit(in: store.windowID))", "\(photo.displayCaption(in: store.windowID) ?? "")"))
        .accessibilityHint("写真を拡大します")
    }

    private func changeSubscription(_ subscribed: Bool) {
        do {
            try store.setSubscribed(subscribed)
            state = store.snapshot()
            displayDate = Date()
            setFeedback(nil)
            selectedPhoto = nil
            stoppedHere = !subscribed
            preview.clear()
            // This acknowledges the saved setting, not a successful image fetch.
            offersWidgetSetup = subscribed && state.isSubscribed
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
            // 12/31: receiving it again is the person's own choice to see it.
            if subscribed { PublicWindowAttendance.setReported(store.windowID, false) }
            if !subscribed {
                // 12/28: no notice for a window that is no longer received.
                let window = self.store
                Task { await OfficialWindowArrivalNotice.sync(window) }
                Task { await PublicWindowAttendance.leave(window.windowID) }
            } else if PublicWindowRegistry.isMadeByPerson(store.windowID) {
                // 12/29: a window a person made takes a set number of people.
                // Only a plain 「いっぱい」 undoes what was just started.
                Task { await settlePublicWindowJoin() }
            }
            if subscribed {
                UsageCounter.shared.count(.officialWindowStarted)  // Usage (11/7)
                if isRefreshing { refreshAgain = true }
                else { Task { await refresh() } }
            }
        } catch {
            state = store.snapshot()
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
            if !subscribed, !state.isSubscribed {
                selectedPhoto = nil
                offersWidgetSetup = false
                stoppedHere = true
                preview.clear()
                setFeedback(NSLocalizedString("受け取りをやめました。", comment: ""))
            } else {
                setFeedback(NSLocalizedString("うまく切り替えられませんでした。もう一度お試しください。", comment: ""))
            }
        }
    }

    /// 12/31: the maker closes their own window. Once the service has closed
    /// it and the key is gone, it leaves this iPhone the way 「受け取りをやめる」
    /// does (list, Widget, notices), and the list offers making a window again.
    private func closeOwnWindow() {
        guard !isClosing else { return }
        isClosing = true
        closeFailure = nil
        let windowID = store.windowID
        Task {
            do {
                try await PublicWindowMakerClient.close(windowID)
            } catch {
                closeFailure = PublicWindowMakerError.text(error)
                isClosing = false
                return
            }
            changeSubscription(false)
            isClosing = false
            NotificationCenter.default.post(name: .officialWindowPresentationDidChange, object: nil)
            dismiss()
        }
    }

    /// 12/29 (みんなに公開するまど): whose photos these are, and the one place
    /// to tell us about a window that should not be here.
    @ViewBuilder private var madeByPersonNote: some View {
        Text("このまどは、ねこのまどを使っている人が作りました。写真は、作った人が出しています。")
            .font(.subheadline).foregroundStyle(.secondary)
        Menu {
            ForEach(PublicWindowAttendance.reasons, id: \.self) { reason in
                Button(PublicWindowAttendance.label(reason)) { reportPublicWindow(reason) }
            }
        } label: {
            Label("このまどを通報", systemImage: "exclamationmark.bubble")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(isReporting)
        .accessibilityIdentifier("public-window-report")
        if let reportMessage {
            Text(reportMessage).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("public-window-report-result")
        }
    }

    private func settlePublicWindowJoin() async {
        guard await PublicWindowAttendance.join(store.windowID) == .full, state.isSubscribed else { return }
        try? store.setSubscribed(false)
        state = store.snapshot()
        guard !state.isSubscribed else { return }
        selectedPhoto = nil
        offersWidgetSetup = false
        preview.clear()
        WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
        setFeedback(NSLocalizedString("このまどは、受け取れる人数がいっぱいです。", comment: ""))
    }

    private func reportPublicWindow(_ reason: String) {
        reportMessage = nil
        isReporting = true
        let windowID = store.windowID
        Task {
            let sent = await PublicWindowAttendance.report(windowID, reason: reason)
            isReporting = false
            reportMessage = sent ? NSLocalizedString("通報を受け付けました。運営が確認します。", comment: "")
                : NSLocalizedString("送れませんでした。時間をおいて、もう一度お試しください。", comment: "")
            if sent { hideReportedWindow() }
        }
    }

    /// 12/31 (1.2): once a window is reported, its photos are gone from the
    /// reporter's screen at once, as a reported photo is in a family window.
    /// This iPhone stops receiving it (the kept photos are removed, and the
    /// Widget and the list no longer show it); a window only being looked at
    /// stops showing its preview. The maker's own window stays as it is.
    private func hideReportedWindow() {
        guard !isMakersOwn else { return }
        PublicWindowAttendance.setReported(store.windowID, true)
        if state.isSubscribed {
            changeSubscription(false)
        } else {
            selectedPhoto = nil
            stoppedHere = true
            preview.clear()
        }
    }

    private func setFeedback(_ text: String?, failed: Bool = false, transient: Bool = false) {
        message = text
        refreshFailed = failed
        feedbackIsTransient = transient
        feedbackRevision = UUID()
    }

    private func refresh(interactive: Bool = false) async {
        guard !isRefreshing else { return }
        state = store.snapshot()
        displayDate = Date()
        guard store.endpoint != nil, state.isSubscribed || isPreviewing else {
            // 11/20: nothing to load (no feed in this build): the linked
            // photo's spinner ends in 「この写真は表示できません」.
            hasCheckedFeed = true
            return
        }
        let previousPhotos = photos
        isRefreshing = true
        defer {
            isRefreshing = false
            hasCheckedFeed = true
            if refreshAgain {
                refreshAgain = false
                Task { await refresh() }
            }
        }
        if isPreviewing {
            let expired = preview.content.map {
                $0.catalog.validUntil <= Date() || ($0.photo != nil && $0.availablePhoto() == nil)
            } ?? false
            await preview.load(force: interactive || expired, using: previewFeed)
            displayDate = Date()
            guard isPreviewing else { return }
            dismissUnavailablePhoto()
            if preview.failed {
                setFeedback(NSLocalizedString("写真を読み込めませんでした。もう一度お試しください。", comment: ""), failed: true)
            } else if interactive {
                setFeedback(hasSamePublishedPhotos(as: previousPhotos) ? NSLocalizedString("新しい写真はありませんでした", comment: "") : NSLocalizedString("写真を更新しました", comment: ""), transient: true)
            }
            return
        }
        let requestedSubscription = state.subscriptionID
        do {
            try await refreshFeed()
            guard store.snapshot().subscriptionID == requestedSubscription else { return }
            state = store.snapshot()
            displayDate = Date()
            setFeedback(interactive ? (hasSamePublishedPhotos(as: previousPhotos) ? NSLocalizedString("新しい写真はありませんでした", comment: "") : NSLocalizedString("写真を更新しました", comment: "")) : nil,
                        transient: interactive)
        } catch is CancellationError {
            return
        } catch {
            if store.snapshot().subscriptionID == requestedSubscription {
                setFeedback(OfficialWindowStatusPresentation.isOffline(error)
                            ? OfficialWindowStatusPresentation.offlineMessage
                            : NSLocalizedString("新しい写真を読み込めませんでした。少し待ってから、もう一度お試しください。", comment: ""), failed: true)
            }
        }
        state = store.snapshot()
        displayDate = Date()
        dismissUnavailablePhoto()
        WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
        // 12/28: the catalog just read lists the next photo: set its notice.
        await OfficialWindowArrivalNotice.sync(store)
    }

    private func observePhotoAvailability() async {
        // Wake at the exact display deadline even offline, and also observe
        // subscription/catalog changes made by another app surface.
        while !Task.isCancelled {
            let delay = min(30, max(0, nextPhotoDeadline?.timeIntervalSinceNow ?? 30))
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            // snapshot() deliberately discards expired catalogs. Capture the
            // cutover before replacing state so a subscribed window refreshes too.
            let dailyEditionEnded = store.windowID == "black-cats" && Version1.isOn
                && currentCatalog.map { $0.validUntil <= Date() } == true
            state = store.snapshot()
            displayDate = Date()
            dismissUnavailablePhoto()
            if dailyEditionEnded, scenePhase == .active {
                // Updating state changes nextPhotoDeadline and cancels this
                // observer task. Let the refresh finish outside that task.
                Task { await refresh() }
            }
        }
    }

    private func hasSamePublishedPhotos(as previous: [OfficialCatPhoto]) -> Bool {
        // A renewed display deadline is not a new photo. Keep every public
        // content field in this UI comparison; the store still checks full values.
        photos.elementsEqual(previous) { current, old in
            current.id == old.id && current.sha256 == old.sha256
                && current.catID == old.catID && current.catName == old.catName
                && current.credit == old.credit && current.caption == old.caption
                && current.photographedOn == old.photographedOn && current.publishedAt == old.publishedAt
                && current.imageFilename == old.imageFilename
                && current.width == old.width && current.height == old.height
        }
    }

    private func dismissUnavailablePhoto() {
        guard let selectedPhoto else { return }
        guard let current = photos.first(where: {
            $0.id == selectedPhoto.id && $0.sha256 == selectedPhoto.sha256
        }) else {
            self.selectedPhoto = nil
            return
        }
        // Only an available photo with the same verified image can renew this
        // selection. Withdrawal, expiry and an image replacement still dismiss it.
        if current != selectedPhoto {
            self.selectedPhoto = current
        }
    }
}

private struct OfficialPhotoDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsInformation = false
    let photo: OfficialCatPhoto
    let store: OfficialWindowStore
    let imageRevision: UUID?
    var isRefreshing = false
    var previewImageData: Data? = nil
    var showsCloseButton = true
    var relatedWindows: [PublicWindowPresentationSource] = []
    var onRetry: (() -> Void)? = nil

    private var catWindow: PublicWindowPresentationSource? {
        guard let definition = OfficialWindowConfiguration.definition(forCatID: photo.catID),
              definition.id != store.windowID else { return nil }
        if let source = relatedWindows.first(where: { $0.id == definition.id }) {
            return source.store.definition.catID == photo.catID && source.store.endpoint != nil ? source : nil
        }
        guard definition.endpoint != nil else { return nil }
        return PublicWindowPresentationSource(store: .forWindow(definition))
    }

    var body: some View {
        PhotoDetailLayout {
            OfficialPhotoImage(photo: photo, maximumPixelSize: 2048, store: store,
                               isRefreshing: isRefreshing, previewImageData: previewImageData,
                               allowsZoom: true, onRetry: onRetry)
                .id("\(photo.imageFilename)-\(imageRevision?.uuidString ?? "")")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            photoActions
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("official-photo-detail-\(store.windowID)")
        .background(.black)
        .preferredColorScheme(.dark)
        .navigationTitle(photo.displayCatName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsInformation = true } label: {
                    Image(systemName: "info.circle").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("写真の情報")
                .accessibilityIdentifier("official-photo-information")
            }
            if showsCloseButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44) }
                        .accessibilityLabel("閉じる")
                        .accessibilityIdentifier("official-photo-close-\(store.windowID)")
                }
            }
        }
        .sheet(isPresented: $showsInformation) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let caption = photo.displayCaption(in: store.windowID) { Text(verbatim: caption).font(.body) }
                        Text(String(format: NSLocalizedString("提供元：%@", comment: ""), "\(photo.displayCredit(in: store.windowID))"))
                        if let date = photo.photographedOn { Text(String(format: NSLocalizedString("撮影日：%@", comment: ""), "\(DayText.japanese(date))")) }
                        Text(String(format: NSLocalizedString("掲載日：%@", comment: ""), "\(photo.publishedAt.formatted(date: .abbreviated, time: .omitted))"))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    .textSelection(.enabled)
                }
                .accessibilityIdentifier("official-photo-information-content")
                .navigationTitle("写真の情報").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button { showsInformation = false } label: {
                        Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("閉じる")
                    .accessibilityIdentifier("official-photo-information-close")
                } }
            }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .preferredColorScheme(.dark)
        }
    }

    private var photoActions: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                photoSummary.fixedSize(horizontal: false, vertical: true)
                ScrollView { photoSummary }
            }
            if let source = catWindow {
                NavigationLink {
                    OfficialWindowView(store: source.store, refreshFeed: source.refresh,
                                       previewFeed: source.preview, relatedWindows: relatedWindows)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "pawprint").accessibilityHidden(true)
                        Text("この猫のまど").font(.subheadline)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(String(format: NSLocalizedString("%@を見る", comment: ""), "\(source.store.displayName)"))
                .accessibilityHint("この猫の写真を見て、受け取るか選べます")
                .accessibilityIdentifier("official-photo-cat-window")
            }
        }
    }

    private var photoSummary: some View {
        Button { showsInformation = true } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if let caption = photo.displayCaption(in: store.windowID) {
                        Text(verbatim: caption).font(.subheadline).lineLimit(2)
                    }
                    // Keep the display credit next to the photo. Full caption
                    // and dates remain in its information.
                    Text(verbatim: photo.displayCredit(in: store.windowID)).font(.caption).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
            }
            .foregroundStyle(.secondary).multilineTextAlignment(.leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityHint("ひとことの全文と写真の情報を開きます")
        .accessibilityIdentifier("official-photo-summary")
    }
}

private struct OfficialPhotoImage: View {
    let photo: OfficialCatPhoto
    let maximumPixelSize: Int
    let store: OfficialWindowStore
    var isRefreshing = false
    var previewImageData: Data? = nil
    var allowsZoom = false
    var fillsFrame = false
    var onRetry: (() -> Void)? = nil
    @State private var image: UIImage?
    @State private var loadedImageFilename: String?
    @State private var loadFailed = false

    private var isLoading: Bool { image == nil && (!loadFailed || isRefreshing) }

    var body: some View {
        ZStack {
            Color(.secondarySystemGroupedBackground)
            if let image {
                ZStack {
                    if allowsZoom {
                        MomentZoomablePhoto(image: image)
                    } else if fillsFrame {
                        GeometryReader { geometry in
                            Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        }
                    } else {
                        Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(format: NSLocalizedString("%@の写真", comment: ""), "\(photo.displayCatName)"))
                .accessibilityIdentifier("official-window-image-loaded")
            } else if isLoading {
                ProgressView().padding().accessibilityLabel("写真を読み込んでいます")
                    .accessibilityIdentifier("official-window-image-loading")
            } else {
                VStack(spacing: 12) {
                    Label("写真を読み込めませんでした", systemImage: "photo")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("official-window-image-unavailable")
                    if let onRetry {
                        Button(action: onRetry) {
                            Text("もう一度読み込む")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("写真をもう一度読み込む")
                        .accessibilityIdentifier("official-photo-retry")
                    }
                }.padding()
            }
        }
        .task(id: "\(photo.imageFilename)-\(isRefreshing)") {
            // A feed check must not replace an already displayed UIImage and
            // reset its zoom. A new cache revision recreates this view instead.
            guard image == nil || loadedImageFilename != photo.imageFilename else { return }
            image = nil
            loadFailed = false
            let source: CGImageSource?
            if let previewImageData {
                source = CGImageSourceCreateWithData(previewImageData as CFData, nil)
            } else if let url = store.imageURL(for: photo) {
                source = CGImageSourceCreateWithURL(url as CFURL, nil)
            } else {
                source = nil
            }
            guard let source,
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else {
                image = nil
                loadFailed = true
                return
            }
            image = UIImage(cgImage: cgImage)
            loadedImageFilename = photo.imageFilename
        }
    }
}

/// 12/29 (みんなに公開するまど): the service counts how many iPhones receive
/// a window a person made, and takes reports about it. It is told with a
/// random word made on this iPhone for that one window, so nothing ties one
/// window's receivers to another window, to an account, or to a person.
enum PublicWindowAttendance {
    enum Outcome { case joined, full, later }

    private static let tokensKey = "publicWindow.tokens.v1"
    private static let joinedKey = "publicWindow.joined.v1"
    private static let leavingKey = "publicWindow.leaving.v1"

    /// The words the service knows for why a window is reported.
    static let reasons = ["not-cat", "inappropriate", "privacy", "other"]

    static func label(_ reason: String) -> String {
        switch reason {
        case "not-cat": return NSLocalizedString("猫の写真ではない", comment: "")
        case "inappropriate": return NSLocalizedString("不適切な内容", comment: "")
        case "privacy": return NSLocalizedString("人や個人の情報が写っている", comment: "")
        default: return NSLocalizedString("そのほか", comment: "")
        }
    }

    static func token(for windowID: String, defaults: UserDefaults = .standard) -> String {
        var tokens = defaults.dictionary(forKey: tokensKey) as? [String: String] ?? [:]
        if let saved = tokens[windowID], saved.utf8.count == 43 { return saved }
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        tokens[windowID] = token
        defaults.set(tokens, forKey: tokensKey)
        return token
    }

    private static func list(_ key: String, _ defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    private static func mark(_ key: String, _ windowID: String, _ on: Bool, _ defaults: UserDefaults) {
        let others = list(key, defaults).filter { $0 != windowID }
        defaults.set(on ? others + [windowID] : others, forKey: key)
    }

    /// Count this iPhone among the window's receivers. `full` is the one answer
    /// that means the window cannot be received now; anything else is tried
    /// again the next time the app comes to the front.
    static func join(_ windowID: String, defaults: UserDefaults = .standard,
                     owned: Set<String> = PublicWindowOwnership.ownedIDs()) async -> Outcome {
        guard PublicWindowRegistry.isMadeByPerson(windowID) else { return .joined }
        // 12/30: the maker's own iPhone is not one of the people who receive it.
        guard !owned.contains(windowID) else { return .joined }
        mark(leavingKey, windowID, false, defaults)
        if list(joinedKey, defaults).contains(windowID) { return .joined }
        let status = try? await OfficialWindowClient.shared.send(
            "POST", windowID: windowID, action: "receivers", body: ["token": token(for: windowID, defaults: defaults)])
        switch status ?? 0 {
        case 200, 201:
            mark(joinedKey, windowID, true, defaults)
            return .joined
        case 409:
            return .full
        default:
            return .later
        }
    }

    static func leave(_ windowID: String, defaults: UserDefaults = .standard) async {
        guard PublicWindowRegistry.isMadeByPerson(windowID) else { return }
        mark(joinedKey, windowID, false, defaults)
        mark(leavingKey, windowID, true, defaults)
        let status = try? await OfficialWindowClient.shared.send(
            "DELETE", windowID: windowID, action: "receivers", body: ["token": token(for: windowID, defaults: defaults)])
        // 404: the window itself is gone, so nobody is counted for it.
        if status == 200 || status == 404 { mark(leavingKey, windowID, false, defaults) }
    }

    /// The app came to the front: finish what could not be sent earlier.
    static func settle(defaults: UserDefaults = .standard) async {
        let owned = PublicWindowOwnership.ownedIDs()
        // 12/30: a maker's iPhone counted before this build takes itself out.
        for windowID in ownJoined(owned: owned, defaults: defaults) { mark(leavingKey, windowID, true, defaults) }
        for windowID in list(leavingKey, defaults) { await leave(windowID, defaults: defaults) }
        for window in PublicWindowRegistry.all() where !list(joinedKey, defaults).contains(window.id) {
            _ = await join(window.id, defaults: defaults, owned: owned)
        }
    }

    /// The maker's own windows this iPhone is still marked as receiving.
    static func ownJoined(owned: Set<String>, defaults: UserDefaults = .standard) -> [String] {
        list(joinedKey, defaults).filter { owned.contains($0) }
    }

    private static let reportedKey = "publicWindow.reported.v1"

    /// 12/31: windows reported from this iPhone. Their photos are not shown
    /// here again unless the person chooses to receive the window.
    static func isReported(_ windowID: String, defaults: UserDefaults = .standard) -> Bool {
        list(reportedKey, defaults).contains(windowID)
    }

    static func setReported(_ windowID: String, _ on: Bool, defaults: UserDefaults = .standard) {
        guard PublicWindowRegistry.isMadeByPerson(windowID), isReported(windowID, defaults: defaults) != on else { return }
        mark(reportedKey, windowID, on, defaults)
    }

    /// The service may still count this iPhone: joined, or a leave not yet sent.
    static func isCounted(_ windowID: String, defaults: UserDefaults = .standard) -> Bool {
        list(joinedKey, defaults).contains(windowID) || list(leavingKey, defaults).contains(windowID)
    }

    static func report(_ windowID: String, reason: String, defaults: UserDefaults = .standard) async -> Bool {
        guard PublicWindowRegistry.isMadeByPerson(windowID), reasons.contains(reason) else { return false }
        let status = try? await OfficialWindowClient.shared.send(
            "POST", windowID: windowID, action: "reports",
            body: ["reason": reason, "token": token(for: windowID, defaults: defaults)])
        return status == 202
    }
}

/// 12/29 (みんなに公開するまど): a link to a window somebody made, which this
/// iPhone does not receive yet. Its name and line are read once, then the
/// same screen as every other window is shown. Nothing is kept unless the
/// person chooses to receive it.
struct PublicWindowLinkView: View {
    let route: OfficialWindowRoute
    @State private var definition: PublicWindowDefinition?
    @State private var failed = false

    var body: some View {
        Group {
            if let definition {
                OfficialWindowView(initialPhotoID: route.photoID, store: .forWindow(definition))
            } else if failed {
                ContentUnavailableView("このまどは開けません", systemImage: "rectangle.slash",
                                       description: Text("時間をおいて、もう一度リンクを開いてください。"))
            } else {
                ProgressView("まどを読み込んでいます")
            }
        }
        .task(id: route.id) {
            guard definition == nil else { return }
            do {
                let window = try await OfficialWindowClient.shared.card(windowID: route.windowID)
                definition = PublicWindowRegistry.definition(window, baseFeedURL: OfficialWindowConfiguration.feedURL)
            } catch is CancellationError {
            } catch {
                failed = true
            }
        }
    }
}

#if DEBUG
extension PublicWindowDefinition {
    /// のわのまど for offline fixtures. The endpoint only marks the window as
    /// configured: `.invalid` never resolves, and fixtures replace the network.
    static let blackCatsFixture = PublicWindowDefinition(
        id: "black-cats", displayName: "のわのまど", subtitle: "1日1枚、きょうののわ",
        endpoint: URL(string: "https://official.invalid/windows/black-cats/catalog.json"), hasPage: true)

    /// 12/28 (お店・団体のまど): a made-up shop for the review captures. No
    /// real shop, and `.invalid` never resolves.
    static let shopSampleFixture = PublicWindowDefinition(
        id: "shop-sample", displayName: "見本ねこカフェのまど", subtitle: "1日1枚、お店の猫",
        endpoint: URL(string: "https://official.invalid/windows/shop-sample/catalog.json"),
        host: PublicWindowHost(kind: .shop, name: "見本ねこカフェ", place: "東京都 見本町", link: "https://shop.invalid/"),
        hasPage: true)

    /// The same sample as a rescue group with no shop: only the link's words differ.
    static let shelterSampleFixture = PublicWindowDefinition(
        id: "shelter-sample", displayName: "見本ねこの会のまど", subtitle: "1日1枚、家族を待つ猫",
        endpoint: URL(string: "https://official.invalid/windows/shelter-sample/catalog.json"),
        host: PublicWindowHost(kind: .shelter, name: "見本ねこの会", place: "東京都 見本町", link: "https://shelter.invalid/"),
        hasPage: true)
}

/// Offline fixture uses the shipping store and screens, with only the public
/// network boundary replaced. No Photos permission, real account or feed.
@MainActor
final class OfficialWindowFixtureModel: ObservableObject {
    let store: OfficialWindowStore
    private var attempts = 0
    // Offline state inputs for the shipping list/detail UI regression.
    private let statusFixture = ProcessInfo.processInfo.environment["NEKO_OFFICIAL_WINDOW_STATUS_FIXTURE"]
    private let fixtureDate = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 2)
    let linkedPhotoID: String?
    @Published var linkedRefreshStarted = false
    @Published var finishLinkedRefresh = false
    @Published var linkedRefreshFailed = false

    init(definition: PublicWindowDefinition? = nil, initiallySubscribed: Bool? = nil) {
        let unavailable = CommandLine.arguments.contains("--official-window-unconfigured")
        store = OfficialWindowStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("official-fixture-" + UUID().uuidString),
            definition: definition ?? (CommandLine.arguments.contains("--window-list-shop-sample")
                ? (CommandLine.arguments.contains("--window-list-shelter-kind") ? PublicWindowDefinition.shelterSampleFixture
                   : PublicWindowDefinition.shopSampleFixture)
                : CommandLine.arguments.contains("--black-cat-daily") ? PublicWindowDefinition(
                id: "black-cats", displayName: "のわのまど", subtitle: "1日1枚、きょうののわ",
                endpoint: unavailable ? nil : URL(string: "https://official.invalid/windows/black-cats/catalog.json")) : PublicWindowDefinition(
                id: OfficialWindowCatalog.sourceID, displayName: OfficialWindowCatalog.displayName,
                subtitle: "確認用の猫の写真",
                endpoint: unavailable ? nil : URL(string: "https://official.invalid/catalog.json")))
        )
        if CommandLine.arguments.contains("--official-window-linked-photo") {
            linkedPhotoID = CommandLine.arguments.contains("--official-window-missing-photo") ? "removed-photo" : "fixture-photo"
            do {
                try store.setSubscribed(true)
                try seedPhoto(failImage: false)
            } catch {
                assertionFailure("Could not seed the official route fixture")
            }
        } else {
            linkedPhotoID = nil
            if initiallySubscribed ?? CommandLine.arguments.contains("--window-list-subscribed") {
                do {
                    try store.setSubscribed(true)
                    if statusFixture != "failure" { try seedPhoto(failImage: false) }
                } catch {
                    assertionFailure("Could not seed the window list fixture")
                }
            }
        }
    }

    func refresh() async throws {
        if statusFixture == "failure" || statusFixture == "catalog-expiry" {
            throw URLError(.notConnectedToInternet)
        }
        if linkedPhotoID != nil {
            linkedRefreshStarted = true
            // Hold only the network boundary; the test releases it after
            // asserting that the shipping screen has already opened the photo.
            while !finishLinkedRefresh {
                try await Task.sleep(for: .milliseconds(100))
            }
            linkedRefreshFailed = true
            throw URLError(.notConnectedToInternet)
        }
        attempts += 1
        try seedPhoto(failImage: attempts == 1 && !CommandLine.arguments.contains("--window-list-cat-window")
                      && !CommandLine.arguments.contains("--window-list-shop-sample"))
    }

    private func seedPhoto(failImage: Bool) throws {
        let request = store.snapshot()
        guard request.isSubscribed else { return }
        if statusFixture == "paused" || statusFixture == "empty" {
            let catalog = OfficialWindowCatalog(schemaVersion: 1, channelID: store.windowID,
                enabled: statusFixture != "paused", generatedAt: fixtureDate,
                validUntil: fixtureDate.addingTimeInterval(86400), photos: [])
            try store.accept(catalog, for: request)
            return
        }
        let count = CommandLine.arguments.contains("--official-window-recent-photos") ? 3 : 1
        let items = try (0..<count).map { try fixturePhoto(index: $0) }
        let editionOffset = CommandLine.arguments.contains("--official-window-renew-expiry") ? Double(attempts) : 0
        let catalog = OfficialWindowCatalog(schemaVersion: 1, channelID: store.windowID, enabled: true,
                                           generatedAt: fixtureDate.addingTimeInterval(editionOffset),
                                           validUntil: fixtureDate.addingTimeInterval(statusFixture == "catalog-expiry" ? 14 : 86400 + editionOffset * 60),
                                           photos: items.map(\.photo))
        try store.accept(catalog, for: request)
        if failImage { throw URLError(.networkConnectionLost) }
        for item in items { try store.saveImage(item.data, photo: item.photo, for: request) }
    }

    func preview() async throws -> OfficialWindowPreview {
        let item = try fixturePhoto(index: 0)
        let catalog = OfficialWindowCatalog(schemaVersion: 1, channelID: store.windowID, enabled: true,
                                           generatedAt: fixtureDate, validUntil: fixtureDate.addingTimeInterval(86400), photos: [item.photo])
        return OfficialWindowPreview(catalog: catalog, photo: item.photo, imageData: item.data)
    }

    private func fixturePhoto(index: Int) throws -> (photo: OfficialCatPhoto, data: Data) {
        let isCatWindowFlow = CommandLine.arguments.contains("--window-list-cat-window")
        let original = MomentExperiencePhotoFixture.image(index: index + (isCatWindowFlow || store.windowID == OfficialWindowCatalog.sourceID ? 0 : 1))
        // Match the reported shelf: a portrait official photo beside a private
        // photo, with an AI credit that must not change the card's height.
        let isMixedShelf = CommandLine.arguments.contains("--window-list-mixed")
        let image: UIImage
        if isMixedShelf {
            let size = CGSize(width: 900, height: 1200)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                let scale = max(size.width / original.size.width, size.height / original.size.height)
                let drawnSize = CGSize(width: original.size.width * scale, height: original.size.height * scale)
                original.draw(in: CGRect(x: (size.width - drawnSize.width) / 2, y: (size.height - drawnSize.height) / 2,
                                         width: drawnSize.width, height: drawnSize.height))
            }
        } else {
            image = original
        }
        guard let data = image.jpegData(compressionQuality: 0.88), let cgImage = image.cgImage else {
            throw OfficialWindowError.invalidImage
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let renewal = CommandLine.arguments.contains("--official-window-renew-expiry") ? Double(max(0, attempts - 1)) * 60 : 0
        let photo = OfficialCatPhoto(
            id: index == 0 ? "fixture-photo" : "fixture-photo-\(index)",
            catID: store.definition.catID ?? (isCatWindowFlow ? "generated-tabby-nap" : "fixture-cat"),
            catName: store.windowID == "black-cats" ? "のわ" : (isCatWindowFlow ? "キジ白" : (store.windowID == OfficialWindowCatalog.sourceID ? "確認用の猫" : "おひるねの猫")),
            credit: store.windowID == "black-cats" ? "ねこのまど（AI で作った画像）" : (isMixedShelf ? "ねこのまど（AI生成）" : "画面確認用の合成画像"),
            caption: store.windowID == "black-cats" ? nil : "窓辺でひと休み。",
            photographedOn: store.windowID == "black-cats" ? nil : "2026-09-01",
            publishedAt: fixtureDate.addingTimeInterval(-86400 * Double(index)),
            expiresAt: fixtureDate.addingTimeInterval((CommandLine.arguments.contains("--official-window-expiring-photo") ? 30 : 86400) + renewal),
            imageFilename: hash + ".jpg", sha256: hash,
            width: cgImage.width, height: cgImage.height
        )
        return (photo, data)
    }
}

struct OfficialWindowUIFixture: View {
    @StateObject private var model = OfficialWindowFixtureModel()
    @State private var presentsLinkedPhoto = false
    var body: some View {
        if let photoID = model.linkedPhotoID {
            Button("Widgetの写真を開く") { presentsLinkedPhoto = true }
                .accessibilityIdentifier("official-window-fixture-launch")
                .sheet(isPresented: $presentsLinkedPhoto) {
                    NavigationStack {
                        OfficialWindowView(initialPhotoID: photoID, store: model.store,
                                           refreshFeed: { try await model.refresh() },
                                           previewFeed: { try await model.preview() },
                                   relatedWindows: [PublicWindowPresentationSource(store: model.store,
                                       refresh: { try await model.refresh() }, preview: { try await model.preview() })])
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("閉じる") { presentsLinkedPhoto = false }
                                }
                                ToolbarItem(placement: .bottomBar) {
                                    if model.linkedRefreshStarted {
                                        Button(model.linkedRefreshFailed ? "確認用：通信失敗済み" : "確認用：通信を失敗させる") {
                                            model.finishLinkedRefresh = true
                                        }
                                    }
                                }
                            }
                    }
                }
        } else {
            NavigationStack {
                OfficialWindowView(store: model.store, refreshFeed: { try await model.refresh() },
                                   previewFeed: { try await model.preview() },
                                   relatedWindows: [PublicWindowPresentationSource(store: model.store,
                                       refresh: { try await model.refresh() }, preview: { try await model.preview() })])
            }
        }
    }
}
#endif

/// A tapped 「◯◯に、新しい写真が届きました。」 waits here for the root view.
@MainActor
final class OfficialWindowOpenInbox: ObservableObject {
    static let shared = OfficialWindowOpenInbox()
    @Published var pending: OfficialWindowRoute?
}

/// 12/28: 「◯◯に、新しい写真が届きました。」 for an official window the person
/// receives, so its photos are noticed without a Widget too. Off until the
/// person turns it on in that window. Set on this iPhone from the catalog it
/// already reads: no server learns who receives which window.
/// At most one a day, never at night, and after three in a row that did not
/// lead to the window, none until the window is opened again.
enum OfficialWindowArrivalNotice {
    static let userInfoKey = "officialWindowArrival"
    static let restAfterUnopened = 3
    /// The catalog lists today's photo and the next day's.
    private static let slots = 2
    private static let minimumRefreshInterval: TimeInterval = 6 * 60 * 60

    private static func identifiers(_ windowID: String) -> [String] {
        (0..<slots).map { "official-window.arrival." + windowID + ".\($0)" }
    }
    private static func preferenceKey(_ windowID: String) -> String { "officialWindow.arrivalNotice.v1." + windowID }
    private static func pendingKey(_ windowID: String) -> String { "officialWindow.arrivalNotice.pending.v1." + windowID }
    private static func unopenedKey(_ windowID: String) -> String { "officialWindow.arrivalNotice.unopened.v1." + windowID }

    /// nil: the person has not chosen yet (shown as off).
    static func preference(_ windowID: String, defaults: UserDefaults = .standard) -> Bool? {
        defaults.object(forKey: preferenceKey(windowID)) as? Bool
    }

    static func setPreference(_ on: Bool, windowID: String, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: preferenceKey(windowID))
    }

    /// Notices whose time has passed were shown: they count as unopened until
    /// the window is opened. Three in a row rest this window's notices.
    static func rests(windowID: String, now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        var unopened = defaults.array(forKey: unopenedKey(windowID)) as? [Double] ?? []
        let pending = defaults.array(forKey: pendingKey(windowID)) as? [Double] ?? []
        let shown = pending.filter { $0 <= now.timeIntervalSince1970 && !unopened.contains($0) }
        if !shown.isEmpty {
            unopened += shown
            defaults.set(unopened, forKey: unopenedKey(windowID))
        }
        return unopened.count >= restAfterUnopened
    }

    /// The window is on screen: the notices that led here are taken away and
    /// no longer count as unopened.
    static func windowOpened(_ windowID: String, now: Date = Date(), defaults: UserDefaults = .standard) {
        if defaults.object(forKey: unopenedKey(windowID)) != nil {
            defaults.removeObject(forKey: unopenedKey(windowID))
        }
        if let pending = defaults.array(forKey: pendingKey(windowID)) as? [Double] {
            let later = pending.filter { $0 > now.timeIntervalSince1970 }
            if later.count != pending.count { defaults.set(later, forKey: pendingKey(windowID)) }
        }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers(windowID))
    }

    private static func isAllowed(_ center: UNUserNotificationCenter) async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return [UNAuthorizationStatus.authorized, .provisional, .ephemeral].contains(status)
    }

    /// True when the switch is on but iOS will not show the notices.
    static func isBlocked() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// From the window's own switch: ask once, there. True when notices can be shown.
    static func askIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            // The same options as the まど notices, so one answer covers both.
            _ = try? await center.requestAuthorization(options: [.alert, .badge])
        }
        return await isAllowed(center)
    }

    /// iOS takes the file it is given into its own store, so it gets a copy.
    private static func attachment(_ photo: OfficialCatPhoto, store: OfficialWindowStore,
                                   identifier: String) -> UNNotificationAttachment? {
        guard let source = store.imageURL(for: photo) else { return nil }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("official-window-notice", isDirectory: true)
        let copy = directory.appendingPathComponent(identifier + ".jpg")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: source, to: copy)
            return try UNNotificationAttachment(identifier: identifier, url: copy)
        } catch {
            return nil
        }
    }

    /// Sets one window's notices from what its saved catalog lists now, and
    /// takes away those that no longer apply. Safe to call often.
    static func sync(_ store: OfficialWindowStore, now: Date = Date(), defaults: UserDefaults = .standard) async {
        let center = UNUserNotificationCenter.current()
        let windowID = store.windowID
        let ids = identifiers(windowID)
        let state = store.snapshot()
        var wanted: [OfficialWindowArrival] = []
        if state.isSubscribed, preference(windowID, defaults: defaults) == true, let catalog = state.catalog,
           !rests(windowID: windowID, now: now, defaults: defaults) {
            if await isAllowed(center) { wanted = Array(catalog.arrivals(after: now).prefix(slots)) }
        }
        // A request with the same identifier replaces the one set before.
        let unused = Array(ids.dropFirst(wanted.count))
        if !unused.isEmpty { center.removePendingNotificationRequests(withIdentifiers: unused) }
        let times = wanted.map { $0.at.timeIntervalSince1970 }
        if (defaults.array(forKey: pendingKey(windowID)) as? [Double] ?? []) != times {
            defaults.set(times, forKey: pendingKey(windowID))
        }
        let body = String(format: NSLocalizedString("%@に、新しい写真が届きました。", comment: ""), store.displayName)
        for (id, arrival) in zip(ids, wanted) {
            let content = UNMutableNotificationContent()
            content.title = NSLocalizedString("ねこのまど", comment: "")
            content.body = body
            content.userInfo = [userInfoKey: windowID]
            // 12/28: the photo itself, when this iPhone already holds it (the
            // next day's is fetched ahead for the Widget). The notice is then
            // enough to see the cat; without the file it is the words alone.
            if let photo = state.catalog?.photos.first(where: { $0.id == arrival.photoID }),
               let picture = attachment(photo, store: store, identifier: id) {
                content.attachments = [picture]
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .autoupdatingCurrent
            var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: arrival.at)
            parts.calendar = calendar
            parts.timeZone = calendar.timeZone
            try? await center.add(UNNotificationRequest(
                identifier: id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    /// The app came to the front, or iOS gave it time in the background: each
    /// window whose notice is on has its catalog read again (at most every six
    /// hours) and its notices set. Other windows are not read here.
    static func refreshAll(now: Date = Date(), defaults: UserDefaults = .standard) async {
        await PublicWindowAttendance.settle()
        for definition in OfficialWindowConfiguration.definitions {
            let store = OfficialWindowStore.forWindow(definition)
            guard preference(store.windowID, defaults: defaults) == true else { continue }
            let state = store.snapshot()
            guard state.isSubscribed else { continue }
            if now.timeIntervalSince(state.checkedAt ?? .distantPast) >= minimumRefreshInterval {
                try? await OfficialWindowClient.shared.refresh(store: store, maximumImages: 1)
            }
            await sync(store, defaults: defaults)
        }
    }

    /// The window a tapped notice opens; nil for any other notification.
    static func route(_ userInfo: [AnyHashable: Any]) -> OfficialWindowRoute? {
        guard let windowID = userInfo[userInfoKey] as? String, OfficialWindowCatalog.isIdentifier(windowID) else { return nil }
        return OfficialWindowRoute(windowID: windowID)
    }
}
