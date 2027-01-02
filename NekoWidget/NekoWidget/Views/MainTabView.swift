import AppIntents
import StoreKit
import SwiftUI
import UIKit
import WidgetKit
import ImageIO
import Photos

enum PhotoLibrarySection: String, CaseIterable {
    case all, favorites, notes

    var title: String {
        switch self {
        case .all: NSLocalizedString("すべて", comment: "")
        case .favorites: NSLocalizedString("お気に入り", comment: "")
        case .notes: NSLocalizedString("メモ", comment: "")
        }
    }
}

/// Photo entry always starts at All; list positions remain device-local.
@MainActor
final class PhotoLibrarySelectionState: ObservableObject {
    @Published private(set) var selection: PhotoLibrarySection = .all
    private let defaults: UserDefaults
    private let storageKey: String

    init(defaults: UserDefaults = .standard, storageKey: String = "photoLibrary.lastSection.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
        PhotoLibraryReadingPosition.activeSection = selection.rawValue
    }

    var binding: Binding<PhotoLibrarySection> {
        Binding(get: { self.selection }, set: { self.select($0) })
    }

    func select(_ section: PhotoLibrarySection) {
        // 11/7: re-selecting the same page (every 写真 tab tap) publishes
        // nothing, so the tab switch does not redraw the whole tab view.
        if selection != section {
            PhotoLibraryReadingPosition.activeSection = section.rawValue
            selection = section
            defaults.set(section.rawValue, forKey: storageKey)
        }
    }
}

/// Whether this page of the 写真 tab is the one on screen. The pages sit side
/// by side, so only the shown one puts buttons in the bar.
private struct PhotoLibraryPageIsCurrentKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var photoLibraryPageIsCurrent: Bool {
        get { self[PhotoLibraryPageIsCurrentKey.self] }
        set { self[PhotoLibraryPageIsCurrentKey.self] = newValue }
    }
}

/// While the pages move: the tabs follow from the scroll offset (iOS 18), and
/// the chosen section is kept only once the pages rest, so nothing above the
/// pages redraws mid-swipe. iOS 17 has no offset to follow; the line moves
/// when the page changes.
private struct PhotoLibraryPageSettling: ViewModifier {
    let page: PhotoLibrarySection?
    let pager: PhotoLibraryPagerProgress
    let settle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    let width = geometry.containerSize.width + PhotoLibraryPagerProgress.gap
                    return width > 0 ? geometry.contentOffset.x / width : 0
                } action: { _, position in
                    pager.position = position
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .idle { settle() }
                }
        } else {
            content.onChange(of: page) { _, page in
                guard let page else { return }
                withAnimation(reduceMotion ? nil : .snappy) { pager.position = PhotoLibraryPagerProgress.index(of: page) }
                settle()
            }
        }
    }
}

/// Where the 写真 tab's pages are while they move: 0 is すべて, 1 お気に入り,
/// 2 メモ, and 0.4 is part way. Only the tabs above read it, so following the
/// finger redraws three words and a line, never the tab with its photos.
@MainActor
final class PhotoLibraryPagerProgress: ObservableObject {
    /// The gap between pages, so where one ends is plain while it moves.
    nonisolated static let gap: CGFloat = 8

    @Published var position: CGFloat = 0

    nonisolated static func index(of section: PhotoLibrarySection) -> CGFloat {
        CGFloat(PhotoLibrarySection.allCases.firstIndex(of: section) ?? 0)
    }
}

/// Thin underline tabs under the title, the way Photos lists its albums:
/// no box, no fill, the chosen one underlined. With a pager the line moves
/// with the finger, as in Instagram and X, and the nearer title darkens.
struct PhotoLibrarySectionPicker: View {
    @Binding var selection: PhotoLibrarySection
    var isCompact = false
    var pager: PhotoLibraryPagerProgress? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var underline
    @State private var titleFrames: [PhotoLibrarySection: CGRect] = [:]

    private var follows: PhotoLibraryPagerProgress? {
        typeSize.isAccessibilitySize ? nil : pager
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 20))
        VStack(spacing: 0) {
            layout {
                ForEach(PhotoLibrarySection.allCases, id: \.self) { section in
                    Button { selection = section } label: {
                        Group {
                            if let follows {
                                PhotoLibraryPagerTitle(section: section, pager: follows)
                            } else {
                                Text(section.title)
                                    .foregroundStyle(selection == section ? .primary : .secondary)
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if follows == nil, selection == section {
                                Rectangle()
                                    .fill(Color.primary)
                                    .frame(height: 2)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("photos-section-\(section.rawValue)")
                    .accessibilityAddTraits(selection == section ? .isSelected : [])
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("photo-section-titles")) } action: { frame in
                        titleFrames[section] = frame
                    }
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            }
            .coordinateSpace(.named("photo-section-titles"))
            .overlay(alignment: .topLeading) {
                if let follows { PhotoLibraryPagerUnderline(pager: follows, frames: titleFrames) }
            }
            Divider()
        }
        .padding(.horizontal, isCompact ? 0 : 16)
    }
}

private struct PhotoLibraryPagerTitle: View {
    let section: PhotoLibrarySection
    @ObservedObject var pager: PhotoLibraryPagerProgress

    var body: some View {
        let distance = abs(pager.position - PhotoLibraryPagerProgress.index(of: section))
        Text(section.title)
            .foregroundStyle(distance < 0.5 ? .primary : .secondary)
    }
}

/// The line under the titles, between two of them while the pages move.
private struct PhotoLibraryPagerUnderline: View {
    @ObservedObject var pager: PhotoLibraryPagerProgress
    let frames: [PhotoLibrarySection: CGRect]

    var body: some View {
        let all = PhotoLibrarySection.allCases
        let position = min(max(pager.position, 0), CGFloat(all.count - 1))
        let lower = Int(position.rounded(.down)), upper = min(lower + 1, all.count - 1)
        let t = position - CGFloat(lower)
        if let from = frames[all[lower]], let to = frames[all[upper]] {
            Rectangle()
                .fill(Color.primary)
                .frame(width: from.width + (to.width - from.width) * t, height: 2)
                .offset(x: from.minX + (to.minX - from.minX) * t, y: from.maxY - 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

enum PhotosRoute: Hashable {
    case photo(String)
    case collectionPhoto(String)
    case unavailableWidgetPhoto
}

private struct ShowcaseSession: Identifiable {
    let id = UUID()
    let currentPhotoIdentifier: String?
    let scopeID: String
}

enum MemoriesRoute: Hashable {
    case favorites
    case memoryNotes
    case memoryNote(UUID)
    case memoryNotePhoto(UUID)
    case reflectionsArchive
    case highlight(AlbumHighlightPresentation)
    case photo(String)
    case seasonalMovie(SeasonalMoviePeriodID)
    case monthlyWindow(MonthlyWindowPresentation)
    case catAlbums(String)
    case catHighlight(String, AlbumHighlightPresentation)
}

private struct SeasonalMoviePreparationKey: Hashable {
    let canPrepare: Bool
    let quarterStart: Date?
    let photoPresentationVersion: LibraryPresentationVersion
    let videoCatalogDigest: Int
    let sourceAlbumIdentifier: String?
}

/// Remembers the quarter's video digest, so drawing the tabs does not fetch
/// and walk the quarter's videos in Photos every time. It is read again when
/// the quarter, source or photo version changes, when Photos reports a
/// change, and each time preparation becomes possible again (returning to the
/// foreground, a scan ending, access or the source coming back). Used only
/// while drawing MainTabView.
private final class SeasonalMovieVideoCatalogDigestCache {
    struct Input: Equatable {
        let quarter: DateInterval
        let sourceAlbumIdentifier: String?
        let photoPresentationVersion: LibraryPresentationVersion
        let libraryChangeCount: Int
    }

    private var input: Input?
    private var digest = 0

    func digest(for input: Input) -> Int {
        if self.input != input {
            digest = SeasonalMovieVideoCatalog.digest(
                in: input.quarter,
                sourceAlbumIdentifier: input.sourceAlbumIdentifier
            )
            self.input = input
        }
        return digest
    }

    func forget() { input = nil }
}

/// Builds a tool page only when it is shown, so drawing the tools list does
/// not gather each page's photos (the memo photos, the unregistered cats).
/// 11/11: and without the tab bar, so the tool's own bar sits at the bottom.
private struct LazyToolDestination<Content: View>: View {
    private let content: () -> Content
    init(@ViewBuilder _ content: @escaping () -> Content) { self.content = content }
    var body: some View { content().toolChrome() }
}

private struct PhotoThemeCatKey: Hashable {
    let profileIdentifier: String
    let photoPresentationVersion: LibraryPresentationVersion
    let assignments: [String: Set<String>]
}

private struct MonthlyWindowCollectionKey: Hashable {
    let canBuild: Bool
    let currentMonthStart: Date?
    let sourceAlbumIdentifier: String?
    let photoPresentationVersion: LibraryPresentationVersion
}

private struct SeasonalMovieArchiveAccessKey: Hashable {
    let canPresent: Bool
    let sourceAlbumIdentifier: String?
    let sourceResolutionRevision: Int
    let excludedIdentifiers: Set<String>
}

private struct SeasonalMovieArchiveVideoPeriod: Hashable, Sendable {
    let start: Date
    let end: Date
    let identifiers: Set<String>
}

/// A Widget tap with no photo to open asks for the photo tab (E3). Waits here
/// across a cold start until the tabs are on screen.
@MainActor
final class PhotosTabOpenInbox: ObservableObject {
    static let shared = PhotosTabOpenInbox()
    @Published var pending = false
}

private struct SeasonalMovieArchiveValidationKey: Hashable {
    let access: SeasonalMovieArchiveAccessKey
    let isActive: Bool
    let videoPeriods: [SeasonalMovieArchiveVideoPeriod]
}

struct MainTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.requestReview) private var requestReview
    /// Only the first cat photo of a launch may bring the review prompt.
    @MainActor private static var reviewPhotoOpenedThisSession = false
    @Environment(\.photoMemoStore) private var memoStore

    let currentPhoto: PhotoPresentation?
    let likedPhotos: [PhotoPresentation]
    let catPhotos: [PhotoPresentation]
    let libraryPhotos: [PhotoPresentation]
    var photoLibraryAssignments: [String: Set<String>]? = nil
    var photoLibraryProfileNames: [String: String]? = nil
    var receivedPhotoIdentifiers: Set<String> = []
    var savedPhotoIdentifiers: Set<String>? = nil
    var savedPhotoStateReadFailed: Bool = false
    var readablePhotoIdentifiers: Set<String>? = nil
    var photoLibraryLoadSucceeded: Bool? = nil
    let photoPresentationVersion: LibraryPresentationVersion
    let scan: ScanPresentation
    let albumState: AlbumPresentationState
    let settings: SettingsPresentation
    let detectionAccuracySample: DetectionAccuracySamplePresentation
    let highResolutionRecoverySample: DetectionAccuracySamplePresentation
    let excludedCatPhotos: [ExcludedCatPhotoPresentation]
    let photoSourceAlbums: [PhotoSourceAlbumOption]
    let photoSourceStatus: PhotoSourceAlbumStatus
    let catProfilesPresentation: CatProfilesPresentation
    let profileAlbumPhotos: [String: [PhotoPresentation]]
    let catProfilesActions: CatProfilesViewActions
    let hasPhotoAccess: Bool
    let isLimitedAccess: Bool
    var photoAccessGuidance: PhotoAccessGuidance = .undecided
    let isScanning: Bool
    let shouldOfferWidgetPlacementGuide: Bool
    let privateWindowDisplayName: String
    @Binding var deepLinkedPhotoIdentifier: String?
    @Binding var deepLinkedPhotoShownAt: Date?
    @Binding var deepLinkedFamilyWindowIsPresented: Bool
    @Binding var deepLinkedFamilyMomentSourceDigest: String?
    @Binding var pendingFamilyNotificationRoute: MomentNotificationRoute?

    let chooseMorePhotos: () -> Void
    let requestPhotoAccess: () -> Void
    let showWidgetPlacementGuide: () -> Void
    let setMemorySaved: (String, Bool) -> Void
    let exportPhotoBook: ([String]) async throws -> PhotoBookPDFExport
    let exportMemoryPhoto: (String) async throws -> MemoryPhotoJPEGExport
    let albumOpened: (String, String) -> Void
    let updateAlbum: () -> Void
    let rescan: () async -> Void
    let savePhotoSettings: (PhotoRangePresentation, Int) async -> Void
    let saveDetectionSettings: (Double, Double) async -> Void
    let saveLifeReference: (CatLifeReference?) async -> Void
    let excludeFromCatCandidates: ([String]) async -> Void
    let restoreCatCandidates: ([String]) async -> Void
    let selectPhotoSourceAlbum: (String?) async -> Void
    let refreshPhotoSourceAlbums: () async -> Void
    let exportJSON: () async -> URL?
    var startsInPhotos = false
    /// Continues a stopped search (「続きを探す」); nil falls back to `rescan`.
    var resumeScan: (() async -> Void)? = nil
    /// 11/20: a Widget tap on a photo that is no longer shown opens the
    /// photo tab's list.
    var photosTabRequest: Binding<UUID?> = .constant(nil)

    @State private var selectedTab: AppTab = .memories
    @State private var groupShareNavigationGeneration = UUID()
    @Environment(\.membershipAccess) private var membershipAccess
    @ObservedObject private var groupWindowOpenInbox = GroupWindowOpenInbox.shared
    @State private var didApplyInitialTab = false
    /// Written only when a person taps a tab.
    @AppStorage("display.lastEnvironment") private var lastDisplayEnvironment = ""
    @AppStorage("navigation.lastTab.v1") private var lastViewedTab = AppTab.memories.rawValue
    @State private var arrivalDates: [String: [Date]] = [:]
    @State private var arrivalReadFailed = false
    @State private var receivedPhotoSourceLabels: [String: String] = [:]
    @State private var arrivalRefreshSequence = 0

    private var showsMadoTab: Bool {
        SharingAPIConfiguration.current.isReviewVisible || GroupWindowClientProvider.ui != nil
            || Bundle.main.object(forInfoDictionaryKey: "GroupWindowsEnabled") as? String == "YES"
            || OfficialWindowConfiguration.definitions.contains { $0.endpoint != nil }
    }

    /// 11/7: the number of windows with something new (an official window
    /// counts once), the same as the 「新着」 marks in the list.
    private var newMadoPhotoCount: Int {
        let windows: Int = arrivalDates.reduce(0) { count, entry in
            let seen = UserDefaults.standard.double(forKey: "navigation.madoVisited.v1.\(entry.key)")
            return count + (entry.value.contains { $0.timeIntervalSince1970 > seen } ? 1 : 0)
        }
        return windows + groupWindowsWithNewPhotos
    }

    /// 11/22: the windows with something new from people, for the start tab.
    /// のわのまど has a new photo every day, so counting it opened the app in
    /// まど almost every day, before the person's own cats. Its 「新着」 mark
    /// and the tab badge stay.
    private var newPeopleMadoPhotoCount: Int {
        let windows: Int = arrivalDates.reduce(0) { count, entry in
            guard !entry.key.hasPrefix("official:") else { return count }
            let seen = UserDefaults.standard.double(forKey: "navigation.madoVisited.v1.\(entry.key)")
            return count + (entry.value.contains { $0.timeIntervalSince1970 > seen } ? 1 : 0)
        }
        return windows + groupWindowsWithNewPhotos
    }

    /// 11/7 (W1): みんなのまど with photos kept here and not seen on their page yet.
    @State private var groupWindowsWithNewPhotos = 0

    private func refreshGroupWindowNewPhotos() async {
        guard GroupWindowClientProvider.ui != nil else { groupWindowsWithNewPhotos = 0; return }
        GroupWindowSeen.startIfNeeded()
        groupWindowsWithNewPhotos = await GroupWindowSeen.windowsWithNewPhotos().count
    }

    private func refreshReceivedPhotoSources() async {
        let sources = await Task.detached(priority: .utility) { () -> [String: String] in
            (try? SharingLifecycleGate.withExclusive {
                guard let catalog = try PrivateWindowCatalogStore.load() else { return [:] }
                var labels: [String: String] = [:]
                for window in catalog.windows {
                    guard let state = try? MomentSharingStateStore.loadWhileLifecycleLocked(localWindowID: window.localWindowID) else { continue }
                    for record in state.importedMemories {
                        labels[record.photoLocalIdentifier] = String(format: NSLocalizedString("%@から", comment: ""), window.displayName)
                    }
                }
                return labels
            }) ?? [:]
        }.value
        // Group window photos kept with 「自分のお気に入りに追加」: 「ゆかから」.
        var labels = sources
        let store = GroupWindowLocalPhotoStore.shared
        for window in await store.knownWindows() {
            for entry in await store.entries(windowID: window.id) {
                if let identifier = entry.favoriteLocalIdentifier {
                    labels[identifier] = GroupDisplayName.from(entry.senderDisplayName)
                }
            }
        }
        receivedPhotoSourceLabels = labels
    }

    private func rememberMadoVisit() {
        // Only dates in the successfully loaded snapshot are consumed. Photos
        // arriving later remain new. This preference never sends a read ACK.
        guard !arrivalReadFailed else { return }
        for (window, dates) in arrivalDates {
            guard let latest = dates.max() else { continue }
            let key = "navigation.madoVisited.v1.\(window)"
            // Leaving the tab writes only a newer visit (11/10): the same
            // value again is a UserDefaults write on every tab switch.
            guard latest.timeIntervalSince1970 > UserDefaults.standard.double(forKey: key) else { continue }
            UserDefaults.standard.set(latest.timeIntervalSince1970, forKey: key)
        }
    }

    private func refreshMadoArrivals() async {
        guard showsMadoTab else { return }
        await refreshGroupWindowNewPhotos()
        arrivalRefreshSequence &+= 1
        let sequence = arrivalRefreshSequence
        let countsPrivateWindows = GroupWindowClientProvider.ui == nil
        // 12/30: photos the maker posted to their own window are not arrivals.
        let madeHere = PublicWindowOwnership.ownedIDs()
        let result = await Task.detached(priority: .utility) { () -> [String: [Date]]? in
            try? SharingLifecycleGate.withExclusive {
                let catalog = try PrivateWindowCatalogStore.load()
                var dates: [String: [Date]] = [:]
                let now = Date()
                for window in (countsPrivateWindows ? catalog?.windows ?? [] : []) where window.spaceID != nil {
                    let state = try MomentSharingStateStore.loadWhileLifecycleLocked(localWindowID: window.localWindowID)
                    guard state.reportOnlyUntil == nil else { continue }
                    dates[window.localWindowID] = state.inbox.compactMap { item in
                        guard item.state == .available || item.state == .acknowledged,
                              item.localJPEGFileName != nil, item.accessExpiresAt > now,
                              !state.isModerationHidden(item.id) else { return nil }
                        return item.receivedAt
                    }
                }
                for definition in OfficialWindowConfiguration.definitions where definition.endpoint != nil
                    && PublicWindowOwnership.countsArrivals(definition.id, owned: madeHere) {
                    // The existing store validates subscription, channel, cat,
                    // expiry and the build-owned endpoint. No feed is fetched.
                    let state = OfficialWindowStore.forWindow(definition).snapshot()
                    dates["official:" + definition.id] = state.photos.map(\.publishedAt)
                }
                return dates
            }
        }.value
        guard sequence == arrivalRefreshSequence else { return }
        arrivalReadFailed = result == nil
        arrivalDates = result ?? [:]
        guard !didApplyInitialTab else { return }
        didApplyInitialTab = true
        // Explicit routes and the first-run photo destination take precedence.
        if deepLinkedFamilyWindowIsPresented || pendingFamilyNotificationRoute != nil {
            selectedTab = .windows
        } else if widgetOpenedPhotoIdentifier != nil || startsInPhotos {
            selectedTab = .photos
        } else {
            selectedTab = MainTabStartupPolicy.selection(lastTab: lastViewedTab,
                hasNewPhotos: newPeopleMadoPhotoCount > 0, showsMado: showsMadoTab)
        }
    }
    @StateObject private var photoLibrarySelection = PhotoLibrarySelectionState()
    /// A plain box on purpose: the pages moving never redraw this view.
    @State private var photoPager = PhotoLibraryPagerProgress()
    /// The page the pager rests on or is heading to.
    @State private var photoPage: PhotoLibrarySection?
    @State private var photoLibraryProfileIdentifier: String?
    /// A month chosen in the cat row's 「日付」, handed to the すべて grid (11/11).
    @State private var photoLibraryMonthJump: String?
    /// The theme row for the chosen cat, built when the cat or the photos change (11/7).
    @State private var photoThemeCatAlbums: (key: PhotoThemeCatKey, albums: [CuratedAlbumPresentation])?
    @StateObject private var showcaseStore = ShowcasePhotoStore.shared
    /// nil until a set is chosen: the first cat, not すべての猫 (11/8). "" is
    /// すべての猫 chosen on purpose.
    @AppStorage("showcase.lastScopeID.v1") private var storedShowcaseScopeID: String?
    @State private var showcaseSession: ShowcaseSession?
    /// Scopes whose first set is being chosen; the open screen says 「選んでいます…」 (11/8).
    @State private var preparingShowcaseScopes = Set<String>()
    /// Scopes whose first choice failed; the open screen offers 「自分で選ぶ」.
    @State private var failedShowcaseScopes = Set<String>()
    @State private var showcasePreparationError = false
    @State private var showsShowcaseNoPhotos = false
    @State private var photoLibraryRevision = 0
    @State private var photosPath = NavigationPath()
    @State private var memoriesPath = NavigationPath()
    @State private var relatedPhotoRoute: PhotoRediscoveryRoute?
    @State private var relatedPhotoUsesLibraryScope = false
    @State private var showsSettings = false
    /// The first Plus offer, once, on a later opening (FirstPlusOfferPolicy).
    @State private var showsFirstPlusOffer = false
    /// Read when that offer shows: a work can be opened (11/22, ④).
    @State private var firstPlusOfferHasWork = true
    @State private var replaysWidgetGuideAfterSettingsDismiss = false
    @State private var widgetOpenedPhotoIdentifier: String?
    @State private var widgetShownAt: Date?
    @State private var albumHighlightsReferenceDate = Date()
    @StateObject private var householdAlbumCatalog = HouseholdAlbumCatalogCoordinator()
    // Only the arch observes image changes. A finished thumbnail must not
    // invalidate every tab, or be discarded when SwiftUI unloads the shelf.
    @State private var albumWindow = PhotoAssetImageLoader(isAlbumWindow: true)
    @State private var preparedWindowKey: AlbumWindowKey?
    @State private var seasonalMovie: SeasonalMoviePresentation?
    @State private var completedSeasonalMoviePreparationKey: SeasonalMoviePreparationKey?
    @State private var seasonalMovieVideoCatalogDigest = SeasonalMovieVideoCatalogDigestCache()
    @State private var photoLibraryChangeCount = 0
    @State private var monthlyWindowCollection: MonthlyWindowCollectionPresentation?
    @State private var completedMonthlyWindowCollectionKey: MonthlyWindowCollectionKey?
    @StateObject private var seasonalMovieArchive = SeasonalMovieArchiveLibrary()
    /// A plain box on purpose: remembering a tried quarter never redraws.
    @State private var seasonalMovieBackfill = SeasonalMovieBackfill()
    @State private var validatedSeasonalMovieArchiveKey: SeasonalMovieArchiveValidationKey?
    @State private var accessibleSeasonalMovieVideoIdentifiers = Set<String>()
    @AppStorage(MonthlyWindowReadReceipt.storageKey)
    private var readMonthlyWindowPeriodIdentifier = ""
    @AppStorage(GrowthAlbumPhotoOverrides.storageKey)
    private var growthPhotoOverridesJSON = ""
    @AppStorage(AlbumPrototype.enabledAtKey) private var albumPrototypeEnabledAt: Double = 0
    @AppStorage(AlbumPrototype.openedKey) private var albumPrototypeOpened = ""
    @ObservedObject private var albumArrivalInbox = AlbumArrivalOpenInbox.shared
    @ObservedObject private var photosTabInbox = PhotosTabOpenInbox.shared
    @State private var arrivalStory: MonthlyWindowPresentation?
    @State private var arrivalUnavailable = false

    @AppStorage("catHome.selectedCat.v1") private var windowCoverCatID = ""
    @State private var windowUsageVisit: UUID?
    @State private var windowTabVisit: UUID?

    private func windowEntryPhotos() -> [PlusOfferPhoto] {
        guard hasPhotoAccess else { return [] }
        let profiles = catProfilesPresentation.profiles
        let selected = windowCoverCatID.isEmpty ? profiles.first : catProfilesPresentation.profile(identifier: windowCoverCatID)
        return WindowEntryCard.photos(cover: selected?.coverPhoto, recent: catPhotos)
    }

    private var tabContent: some View {
        TabView(selection: Binding(get: { selectedTab }, set: { tab in
            // This setter is for a person's tab tap. Deep links continue to
            // set selectedTab directly and keep their exact-photo destination.
            if tab == .photos {
                photoLibrarySelection.select(.all)
                if !photosPath.isEmpty { photosPath = NavigationPath() }
            }
            if selectedTab == .windows && tab != .windows { rememberMadoVisit() }
            didApplyInitialTab = true
            // Written only when it changes: writing the same value still
            // tells UserDefaults (and every @AppStorage on this view) to redraw.
            if lastViewedTab != tab.rawValue { lastViewedTab = tab.rawValue }
            if tab != selectedTab { windowTabVisit = tab == .windows ? UUID() : nil }
            selectedTab = tab
        })) {
            // 1.0: 写真・まど・アルバム・この子 (the tools tab, renamed 11/12).
            photosTab
            windowsTab
            albumTab
            toolsTab
        }
        .task(id: albumWindowKey) { await prepareAlbumWindow() }
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        .task {
            if CommandLine.arguments.contains("--capture-prior-delivery"),
               let rooms = try? await GroupWindowScreenFixture.shared.windows(), let room = rooms.last {
                GroupDeliverySuggestions.rememberDelivery(to: room.id, at: Date().addingTimeInterval(-2 * 86_400))
                GroupDeliverySuggestions.donate(room)
            }
        }
#endif
    }

    private var albumTab: some View {
        NavigationStack(path: $memoriesPath) {
            albumRoot
                // Only the shelf owns this preference. Pushed readers can still hide the bar.
                .toolbar(.visible, for: .tabBar)
                .navigationDestination(for: AlbumRoute.self) { route in
                    albumDestination(for: route, defaultScope: .everyone)
                }
                .navigationDestination(for: AlbumCatalogRoute.self, destination: albumCatalogDestination)
                .navigationDestination(for: MemoriesRoute.self) { memoriesDestination(for: $0) }
        }
        .environment(\.photoRelatedAlbums, relatedAlbums)
        .environment(\.openPhotoRelatedAlbum, { relatedPhotoUsesLibraryScope = false; relatedPhotoRoute = $0 })
        .tabItem {
            Label("アルバム", systemImage: "photo.stack.fill")
                .accessibilityIdentifier("main-tab-memories")
        }
        .badge(hasUnreadMemoriesSummary && summaryOpens ? 1 : 0)
        .tag(AppTab.memories)
    }

    private var photosTab: some View {
        NavigationStack(path: $photosPath) {
            photoLibrary
            .navigationDestination(for: PhotosRoute.self, destination: photosDestination)
            .navigationDestination(for: MemoriesRoute.self) { memoriesDestination(for: $0, libraryContext: true) }
            .navigationDestination(for: AlbumRoute.self) { route in
                albumDestination(for: route, defaultScope: .everyone)
            }
            .navigationDestination(for: AlbumCatalogRoute.self, destination: albumCatalogDestination)
        }
        .environment(\.photoRelatedAlbums, relatedAlbums)
        .environment(\.openPhotoRelatedAlbum, { relatedPhotoUsesLibraryScope = false; relatedPhotoRoute = $0 })
        .environment(\.catProfilePhotoDestination, catProfilePhotoDestination)
        .tabItem {
            Label("写真", systemImage: "photo.on.rectangle.angled")
                .accessibilityIdentifier("main-tab-photos")
        }
        .tag(AppTab.photos)
    }

    private var windowCatPhotos: [PhotoPresentation] {
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--mado-delivery-capture") { return GroupWindowScreenFixture.capturePhotos }
#endif
        return catPhotos
    }

    @ViewBuilder private var windowsTab: some View {
        if SharingAPIConfiguration.current.isReviewVisible || GroupWindowClientProvider.ui != nil
            || Bundle.main.object(forInfoDictionaryKey: "GroupWindowsEnabled") as? String == "YES"
            || OfficialWindowConfiguration.definitions.contains(where: { $0.endpoint != nil }) {
            NavigationStack {
#if DEBUG
                if let nowa = AppStoreScreenshotFixture.nowaWindow {
                    WindowListView(publicWindows: [nowa], tabVisit: windowTabVisit, usageVisit: windowUsageVisit, entryPhotos: windowEntryPhotos)
                } else {
                    WindowListView(tabVisit: windowTabVisit, usageVisit: windowUsageVisit, entryPhotos: windowEntryPhotos)
                }
#else
                WindowListView(tabVisit: windowTabVisit, usageVisit: windowUsageVisit, entryPhotos: windowEntryPhotos)
#endif
            }
            // The window screens start 「写真を届ける」 from these cat photos.
            // Set on the stack: pushed screens take the stack's environment.
            .environment(\.groupWindowCatPhotos, windowCatPhotos)
            // Opening a window from a widget or notification starts again at the list.
            .id([groupShareNavigationGeneration, groupWindowOpenInbox.listGeneration])
            .tabItem {
                Label("まど", systemImage: "window.vertical.closed")
                    .accessibilityIdentifier("main-tab-windows")
            }
            .badge(newMadoPhotoCount)
            .tag(AppTab.windows)
        }
    }

    /// One photo screen for a cat's photo, from the 写真 tab and この子 alike.
    private var catProfilePhotoDestination: CatProfilePhotoDestination {
        { profileID, photoID in
            AnyView(albumPhotoDetail(for: .allCatPhotos,
                localIdentifier: photoID, scope: .profile(profileID)))
        }
    }

    private var toolsTab: some View {
        NavigationStack {
            toolsView
        }
        // 11/7: 「この子の写真を見る」 opens the same photo screen as the 写真 tab
        // (お気に入り・メモ・まどに届ける), not the bare preview.
        .environment(\.photoRelatedAlbums, relatedAlbums)
        .environment(\.openPhotoRelatedAlbum, { relatedPhotoUsesLibraryScope = false; relatedPhotoRoute = $0 })
        .environment(\.catProfilePhotoDestination, catProfilePhotoDestination)
        .tabItem {
            // 11/12: 「この子」, one page per cat; the identifiers stay.
            Label("この子", systemImage: "pawprint")
                .accessibilityIdentifier("main-tab-tools")
        }
        .tag(AppTab.tools)
    }

    private var presentedTabContent: some View {
        tabContent
        .environment(\.toolProfileActions, catProfilesActions)
        .environment(\.toolProfilesPresentation, catProfilesPresentation)
        .environment(\.receivedPhotoIdentifiers, receivedPhotoIdentifiers)
        .environment(\.showcaseOpenOne, { identifier in
            showcaseSession = ShowcaseSession(currentPhotoIdentifier: identifier, scopeID: "")
        })
        .environment(\.showcaseAddPhoto, { identifier, scope in
            guard showcaseCandidates.contains(where: { $0.localIdentifier == identifier }) else {
                throw ShowcasePhotoStore.Error.unavailable
            }
            try await showcaseStore.add(
                photoIdentifier: identifier, to: scope,
                catBoundingBox: showcaseCandidates.first { $0.localIdentifier == identifier }?.catBoundingBox
            )
            showcaseScopeID = scope
        })
        .environment(\.showcaseAddTargets, showcaseAddScopes.map {
            ShowcaseAddTarget(id: $0, title: showcaseScopeTitle($0))
        })
        // Only an unreadable list of kept photos stops the screen from opening (11/8).
        .alert("見せる写真を読み込めませんでした", isPresented: $showcasePreparationError) {
            Button("閉じる", role: .cancel) {}
        }
        .fullScreenCover(item: $showcaseSession) { session in
            ShowcasePhotoView(
                store: showcaseStore,
                items: showcaseItems(for: session),
                title: session.currentPhotoIdentifier == nil
                    ? showcaseScopeTitle(session.scopeID) : NSLocalizedString("この写真", comment: ""),
                onClose: { showcaseSession = nil },
                onManage: nil,
                initialScopeID: session.currentPhotoIdentifier == nil ? session.scopeID : nil,
                profiles: catProfilesPresentation.profiles,
                candidates: showcaseCandidates,
                preparingScopes: preparingShowcaseScopes,
                failedScopes: failedShowcaseScopes,
                onScopeSelected: { scopeID, preparesIfNeeded in
                    showcaseScopeID = scopeID
                    if preparesIfNeeded {
                        prepareShowcaseIfNeeded(openAfter: false, scopeID: scopeID)
                    }
                }
            )
        }
        .sheet(isPresented: $showsSettings, onDismiss: {
            photoLibraryRevision &+= 1
            presentDeferredWidgetGuide()
        }) {
            settingsSheet
        }
        .sheet(item: $relatedPhotoRoute, onDismiss: { relatedPhotoUsesLibraryScope = false }) { route in
            relatedAlbumsSheet(for: route)
        }
        // 11/10: the first Plus offer, after the cat was met on the Home Screen.
        .sheet(isPresented: $showsFirstPlusOffer, onDismiss: {
            NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
        }) {
            MembershipOfferSheet(model: .live(), context: .onboarding,
                                 worksFirst: firstPlusOfferHasWork) { _ in showsFirstPlusOffer = false }
        }
        // The Plus screen opens over its own cat (the best candidate, favorites
        // first) from every tab and sheet below, Settings included.
        .environment(\.plusOfferPhoto, bestShowcaseCandidate.map {
            PlusOfferPhoto(localIdentifier: $0.localIdentifier, catBoundingBox: $0.catBoundingBox)
        })
        // 11/12: bought from Settings or the first offer, the one next step.
        .environment(\.plusStartedNextStep, plusStartedNextStepSource)
    }

    private var plusStartedNextStepSource: PlusStartedNextStepSource {
        PlusStartedNextStepSource(resolve: plusStartedNextStep)
    }

    /// After Plus starts with nothing waiting: the newest monthly work if
    /// there is one, else 「まどを作る」 on the まど tab. Read only when a
    /// purchase ends, never while drawing.
    @MainActor
    private func plusStartedNextStep() -> PlusStartedNextStep? {
        if Version1.isOn, hasPhotoAccess, photoPresentationVersion.canPresent,
           let latest = currentMonthlyWindowCollection?.letters.first, !latest.photos.isEmpty {
            return PlusStartedNextStep(title: String(format: NSLocalizedString("%@月の作品を開く", comment: ""), NekoDisplayLocale.monthName(latest.monthNumber))) {
                afterSettingsCloses {
                    selectedTab = .memories
                    arrivalStory = latest
                }
            }
        }
        guard GroupWindowClientProvider.ui != nil else { return nil }
        return PlusStartedNextStep(title: NSLocalizedString("まどを作る", comment: "")) {
            afterSettingsCloses {
                groupWindowOpenInbox.showCreateFromShare()
                groupShareNavigationGeneration = UUID()
                selectedTab = .windows
            }
        }
    }

    /// Settings is a sheet: it goes first, so the next screen is not
    /// presented under it.
    @MainActor
    private func afterSettingsCloses(_ next: @escaping @MainActor () -> Void) {
        didApplyInitialTab = true
        guard showsSettings else { next(); return }
        showsSettings = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            next()
        }
    }

    private var routedTabContent: some View {
        presentedTabContent
        .onChange(of: deepLinkSelection, initial: true) { _, selection in
            guard let identifier = selection.identifier else { return }
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            let isOutsideScopedSource = photoSourceStatus != .allLibrary
                && !catPhotos.contains(where: {
                    $0.localIdentifier == identifier
                })
            // A Widget link is a route: the cold-start tab must not replace
            // it afterwards, whether the photo opens or 「開けません」 does (11/8).
            didApplyInitialTab = true
            guard !excludedCatCandidateIdentifiers.contains(identifier),
                  !isOutsideScopedSource else {
                widgetOpenedPhotoIdentifier = nil
                widgetShownAt = nil
                showsSettings = false
                selectedTab = .photos
                photoLibrarySelection.select(.all)
                photosPath = NavigationPath()
                photosPath.append(PhotosRoute.unavailableWidgetPhoto)
                deepLinkedPhotoIdentifier = nil
                deepLinkedPhotoShownAt = nil
                return
            }
            widgetOpenedPhotoIdentifier = identifier
            widgetShownAt = selection.shownAt
            showsSettings = false
            selectedTab = .photos
            photoLibrarySelection.select(.all)
            photosPath = NavigationPath()
            photosPath.append(PhotosRoute.photo(identifier))
            deepLinkedPhotoIdentifier = nil
            deepLinkedPhotoShownAt = nil
        }
        .onChange(of: deepLinkedFamilyWindowIsPresented, initial: true) { _, isPresented in
            guard isPresented else { return }
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            showsSettings = false
            selectedTab = .windows
            deepLinkedFamilyWindowIsPresented = false
        }
        .onChange(of: photosTabRequest.wrappedValue, initial: true) { _, request in
            guard request != nil else { return }
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            didApplyInitialTab = true
            widgetOpenedPhotoIdentifier = nil
            widgetShownAt = nil
            showsSettings = false
            selectedTab = .photos
            photoLibrarySelection.select(.all)
            photosPath = NavigationPath()
            photosTabRequest.wrappedValue = nil
        }
        .onChange(of: groupWindowOpenInbox.pendingWindowID, initial: true) { _, windowID in
            // A group window's home-screen photo: show the まど tab, where
            // the group list opens that window.
            guard windowID != nil else { return }
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            showsSettings = false
            selectedTab = .windows
        }
        .onChange(of: groupWindowOpenInbox.listRequested, initial: true) { _, requested in
            // 11/20: a まど notification that could not open its window.
            guard requested else { return }
            groupWindowOpenInbox.listRequested = false
            guard showsMadoTab else { return }
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            showsSettings = false
            didApplyInitialTab = true
            selectedTab = .windows
        }
        .onChange(of: photosTabInbox.pending, initial: true) { _, pending in
            guard pending else { return }
            photosTabInbox.pending = false
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            showsSettings = false
            didApplyInitialTab = true
            selectedTab = .photos
        }
        .onChange(of: albumArrivalInbox.pending, initial: true) { _, _ in openAlbumArrivalIfReady() }
        .onChange(of: albumArrivalInbox.showsAlbum, initial: true) { _, shows in
            guard shows else { return }
            albumArrivalInbox.showsAlbum = false
            guard Version1.isOn else { return }
            showsSettings = false
            didApplyInitialTab = true
            selectedTab = .memories
        }
        .onAppear {
            if Version1.isOn {
                // The family notebook listens to 「この子のこと」 from the start.
                _ = FamilyNotebookPrototype.shared
                // Months that end after this are the ones that arrive wrapped.
                if albumPrototypeEnabledAt == 0 { albumPrototypeEnabledAt = Date().timeIntervalSince1970 }
            }
            synchronizeAlbumArrival()
            openAlbumArrivalIfReady()
        }
        .onChange(of: albumPrototypeOpened) { _, _ in synchronizeAlbumArrival() }
        .onChange(of: photoLibraryLoadSucceeded) { _, _ in openAlbumArrivalIfReady() }
        .fullScreenCover(item: $arrivalStory) { letter in
            if Version1.isOn, hasPhotoAccess,
               let current = currentMonthlyWindowCollection?.letters.first(where: { $0.periodIdentifier == letter.periodIdentifier }) {
                AlbumWorkGate(month: current.monthNumber, arrival: current.workArrivalDate, cover: current.coverPhoto,
                              sample: .init(letter: current, catPhotos: albumWorkPhotos,
                                            assignments: currentPhotoLibraryAssignments,
                                            profileNames: currentPhotoLibraryProfileNames)) {
                    // 11/21: own works use own photos only (まど photos stay out).
                    MonthlyStoryView(letter: current, catPhotos: albumWorkPhotos,
                        assignments: currentPhotoLibraryAssignments, profileNames: currentPhotoLibraryProfileNames)
                }
            } else {
                NavigationStack {
                    ContentUnavailableView("この作品は開けません", systemImage: "photo.stack")
                        .toolbar { Button("閉じる") { arrivalStory = nil } }
                }
            }
        }
        .alert("この作品は開けません", isPresented: $arrivalUnavailable) {
            if !hasPhotoAccess, let action = photoAccessGuidance.action {
                Button(action) { requestPhotoAccess() }
            }
            Button("閉じる", role: .cancel) { }
        } message: {
            if !hasPhotoAccess && photoAccessGuidance == .restricted {
                Text(photoAccessGuidance.message)
            } else {
                Text(hasPhotoAccess ? NSLocalizedString("表示する写真の範囲を確かめてください。", comment: "") : NSLocalizedString("写真へのアクセスを許可すると、作品を開けます。", comment: ""))
            }
        }
        .onChange(of: pendingFamilyNotificationRoute, initial: true) { _, route in
            guard route != nil else { return }
            relatedPhotoUsesLibraryScope = false
            relatedPhotoRoute = nil
            showsSettings = false
            selectedTab = .windows
            deepLinkedFamilyWindowIsPresented = true
        }
        .onChange(of: photosPath) { _, path in
            // 11/21: the launch's tab choice waits for the まど arrivals; a
            // person who already opened something is not moved away from it.
            guard path.isEmpty else { didApplyInitialTab = true; return }
            widgetOpenedPhotoIdentifier = nil
            widgetShownAt = nil
        }
    }

    /// The first Plus offer is checked on each opening. Kept out of `body`'s
    /// long chain so the compiler can type-check it.
    private var routedTabContentOfferingFirstPlus: some View {
        routedTabContent
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await offerFirstPlusIfDue()
            }
    }

    private var tabsFollowingLocalTime: some View {
        routedTabContentOfferingFirstPlus
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            guard scenePhase == .active else { return }
            Task { await refreshLocalPresentation() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            guard scenePhase == .active else { return }
            Task { await refreshLocalPresentation() }
        }
    }

    private var tabsFollowingArrivals: some View {
        tabsFollowingLocalTime
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                consumeShowcaseLaunchRequest()
                if GroupWindowClientProvider.ui != nil, GroupShareCreateRequest.consume() {
                    didApplyInitialTab = true
                    groupWindowOpenInbox.showCreateFromShare()
                    groupShareNavigationGeneration = UUID()
                    selectedTab = .windows
                }
                Task { await refreshMadoArrivals() }
            } else {
                groupWindowOpenInbox.dismissCreatePrompt()
                if selectedTab == .windows { rememberMadoVisit() }
            }
        }
        .task {
            if !showsMadoTab && !didApplyInitialTab {
                didApplyInitialTab = true
                selectedTab = startsInPhotos ? .photos : MainTabStartupPolicy.selection(
                    lastTab: lastViewedTab, hasNewPhotos: false, showsMado: false)
            }
            await refreshMadoArrivals()
            await refreshReceivedPhotoSources()
        }
        .onReceive(NotificationCenter.default.publisher(for: .receivedMemoryImportNeedsRefresh)) { _ in
            Task { await refreshReceivedPhotoSources() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .officialWindowPresentationDidChange)) { _ in
            Task { await refreshMadoArrivals() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .momentSharingSynchronizationSucceeded)) { _ in
            Task { await refreshMadoArrivals() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .momentSharingContentNeedsReload)) { _ in
            Task { await refreshMadoArrivals() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .groupWindowNewPhotosDidChange)) { _ in
            Task { await refreshGroupWindowNewPhotos() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .photoLibraryContentDidChange)) { _ in
            photoLibraryChangeCount &+= 1
        }
    }

    var body: some View {
        let _ = LaunchWork.count("mainTabBody")
        tabsFollowingArrivals
        .onChange(of: selectedTab) { oldTab, tab in
            windowUsageVisit = tab == .windows ? UUID() : nil
            if tab != .windows { groupWindowOpenInbox.dismissCreatePrompt() }
            if oldTab == .windows && tab != .windows { rememberMadoVisit() }
            // The last tab is remembered only from a person's tap (the tab
            // binding's setter), never from a widget, notification or showcase route.
        }
        .onChange(of: hasPhotoAccess) { _, canShowPhotos in
            if canShowPhotos { consumeShowcaseLaunchRequest() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShowcaseLaunchRequest.notification)) { _ in
            Task { @MainActor in consumeShowcaseLaunchRequest() }
        }
        .onChange(of: settings.catLifeReference) { _, _ in
            // A legacy single-cat reference replaces calendar-year albums with
            // age/adoption buckets. Pop typed routes whose album may no longer
            // exist after the setting changes.
            memoriesPath = NavigationPath()
        }
        .onChange(of: memoriesPath.count) { _, count in
            if count > 0 { didApplyInitialTab = true }  // 11/21: as photosPath
            if count == 0 { albumHighlightsReferenceDate = Date() }
        }
        .task(id: householdAlbumCatalogKey) {
            submitHouseholdAlbumCatalog()
        }
        .overlay(alignment: .bottomLeading) {
            #if DEBUG
            if ProcessInfo.processInfo.environment["NEKO_ALBUM_CATALOG_DEBUG"] == "1" {
                Text("catalog")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityIdentifier("album-catalog-debug-state")
                    .accessibilityValue(householdAlbumCatalog.debugState(for: householdAlbumCatalogKey.access))
            }
            #endif
        }
        .task(id: seasonalMoviePreparationKey) {
            await prepareSeasonalMovie()
        }
        .task(id: monthlyWindowCollectionKey) {
            await prepareMonthlyWindowCollection()
        }
        .task(id: seasonalMovieArchiveValidationKey) {
            await resolveSeasonalMovieArchiveVideos()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if memoriesPath.isEmpty { albumHighlightsReferenceDate = Date() }
            // 11/15: notifications turned on in Settings set a waiting work's
            // notice now. New photos already set it after they are read.
            await refreshLocalPresentation()
            // 11/22: 1.0 has no seasonal movie; its stored records stay unread.
            if SeasonalMovieRelease.isAvailable { await seasonalMovieArchive.load() }
        }
    }

    private var photoLibrary: some View {
        VStack(spacing: 0) {
            // One row, one kind of control: which photos (all / favorites / memos).
            PhotoLibrarySectionPicker(selection: photoLibrarySectionBinding, isCompact: true, pager: photoPager)
                .padding(.horizontal, 16)
            // 11/7: the cat switch is one row over all three pages, so a cat
            // chosen in すべて is seen in お気に入り and メモ too.
            if !catProfilesPresentation.profiles.isEmpty {
                photoLibraryCatRow
                    .padding(.horizontal, 16)
            }
            photoLibraryPager
        }
        .navigationTitle("写真")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .onChange(of: photoLibraryPositionKey, initial: true) { _, key in
            PhotoLibraryReadingPosition.activeSection = key
        }
        .onChange(of: photoThemeCatKey, initial: true) { _, _ in preparePhotoThemeCatAlbums() }
        .onChange(of: photoLibraryRegisteredIdentifiers) { _, identifiers in
            if let selected = photoLibraryProfileIdentifier,
               selected != "unassigned", !identifiers.contains(selected) {
                photoLibraryProfileIdentifier = nil
            }
        }
        // Settings lives in one place (the この子 tab), as in Apple's own apps.

    }

    private struct AlbumWindowKey: Equatable {
        let access: HouseholdAlbumCatalogAccessKey
        let libraryChange: Int
        let revision: Int
        let latestMonth: Date?
        let day: Date
        let savedReadFailed: Bool
    }

    private var albumWindowKey: AlbumWindowKey {
        AlbumWindowKey(access: householdAlbumAccessKey, libraryChange: photoLibraryChangeCount,
                       revision: photoPresentationVersion.photoContentRevision,
                       latestMonth: monthlyWindowCollection?.letters.first?.monthStart,
                       day: Calendar.nekoGregorian.startOfDay(for: Date()), savedReadFailed: savedPhotoStateReadFailed)
    }

    @MainActor private func prepareAlbumWindow() async {
        guard !Task.isCancelled else { return }
        let key = albumWindowKey
        if let previous = preparedWindowKey,
           previous.access != key.access || previous.libraryChange != key.libraryChange ||
           previous.savedReadFailed != key.savedReadFailed {
            albumWindow.cancel()
            albumWindow = PhotoAssetImageLoader(isAlbumWindow: true)
        }
        preparedWindowKey = key
        guard key.access.canBuild, !key.savedReadFailed, selectedTab != .memories else { return }
        // Resolve the filtered month only when the inputs change, not during
        // every render of the tab bar. The cached collection can be stale.
        let latestMonth = albumMonthlyWindowLetters.first?.monthStart
        let photos = albumWorkPhotos
        let assignments = currentPhotoLibraryAssignments
        let now = Date()
        #if DEBUG || INTERNAL_PRESENTATION
        let deliverNow = UserDefaults.standard.bool(forKey: AlbumPrototype.yearNowKey)
        #else
        let deliverNow = false
        #endif
        let selection = Task.detached(priority: .utility) {
            AlbumPrototype.featuredWindow(photos: photos, assignments: assignments,
                                          latestMonth: latestMonth, now: now, deliverNow: deliverNow)
        }
        let photo = await selection.value
        // A visible cover's actual choice always wins over a late prediction.
        guard !Task.isCancelled, selectedTab != .memories, preparedWindowKey == key else { return }
        guard let photo else { albumWindow.cancel(); return }
        await albumWindow.prepareWindow(photo)
    }

    private var albumRoot: some View {
        AlbumPrototypeView(
            letters: hasPhotoAccess ? albumMonthlyWindowLetters : [],
            movies: hasPhotoAccess ? currentSeasonalMovieRecords : [],
            // 11/21: the same photos the monthly works are built from, so a
            // photo received in a まど never becomes an own work or its cover.
            catPhotos: hasPhotoAccess ? albumWorkPhotos : [],
            assignments: currentPhotoLibraryAssignments,
            profileNames: currentPhotoLibraryProfileNames,
            openMovie: { memoriesPath.append(MemoriesRoute.seasonalMovie($0)) },
            hasPhotoAccess: hasPhotoAccess,
            requestPhotoAccess: requestPhotoAccess,
            lettersAreFinal: albumMonthlyWindowLettersAreFinal,
            lettersAreLoading: albumMonthlyWindowLettersAreLoading,
            openPhotosMonth: openPhotos(atMonthOf:)
        )
        .environmentObject(albumWindow)
    }

    /// 11/22: this month's tile on the album shelf. The 写真 tab's すべて
    /// opens at that month, as 「日付」 does: the row is saved as the reading
    /// place and the list is made again, so it opens there (the same as
    /// returning from a photo). With no photo that month, it opens at the top.
    private func openPhotos(atMonthOf date: Date) {
        let calendar = Calendar.nekoGregorian
        let month = calendar.dateComponents([.year, .month], from: date)
        let photos = photoLibraryCatPhotos
        let first = photos.first { photo in
            guard let created = photo.creationDate else { return false }
            let components = calendar.dateComponents([.year, .month], from: created)
            return components.year == month.year && components.month == month.month
        }
        let row = first.map { PhotoLibraryGridRow.identifier(containing: $0.localIdentifier, in: photos) }
        // The first row means the top, header and themes included.
        PhotoLibraryReadingPosition.save(row == photos.first?.localIdentifier ? nil : row,
                                         section: photoLibraryPositionKey(.all))
        photoLibraryRevision &+= 1
        photoLibrarySelection.select(.all)
        photosPath = NavigationPath()
        selectedTab = .photos
    }

    /// 11/7: until this launch's build is done, the album draws the works
    /// last built (MonthlyWindowCollectionCache), checked against the current
    /// photos, instead of 「まだ作品はありません」 for about 2 s.
    private var albumMonthlyWindowLetters: [MonthlyWindowPresentation] {
        if monthlyWindowCollection != nil { return currentMonthlyWindowCollection?.letters ?? [] }
        guard let cached = cachedMonthlyWindowSnapshot else { return [] }
        let photos: [PhotoPresentation] = photoSourceStatus == .unavailable ? [] : albumEligibleCatPhotos
        return cached.collection(from: photos).refreshed(
            from: photos,
            hasPhotoAccess: hasPhotoAccess && photoPresentationVersion.canPresent,
            excludedIdentifiers: excludedCatCandidateIdentifiers
        ).letters
    }

    /// 「まだ作品はありません」 only after a build, or when the cache says none.
    private var albumMonthlyWindowLettersAreFinal: Bool {
        monthlyWindowCollection != nil || photoSourceStatus == .unavailable
            || cachedMonthlyWindowSnapshot?.letters.isEmpty == true
    }

    /// 11/21: until the first build ends while the photos are still read,
    /// searched or about to be built (not after a failed search).
    private var albumMonthlyWindowLettersAreLoading: Bool {
        !albumMonthlyWindowLettersAreFinal && hasPhotoAccess
            && (photoLibraryLoadSucceeded == nil || isScanning || monthlyWindowCollectionKey.canBuild)
    }

    private var cachedMonthlyWindowSnapshot: MonthlyWindowCollectionSnapshot? {
        guard let cached = MonthlyWindowCollectionCache.shared.snapshot(),
              cached.sourceAlbumIdentifier == monthlyWindowCollectionKey.sourceAlbumIdentifier else { return nil }
        return cached
    }

    private var showcaseCandidates: [PhotoPresentation] {
        // The library contains every accessible photo, including people and scenery.
        // Only cat candidates and photos explicitly confirmed for a cat belong here.
        let knownPhotos = Dictionary(
            (libraryPhotos + likedPhotos + catPhotos).map { ($0.localIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let confirmedPhotos = catProfilesPresentation.profiles.flatMap(\.confirmedPhotos).map { photo in
            knownPhotos[photo.localIdentifier] ?? PhotoPresentation(
                localIdentifier: photo.localIdentifier,
                creationDate: photo.creationDate,
                catBoundingBox: photo.catBoundingBox,
                detectedCatCount: photo.detectedCatCount
            )
        }
        var seen = Set<String>()
        return (catPhotos + confirmedPhotos).filter {
            !excludedCatCandidateIdentifiers.contains($0.localIdentifier)
                && seen.insert($0.localIdentifier).inserted
        }.sorted(by: Self.showcaseCandidatePrecedes)
    }

    /// Favorites first, then newest, then by identifier.
    private static func showcaseCandidatePrecedes(_ first: PhotoPresentation, _ second: PhotoPresentation) -> Bool {
        let firstFavorite = first.isLiked || first.isPhotoLibraryFavorite
        let secondFavorite = second.isLiked || second.isPhotoLibraryFavorite
        if firstFavorite != secondFavorite { return firstFavorite }
        if first.creationDate != second.creationDate {
            return (first.creationDate ?? .distantPast) > (second.creationDate ?? .distantPast)
        }
        return first.localIdentifier < second.localIdentifier
    }

    /// `showcaseCandidates.first`, found in one pass: drawing needs only the
    /// best photo, so the whole library is neither indexed nor sorted.
    private var bestShowcaseCandidate: PhotoPresentation? {
        LaunchWork.measure("bestShowcase") { findBestShowcaseCandidate() }
    }

    private func findBestShowcaseCandidate() -> PhotoPresentation? {
        let excludedIdentifiers = excludedCatCandidateIdentifiers
        var seen = Set<String>()
        var best: PhotoPresentation?
        func consider(_ photo: PhotoPresentation) {
            guard !excludedIdentifiers.contains(photo.localIdentifier),
                  seen.insert(photo.localIdentifier).inserted else { return }
            if let current = best, !Self.showcaseCandidatePrecedes(photo, current) { return }
            best = photo
        }
        for photo in catPhotos { consider(photo) }
        let confirmed = catProfilesPresentation.profiles.flatMap(\.confirmedPhotos)
        // Same lookup as `showcaseCandidates`: the first known copy wins.
        let wanted = Set(confirmed.map(\.localIdentifier)).subtracting(seen)
        var knownPhotos: [String: PhotoPresentation] = [:]
        if !wanted.isEmpty {
            for photos in [libraryPhotos, likedPhotos, catPhotos] {
                for photo in photos where wanted.contains(photo.localIdentifier)
                    && knownPhotos[photo.localIdentifier] == nil {
                    knownPhotos[photo.localIdentifier] = photo
                }
            }
        }
        for photo in confirmed {
            consider(knownPhotos[photo.localIdentifier] ?? PhotoPresentation(
                localIdentifier: photo.localIdentifier,
                creationDate: photo.creationDate,
                catBoundingBox: photo.catBoundingBox,
                detectedCatCount: photo.detectedCatCount
            ))
        }
        return best
    }

    /// The この子 tab (11/12, 案D): one page per cat with its photo, the five
    /// tools as round buttons, and 「この子のこと」 (CatHomeView.swift).
    private var toolsView: some View {
        CatHomeView(presentation: catProfilesPresentation, actions: catProfilesActions,
                    tools: catHomeTools, openSettings: { showsSettings = true })
            .alert(hasPhotoAccess ? NSLocalizedString("まだ猫の写真がありません", comment: "") : NSLocalizedString("写真へのアクセスが必要です", comment: ""), isPresented: $showsShowcaseNoPhotos) {
                Button(hasPhotoAccess ? NSLocalizedString("「写真」タブを開く", comment: "") : NSLocalizedString("写真へのアクセスを許可", comment: "")) {
                    selectedTab = .photos
                    photoLibrarySelection.select(.all)
                    if !hasPhotoAccess { requestPhotoAccess() }
                }
                Button("閉じる", role: .cancel) {}
            } message: {
                Text(scan.isScanning ? NSLocalizedString("猫の写真を探しています。見つかると使えるようになります。", comment: "") : NSLocalizedString("「写真」タブで、猫の写真と写真へのアクセスを確かめてください。", comment: ""))
            }
    }

    /// The tool pages the この子 tab opens. Each is built only when shown; the
    /// per-cat tools open for the page's cat (`fixedCatKey`) without their own
    /// cat menu, and 写真を見せる opens on the page's cat.
    private var catHomeTools: CatHomeTools {
        CatHomeTools(
            vet: { key in
                AnyView(LazyToolDestination {
                    VeterinaryVisitsView(profiles: catProfilesPresentation.profiles,
                        photos: memoryNotePhotos, noteStore: memoStore, fixedCatKey: key)
                })
            },
            care: { key in
                AnyView(LazyToolDestination {
                    CareHandoffView(profiles: catProfilesPresentation.profiles,
                                    unregisteredPhotos: unregisteredCatPhotos, fixedCatKey: key)
                })
            },
            lost: { key in
                AnyView(LazyToolDestination {
                    LostCatEmergencyEntryView(profiles: catProfilesPresentation.profiles,
                                              unregisteredPhotos: unregisteredCatPhotos, fixedCatKey: key)
                })
            },
            evacuation: {
                AnyView(LazyToolDestination {
                    EvacuationPreparationView(profiles: catProfilesPresentation.profiles,
                                              unregisteredPhotos: unregisteredCatPhotos)
                })
            },
            showcase: { profileID in
                // The page's cat when it has photos to show, else the set chosen last time.
                openShowcaseTool(scopeID: profileID.flatMap { canOpenShowcase($0) ? $0 : nil } ?? showcaseCardScopeID)
            }
        )
    }

    /// 写真を見せる from the この子 tab: the page's cat (or the set chosen last
    /// time when the page has no profile or nothing to show); without photos,
    /// the alert above.
    private func openShowcaseTool(scopeID scope: String) {
        if showcaseStore.availableEntries(in: scope).isEmpty && (!hasPhotoAccess || showcaseCandidates.isEmpty) {
            showsShowcaseNoPhotos = true
        } else { openPreparedShowcase(scopeID: scope) }
    }

    private func consumeShowcaseLaunchRequest() {
        // 11/20: `hasPending` drops a request older than its short lifetime,
        // so a tap from days ago neither moves the tab nor opens the showcase.
        guard ShowcaseLaunchRequest.hasPending else { return }
        // Without photos yet: the 写真 tab, keeping the tap only for its
        // lifetime, so allowing access right after it still opens the showcase.
        guard hasPhotoAccess || !showcaseStore.availableEntries(in: effectiveShowcaseScopeID).isEmpty else {
            selectedTab = .photos
            photoLibrarySelection.select(.all)
            return
        }
        guard ShowcaseLaunchRequest.consume() else { return }
        selectedTab = .tools
        openPreparedShowcase()
    }

    private func openPreparedShowcase(scopeID: String? = nil) {
        let targetScopeID = scopeID ?? effectiveShowcaseScopeID
#if DEBUG && targetEnvironment(simulator)
        if ShowcasePhotoView.layoutFixtureItems != nil {
            showcaseSession = ShowcaseSession(currentPhotoIdentifier: nil, scopeID: targetScopeID)
            return
        }
#endif
        prepareShowcaseIfNeeded(openAfter: true, scopeID: targetScopeID)
    }

    private func showcaseItems(for session: ShowcaseSession) -> [ShowcasePhotoView.Item] {
        if let identifier = session.currentPhotoIdentifier { return [.current(identifier)] }
#if DEBUG && targetEnvironment(simulator)
        if let fixture = ShowcasePhotoView.layoutFixtureItems { return fixture }
#endif
        return showcaseStore.availableEntries(in: session.scopeID).compactMap { entry in
            showcaseStore.imageURL(for: entry).map { .prepared(entry, $0) }
        }
    }

    private func prepareShowcaseIfNeeded(openAfter: Bool, scopeID: String? = nil) {
        let scopeID = scopeID ?? effectiveShowcaseScopeID
        let hasSet = !showcaseStore.availableEntries(in: scopeID).isEmpty
        if !hasSet && showcaseStore.hasCorruptManifest {
            if openAfter { showcasePreparationError = true }
            return
        }
        // 11/8: the screen opens at once; a first set is chosen while it shows 「選んでいます…」.
        if openAfter {
            showcaseSession = ShowcaseSession(currentPhotoIdentifier: nil, scopeID: scopeID)
        }
        // Recommendation runs before this scope's first set. 11/13: a cat's
        // set made only by おすすめ (nothing added, moved or kept by hand) is
        // chosen again when the cat's photos grew, e.g. a linked album; the
        // old set shows until the new one is ready.
        let refreshes = hasSet && !scopeID.isEmpty && showcaseStore.isRecommendationOnly(scopeID)
        guard refreshes || (!hasSet && !showcaseStore.hasInitialized(scopeID)) else { return }
        let candidates = showcaseCandidatesForScope(scopeID)
        if refreshes {
            guard showcaseStore.recommendationHasGrown(scopeID, candidateCount: candidates.count) else { return }
        }
        guard preparingShowcaseScopes.insert(scopeID).inserted else { return }
        failedShowcaseScopes.remove(scopeID)
        let boxes = Dictionary(candidates.compactMap { photo in
            photo.catBoundingBox.map { (photo.localIdentifier, $0) }
        }, uniquingKeysWith: { first, _ in first })
        Task {
            let identifiers = await ShowcaseRecommender.identifiers(
                from: candidates,
                excluding: showcaseStore.excludedIdentifiers(in: scopeID)
            )
            do {
                try await showcaseStore.applyRecommendations(
                    identifiers, boxes: boxes, to: scopeID,
                    candidateCount: candidates.count, undoable: !refreshes)
            } catch {
                // A failed refresh keeps the set it had; only a first set says so.
                if !refreshes { failedShowcaseScopes.insert(scopeID) }
            }
            preparingShowcaseScopes.remove(scopeID)
        }
    }

    private func showcaseCandidatesForScope(_ scopeID: String) -> [PhotoPresentation] {
        guard !scopeID.isEmpty else { return showcaseCandidates }
        guard let profile = catProfilesPresentation.profiles.first(where: {
            $0.identifier == scopeID
        }) else { return [] }
        let confirmed = Set(profile.confirmedPhotos.map(\.localIdentifier))
        return showcaseCandidates.filter { confirmed.contains($0.localIdentifier) }
    }

    /// The Control Center and Siri open the same set as the card.
    private var effectiveShowcaseScopeID: String {
        showcaseCardScopeID
    }

    /// The set chosen last time; before any choice, the first cat (11/8: it
    /// was すべての猫).
    private var showcaseScopeID: String {
        get { storedShowcaseScopeID ?? catProfilesPresentation.profiles.first?.identifier ?? "" }
        nonmutating set { storedShowcaseScopeID = newValue }
    }

    /// The card opens on the cat chosen last time (11/7: it was always すべての猫).
    /// When that cat is gone, or has no set to show without Photos, the first
    /// cat that can show one, then すべての猫.
    private var showcaseCardScopeID: String {
        let scope = showcaseScopeID
        guard !scope.isEmpty else { return "" }
        if canOpenShowcase(scope) { return scope }
        if let first = catProfilesPresentation.profiles.first?.identifier, canOpenShowcase(first) {
            return first
        }
        return ""
    }

    private func canOpenShowcase(_ scope: String) -> Bool {
        let hasSet = !showcaseStore.availableEntries(in: scope).isEmpty
        let known = catProfilesPresentation.profiles.contains { $0.identifier == scope }
        return hasSet || (known && hasPhotoAccess)
    }

    private var showcaseAddScopes: [String] {
        // Choosing a showcase set does not assign the photo to a cat profile.
        let scopes = [""] + catProfilesPresentation.profiles.map(\.identifier)
        guard scopes.contains(showcaseScopeID) else { return scopes }
        return [showcaseScopeID] + scopes.filter { $0 != showcaseScopeID }
    }

    private func showcaseScopeTitle(_ scopeID: String) -> String {
        catProfilesPresentation.profiles.first(where: { $0.identifier == scopeID })?.displayName
            ?? (scopeID.isEmpty ? NSLocalizedString("すべての猫", comment: "") : NSLocalizedString("前に選んだ写真", comment: ""))
    }

    private var unregisteredCatPhotos: [PhotoPresentation] {
        let registeredIdentifiers = Set(catProfilesPresentation.profiles.flatMap { profile in
            profile.confirmedPhotos.map(\.localIdentifier)
        })
        return catPhotos.filter { !registeredIdentifiers.contains($0.localIdentifier) }
    }

    private var photoLibraryPositionKey: String {
        photoLibraryPositionKey(photoLibrarySelection.selection)
    }

    /// すべて・お気に入り・メモ side by side, as in Instagram and X (10/28):
    /// the next page is already there, follows the finger with a gap between
    /// pages, and a short flick is enough. One page per swipe.
    private var photoLibraryPager: some View {
        ScrollView(.horizontal) {
            HStack(spacing: PhotoLibraryPagerProgress.gap) {
                ForEach(PhotoLibrarySection.allCases, id: \.self) { section in
                    ZStack {
                        photoLibraryContent(section)
                            .id("\(photoLibraryRevision)-\(photoLibraryPositionKey(section))")
                    }
                    .background(Color(.systemGroupedBackground))
                    .environment(\.photoLibraryPageIsCurrent, section == photoLibrarySelection.selection)
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: $photoPage)
        .background(Color(.systemGray5))
        .modifier(PhotoLibraryPageSettling(page: photoPage, pager: photoPager) {
            guard let photoPage, photoPage != photoLibrarySelection.selection else { return }
            photoLibrarySelection.select(photoPage)
        })
        .onAppear {
            guard photoPage == nil else { return }
            photoPage = photoLibrarySelection.selection
            photoPager.position = PhotoLibraryPagerProgress.index(of: photoLibrarySelection.selection)
        }
        // Chosen elsewhere (a link, a closed photo): the pages go there too.
        .onChange(of: photoLibrarySelection.selection) { _, section in
            guard photoPage != section else { return }
            photoPage = section
            photoPager.position = PhotoLibraryPagerProgress.index(of: section)
        }
    }

    private var photoLibrarySectionBinding: Binding<PhotoLibrarySection> {
        Binding(get: { photoLibrarySelection.selection }, set: { showPhotoLibrarySection($0) })
    }

    /// The pages slide there; the section is kept when they rest.
    private func showPhotoLibrarySection(_ section: PhotoLibrarySection) {
        guard section != photoLibrarySelection.selection else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.35)) { photoPage = section }
    }

    private func photoLibraryPositionKey(_ section: PhotoLibrarySection) -> String {
        let mode = section.rawValue
        return photoLibraryProfileIdentifier.map { "\(mode)-\($0)" } ?? mode
    }

    private var currentPhotoLibraryAssignments: [String: Set<String>] {
        photoLibraryAssignments ?? assignmentsByPhotoIdentifier
    }

    private var currentPhotoLibraryProfileNames: [String: String] {
        photoLibraryProfileNames ?? Dictionary(catProfilesPresentation.profiles.map { ($0.identifier, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    private var photoLibraryRegisteredIdentifiers: Set<String> { Set(currentPhotoLibraryProfileNames.keys) }

    private var photoLibraryRediscoveryScope: CatProfileScopePresentation {
        photoLibraryProfileIdentifier.map(CatProfileScopePresentation.profile) ?? .everyone
    }

    private var permitsPhotoLibraryRediscovery: Bool {
        photoLibraryProfileIdentifier != "unassigned"
    }

    private func photoLibraryRelatedAlbums(for identifier: String, scope: CatProfileScopePresentation) -> [PhotoRelatedAlbumLink] {
        guard permitsPhotoLibraryRediscovery, scope == photoLibraryRediscoveryScope else { return [] }
        guard case let .profile(profileIdentifier) = scope else { return relatedAlbums(for: identifier, scope: scope) }
        let photos = photoLibraryCatPhotos
        guard photos.contains(where: { $0.localIdentifier == identifier }) else { return [] }
        let albums = CuratedAlbumBuilder().sections(from: photos, lifeReference: nil, includesGrowth: false)
            .flatMap(\.albums).filter { album in
                album.photos.contains { $0.localIdentifier == identifier }
                    && album.photos.contains { $0.localIdentifier != identifier }
            }
        var allowed = Set(albums.map { AlbumRoute.catAlbum(profileIdentifier: profileIdentifier, album: $0.id) })
        if photos.count > 1 { allowed.insert(.catAlbum(profileIdentifier: profileIdentifier, album: .allCatPhotos)) }
        return relatedAlbums(for: identifier, scope: scope).filter { allowed.contains($0.route) }
    }

    private func openPhotoLibraryRelatedAlbum(_ route: PhotoRediscoveryRoute) {
        relatedPhotoUsesLibraryScope = true
        relatedPhotoRoute = route
    }

    private func photoLibraryIncludes(_ identifier: String) -> Bool {
        photoLibraryIncludesFilter()(identifier)
    }

    /// The cat filter for a whole list, built once: with no cat chosen every
    /// photo is kept without reading assignments, and otherwise the
    /// registered cats and assignments are gathered once, not per photo.
    private func photoLibraryIncludesFilter() -> (String) -> Bool {
        guard let selected = photoLibraryProfileIdentifier else { return { _ in true } }
        let registered = photoLibraryRegisteredIdentifiers
        let allAssignments = currentPhotoLibraryAssignments
        return { identifier in
            let assignments = (allAssignments[identifier] ?? []).intersection(registered)
            return PhotoMemoryNoteLibraryPolicy.includes(selected: selected, identifiers: assignments)
        }
    }

    private var photoLibraryCatPhotos: [PhotoPresentation] {
        // 11/13: one cat chosen shows its whole set, as its page does: a
        // linked album's photos the scan did not find (or did not reach)
        // are listed and counted too, so 「○枚」 is what the grid shows.
        if let identifier = photoLibraryProfileIdentifier, identifier != "unassigned",
           let photos = profileAlbumPhotos[identifier] {
            return photos
        }
        let includes = photoLibraryIncludesFilter()
        return catPhotos.filter { includes($0.localIdentifier) }
    }
    private var photoLibraryLikedPhotos: [PhotoPresentation] {
        let includes = photoLibraryIncludesFilter()
        return likedPhotos.filter { includes($0.localIdentifier) }
    }
    private var photoLibraryBrowserPhotos: [PhotoPresentation] {
        photoLibraryCatPhotos.filter { !excludedCatCandidateIdentifiers.contains($0.localIdentifier) }
    }
    private var unavailablePhotoLibrarySavedCount: Int {
        let saved = savedPhotoIdentifiers ?? Set(likedPhotos.map(\.localIdentifier))
        let visible = Set((hasPhotoAccess ? photoLibraryLikedPhotos : []).map(\.localIdentifier))
        let includes = photoLibraryIncludesFilter()
        return saved.filter { includes($0) && !visible.contains($0) }.count
    }

    /// 11/11: one row for the cat switch, 「○枚」 and 「日付」 (they were two
    /// rows), so the first photo comes higher. 「○枚」 and 「日付」 belong to
    /// すべて and show only on that page; the cat switch is over all three.
    private var photoLibraryCatRow: some View {
        let profile = catProfilesPresentation.profiles.first { $0.identifier == photoLibraryProfileIdentifier }
        let photos = photoLibrarySelection.selection == .all && hasPhotoAccess ? photoLibraryCatPhotos : []
        return PhotoLibraryCatRow(photos: photos, monthJump: $photoLibraryMonthJump) {
            photoLibraryCatPicker
        } addPhotos: {
            // 11/7: one cat chosen: adding its photos is here, not on the cat's page.
            if let profile {
                // 11/13: with one cat every cat photo is already its own; adding
                // shows only while something is left to add. The album link stays.
                if profile.offersAddingPhotos {
                    CatProfileAddPhotosButton(profile: profile, allProfiles: catProfilesPresentation.profiles,
                                              actions: catProfilesActions)
                }
                // 11/13: the album link's one entry, beside adding photos.
                CatProfilePhotoAlbumLinkButton(profile: profile, albums: catProfilesPresentation.photoAlbumOptions,
                                               actions: catProfilesActions)
            }
        }
    }

    private var photoLibraryCatPicker: some View {
        Menu {
            photoLibraryCatButton(NSLocalizedString("すべての猫", comment: ""), identifier: nil)
            ForEach(catProfilesPresentation.profiles) { profile in
                photoLibraryCatButton(profile.displayName, identifier: profile.identifier)
            }
            photoLibraryCatButton(NSLocalizedString("未分類", comment: ""), identifier: "unassigned")
        } label: {
            // 11/7: looks like the favorites filter (tinted, medium), not a heading.
            HStack(spacing: 4) {
                Text(photoLibraryProfileIdentifier.map { currentPhotoLibraryProfileNames[$0] ?? NSLocalizedString("未分類", comment: "") } ?? NSLocalizedString("すべての猫", comment: ""))
                Image(systemName: "chevron.down").font(.caption.weight(.bold))
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .frame(minHeight: 44)
        }
        // A filter now, not the heading (11/7): read as the album's cat filter is.
        .accessibilityLabel("表示する猫")
        .accessibilityValue(photoLibraryProfileIdentifier.map { currentPhotoLibraryProfileNames[$0] ?? NSLocalizedString("未分類", comment: "") } ?? NSLocalizedString("すべての猫", comment: ""))
        .accessibilityIdentifier("photos-cat-picker")
    }

    /// 11/7: a checkmark on the chosen cat, as in the favorites filter.
    private func photoLibraryCatButton(_ title: String, identifier: String?) -> some View {
        Button { photoLibraryProfileIdentifier = identifier; didApplyInitialTab = true } label: {
            if photoLibraryProfileIdentifier == identifier {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(photoLibraryProfileIdentifier == identifier ? .isSelected : [])
        .accessibilityIdentifier("photos-cat-\(identifier ?? "all")")
    }

    @ViewBuilder private func photoLibraryContent(_ section: PhotoLibrarySection) -> some View {
        switch section {
        case .all:
            allPhotosView
        case .favorites:
            SavedMemoriesGalleryView(photos: hasPhotoAccess ? photoLibraryLikedPhotos : [], startsInExportMode: false,
                                    isEmbedded: true,
                                    readingPositionKey: photoLibraryPositionKey(.favorites),
                                    unavailableSavedPhotoCount: unavailablePhotoLibrarySavedCount,
                                    hasPhotoAccess: hasPhotoAccess,
                                    requestPhotoAccess: requestPhotoAccess,
                                    savedStateReadFailed: savedPhotoStateReadFailed,
                                    receivedPhotoIdentifiers: receivedPhotoIdentifiers,
                                    ownCatPhotoIdentifiers: Set(currentPhotoLibraryAssignments.compactMap { $0.value.isEmpty ? nil : $0.key }),
                                    receivedPhotoSourceLabels: receivedPhotoSourceLabels,
                                    catFilterName: photoLibraryProfileIdentifier.map { currentPhotoLibraryProfileNames[$0] ?? NSLocalizedString("未分類", comment: "") },
                                    exportPhotoBook: exportPhotoBook)
        case .notes:
            PhotoMemoryNotesListView(photos: memoryNotePhotos, store: memoStore,
                                     isEmbedded: true,
                                     openCatPreparedness: nil,
                                     selectedProfileIdentifier: photoLibraryProfileIdentifier,
                                     currentPhotoAssignments: currentPhotoLibraryAssignments,
                                     registeredProfileIdentifiers: photoLibraryRegisteredIdentifiers,
                                     currentProfileNames: currentPhotoLibraryProfileNames,
                                     readingPositionKey: photoLibraryPositionKey(.notes)) {
                showPhotoLibrarySection(.all)
            }
        }
    }

    private var allPhotosView: some View {
        let themes = photoThemeAlbums
        return HomeView(
            scan: scan, hasPhotoAccess: hasPhotoAccess, isLimitedAccess: isLimitedAccess,
            photoAccessGuidance: photoAccessGuidance,
            shouldOfferWidgetPlacementGuide: shouldOfferWidgetPlacementGuide,
            requestPhotoAccess: requestPhotoAccess, chooseMorePhotos: chooseMorePhotos,
            showWidgetPlacementGuide: showWidgetPlacementGuide,
            showSettings: { showsSettings = true }, rescan: { Task { await rescan() } },
            resumeScan: resumeScan.map { resume -> () -> Void in
                { Task { await resume() } }
            },
            catPhotos: photoLibraryCatPhotos, excludedCatPhotos: excludedCatPhotos,
            photoSourceAlbums: photoSourceAlbums, photoSourceStatus: photoSourceStatus,
            restoreCatCandidates: restoreCatCandidates, selectPhotoSourceAlbum: selectPhotoSourceAlbum,
            refreshPhotoSourceAlbums: refreshPhotoSourceAlbums,
            catProfilesPresentation: catProfilesPresentation, catProfilesActions: catProfilesActions,
            isEmbedded: true,
            readingPositionKey: photoLibraryPositionKey(.all),
            showsCatProfileNavigation: false,
            // The cat switch sits above the pages (11/7), with the count and
            // 日付 in the same row (11/11).
            headerAccessory: catProfilesPresentation.profiles.isEmpty ? nil : AnyView(EmptyView()),
            themeRow: Version1.isOn && hasPhotoAccess && !themes.isEmpty
                ? AnyView(photoThemeRow(themes)) : nil,
            tabRowMonthJump: catProfilesPresentation.profiles.isEmpty ? nil : $photoLibraryMonthJump,
            // 11/14 (A6): no cat photos but in a まど: 「まどを開く」 comes here.
            openWindows: showsMadoTab ? { selectedTab = .windows } : nil
        )
    }

    /// 新しいアルバム（試作）: the album keeps only works; themes, growth and
    /// time collections are browsed from the 写真 tab instead.
    /// 11/7: a chosen cat narrows the themes as it narrows the grid, and
    /// they open for that cat. 未分類 has no themes of its own.
    private var photoThemeAlbums: [CuratedAlbumPresentation] {
        guard let identifier = photoLibraryProfileIdentifier else {
            return Self.themeAlbums(in: currentHouseholdAlbumCatalog?.sections ?? [])
        }
        guard let cached = photoThemeCatAlbums, cached.key == photoThemeCatKey,
              identifier != "unassigned" else { return [] }
        return cached.albums
    }

    private var photoThemeCatKey: PhotoThemeCatKey? {
        guard let identifier = photoLibraryProfileIdentifier, identifier != "unassigned", hasPhotoAccess else { return nil }
        return PhotoThemeCatKey(profileIdentifier: identifier, photoPresentationVersion: photoPresentationVersion,
                                assignments: currentPhotoLibraryAssignments)
    }

    /// Built once per cat and library change, not on every redraw of the tab.
    private func preparePhotoThemeCatAlbums() {
        guard let key = photoThemeCatKey else { photoThemeCatAlbums = nil; return }
        guard photoThemeCatAlbums?.key != key else { return }
        photoThemeCatAlbums = (key: key, albums: Self.themeAlbums(in: curatedAlbumSections(for: .profile(key.profileIdentifier))))
    }

    private static func themeAlbums(in sections: [CuratedAlbumSectionPresentation]) -> [CuratedAlbumPresentation] {
        sections
            .filter { $0.id != .all }
            .flatMap(\.albums)
            .filter { !$0.photos.isEmpty }
    }

    private func photoThemeRow(_ albums: [CuratedAlbumPresentation]) -> some View {
        // 11/22: no heading: the round photos with their names say what the
        // row is (「テーマ」 above them was one more word to read).
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(albums) { album in
                    NavigationLink(value: photoLibraryProfileIdentifier.map {
                        AlbumRoute.catAlbum(profileIdentifier: $0, album: album.id)
                    } ?? AlbumRoute.album(album.id)) {
                        PhotoThemeTile(album: album)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(album.cardTitle)
                    .accessibilityIdentifier("photos-theme-\(album.id.title)")
                }
            }
            .padding(.horizontal, 16)
        }
        .accessibilityIdentifier("photos-theme-row")
    }

    private var settingsSheet: some View {
        SettingsSheetHost(onClose: { showsSettings = false }) {
            SettingsView(
                settings: settings,
                detectionAccuracySample: detectionAccuracySample,
                highResolutionRecoverySample: highResolutionRecoverySample,
                hasPhotoAccess: hasPhotoAccess,
                isScanning: isScanning,
                albumState: albumState,
                canUpdatePhotoLibraryAlbum: scan.hasPreliminaryResult
                    && scan.displayedCatCount > 0,
                requestPhotoAccess: requestPhotoAccess,
                updatePhotoLibraryAlbum: updateAlbum,
                savePhotoSettings: savePhotoSettings,
                saveDetectionSettings: saveDetectionSettings,
                saveLifeReference: saveLifeReference,
                rescan: rescan,
                excludedCatPhotos: excludedCatPhotos,
                photoSourceAlbums: photoSourceAlbums,
                photoSourceStatus: photoSourceStatus,
                isLimitedAccess: isLimitedAccess,
                chooseMorePhotos: chooseMorePhotos,
                restoreCatCandidates: restoreCatCandidates,
                selectPhotoSourceAlbum: selectPhotoSourceAlbum,
                refreshPhotoSourceAlbums: refreshPhotoSourceAlbums,
                exportJSON: exportJSON,
                catProfilesPresentation: catProfilesPresentation,
                catProfilesActions: catProfilesActions,
                privateWindowDisplayName: privateWindowDisplayName,
                showWidgetPlacementGuide: {
                    replaysWidgetGuideAfterSettingsDismiss = true
                    showsSettings = false
                }
            )
        }
        .environment(\.onboardingReplayPhotos, onboardingReplayPhotos)
    }

    private var onboardingReplayPhotos: [PhotoPresentation] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent,
              photoSourceStatus != .unavailable, !savedPhotoStateReadFailed else { return [] }
        let excluded = excludedCatCandidateIdentifiers
        let received = receivedPhotoIdentifiers
        return Array(catPhotos.lazy.filter {
            !excluded.contains($0.localIdentifier) && !received.contains($0.localIdentifier)
        }.prefix(9))
    }

    @ViewBuilder
    private func photosDestination(for route: PhotosRoute) -> some View {
        switch route {
        case let .photo(localIdentifier):
            detailView(for: localIdentifier)
        case let .collectionPhoto(localIdentifier):
            collectionDetailView(for: localIdentifier)
                .onDisappear {
                    // The grid saves its top visible row while scrolling. If
                    // a lower visible photo is opened, returning to that old
                    // top row can hide the photo that was just viewed. Restore
                    // after the pop rather than before its layout transition.
                    PhotoLibraryReadingPosition.returnToOpenedPhoto(
                        PhotoLibraryGridRow.identifier(containing: localIdentifier, in: photoLibraryCatPhotos),
                        section: photoLibraryPositionKey
                    )
                    if photosPath.isEmpty {
                        // A retained native scroll view can keep its final offset even
                        // when the saved/bound row ID is unchanged. Recreate only the
                        // root collection, after saving the exact return row.
                        photoLibraryRevision &+= 1
                        PhotoLibraryReadingPosition.diagnose("rebuild returned collection \(photoLibraryPositionKey) revision=\(photoLibraryRevision)")
                    }
                }
        case .unavailableWidgetPhoto:
            ContentUnavailableView {
                Label("この写真は開けません", systemImage: "photo")
                    .accessibilityIdentifier("unavailable-widget-photo")
            } description: {
                Text("設定の「写真の表示と整理」で、出す写真を確かめてください。")
            } actions: {
                Button {
                    photosPath = NavigationPath()
                } label: {
                    Text("写真を見る").frame(minHeight: 44)
                }
                .accessibilityIdentifier("unavailable-widget-open-photos")
            }
            .navigationTitle("写真")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func detailView(for localIdentifier: String) -> some View {
        photoDetail(for: localIdentifier,
                    shownAt: widgetOpenedPhotoIdentifier == localIdentifier ? widgetShownAt : nil,
                    openedFromWidget: widgetOpenedPhotoIdentifier == localIdentifier,
                    libraryContext: widgetOpenedPhotoIdentifier != localIdentifier)
    }

    @ViewBuilder
    func widgetPhotoDestination(for localIdentifier: String, shownAt: Date?) -> some View {
        // AppRoot calls this destination directly, outside MainTabView.body.
        // The installed host must own presentation state and supply the same
        // related-photo actions as the in-app browser.
        PhotoRelatedAlbumsHost(relatedAlbums: relatedAlbums, sheet: relatedAlbumsSheet) { openRelatedAlbum in
            if hasPhotoAccess,
               catPhotos.contains(where: { $0.localIdentifier == localIdentifier }),
               !excludedCatCandidateIdentifiers.contains(localIdentifier) {
                photoDetail(for: localIdentifier, shownAt: shownAt, openedFromWidget: true,
                            openRelatedAlbumOverride: openRelatedAlbum)
            } else {
                ContentUnavailableView("この写真は開けません", systemImage: "photo",
                                       description: Text("写真へのアクセスと、設定の「写真の表示と整理」を確かめてください。"))
                    .accessibilityIdentifier("unavailable-widget-photo")
            }
        }
        .id(localIdentifier)
    }

    @ViewBuilder
    func firstRunPhotoDestination(for localIdentifier: String) -> some View {
        PhotoRelatedAlbumsHost(relatedAlbums: relatedAlbums, sheet: relatedAlbumsSheet) { openRelatedAlbum in
            if hasPhotoAccess, photoPresentationVersion.canPresent,
               photoSourceStatus != .unavailable,
               catPhotos.contains(where: { $0.localIdentifier == localIdentifier }),
               !excludedCatCandidateIdentifiers.contains(localIdentifier) {
                photoDetail(for: localIdentifier, shownAt: nil, openedFromWidget: false,
                            mayAskForReview: false, openRelatedAlbumOverride: openRelatedAlbum)
            } else {
                ContentUnavailableView("この写真は開けません", systemImage: "photo",
                                       description: Text("写真へのアクセスと、設定の「写真の表示と整理」を確かめてください。"))
                    .accessibilityIdentifier("unavailable-first-run-photo")
            }
        }
        .id(localIdentifier)
    }

    private func relatedAlbumsSheet(for route: PhotoRediscoveryRoute) -> some View {
        PhotoRelatedAlbumsSheet(
            root: route,
            relatedAlbums: relatedAlbums,
            albumDestination: { AnyView(albumDestination(for: $0, defaultScope: .everyone)) },
            relatedDestination: { AnyView(photoRediscoveryDestination(for: $0)) }
        )
    }

    /// The first Plus offer (11/10, FirstPlusOfferPolicy): once, on a later
    /// opening than the one that ended the first run, after a cloudy window
    /// was cleared or from the next day, with a Widget placed. Never over
    /// another screen, never in a launch that asked for a review. Reads only,
    /// until it shows.
    @MainActor
    private func offerFirstPlusIfDue() async {
        let defaults = UserDefaults.standard
        // Cheap checks first; nothing is read from disk for most openings.
        guard Version1.isOn, PlusOfferAvailability.isConfigured, !membershipAccess.hasPersonalPlus(),
              !defaults.bool(forKey: FirstPlusOfferPolicy.shownKey),
              !FirstPlusOfferPolicy.promptedThisLaunch else { return }
        // This view shows only once the first run has ended. A first run that
        // ended before every path counted (11/12) counts from this opening,
        // so the offer can come on a later one.
        guard let dueSince = FirstPlusOfferPolicy.dueSince(defaults: defaults) else {
            FirstPlusOfferPolicy.noteFirstRunEnded(defaults: defaults)
            return
        }
        // Let an opening from the Widget or a link settle first.
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled, scenePhase == .active else { return }
        let presented = widgetOpenedPhotoIdentifier != nil || deepLinkedPhotoIdentifier != nil
            || deepLinkedFamilyWindowIsPresented || showsSettings || showcaseSession != nil
            || relatedPhotoRoute != nil || Self.isPresentingOverApp
        let cleared = await Task.detached(priority: .utility) {
            CloudyWindowStore.shared.hasRevealedAnyWindow()
        }.value
        let placed = await UsageCounter.anyWidgetPlaced() == true
        guard !Task.isCancelled, FirstPlusOfferPolicy.isDue(
            dueSince: dueSince, shown: defaults.bool(forKey: FirstPlusOfferPolicy.shownKey),
            activeSince: FirstPlusOfferPolicy.activeSince, now: .now,
            hasClearedCloudyWindow: cleared, plusIsOffered: true, widgetPlaced: placed,
            promptedThisLaunch: FirstPlusOfferPolicy.promptedThisLaunch,
            otherScreenPresented: presented) else { return }
        FirstPlusOfferPolicy.promptedThisLaunch = true
        FirstPlusOfferPolicy.noteShown(defaults: defaults)
        // 11/22 (④): with no work to open yet, the works' row goes last.
        firstPlusOfferHasWork = !albumMonthlyWindowLetters.isEmpty
        showsFirstPlusOffer = true
    }

    /// A sheet, cover, alert or the Widget's photo is up over the app.
    @MainActor
    private static var isPresentingOverApp: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
    }

    /// A cat photo opened (not during onboarding, not with an offer or an
    /// error on screen): Apple's review prompt once the widget is set up and
    /// the app was used on 3 days (ReviewPromptPolicy). Reads only, until it asks.
    @MainActor
    private func askForReviewAfterPhotoIfDue() async {
        let defaults = UserDefaults.standard
        let firstThisSession = !Self.reviewPhotoOpenedThisSession
        Self.reviewPhotoOpenedThisSession = true
        var usedDays = defaults.stringArray(forKey: ReviewPromptPolicy.usedDaysKey) ?? []
        // 12/25: a day the cloudy window was cleared in the Widget counts too
        // (that tap does not open the app). Read once a launch at most, and
        // only while the app's own days are short and nothing was asked yet.
        if Version1.isOn, firstThisSession, Set(usedDays).count < ReviewPromptPolicy.requiredDays,
           !defaults.bool(forKey: ReviewPromptPolicy.askedAfterPhotoKey),
           !defaults.bool(forKey: ReviewPromptPolicy.askedAfterMonthlyBookKey) {
            let cleared = await Task.detached(priority: .utility) {
                CloudyWindowStore.shared.clearedTimes()
            }.value
            usedDays = ReviewPromptPolicy.usedDays(usedDays, clearedAt: cleared)
        }
        guard Version1.isOn,
              ReviewPromptPolicy.mayAskAfterPhoto(
                usedDays: usedDays,
                widgetPlaced: true,  // WidgetKit is asked last, only when the rest holds.
                onboardingDone: !OnboardingPresentationPersistence.requiresPresentation(
                    completedVersion: defaults.integer(forKey: OnboardingPresentationPersistence.completedVersionKey)),
                askedAfterPhoto: defaults.bool(forKey: ReviewPromptPolicy.askedAfterPhotoKey),
                askedAfterMonthlyBook: defaults.bool(forKey: ReviewPromptPolicy.askedAfterMonthlyBookKey),
                // The first Plus offer and the review never share a launch (11/10).
                askedThisSession: !firstThisSession || FirstPlusOfferPolicy.promptedThisLaunch),
              await UsageCounter.anyWidgetPlaced() == true else { return }
        // Let the photo be seen first; leaving it within that time asks nothing.
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled, !FirstPlusOfferPolicy.promptedThisLaunch else { return }
        FirstPlusOfferPolicy.promptedThisLaunch = true
        defaults.set(true, forKey: ReviewPromptPolicy.askedAfterPhotoKey)
        requestReview()
    }

    @ViewBuilder
    private func photoDetail(for localIdentifier: String, shownAt: Date?,
                             openedFromWidget: Bool, fromNote: Bool = false, libraryContext: Bool = false,
                             mayAskForReview: Bool = true,
                             openRelatedAlbumOverride: OpenPhotoRelatedAlbum? = nil) -> some View {
        if hasPhotoAccess, photoPresentationVersion.canPresent,
           fromNote || photoSourceStatus != .unavailable,
           !libraryContext || photoLibraryIncludes(localIdentifier),
           let initialPhoto = (fromNote ? memoryNotePhotos : catPhotos).first(where: { $0.localIdentifier == localIdentifier }) {
            PhotoBrowserView(
                // A proposed photo and a Widget tap are one-photo entry points.
                // The grid uses a separate route whose browser can page through
                // the detected cat-photo collection.
                photos: [initialPhoto],
                libraryPhotos: libraryContext ? photoLibraryBrowserPhotos : scopedCatPhotos(for: .everyone),
                initialPhoto: initialPhoto,
                widgetShownAt: shownAt,
                showsWidgetTiming: openedFromWidget,
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: { identifiers in
                    Task { await excludeFromCatCandidates(identifiers) }
                },
                restoreCatCandidates: { identifiers in
                    Task { await restoreCatCandidates(identifiers) }
                },
                profiles: catProfilesPresentation.profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: { values in
                    await catProfilesActions.replacePhotoAssignments(values)
                },
                fromCloudyWidget: openedFromWidget && CloudyWindowStore.shared.configuration().enabled,
                legacyBirthday: settings.catLifeReference?.kind == .birthday ? settings.catLifeReference?.date.date() : nil
            )
            .environment(\.photoRediscoveryScope, libraryContext ? photoLibraryRediscoveryScope : .everyone)
            .environment(\.photoRediscoveryEnabled, !libraryContext || permitsPhotoLibraryRediscovery)
            .environment(\.photoRelatedAlbums, libraryContext ? photoLibraryRelatedAlbums : relatedAlbums)
            // The nearest environment wins. Direct destinations must use their
            // installed host's state, not MainTabView.body's unrelated state.
            .environment(\.openPhotoRelatedAlbum, openRelatedAlbumOverride
                ?? (libraryContext ? openPhotoLibraryRelatedAlbum : { relatedPhotoUsesLibraryScope = false; relatedPhotoRoute = $0 }))
            .task { if mayAskForReview { await askForReviewAfterPhotoIfDue() } }
            .id(photoPresentationVersion.sourceResolutionRevision)
        } else {
            unavailablePersonalPhotoView
        }
    }

    /// Related albums use today's permission/source/explicit-assignment state,
    /// never a Widget snapshot or inferred identity. A link must lead beyond
    /// the current photo to be useful.
    private func relatedAlbums(
        for localIdentifier: String, scope: CatProfileScopePresentation
    ) -> [PhotoRelatedAlbumLink] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent,
              photoSourceStatus != .unavailable else { return [] }
        if relatedPhotoUsesLibraryScope {
            guard permitsPhotoLibraryRediscovery,
                  scope == photoLibraryRediscoveryScope else { return [] }
        }
        let photos = scopedCatPhotos(for: scope)
        guard photos.contains(where: { $0.localIdentifier == localIdentifier }) else { return [] }
        let albums = CuratedAlbumBuilder().sections(
            from: photos, lifeReference: nil, includesGrowth: false
        ).flatMap(\.albums).filter { album in
            album.photos.contains { $0.localIdentifier == localIdentifier }
                && album.photos.contains { $0.localIdentifier != localIdentifier }
        }
        func route(for albumID: CuratedAlbumID) -> AlbumRoute {
            if case let .profile(identifier) = scope {
                return .catAlbum(profileIdentifier: identifier, album: albumID)
            }
            return .album(albumID)
        }
        var links: [PhotoRelatedAlbumLink] = albums.compactMap { album in
            switch album.id {
            case .closeUp, .together, .multipleCats, .outing, .catDay, .nationalCatDay, .internationalCatDay:
                return PhotoRelatedAlbumLink(
                    group: .theme, title: album.title, route: route(for: album.id),
                    accessibilityIdentifier: "photo-related-theme-\(album.id.logKey)"
                )
            default:
                return nil
            }
        }
        let assigned = assignmentsByPhotoIdentifier[localIdentifier] ?? []
        for profile in catProfilesPresentation.profiles where assigned.contains(profile.identifier) {
            // A photo containing several cats must not silently widen a
            // browser that the person already filtered to one of them.
            if case let .profile(identifier) = scope, identifier != profile.identifier { continue }
            let catPhotos = scopedCatPhotos(for: .profile(profile.identifier))
            guard catPhotos.contains(where: { $0.localIdentifier == localIdentifier }),
                  catPhotos.contains(where: { $0.localIdentifier != localIdentifier }) else { continue }
            links.append(PhotoRelatedAlbumLink(
                group: .cat, title: profile.displayName,
                route: .catAlbum(profileIdentifier: profile.identifier, album: .allCatPhotos),
                accessibilityIdentifier: "photo-related-cat-\(profile.identifier)"
            ))
        }
        for album in albums {
            guard case .calendarYear = album.id else { continue }
            links.append(PhotoRelatedAlbumLink(
                group: .year, title: album.title, route: route(for: album.id),
                accessibilityIdentifier: "photo-related-year-\(album.id.logKey)"
            ))
        }
        return links
    }

    @ViewBuilder
    private func photoRediscoveryDestination(for route: PhotoRediscoveryRoute) -> some View {
        switch route {
        case let .day(context):
            DayPhotosView(date: context.date, photos: currentDayPhotos(context), navigationContext: context)
        case let .dayPhoto(context, localIdentifier):
            let photos = currentDayPhotos(context)
            if let initialPhoto = photos.first(where: { $0.localIdentifier == localIdentifier }) {
                PhotoBrowserView(
                    photos: photos, libraryPhotos: browserLibraryPhotos(for: context.scope),
                    initialPhoto: initialPhoto, widgetShownAt: nil, showsWidgetTiming: false,
                    setMemorySaved: setMemorySaved,
                    exportMemoryPhoto: exportMemoryPhoto,
                    excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                    excludeFromCatCandidates: { identifiers in
                        Task { await excludeFromCatCandidates(identifiers) }
                    },
                    restoreCatCandidates: { identifiers in
                        Task { await restoreCatCandidates(identifiers) }
                    },
                    profiles: catProfilesPresentation.profiles,
                    assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                    replaceProfileAssignments: { values in
                        await catProfilesActions.replacePhotoAssignments(values)
                    },
                    dayCollectionDate: context.date
                )
                .environment(\.photoRediscoveryScope, context.scope)
            } else {
                unavailableRediscoveryView
            }
        case let .album(sourcePhotoIdentifier, scope, album):
            if relatedAlbums(for: sourcePhotoIdentifier, scope: scope).contains(where: { $0.route == album }) {
                albumDestination(for: album, defaultScope: scope)
            } else {
                unavailableRediscoveryView
            }
        }
    }

    private func currentDayPhotos(_ context: PhotoRediscoveryDay) -> [PhotoPresentation] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent,
              photoSourceStatus != .unavailable else { return [] }
        if relatedPhotoUsesLibraryScope {
            guard permitsPhotoLibraryRediscovery,
                  context.scope == photoLibraryRediscoveryScope else { return [] }
        }
        var seen = Set<String>()
        return browserLibraryPhotos(for: context.scope).filter { photo in
            guard let date = photo.creationDate,
                  !excludedCatCandidateIdentifiers.contains(photo.localIdentifier),
                  Calendar.current.isDate(date, inSameDayAs: context.date) else { return false }
            return seen.insert(photo.localIdentifier).inserted
        }.sorted {
            if $0.creationDate == $1.creationDate { return $0.localIdentifier < $1.localIdentifier }
            return ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast)
        }
    }

    private var unavailableRediscoveryView: some View {
        ContentUnavailableView("続きの写真を開けません", systemImage: "photo.on.rectangle",
                               description: Text("表示する写真や猫が変わりました。前の画面から選び直してください。"))
            .navigationTitle("写真")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("photo-rediscovery-unavailable")
    }

    @ViewBuilder
    private func collectionDetailView(for localIdentifier: String) -> some View {
        if hasPhotoAccess, photoPresentationVersion.canPresent,
           photoSourceStatus != .unavailable,
           let initialPhoto = photoLibraryCatPhotos.first(where: { $0.localIdentifier == localIdentifier }) {
            PhotoBrowserView(
                photos: photoLibraryCatPhotos,
                libraryPhotos: photoLibraryBrowserPhotos,
                initialPhoto: initialPhoto,
                widgetShownAt: nil,
                showsWidgetTiming: false,
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: { identifiers in
                    Task { await excludeFromCatCandidates(identifiers) }
                },
                restoreCatCandidates: { identifiers in
                    Task { await restoreCatCandidates(identifiers) }
                },
                profiles: catProfilesPresentation.profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: { values in
                    await catProfilesActions.replacePhotoAssignments(values)
                }
            )
            .environment(\.photoRediscoveryScope, photoLibraryRediscoveryScope)
            .environment(\.photoRediscoveryEnabled, permitsPhotoLibraryRediscovery)
            .environment(\.photoRelatedAlbums, photoLibraryRelatedAlbums)
            .environment(\.openPhotoRelatedAlbum, openPhotoLibraryRelatedAlbum)
            .id(photoPresentationVersion.sourceResolutionRevision)
        } else {
            unavailablePersonalPhotoView
        }
    }

    @ViewBuilder
    private func memoryDetailView(for localIdentifier: String, libraryContext: Bool = false) -> some View {
        if hasPhotoAccess, photoPresentationVersion.canPresent,
           !libraryContext || photoLibraryIncludes(localIdentifier),
           (readablePhotoIdentifiers?.contains(localIdentifier)
            ?? (likedPhotos + libraryPhotos).contains { $0.localIdentifier == localIdentifier }) {
            let initialPhoto = photo(for: localIdentifier)
            PhotoBrowserView(
                photos: libraryContext ? photoLibraryLikedPhotos : likedPhotos,
                libraryPhotos: libraryContext ? photoLibraryBrowserPhotos : scopedCatPhotos(for: .everyone),
                initialPhoto: initialPhoto,
                widgetShownAt: nil,
                showsWidgetTiming: false,
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: { identifiers in
                    Task { await excludeFromCatCandidates(identifiers) }
                },
                restoreCatCandidates: { identifiers in
                    Task { await restoreCatCandidates(identifiers) }
                },
                profiles: catProfilesPresentation.profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: { values in
                    await catProfilesActions.replacePhotoAssignments(values)
                }
            )
            .environment(\.photoRediscoveryScope, libraryContext ? photoLibraryRediscoveryScope : .everyone)
            .environment(\.photoRediscoveryEnabled, !libraryContext || permitsPhotoLibraryRediscovery)
            .environment(\.photoRelatedAlbums, libraryContext ? photoLibraryRelatedAlbums : relatedAlbums)
            .environment(\.openPhotoRelatedAlbum, libraryContext ? openPhotoLibraryRelatedAlbum : { relatedPhotoUsesLibraryScope = false; relatedPhotoRoute = $0 })
            .id(photoPresentationVersion.sourceResolutionRevision)
        } else {
            unavailablePersonalPhotoView
        }
    }

    private var unavailablePersonalPhotoView: some View {
        ContentUnavailableView("この写真は開けません", systemImage: "photo",
            description: Text("写真へのアクセスか、表示する写真の設定が変わりました。前の画面から選び直してください。"))
            .navigationTitle("写真")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("personal-photo-unavailable")
    }

    private func albumsView(
        scope: CatProfileScopePresentation = .everyone,
        showsReflectionArchive: Bool = false,
        showsHighlightArchive: Bool = false,
        openPhotosOverride: (() -> Void)? = nil
    ) -> LikedPhotosView {
        let profile: CatProfilePresentation?
        if case let .profile(identifier) = scope {
            profile = catProfilesPresentation.profile(identifier: identifier)
        } else {
            profile = nil
        }
        return LikedPhotosView(
            photos: likedPhotos,
            hasPhotoAccess: hasPhotoAccess,
            isPhotoSourceUnavailable: photoSourceStatus == .unavailable,
            monthlyWindowCollection: scope == .everyone ? currentMonthlyWindowCollection : nil,
            latestMonthlyWindowIsUnread: scope == .everyone && latestMonthlyWindowIsUnread,
            latestSeasonalMovieIsNew: scope == .everyone && latestSeasonalMovieIsNew,
            seasonalMovies: scope == .everyone ? currentSeasonalMovieRecords : [],
            exportPhotoBook: exportPhotoBook,
            openPhotos: openPhotosOverride ?? {
                photoLibrarySelection.select(.all)
                photosPath = NavigationPath()
                selectedTab = .photos
            },
            recoverPhotoSource: {
                openPhotosOverride?()
                photoLibrarySelection.select(.all)
                photosPath = NavigationPath()
                selectedTab = .photos
            },
            albumSections: scope == .everyone
                ? currentHouseholdAlbumCatalog?.sections ?? []
                : curatedAlbumSections(for: scope),
            preparedHighlights: scope == .everyone ? currentHouseholdAlbumCatalog?.highlights ?? [] : nil,
            isPreparingAlbums: scope == .everyone
                && householdAlbumCatalogKey.access.canBuild && currentHouseholdAlbumCatalog == nil,
            albumScan: scan,
            albumProfiles: catProfilesPresentation.profiles,
            albumOptions: catProfilesPresentation.photoAlbumOptions,
            albumProfileActions: catProfilesActions,
            albumScope: .constant(scope),
            showSettings: {
                showsSettings = true
            },
            showsReflectionArchive: showsReflectionArchive,
            showsHighlightArchive: showsHighlightArchive,
            referenceDate: albumHighlightsReferenceDate,
            isCatDetail: scope != .everyone,
            navigationTitleOverride: profile.map { String(format: NSLocalizedString("%@のアルバム", comment: ""), $0.displayName) },
            memoryNoteStore: memoStore
        )
    }

    @ViewBuilder
    private func albumCatalogDestination(for route: AlbumCatalogRoute) -> some View {
        switch route {
        case .months:
            albumsView().periodArchive(showsMovies: false)
                .membershipFeature(.browseAlbums, hasContent: hasAutomaticAlbumContent)
        case .movies:
            albumsView().periodArchive(showsMovies: true)
                .membershipFeature(.browseAlbums, hasContent: hasAutomaticAlbumContent)
        case .cats:
            albumsView().catArchive
                .membershipFeature(.browseAlbums, hasContent: hasAutomaticAlbumContent)
        case let .years(profileIdentifier):
            AlbumScopedContent(
                profiles: catProfilesPresentation.profiles,
                initialScope: profileIdentifier.map(CatProfileScopePresentation.profile) ?? .everyone
            ) { scope in
                AlbumView(
                    sections: calendarAlbumSections(for: scope),
                    scan: scan,
                    profiles: catProfilesPresentation.profiles,
                    photoAlbumOptions: catProfilesPresentation.photoAlbumOptions,
                    profileActions: catProfilesActions,
                    selectedScope: .constant(scope),
                    showsAllPhotos: false, isEmbedded: true, showsProfilePicker: false
                ).yearArchive
            }
            .membershipFeature(.browseAlbums, hasContent: hasAutomaticAlbumContent)
        }
    }

    @ViewBuilder
    private func memoriesDestination(for route: MemoriesRoute, libraryContext: Bool = false) -> some View {
        switch route {
        case .memoryNotes:
            PhotoMemoryNotesListView(photos: memoryNotePhotos, store: memoStore,
                                     currentPhotoAssignments: currentPhotoLibraryAssignments,
                                     registeredProfileIdentifiers: photoLibraryRegisteredIdentifiers,
                                     currentProfileNames: currentPhotoLibraryProfileNames) {
                photoLibrarySelection.select(.all)
                photosPath = NavigationPath()
                selectedTab = .photos
            }
        case let .memoryNote(identifier):
            PhotoMemoryNoteDetailView(recordID: identifier, photos: memoryNotePhotos, store: memoStore)
        case let .memoryNotePhoto(identifier):
            PhotoMemoryNotePhotoDestination(recordID: identifier, photos: memoryNotePhotos, store: memoStore) { photo in
                photoDetail(for: photo.localIdentifier, shownAt: nil, openedFromWidget: false, fromNote: true, libraryContext: libraryContext)
            }
        case .favorites:
            SavedMemoriesGalleryView(
                photos: likedPhotos, startsInExportMode: false,
                receivedPhotoIdentifiers: receivedPhotoIdentifiers,
                                    ownCatPhotoIdentifiers: Set(currentPhotoLibraryAssignments.compactMap { $0.value.isEmpty ? nil : $0.key }),
                                    receivedPhotoSourceLabels: receivedPhotoSourceLabels,
                                    exportPhotoBook: exportPhotoBook
            )
        case .reflectionsArchive:
            albumsView(showsReflectionArchive: true)
        case let .catAlbums(identifier):
            catAlbumsDestination(identifier, showsHighlightArchive: false)
        case let .catHighlight(identifier, snapshot):
            highlightDestination(snapshot, scope: .profile(identifier))
        case let .highlight(snapshot):
            highlightDestination(snapshot)
        case let .photo(localIdentifier):
            memoryDetailView(for: localIdentifier, libraryContext: libraryContext)
        case let .seasonalMovie(periodID):
            seasonalMovieDestination(periodID)
        case let .monthlyWindow(snapshot):
            MonthlyWindowView(
                presentation: refreshedMonthlyWindow(snapshot),
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                libraryPhotos: scopedCatPhotos(for: .everyone),
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: { identifiers in
                    Task { await excludeFromCatCandidates(identifiers) }
                },
                restoreCatCandidates: { identifiers in
                    Task { await restoreCatCandidates(identifiers) }
                },
                profiles: catProfilesPresentation.profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: { values in
                    await catProfilesActions.replacePhotoAssignments(values)
                }
            )
            .onAppear {
                if !refreshedMonthlyWindow(snapshot).photos.isEmpty {
                    markMonthlyWindowReadIfLatest(snapshot)
                }
            }
            .growingSummaryFeature(.monthlySummary(month: snapshot.monthNumber),
                                   hasContent: !refreshedMonthlyWindow(snapshot).photos.isEmpty, arrival: snapshot.workArrivalDate)
        }
    }

    @ViewBuilder
    private func catAlbumsDestination(_ identifier: String, showsHighlightArchive: Bool) -> some View {
        if catProfilesPresentation.profile(identifier: identifier) != nil {
            albumsView(scope: .profile(identifier), showsHighlightArchive: showsHighlightArchive)
        } else {
            ContentUnavailableView("この猫のアルバムを開けません", systemImage: "cat",
                description: Text("猫の名前や写真が変わりました。アルバムから選び直してください。"))
        }
    }

    @ViewBuilder
    private func highlightDestination(
        _ snapshot: AlbumHighlightPresentation,
        scope: CatProfileScopePresentation = .everyone
    ) -> some View {
        // Resolve saved route identifiers against the current, scoped library.
        // Permission changes, exclusions and changed cat scopes cannot restore
        // stale photos merely because they were in an earlier preview.
        let current = curatedAlbum(for: snapshot.sourceAlbumID, scope: scope)?.photos ?? []
        let currentByID = Dictionary(current.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let photos = hasPhotoAccess ? snapshot.photos.compactMap { currentByID[$0.localIdentifier] } : []
        if let first = photos.first {
            PhotoBrowserView(
                photos: photos, libraryPhotos: browserLibraryPhotos(for: scope), initialPhoto: first,
                widgetShownAt: nil, showsWidgetTiming: false,
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: { identifiers in
                    Task { await excludeFromCatCandidates(identifiers) }
                },
                restoreCatCandidates: { identifiers in
                    Task { await restoreCatCandidates(identifiers) }
                },
                profiles: catProfilesPresentation.profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: { values in
                    await catProfilesActions.replacePhotoAssignments(values)
                }
            )
            .environment(\.photoRediscoveryScope, scope)
            .onAppear {
                AlbumHighlightRecommendationStore.shared.markOpened(snapshot.id, scopeKey: scope.id, on: Date())
            }
        } else {
            missingAlbumView
        }
    }

    @ViewBuilder
    private func seasonalMovieDestination(
        _ periodID: SeasonalMoviePeriodID
    ) -> some View {
        if let presentation = currentSeasonalMovieRecords.first(where: { $0.periodID == periodID })?.effectivePresentation {
            SeasonalMovieView(
                presentation: presentation,
                setSceneExcluded: { identifier, excluded in
                    // 11/20: a scene whose photo was deleted may go below
                    // the eight-scene floor (SeasonalMovieArchiveStore).
                    let photoIsMissing = excluded && PHAsset.fetchAssets(
                        withLocalIdentifiers: [identifier], options: nil
                    ).count == 0
                    let updated = try await seasonalMovieArchive.setSceneExcluded(
                        identifier,
                        excluded: excluded,
                        in: periodID,
                        photoIsMissing: photoIsMissing
                    )
                    if seasonalMovie.map({
                        SeasonalMoviePeriodID(presentation: $0)
                    }) == periodID {
                        seasonalMovie = updated
                    }
                    return currentSeasonalMovieRecords.first(where: { $0.periodID == periodID })?.effectivePresentation
                        ?? updated.replacingScenes([])
                },
                freezeRecipe: { reason in
                    try await seasonalMovieArchive.freeze(
                        periodID,
                        reason: reason
                    )
                }
            )
            .id(seasonalMovieArchiveAccessKey)
            .growingSummaryFeature(.monthlySummary(month: nil), hasContent: !presentation.scenes.isEmpty, arrival: presentation.quarterEnd)
        } else {
            ContentUnavailableView(
                NSLocalizedString("この季節のムービーを開けません", comment: ""),
                systemImage: "film.stack",
                description: Text("元の写真や動画が、このiPhoneに残っているか確かめてください。")
            )
        }
    }

    private var hasAutomaticAlbumContent: Bool {
        hasPhotoAccess && (currentHouseholdAlbumCatalog?.sections.contains(where: { $0.id != .all }) == true
            || currentMonthlyWindowCollection?.letters.isEmpty == false
            || !currentSeasonalMovieRecords.isEmpty)
    }

    @ViewBuilder
    private func albumDestination(
        for route: AlbumRoute,
        defaultScope: CatProfileScopePresentation
    ) -> some View {
        switch route {
        case let .album(albumID):
            albumDetail(for: albumID, scope: defaultScope)
        case let .photo(albumID, localIdentifier):
            albumPhotoDetail(for: albumID, localIdentifier: localIdentifier, scope: defaultScope)
        case let .catAlbum(profileIdentifier, albumID):
            albumDetail(for: albumID, scope: .profile(profileIdentifier))
        case let .catPhoto(profileIdentifier, albumID, localIdentifier):
            albumPhotoDetail(for: albumID, localIdentifier: localIdentifier, scope: .profile(profileIdentifier))
        }
    }

    @ViewBuilder
    private func albumDetail(
        for albumID: CuratedAlbumID, scope: CatProfileScopePresentation
    ) -> some View {
        AlbumScopedContent(profiles: catProfilesPresentation.profiles, initialScope: scope) { selectedScope in
            albumDetailContent(
                for: comparisonAlbumID(albumID, scope: selectedScope), scope: selectedScope
            )
            .environment(\.photoRediscoveryScope, selectedScope)
            .membershipFeature(.browseAlbums,
                hasContent: curatedAlbum(for: comparisonAlbumID(albumID, scope: selectedScope), scope: selectedScope)?.photos.isEmpty == false)
        }
    }

    @ViewBuilder
    private func albumDetailContent(
        for albumID: CuratedAlbumID, scope: CatProfileScopePresentation
    ) -> some View {
        if let album = curatedAlbum(for: albumID, scope: scope) {
            if albumID.isGrowthComparison {
                GrowthAlbumDetailView(
                    album: album,
                    sourcePhotos: growthCandidatePhotos(for: albumID, scope: scope),
                    lifeReference: growthLifeReference(for: albumID, scope: scope),
                    setPhotoOverride: { period, photoIdentifier in
                        setGrowthPhotoOverride(photoIdentifier, albumID: albumID,
                                               period: period, scope: scope)
                    },
                    albumOpened: albumOpened,
                    excludeFromCatCandidates: { identifiers in
                        Task { await excludeFromCatCandidates(identifiers) }
                    },
                    profiles: catProfilesPresentation.profiles,
                    assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                    replaceProfileAssignments: { values in
                        await catProfilesActions.replacePhotoAssignments(values)
                    },
                    profileIdentifier: profileIdentifier(for: scope)
                )
            } else {
                CuratedAlbumDetailView(
                    album: album,
                    albumOpened: albumOpened,
                    excludeFromCatCandidates: { identifiers in
                        Task { await excludeFromCatCandidates(identifiers) }
                    },
                    profiles: catProfilesPresentation.profiles,
                    assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                    replaceProfileAssignments: { values in
                        await catProfilesActions.replacePhotoAssignments(values)
                    },
                    profileIdentifier: profileIdentifier(for: scope)
                )
            }
        } else {
            ContentUnavailableView {
                Label(albumID.isGrowthComparison ? NSLocalizedString("比較できる写真がまだありません", comment: "") : NSLocalizedString("この範囲の写真はありません", comment: ""),
                      systemImage: albumID.isGrowthComparison ? "rectangle.split.2x1" : "photo.on.rectangle")
            } description: {
                if albumID.isGrowthComparison {
                    Text("違う時期の写真がそろうと表示します。")
                }
            }
            .navigationTitle(albumID.title)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("album-scope-empty")
        }
    }

    private func comparisonAlbumID(
        _ albumID: CuratedAlbumID, scope: CatProfileScopePresentation
    ) -> CuratedAlbumID {
        guard albumID.isGrowthComparison else { return albumID }
        return scope == .everyone ? .householdGrowth : .growth
    }

    @ViewBuilder
    private func albumPhotoDetail(
        for albumID: CuratedAlbumID,
        localIdentifier: String,
        scope: CatProfileScopePresentation
    ) -> some View {
        if let album = curatedAlbum(for: albumID, scope: scope),
           let initialPhoto = album.photos.first(where: { $0.localIdentifier == localIdentifier }) {
            PhotoBrowserView(
                photos: album.photos,
                libraryPhotos: browserLibraryPhotos(for: scope),
                initialPhoto: initialPhoto,
                widgetShownAt: nil, showsWidgetTiming: false,
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: { identifiers in
                    Task { await excludeFromCatCandidates(identifiers) }
                },
                restoreCatCandidates: { identifiers in
                    Task { await restoreCatCandidates(identifiers) }
                },
                profiles: catProfilesPresentation.profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: { values in
                    await catProfilesActions.replacePhotoAssignments(values)
                }
            )
            .environment(\.photoRediscoveryScope, scope)
        } else {
            missingAlbumView
        }
    }

    private var albumEligibleCatPhotos: [PhotoPresentation] {
        let assigned = Set(currentPhotoLibraryAssignments.compactMap { $0.value.isEmpty ? nil : $0.key })
        var seen = Set<String>()
        // Explicit cat selection also admits an imported photo before a scan
        // detects a cat. Clearing that selection removes only derived entries.
        guard !savedPhotoStateReadFailed else { return [] }
        let explicitlyAssignedImports = profileAlbumPhotos.values.flatMap { $0 }.filter {
            receivedPhotoIdentifiers.contains($0.localIdentifier)
        }
        return (catPhotos + explicitlyAssignedImports).filter { photo in
            ReceivedPhotoAlbumPolicy.includes(isReceived: receivedPhotoIdentifiers.contains(photo.localIdentifier),
                hasExplicitCat: assigned.contains(photo.localIdentifier))
                && seen.insert(photo.localIdentifier).inserted
        }
    }

    /// 11/21: what the album's works, covers and arrivals draw from: own
    /// photos (albumEligibleCatPhotos) without the photos the person took out
    /// of the cats (the built letters were already refreshed without them).
    private var albumWorkPhotos: [PhotoPresentation] {
        let excluded = excludedCatCandidateIdentifiers
        let photos = albumEligibleCatPhotos
        return excluded.isEmpty ? photos : photos.filter { !excluded.contains($0.localIdentifier) }
    }

    private var householdAlbumAccessKey: HouseholdAlbumCatalogAccessKey {
        let sourceAlbumIdentifier: String?
        if case let .selected(album) = photoSourceStatus { sourceAlbumIdentifier = album.localIdentifier }
        else { sourceAlbumIdentifier = nil }
        return HouseholdAlbumCatalogAccessKey(
            canBuild: hasPhotoAccess && photoPresentationVersion.canPresent
                && photoSourceStatus != .unavailable,
            isLimitedAccess: isLimitedAccess,
            analysisFingerprint: photoPresentationVersion.analysisFingerprint,
            curationMutationRevision: photoPresentationVersion.curationMutationRevision,
            identityMutationRevision: photoPresentationVersion.identityMutationRevision,
            sourceResolutionRevision: photoPresentationVersion.sourceResolutionRevision,
            removedPhotoRevision: photoPresentationVersion.removedPhotoRevision,
            sourceAlbumIdentifier: sourceAlbumIdentifier
        )
    }

    private var householdAlbumCatalogKey: HouseholdAlbumCatalogKey {
        let timeZone = TimeZone.current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return HouseholdAlbumCatalogKey(
            access: householdAlbumAccessKey,
            content: HouseholdAlbumCatalogContentKey(
                photoContentRevision: photoPresentationVersion.photoContentRevision,
                photoCount: albumEligibleCatPhotos.count,
                legacyLifeReference: settings.catLifeReference,
                growthPhotoOverridesJSON: growthPhotoOverridesJSON,
                referenceDay: calendar.startOfDay(for: albumHighlightsReferenceDate),
                timeZoneIdentifier: timeZone.identifier,
            catDayRegion: Locale.current.region?.identifier ?? ""
            )
        )
    }

    private var currentHouseholdAlbumCatalog: PreparedHouseholdAlbumCatalog? {
        householdAlbumCatalog.catalog(for: householdAlbumCatalogKey.access)
    }

    @MainActor
    private func submitHouseholdAlbumCatalog() {
        let key = householdAlbumCatalogKey
        householdAlbumCatalog.submit(HouseholdAlbumCatalogRequest(
            key: key,
            input: HouseholdAlbumCatalogInput(
                photos: key.access.canBuild ? albumEligibleCatPhotos : [],
                excludedIdentifiers: key.access.canBuild ? excludedCatCandidateIdentifiers : [],
                lifeReference: catProfilesPresentation.profiles.isEmpty ? settings.catLifeReference : nil,
                growthPhotoOverridesJSON: growthPhotoOverridesJSON,
                referenceDate: albumHighlightsReferenceDate,
                timeZone: .current
            )
        ))
    }

    private func curatedAlbumSections(for scope: CatProfileScopePresentation) -> [CuratedAlbumSectionPresentation] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent else { return [] }
        if case let .profile(identifier) = scope,
           catProfilesPresentation.profile(identifier: identifier) == nil { return [] }
        let scopedPhotos = scopedCatPhotos(for: scope)
        let builder = CuratedAlbumBuilder()
        let includesScopedGrowth: Bool
        if scope == .everyone {
            includesScopedGrowth = false
        } else {
            includesScopedGrowth = catProfilesPresentation
                .timePolicy(for: scope)
                .showsGrowthComparison
        }
        let baseSections = builder.sections(
            from: scopedPhotos,
            lifeReference: scopedLifeReference(for: scope),
            includesGrowth: includesScopedGrowth
        )

        var sections = baseSections
        if scope == .everyone,
           let householdGrowth = HouseholdGrowthAlbumBuilder().album(
               from: scopedPhotos
           ) {
            if let timeIndex = sections.firstIndex(where: { $0.id == .time }) {
                sections[timeIndex] = CuratedAlbumSectionPresentation(
                    id: .time,
                    albums: [householdGrowth] + sections[timeIndex].albums
                )
            } else {
                sections.insert(
                    CuratedAlbumSectionPresentation(
                        id: .time,
                        albums: [householdGrowth]
                    ),
                    at: 0
                )
            }
        }
        return applyingGrowthPhotoOverrides(to: sections, scope: scope)
    }

    private func calendarAlbumSections(
        for scope: CatProfileScopePresentation
    ) -> [CuratedAlbumSectionPresentation] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent else { return [] }
        // Choosing a cat inside a year must keep that calendar year even when
        // the cat has a birthday/adoption date used by its growth comparison.
        return CuratedAlbumBuilder().sections(
            from: scopedCatPhotos(for: scope), lifeReference: nil, includesGrowth: false
        )
    }


    private var monthlyWindowCollectionKey: MonthlyWindowCollectionKey {
        let sourceAlbumIdentifier: String?
        let sourceIsAvailable: Bool
        switch photoSourceStatus {
        case .allLibrary:
            sourceAlbumIdentifier = nil
            sourceIsAvailable = true
        case let .selected(album):
            sourceAlbumIdentifier = album.localIdentifier
            sourceIsAvailable = true
        case .unavailable:
            sourceAlbumIdentifier = nil
            sourceIsAvailable = false
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = .current
        let currentMonthStart = calendar.dateInterval(
            of: .month,
            for: Date()
        )?.start
        return MonthlyWindowCollectionKey(
            canBuild: hasPhotoAccess
                && sourceIsAvailable
                && scan.hasFinalResult
                && !isScanning,
            currentMonthStart: currentMonthStart,
            sourceAlbumIdentifier: sourceAlbumIdentifier,
            photoPresentationVersion: photoPresentationVersion
        )
    }

    private var latestMonthlyWindowPeriodIdentifier: String? {
        currentMonthlyWindowCollection?.letters.first?.periodIdentifier
    }

    private var latestMonthlyWindowIsUnread: Bool {
        // 11/7: the album records an opened work in AlbumPrototype.openedKey;
        // the read receipt below is only written by the old summary screen,
        // so the 「1」 never cleared. Same rule as the wrapped card: opened,
        // or finished before the album was first shown, is not new.
        guard let latest = currentMonthlyWindowCollection?.letters.first,
              !Set(albumPrototypeOpened.split(separator: ",").map(String.init)).contains(latest.periodIdentifier),
              albumPrototypeEnabledAt > 0,
              let monthEnd = Calendar.current.date(byAdding: .month, value: 1, to: latest.monthStart),
              monthEnd.timeIntervalSince1970 > albumPrototypeEnabledAt else { return false }
        return MonthlyWindowReadReceipt.hasUnread(
            latestPeriodIdentifier: latestMonthlyWindowPeriodIdentifier,
            readPeriodIdentifier: readMonthlyWindowPeriodIdentifier
        )
    }

    private var latestSeasonalMovieIsNew: Bool {
        currentSeasonalMovieRecords.first.map { !$0.isFrozen } ?? false
    }

    private var hasUnreadMemoriesSummary: Bool {
        latestMonthlyWindowIsUnread || latestSeasonalMovieIsNew
    }

    /// The tab's red mark points to something that opens; without Plus the
    /// cards stay visible in the album with a 「Plus」 mark instead (案1).
    private var summaryOpens: Bool {
        membershipAccess.decision(for: .openGrowingSummary) == .allowed
    }

    private func markMonthlyWindowReadIfLatest(
        _ presentation: MonthlyWindowPresentation
    ) {
        readMonthlyWindowPeriodIdentifier = MonthlyWindowReadReceipt
            .readPeriodIdentifier(
                afterOpening: presentation.periodIdentifier,
                latestPeriodIdentifier: latestMonthlyWindowPeriodIdentifier,
                currentReadPeriodIdentifier: readMonthlyWindowPeriodIdentifier
            )
    }

    @MainActor
    private func prepareMonthlyWindowCollection() async {
        let key = monthlyWindowCollectionKey
        guard key.canBuild else {
            if !hasPhotoAccess || photoSourceStatus == .unavailable {
                monthlyWindowCollection = nil
                completedMonthlyWindowCollectionKey = nil
            }
            synchronizeAlbumArrival()
            openAlbumArrivalIfReady()
            return
        }
        guard completedMonthlyWindowCollectionKey != key else {
            synchronizeAlbumArrival()
            openAlbumArrivalIfReady()
            return
        }

        let photos = albumEligibleCatPhotos
        let referenceDate = Date()
        let buildTask = Task.detached(priority: .utility) {
            MonthlyWindowBuilder().buildCompletedCollection(
                from: photos,
                through: referenceDate
            )
        }
        let collection = await withTaskCancellationHandler {
            await buildTask.value
        } onCancel: {
            buildTask.cancel()
        }
        guard !Task.isCancelled, monthlyWindowCollectionKey == key else {
            return
        }
        monthlyWindowCollection = collection
        completedMonthlyWindowCollectionKey = key
        // 11/7: once per finished build; the file changes only with the works.
        MonthlyWindowCollectionCache.shared.store(
            MonthlyWindowCollectionSnapshot(collection, sourceAlbumIdentifier: key.sourceAlbumIdentifier))
        synchronizeAlbumArrival()
        openAlbumArrivalIfReady()
    }

    @MainActor private func refreshLocalPresentation() async {
        let signature = [Bundle.main.preferredLocalizations.first ?? "", Locale.current.identifier,
                         TimeZone.current.identifier, String(TimeZone.current.secondsFromGMT())].joined(separator: "|")
        let changed = signature != lastDisplayEnvironment
        if changed {
            lastDisplayEnvironment = signature
            WidgetCenter.shared.reloadAllTimelines()
            ShowcaseAppShortcuts.updateAppShortcutParameters()
            albumHighlightsReferenceDate = Date()
        }
        let permissionChanged = await AlbumArrivalNotice.permissionChangedSinceSet()
        if changed || permissionChanged { synchronizeAlbumArrival() }
        EvacuationNotice.refreshEnvironment(changed: changed)
    }

    private func synchronizeAlbumArrival() {
        let enabled = Version1.isOn
        if enabled, photoLibraryLoadSucceeded != false,
           photoLibraryLoadSucceeded == nil || isScanning
            || (monthlyWindowCollectionKey.canBuild
                && completedMonthlyWindowCollectionKey != monthlyWindowCollectionKey) {
            // Cold loading is not evidence that the previously prepared month
            // disappeared. Current Photos authority still protects every read.
            return
        }
        let now = Date()
        // 11/21: 西暦, so 12/6 「1年の作品」 is set on 和暦/仏暦 iPhones too
        // (the year number is passed to yearDelivery, which counts in 西暦).
        let calendar = Calendar.nekoGregorian
        let eligiblePhotos = albumWorkPhotos
        var arrival: CloudyWindowAlbumArrival?
        if enabled, monthlyWindowCollectionKey.canBuild,
           completedMonthlyWindowCollectionKey == monthlyWindowCollectionKey {
            // Prewarm this month's actual cover whenever the album becomes
            // ready, so no launch on the last day or at midnight is needed.
            let nextClosing = calendar.dateInterval(of: .month, for: now)?.end ?? now
            for delivery in [now, nextClosing] {
                guard let interval = calendar.dateInterval(of: .month, for: delivery),
                      CloudyWindowStore.calendar.startOfDay(for: interval.start)
                        == CloudyWindowStore.calendar.startOfDay(for: delivery),
                      let previous = calendar.date(byAdding: .month, value: -1, to: interval.start) else { continue }
                guard case let .ready(letter) = MonthlyWindowBuilder().build(
                    from: eligiblePhotos, monthContaining: previous),
                    albumPrototypeEnabledAt > 0, interval.start.timeIntervalSince1970 > albumPrototypeEnabledAt,
                    !Set(albumPrototypeOpened.split(separator: ",").map(String.init)).contains(letter.periodIdentifier),
                    let cover = AlbumPrototype.cover(of: letter, from: eligiblePhotos),
                    !receivedPhotoIdentifiers.contains(cover.localIdentifier) else { continue }
                arrival = .init(period: letter.periodIdentifier, availableAt: interval.start,
                                photoID: cover.localIdentifier)
                break
            }
        }
        // The same arrival on the lock screen (AlbumArrivalNotice).
        var monthNotice: (start: Date, at: Date)?
        var yearNotice: (year: Int, at: Date)?
        if enabled, monthlyWindowCollectionKey.canBuild,
           completedMonthlyWindowCollectionKey == monthlyWindowCollectionKey {
            if let next = AlbumArrivalNotice.nextMonthDelivery(after: now),
               case let .ready(letter) = MonthlyWindowBuilder().build(
                   from: eligiblePhotos, monthContaining: next.month),
               !Set(albumPrototypeOpened.split(separator: ",").map(String.init)).contains(letter.periodIdentifier) {
                monthNotice = (next.month, next.at)
            }
            let year = calendar.component(.year, from: now)
            if let at = AlbumArrivalNotice.yearDelivery(year), now < at,
               AlbumPrototype.arrivedYears(from: eligiblePhotos, now: at, deliverNow: true).contains(year) {
                yearNotice = (year, at)
            }
        }
        let notices = (month: monthNotice, year: yearNotice)
        Task { await AlbumArrivalNotice.schedule(month: notices.month, year: notices.year) }
        if (try? CloudyWindowStore.shared.synchronizeAlbumArrival(enabled: enabled,
            enabledAt: albumPrototypeEnabledAt > 0 ? Date(timeIntervalSince1970: albumPrototypeEnabledAt) : nil,
            openedPeriods: Set(albumPrototypeOpened.split(separator: ",").map(String.init)), arrival: arrival)) == true {
            if CloudyWindowAvailability.isAvailable {
                NotificationCenter.default.post(name: .cloudyWindowConfigurationChanged, object: nil)
            }
        }
    }

    private func openAlbumArrivalIfReady() {
        guard let route = albumArrivalInbox.pending else { return }
        guard Version1.isOn else {
            albumArrivalInbox.pending = nil
            arrivalUnavailable = true
            return
        }
        guard let photoLibraryLoadSucceeded else { return }
        if !photoLibraryLoadSucceeded || (!monthlyWindowCollectionKey.canBuild && !isScanning) {
            albumArrivalInbox.pending = nil
            arrivalUnavailable = true
            return
        }
        // A cold start has no collection yet. Keep the exact route until the
        // current permission/source/scan projection has finished rebuilding it.
        guard completedMonthlyWindowCollectionKey == monthlyWindowCollectionKey else { return }
        albumArrivalInbox.pending = nil
        guard hasPhotoAccess, photoPresentationVersion.canPresent,
              let period = CloudyWindowStore.shared.albumPeriod(for: route),
              let letter = currentMonthlyWindowCollection?.letters.first(where: { $0.periodIdentifier == period }),
              !letter.photos.isEmpty else {
            arrivalUnavailable = true
            return
        }
        showsSettings = false
        selectedTab = .memories
        arrivalStory = letter
    }

    private var seasonalMoviePreparationKey: SeasonalMoviePreparationKey {
        let builder = SeasonalMovieBuilder()
        let interval = builder.completedQuarter(containing: Date())
        let sourceAlbumIdentifier: String?
        let sourceIsAvailable: Bool
        switch photoSourceStatus {
        case .allLibrary:
            sourceAlbumIdentifier = nil
            sourceIsAvailable = true
        case let .selected(album):
            sourceAlbumIdentifier = album.localIdentifier
            sourceIsAvailable = true
        case .unavailable:
            sourceAlbumIdentifier = nil
            sourceIsAvailable = false
        }
        let videoCatalogDigest: Int
        if SeasonalMovieRelease.isAvailable, hasPhotoAccess, sourceIsAvailable, !isScanning,
           scenePhase == .active, let interval {
            videoCatalogDigest = seasonalMovieVideoCatalogDigest.digest(for: .init(
                quarter: interval,
                sourceAlbumIdentifier: sourceAlbumIdentifier,
                photoPresentationVersion: photoPresentationVersion,
                libraryChangeCount: photoLibraryChangeCount
            ))
        } else {
            seasonalMovieVideoCatalogDigest.forget()
            videoCatalogDigest = 0
        }
        return SeasonalMoviePreparationKey(
            canPrepare: SeasonalMovieRelease.isAvailable
                && hasPhotoAccess
                && sourceIsAvailable
                && !isScanning
                && scenePhase == .active,
            quarterStart: interval?.start,
            photoPresentationVersion: photoPresentationVersion,
            videoCatalogDigest: videoCatalogDigest,
            sourceAlbumIdentifier: sourceAlbumIdentifier
        )
    }

    @MainActor
    private func prepareSeasonalMovie() async {
        // 11/22: hidden in 1.0, so no movie is built and nothing is written.
        guard SeasonalMovieRelease.isAvailable else { return }
        guard hasPhotoAccess else {
            seasonalMovie = nil
            completedSeasonalMoviePreparationKey = nil
            return
        }
        let preparationKey = seasonalMoviePreparationKey
        guard preparationKey.canPrepare else {
            if photoSourceStatus == .unavailable {
                seasonalMovie = nil
                completedSeasonalMoviePreparationKey = nil
            }
            return
        }
        guard completedSeasonalMoviePreparationKey != preparationKey else {
            await backfillEarlierSeasonalMovies()
            return
        }

        let now = Date()
        let builder = SeasonalMovieBuilder()
        guard let quarter = builder.completedQuarter(containing: now) else {
            seasonalMovie = nil
            return
        }
        let service = SeasonalMovieCandidateService()
        let photoCandidates = await service.photoCandidates(albumEligibleCatPhotos, in: quarter)
        guard !Task.isCancelled else { return }
        // 11/14: たぶん猫 photos join a movie only when 確かな猫 are not enough.
        let probableCatIdentifiers = Set(albumEligibleCatPhotos.lazy
            .filter { !$0.isConfidentCat }.map(\.localIdentifier))
        var archiveDraft: SeasonalMovieArchiveDraft?
        if case let .ready(photoPresentation) = builder.buildMostRecent(
            from: photoCandidates,
            through: now,
            probableCatIdentifiers: probableCatIdentifiers
        ) {
            archiveDraft = await seasonalMovieArchive.recordDraft(
                photoPresentation
            )
            seasonalMovie = archiveDraft?.presentation
            guard archiveDraft != nil else {
                completedSeasonalMoviePreparationKey = nil
                return
            }
        }

        let videoBatch = await service.videoCandidateBatch(
            in: quarter,
            sourceAlbumIdentifier: preparationKey.sourceAlbumIdentifier
        )
        guard !Task.isCancelled else { return }
        if case let .ready(richerPresentation) = builder.buildMostRecent(
            from: photoCandidates + videoBatch.candidates,
            through: now,
            probableCatIdentifiers: probableCatIdentifiers
        ) {
            if let archiveDraft {
                seasonalMovie = await seasonalMovieArchive.finalizeDraft(
                    richerPresentation,
                    from: archiveDraft
                )
            } else {
                let richerDraft = await seasonalMovieArchive.recordDraft(
                    richerPresentation
                )
                guard let richerDraft else {
                    // A foreground transition changes the preparation task
                    // key, giving temporary protected-file/IO failure one
                    // bounded retry without spinning in this session.
                    completedSeasonalMoviePreparationKey = nil
                    return
                }
                seasonalMovie = await seasonalMovieArchive.finalizeDraft(
                    richerPresentation,
                    from: richerDraft
                )
            }
        } else if archiveDraft == nil {
            seasonalMovie = nil
        }
        // PhotoKit does not expose local byte availability as stable metadata.
        // If a network-disabled request found an unavailable video, leave the
        // key incomplete so the next foreground activation gets one bounded
        // retry. No retry is started in this foreground task.
        completedSeasonalMoviePreparationKey = videoBatch.hadLocallyUnavailableMedia
            ? nil
            : preparationKey
        await backfillEarlierSeasonalMovies()
    }

    /// 11/21: only the newest finished quarter was ever built, so after a
    /// restore or reinstall the earlier quarters with cat photos had no
    /// movie. After the newest one, each missing earlier quarter gets its
    /// photo movie (the cheap stage, no video pass), one at a time and
    /// newest first. The archive never rewrites a quarter it already has.
    @MainActor
    private func backfillEarlierSeasonalMovies() async {
        guard SeasonalMovieRelease.isAvailable else { return }
        let builder = SeasonalMovieBuilder()
        guard let latest = builder.completedQuarter(containing: Date()) else { return }
        let photos = albumEligibleCatPhotos
        let dates = photos.compactMap(\.creationDate)
        let counts = await Task.detached(priority: .utility) {
            SeasonalMovieBackfill.photoCounts(of: dates, before: latest.start)
        }.value
        guard !Task.isCancelled, !counts.isEmpty else { return }
        let recorded = Set(seasonalMovieArchive.records.map(\.periodID))
        let probableCatIdentifiers = Set(photos.lazy.filter { !$0.isConfidentCat }.map(\.localIdentifier))
        let service = SeasonalMovieCandidateService()
        var reference = latest.start
        for _ in 0..<SeasonalMovieBackfill.maximumQuarters {
            guard !Task.isCancelled,
                  let quarter = builder.completedQuarter(containing: reference) else { return }
            reference = quarter.start
            let periodID = SeasonalMovieBackfill.periodID(of: quarter.start)
            let count = counts[periodID] ?? 0
            let attempt = "\(periodID.id)|\(count)"
            guard count >= SeasonalMovieBuilder.minimumDistinctSceneCount,
                  !recorded.contains(periodID),
                  !seasonalMovieBackfill.tried.contains(attempt) else { continue }
            seasonalMovieBackfill.tried.insert(attempt)
            let candidates = await service.photoCandidates(photos, in: quarter)
            guard !Task.isCancelled else { return }
            if case let .ready(presentation) = builder.buildMostRecent(
                from: candidates,
                through: quarter.end,
                probableCatIdentifiers: probableCatIdentifiers
            ) {
                // A failed save stops here; the next preparation tries again.
                guard await seasonalMovieArchive.recordDraft(presentation) != nil else {
                    seasonalMovieBackfill.tried.remove(attempt)
                    return
                }
            }
        }
    }

    private var currentMonthlyWindowCollection: MonthlyWindowCollectionPresentation? {
        monthlyWindowCollection?.refreshed(
            from: photoSourceStatus == .unavailable ? [] : albumEligibleCatPhotos,
            hasPhotoAccess: hasPhotoAccess && photoPresentationVersion.canPresent,
            excludedIdentifiers: excludedCatCandidateIdentifiers
        )
    }

    private var seasonalMovieArchiveAccessKey: SeasonalMovieArchiveAccessKey {
        let sourceAlbumIdentifier: String?
        if case let .selected(album) = photoSourceStatus {
            sourceAlbumIdentifier = album.localIdentifier
        } else {
            sourceAlbumIdentifier = nil
        }
        return SeasonalMovieArchiveAccessKey(
            canPresent: hasPhotoAccess && photoPresentationVersion.canPresent
                && photoSourceStatus != .unavailable,
            sourceAlbumIdentifier: sourceAlbumIdentifier,
            sourceResolutionRevision: photoPresentationVersion.sourceResolutionRevision,
            excludedIdentifiers: excludedCatCandidateIdentifiers
        )
    }

    private var seasonalMovieArchiveValidationKey: SeasonalMovieArchiveValidationKey {
        SeasonalMovieArchiveValidationKey(
            access: seasonalMovieArchiveAccessKey,
            isActive: scenePhase == .active,
            videoPeriods: seasonalMovieArchive.records.compactMap { record in
                let identifiers = Set(record.presentation.scenes.filter { $0.mediaKind == .video }.map(\.localIdentifier))
                guard !identifiers.isEmpty else { return nil }
                return SeasonalMovieArchiveVideoPeriod(start: record.presentation.quarterStart,
                    end: record.presentation.quarterEnd, identifiers: identifiers)
            }
        )
    }

    /// Only this transient projection changes with the current source. Frozen
    /// archive recipes remain intact and can reappear when access is restored.
    private var currentSeasonalMovieRecords: [SeasonalMovieArchiveRecord] {
        // 11/22: every card, row, badge and the tab's mark read this list.
        guard SeasonalMovieRelease.isAvailable else { return [] }
        guard hasPhotoAccess, photoPresentationVersion.canPresent,
              photoSourceStatus != .unavailable else { return [] }
        let currentPhotos = Dictionary(scopedCatPhotos(for: .everyone).map { ($0.localIdentifier, $0) },
                                       uniquingKeysWith: { first, _ in first })
        let videoIdentifiers = validatedSeasonalMovieArchiveKey?.access == seasonalMovieArchiveAccessKey
            ? accessibleSeasonalMovieVideoIdentifiers : []
        return seasonalMovieArchive.records.compactMap { record in
            let scenes = record.effectivePresentation.scenes.filter { scene in
                guard !excludedCatCandidateIdentifiers.contains(scene.localIdentifier) else { return false }
                if scene.mediaKind == .video { return videoIdentifiers.contains(scene.localIdentifier) }
                guard let photo = currentPhotos[scene.localIdentifier], let date = photo.creationDate else { return false }
                return date >= record.presentation.quarterStart && date < record.presentation.quarterEnd
            }
            guard !scenes.isEmpty else { return nil }
            var current = record
            current.presentation = record.presentation.replacingScenes(scenes)
            return current
        }
    }

    @MainActor
    private func resolveSeasonalMovieArchiveVideos() async {
        guard SeasonalMovieRelease.isAvailable else { return }
        let key = seasonalMovieArchiveValidationKey
        guard key.access.canPresent else {
            accessibleSeasonalMovieVideoIdentifiers = []
            validatedSeasonalMovieArchiveKey = nil
            return
        }
        guard key.isActive else { return }
        let periods = key.videoPeriods
        let sourceAlbumIdentifier = key.access.sourceAlbumIdentifier
        let resolutionTask = Task.detached(priority: .utility) {
            var identifiers = Set<String>()
            for period in periods {
                guard !Task.isCancelled else { return Set<String>() }
                guard let assets = SeasonalMovieVideoCatalog.fetchAssets(
                        in: DateInterval(start: period.start, end: period.end),
                        sourceAlbumIdentifier: sourceAlbumIdentifier
                      ) else { continue }
                for index in 0..<assets.count {
                    guard !Task.isCancelled else { return Set<String>() }
                    let identifier = assets.object(at: index).localIdentifier
                    if period.identifiers.contains(identifier) { identifiers.insert(identifier) }
                }
            }
            return identifiers
        }
        let identifiers = await withTaskCancellationHandler {
            await resolutionTask.value
        } onCancel: {
            resolutionTask.cancel()
        }
        guard !Task.isCancelled, seasonalMovieArchiveValidationKey == key else { return }
        accessibleSeasonalMovieVideoIdentifiers = identifiers
        validatedSeasonalMovieArchiveKey = key
    }

    private func refreshedMonthlyWindow(
        _ snapshot: MonthlyWindowPresentation
    ) -> MonthlyWindowPresentation {
        snapshot.refreshed(
            from: photoSourceStatus == .unavailable ? [] : albumEligibleCatPhotos,
            hasPhotoAccess: hasPhotoAccess && photoPresentationVersion.canPresent,
            excludedIdentifiers: excludedCatCandidateIdentifiers
        )
    }

    private func profileIdentifier(for scope: CatProfileScopePresentation) -> String? {
        guard case let .profile(identifier) = scope else { return nil }
        return identifier
    }

    private func browserLibraryPhotos(for scope: CatProfileScopePresentation) -> [PhotoPresentation] {
        scopedCatPhotos(for: scope)
    }

    private func scopedCatPhotos(for scope: CatProfileScopePresentation) -> [PhotoPresentation] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent else { return [] }
        let excludedIdentifiers = excludedCatCandidateIdentifiers
        if relatedPhotoUsesLibraryScope, photoLibraryProfileIdentifier != nil {
            guard permitsPhotoLibraryRediscovery,
                  scope == photoLibraryRediscoveryScope else { return [] }
            let includes = photoLibraryIncludesFilter()
            return albumEligibleCatPhotos.filter {
                includes($0.localIdentifier) && !excludedIdentifiers.contains($0.localIdentifier)
            }
        }
        guard case let .profile(identifier) = scope else {
            return albumEligibleCatPhotos.filter { !excludedIdentifiers.contains($0.localIdentifier) }
        }
        guard let profile = catProfilesPresentation.profile(identifier: identifier) else { return [] }
        let assignedIDs = Set(profile.confirmedPhotos.map(\.localIdentifier))
        return (profileAlbumPhotos[identifier] ?? []).filter {
            assignedIDs.contains($0.localIdentifier)
                && !excludedIdentifiers.contains($0.localIdentifier)
                && ReceivedPhotoAlbumPolicy.includes(
                    isReceived: receivedPhotoIdentifiers.contains($0.localIdentifier),
                    hasExplicitCat: !(currentPhotoLibraryAssignments[$0.localIdentifier] ?? []).isEmpty)
        }
    }

    private func scopedLifeReference(for scope: CatProfileScopePresentation) -> CatLifeReference? {
        guard case let .profile(identifier) = scope else {
            // Preserve the legacy single-cat birthday/adoption buckets until a
            // profile exists. Once profiles exist, "すべての猫" must not apply one
            // cat's date to the whole household. Household growth itself is
            // always built separately from calendar years.
            return catProfilesPresentation.profiles.isEmpty
                ? settings.catLifeReference
                : nil
        }
        return lifeReference(for: identifier)
    }

    private func lifeReference(for profileIdentifier: String) -> CatLifeReference? {
        guard let reference = catProfilesPresentation
            .profile(identifier: profileIdentifier)?
            .lifeReference,
              let date = CatLifeDate(date: reference.date) else { return nil }
        return CatLifeReference(
            kind: reference.kind == .birthday ? .birthday : .adoptionDay,
            date: date
        )
    }

    private func growthLifeReference(for albumID: CuratedAlbumID, scope: CatProfileScopePresentation) -> CatLifeReference? {
        switch albumID {
        case .householdGrowth:
            return nil
        case .growth:
            return scopedLifeReference(for: scope)
        case let .profileGrowth(profileIdentifier, _):
            return lifeReference(for: profileIdentifier)
        default:
            return nil
        }
    }

    private func growthCandidatePhotos(for albumID: CuratedAlbumID, scope: CatProfileScopePresentation) -> [PhotoPresentation] {
        switch albumID {
        case .householdGrowth:
            return scopedCatPhotos(for: .everyone).map(\.householdGrowthCandidate)
        case .growth:
            return scopedCatPhotos(for: scope)
        case let .profileGrowth(profileIdentifier, _):
            return scopedCatPhotos(for: .profile(profileIdentifier))
        default:
            return []
        }
    }

    private func growthOverrideNamespace(
        for albumID: CuratedAlbumID, scope: CatProfileScopePresentation
    ) -> String? {
        let selectedProfileIdentifier: String?
        if case let .profile(identifier) = scope {
            selectedProfileIdentifier = identifier
        } else {
            selectedProfileIdentifier = nil
        }
        return albumID.growthOverrideNamespace(
            selectedProfileIdentifier: selectedProfileIdentifier
        )
    }

    private func applyingGrowthPhotoOverrides(
        to sections: [CuratedAlbumSectionPresentation], scope: CatProfileScopePresentation
    ) -> [CuratedAlbumSectionPresentation] {
        let overrideDocument = GrowthAlbumPhotoOverrides.decode(
            growthPhotoOverridesJSON
        )
        let selector = GrowthAlbumSelector()

        return sections.map { section in
            let albums = section.albums.map { album in
                guard album.id.isGrowthComparison,
                      let namespace = growthOverrideNamespace(for: album.id, scope: scope) else {
                    return album
                }

                let sourcePhotos = growthCandidatePhotos(for: album.id, scope: scope)
                let lifeReference = growthLifeReference(for: album.id, scope: scope)
                let groups = selector.candidateGroups(
                    from: sourcePhotos,
                    lifeReference: lifeReference
                )
                var preferredPhotoIdentifiers: [GrowthAlbumPeriod: String] = [:]
                for group in groups {
                    if let identifier = overrideDocument.photoIdentifier(
                        albumNamespace: namespace,
                        period: group.period
                    ) {
                        preferredPhotoIdentifiers[group.period] = identifier
                    }
                }
                let photos = selector.select(
                    from: sourcePhotos,
                    lifeReference: lifeReference,
                    preferredPhotoIdentifiers: preferredPhotoIdentifiers
                ).map(\.photo)
                guard photos.count >= GrowthAlbumVisibilityPolicy.minimumComparablePeriods else {
                    return album
                }
                return CuratedAlbumPresentation(
                    id: album.id,
                    group: album.group,
                    photos: photos
                )
            }
            return CuratedAlbumSectionPresentation(
                id: section.id,
                albums: albums
            )
        }
    }

    private func setGrowthPhotoOverride(
        _ photoIdentifier: String?,
        albumID: CuratedAlbumID,
        period: GrowthAlbumPeriod,
        scope: CatProfileScopePresentation
    ) {
        guard let namespace = growthOverrideNamespace(for: albumID, scope: scope) else {
            return
        }
        var overrideDocument = GrowthAlbumPhotoOverrides.decode(
            growthPhotoOverridesJSON
        )
        overrideDocument.setPhotoIdentifier(
            photoIdentifier,
            albumNamespace: namespace,
            period: period
        )
        growthPhotoOverridesJSON = overrideDocument.encoded()
    }

    private var memoryNotePhotos: [PhotoPresentation] {
        guard hasPhotoAccess, photoPresentationVersion.canPresent else { return [] }
        let excludedIdentifiers = excludedCatCandidateIdentifiers
        // Favorites already have a deliberate, source-independent route.
        // Other records only resolve within the current source library.
        var seen = Set<String>()
        return (libraryPhotos + likedPhotos).filter {
            !excludedIdentifiers.contains($0.localIdentifier)
                && seen.insert($0.localIdentifier).inserted
        }
    }

    private var excludedCatCandidateIdentifiers: Set<String> {
        Set(excludedCatPhotos.map(\.localIdentifier))
    }

    private var assignmentsByPhotoIdentifier: [String: Set<String>] {
        let photos = catProfilesPresentation.unassignedPhotos
            + catProfilesPresentation.profiles.flatMap(\.confirmedPhotos)
        var result: [String: Set<String>] = [:]
        for photo in photos {
            result[photo.localIdentifier, default: []]
                .formUnion(photo.assignedProfileIdentifiers)
        }
        return result
    }

    private func curatedAlbum(
        for id: CuratedAlbumID, scope: CatProfileScopePresentation
    ) -> CuratedAlbumPresentation? {
        let sections: [CuratedAlbumSectionPresentation]
        if case .calendarYear = id {
            sections = calendarAlbumSections(for: scope)
        } else {
            sections = curatedAlbumSections(for: scope)
        }
        return sections
            .lazy
            .flatMap(\.albums)
            .first { $0.id == id }
    }

    private var missingAlbumView: some View {
        ContentUnavailableView(
            NSLocalizedString("アルバムが新しくなりました", comment: ""),
            systemImage: "rectangle.stack",
            description: Text("アルバムの一覧に戻って、もう一度開いてください。")
        )
    }

    private func photo(for localIdentifier: String) -> PhotoPresentation {
        if let currentPhoto, currentPhoto.localIdentifier == localIdentifier {
            return currentPhoto
        }
        if let photo = likedPhotos.first(where: { $0.localIdentifier == localIdentifier }) {
            return photo
        }
        if let photo = catPhotos.first(where: { $0.localIdentifier == localIdentifier }) {
            return photo
        }
        if let photo = libraryPhotos.first(where: { $0.localIdentifier == localIdentifier }) {
            return photo
        }
        // A widget can open while the in-memory snapshot is still loading. PhotoKit can still
        // resolve the identifier, and the model will enrich this screen on the next publication.
        return PhotoPresentation(localIdentifier: localIdentifier)
    }

    private var deepLinkSelection: DeepLinkSelection {
        DeepLinkSelection(
            identifier: deepLinkedPhotoIdentifier,
            shownAt: deepLinkedPhotoShownAt
        )
    }

    private func presentDeferredWidgetGuide() {
        guard replaysWidgetGuideAfterSettingsDismiss else { return }
        replaysWidgetGuideAfterSettingsDismiss = false
        showWidgetPlacementGuide()
    }

}

/// Direct Widget destinations are installed without MainTabView.body. Own
/// their related-photo state in the destination's actual view hierarchy.
private struct PhotoRelatedAlbumsHost<Content: View, Sheet: View>: View {
    @State private var route: PhotoRediscoveryRoute?
    let relatedAlbums: PhotoRelatedAlbums
    let sheet: (PhotoRediscoveryRoute) -> Sheet
    let content: (@escaping OpenPhotoRelatedAlbum) -> Content

    init(relatedAlbums: @escaping PhotoRelatedAlbums,
         sheet: @escaping (PhotoRediscoveryRoute) -> Sheet,
         @ViewBuilder content: @escaping (@escaping OpenPhotoRelatedAlbum) -> Content) {
        self.relatedAlbums = relatedAlbums
        self.sheet = sheet
        self.content = content
    }

    var body: some View {
        // Pass this installed state setter to the browser itself, where an
        // inner environment would otherwise replace an ancestor's action.
        content({ route = $0 })
            .environment(\.photoRelatedAlbums, relatedAlbums)
            .environment(\.openPhotoRelatedAlbum, { route = $0 })
            .sheet(item: $route, content: sheet)
    }
}

/// Keep exploration separate from the originating browser's navigation style.
/// The root stays fixed while subsequent related links append to this sheet.
private struct PhotoRelatedAlbumsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()

    let root: PhotoRediscoveryRoute
    let relatedAlbums: PhotoRelatedAlbums
    let albumDestination: (AlbumRoute) -> AnyView
    let relatedDestination: (PhotoRediscoveryRoute) -> AnyView

    var body: some View {
        NavigationStack(path: $path) {
            relatedDestination(root)
                .toolbar { PhotoRelatedCloseToolbar(close: { dismiss() }) }
                .navigationDestination(for: AlbumRoute.self) { route in
                    albumDestination(route)
                        .toolbar { PhotoRelatedCloseToolbar(close: { dismiss() }) }
                }
                .navigationDestination(for: PhotoRediscoveryRoute.self) { route in
                    relatedDestination(route)
                        .toolbar { PhotoRelatedCloseToolbar(close: { dismiss() }) }
                }
        }
        .environment(\.photoRelatedAlbums, relatedAlbums)
        .environment(\.openPhotoRelatedAlbum, { path.append($0) })
        .environment(\.closePhotoRelatedAlbums, { dismiss() })
        .onAppear { UsageCounter.shared.count(.relatedPhotosOpened) }  // Usage (11/7)
    }
}

private struct WindowListView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var invitationInbox = GroupInvitationInbox.shared
    @ObservedObject private var listNavigation = GroupWindowListNavigation.shared
    @State private var publicStates: [String: OfficialWindowState]
    @State private var publicRefreshFailures: [String: UUID] = [:]
    @State private var addingPublicWindowID: String?
    @State private var addedPublicWindows = 0
    @State private var addPublicWindowError: String?
    /// 11/7 (W9): started from the list, the same 「受け取りを始めました」 and
    /// widget guide as from the window.
    @State private var startedPublicWindow: PublicWindowPresentationSource?
    @State private var guidedPublicWindow: PublicWindowPresentationSource?
    /// The official windows were read once since this list was made.
    @State private var refreshedPublicWindows = false
    /// The windows this build offers (or the ones a preview handed in).
    private let offeredPublicWindows: [PublicWindowPresentationSource]
    /// 12/29 (みんなに公開するまど): the windows people made that this iPhone
    /// receives. Read again whenever the list reloads, so one received from a
    /// link is in the list as soon as its screen closes.
    @State private var receivedPublicWindows: [PublicWindowPresentationSource]
    @State private var showsPublicWindowCreate = false
    @State private var ownsPublicWindow = false
    /// 1/2: the windows this iPhone made, for their own heading in the list.
    @State private var ownedPublicWindowIDs: Set<String> = []
    private let listsReceivedPublicWindows: Bool
    private var publicWindows: [PublicWindowPresentationSource] { offeredPublicWindows + receivedPublicWindows }
    let tabVisit: UUID?
    let usageVisit: UUID?
    let entryPhotos: () -> [PlusOfferPhoto]

    init(officialStore: OfficialWindowStore = .shared,
         refreshOfficialFeed: (() async throws -> Void)? = nil,
         previewOfficialFeed: (() async throws -> OfficialWindowPreview)? = nil,
         publicWindows: [PublicWindowPresentationSource]? = nil, tabVisit: UUID? = nil,
         usageVisit: UUID? = nil, entryPhotos: @escaping () -> [PlusOfferPhoto] = { [] }) {
        self.entryPhotos = entryPhotos
        self.usageVisit = usageVisit
        self.tabVisit = tabVisit
        let offered = publicWindows ?? OfficialWindowConfiguration.definitions(baseFeedURL: OfficialWindowConfiguration.feedURL).map { definition in
            definition.id == officialStore.windowID
                ? PublicWindowPresentationSource(store: officialStore, refresh: refreshOfficialFeed, preview: previewOfficialFeed)
                : PublicWindowPresentationSource(store: .forWindow(definition))
        }
        offeredPublicWindows = offered
        listsReceivedPublicWindows = publicWindows == nil
        let received = publicWindows == nil ? Self.receivedSources() : []
        _receivedPublicWindows = State(initialValue: received)
        _publicStates = State(initialValue: Dictionary((offered + received).map { ($0.id, $0.store.snapshot()) },
                                                       uniquingKeysWith: { first, _ in first }))
    }

    private static func receivedSources() -> [PublicWindowPresentationSource] {
        PublicWindowRegistry.definitions(baseFeedURL: OfficialWindowConfiguration.feedURL)
            .map { PublicWindowPresentationSource(store: .forWindow($0)) }
    }

    @ViewBuilder private var groupSection: some View {
        if let client = GroupWindowClientProvider.ui {
            GroupWindowListSection(client: client, compactHeader: Version1.isOn, tabVisit: tabVisit,
                                   usageVisit: usageVisit, entryPhotos: entryPhotos)
        } else if Bundle.main.object(forInfoDictionaryKey: "GroupWindowsEnabled") as? String == "YES" {
            ContentUnavailableView("みんなのまどを読み込めません", systemImage: "window.vertical.closed",
                description: Text("ねこのまどを開き直してください。"))
                .accessibilityIdentifier("group-window-unavailable")
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 22) {
                if Version1.isOn {
                    arrivalLayout
                } else {
                    groupSection
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()),
                                             count: dynamicTypeSize >= .xxxLarge ? 1 : 2), spacing: 22) {
                        ForEach(receivingPublicWindows) { source in publicCard(source) }
                    }.accessibilityIdentifier("window-list-receiving")
                    OmikujiWindowCard()
                    NavigationLink { PublicWindowDiscoveryView(sources: publicWindows) } label: {
                        Label("公式のまどを見る", systemImage: "safari")
                    }.accessibilityIdentifier("window-list-discover")
                }
            }
            .sensoryFeedback(.success, trigger: addedPublicWindows)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .navigationTitle("まど")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .refreshable {
            NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
            await reload()
        }
        .onAppear { reloadPublicStates() }
        .task {
            // A maker's new iPhone: the keys came with iCloud Keychain; put their windows back in the list.
            guard PublicWindowMaking.isOn, await PublicWindowMakerClient.restoreArrived() else { return }
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
            reloadPublicStates()
        }
        .onReceive(NotificationCenter.default.publisher(for: .officialWindowPresentationDidChange)) { _ in
            reloadPublicStates()
        }
        // Closed while the join waits: kept, and offered again in the list.
        // The sheet settles used invitations itself.
        .sheet(item: Binding(
            get: { GroupWindowClientProvider.ui != nil && !invitationInbox.isSetAside ? invitationInbox.pending : nil },
            set: { if $0 == nil { invitationInbox.setAside() } }
        )) { invitation in
            GroupInvitationJoinSheet(invitation: invitation)
        }
        .sheet(item: $guidedPublicWindow) { source in
            OfficialWindowWidgetGuide(displayName: source.store.displayName)
        }
        .sheet(isPresented: $showsPublicWindowCreate) { PublicWindowCreateView() }
        // Outside the lazy stacks: the window page sits right on the list.
        .navigationDestination(item: $listNavigation.openedWindow) { route in
            if let client = GroupWindowClientProvider.ui {
                // 11/7: a home-screen photo opens on its window; a window left
                // or ended opens as 「前のまど」.
                GroupWindowScreen(client: client, windowID: route.windowID,
                                  formerName: route.formerName, startPhotoID: route.photoID)
            }
        }
        .navigationDestination(isPresented: $listNavigation.opensCreate) {
            if let client = GroupWindowClientProvider.ui { GroupWindowCreateScreen(client: client) }
        }
        // Read when the app opens or comes back, and on a pull; not each time
        // the tab is shown, which kept the tab loading (11/7: "サクサク").
        .task {
            guard !refreshedPublicWindows else { return }
            refreshedPublicWindows = true
            await reload()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
    }
    private var receivingPublicWindows: [PublicWindowPresentationSource] {
        publicWindows.filter { publicStates[$0.id]?.isSubscribed == true }
    }

    private func addButton(_ source: PublicWindowPresentationSource) -> some View {
        // One word for starting an official window, here and in the window (11/7).
        // 11/7: a real button beside the row (44pt), not a capsule over its chevron.
        // 11/13: a small filled accent capsule, not a grey blob.
        Button { add(source) } label: {
            Text("受け取る")
        }
        .buttonStyle(.officialWindowReceive)
        .disabled(addingPublicWindowID != nil)
        .accessibilityIdentifier("public-window-add-\(source.id)")
    }

    private func add(_ source: PublicWindowPresentationSource) {
        addingPublicWindowID = source.id
        do {
            try source.store.setSubscribed(true)
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
            addPublicWindowError = nil
            withAnimation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.82)) { reloadPublicStates() }
            addedPublicWindows &+= 1
            UsageCounter.shared.count(.officialWindowStarted)  // Usage (11/7)
            startedPublicWindow = source
            // 11/24: a failed first read is kept, as `reload()` keeps it, so
            // the card says 「写真を読み込めませんでした」 with its 「もう一度確認」.
            let subscriptionID = source.store.snapshot().subscriptionID
            Task {
                do {
                    try await source.refresh()
                    publicRefreshFailures.removeValue(forKey: source.id)
                } catch is CancellationError {
                } catch {
                    if let subscriptionID, source.store.snapshot().subscriptionID == subscriptionID {
                        publicRefreshFailures[source.id] = subscriptionID
                    }
                }
                reloadPublicStates()
                addingPublicWindowID = nil
            }
        } catch {
            reloadPublicStates()
            addPublicWindowError = NSLocalizedString("受け取りを始められませんでした。もう一度お試しください。", comment: "")
            addingPublicWindowID = nil
        }
    }

    /// 1/2: how many receive each window this iPhone made, once the server answers.
    @State private var ownPublicReceivers: [String: Int] = [:]

    private func publicCard(_ source: PublicWindowPresentationSource,
                            presentation: OfficialWindowEntryCard.Presentation = .list,
                            receivers: Int? = nil) -> some View {
        OfficialWindowEntryCard(state: publicStates[source.id], store: source.store,
                                refreshFeed: source.refresh, presentation: presentation,
                                previewFeed: source.preview, relatedWindows: publicWindows,
                                refreshFailed: publicRefreshFailures[source.id] != nil
                                    && publicRefreshFailures[source.id] == publicStates[source.id]?.subscriptionID,
                                rowAccessory: presentation == .row ? AnyView(addButton(source)) : nil,
                                showsNewMark: presentation == .wide && publicNewWindowIDs.contains(source.id),
                                wideReceivers: receivers)
    }

    /// 11/7: official windows with photos after the last まど tab visit (the
    /// tab badge's rule; the visit is kept when leaving the tab).
    @State private var publicNewWindowIDs: Set<String> = []

    private func reloadPublicStates() {
        let received = listsReceivedPublicWindows ? Self.receivedSources() : []
        if PublicWindowMaking.isOn { ownsPublicWindow = !PublicWindowOwnerStore.ownedWindowIDs().isEmpty }
        if received.map(\.id) != receivedPublicWindows.map(\.id) { receivedPublicWindows = received }
        let publicWindows = offeredPublicWindows + received
        let states = Dictionary(publicWindows.map { ($0.id, $0.store.snapshot()) }, uniquingKeysWith: { first, _ in first })
        publicStates = states
        // 12/30: no 「新着」 on the maker's own window for what they posted.
        let madeHere = PublicWindowOwnership.ownedIDs()
        if madeHere != ownedPublicWindowIDs { ownedPublicWindowIDs = madeHere }
        publicNewWindowIDs = Set(publicWindows.filter { source in
            guard let state = states[source.id], state.isSubscribed,
                  PublicWindowOwnership.countsArrivals(source.id, owned: madeHere) else { return false }
            let seen = UserDefaults.standard.double(forKey: "navigation.madoVisited.v1.official:\(source.id)")
            return state.photos.contains { $0.publishedAt.timeIntervalSince1970 > seen }
        }.map(\.id))
    }

    private func windowKindHeading(_ title: LocalizedStringKey, symbol: String, identifier: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 8)
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var arrivalLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            groupSection
            // 1/2: three kinds, by what this iPhone does with the window: posts
            // and receives with a family, posts to everyone, or only receives.
            // The maker's own window looked the same as a のわのまど.
            let mine = receivingPublicWindows.filter { ownedPublicWindowIDs.contains($0.id) }
            let received = receivingPublicWindows.filter { !ownedPublicWindowIDs.contains($0.id) }
            if !mine.isEmpty {
                windowKindHeading("あなたの公開", symbol: "globe", identifier: "window-list-own-public-heading")
                ForEach(mine) { source in
                    ZStack(alignment: .bottomTrailing) {
                        publicCard(source, presentation: .wide, receivers: ownPublicReceivers[source.id])
                        PublicWindowOwnCardActions(
                            windowID: source.id, windowName: source.store.displayName,
                            receivers: Binding(get: { ownPublicReceivers[source.id] },
                                               set: { ownPublicReceivers[source.id] = $0 })) {
                            Task {
                                try? await source.refresh()
                                reloadPublicStates()
                            }
                        }
                        .padding(PublicWindowOwnCardActions.inset)
                    }
                    .transition(reduceMotion ? AnyTransition.opacity
                                : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .opacity))
                }
            }
            if !received.isEmpty {
                windowKindHeading("受け取り中", symbol: "arrow.down.circle", identifier: "window-list-received-heading")
                ForEach(received) { source in
                    publicCard(source, presentation: .wide)
                        .transition(reduceMotion ? AnyTransition.opacity
                                    : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                  removal: .opacity))
                }
            }
            if let started = startedPublicWindow {
                startedConfirmation(started)
            }
            // 1/2: 猫みくじ, after the windows; drawn only while a slip is kept.
            OmikujiWindowCard()
        }
        let discoverable = publicWindows.filter { publicStates[$0.id]?.isSubscribed != true }
        if !discoverable.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("公式のまど")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(discoverable) { source in
                    publicCard(source, presentation: .row)
                        .transition(.opacity)
                }
            }
            // A container keeps the rows' own identifiers; on a plain stack the
            // section's identifier replaced every row's and button's (11/8).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("window-list-discover-section")
        }
        if let addPublicWindowError {
            Text(addPublicWindowError).font(.footnote).foregroundStyle(.secondary)
        }
        // 12/29 (みんなに公開するまど): one window a person, made here in the app.
        // 1/2: the 「＋」 menu makes it now. This stays only where there is no 「＋」.
        if PublicWindowMaking.isOn, !ownsPublicWindow, GroupWindowClientProvider.ui == nil {
            Button { showsPublicWindowCreate = true } label: {
                Label("みんなに公開するまどを作る", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("public-window-create")
        }
    }

    /// The window's own confirmation, shown under the window just started.
    private func startedConfirmation(_ source: PublicWindowPresentationSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("受け取りを始めました", systemImage: "checkmark.circle")
                .font(.subheadline)
            HStack(spacing: 12) {
                Button {
                    startedPublicWindow = nil
                    guidedPublicWindow = source
                } label: {
                    Label("ウィジェットの置き方", systemImage: "plus.rectangle.on.rectangle")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("window-list-widget-guide")
                Button("あとで") { startedPublicWindow = nil }
                    .frame(minHeight: 44)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("window-list-subscription-confirmation")
    }

    private func reload() async {
        reloadPublicStates()
        for source in receivingPublicWindows {
            Task {
                guard let subscriptionID = source.store.snapshot().subscriptionID else { return }
                do {
                    try await source.refresh()
                    if source.store.snapshot().subscriptionID == subscriptionID {
                        publicRefreshFailures.removeValue(forKey: source.id)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    if source.store.snapshot().subscriptionID == subscriptionID {
                        publicRefreshFailures[source.id] = subscriptionID
                    }
                }
                publicStates[source.id] = source.store.snapshot()
            }
        }
    }
}


#if DEBUG
/// The shipping list and navigation with an isolated public store. Private
/// account bootstrap and the real public network are not used by this fixture.
struct WindowListNavigationFixture: View {
    @StateObject private var model = OfficialWindowFixtureModel()
    /// `--window-list-nap-discoverable`: the second window is listed but not
    /// received, so a received window and 「公式のまど」 are on one screen.
    @StateObject private var secondModel = OfficialWindowFixtureModel(definition: PublicWindowDefinition(
        id: "nap-cats", displayName: "おひるね", subtitle: "お昼寝中の猫の写真",
        endpoint: URL(string: "https://official.invalid/windows/nap-cats/catalog.json")),
        initiallySubscribed: CommandLine.arguments.contains("--window-list-nap-discoverable") ? false : nil)
    @StateObject private var catModel = OfficialWindowFixtureModel(definition: PublicWindowDefinition(
        id: "cat-tabby-nap", displayName: "キジ白のまど", subtitle: "この猫の写真",
        endpoint: URL(string: "https://official.invalid/windows/cat-tabby-nap/catalog.json"),
        catID: "generated-tabby-nap"), initiallySubscribed: false)
    /// `--window-list-own-public`: a window made on this iPhone, already received.
    @StateObject private var ownModel = OfficialWindowFixtureModel(definition: PublicWindowDefinition(
        id: PublicWindowMaking.ownFixtureID, displayName: "ミケ珈琲店", subtitle: "看板猫のきょう",
        endpoint: URL(string: "https://official.invalid/windows/own/catalog.json")), initiallySubscribed: true)
    @State private var selectedTab = 2

    private var sources: [PublicWindowPresentationSource] {
        var result = [PublicWindowPresentationSource(store: model.store,
                        refresh: { try await model.refresh() }, preview: { try await model.preview() })]
        if CommandLine.arguments.contains("--window-list-two-public")
            || CommandLine.arguments.contains("--window-list-nap-discoverable") {
            result.append(PublicWindowPresentationSource(store: secondModel.store,
                            refresh: { try await secondModel.refresh() }, preview: { try await secondModel.preview() }))
        }
        if PublicWindowMaking.showsOwnFixture {
            result.append(PublicWindowPresentationSource(store: ownModel.store,
                            refresh: { try await ownModel.refresh() }, preview: { try await ownModel.preview() }))
        }
        if CommandLine.arguments.contains("--window-list-cat-window") {
            result.append(PublicWindowPresentationSource(store: catModel.store,
                            refresh: { try await catModel.refresh() }, preview: { try await catModel.preview() }))
        }
        return result
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Text("写真").tabItem { Label("写真", systemImage: "photo") }.tag(0)
            Text("アルバム").tabItem { Label("アルバム", systemImage: "photo.stack") }.tag(1)
            NavigationStack {
                WindowListView(officialStore: model.store,
                               refreshOfficialFeed: { try await model.refresh() },
                               previewOfficialFeed: { try await model.preview() },
                               publicWindows: sources)
                    .frame(maxWidth: CommandLine.arguments.contains("--window-list-narrow") ? 320 : .infinity)
            }
            .tabItem { Label("まど", systemImage: "window.vertical.closed") }.tag(2)
        }
        .environment(\.dynamicTypeSize,
                     CommandLine.arguments.contains("--window-list-largest-text") ? .accessibility5 :
                     CommandLine.arguments.contains("--window-list-large-text") ? .accessibility3 : .large)
        .preferredColorScheme(CommandLine.arguments.contains("--window-list-dark") ? .dark :
                              CommandLine.arguments.contains("--window-list-light") ? .light : nil)
    }
}
#endif

private struct DeepLinkSelection: Equatable {
    let identifier: String?
    let shownAt: Date?
}

/// A monthly summary or seasonal movie that needs Plus is replaced by the one
/// Plus screen for that month (ADR-027 5章). Album lists stay free and never
/// use this gate; an unknown purchase state shows the restore-only notice.
private struct GrowingSummaryGate: ViewModifier {
    @Environment(\.membershipAccess) private var access
    let context: PlusOfferContext
    let hasContent: Bool
    let arrival: Date

    func body(content: Content) -> some View {
        let decision = access.workDecision(arrival: arrival)
        if !hasContent || decision == .allowed {
            content
        } else {
            PlusOfferPrompt(context: context, decision: decision)
        }
    }
}

private extension View {
    func growingSummaryFeature(_ context: PlusOfferContext, hasContent: Bool, arrival: Date) -> some View {
        modifier(GrowingSummaryGate(context: context, hasContent: hasContent, arrival: arrival))
    }
}

/// The 写真 tab's one row over the pages: the cat switch, then on すべて the
/// count and 「日付」, then the chosen cat's add button (11/11).
private struct PhotoLibraryCatRow<CatPicker: View, AddPhotos: View>: View {
    let photos: [PhotoPresentation]
    @Binding var monthJump: String?
    @ViewBuilder let picker: () -> CatPicker
    @ViewBuilder let addPhotos: () -> AddPhotos

    var body: some View {
        // The add button keeps its words when they fit, else only its symbol.
        let months = PhotoLibraryMonthDestination.months(in: photos)
        ViewThatFits(in: .horizontal) {
            row(compactAdd: false, months: months)
            row(compactAdd: true, months: months)
        }
    }

    private func row(compactAdd: Bool, months: [PhotoLibraryMonthDestination]) -> some View {
        HStack(spacing: 10) {
            picker()
            if !photos.isEmpty {
                PhotoCountWithScanActivity(count: photos.count)
            }
            Spacer(minLength: 0)
            PhotoLibraryMonthJumpMenu(months: months) { monthJump = $0 }
            if compactAdd {
                addPhotos().labelStyle(.iconOnly)
            } else {
                addPhotos()
            }
        }
    }
}

/// A theme in the 写真 tab: a 64pt photo with its name under it (11/12,
/// review 18: words on the photo covered the cat's face). The name is capped
/// at two short lines so the row stays low at large text.
private struct PhotoThemeTile: View {
    let album: CuratedAlbumPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PhotoAssetImageView(localIdentifier: album.coverPhoto.localIdentifier,
                                catBoundingBox: album.coverPhoto.catBoundingBox,
                                targetPixelSize: CGSize(width: 192, height: 192))
                .frame(width: 64, height: 64)
                .clipShape(NekoRadius.shape(NekoRadius.photo))
            Text(album.cardTitle)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(width: 64, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 64, alignment: .top)
    }
}

/// 11/21: which earlier finished quarters a movie may be built for.
final class SeasonalMovieBackfill {
    /// Ten years of quarters at most (the archive keeps 80 records).
    static let maximumQuarters = 40
    /// "<period>|<photo count>": a quarter that could not be built is tried
    /// again only after its photos change.
    var tried = Set<String>()

    static func periodID(of quarterStart: Date) -> SeasonalMoviePeriodID {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month], from: quarterStart)
        return SeasonalMoviePeriodID(year: components.year ?? 0,
                                     quarter: ((components.month ?? 1) - 1) / 3 + 1)
    }

    static func photoCounts(of dates: [Date], before end: Date) -> [SeasonalMoviePeriodID: Int] {
        var counts: [SeasonalMoviePeriodID: Int] = [:]
        for date in dates where date < end {
            counts[periodID(of: date), default: 0] += 1
        }
        return counts
    }
}
