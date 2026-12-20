import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

extension Notification.Name {
    static let confirmedMemorySavedStateChanged = Notification.Name(
        "jp.nekowidget.photo.confirmed-memory-saved-state-changed"
    )
    static let sharingMediaSyncRequested = Notification.Name(
        "jp.nekowidget.sharing.media-sync-requested"
    )
    static let momentSharingPresentationNeedsRefresh = Notification.Name(
        "jp.nekowidget.sharing.presentation-needs-refresh"
    )
    static let momentSharingContentNeedsReload = Notification.Name(
        "jp.nekowidget.sharing.content-needs-reload"
    )
    /// Pull-to-refresh on the まど tab: the group list reloads itself.
    static let groupWindowListNeedsReload = Notification.Name(
        "jp.nekowidget.group.list-needs-reload"
    )
    static let momentSharingSynchronizationSucceeded = Notification.Name(
        "jp.nekowidget.sharing.synchronization-succeeded"
    )
    static let receivedMemoryImportNeedsRefresh = Notification.Name(
        "jp.nekowidget.received-memory-import-needs-refresh"
    )
    /// Photos reported a change. Views that remember something read from
    /// Photos (for example the quarter's video digest) read it again.
    static let photoLibraryContentDidChange = Notification.Name(
        "jp.nekowidget.photo-library-content-did-change"
    )
}

/// Sent only after the private favorite store accepted the mutation. A
/// browser opened through a navigation destination can otherwise retain an
/// older PhotoPresentation even when its parent publishes a new snapshot.
struct ConfirmedMemorySavedState {
    let localIdentifier: String
    let isSaved: Bool
}

enum AlbumUpdateStatus: Equatable {
    case idle
    case updating
    case ready(photoCount: Int, updatedAt: Date)
    case failed(message: String)
}

private enum CatIdentityLoadState: Equatable {
    case loading
    case ready
    case failed
}

struct LibraryPresentationVersion: Hashable {
    let photoContentRevision: Int
    let removedPhotoRevision: Int
    let snapshotAssetCount: Int
    let analysisFingerprint: String
    let curationMutationRevision: Int
    let identityMutationRevision: Int?
    let sourceResolutionRevision: Int
    let canPresent: Bool
    /// 11/15: the single-cat rule is off while the family notebook has a cat
    /// not linked to a cat of this iPhone (CatSingleCatRule).
    var familyCatsOutsideProfiles = false
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published private(set) var authorizationStatus: PHAuthorizationStatus {
        didSet {
            publishWidgetLibraryStatus()
            guard oldValue != authorizationStatus else { return }
            updatePhotoReadAuthority()
        }
    }
    @Published private(set) var snapshot: LibrarySnapshot = .empty {
        didSet {
            LaunchWork.measure("snapshotDidSet") {
                photoPresentationRevisions.update(from: oldValue, to: snapshot)
            }
        }
    }
    private var photoPresentationRevisions = LibraryPhotoPresentationRevisions()
    @Published private(set) var scanState: ScanState = .idle
    @Published private(set) var settings: AppSettings = .default
    @Published private(set) var isScanning = false
    @Published private(set) var currentAsset: AssetRecord?
    @Published private(set) var albumStatus: AlbumUpdateStatus = .idle
    @Published private(set) var errorMessage: String?
    /// A link that could not be opened. Kept apart from scan errors, which
    /// the first-run scan page shows as its own (11/6).
    @Published private(set) var linkErrorMessage: String?
    func clearLinkError() { linkErrorMessage = nil }
    @Published private(set) var exportedURL: URL?
    @Published private(set) var isLikeInteractionReady = false
    @Published private(set) var savedPhotoIdentifiers: Set<String> = []
    @Published private(set) var savedPhotoStateReadFailed = false
    @Published private(set) var catCandidateCuration: CatCandidateCurationState = .empty
    @Published private(set) var catHouseholdIdentity: CatHouseholdIdentityState? {
        // 11/20: tools count only cats whose profile still exists.
        didSet { CatProfileLimit.knownProfiles = catHouseholdIdentity.map { Set($0.profiles.map(\.id.uuidString)) } }
    }
    @Published private(set) var photoSourceAlbums: [PhotoSourceAlbumOption] = []
    @Published private(set) var photoSourceStatus: PhotoSourceAlbumStatus = .allLibrary
    /// Creation dates for currently accessible profile-linked album assets.
    /// PhotoKit identifiers and dates remain in memory/local identity storage
    /// and are never added to diagnostics or sharing payloads.
    @Published private(set) var profilePhotoAlbumAssetDates: [String: Date] = [:]
    @Published private(set) var unavailableProfilePhotoAlbumIdentifiers = Set<String>()
    @Published var selectedAssetIdentifier: String?
    @Published var selectedAssetShownAt: Date?
    /// 11/20: a Widget photo that is no longer a candidate still lands on
    /// the photo tab (its list), never on whatever screen was open.
    @Published var photosTabRequest: UUID?
    @Published var isFamilyWindowPresented = false
    @Published var pendingFamilyMomentSourceDigest: String?
    @Published var pendingFamilyNotificationRoute: MomentNotificationRoute?
    @Published private(set) var familyWindowPresentation: MomentFamilyWindowPresentation = .empty
    @Published private(set) var privateWindowDisplayName = PrivateWindowDisplayName.fallback

    var isLimitedAccess: Bool { authorizationStatus == .limited }
    /// One already-curated value for a SwiftUI presentation pass. Large
    /// libraries must not repeat the source/exclusion projection separately
    /// for every tab input while scan progress is publishing.
    var presentationSnapshot: LibrarySnapshot {
        let version = presentationVersion
        if let cachedPresentationSnapshot,
           cachedPresentationSnapshot.version == version {
            return cachedPresentationSnapshot.snapshot
        }
        let value = canPresentPhotoCandidates ? candidateSnapshot(snapshot) : .empty
        cachedPresentationSnapshot = (version, value)
        return value
    }
    /// Favorites are global, but every displayed original still needs current
    /// PhotoKit read authority. This does not mutate saved favorites or memos.
    var readableSourceSnapshot: LibrarySnapshot {
        let version = presentationVersion
        if let cachedReadableSourceSnapshot, cachedReadableSourceSnapshot.version == version {
            return cachedReadableSourceSnapshot.snapshot
        }
        guard canPresentPhotoCandidates else { return .empty }
        var value = snapshot
        value.assets.removeAll { !readablePhotoProjection.contains($0.localIdentifier) }
        cachedReadableSourceSnapshot = (version, value)
        return value
    }

    var presentationVersion: LibraryPresentationVersion {
        LibraryPresentationVersion(
            photoContentRevision: photoPresentationRevisions.content,
            removedPhotoRevision: photoPresentationRevisions.removedPhotos,
            snapshotAssetCount: snapshot.assets.count,
            analysisFingerprint: snapshot.settings.analysisFingerprint,
            curationMutationRevision: catCandidateCuration.mutationRevision,
            identityMutationRevision: catHouseholdIdentity?.mutationRevision,
            sourceResolutionRevision: presentationSourceResolutionRevision,
            canPresent: canPresentPhotoCandidates,
            familyCatsOutsideProfiles: CatSingleCatRule.familyCatsOutsideProfiles
        )
    }
    var catAssets: [AssetRecord] {
        presentationSnapshot.catAssets
    }
    var likedAssets: [AssetRecord] {
        snapshot.likedAssets
    }
    var visibleLibraryAssets: [AssetRecord] {
        presentationSnapshot.assets
    }
    var excludedCatAssets: [ExcludedCatAsset] {
        guard canPresentCatIdentity else { return [] }
        if let identity = catHouseholdIdentity,
           identity.mode == .profiled {
            return identity.globalExcludedAssets
        }
        return catCandidateCuration.excludedAssets
    }
    var catProfiles: [CatProfile] { catHouseholdIdentity?.profiles ?? [] }
    var oldestCatPhotoDate: Date? { catAssets.compactMap(\.creationDate).min() }
    var progress: Double { scanState.progress }
    var isQuickResultReady: Bool { scanState.isQuickResultReady }
    var isComplete: Bool { scanState.isComplete }

    func catAssets(profileID: UUID) -> [AssetRecord] {
        guard let included = catProfilePhotoIdentifiers[profileID] else { return [] }
        return catAssets.filter { included.contains($0.localIdentifier) }
    }

    /// Detected cat photos the single-cat rule (11/13) may count as the only
    /// cat's photos. A photo received from someone else's window is never
    /// derived as the own cat (the same line as ReceivedPhotoAlbumPolicy).
    var singleCatDetectedPhotoIdentifiers: Set<String> {
        catProfilePhotoSets.detected
    }

    /// Every cat profile's photos: explicit includes ∪ linked album, and for
    /// the household's only cat also every detected cat photo, minus that
    /// cat's 「この子ではない」 and household-wide exclusions. The one place
    /// per-cat photo lists, the cat filter and the per-cat 「くもりのまど」
    /// read from (CatHouseholdIdentityState.effectiveAssetIdentifiers).
    var catProfilePhotoIdentifiers: [UUID: Set<String>] {
        catProfilePhotoSets.sets
    }

    /// 写真 tab: each photo's cats (profile UUID strings), the inverse of
    /// `catProfilePhotoIdentifiers`, so the cat filter, its count, the theme
    /// row and the favourite and memo filters count a linked album's photos
    /// as the cat's page does (11/13). Built with the sets, not per render.
    var catProfilePhotoAssignments: [String: Set<String>] {
        catProfilePhotoSets.assignments
    }

    /// 11/22: when each detected cat photo was taken, for the only-cat-at-home
    /// rule (CatHouseholdIdentityState.homeDerivedProfileIDs). Empty with
    /// fewer than two cats, where the rule never applies.
    var detectedCatPhotoDates: [String: Date] {
        catProfilePhotoSets.takenAt
    }

    private var catProfilePhotoSets: (
        detected: Set<String>,
        takenAt: [String: Date],
        sets: [UUID: Set<String>],
        assignments: [String: Set<String>]
    ) {
        let version = presentationVersion
        let received = receivedPhotoIdentifiers
        if let cached = cachedCatProfilePhotoSets,
           cached.version == version, cached.received == received {
            return (cached.detected, cached.takenAt, cached.sets, cached.assignments)
        }
        let detected = Self.singleCatDetectedPhotoIdentifiers(
            catAssets: presentationSnapshot.catAssets,
            received: received
        )
        let takenAt = (catHouseholdIdentity?.profiles.count ?? 0) > 1
            ? Self.detectedCatPhotoDates(catAssets: presentationSnapshot.catAssets, detected: detected)
            : [:]
        let sets = catHouseholdIdentity?.effectiveAssetIdentifiersByProfile(
            detectedCatAssetIdentifiers: detected,
            detectedCatPhotoDates: takenAt
        ) ?? [:]
        let assignments = CatHouseholdIdentityState.profileIdentifiersByAsset(sets)
        cachedCatProfilePhotoSets = (version, received, detected, takenAt, sets, assignments)
        return (detected, takenAt, sets, assignments)
    }

    private static func singleCatDetectedPhotoIdentifiers(
        catAssets: [AssetRecord],
        received: Set<String>
    ) -> Set<String> {
        var detected = Set<String>(minimumCapacity: catAssets.count)
        for asset in catAssets where !received.contains(asset.localIdentifier) {
            detected.insert(asset.localIdentifier)
        }
        return detected
    }

    private static func detectedCatPhotoDates(
        catAssets: [AssetRecord],
        detected: Set<String>
    ) -> [String: Date] {
        var result = [String: Date](minimumCapacity: detected.count)
        for asset in catAssets where detected.contains(asset.localIdentifier) {
            if let date = asset.creationDate { result[asset.localIdentifier] = date }
        }
        return result
    }

    /// 11/14 確かな猫 for the app's own picks (covers, widgets, works): the
    /// stored best cat confidence reaches 0.7, or the user vouched for the
    /// photo (saved it, included it for a cat, chose it as a key photo, or it
    /// is in a linked album). Cheap: one set lookup, the set built once per
    /// presentation version.
    /// 11/15: with fewer than 20 確かな猫 in the whole library the tiers are
    /// off (CatPickTier.tiersApply) and every cat photo counts.
    func isConfidentCatForPicks(_ asset: AssetRecord) -> Bool {
        let tiers = catPickTiers
        return !tiers.apply || asset.isConfidentCat
            || tiers.vouched.contains(asset.localIdentifier)
    }

    var userVouchedCatPhotoIdentifiers: Set<String> { catPickTiers.vouched }

    /// Built once per presentation version: the vouched set and whether the
    /// library has enough 確かな猫 for the tiers to apply.
    private var catPickTiers: (vouched: Set<String>, apply: Bool) {
        let version = presentationVersion
        if let cached = cachedUserVouchedCatPhotoIdentifiers, cached.version == version {
            return (cached.identifiers, cached.tiersApply)
        }
        let identifiers = catHouseholdIdentity?.userVouchedAssetIdentifiers ?? []
        var confident = 0
        for asset in catAssets where asset.isConfidentCat || identifiers.contains(asset.localIdentifier) {
            confident += 1
            if CatPickTier.tiersApply(confidentPhotoCount: confident) { break }
        }
        let apply = CatPickTier.tiersApply(confidentPhotoCount: confident)
        cachedUserVouchedCatPhotoIdentifiers = (version, identifiers, apply)
        return (identifiers, apply)
    }

    func profileMemberships(for localIdentifier: String) -> [CatAssetProfileMembership] {
        catHouseholdIdentity?.memberships.filter {
            $0.assetLocalIdentifier == localIdentifier
        } ?? []
    }

    private let photoRequestGate = PhotoAccessRequestGate()
    private let authorizationService: PhotoAuthorizationService
    private let scanner: any LibraryScanning
    private let changeTokens: any PhotoLibraryChangeTokenSource
    private let verificationStore: LibraryVerificationStore
    private let albumService: PhotoAlbumService
    private let widgetCacheBuilder: WidgetCacheBuilder
    private var personalReplenishmentTask: Task<Void, Never>?
    private var personalPreparationGeneration = 0
    private let imageLoader: PhotoImageLoader
    private let photoSelector: WeightedPhotoSelector
    private let todayPhotoSelectionStore: TodayPhotoSelectionStore
    private let albumSelector: AlbumCandidateSelector
    private let exporter: JSONExporter
    private let store: LibraryStore?
    private let storeInitializationError: String?
    private let curationStore: CatCandidateCurationStore?
    private let curationStoreInitializationError: String?
    // var: the ledger's path is fixed when the store is made. Made while the
    // iPhone was locked, it points at the "unavailable" path for good, so a
    // retry after unlock makes it again (11/18, TestFlight 388).
    private var identityStore: CatHouseholdIdentityStore?
    private var identityStoreInitializationError: String?
    /// The stores were made, or the start failed, while protected data could
    /// not be read (locked iPhone, prewarm, background launch). Such a failure
    /// is retried by itself once the iPhone is unlocked.
    private var identityStoreMadeWithoutProtectedData = false
    private var startupFailureMayBeLockedFiles = false

    private var hasStarted = false
    private var todayPhotoSelectionState: TodayPhotoSelectionState?
    private var hasFinishedSnapshotLoad = false
    /// nil while loading; false when any candidate/curation store failed.
    /// Direct Widget presentation must obey the same cold-start gate as URLs.
    @Published private(set) var widgetPhotoLibraryLoadSucceeded: Bool?
    /// Loading and failure are different: loading must preserve scanner state
    /// internally, while public candidate surfaces stay hidden. Failure also
    /// makes the internal candidate view empty so managed outputs fail closed.
    private var catIdentityLoadState: CatIdentityLoadState = .loading
    /// The start could not read the app's own records (snapshot, curation,
    /// or the cat ledger). The Photos request cannot begin, so the screens
    /// offer 「もう一度」 (`retryStartup`) instead of a button that does nothing.
    @Published private(set) var startupLoadFailed = false {
        didSet {
            guard startupLoadFailed, !oldValue else { return }
            if identityStoreMadeWithoutProtectedData || !UIApplication.shared.isProtectedDataAvailable {
                startupFailureMayBeLockedFiles = true
            }
        }
    }
    private var candidatePhotoRouteGate = CandidatePhotoRouteGate()
    private var libraryChangePending = false
    private var lastActivationSyncAt: Date?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    /// Scanner events may arrive in reuse-heavy bursts much faster than the UI
    /// can draw. Keep the newest state plus every analyzed record until the
    /// next bounded presentation publication.
    private struct PendingScanProgress {
        var generation: Int
        var state: ScanState
        var analyzedRecords: [AssetRecord]
        var eventCount: Int
    }
    private struct ScanProgressSnapshot {
        var snapshot: LibrarySnapshot
        var state: ScanState
        var catAssetCount: Int
        /// False when every analyzed record equals the one already held.
        var changedRecords: Bool
        /// The merge index of `snapshot.assets`, kept for the next
        /// publication instead of rebuilt (11/20).
        var mergeIndex: [String: Int]? = nil
    }
    private var pendingScanProgress: PendingScanProgress?
    private var scanProgressFlushTask: Task<Void, Never>?
    private var scanProgressFlushSequence = 0
    private var lastScanProgressPublicationUptime: TimeInterval?
    private var cachedReadableSourceSnapshot: (version: LibraryPresentationVersion, snapshot: LibrarySnapshot)?
    private var cachedPresentationSnapshot: (
        version: LibraryPresentationVersion,
        snapshot: LibrarySnapshot
    )?
    /// 11/13 single-cat rule: built once per presentation version (identity
    /// revision included) and received-photo change, never per row or render.
    private var cachedCatProfilePhotoSets: (
        version: LibraryPresentationVersion,
        received: Set<String>,
        detected: Set<String>,
        takenAt: [String: Date],
        sets: [UUID: Set<String>],
        assignments: [String: Set<String>]
    )?
    private var cachedUserVouchedCatPhotoIdentifiers: (
        version: LibraryPresentationVersion,
        identifiers: Set<String>,
        tiersApply: Bool
    )?
    /// Serializes the one-way legacy-to-profiled transition with household
    /// exclusion mutations. Without this queue, an exclusion can commit to
    /// the legacy curation actor while profile creation concurrently makes the
    /// identity ledger canonical before that exclusion is folded in.
    private var catIdentityTransitionTail: Task<Void, Never>?
    private var catIdentityTransitionSequence = 0
    /// PhotoAlbumService awaits PhotoKit and is therefore actor-reentrant. This
    /// explicit tail keeps membership reads/writes non-overlapping and ensures
    /// the newest curation generation is always applied last.
    private var managedOutputMutationTail: Task<Void, Never>?
    private var managedOutputMutationSequence = 0
    private var successfulImageLoadCount = 0
    private var sharedLikeRecords: [String: SharedLikeRecord] = [:]

    /// Existing import provenance survives removal from Favorites and rescans.
    var receivedPhotoIdentifiers: Set<String> {
        Set(sharedLikeRecords.compactMap { $0.value.isReceivedMemoryImport == true ? $0.key : nil })
    }

    private var isManualRescanRequestPending = false
    private var receivedMemoryImportObserver: NSObjectProtocol?
    private var groupSavedCopiesObserver: NSObjectProtocol?
    private var todayDayChangeObserver: NSObjectProtocol?
    private var protectedDataObserver: NSObjectProtocol?
    private var adoptionDayObserver: NSObjectProtocol?
    private var photoLinksObserver: NSObjectProtocol?
    /// nil means no additional in-memory source filter. When an album is
    /// selected this is refreshed from PhotoKit before a scan, so old snapshot
    /// records outside that album disappear from candidate surfaces at once.
    private var selectedSourceAssetIdentifiers: Set<String>? {
        didSet {
            guard oldValue != selectedSourceAssetIdentifiers else { return }
            presentationSourceResolutionRevision &+= 1
            cachedPresentationSnapshot = nil
        }
    }
    private var presentationSourceResolutionRevision = 0
    @Published private var readablePhotoProjection = LibraryReadablePhotoProjection()
    private var readablePhotoResolution: (
        generation: Int,
        task: Task<Set<String>?, Never>
    )?

    private func invalidateReadablePhotoProjection() {
        readablePhotoResolution?.task.cancel()
        readablePhotoResolution = nil
        readablePhotoProjection.invalidate()
        limitedSelectionRefreshPending = false
        presentationSourceResolutionRevision &+= 1
        cachedPresentationSnapshot = nil
        currentAsset = nil
        widgetPhotoLibraryLoadSucceeded = canReadPhotos ? nil : false
#if DEBUG
        if isUIFixture { return }
#endif
        // Revoke shared readers before asynchronous PhotoKit resolution.
        _ = suspendPersonalWidgetAuthority()
        LaunchWork.count("reloadAllTimelines")
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 11/21: a still-limited selection is read again on every return to
    /// the app and every library change. The selection already known stays
    /// until the new one is known (resolveReadablePhotoProjectionIfNeeded
    /// replaces it), so the lists, PDF choices, the Widget's photos and
    /// today's photo are not emptied for a moment and chosen again. A real
    /// change of permission still goes through invalidateReadablePhotoProjection.
    private var limitedSelectionRefreshPending = false

    private func requestLimitedSelectionRefresh() {
        guard authorizationStatus == .limited else { return }
        guard readablePhotoProjection.isResolved else {
            // Nothing known yet, nothing to keep: a read under way may predate
            // this change, so it starts again (no Widget suspension needed).
            readablePhotoResolution?.task.cancel()
            readablePhotoResolution = nil
            readablePhotoProjection.invalidate()
            return
        }
        // A read started before this change may hold the old selection.
        readablePhotoResolution?.task.cancel()
        readablePhotoResolution = nil
        limitedSelectionRefreshPending = true
    }

    private func updatePhotoReadAuthority() {
        invalidateReadablePhotoProjection()
        // Full authorization needs no library-wide query. Normal scan progress
        // and our own managed-album notifications retain their ready catalog.
        if authorizationStatus == .authorized {
            readablePhotoProjection.allowFullLibrary()
        }
    }

    private func resolveReadablePhotoProjectionIfNeeded() async -> Bool {
        guard canReadPhotos else { return false }
        if readablePhotoProjection.isResolved, !limitedSelectionRefreshPending { return true }
#if DEBUG
        if isUIFixture {
            readablePhotoProjection.resolve(Set(snapshot.assets.map(\.localIdentifier)),
                generation: readablePhotoProjection.generation)
            limitedSelectionRefreshPending = false
            return true
        }
#endif
        guard authorizationStatus == .limited else { return false }
        let generation = readablePhotoProjection.generation
        // The selection shown until this read finishes (nil: none known yet).
        let previousIdentifiers = readablePhotoProjection.identifiers
        let task: Task<Set<String>?, Never>
        if let pending = readablePhotoResolution, pending.generation == generation {
            task = pending.task
        } else {
            task = Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return nil }
                let assets = PHAsset.fetchAssets(with: .image, options: nil)
                var identifiers = Set<String>()
                assets.enumerateObjects { asset, _, stop in
                    if Task.isCancelled { stop.pointee = true }
                    else { identifiers.insert(asset.localIdentifier) }
                }
                return Task.isCancelled ? nil : identifiers
            }
            readablePhotoResolution = (generation, task)
        }
        let identifiers = await task.value
        guard generation == readablePhotoProjection.generation else { return false }
        // A permission change can precede its main-actor notification.
        let currentStatus = authorizationService.status
        guard currentStatus == .limited else {
            authorizationStatus = currentStatus
            return readablePhotoProjection.isResolved && !limitedSelectionRefreshPending
        }
        // Another caller already applied this read, or a newer read replaced
        // it (requestLimitedSelectionRefresh): only the current read applies.
        guard let current = readablePhotoResolution, current.task == task else {
            return readablePhotoProjection.isResolved && !limitedSelectionRefreshPending
        }
        readablePhotoResolution = nil
        // A cancelled read keeps the selection already known.
        guard let identifiers else { return false }
        limitedSelectionRefreshPending = false
        if previousIdentifiers == identifiers { return true }
        guard readablePhotoProjection.resolve(identifiers, generation: generation) else { return false }
        if previousIdentifiers != nil {
            // Same permission, another selection: every cache keyed by the
            // presentation version (lists, Widget authority) reads it again.
            presentationSourceResolutionRevision &+= 1
        }
        cachedPresentationSnapshot = nil
        return true
    }

#if DEBUG
    private var isUIFixture = false

    convenience init(uiFixtureSnapshot: LibrarySnapshot,
                     uiFixtureIdentity: CatHouseholdIdentityState? = nil) {
        self.init()
        isUIFixture = true
        hasStarted = true
        hasFinishedSnapshotLoad = true
        catIdentityLoadState = .ready
        catHouseholdIdentity = uiFixtureIdentity
        authorizationStatus = .authorized
        updateUIFixtureSnapshot(uiFixtureSnapshot)
    }

    func updateUIFixtureSnapshot(_ value: LibrarySnapshot) {
        precondition(isUIFixture)
        settings = value.settings
        scanState = value.scanState
        isScanning = value.scanState.phase == .quickScan || value.scanState.phase == .fullScan
        // Uses the exact same publication observer as production updates.
        snapshot = value
        if authorizationStatus == .limited {
            // Fixture authority is the supplied snapshot, never real PhotoKit.
            readablePhotoProjection.resolve(Set(value.assets.map(\.localIdentifier)),
                generation: readablePhotoProjection.generation)
        }
    }

    func setUIFixturePhotoAccess(_ allowed: Bool) {
        precondition(isUIFixture)
        authorizationStatus = allowed ? .authorized : .denied
    }
#endif

    private lazy var libraryObserver = PhotoLibraryObserver { [weak self] in
        guard let self else { return }
        self.libraryChangePending = true
        NotificationCenter.default.post(name: .photoLibraryContentDidChange, object: nil)
        self.scheduleForegroundLibraryChangeScan()
        let previousStatus = self.authorizationStatus
        self.authorizationStatus = self.authorizationService.status
        guard self.authorizationStatus == .limited else {
            if !self.canReadPhotos {
                Task { [weak self] in await self?.clearWidgetOutput(reportErrors: false) }
            }
            return
        }
        // A limited selection can shrink without changing authorizationStatus.
        // 11/21: it is read again; the known selection stays until then.
        if previousStatus == .limited { self.requestLimitedSelectionRefresh() }
        Task { [weak self] in await self?.refreshPhotoSourceAlbums() }
    }

    private var foregroundLibraryChangeTask: Task<Void, Never>?

    /// 11/20: a photo taken, saved or newly chosen (limited access) while the
    /// app stays open is searched without leaving the app first. Changes are
    /// gathered for a few seconds; a running pass is waited for, since it
    /// read the library before the change. The activation check decides,
    /// so a change that touches nothing the scan keeps starts no pass.
    private func scheduleForegroundLibraryChangeScan() {
        libraryChangePending = true
        foregroundLibraryChangeTask?.cancel()
        foregroundLibraryChangeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(3))
                while self?.isScanning == true {
                    try await Task.sleep(for: .seconds(3))
                }
            } catch { return }
            guard let self, self.hasStarted, self.libraryChangePending,
                  UIApplication.shared.applicationState == .active else { return }
            await self.synchronizeOnActive(
                refreshLimitedAccess: false,
                refreshesWidgetsWhenUnchanged: false
            )
        }
    }

    /// `scanner` and `changeTokens` are PhotoKit's except in the DEBUG
    /// launch-work fixture, which walks synthetic records instead.
    init(
        scanner: any LibraryScanning = PhotoLibraryScanner(),
        changeTokens: any PhotoLibraryChangeTokenSource = PhotoKitChangeTokenSource(),
        verificationStore: LibraryVerificationStore = .shared
    ) {
        authorizationService = PhotoAuthorizationService()
        authorizationStatus = authorizationService.status
        self.scanner = scanner
        self.changeTokens = changeTokens
        self.verificationStore = verificationStore
        albumService = PhotoAlbumService()
        imageLoader = PhotoImageLoader()
        widgetCacheBuilder = WidgetCacheBuilder()
        photoSelector = WeightedPhotoSelector()
        let todaySelectionStore = TodayPhotoSelectionStore()
        todayPhotoSelectionStore = todaySelectionStore
        todayPhotoSelectionState = todaySelectionStore.load()
        albumSelector = AlbumCandidateSelector()
        exporter = JSONExporter()

        do {
            store = try LibraryStore()
            storeInitializationError = nil
            SharedLog.app.info("storage", "Shared snapshot store initialized")
        } catch {
            store = nil
            storeInitializationError = Self.userFacingMessage(for: error)
            Self.logError(error, category: "storage", operation: "initialize_store")
        }

        do {
            curationStore = try CatCandidateCurationStore()
            curationStoreInitializationError = nil
            SharedLog.app.info("curation", "Cat candidate curation store initialized")
        } catch {
            curationStore = nil
            curationStoreInitializationError = Self.userFacingMessage(for: error)
            Self.logError(error, category: "curation", operation: "initialize_store")
        }

        (identityStore, identityStoreInitializationError, identityStoreMadeWithoutProtectedData)
            = Self.makeIdentityStore()

        SharedLog.app.info(
            "lifecycle",
            "Application model initialized",
            metadata: [
                "authorization": Self.authorizationName(authorizationStatus),
                "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            ]
        )
        receivedMemoryImportObserver = NotificationCenter.default.addObserver(
            forName: .receivedMemoryImportNeedsRefresh,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let localIdentifier = notification.object as? String
            Task { @MainActor [weak self] in
                await self?.refreshReceivedMemoryImport(
                    localIdentifier: localIdentifier
                )
            }
        }
        // 11/20: a まど photo removed, reported or blocked: its 「お気に入りに追加」
        // copy leaves the app's own photos like a hidden photo (PhotoKit untouched).
        groupSavedCopiesObserver = NotificationCenter.default.addObserver(
            forName: .groupWindowSavedCopiesWithdrawn,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let identifiers = notification.object as? [String] ?? []
            Task { @MainActor [weak self] in
                await self?.withdrawGroupWindowCopies(localIdentifiers: identifiers)
            }
        }
        // 11/16: queue nil. With a queue, posting waits until the main thread
        // runs this; a save off the main thread (the family sync) then held
        // the record locks while the main thread waited for them (a hang).
        adoptionDayObserver = NotificationCenter.default.addObserver(forName: .appRecordsCommitted, object: nil, queue: nil) { [weak self] note in
            guard let url = note.object as? URL, url.deletingLastPathComponent().lastPathComponent == "CatCare" else { return }
            Task { @MainActor [weak self] in self?.objectWillChange.send() }
        }
        // 11/20: saved photo decisions or liked photos reached the records
        // (AppRecordLinkRetry). Read the cat ledger and the likes again.
        photoLinksObserver = NotificationCenter.default.addObserver(forName: .appRecordPhotoLinksApplied, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.reloadAfterPhotoLinksApplied() }
        }
        protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.retryStartupAfterUnlock() }
        }
        todayDayChangeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Includes local midnight and time-zone changes. The pure
                // policy keeps the current photo when the local day is still
                // the same and issues a new receipt only when needed.
                self?.chooseCurrentAssetIfNeeded()
            }
        }
        // 11/21: launching reads nothing yet and changes no permission, so the
        // Widget keeps its photos (no suspension). start() publishes the
        // checked authority, or clears it when the permission is gone.
        if authorizationStatus == .authorized {
            readablePhotoProjection.allowFullLibrary()
        } else if !canReadPhotos {
            widgetPhotoLibraryLoadSucceeded = false
        }
    }

    deinit {
        if let adoptionDayObserver { NotificationCenter.default.removeObserver(adoptionDayObserver) }
        if let photoLinksObserver { NotificationCenter.default.removeObserver(photoLinksObserver) }
        if let receivedMemoryImportObserver {
            NotificationCenter.default.removeObserver(receivedMemoryImportObserver)
        }
        if let groupSavedCopiesObserver { NotificationCenter.default.removeObserver(groupSavedCopiesObserver) }
        if let todayDayChangeObserver {
            NotificationCenter.default.removeObserver(todayDayChangeObserver)
        }
        if let protectedDataObserver { NotificationCenter.default.removeObserver(protectedDataObserver) }
    }

    /// (store, initialization error, made without protected data)
    private static func makeIdentityStore() -> (CatHouseholdIdentityStore?, String?, Bool) {
        let withoutProtectedData = !UIApplication.shared.isProtectedDataAvailable
        do {
            let store = try CatHouseholdIdentityStore()
            SharedLog.app.info("cat-identity", "Cat household identity store initialized")
            return (store, nil, withoutProtectedData)
        } catch {
            Self.logError(error, category: "cat-identity", operation: "initialize_store")
            return (nil, Self.userFacingMessage(for: error), withoutProtectedData)
        }
    }

    /// 11/20: the like was cleared by the まど screen; the copy itself goes out
    /// of every app surface through the same exclusion as a hidden photo.
    private func withdrawGroupWindowCopies(localIdentifiers: [String]) async {
        let identifiers = localIdentifiers.filter { !$0.isEmpty }
        guard !identifiers.isEmpty else { return }
        _ = synchronizeSharedLikes(importLegacyLikes: false, trigger: "group-window-withdrawn")
        await excludeFromCatCandidates(localIdentifiers: identifiers)
    }

    /// Publishes a newly imported Photos asset into the ordinary "思い出"
    /// immediately. A selected scan-source album must not hide an explicit
    /// memory, so the durable snapshot keeps this record even before a later
    /// Vision pass enriches its cat metadata.
    private func refreshReceivedMemoryImport(localIdentifier: String?) async {
        _ = synchronizeSharedLikes(
            importLegacyLikes: false,
            trigger: "received-memory-import"
        )
        guard let localIdentifier,
              sharedLikeRecords[localIdentifier]?.isReceivedMemoryImport == true,
              sharedLikeRecords[localIdentifier]?.isLiked == true,
              !snapshot.assets.contains(where: {
                  $0.localIdentifier == localIdentifier
              })
        else {
            await saveSnapshot(reportErrors: false)
            return
        }

        let result = PHAsset.fetchAssets(
            withLocalIdentifiers: [localIdentifier],
            options: nil
        )
        guard let asset = result.firstObject, asset.mediaType == .image,
              let like = sharedLikeRecords[localIdentifier]
        else { return }

        let modificationDate = asset.modificationDate.map {
            Date(timeIntervalSince1970: floor($0.timeIntervalSince1970))
        }
        var updated = snapshot
        updated.assets.append(AssetRecord(
            localIdentifier: localIdentifier,
            creationDate: asset.creationDate,
            sourceModificationDate: modificationDate,
            sourceModificationDateWasCaptured: true,
            isFavorite: asset.isFavorite,
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            burstIdentifier: asset.burstIdentifier,
            cat: .none,
            // This sentinel means that cat analysis has not completed yet;
            // the explicit memory remains displayable regardless.
            analysisStatus: .unavailableLocally,
            analysisFingerprint: settings.analysisFingerprint,
            analyzedAt: .now,
            albumAnalysisVersion: nil,
            albumTraits: nil,
            liked: true,
            likedAt: like.likedAt,
            lastShownAt: nil,
            shownCount: 0
        ))
        updated.updatedAt = .now
        snapshot = updated
        libraryChangePending = true
        refreshCurrentAsset()
        await saveSnapshot(reportErrors: true)
    }

    func start() async {
#if DEBUG
        if isUIFixture { return }
#endif
        guard !hasStarted else { return }
        hasStarted = true
        Task { @MainActor [weak self] in await self?.maintainRetainedSharingStorage() }
        var startupSnapshotNeedsSave = false
        var loadedScanState: ScanState?
        SharedLog.app.info("lifecycle", "Application startup began")
        guard await loadCatCandidateCuration() else {
            // Curation is part of the candidate authority. Recover only the
            // managed-album identifier from the snapshot so both external
            // outputs can be cleared without publishing any uncurated asset.
            if let store,
               let loaded = try? await store.load() {
                snapshot.albumLocalIdentifier = loaded.albumLocalIdentifier
            } else if let store,
                      let recovered = try? await store.recoverAlbumLocalIdentifier() {
                snapshot.albumLocalIdentifier = recovered
            }
            catIdentityLoadState = .failed
            startupLoadFailed = true
            currentAsset = nil
            hasFinishedSnapshotLoad = true
            discardPendingDeepLink(reason: "candidate-state-unavailable")
            await clearOutputsAfterStartupFailure()
            return
        }

        if let store {
            do {
                let loaded = try await store.load()
                loadedScanState = loaded.scanState
                applySnapshot(loaded, preservingLiveSettings: false)
                let likesChanged = synchronizeSharedLikes(
                    importLegacyLikes: true,
                    trigger: "startup"
                )
                startupSnapshotNeedsSave = likesChanged
                SharedLog.app.info(
                    "storage",
                    "Snapshot loaded",
                    metadata: [
                        "assets": "\(loaded.assets.count)",
                        "cats": "\(loaded.catAssets.count)",
                        "scanPhase": loaded.scanState.phase.rawValue
                    ]
                )
            } catch {
                setError(error)
                snapshot.albumLocalIdentifier = try? await store
                    .recoverAlbumLocalIdentifier()
                catIdentityLoadState = .failed
                startupLoadFailed = true
                currentAsset = nil
                hasFinishedSnapshotLoad = true
                discardPendingDeepLink(reason: "snapshot-state-unavailable")
                await clearOutputsAfterStartupFailure()
                return
            }
        } else if let storeInitializationError {
            errorMessage = storeInitializationError
            catIdentityLoadState = .failed
            startupLoadFailed = true
            currentAsset = nil
            hasFinishedSnapshotLoad = true
            discardPendingDeepLink(reason: "snapshot-store-unavailable")
            await clearOutputsAfterStartupFailure()
            return
        }
        guard await loadCatHouseholdIdentity() else {
            catIdentityLoadState = .failed
            startupLoadFailed = true
            currentAsset = nil
            hasFinishedSnapshotLoad = true
            discardPendingDeepLink(reason: "cat-identity-state-unavailable")
            await clearOutputsAfterStartupFailure()
            return
        }
        // The snapshot was selected before the identity ledger loaded. Apply
        // household exclusions immediately so Home cannot briefly keep a
        // photo that the canonical profiled state has removed.
        reconcileCandidatePostureState()
        chooseCurrentAssetIfNeeded()
        let scanStateWasReconciled = loadedScanState.map {
            $0 != snapshot.scanState
        } ?? false
        if startupSnapshotNeedsSave || scanStateWasReconciled {
            await saveSnapshot(reportErrors: false)
        }
        hasFinishedSnapshotLoad = true
        authorizationStatus = authorizationService.status
        SharedLog.app.info(
            "permission",
            "Photo permission checked",
            metadata: ["status": Self.authorizationName(authorizationStatus)]
        )
        guard canReadPhotos else {
            discardPendingDeepLink(reason: "photo-access-unavailable")
            SharedLog.app.warning("permission", "Photo library is not readable")
            await clearWidgetOutput(reportErrors: false)
            return
        }
        await refreshPhotoSourceAlbums()
        // Reconcile every launch, including the empty state after the final
        // exclusion is restored. Without a persisted output revision receipt,
        // conditional rebuilding cannot distinguish that crash gap from an
        // already-current empty curation state.
        await refreshCandidateOutputsAfterCurationChange(reportErrors: false)
        LaunchWork.count("startOutputsReady")
        libraryObserver.start()
        await synchronizeOnActive(refreshLimitedAccess: false, refreshesWidgetsWhenUnchanged: false)
    }

    /// 「もう一度」 after a failed start: the same start, from the beginning.
    func retryStartup() async {
        guard startupLoadFailed else { return }
        startupLoadFailed = false
        startupFailureMayBeLockedFiles = false
        errorMessage = nil
        catIdentityLoadState = .loading
        // Nothing uses the ledger while the start has failed. Make the store
        // again so its path is chosen now, not while the iPhone was locked.
        (identityStore, identityStoreInitializationError, identityStoreMadeWithoutProtectedData)
            = Self.makeIdentityStore()
        hasStarted = false
        await start()
    }

    /// A start that failed only because the iPhone was locked loads again by
    /// itself after unlock. Nothing is written until the load succeeds.
    private func retryStartupAfterUnlock() async {
        guard startupLoadFailed, startupFailureMayBeLockedFiles,
              UIApplication.shared.isProtectedDataAvailable else { return }
        SharedLog.app.info("lifecycle", "Startup retried after protected data became available")
        await retryStartup()
    }

    func requestAccess() async {
        guard catIdentityLoadState == .ready else {
            logCandidateAuthorityUnavailable(operation: "request_access")
            return
        }
        guard let answer = await photoRequestGate.request(status: authorizationStatus, prompt: {
            self.errorMessage = nil
            SharedLog.app.info("permission", "Photo permission request started")
            return await self.authorizationService.requestAuthorization()
        }) else { return }
        authorizationStatus = answer
        SharedLog.app.info(
            "permission",
            "Photo permission request finished",
            metadata: ["status": Self.authorizationName(authorizationStatus)]
        )
        guard canReadPhotos else {
            await clearWidgetOutput(reportErrors: false)
            return
        }
        UsageCounter.shared.count(.photoAccessGranted)  // Usage (11/7): the prompt was answered with access.
        await refreshPhotoSourceAlbums()
        guard photoSourceStatus != .unavailable else { return }
        libraryObserver.start()
        libraryChangePending = true
        await launchScan(forceFullAnalysis: scanState.requiresFullRescan)
    }

    func presentLimitedPicker(from viewController: UIViewController) {
        authorizationService.presentLimitedLibraryPicker(from: viewController) { [weak self] in
            self?.scheduleForegroundLibraryChangeScan()
        }
    }

    func syncOnActive() async {
        if startupLoadFailed {
            await retryStartupAfterUnlock()
            // A successful retry already ran the activation sync in start().
            if !startupLoadFailed { return }
        }
        await synchronizeOnActive(refreshLimitedAccess: true, refreshesWidgetsWhenUnchanged: true)
    }

    private func synchronizeOnActive(refreshLimitedAccess: Bool, refreshesWidgetsWhenUnchanged: Bool) async {
#if DEBUG
        if isUIFixture { return }
#endif
        Task { @MainActor [weak self] in await self?.maintainRetainedSharingStorage() }
        guard catIdentityLoadState == .ready else {
            logCandidateAuthorityUnavailable(operation: "sync_on_active")
            return
        }
        authorizationStatus = authorizationService.status
        // Limited selections may change while inactive even if the status is
        // still .limited. A normal authorized activation needs no extra fetch.
        if refreshLimitedAccess, isLimitedAccess, readablePhotoProjection.isResolved {
            // 11/21: read again, but keep the known selection until then.
            requestLimitedSelectionRefresh()
        }
        let likesChanged = synchronizeSharedLikes(
            importLegacyLikes: true,
            trigger: "foreground"
        )
        if likesChanged {
            await saveSnapshot(reportErrors: false)
        }
        SharedLog.app.debug(
            "lifecycle",
            "Foreground synchronization requested",
            metadata: [
                "authorization": Self.authorizationName(authorizationStatus),
                "libraryChangePending": "\(libraryChangePending)"
            ]
        )
        guard canReadPhotos else {
            await clearWidgetOutput(reportErrors: false)
            return
        }
        await refreshPhotoSourceAlbums()
        libraryObserver.start()

        guard photoSourceStatus != .unavailable else {
            SharedLog.app.warning(
                "curation",
                "Selected photo source is unavailable; previous candidates retained"
            )
            return
        }

        // 11/20: back from a banner or Control Center the running pass goes
        // on; only a change in Photos replaces it (which reuses its results).
        if isScanning, !libraryChangePending { return }
        if let lastActivationSyncAt,
           Date().timeIntervalSince(lastActivationSyncAt) < 2,
           !libraryChangePending,
           scanState.phase == .completed {
            return
        }
        lastActivationSyncAt = .now
        libraryChangePending = false
        LaunchWork.count("activationCheck")
        let forceFullAnalysis = scanState.requiresFullRescan
        // 11/14: no pass when Photos has changed nothing the scan keeps since
        // the last completed one (see LibraryVerificationPolicy). The linked
        // albums, today's photo and the Widget authority were refreshed above.
        if !forceFullAnalysis, await libraryIsUnchangedSinceLastPass() {
            LaunchWork.count("verificationSkipped")
            if refreshesWidgetsWhenUnchanged { scheduleIdleWidgetRefresh() }
            return
        }
        // A pass after the first one waits for the screen to settle and runs
        // below the screen's priority; a first or resumed pass is unchanged.
        let isVerification = !forceFullAnalysis && scanState.phase == .completed
            && scanState.lastScannedAt != nil
        if isVerification {
            // Not cancellable: a cancelled caller (a view's task) must not
            // drop the pass, which before this wait never depended on it.
            try? await Task.sleep(for: .milliseconds(1_500))
            // Only leaving for the background postpones it (a system alert
            // or Control Center makes the app inactive, not gone).
            guard UIApplication.shared.applicationState != .background else {
                LaunchWork.count("verificationDeferred")
                libraryChangePending = true
                return
            }
        }
        await launchScan(forceFullAnalysis: forceFullAnalysis, isVerification: isVerification)
    }

    /// Reads Photos' change history off the main thread. A skip moves the
    /// stored token forward, so benign updates are not compared again.
    private func libraryIsUnchangedSinceLastPass() async -> Bool {
        guard let receipt = verificationStore.receipt else { return false }
        let snapshot = self.snapshot
        let source = catCandidateCuration.sourceAlbumIdentifier
        let limited = isLimitedAccess
        let tokens = changeTokens
        let (decision, token) = await Task.detached(priority: .utility) {
            () -> (LibraryVerificationPolicy.Decision, Data?) in
            let token = tokens.currentToken()
            let check = tokens.changes(since: receipt.token, maximumUpdated: 2_000)
            return (LibraryVerificationPolicy.decide(
                receipt: receipt, snapshot: snapshot, sourceAlbumIdentifier: source,
                isLimitedAccess: limited, forceFullAnalysis: false, now: .now, check: check), token)
        }.value
        guard decision == .skip, let token else { return false }
        var advanced = receipt
        advanced.token = token
        verificationStore.saveReceipt(advanced)
        return true
    }

    private var idleWidgetRefreshTask: Task<Void, Never>?

    /// Back from the background with nothing new in Photos: the Widget's
    /// images are still topped up, once the screen has settled.
    private func scheduleIdleWidgetRefresh() {
        idleWidgetRefreshTask?.cancel()
        idleWidgetRefreshTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, !Task.isCancelled,
                  UIApplication.shared.applicationState == .active else { return }
            await self.refreshManagedOutputs(reportErrors: false)
        }
    }

    func rescan() async {
        guard !isManualRescanRequestPending else { return }
        isManualRescanRequestPending = true
        defer { isManualRescanRequestPending = false }
        guard catIdentityLoadState == .ready else {
            // 11/20: after a failed start, 「もう一度」 runs the start again
            // (the same as the first run's). Nothing is reset or deleted.
            if startupLoadFailed {
                await retryStartup()
                return
            }
            logCandidateAuthorityUnavailable(operation: "full_rescan")
            return
        }
        guard canReadPhotos else {
            setError(NekoWidgetError.photoAccessDenied)
            return
        }
        errorMessage = nil
        // 11/20: the photos found so far stay shown until the rescan
        // replaces them (AppSettings.supersededAnalysisFingerprints).
        settings = settings.startingRescan()
        SharedLog.app.info(
            "scan",
            "Full rescan requested by user",
            metadata: ["analysisRevision": "\(settings.analysisRevision)"]
        )
        snapshot.settings = settings
        scanState.requiresFullRescan = true
        scanState.purpose = .manualRescan
        snapshot.scanState = scanState
        await saveSnapshot(reportErrors: false)
        await launchScan(forceFullAnalysis: true)
    }

    /// Continues a stopped or failed search where it left off. Unlike
    /// `rescan()`, the analysis revision is kept, so every photo already
    /// analysed under the current settings is reused and nothing shown goes.
    func resumeScan() async {
        guard catIdentityLoadState == .ready else {
            logCandidateAuthorityUnavailable(operation: "resume_scan")
            return
        }
        guard canReadPhotos else {
            setError(NekoWidgetError.photoAccessDenied)
            return
        }
        guard !isScanning, photoSourceStatus != .unavailable else { return }
        errorMessage = nil
        SharedLog.app.info("scan", "Scan resume requested by user")
        await launchScan(forceFullAnalysis: scanState.requiresFullRescan)
    }

    func suspendScan() {
#if DEBUG
        if isUIFixture { return }
#endif
        personalReplenishmentTask?.cancel()
        personalPreparationGeneration += 1
        guard isScanning else { return }
        let suspendedGeneration = scanGeneration
        var cancelled = latestScanProgressState(generation: suspendedGeneration)
        cancelled.phase = .cancelled
        publishTerminalScanProgress(
            cancelled,
            generation: suspendedGeneration,
            operation: "suspend"
        )
        scanGeneration += 1
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        ScanActivity.shared.passEnded()
        libraryChangePending = true
        SharedLog.app.info(
            "scan",
            "Scan suspended because the app left the foreground",
            metadata: [
                "generation": "\(scanGeneration)",
                "scanned": "\(scanState.scannedAssets)",
                "total": "\(scanState.totalAssets)"
            ]
        )
        Task { [snapshot, store] in
            try? await store?.save(snapshot)
        }
    }

    func setMemorySaved(id localIdentifier: String, isSaved: Bool) async {
        guard candidateAuthorityIsReady(operation: "set_memory_saved") else { return }
        guard let index = snapshot.assets.firstIndex(where: {
            $0.localIdentifier == localIdentifier
        }) else { return }

        errorMessage = nil
        let mutation: SharedLikeMutation
        do {
            mutation = try SharedLikeStore.set(
                localIdentifier: localIdentifier,
                isLiked: isSaved,
                at: .now,
                source: "app"
            )
        } catch {
            Self.logError(error, category: "like", operation: "set_shared_like")
            setError(error)
            return
        }

        sharedLikeRecords[localIdentifier] = mutation.record
        refreshLikeInteractionState()
        // Publish one new value instead of mutating a field inside the
        // @Published snapshot. The explicit assignment is what makes every
        // count/list backed by `likedAssets` refresh in the same run-loop turn.
        var updatedSnapshot = snapshot
        Self.applySharedLikeRecord(mutation.record, at: index, to: &updatedSnapshot)
        updatedSnapshot.updatedAt = .now
        snapshot = updatedSnapshot
        if mutation.record.isLiked, !mutation.previousIsLiked { UsageCounter.shared.count(.photoFavorited) }  // Usage (11/7)
        NotificationCenter.default.post(
            name: .confirmedMemorySavedStateChanged,
            object: ConfirmedMemorySavedState(localIdentifier: localIdentifier, isSaved: mutation.record.isLiked)
        )
        SharedLog.app.info(
            "like",
            "Memory saved state set",
            metadata: [
                "asset": SharedLog.shortHash(localIdentifier),
                "changedAt": Self.iso8601String(mutation.record.changedAt),
                "liked": "\(mutation.record.isLiked)",
                "previousLiked": "\(mutation.previousIsLiked)",
                "source": "app"
            ]
        )
        refreshCurrentAsset()
        await saveSnapshot(reportErrors: true)

        // Refill only missing candidates. Saving must not reset the persisted
        // rotation or replace a newer manual photo with this old entry.
        await rebuildWidgetCache(reportErrors: false)
    }

    func selectAsset(id localIdentifier: String?) {
        selectedAssetIdentifier = localIdentifier
    }

    func refreshPhotoSourceAlbums() async {
        guard candidateAuthorityIsReady(operation: "refresh_photo_sources") else { return }
        selectedSourceAssetIdentifiers = catCandidateCuration
            .lastKnownSourceAssetIdentifierSet
        guard canReadPhotos else {
            photoSourceAlbums = []
            photoSourceStatus = catCandidateCuration.usesSelectedAlbum
                ? .unavailable
                : .allLibrary
            unavailableProfilePhotoAlbumIdentifiers = Set(
                catHouseholdIdentity?.profiles.compactMap {
                    $0.photoAlbumLink?.localIdentifier
                } ?? []
            )
            profilePhotoAlbumAssetDates = [:]
            await reconcilePersonalWidgetReadAuthority()
            return
        }
        guard await resolveReadablePhotoProjectionIfNeeded() else {
            // Keep the suspension if the read was cancelled or superseded.
            await reconcilePersonalWidgetReadAuthority()
            // 11/20: a Widget photo waiting on this read gets an answer: the
            // sheet's 「この写真は開けません」, unless a newer read is under way
            // (it opens the photo when it finishes).
            if readablePhotoResolution == nil, !readablePhotoProjection.isResolved,
               widgetPhotoLibraryLoadSucceeded == nil {
                widgetPhotoLibraryLoadSucceeded = false
            }
            return
        }
        // Counting every album's photos is PhotoKit work: off the main
        // thread (11/14), and published only when it changed.
        let managedAlbum = snapshot.albumLocalIdentifier
        let albums = await Task.detached(priority: .utility) {
            PhotoSourceAlbumCatalog.availableAlbums(excluding: managedAlbum)
        }.value
        LaunchWork.count("albumCatalog")
        if photoSourceAlbums != albums { photoSourceAlbums = albums }
        let sourceStatus = PhotoSourceAlbumCatalog.status(
            sourceAlbumIdentifier: catCandidateCuration.sourceAlbumIdentifier,
            in: albums
        )
        if photoSourceStatus != sourceStatus { photoSourceStatus = sourceStatus }
        if let sourceAlbumIdentifier = catCandidateCuration.sourceAlbumIdentifier,
           photoSourceStatus != .unavailable {
            do {
                let accessibleIdentifiers = try PhotoSourceAlbumCatalog
                    .accessibleImageAssetIdentifiers(
                        sourceAlbumIdentifier: sourceAlbumIdentifier
                    )
                // With limited Photos access, an existing album can look empty
                // because none of its members are currently authorized. PhotoKit
                // cannot distinguish that from a genuinely empty album. Preserve
                // the last scoped result instead of destructively publishing an
                // empty scan; the user can expand access or select another source.
                if authorizationStatus == .limited,
                   accessibleIdentifiers.isEmpty {
                    photoSourceStatus = .unavailable
                } else {
                    if let curationStore {
                        do {
                            let refreshed = try await curationStore
                                .refreshingSourceMembership(
                                    localIdentifier: sourceAlbumIdentifier,
                                    assetIdentifiers: Array(accessibleIdentifiers)
                                )
                            if applyNewestCurationState(refreshed) {
                                await acknowledgeLegacyCurationState(refreshed)
                            }
                        } catch {
                            // Keep this session narrowed to the successfully
                            // resolved set, but surface that crash-safe storage
                            // could not be refreshed.
                            selectedSourceAssetIdentifiers = accessibleIdentifiers
                            Self.logError(
                                error,
                                category: "curation",
                                operation: "refresh_source_membership"
                            )
                            setError(error)
                        }
                    } else {
                        selectedSourceAssetIdentifiers = accessibleIdentifiers
                    }
                }
            } catch {
                photoSourceStatus = .unavailable
                // Preserve a previous, narrower membership set if the album
                // disappears between catalog and asset fetch.
            }
        } else if !catCandidateCuration.usesSelectedAlbum {
            selectedSourceAssetIdentifiers = nil
        }
        await refreshProfilePhotoAlbumLinks(availableAlbums: albums)
        reconcileCandidatePostureState()
        chooseCurrentAssetIfNeeded()
        // An unavailable source still needs the newly resolved limited authority
        // before foreground synchronization takes its early return.
        await reconcilePersonalWidgetReadAuthority()
        if hasFinishedSnapshotLoad { openPendingDeepLinkIfNeeded() }
    }

    private func refreshProfilePhotoAlbumLinks(
        availableAlbums: [PhotoSourceAlbumOption]
    ) async {
        guard let identity = catHouseholdIdentity,
              identity.mode == .profiled else {
            profilePhotoAlbumAssetDates = [:]
            unavailableProfilePhotoAlbumIdentifiers = []
            return
        }
        let availableIdentifiers = Set(availableAlbums.map(\.localIdentifier))
        let links = identity.profiles.compactMap { profile in
            profile.photoAlbumLink.map { (profile.id, $0) }
        }
        guard !links.isEmpty else {
            profilePhotoAlbumAssetDates = [:]
            unavailableProfilePhotoAlbumIdentifiers = []
            return
        }

        var assetsByAlbum: [String: [PhotoSourceAlbumAssetMetadata]] = [:]
        var unavailableIdentifiers = Set(
            links.map { $0.1.localIdentifier }
        ).subtracting(availableIdentifiers)
        for albumIdentifier in Set(links.map { $0.1.localIdentifier })
        where availableIdentifiers.contains(albumIdentifier) {
            do {
                let assets = try await Task.detached(priority: .utility) {
                    try PhotoSourceAlbumCatalog.accessibleImageAssets(
                        sourceAlbumIdentifier: albumIdentifier
                    )
                }.value
                assetsByAlbum[albumIdentifier] = assets
            } catch {
                unavailableIdentifiers.insert(albumIdentifier)
                Self.logError(
                    error,
                    category: "cat-identity",
                    operation: "refresh_profile_album"
                )
            }
        }
        var dates: [String: Date] = [:]
        for assets in assetsByAlbum.values {
            for asset in assets {
                if let creationDate = asset.creationDate {
                    dates[asset.localIdentifier] = creationDate
                }
            }
        }
        if profilePhotoAlbumAssetDates != dates { profilePhotoAlbumAssetDates = dates }

        let updates = links.compactMap { profileID, link -> (UUID, String, [String])? in
            guard let assets = assetsByAlbum[link.localIdentifier] else { return nil }
            let resolution = CatProfilePhotoAlbumRefreshPolicy.resolve(
                lastKnownAssetLocalIdentifiers: link.lastKnownAssetLocalIdentifiers,
                accessibleAssetLocalIdentifiers: assets.map(\.localIdentifier),
                hasLimitedPhotosAccess: authorizationStatus == .limited
            )
            if resolution.shouldWarnAccessIsIncomplete {
                unavailableIdentifiers.insert(link.localIdentifier)
            }
            return (
                profileID,
                link.localIdentifier,
                assets.map(\.localIdentifier)
            )
        }
        if unavailableProfilePhotoAlbumIdentifiers != unavailableIdentifiers {
            unavailableProfilePhotoAlbumIdentifiers = unavailableIdentifiers
        }
        guard !updates.isEmpty else { return }
        do {
            let hasLimitedPhotosAccess = authorizationStatus == .limited
            _ = try await mutateCatHouseholdIdentity { state in
                for update in updates {
                    let latestLastKnown = state.profiles.first(where: {
                        $0.id == update.0
                    })?.photoAlbumLink?.lastKnownAssetLocalIdentifiers ?? []
                    let resolution = CatProfilePhotoAlbumRefreshPolicy.resolve(
                        lastKnownAssetLocalIdentifiers: latestLastKnown,
                        accessibleAssetLocalIdentifiers: update.2,
                        hasLimitedPhotosAccess: hasLimitedPhotosAccess
                    )
                    state.refreshProfilePhotoAlbumLink(
                        profileID: update.0,
                        localIdentifier: update.1,
                        assetLocalIdentifiers: resolution.assetLocalIdentifiers
                    )
                }
            }
        } catch {
            Self.logError(
                error,
                category: "cat-identity",
                operation: "save_profile_album_refresh"
            )
        }
    }

    /// Removes candidates from app-managed surfaces only. PhotoKit is never
    /// mutated, and likes remain in their independent user-state ledger.
    func excludeFromCatCandidates(localIdentifiers: [String]) async {
        guard candidateAuthorityIsReady(operation: "exclude_candidates") else { return }
        await serializeCatIdentityTransition {
            await self.performExcludeFromCatCandidates(
                localIdentifiers: localIdentifiers
            )
        }
    }

    private func performExcludeFromCatCandidates(
        localIdentifiers: [String]
    ) async {
        let identifiers = Array(Set(localIdentifiers)).filter { !$0.isEmpty }
        guard !identifiers.isEmpty else { return }
        guard suspendPersonalWidgetAuthority() else { return }
        defer { _ = try? synchronizePersonalWidgetAuthority() }
        let legacyCurationIsCanonical = catHouseholdIdentity?.mode == .legacyUnscoped
        if catHouseholdIdentity != nil, !legacyCurationIsCanonical {
            do {
                _ = try await mutateCatHouseholdIdentity { state in
                    state.setGloballyExcluded(
                        true,
                        assetLocalIdentifiers: identifiers
                    )
                }
            } catch {
                Self.logError(error, category: "cat-identity", operation: "exclude_global")
                setError(error)
                return
            }
        }
        guard let curationStore else {
            if legacyCurationIsCanonical {
                errorMessage = curationStoreInitializationError
                    ?? NSLocalizedString("設定を保存できませんでした。アプリを開き直して、もう一度お試しください。", comment: "")
                return
            }
            // In profiled mode the identity ledger is canonical. Continue to
            // update visible outputs even if the compatibility mirror is gone.
            if catHouseholdIdentity != nil {
                chooseCurrentAssetIfNeeded()
                await refreshCandidateOutputsAfterCurationChange()
            }
            return
        }
        do {
            let updated = try await curationStore.excluding(
                localIdentifiers: identifiers
            )
            let appliedReturnedState = applyNewestCurationState(updated)
            if legacyCurationIsCanonical {
                await acknowledgeLegacyCurationState(
                    appliedReturnedState ? updated : catCandidateCuration
                )
            }
            reconcileCandidatePostureState()
            SharedLog.app.info(
                "curation",
                "Photos excluded from cat candidate surfaces",
                metadata: [
                    "changedRequestCount": "\(identifiers.count)",
                    "excludedTotal": "\(catCandidateCuration.excludedAssets.count)"
                ]
            )
            chooseCurrentAssetIfNeeded()
            await refreshCandidateOutputsAfterCurationChange()
        } catch {
            Self.logError(error, category: "curation", operation: "exclude_candidates")
            setError(error)
            if catHouseholdIdentity != nil {
                chooseCurrentAssetIfNeeded()
                await refreshCandidateOutputsAfterCurationChange(reportErrors: false)
            }
        }
    }

    func restoreCatCandidates(localIdentifiers: [String]) async {
        guard candidateAuthorityIsReady(operation: "restore_candidates") else { return }
        await serializeCatIdentityTransition {
            await self.performRestoreCatCandidates(
                localIdentifiers: localIdentifiers
            )
        }
    }

    private func performRestoreCatCandidates(
        localIdentifiers: [String]
    ) async {
        let identifiers = Array(Set(localIdentifiers)).filter { !$0.isEmpty }
        guard !identifiers.isEmpty else { return }
        let legacyCurationIsCanonical = catHouseholdIdentity?.mode == .legacyUnscoped
        if catHouseholdIdentity != nil, !legacyCurationIsCanonical {
            do {
                _ = try await mutateCatHouseholdIdentity { state in
                    state.setGloballyExcluded(
                        false,
                        assetLocalIdentifiers: identifiers
                    )
                }
            } catch {
                Self.logError(error, category: "cat-identity", operation: "restore_global")
                setError(error)
                return
            }
        }
        guard let curationStore else {
            if legacyCurationIsCanonical {
                errorMessage = curationStoreInitializationError
                    ?? NSLocalizedString("設定を保存できませんでした。アプリを開き直して、もう一度お試しください。", comment: "")
                return
            }
            if catHouseholdIdentity != nil {
                chooseCurrentAssetIfNeeded()
                await refreshCandidateOutputsAfterCurationChange()
            }
            return
        }
        do {
            let updated = try await curationStore.restoring(
                localIdentifiers: identifiers
            )
            let appliedReturnedState = applyNewestCurationState(updated)
            if legacyCurationIsCanonical {
                await acknowledgeLegacyCurationState(
                    appliedReturnedState ? updated : catCandidateCuration
                )
            }
            reconcileCandidatePostureState()
            SharedLog.app.info(
                "curation",
                "Photos restored to cat candidate surfaces",
                metadata: [
                    "changedRequestCount": "\(identifiers.count)",
                    "excludedTotal": "\(catCandidateCuration.excludedAssets.count)"
                ]
            )
            chooseCurrentAssetIfNeeded()
            await refreshCandidateOutputsAfterCurationChange()
        } catch {
            Self.logError(error, category: "curation", operation: "restore_candidates")
            setError(error)
            if catHouseholdIdentity != nil {
                chooseCurrentAssetIfNeeded()
                await refreshCandidateOutputsAfterCurationChange(reportErrors: false)
            }
        }
    }

    func selectPhotoSourceAlbum(localIdentifier: String?) async {
        await serializeCatIdentityTransition {
            await self.performSelectPhotoSourceAlbum(localIdentifier: localIdentifier)
        }
    }

    private func performSelectPhotoSourceAlbum(localIdentifier: String?) async {
        guard suspendPersonalWidgetAuthority() else { return }
        defer { _ = try? synchronizePersonalWidgetAuthority() }
        guard candidateAuthorityIsReady(operation: "select_photo_source") else { return }
        guard canReadPhotos, let curationStore else {
            setError(NekoWidgetError.photoAccessDenied)
            return
        }
        await refreshPhotoSourceAlbums()
        if let localIdentifier,
           !photoSourceAlbums.contains(where: { $0.localIdentifier == localIdentifier }) {
            setError(CatCandidateCurationError.selectedSourceUnavailable)
            return
        }
        do {
            let resolvedIdentifiers: [String]?
            if let localIdentifier {
                let accessibleIdentifiers = try PhotoSourceAlbumCatalog
                    .accessibleImageAssetIdentifiers(
                        sourceAlbumIdentifier: localIdentifier
                    )
                guard authorizationStatus != .limited
                        || !accessibleIdentifiers.isEmpty else {
                    setError(CatCandidateCurationError.selectedSourceUnavailable)
                    return
                }
                resolvedIdentifiers = Array(accessibleIdentifiers)
            } else {
                resolvedIdentifiers = nil
            }
            let updated = try await curationStore.selectingSourceAlbum(
                localIdentifier: localIdentifier,
                assetIdentifiers: resolvedIdentifiers
            )
            let changed = updated != catCandidateCuration
            guard applyNewestCurationState(updated) else { return }
            await acknowledgeLegacyCurationState(updated)
            guard changed else { return }
            await refreshPhotoSourceAlbums()
            // A newer source mutation may have completed while PhotoKit or the
            // store actor was awaited. Never continue old-source side effects.
            guard catCandidateCuration.sourceAlbumIdentifier == localIdentifier else { return }
            guard photoSourceStatus != .unavailable else {
                chooseCurrentAssetIfNeeded()
                await refreshCandidateOutputsAfterCurationChange(reportErrors: true)
                setError(CatCandidateCurationError.selectedSourceUnavailable)
                return
            }
            SharedLog.app.info(
                "curation",
                "Photo scan source changed",
                metadata: [
                    "source": localIdentifier == nil ? "all-library" : "selected-album"
                ]
            )
            libraryChangePending = false
            chooseCurrentAssetIfNeeded()
            Task { [weak self] in
                guard let self else { return }
                await self.refreshCandidateOutputsAfterCurationChange()
                guard self.catCandidateCuration.sourceAlbumIdentifier
                        == localIdentifier else { return }
                // A threshold change can arm a required primary pass while this
                // task is waiting behind an external-output generation. Read the
                // live flag so a stale source task cannot downgrade that pass.
                await self.launchScan(
                    forceFullAnalysis: self.scanState.requiresFullRescan
                )
            }
        } catch {
            Self.logError(error, category: "curation", operation: "select_photo_source")
            setError(error)
        }
    }

    /// Records only a bounded aggregate keyed by an ASCII product identifier.
    /// Album titles, photo identifiers, dates and location data are excluded so
    /// the local diagnostic can be shared without exposing library metadata.
    func recordAlbumOpened(key: String, group: String) async {
        guard candidateAuthorityIsReady(operation: "record_album_open") else { return }
        guard let safeKey = Self.albumUsageToken(key),
              let safeGroup = Self.albumUsageToken(group) else {
            SharedLog.app.warning(
                "album-usage",
                "Rejected invalid grouped album usage key"
            )
            return
        }

        var updated = snapshot
        var usage = updated.albumUsage ?? .empty
        usage.recordOpen(key: safeKey, group: safeGroup)
        updated.albumUsage = usage
        updated.updatedAt = .now
        snapshot = updated

        let openCount = usage.records.first(where: { $0.key == safeKey })?.openCount ?? 1
        SharedLog.app.info(
            "album-usage",
            "Grouped album opened",
            metadata: [
                "album": safeKey,
                "group": safeGroup,
                "openCount": "\(openCount)"
            ]
        )
        await saveSnapshot(reportErrors: false)
    }

    /// Pulls the canonical App Group value into the app without starting a
    /// photo-library scan. Widget deep links call this before routing so the
    /// destination and the global count observe the same like state.
    func syncLikesForPresentation(trigger: String) async {
        guard candidateAuthorityIsReady(operation: "sync_likes_for_presentation") else {
            return
        }
        let likesChanged = synchronizeSharedLikes(
            importLegacyLikes: false,
            trigger: trigger
        )
        guard likesChanged, hasFinishedSnapshotLoad else { return }
        await saveSnapshot(reportErrors: false)
    }

    /// 11/20: AppRecordLinkRetry brought saved photo decisions or liked
    /// photos onto photos that are here now. Read both again, the same way a
    /// newer ledger revision or a Widget like is read.
    private func reloadAfterPhotoLinksApplied() async {
        if catIdentityLoadState == .ready, let identityStore,
           let latest = try? await identityStore.load(),
           latest.mutationRevision > (catHouseholdIdentity?.mutationRevision ?? -1) {
            catHouseholdIdentity = latest
        }
        await syncLikesForPresentation(trigger: "restored-likes")
    }

    func createOrUpdateAlbum() async {
        guard candidateAuthorityIsReady(operation: "create_or_update_album") else {
            return
        }
        await createOrUpdateAlbum(reportErrors: true)
    }

    func rebuildAlbum() async {
        await createOrUpdateAlbum()
    }

    /// Persists the birthday/adoption day without invalidating Vision results
    /// or rebuilding PhotoKit/Widget outputs. Curated time albums are derived
    /// directly from this published setting and regroup immediately.
    func updateCatLifeReference(_ reference: CatLifeReference?) async {
        await serializeCatIdentityTransition {
            await self.performUpdateCatLifeReference(reference)
        }
    }

    private func performUpdateCatLifeReference(_ reference: CatLifeReference?) async {
        guard candidateAuthorityIsReady(operation: "update_cat_life_reference") else {
            return
        }
        var normalized = settings
        normalized.catLifeReference = reference
        normalized = normalized.normalized()
        guard normalized.catLifeReference != settings.catLifeReference else { return }

        if catHouseholdIdentity?.mode == .legacyUnscoped {
            do {
                _ = try await mutateCatHouseholdIdentity { state in
                    state = state.reconcilingLegacyUnscoped(lifeReference: normalized.catLifeReference, curation: self.catCandidateCuration)
                }
            } catch { setError(error); return }
        }

        settings = normalized
        snapshot.settings = normalized
        snapshot.updatedAt = .now
        SharedLog.app.info(
            "settings",
            "Cat life reference updated",
            metadata: [
                "configured": "\(normalized.catLifeReference != nil)",
                "kind": normalized.catLifeReference?.kind.rawValue ?? "none"
            ]
        )
        await saveSnapshot(reportErrors: true)
    }

    func exportCatProfileDates() throws -> Data {
        guard catIdentityLoadState == .ready, let current = catHouseholdIdentity else {
            throw CatProfileTransferError.notReady
        }
        var memberships: [String: [UUID]] = [:]
        for profile in current.profiles {
            for identifier in current.confirmedAssetIdentifiers(for: profile.id) {
                memberships[identifier, default: []].append(profile.id)
            }
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(memberships.keys), options: nil)
        var photos: [CatProfileTransfer.Photo] = []
        assets.enumerateObjects { asset, _, _ in
            guard let metadata = Self.transferMetadata(asset), let profiles = memberships[asset.localIdentifier] else { return }
            photos.append(.init(id: UUID(), metadata: metadata, profileIDs: profiles))
        }
        var transfer = try CatProfileTransfer(profiles: current.profiles, photos: photos)
        // 11/20: the file carries 旅立った日 too, as 保存 does.
        let profileKeys = Set(current.profiles.map(\.id.uuidString))
        let days = (CatFarewellDay.decodeAll(UserDefaults.standard.string(forKey: CatFarewell.key) ?? "") ?? [:])
            .filter { profileKeys.contains($0.key) }
        transfer.farewellDays = days.isEmpty ? nil : days
        return try transfer.encoded()
    }

    private static func transferMetadata(_ asset: PHAsset) -> CatProfileTransfer.PhotoMetadata? {
        guard let date = asset.creationDate else { return nil }
        let value = CatProfileTransfer.PhotoMetadata(creationDate: date, width: asset.pixelWidth,
            height: asset.pixelHeight, mediaType: asset.mediaType.rawValue, duration: asset.duration)
        return value.isValid ? value : nil
    }

    private func transferPhotoCandidates(_ transfer: CatProfileTransfer) -> [CatProfileTransferCandidate] {
        let metadata = Set((transfer.photos ?? []).map(\.metadata))
        guard !metadata.isEmpty else { return [] }
        // PhotoKit filters metadata; no original photo is requested or uploaded.
        let intervals = Set(metadata.map(\.creationDate)).sorted().map { date in
            NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                date as NSDate, date.addingTimeInterval(1) as NSDate)
        }
        var result: [CatProfileTransferCandidate] = []
        for start in stride(from: 0, to: intervals.count, by: 100) {
            let options = PHFetchOptions()
            options.predicate = NSCompoundPredicate(orPredicateWithSubpredicates:
                Array(intervals[start..<min(start + 100, intervals.count)]))
            PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
                guard let value = Self.transferMetadata(asset), metadata.contains(value) else { return }
                result.append(.init(localIdentifier: asset.localIdentifier, metadata: value))
            }
        }
        return result.sorted { $0.localIdentifier < $1.localIdentifier }
    }

    func previewCatProfileImport(_ data: Data) throws -> CatProfileImportPreview {
        guard catIdentityLoadState == .ready, let current = catHouseholdIdentity else {
            throw CatProfileTransferError.notReady
        }
        // 11/14: at most 10 cats come in, the first ones in the file.
        let (transfer, wasLimited) = try CatProfileTransfer.decode(data).limitedToCatProfileLimit()
        let reconciled = current.reconcilingLegacyUnscoped(
            lifeReference: settings.catLifeReference, curation: catCandidateCuration
        )
        let proposed = try transfer.applying(
            to: reconciled, expectedRevision: current.mutationRevision,
            legacyCuration: catCandidateCuration, legacyLifeReference: settings.catLifeReference
        )
        let candidates = transferPhotoCandidates(transfer)
        // 11/21: the same plan `applying` follows: only cats that come in are
        // listed, and a cat the living limit leaves out says so.
        let plan = transfer.importPlan(into: reconciled)
        return CatProfileImportPreview(
            transfer: transfer,
            expectedIdentityRevision: current.mutationRevision,
            expectedCurationRevision: catCandidateCuration.mutationRevision,
            expectedLegacyReference: settings.catLifeReference,
            isUnchanged: proposed == reconciled,
            wasLimited: wasLimited || !plan.leftOut.isEmpty,
            plan: plan,
            photoCandidates: Dictionary(uniqueKeysWithValues: (transfer.photos ?? []).map { photo in
                (photo.id, candidates.filter { $0.metadata == photo.metadata })
            })
        )
    }

    func importCatProfileDates(_ preview: CatProfileImportPreview) async -> Result<Bool, Error> {
        var result: Result<Bool, Error> = .failure(CatProfileTransferError.notReady)
        await serializeCatIdentityTransition {
            do {
                guard self.catIdentityLoadState == .ready,
                      let current = self.catHouseholdIdentity, let store = self.identityStore else {
                    throw CatProfileTransferError.notReady
                }
                guard self.catCandidateCuration.mutationRevision == preview.expectedCurationRevision,
                      self.settings.catLifeReference == preview.expectedLegacyReference else {
                    throw CatProfileTransferError.changedState
                }
                let reconciled = current.reconcilingLegacyUnscoped(
                    lifeReference: self.settings.catLifeReference, curation: self.catCandidateCuration
                )
                var profiles = try preview.transfer.applying(
                    to: reconciled, expectedRevision: preview.expectedIdentityRevision,
                    legacyCuration: self.catCandidateCuration,
                    legacyLifeReference: self.settings.catLifeReference
                )
                // 11/21: a file that brings a second cat to a household of
                // one is the same boundary as adding a cat by hand: the only
                // cat keeps the photo its page shows (createCatProfile).
                if reconciled.profiles.count == 1, profiles.profiles.count > 1 {
                    let shown = self.singleCatShownPhotoIdentifier()
                    var pinned = reconciled
                    if shown?.profileID == pinned.singleCatProfileID {
                        pinned.pinSingleCatPhotoBeforeAnotherProfile(shownPhotoIdentifier: shown?.photo)
                    }
                    profiles = try preview.transfer.applying(
                        to: pinned, expectedRevision: preview.expectedIdentityRevision,
                        legacyCuration: self.catCandidateCuration,
                        legacyLifeReference: self.settings.catLifeReference
                    )
                }
                let proposed = try preview.transfer.applyingConfirmedPhotos(to: profiles,
                    selections: preview.selectedPhotoIdentifiers,
                    candidates: self.transferPhotoCandidates(preview.transfer))
                if proposed == reconciled {
                    result = .success(false)
                    return
                }
                // A single compare-and-swap. Never retry an import over newer settings.
                let committed = try await store.save(
                    proposed, expectedMutationRevision: preview.expectedIdentityRevision
                )
                if committed.mutationRevision >= (self.catHouseholdIdentity?.mutationRevision ?? -1) {
                    self.catHouseholdIdentity = committed
                }
                // 11/20: a file's 旅立った日 reaches the screens.
                if committed.farewellDays != nil { AppRecordLinkRetry.shared.syncFarewell() }
                // 11/21: a cat back from the file is a cat again: a deletion
                // cleanup still waiting for it never runs over it.
                for entry in preview.plan.added { CatProfileDeletionCleanup.forget(profileID: entry.id.uuidString) }
                result = .success(true)
            } catch {
                // Do not put names, dates, file contents or external URLs into logs.
                // Refresh a newer disk revision for the next explicit preview,
                // without retrying or applying this import automatically.
                if let store = self.identityStore, let latest = try? await store.load(),
                   latest.mutationRevision >= (self.catHouseholdIdentity?.mutationRevision ?? -1) {
                    self.catHouseholdIdentity = latest
                }
                result = .failure(error)
            }
        }
        return result
    }

    @discardableResult
    func createCatProfile(
        displayName: String,
        lifeReference: CatLifeReference?,
        lifeReferenceIsApproximate: Bool,
        referenceAssetIdentifier: String?
    ) async -> UUID? {
        guard candidateAuthorityIsReady(operation: "create_cat_profile"),
              let name = CatNameText.savingInput(displayName) else {
            return nil
        }
        var createdID: UUID?
        await serializeCatIdentityTransition {
            createdID = await self.performCreateCatProfile(
                displayName: name,
                lifeReference: lifeReference,
                lifeReferenceIsApproximate: lifeReferenceIsApproximate,
                referenceAssetIdentifier: referenceAssetIdentifier
            )
        }
        return createdID
    }

    private func performCreateCatProfile(
        displayName: String,
        lifeReference: CatLifeReference?,
        lifeReferenceIsApproximate: Bool,
        referenceAssetIdentifier: String?
    ) async -> UUID? {
        let legacyLifeReference = settings.catLifeReference
        let latestLegacyCuration = catCandidateCuration
        let profile = CatProfile(
            displayName: displayName,
            lifeReference: lifeReference,
            lifeReferenceIsApproximate: lifeReferenceIsApproximate
        )
        // 11/13: the only cat's derived photos stop counting once this second
        // profile exists. Keep the photo its page shows now (one explicit
        // include); every other derived photo is left as it is, not migrated.
        let shownSingleCatPhoto = singleCatShownPhotoIdentifier()
        let departed = CatFarewell.departedIdentifiers()
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                // 11/14: at most 10 living cats; the add screens say so first.
                guard CatProfileLimit.canAdd(state.profiles.map(\.id.uuidString), departed: departed) else { return }
                // Profile creation is the one-way boundary where identity
                // becomes canonical. Fold in the last committed Build 13
                // curation revision first, including a revision whose prior
                // best-effort identity acknowledgement failed.
                state = state.reconcilingLegacyUnscoped(
                    lifeReference: legacyLifeReference,
                    curation: latestLegacyCuration
                )
                if shownSingleCatPhoto?.profileID == state.singleCatProfileID {
                    state.pinSingleCatPhotoBeforeAnotherProfile(
                        shownPhotoIdentifier: shownSingleCatPhoto?.photo
                    )
                }
                state.upsertProfile(profile)
                if let referenceAssetIdentifier {
                    state.setManualMembership(
                        assetLocalIdentifier: referenceAssetIdentifier,
                        profileID: profile.id,
                        decision: .included,
                        subjectBoundingBox: self.preferredSubjectBoundingBox(
                            assetLocalIdentifier: referenceAssetIdentifier,
                            existing: nil
                        ),
                        // This is the one photo the user explicitly selected
                        // while creating the profile. Suggestions never set
                        // this flag, but an explicit seed must remain usable.
                        isSimilarityReference: true
                    )
                    state.setProfileKeyPhoto(
                        profileID: profile.id,
                        assetLocalIdentifier: referenceAssetIdentifier
                    )
                }
            }
            guard committed.profiles.contains(where: { $0.id == profile.id }) else {
                return nil
            }
            // Once a profile exists, the old household-wide date is retained
            // only in legacy metadata. It must not regroup every cat as one.
            SharedLog.app.info(
                "cat-identity",
                "Cat profile created",
                metadata: [
                    "profiles": "\(catProfiles.count)",
                    "hasReferencePhoto": "\(referenceAssetIdentifier != nil)",
                    "hasLifeReference": "\(lifeReference != nil)"
                ]
            )
            synchronizeCloudyWindowProfilesAfterCountChange()
            return profile.id
        } catch {
            Self.logError(error, category: "cat-identity", operation: "create_profile")
            setError(error)
            return nil
        }
    }

    func updateCatProfileLifeDates(
        profileID: UUID,
        dates: CatProfileLifeDates,
        preferredPrimaryKind: CatLifeReferenceKind?
    ) async -> Bool {
        guard candidateAuthorityIsReady(operation: "update_profile_life_dates") else {
            return false
        }
        do {
            guard let old = catHouseholdIdentity?.profiles.first(where: { $0.id == profileID }) else { return false }
            let display = catHouseholdIdentity.map { FamilyNotebookCatCareBridge.projectingAdoptionDays(CatCareStore.shared.state ?? CatCareState(), into: $0) }
            let before = display?.profiles.first(where: { $0.id == profileID })?.resolvedLifeDates ?? old.resolvedLifeDates
            let after = dates.normalized()
            let adoptionChanged = before.adoptionDay != after.adoptionDay || before.adoptionDayIsApproximate != after.adoptionDayIsApproximate
            if adoptionChanged {
                _ = FamilyNotebookPrototype.shared
                guard CatCareStore.shared.setAdoptionDay(profileID: profileID, name: old.displayName, dates: after) else {
                    throw FamilyNotebookError.storageUnavailable
                }
            }
            let committed = try await mutateCatHouseholdIdentity { state in
                guard var profile = state.profiles.first(where: { $0.id == profileID }) else {
                    return
                }
                var personalDates = dates
                if !adoptionChanged {
                    // Merely editing the birthday must not put a received
                    // family date into the owner's private profile backup.
                    personalDates.adoptionDay = profile.resolvedLifeDates.adoptionDay
                    personalDates.adoptionDayIsApproximate = profile.resolvedLifeDates.adoptionDayIsApproximate
                }
                profile.setLifeDates(personalDates, preferredPrimaryKind: preferredPrimaryKind)
                state.upsertProfile(profile)
            }
            let displayed = FamilyNotebookCatCareBridge.projectingAdoptionDays(CatCareStore.shared.state ?? CatCareState(), into: committed)
            return displayed.profiles.first(where: { $0.id == profileID })?.resolvedLifeDates == dates.normalized()
        } catch {
            Self.logError(error, category: "cat-identity", operation: "update_profile_date")
            setError(error)
            return false
        }
    }

    /// 11/15: only when the profile has no birthday (FamilyNotebookCatLink).
    /// A birthday the person set is never replaced here.
    func fillCatProfileBirthday(profileID: UUID, day: CatCareDay) async {
        guard candidateAuthorityIsReady(operation: "fill_profile_birthday"),
              catHouseholdIdentity?.profiles.first(where: { $0.id == profileID })?.resolvedLifeDates.birthday == nil,
              let date = day.date(calendar: .nekoGregorian), let birthday = CatLifeDate(date: date) else { return }
        do {
            _ = try await mutateCatHouseholdIdentity { state in
                guard var profile = state.profiles.first(where: { $0.id == profileID }),
                      profile.resolvedLifeDates.birthday == nil else { return }
                var dates = profile.resolvedLifeDates
                dates.birthday = birthday
                dates.birthdayIsApproximate = false
                profile.setLifeDates(dates, preferredPrimaryKind: profile.lifeReference?.kind)
                state.upsertProfile(profile)
            }
        } catch {
            Self.logError(error, category: "cat-identity", operation: "fill_profile_birthday")
        }
    }

    /// 11/15 並べ替え: this iPhone's own cats (not in the family notebook) in a
    /// new order. Their order is the order of the profiles, as when they were
    /// added; only the order changes, nothing else of a profile.
    func reorderCatProfiles(_ order: [UUID]) async -> Bool {
        guard candidateAuthorityIsReady(operation: "reorder_profiles") else { return false }
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                let moved = order.compactMap { id in state.profiles.first { $0.id == id } }
                guard moved.count == order.count, Set(order).count == order.count else { return }
                let slots = state.profiles.indices.filter { order.contains(state.profiles[$0].id) }
                for (slot, profile) in zip(slots, moved) { state.profiles[slot] = profile }
            }
            return committed.profiles.map(\.id).filter { order.contains($0) } == order
        } catch {
            Self.logError(error, category: "cat-identity", operation: "reorder_profiles")
            setError(error)
            return false
        }
    }

    /// 11/15: the family shared (or took back) a 旅立った日. The widget's
    /// departed cats and 節目 follow, as for a day recorded here.
    func familyFarewellsChanged() {
        synchronizeCloudyWindowProfilesAfterCountChange()
    }

    func updateCatProfileName(profileID: UUID, displayName: String) async -> Bool {
        let stored = catHouseholdIdentity?.profiles.first { $0.id == profileID }?.displayName
        guard candidateAuthorityIsReady(operation: "update_profile_name"),
              let name = CatNameText.savingInput(displayName, previous: stored) else {
            return false
        }
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                guard var profile = state.profiles.first(where: { $0.id == profileID }) else {
                    return
                }
                profile.displayName = name
                state.upsertProfile(profile)
            }
            return committed.profiles.first(where: { $0.id == profileID })?.displayName == name
        } catch {
            Self.logError(error, category: "cat-identity", operation: "update_profile_name")
            setError(error)
            return false
        }
    }

    func setCatProfileKeyPhoto(profileID: UUID, localIdentifier: String) async -> Bool {
        guard candidateAuthorityIsReady(operation: "set_profile_key_photo") else {
            return false
        }
        let detected = singleCatDetectedPhotoIdentifiers
        let takenAt = detectedCatPhotoDates[localIdentifier]
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                // 11/13: a derived photo of the only cat is this cat's photo,
                // but the model keeps the key photo explicit (it must survive
                // a second profile), so it is included first in the same save.
                // 11/22: so is a photo of the only cat home that day.
                if state.isSingleCatDerivedAsset(
                    localIdentifier,
                    profileID: profileID,
                    isDetectedCatPhoto: detected.contains(localIdentifier)
                ) || state.homeDerivedProfileID(
                    for: localIdentifier,
                    isDetectedCatPhoto: detected.contains(localIdentifier),
                    takenAt: takenAt
                ) == profileID, !state.confirmsAsset(localIdentifier, for: profileID) {
                    state.setManualMembership(
                        assetLocalIdentifier: localIdentifier,
                        profileID: profileID,
                        decision: .included,
                        subjectBoundingBox: self.preferredSubjectBoundingBox(
                            assetLocalIdentifier: localIdentifier,
                            existing: nil
                        )
                    )
                }
                state.setProfileKeyPhoto(
                    profileID: profileID,
                    assetLocalIdentifier: localIdentifier
                )
            }
            return committed.profiles.first(where: { $0.id == profileID })?
                .keyPhotoLocalIdentifier == localIdentifier
        } catch {
            Self.logError(error, category: "cat-identity", operation: "set_profile_key_photo")
            setError(error)
            return false
        }
    }

    @discardableResult
    func setCatProfilePhotoAlbum(
        profileID: UUID,
        localIdentifier: String?
    ) async -> Bool {
        guard candidateAuthorityIsReady(operation: "set_profile_photo_album") else {
            return false
        }
        guard canReadPhotos else {
            setError(NekoWidgetError.photoAccessDenied)
            return false
        }

        do {
            let assetIdentifiers: [String]
            if let localIdentifier {
                await refreshPhotoSourceAlbums()
                guard localIdentifier != snapshot.albumLocalIdentifier,
                      photoSourceAlbums.contains(where: {
                          $0.localIdentifier == localIdentifier
                      }) else {
                    throw CatProfilePhotoAlbumError.unavailable
                }
                let assets = try await Task.detached(priority: .userInitiated) {
                    try PhotoSourceAlbumCatalog.accessibleImageAssets(
                        sourceAlbumIdentifier: localIdentifier
                    )
                }.value
                guard authorizationStatus != .limited || !assets.isEmpty else {
                    throw CatProfilePhotoAlbumError.unavailable
                }
                assetIdentifiers = assets.map(\.localIdentifier)
                unavailableProfilePhotoAlbumIdentifiers.remove(localIdentifier)
                var dates = profilePhotoAlbumAssetDates
                for asset in assets {
                    if let creationDate = asset.creationDate {
                        dates[asset.localIdentifier] = creationDate
                    }
                }
                profilePhotoAlbumAssetDates = dates
            } else {
                assetIdentifiers = []
            }

            let committed = try await mutateCatHouseholdIdentity { state in
                state.setProfilePhotoAlbumLink(
                    profileID: profileID,
                    localIdentifier: localIdentifier,
                    assetLocalIdentifiers: assetIdentifiers
                )
            }
            guard let committedProfile = committed.profiles.first(where: {
                $0.id == profileID
            }), committedProfile.photoAlbumLink?.localIdentifier
                == localIdentifier else { return false }
            SharedLog.app.info(
                "cat-identity",
                "Profile Photos album link changed",
                metadata: [
                    "linked": "\(localIdentifier != nil)",
                    "photos": "\(assetIdentifiers.count)"
                ]
            )
            return true
        } catch {
            Self.logError(
                error,
                category: "cat-identity",
                operation: "set_profile_photo_album"
            )
            setError(error)
            return false
        }
    }

    func deleteCatProfile(profileID: UUID) async -> Bool {
        guard candidateAuthorityIsReady(operation: "delete_profile") else { return false }
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                state.removeProfile(id: profileID)
            }
            let removed = !committed.profiles.contains(where: { $0.id == profileID })
            if removed { synchronizeCloudyWindowProfilesAfterCountChange() }
            return removed
        } catch {
            Self.logError(error, category: "cat-identity", operation: "delete_profile")
            setError(error)
            return false
        }
    }

    /// Replaces photo-level profile membership. A photo may remain included in
    /// several profiles. When more than one cat box exists and no explicit box
    /// has been chosen, the membership remains valid for time/special albums,
    /// while profile-specific posture/growth deliberately stays unassigned.
    @discardableResult
    func replaceCatProfileAssignments(
        profileIDsByLocalIdentifier: [String: Set<UUID>]
    ) async -> Bool {
        guard candidateAuthorityIsReady(operation: "replace_profile_assignments") else {
            return false
        }
        let requested = profileIDsByLocalIdentifier.filter { !$0.key.isEmpty }
        guard !requested.isEmpty else { return false }
        let detected = singleCatDetectedPhotoIdentifiers
        let takenAt = detectedCatPhotoDates
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                let validProfiles = Set(state.profiles.map(\.id))
                // If a selected profile disappeared while this sheet was
                // open, preserve the entire batch for the user to retry.
                guard requested.values.allSatisfy({ $0.isSubset(of: validProfiles) }) else {
                    return
                }
                for (identifier, requestedProfiles) in requested {
                    let selected = requestedProfiles.intersection(validProfiles)
                    // 11/22: read before this photo's writes change it.
                    let homeCat = state.homeDerivedProfileID(
                        for: identifier,
                        isDetectedCatPhoto: detected.contains(identifier),
                        takenAt: takenAt[identifier]
                    )
                    for profileID in validProfiles {
                        let previous = state.membership(
                            for: identifier,
                            profileID: profileID
                        )
                        // 11/13: for the only cat a detected photo is already
                        // its photo, like a linked album photo: keeping it writes
                        // nothing and unselecting it writes 「この子ではない」.
                        let isLinkedAlbumPhoto = state.linkedPhotoAlbumContains(
                            identifier,
                            profileID: profileID
                        ) || (profileID == state.singleCatProfileID
                            && detected.contains(identifier))
                            // 11/22: likewise the only cat home that day, while
                            // no other cat is chosen (choosing another is a hand
                            // decision, which ends the rule for the photo).
                            || (profileID == homeCat
                                && selected.isSubset(of: [profileID]))
                        // Saving an unchanged album-derived assignment must not
                        // materialize it as a manual positive; otherwise unlinking
                        // the album would incorrectly retain every linked photo.
                        guard let decision = CatProfileManualAssignmentPolicy.decision(
                            isSelected: selected.contains(profileID),
                            previousDecision: previous?.decision,
                            isLinkedAlbumPhoto: isLinkedAlbumPhoto
                        ) else { continue }
                        state.setManualMembership(
                            assetLocalIdentifier: identifier,
                            profileID: profileID,
                            decision: decision,
                            subjectBoundingBox: decision == .included
                                ? self.preferredSubjectBoundingBox(
                                    assetLocalIdentifier: identifier,
                                    existing: previous?.subjectBoundingBox
                                )
                                : nil,
                            isSimilarityReference: decision == .included
                                && previous?.isSimilarityReference == true
                        )
                    }
                }
            }
            return requested.allSatisfy { identifier, selected in
                committed.effectiveProfileIDs(
                    for: identifier,
                    isDetectedCatPhoto: detected.contains(identifier),
                    takenAt: takenAt[identifier]
                ) == selected
            }
        } catch {
            Self.logError(error, category: "cat-identity", operation: "replace_assignments")
            setError(error)
            return false
        }
    }

    @discardableResult
    func setCatProfileMembership(
        profileID: UUID,
        localIdentifiers: [String],
        decision: CatAssetMembershipDecision
    ) async -> Bool {
        guard candidateAuthorityIsReady(operation: "set_profile_membership") else {
            return false
        }
        let identifiers = Array(Set(localIdentifiers)).filter { !$0.isEmpty }
        guard !identifiers.isEmpty else { return false }
        do {
            let committed = try await mutateCatHouseholdIdentity { state in
                for identifier in identifiers {
                    let previous = state.membership(for: identifier, profileID: profileID)
                    state.setManualMembership(
                        assetLocalIdentifier: identifier,
                        profileID: profileID,
                        decision: decision,
                        subjectBoundingBox: decision == .included
                            ? self.preferredSubjectBoundingBox(
                                assetLocalIdentifier: identifier,
                                existing: previous?.subjectBoundingBox
                              )
                            : nil,
                        isSimilarityReference: decision == .included
                            && previous?.isSimilarityReference == true
                    )
                }
            }
            return identifiers.allSatisfy {
                committed.membership(for: $0, profileID: profileID)?.decision == decision
            }
        } catch {
            Self.logError(error, category: "cat-identity", operation: "set_membership")
            setError(error)
            return false
        }
    }

    func updateSettings(_ newSettings: AppSettings) async {
        guard candidateAuthorityIsReady(operation: "update_settings") else { return }
        var normalized = newSettings.normalized()
        // Life dates use the serialized, dedicated mutation path.
        normalized.catLifeReference = settings.catLifeReference
        normalized.supersededAnalysisFingerprints = settings.supersededAnalysisFingerprints
        let detectionChanged = normalized.confidenceThreshold != settings.confidenceThreshold
        let displayRangeChanged = normalized.dateRange != settings.dateRange
        let widgetPolicyChanged = normalized.minimumCatAreaRatio
            != settings.minimumCatAreaRatio
        if detectionChanged {
            // Earlier results stay shown until the rescan replaces them (11/20).
            let rescanning = settings.startingRescan()
            normalized.analysisRevision = rescanning.analysisRevision
            normalized.supersededAnalysisFingerprints = rescanning.supersededAnalysisFingerprints
            normalized = normalized.normalized()
        }

        settings = normalized
        SharedLog.app.info(
            "settings",
            "Settings updated",
            metadata: [
                "albumMaximum": "\(normalized.albumMaximum)",
                "dateRange": normalized.dateRange.rawValue,
                "detectionChanged": "\(detectionChanged)",
                "displayRangeChanged": "\(displayRangeChanged)",
                "widgetPolicyChanged": "\(widgetPolicyChanged)"
            ]
        )
        snapshot.settings = normalized
        snapshot.updatedAt = .now
        if displayRangeChanged || widgetPolicyChanged {
            chooseCurrentAssetIfNeeded()
        }
        await saveSnapshot(reportErrors: true)

        if detectionChanged {
            scanState.requiresFullRescan = true
            scanState.purpose = .manualRescan
            snapshot.scanState = scanState
            await saveSnapshot(reportErrors: false)
            await launchScan(forceFullAnalysis: true)
        } else {
            await refreshManagedOutputs(reportErrors: false)
        }
    }

    func exportJSON() async -> URL? {
        guard candidateAuthorityIsReady(operation: "export_json") else { return nil }
        errorMessage = nil
        do {
            let url = try exporter.export(
                snapshot,
                curation: catCandidateCuration
            )
            exportedURL = url
            SharedLog.app.info(
                "export",
                "Verification JSON exported",
                metadata: ["assets": "\(snapshot.assets.count)"]
            )
            return url
        } catch {
            Self.logError(error, category: "export", operation: "export_json")
            setError(error)
            return nil
        }
    }

    /// Retain the existing disabled-build cleanup policy without constructing a relay client.
    private func maintainRetainedSharingStorage() async {
        guard UIApplication.shared.isProtectedDataAvailable,
              SharingAPIConfiguration.current.requiresLocalSharingPurge else { return }
        do {
            try await PairingInstallationGuard.resetLocalSharingForDisabledConfigurationAsync()
        } catch {
            Self.logError(error, category: "sharing-storage", operation: "disabled_cleanup")
        }
    }

    func handleURL(_ url: URL) {
        // A group window's home-screen photo opens that window in the まど tab.
        if let groupWindowID = GroupWidgetCache.windowID(fromOpenURL: url) {
            GroupWindowOpenInbox.shared.open(windowID: groupWindowID, photoID: GroupWidgetCache.photoID(fromOpenURL: url))
            SharedLog.app.info("deeplink", "Opened group window from Widget")
            return
        }
        // An invitation link carries its keys in the fragment. Keep the link
        // out of logs and messages; only the parsed value goes to the まど tab.
        if GroupInvitationLink.isCandidate(url) {
            guard let invitation = GroupInvitationLink(url: url) else {
                SharedLog.app.warning("deeplink", "Rejected malformed group invitation link")
                linkErrorMessage = NSLocalizedString("この招待リンクは開けませんでした。招待した人に、新しいリンクを送ってもらってください。", comment: "")
                return
            }
            GroupInvitationInbox.shared.receive(invitation)
            isFamilyWindowPresented = true
            SharedLog.app.info("deeplink", "Opened group invitation link")
            return
        }
        guard let link = DeepLink(url: url) else {
            SharedLog.app.warning(
                "deeplink",
                "Rejected unsupported deep link",
                metadata: [
                    "host": url.host ?? "none",
                    "scheme": url.scheme ?? "none"
                ]
            )
            return
        }
        let route: CandidatePhotoRoute
        switch link.destination {
        case let .photo(localIdentifier):
            route = CandidatePhotoRoute(
                localIdentifier: localIdentifier,
                shownAt: link.shownAt
            )
        case .familyWindow:
            // Installed legacy Widget URLs must not activate a different window.
            linkErrorMessage = NSLocalizedString("このまどは終わりました。「まど」タブから、ほかのまどを開けます。", comment: "")
            return
        }
        guard let readyRoute = candidatePhotoRouteGate.receive(
            route,
            candidateStateIsReady: hasFinishedSnapshotLoad
                && (readablePhotoProjection.isResolved || !canReadPhotos)
        ) else {
            // A cold-start Widget tap can arrive before the curation and
            // snapshot stores finish loading. Keep only the latest tap and
            // validate it against the loaded candidate set before routing.
            SharedLog.app.info(
                "deeplink",
                "Deferred Widget photo until candidate state loaded"
            )
            return
        }
        openPhotoRoute(readyRoute)
    }

    private func openPendingDeepLinkIfNeeded() {
        guard canPresentPhotoCandidates else { return }
        widgetPhotoLibraryLoadSucceeded = true
        guard let route = candidatePhotoRouteGate.finishLoading(
            succeeded: true
        ) else { return }
        openPhotoRoute(route)
    }

    private func discardPendingDeepLink(reason: String) {
        widgetPhotoLibraryLoadSucceeded = false
        guard candidatePhotoRouteGate.hasPendingRoute else { return }
        _ = candidatePhotoRouteGate.finishLoading(succeeded: false)
        selectedAssetIdentifier = nil
        selectedAssetShownAt = nil
        SharedLog.app.info(
            "deeplink",
            "Discarded deferred Widget photo",
            metadata: ["routeOutcome": reason]
        )
    }

    private func openPhotoRoute(_ route: CandidatePhotoRoute) {
        guard catAssets.contains(where: {
            $0.localIdentifier == route.localIdentifier
        }) else {
            selectedAssetIdentifier = nil
            selectedAssetShownAt = nil
            photosTabRequest = UUID()
            SharedLog.app.info(
                "deeplink",
                "Opened the photo tab for a stale Widget photo outside current candidates",
                metadata: ["asset": SharedLog.shortHash(route.localIdentifier)]
            )
            return
        }
        selectedAssetShownAt = route.shownAt
        selectedAssetIdentifier = route.localIdentifier
        SharedLog.app.info(
            "deeplink",
            "Opened photo from widget deep link",
            metadata: [
                "asset": SharedLog.shortHash(route.localIdentifier),
                "shownAt": route.shownAt.map(Self.iso8601String) ?? "unknown"
            ]
        )
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            Task { await syncOnActive() }
        case .inactive, .background:
            suspendScan()
        @unknown default:
            suspendScan()
        }
    }

    func loadImage(
        for localIdentifier: String,
        targetSize: CGSize
    ) async -> UIImage? {
        let startedAt = Date()
        let image = imageLoader.image(
            localIdentifier: localIdentifier,
            targetSize: targetSize,
            networkAccessAllowed: true,
            contentMode: .aspectFit
        )
        let elapsedMilliseconds = Date().timeIntervalSince(startedAt) * 1_000
        let width = image?.cgImage?.width ?? 0
        let height = image?.cgImage?.height ?? 0
        if image != nil { successfulImageLoadCount += 1 }
        // Failures are always useful. Successful UI loads are sampled so a
        // long liked-photo grid cannot crowd scan/widget diagnostics out.
        let shouldLog = image == nil
            || successfulImageLoadCount <= 3
            || successfulImageLoadCount.isMultiple(of: 25)
        if shouldLog {
            let metadata = [
                "asset": SharedLog.shortHash(localIdentifier),
                "decodedBytesEstimate": "\(width * height * 4)",
                "durationMs": String(format: "%.1f", elapsedMilliseconds),
                "networkAllowed": "true",
                "outputPixels": "\(width)x\(height)",
                "requestedPixels": "\(Int(targetSize.width))x\(Int(targetSize.height))",
                "successOrdinal": "\(successfulImageLoadCount)"
            ]
            if image == nil {
                SharedLog.app.warning(
                    "image",
                    "Photo image load failed",
                    metadata: metadata
                )
            } else {
                SharedLog.app.debug(
                    "image",
                    "Photo image loaded (sampled)",
                    metadata: metadata
                )
            }
        }
        return image
    }

    func clearError() {
        errorMessage = nil
    }

    private var canReadPhotos: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    private func loadCatCandidateCuration() async -> Bool {
        guard let curationStore else {
            if let curationStoreInitializationError {
                errorMessage = curationStoreInitializationError
            }
            return false
        }
        do {
            catCandidateCuration = try await curationStore.load()
            selectedSourceAssetIdentifiers = catCandidateCuration
                .lastKnownSourceAssetIdentifierSet
            SharedLog.app.info(
                "curation",
                "Cat candidate curation state loaded",
                metadata: [
                    "excluded": "\(catCandidateCuration.excludedAssets.count)",
                    "source": catCandidateCuration.usesSelectedAlbum
                        ? "selected-album"
                        : "all-library"
                ]
            )
            return true
        } catch {
            // Do not fall back to an empty state: that would silently
            // resurrect every previously excluded photo.
            Self.logError(error, category: "curation", operation: "load_state")
            setError(error)
            return false
        }
    }

    private func loadCatHouseholdIdentity() async -> Bool {
        guard let identityStore else {
            if let identityStoreInitializationError {
                errorMessage = identityStoreInitializationError
            }
            return false
        }
        do {
            // 11/20: an old 和暦/仏暦 year becomes 西暦 while this iPhone can
            // still tell the day (CatLifeDate.inGregorian); otherwise unchanged.
            let legacyLifeReference = settings.catLifeReference?.inGregorian()
            if legacyLifeReference != settings.catLifeReference {
                settings.catLifeReference = legacyLifeReference
                snapshot.settings.catLifeReference = legacyLifeReference
            }
            var loaded = try await identityStore.loadOrMigrate(
                legacyLifeReference: legacyLifeReference,
                legacyCuration: catCandidateCuration
            )
            catHouseholdIdentity = loaded
            if loaded.convertingDeviceCalendarYears() != loaded,
               let converted = try? await mutateCatHouseholdIdentity({ $0 = $0.convertingDeviceCalendarYears() }) {
                loaded = converted
            }
            if loaded.mode == .legacyUnscoped,
               let url = CatHouseholdIdentityStore.defaultStateURL(), AppRecordDataset.liveIdentityPolicy(url) {
                settings.catLifeReference = loaded.legacyUnscoped?.lifeReference
                snapshot.settings.catLifeReference = settings.catLifeReference
            }
            catIdentityLoadState = .ready
            FamilyNotebookPrototype.shared.applyFamilyWrites()
            if let care = CatCareStore.shared.state {
                let initial = FamilyNotebookCatCareBridge.importingAdoptionDays(loaded.profiles, into: care, at: Date())
                if initial != care { _ = CatCareStore.shared.update { $0 = initial } }
            }
            SharedLog.app.info(
                "cat-identity",
                "Cat household identity state loaded",
                metadata: [
                    "mode": loaded.mode.rawValue,
                    "profiles": "\(loaded.profiles.count)",
                    "memberships": "\(loaded.memberships.count)",
                    "globalExcluded": "\(loaded.globalExcludedAssets.count)",
                    "revision": "\(loaded.mutationRevision)"
                ]
            )
            return true
        } catch {
            catIdentityLoadState = .failed
            // A missing/unsupported identity ledger must not silently fall
            // back to a single-cat interpretation of profile-scoped dates.
            Self.logError(error, category: "cat-identity", operation: "load_state")
            setError(error)
            return false
        }
    }

    @discardableResult
    private func applyNewestCurationState(
        _ incoming: CatCandidateCurationState
    ) -> Bool {
        guard incoming.mutationRevision >= catCandidateCuration.mutationRevision else {
            SharedLog.app.debug(
                "curation",
                "Discarded stale curation actor result",
                metadata: [
                    "currentRevision": "\(catCandidateCuration.mutationRevision)",
                    "returnedRevision": "\(incoming.mutationRevision)"
                ]
            )
            return false
        }
        catCandidateCuration = incoming
        selectedSourceAssetIdentifiers = incoming.lastKnownSourceAssetIdentifierSet
        return true
    }

    @discardableResult
    private func mutateCatHouseholdIdentity(
        _ mutation: (inout CatHouseholdIdentityState) -> Void
    ) async throws -> CatHouseholdIdentityState {
        guard let identityStore else {
            throw NekoWidgetError.appGroupUnavailable(SharedContainer.appGroupIdentifier)
        }
        var latest = catHouseholdIdentity
        for _ in 0..<3 {
            guard let current = latest else {
                throw CatHouseholdIdentityStoreError.missingState
            }
            var proposed = current
            mutation(&proposed)
            proposed = proposed.normalized()
            if proposed == current { return current }
            do {
                let committed = try await identityStore.save(
                    proposed,
                    expectedMutationRevision: current.mutationRevision
                )
                if committed.mutationRevision
                    >= (catHouseholdIdentity?.mutationRevision ?? -1) {
                    catHouseholdIdentity = committed
                }
                return committed
            } catch CatHouseholdIdentityRevisionError.stale(_, _) {
                latest = try await identityStore.load()
                if let latest,
                   latest.mutationRevision
                    >= (catHouseholdIdentity?.mutationRevision ?? -1) {
                    catHouseholdIdentity = latest
                }
            }
        }
        throw CatHouseholdIdentityRevisionError.exhausted
    }

    private func preferredSubjectBoundingBox(
        assetLocalIdentifier: String,
        existing: NormalizedRect?
    ) -> NormalizedRect? {
        guard let record = snapshot.assets.first(where: {
            $0.localIdentifier == assetLocalIdentifier
        }) else { return existing }
        let boxes = record.resolvedCatBoundingBoxes.boundingBoxes
        if let existing,
           boxes.contains(where: { Self.intersectionOverUnion($0, existing) >= 0.5 }) {
            return existing
        }
        if record.cat.catCount <= 1, boxes.count == 1 {
            return boxes[0]
        }
        return nil
    }

    private static func intersectionOverUnion(
        _ lhs: NormalizedRect,
        _ rhs: NormalizedRect
    ) -> Double {
        let intersection = lhs.cgRect.intersection(rhs.cgRect)
        guard !intersection.isNull else { return 0 }
        let intersectionArea = Double(intersection.width * intersection.height)
        let unionArea = lhs.area + rhs.area - intersectionArea
        guard unionArea > 0 else { return 0 }
        return intersectionArea / unionArea
    }

    private func candidateSnapshot(_ input: LibrarySnapshot) -> LibrarySnapshot {
        LaunchWork.measure("candidateSnapshot") { makeCandidateSnapshot(input) }
    }

    private func makeCandidateSnapshot(_ input: LibrarySnapshot) -> LibrarySnapshot {
        if catIdentityLoadState == .failed || !readablePhotoProjection.isResolved {
            var value = input
            value.assets.removeAll()
            return value
        }
        let excludedIdentifiers: Set<String>
        if let identity = catHouseholdIdentity,
           identity.mode == .profiled {
            excludedIdentifiers = Set(
                identity.globalExcludedAssets.map(\.localIdentifier)
            )
        } else {
            excludedIdentifiers = catCandidateCuration.excludedAssetIdentifiers
        }
        let sourceIdentifiers = selectedSourceAssetIdentifiers
            ?? catCandidateCuration.lastKnownSourceAssetIdentifierSet
        let usesSelectedSource = catCandidateCuration.usesSelectedAlbum
        var value = input
        value.assets.removeAll { asset in
            if !readablePhotoProjection.contains(asset.localIdentifier) { return true }
            if excludedIdentifiers.contains(asset.localIdentifier) { return true }
            guard usesSelectedSource else { return false }
            // No known membership is fail-closed, never an implicit full library.
            return sourceIdentifiers?.contains(asset.localIdentifier) != true
        }
        return value
    }

    private var canPresentCatIdentity: Bool {
        !hasStarted || catIdentityLoadState == .ready
    }

    /// 11/22: the saved search result is in, but the photos it found are
    /// not shown yet (records, cat identity or readable photos still
    /// loading). The 写真 tab waits quietly instead of saying 「見つかりません
    /// でした」 for a moment before the photos appear.
    var isPreparingPhotoCandidates: Bool {
        hasStarted && canReadPhotos
            && (!hasFinishedSnapshotLoad || catIdentityLoadState == .loading
                || !readablePhotoProjection.isResolved)
    }

    private var canPresentPhotoCandidates: Bool {
        canPresentCatIdentity && canReadPhotos && readablePhotoProjection.isResolved
    }

    /// While the app is still in the Build 13 compatibility mode, the legacy
    /// curation ledger remains canonical. Acknowledge each successful mirror
    /// revision in the identity ledger so a later failed mirror cannot make an
    /// older curation revision overwrite a newer identity decision at launch.
    private func acknowledgeLegacyCurationState(
        _ curation: CatCandidateCurationState
    ) async {
        guard catHouseholdIdentity?.mode == .legacyUnscoped else { return }
        let lifeReference = settings.catLifeReference
        do {
            _ = try await mutateCatHouseholdIdentity { state in
                state = state.reconcilingLegacyUnscoped(
                    lifeReference: lifeReference,
                    curation: curation
                )
            }
        } catch {
            // The curation write already committed and remains authoritative.
            // A later launch will import this higher revision again.
            Self.logError(
                error,
                category: "cat-identity",
                operation: "acknowledge_legacy_curation"
            )
            setError(error)
        }
    }

    private func serializeCatIdentityTransition(
        _ operation: @escaping @MainActor () async -> Void
    ) async {
        catIdentityTransitionSequence += 1
        let sequence = catIdentityTransitionSequence
        let previous = catIdentityTransitionTail
        let current = Task { @MainActor in
            if let previous {
                await previous.value
            }
            await operation()
        }
        catIdentityTransitionTail = current
        await current.value
        if catIdentityTransitionSequence == sequence {
            catIdentityTransitionTail = nil
        }
    }

    private func reconcileCandidatePostureState() {
        let summary = PostureScanSummary(records: candidateSnapshot(snapshot).catAssets)
        var state = scanState
        state.postureSummary = summary
        // Build 13-15's posture repair route is decode-only. Bbox posture
        // albums are derived locally and must never schedule another scan.
        if state.purpose == .postureRepair {
            state.purpose = nil
        }
        // Unchanged (the usual case on every launch and return): nothing
        // assigned, so nothing re-drawn (11/14).
        if scanState != state { scanState = state }
        if snapshot.scanState != state { snapshot.scanState = state }
    }

    private func refreshCandidateOutputsAfterCurationChange(
        reportErrors: Bool = true
    ) async {
        _ = try? synchronizePersonalWidgetAuthority()
        logBoundingBoxAspectDistribution(trigger: "candidate-output-refresh")
        // PhotoAlbumService is an actor. Always enqueue this generation behind
        // any in-flight stale membership update; a time-bounded status poll can
        // otherwise return without ever removing an excluded photo.
        // This follows an explicit user correction. Surface a failure instead
        // of silently leaving either managed output on the old generation.
        await refreshManagedOutputs(reportErrors: reportErrors)
    }

    /// Set while a pass that follows a completed one runs: progress that
    /// changes no record is not published (11/14).
    private var isVerificationPass = false
    private(set) var deferredAssetsBeforePass = 0
    private var quietScanProgress: (generation: Int, state: ScanState)?
    private var scanMergeIndex: (count: Int, content: Int, index: [String: Int])?

    private func launchScan(forceFullAnalysis: Bool, isVerification: Bool = false) async {
        guard catIdentityLoadState == .ready else {
            logCandidateAuthorityUnavailable(operation: "launch_scan")
            return
        }
        // A replacement scan should be able to reuse every batch already
        // analyzed by the previous generation. Merge its pending records before
        // invalidating that generation; the new scan will apply its own starting
        // state immediately below.
        if pendingScanProgress?.generation == scanGeneration {
            // `rescan()` may already have changed purpose/settings on the live
            // state. Merge old-generation records without letting its older
            // progress state roll that user action back.
            publishTerminalScanProgress(
                scanState,
                generation: scanGeneration,
                operation: "replace_generation"
            )
        }
        scanGeneration += 1
        let generation = scanGeneration
        resetScanProgressCoalescer()

        if let previousTask = scanTask {
            previousTask.cancel()
            await previousTask.value
        }
        guard generation == scanGeneration else { return }

        LaunchWork.count("launchScan")
        // The 写真 tab keeps the last settled count of unreadable photos while
        // a pass recounts them, so its row does not come and go (11/14).
        deferredAssetsBeforePass = scanState.deferredAssets
        isScanning = true
        ScanActivity.shared.passStarted()
        var startingState = scanState
        startingState.phase = .quickScan
        startingState.lastError = nil
        startingState.requiresFullRescan = forceFullAnalysis
        if startingState.purpose == nil {
            startingState.purpose = forceFullAnalysis ? .manualRescan : .regular
        }
        scanState = startingState
        snapshot.scanState = startingState
        SharedLog.app.info(
            "scan",
            "Scan generation started",
            metadata: [
                "analysisVersion": "\(CatAlbumTraits.currentAnalysisVersion)",
                "existingRecords": "\(snapshot.assets.count)",
                "forceFullAnalysis": "\(forceFullAnalysis)",
                "generation": "\(generation)",
                "scanPurpose": startingState.purpose?.rawValue ?? "regular"
            ]
        )

        isVerificationPass = isVerification
        let task = Task(priority: isVerification ? .utility : nil) { [weak self] in
            guard let self else { return }
            await self.performScan(
                generation: generation,
                forceFullAnalysis: forceFullAnalysis
            )
        }
        scanTask = task
        await task.value

        guard generation == scanGeneration else { return }
        scanTask = nil
        isScanning = false
        ScanActivity.shared.passEnded()
        isVerificationPass = false
    }

    private func performScan(generation: Int, forceFullAnalysis: Bool) async {
        // Taken before the pass reads Photos: a change made during the pass
        // is still after this token, so the next launch looks again.
        let tokens = changeTokens
        let startToken = await Task.detached(priority: .utility) { tokens.currentToken() }.value
        let sourceAlbumIdentifier = catCandidateCuration.sourceAlbumIdentifier
        do {
            let final = try await scanner.scan(
                existing: snapshot,
                settings: settings,
                forceFullAnalysis: forceFullAnalysis,
                sourceAlbumIdentifier: catCandidateCuration.sourceAlbumIdentifier
            ) { [weak self] event in
                await self?.applyScanEvent(event, generation: generation)
            }
            guard generation == scanGeneration else { return }

            discardPendingScanProgress(generation: generation)
            quietScanProgress = nil
            applySnapshot(final)
            finishRescanPresentationIfComplete(scannedWith: final.settings)
            lastScanProgressPublicationUptime = ProcessInfo.processInfo.systemUptime
            chooseCurrentAssetIfNeeded()
            await saveSnapshot(reportErrors: true)
            if let startToken, let lastScannedAt = snapshot.scanState.lastScannedAt,
               snapshot.scanState.phase == .completed {
                verificationStore.saveReceipt(LibraryVerificationReceipt(
                    token: startToken, analysisFingerprint: snapshot.settings.analysisFingerprint,
                    sourceAlbumIdentifier: sourceAlbumIdentifier, lastScannedAt: lastScannedAt,
                    recordCount: snapshot.assets.count))
            }
            // Usage (11/7): the first scan that finds cats on this iPhone.
            if !catAssets.isEmpty { UsageCounter.shared.countFirstTime(.catsFound) }
            logBoundingBoxAspectDistribution(trigger: "scan-final")
            SharedLog.app.info(
                "scan",
                "Final scan result applied",
                metadata: Self.scanLogMetadata(
                    [
                    "cats": "\(catAssets.count)",
                    "deferred": "\(final.scanState.deferredAssets)",
                    "total": "\(final.scanState.totalAssets)"
                    ],
                    state: scanState
                )
            )

            await refreshManagedOutputs(reportErrors: false)
        } catch is CancellationError {
            guard generation == scanGeneration else { return }
            var cancelled = latestScanProgressState(generation: generation)
            cancelled.phase = .cancelled
            publishTerminalScanProgress(
                cancelled,
                generation: generation,
                operation: "cancel"
            )
            SharedLog.app.info(
                "scan",
                "Scan task cancelled",
                metadata: ["generation": "\(generation)"]
            )
            await saveSnapshot(reportErrors: false)
        } catch CatCandidateCurationError.selectedSourceUnavailable {
            guard generation == scanGeneration else { return }
            photoSourceStatus = .unavailable
            var failed = latestScanProgressState(generation: generation)
            failed.phase = .failed
            failed.lastError = Self.userFacingMessage(
                for: CatCandidateCurationError.selectedSourceUnavailable
            )
            publishTerminalScanProgress(
                failed,
                generation: generation,
                operation: "source_unavailable"
            )
            SharedLog.app.warning(
                "curation",
                "Selected photo source became unavailable; previous candidates retained"
            )
            setError(CatCandidateCurationError.selectedSourceUnavailable)
            await saveSnapshot(reportErrors: false)
        } catch {
            guard generation == scanGeneration else { return }
            var failed = latestScanProgressState(generation: generation)
            failed.phase = .failed
            failed.lastError = Self.userFacingMessage(for: error)
            publishTerminalScanProgress(
                failed,
                generation: generation,
                operation: "failure"
            )
            Self.logError(error, category: "scan", operation: "perform_scan")
            setError(error)
            await saveSnapshot(reportErrors: false)
        }
    }

    /// A completed pass under the live settings replaced every record a
    /// rescan was replacing; earlier results stop counting (11/20).
    private func finishRescanPresentationIfComplete(scannedWith scanSettings: AppSettings) {
        guard settings.supersededAnalysisFingerprints != nil,
              snapshot.scanState.phase == .completed,
              !snapshot.scanState.requiresFullRescan,
              scanSettings.analysisFingerprint == settings.analysisFingerprint else { return }
        settings = settings.finishingRescan()
        snapshot.settings = settings
    }

    private func applyScanEvent(_ event: ScanEvent, generation: Int) async {
        guard generation == scanGeneration else { return }
        switch event {
        case let .progress(progressState, analyzedRecords):
            var published = progressState
            // Publish the first completed batch as a clearly-labelled quick
            // result. The 500-photo checkpoint later replaces its count, and
            // only the completed event becomes `.final`.
            if published.phase == .quickScan || published.phase == .fullScan {
                published.resultKind = .provisional
            }
            await enqueueScanProgress(
                published,
                analyzedRecords: analyzedRecords,
                generation: generation
            )

        case let .provisional(provisional):
            // The scanner's provisional snapshot contains every quick-stage
            // record, including any still held by the UI coalescer.
            discardPendingScanProgress(generation: generation)
            if isVerificationPass, provisional.assets == snapshot.assets {
                // 11/14: the newest photos are as they were; the final
                // result publishes, saves and refreshes the Widget once.
                LaunchWork.count("provisionalQuiet")
                quietScanProgress = (generation, provisional.scanState)
                return
            }
            applySnapshot(provisional)
            lastScanProgressPublicationUptime = ProcessInfo.processInfo.systemUptime
            chooseCurrentAssetIfNeeded()
            SharedLog.app.info(
                "scan",
                "Provisional scan result applied",
                metadata: Self.scanLogMetadata(
                    [
                    "cats": "\(catAssets.count)",
                    "deferred": "\(provisional.scanState.deferredAssets)",
                    "scanned": "\(provisional.scanState.scannedAssets)",
                    "total": "\(provisional.scanState.totalAssets)"
                    ],
                    state: scanState
                )
            )
            await saveSnapshot(reportErrors: false)
            // Publish a usable v1 experience after the newest 500 assets rather
            // than waiting for a potentially long full-library scan.
            if provisional.scanState.resultKind == .provisional {
                // Limited access can shrink, or assets can be deleted, before
                // the full scan completes. Reconcile album and Widget gates
                // independently so small/low-fidelity cats remain in albums.
                await refreshManagedOutputs(reportErrors: false)
            }
        }
    }

    private func enqueueScanProgress(
        _ state: ScanState,
        analyzedRecords: [AssetRecord],
        generation: Int
    ) async {
        guard generation == scanGeneration else { return }

        if var pending = pendingScanProgress,
           pending.generation == generation {
            pending.state = state
            pending.analyzedRecords.append(contentsOf: analyzedRecords)
            pending.eventCount += 1
            pendingScanProgress = pending
        } else {
            discardPendingScanProgress(generation: pendingScanProgress?.generation)
            pendingScanProgress = PendingScanProgress(
                generation: generation,
                state: state,
                analyzedRecords: analyzedRecords,
                eventCount: 1
            )
        }

        let now = ProcessInfo.processInfo.systemUptime
        let delay = ScanProgressPublicationPolicy.delay(
            lastPublicationUptime: lastScanProgressPublicationUptime,
            nowUptime: now
        )
        let isResumeCheckpoint = ScanProgressPublicationPolicy
            .isResumeCheckpoint(scannedAssets: state.scannedAssets)

        if delay == 0 {
            publishPendingScanProgress(
                generation: generation,
                operation: "timer_ready"
            )
            // A quiet verification publication changed no record: nothing
            // new to keep (11/14).
            if isResumeCheckpoint, quietScanProgress?.generation != generation {
                await saveSnapshot(reportErrors: false)
            }
            return
        }

        scheduleScanProgressPublication(
            after: delay,
            generation: generation
        )

        if isResumeCheckpoint {
            // Persistence must not depend on a screen refresh. Save a merged
            // value containing every pending record while leaving UI delivery
            // on its one-update-per-second cadence.
            await savePendingScanCheckpoint(generation: generation)
        }
    }

    private func scheduleScanProgressPublication(
        after delay: TimeInterval,
        generation: Int
    ) {
        guard scanProgressFlushTask == nil else { return }
        let delayMilliseconds = max(1, Int((delay * 1_000).rounded(.up)))
        scanProgressFlushSequence &+= 1
        let sequence = scanProgressFlushSequence
        scanProgressFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(delayMilliseconds))
            } catch {
                return
            }
            guard let self,
                  generation == self.scanGeneration,
                  sequence == self.scanProgressFlushSequence else { return }
            self.scanProgressFlushTask = nil
            self.publishPendingScanProgress(
                generation: generation,
                operation: "coalesced_timer"
            )
        }
    }

    private func publishPendingScanProgress(
        generation: Int,
        operation: String
    ) {
        LaunchWork.measure("progressPublish") {
            performPublishPendingScanProgress(generation: generation, operation: operation)
        }
    }

    private func performPublishPendingScanProgress(
        generation: Int,
        operation: String
    ) {
        guard let pending = pendingScanProgress,
              pending.generation == generation else { return }

        scanProgressFlushTask?.cancel()
        scanProgressFlushTask = nil
        scanProgressFlushSequence &+= 1
        pendingScanProgress = nil

        let publication = makeScanProgressSnapshot(
            state: pending.state,
            analyzedRecords: pending.analyzedRecords
        )
        lastScanProgressPublicationUptime = ProcessInfo.processInfo.systemUptime
        if isVerificationPass, !publication.changedRecords {
            // 11/14: a verification pass re-reading photos it already knows
            // changes no record; publishing it re-drew every tab once a
            // second. The 写真 tab says only 「猫の写真を探しています」 then.
            LaunchWork.count("progressQuiet")
            quietScanProgress = (generation, publication.state)
            return
        }
        quietScanProgress = nil
        scanState = publication.state
        snapshot = publication.snapshot
        keepScanMergeIndex(publication)
        chooseCurrentAssetIfNeeded()

        SharedLog.app.info(
            "scan",
            "Scan progress published",
            metadata: Self.scanLogMetadata(
                [
                    "cats": "\(publication.catAssetCount)",
                    "coalescedEvents": "\(pending.eventCount)",
                    "deferred": "\(publication.state.deferredAssets)",
                    "operation": operation,
                    "records": "\(pending.analyzedRecords.count)",
                    "phase": publication.state.phase.rawValue,
                    "scanned": "\(publication.state.scannedAssets)",
                    "total": "\(publication.state.totalAssets)"
                ],
                state: publication.state
            )
        )
    }

    private func publishTerminalScanProgress(
        _ terminalState: ScanState,
        generation: Int,
        operation: String
    ) {
        let analyzedRecords: [AssetRecord]
        if let pending = pendingScanProgress,
           pending.generation == generation {
            analyzedRecords = pending.analyzedRecords
        } else {
            analyzedRecords = []
        }
        discardPendingScanProgress(generation: generation)

        let publication = makeScanProgressSnapshot(
            state: terminalState,
            analyzedRecords: analyzedRecords
        )
        scanState = publication.state
        snapshot = publication.snapshot
        keepScanMergeIndex(publication)
        lastScanProgressPublicationUptime = ProcessInfo.processInfo.systemUptime
        chooseCurrentAssetIfNeeded()
        SharedLog.app.debug(
            "scan",
            "Pending scan progress flushed at scan boundary",
            metadata: [
                "operation": operation,
                "records": "\(analyzedRecords.count)",
                "scanned": "\(publication.state.scannedAssets)"
            ]
        )
    }

    private func latestScanProgressState(generation: Int) -> ScanState {
        guard let pending = pendingScanProgress,
              pending.generation == generation else {
            if let quiet = quietScanProgress, quiet.generation == generation { return quiet.state }
            return scanState
        }
        return pending.state
    }

    private func discardPendingScanProgress(generation: Int?) {
        guard generation == nil
            || pendingScanProgress?.generation == generation else { return }
        scanProgressFlushTask?.cancel()
        scanProgressFlushTask = nil
        scanProgressFlushSequence &+= 1
        pendingScanProgress = nil
    }

    private func resetScanProgressCoalescer() {
        quietScanProgress = nil
        scanProgressFlushTask?.cancel()
        scanProgressFlushTask = nil
        scanProgressFlushSequence &+= 1
        pendingScanProgress = nil
        lastScanProgressPublicationUptime = nil
    }

    private func savePendingScanCheckpoint(generation: Int) async {
        guard let pending = pendingScanProgress,
              pending.generation == generation else { return }
        let checkpoint = makeScanProgressSnapshot(
            state: pending.state,
            analyzedRecords: pending.analyzedRecords
        )
        // Only new analysis is worth a checkpoint (11/14).
        if isVerificationPass, !checkpoint.changedRecords {
            LaunchWork.count("checkpointSkipped")
            return
        }
        await saveSnapshot(checkpoint.snapshot, reportErrors: false, synchronizesWidgetAuthority: false)
    }

    /// Produces the one value assigned to `snapshot` for a UI publication. A
    /// stable index preserves the existing asset order and lets every pending
    /// batch be merged in one pass instead of rebuilding a full dictionary for
    /// each scanner event.
    private func makeScanProgressSnapshot(
        state: ScanState,
        analyzedRecords: [AssetRecord]
    ) -> ScanProgressSnapshot {
        LaunchWork.measure("progressMerge") {
            performMakeScanProgressSnapshot(state: state, analyzedRecords: analyzedRecords)
        }
    }

    private func performMakeScanProgressSnapshot(
        state: ScanState,
        analyzedRecords: [AssetRecord]
    ) -> ScanProgressSnapshot {
        var updated = snapshot
        var changedRecords = false
        var mergedIndex: [String: Int]?
        if !analyzedRecords.isEmpty {
            // The index of the published snapshot is kept while its records
            // are unchanged, instead of rebuilt (10,000 entries) per publication.
            let content = photoPresentationRevisions.content
            var indexByIdentifier: [String: Int]
            if let cached = scanMergeIndex, cached.count == updated.assets.count, cached.content == content {
                indexByIdentifier = cached.index
            } else {
                indexByIdentifier = Dictionary(
                    updated.assets.indices.map { (updated.assets[$0].localIdentifier, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                scanMergeIndex = (updated.assets.count, content, indexByIdentifier)
            }
            changedRecords = ScanProgressMerge.merge(
                analyzedRecords, into: &updated.assets,
                index: &indexByIdentifier, likes: sharedLikeRecords)
            mergedIndex = indexByIdentifier
        }
        if isVerificationPass, !changedRecords {
            // Same records, so the same cats and posture summary: only the
            // counts move (11/14). Nothing here is published.
            var quiet = ScanProgressPublicationPolicy.preservingLiveRescanIntent(
                pending: state, live: snapshot.scanState)
            quiet.postureSummary = snapshot.scanState.postureSummary
            if quiet.purpose == .postureRepair { quiet.purpose = nil }
            var held = snapshot
            held.scanState = quiet
            return ScanProgressSnapshot(snapshot: held, state: quiet,
                                        catAssetCount: snapshot.scanState.catAssets,
                                        changedRecords: false)
        }

        let candidateCats = candidateCatAssets(updated)
        var reconciledState = ScanProgressPublicationPolicy
            .preservingLiveRescanIntent(
                pending: state,
                live: snapshot.scanState
            )
        // A user-requested full scan is monotonic until the replacement scan
        // starts. An older generation's delayed timer must not roll the intent
        // back while `rescan()` is awaiting durable storage.
        reconciledState.postureSummary = PostureScanSummary(records: candidateCats)
        if reconciledState.purpose == .postureRepair {
            reconciledState.purpose = nil
        }
        updated.scanState = reconciledState
        updated.updatedAt = .now
        return ScanProgressSnapshot(
            snapshot: updated,
            state: reconciledState,
            catAssetCount: candidateCats.count,
            changedRecords: changedRecords,
            mergeIndex: mergedIndex
        )
    }

    /// 11/20: the index built for a publication stays valid for the snapshot
    /// it published; the next second's merge reuses it instead of hashing
    /// every identifier again (about 50,000 in a large library).
    private func keepScanMergeIndex(_ publication: ScanProgressSnapshot) {
        guard let index = publication.mergeIndex,
              index.count == snapshot.assets.count else { return }
        scanMergeIndex = (snapshot.assets.count, photoPresentationRevisions.content, index)
    }

    /// The same records as `candidateSnapshot(input).catAssets`, without
    /// copying and curating every record first (11/20): the cats are picked
    /// first, then curated. Both filters keep order, so the result is equal.
    private func candidateCatAssets(_ input: LibrarySnapshot) -> [AssetRecord] {
        var cats = input
        cats.assets = input.catAssets
        return candidateSnapshot(cats).assets
    }

    private func applySnapshot(
        _ newSnapshot: LibrarySnapshot,
        preservingLiveSettings: Bool = true
    ) {
        LaunchWork.measure("applySnapshot") {
            performApplySnapshot(newSnapshot, preservingLiveSettings: preservingLiveSettings)
        }
    }

    private func performApplySnapshot(
        _ newSnapshot: LibrarySnapshot,
        preservingLiveSettings: Bool
    ) {
        // A full scan can run while the user adds a photo to “思い出” or while the
        // quick-stage album/cache publication updates display history. Merge
        // those live mutations instead of replacing them with scan-start state.
        let durableLikeRecords = sharedLikeRecords.isEmpty
            ? ((try? SharedLikeStore.readAll()) ?? [:])
            : sharedLikeRecords
        let receivedImportIdentifiers = Set(durableLikeRecords.compactMap {
            key,
            value in
            value.isReceivedMemoryImport == true ? key : nil
        })
        var currentlyVisibleImportIdentifiers = Set<String>()
        if !receivedImportIdentifiers.isEmpty {
            let result = PHAsset.fetchAssets(
                withLocalIdentifiers: Array(receivedImportIdentifiers),
                options: nil
            )
            result.enumerateObjects { asset, _, _ in
                currentlyVisibleImportIdentifiers.insert(asset.localIdentifier)
            }
        }
        // 11/20: a received photo missing from one fetch is only hidden
        // from this snapshot. Recently Deleted, iCloud and limited access
        // all bring photos back, so absence never writes an un-like; only
        // the person's own un-like removes the mark.
        let liveByIdentifier = Dictionary(
            snapshot.assets.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var merged = newSnapshot
        merged.assets = newSnapshot.assets.filter {
            !receivedImportIdentifiers.contains($0.localIdentifier)
                || currentlyVisibleImportIdentifiers.contains($0.localIdentifier)
        }.map {
            var record = $0.preservingUserState(from: liveByIdentifier[$0.localIdentifier])
            if let sharedLike = sharedLikeRecords[record.localIdentifier] {
                record.liked = sharedLike.isLiked
                record.likedAt = sharedLike.likedAt
            }
            return record
        }
        // A selected scan-source album legitimately omits Photos assets that
        // were explicitly imported from a private window. Those assets still
        // belong to the person's global "思い出" collection. Preserve their
        // latest local records instead of letting an unrelated scan erase
        // them from the PDF/book source pool.
        let scannedIdentifiers = Set(merged.assets.map(\.localIdentifier))
        merged.assets.append(contentsOf: liveByIdentifier.values.filter {
            !scannedIdentifiers.contains($0.localIdentifier)
                && sharedLikeRecords[$0.localIdentifier]?.isReceivedMemoryImport == true
                && currentlyVisibleImportIdentifiers.contains($0.localIdentifier)
        }.sorted { $0.localIdentifier < $1.localIdentifier })
        if let liveAlbumIdentifier = snapshot.albumLocalIdentifier {
            merged.albumLocalIdentifier = liveAlbumIdentifier
        }
        // An album can be opened while a long scan is using its start-of-run
        // snapshot. Preserve that newer bounded aggregate at publication time.
        if let liveAlbumUsage = snapshot.albumUsage {
            merged.albumUsage = liveAlbumUsage
        }
        // A scan owns a start-of-run settings snapshot. Calendar grouping can
        // be edited while that long scan is in flight, so progress/final
        // publications must not roll the newly saved local date back.
        if preservingLiveSettings {
            merged.settings = snapshot.settings
        }

        let candidateCats = candidateCatAssets(merged)
        merged.scanState.postureSummary = PostureScanSummary(records: candidateCats)
        if merged.scanState.purpose == .postureRepair {
            merged.scanState.purpose = nil
        }

        snapshot = merged
        scanState = merged.scanState
        settings = merged.settings.normalized()
        refreshCurrentAsset()
    }

    /// Reads only cached detector rectangles from the already-filtered
    /// candidate snapshot. No PhotoKit image request or Vision request occurs.
    private func logBoundingBoxAspectDistribution(trigger: String) {
        let distribution = CatBoundingBoxAspectDistribution(
            records: candidateSnapshot(snapshot).catAssets
        )
        var metadata = distribution.logMetadata
        metadata["trigger"] = trigger
        SharedLog.app.info(
            "album",
            "Cat bounding-box aspect distribution measured",
            metadata: metadata
        )
    }

    /// The small App Group file is the canonical cross-process source for
    /// likes. Import the pre-Build-6 snapshot values once, then apply both
    /// widget and app mutations to the in-memory snapshot. Explicit false
    /// records are tombstones, so a widget unlike cannot be resurrected by an
    /// older snapshot.
    @discardableResult
    private func synchronizeSharedLikes(
        importLegacyLikes: Bool,
        trigger: String
    ) -> Bool {
        do {
            let records: [String: SharedLikeRecord]
            if importLegacyLikes {
                let legacyRecords = snapshot.assets.compactMap { asset -> SharedLikeRecord? in
                    guard asset.liked else { return nil }
                    let likedAt = asset.likedAt ?? snapshot.updatedAt
                    return SharedLikeRecord(
                        localIdentifier: asset.localIdentifier,
                        isLiked: true,
                        likedAt: likedAt,
                        changedAt: likedAt
                    )
                }
                records = try SharedLikeStore.mergeLegacyLikes(legacyRecords)
            } else {
                records = try SharedLikeStore.readAll()
            }

            // Compare the canonical cache, not the scan snapshot: scans may
            // already have applied the value while an open browser still owns
            // its earlier confirmed override.
            let confirmedChanges = records.values.filter {
                sharedLikeRecords[$0.localIdentifier]?.isLiked != $0.isLiked
            }
            sharedLikeRecords = records
            let wasInteractionReady = isLikeInteractionReady
            refreshLikeInteractionState()
            if !wasInteractionReady && isLikeInteractionReady {
                WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
                SharedLog.app.info(
                    "like",
                    "Widget like interaction enabled after legacy migration"
                )
            }
            var updatedSnapshot = snapshot
            var changedCount = 0
            var matchedCount = 0
            for index in updatedSnapshot.assets.indices {
                guard let record = records[updatedSnapshot.assets[index].localIdentifier] else {
                    continue
                }
                matchedCount += 1
                let asset = updatedSnapshot.assets[index]
                guard asset.liked != record.isLiked || asset.likedAt != record.likedAt else { continue }
                Self.applySharedLikeRecord(record, at: index, to: &updatedSnapshot)
                changedCount += 1
            }

            if changedCount > 0 {
                updatedSnapshot.updatedAt = .now
                // An explicit value replacement is required here. Mutating an
                // element nested inside `@Published snapshot` did update the
                // model and disk shadow, but did not reliably invalidate views;
                // the next scan's whole-snapshot assignment masked that bug.
                snapshot = updatedSnapshot
                refreshCurrentAsset()
            }
            let sharedLikedCount = records.values.lazy.filter(\.isLiked).count
            let visibleLikedCount = updatedSnapshot.assets.lazy.filter(\.liked).count
            for record in confirmedChanges {
                NotificationCenter.default.post(
                    name: .confirmedMemorySavedStateChanged,
                    object: ConfirmedMemorySavedState(
                        localIdentifier: record.localIdentifier, isSaved: record.isLiked
                    )
                )
            }
            SharedLog.app.info(
                "like",
                "Shared like state synchronized",
                metadata: [
                    "changedAssets": "\(changedCount)",
                    "matchedAssets": "\(matchedCount)",
                    "records": "\(records.count)",
                    "sharedLiked": "\(sharedLikedCount)",
                    "source": "app-group",
                    "trigger": trigger,
                    "visibleLiked": "\(visibleLikedCount)"
                ]
            )
            return changedCount > 0
        } catch {
            savedPhotoStateReadFailed = true
            Self.logError(error, category: "like", operation: "synchronize_shared_likes")
            return false
        }
    }

    private func refreshLikeInteractionState() {
        do {
            let state = try SharedLikeStore.stateSnapshot()
            isLikeInteractionReady = state.isInteractionReady
            savedPhotoIdentifiers = Set(sharedLikeRecords.compactMap { $0.value.isLiked ? $0.key : nil })
            savedPhotoStateReadFailed = false
        } catch {
            savedPhotoStateReadFailed = true
            Self.logError(error, category: "like", operation: "read_like_state")
        }
    }

    private static func applySharedLikeRecord(
        _ record: SharedLikeRecord,
        at index: Int,
        to snapshot: inout LibrarySnapshot
    ) {
        snapshot.assets[index].liked = record.isLiked
        snapshot.assets[index].likedAt = record.likedAt
    }

    private static func albumUsageToken(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 64 else { return nil }
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
        )
        guard value.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return value
    }

    private func chooseCurrentAssetIfNeeded() {
        LaunchWork.measure("chooseToday") { performChooseCurrentAssetIfNeeded() }
    }

    private func performChooseCurrentAssetIfNeeded() {
        guard canPresentCatIdentity else {
            if currentAsset != nil { currentAsset = nil }
            return
        }
        let eligible = candidateSnapshot(snapshot)
        let resolution = TodayPhotoSelectionPolicy.resolve(
            from: eligible.assets,
            settings: settings,
            previousState: todayPhotoSelectionState,
            selector: photoSelector,
            isConfident: isConfidentCatForPicks
        )
        // An equal assignment still publishes and re-draws every tab.
        if currentAsset != resolution.asset { currentAsset = resolution.asset }
        if resolution.state != todayPhotoSelectionState {
            todayPhotoSelectionState = resolution.state
            todayPhotoSelectionStore.save(resolution.state)
            SharedLog.app.info(
                "today",
                "Today photo selection changed",
                metadata: [
                    "asset": resolution.asset.map {
                        SharedLog.shortHash($0.localIdentifier)
                    } ?? "none"
                ]
            )
        }
    }

    private func refreshCurrentAsset() {
        // Re-resolve the persisted local-day receipt as well as the asset
        // value. This keeps midnight/foreground activation correct while an
        // ordinary snapshot or like refresh retains the same eligible photo.
        chooseCurrentAssetIfNeeded()
    }

    private func createOrUpdateAlbum(reportErrors: Bool) async {
        await enqueueManagedOutputMutation { model in
            await model.performCreateOrUpdateAlbum(reportErrors: reportErrors)
        }
    }

    private func refreshManagedOutputs(reportErrors: Bool) async {
        await enqueueManagedOutputMutation { model in
            // The 「うちの子」 album left the app (10/31): nothing new is written
            // to Photos, and an album made before stays as the person left it.
            let hasCatPhotos = model.hasEligibleDisplayCandidates(in: model.snapshot)
            model.publishWidgetLibraryStatus(hasCatPhotos: hasCatPhotos)
            if hasCatPhotos {
                await model.performRebuildWidgetCache(reportErrors: reportErrors)
            } else {
                await model.performClearWidgetOutput(reportErrors: reportErrors)
            }
        }
    }

    private func performCreateOrUpdateAlbum(reportErrors: Bool) async {
        let selected = albumSelector.select(from: candidateSnapshot(snapshot))
        guard !selected.isEmpty else {
            await performClearManagedAlbum(reportErrors: false)
            // No cat photos is a state the screens show, never an alert (11/14).
            albumStatus = .failed(
                message: Self.userFacingMessage(for: NekoWidgetError.noCatPhotos)
            )
            return
        }

        if reportErrors { errorMessage = nil }
        albumStatus = .updating
        SharedLog.app.info(
            "album",
            "Album synchronization started",
            metadata: [
                "hasExistingAlbum": "\(snapshot.albumLocalIdentifier != nil)",
                "selected": "\(selected.count)"
            ]
        )
        do {
            let identifier = try await albumService.createOrUpdateAlbum(
                named: settings.albumName,
                assetIdentifiers: selected.map(\.localIdentifier),
                existingAlbumIdentifier: snapshot.albumLocalIdentifier
            )
            snapshot.albumLocalIdentifier = identifier
            snapshot.updatedAt = .now
            await saveSnapshot(reportErrors: reportErrors)
            albumStatus = .ready(photoCount: selected.count, updatedAt: .now)
            SharedLog.app.info(
                "album",
                "Album synchronization finished",
                metadata: ["photoCount": "\(selected.count)"]
            )
        } catch {
            albumStatus = .failed(message: Self.userFacingMessage(for: error))
            Self.logError(error, category: "album", operation: "synchronize_album")
            if reportErrors { setError(error) }
        }
    }

    private func enqueueManagedOutputMutation(
        _ operation: @escaping @MainActor (AppViewModel) async -> Void
    ) async {
        managedOutputMutationSequence += 1
        let sequence = managedOutputMutationSequence
        let previous = managedOutputMutationTail
        let task = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            guard let self else { return }
            await operation(self)
        }
        managedOutputMutationTail = task
        await task.value
        if managedOutputMutationSequence == sequence {
            managedOutputMutationTail = nil
        }
    }

    private func rebuildWidgetCache(reportErrors: Bool) async {
        await enqueueManagedOutputMutation { model in
            await model.performRebuildWidgetCache(reportErrors: reportErrors)
        }
    }

    func refreshCloudyWindow() async {
        // The first visit to Photos can publish an album preference even
        // after 「写真はあとで」. Recheck when the queued work actually runs.
        // Only the normal permission/scan paths revoke or establish access.
        await enqueueManagedOutputMutation { model in
            guard model.catIdentityLoadState == .ready, model.canPresentPhotoCandidates else { return }
            await model.performRebuildWidgetCache(reportErrors: true)
        }
    }

    func refreshInstalledCloudyWindows() async {
        guard catIdentityLoadState == .ready, canReadPhotos else { return }
        do {
            try synchronizeCloudyWindowMetadata()
            try await CloudyWindowImagePreparer.shared.prepare()
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
        } catch {
            Self.logError(error, category: "widget-cache", operation: "cloudy_installation")
        }
    }

    private func performRebuildWidgetCache(reportErrors: Bool) async {
        SharedLog.app.info(
            "widget-cache",
            "Widget cache rebuild requested",
            metadata: ["assets": "\(snapshot.assets.count)"]
        )
        personalReplenishmentTask?.cancel()
        personalPreparationGeneration += 1
        let generation = personalPreparationGeneration
        do {
            let revision = try synchronizePersonalWidgetAuthority()
            let input = candidateSnapshot(snapshot)
            let probable = personalWidgetProbablePhotoIDs(input.assets)
            // 11/15: the newest new cat photos (8 at most) and, for the coming
            // week, cat photos from earlier years on those dates join the
            // bounded pool first, so a new day and a date day find theirs.
            // One pass over the loaded capture dates; no library fetch.
            let cloudyPriorityPhotos: Set<String>
            if CloudyWindowAvailability.isAvailable {
                let cats = input.assets.lazy.filter { $0.isCatCandidate && !$0.isScreenshot }
                cloudyPriorityPhotos = CloudyWindowStore.newPhotoIDs(cats.filter { $0.lastShownAt == nil },
                    id: { $0.localIdentifier }, takenAt: { $0.creationDate })
                    .union(cloudyWindowDatePhotoIDs(cats))
                    .union(cloudyWindowMilestonePhotoIDs(cloudyWindowMilestones()))
            } else {
                cloudyPriorityPhotos = []
            }
            let result = try await widgetCacheBuilder.replenishPersonal(
                from: input, eligibilityRevision: revision,
                priorityPhotoIDs: CloudyWindowStore.shared.albumPriorityPhotoIDs().union(cloudyPriorityPhotos),
                probablePhotoIDs: probable)
            // 11/20: the photos just prepared reach the Widgets even when the
            // cloudy-window step fails; that failure is reported as before.
            var cloudyFailure: Error?
            do {
                try synchronizeCloudyWindowMetadata()
                try await CloudyWindowImagePreparer.shared.prepare()
            } catch {
                cloudyFailure = error
            }
            // Preparation is not a view. Keep legacy lastShownAt/shownCount
            // unchanged; the shared journal records issued slots separately.
            reloadAllWidgetTimelines()
            if let cloudyFailure {
                Self.logError(cloudyFailure, category: "widget-cache", operation: "rebuild_cache")
                if reportErrors { setError(cloudyFailure) }
            }
            SharedLog.app.info(
                "widget-cache",
                "Widget timeline reload requested",
                metadata: [
                    "entries": "\(result.candidateCount)",
                    "uniqueAssets": "\(result.candidateCount)"
                ]
            )
            if result.hasMore {
                // 11/14: the remaining rounds wait for the screen to settle,
                // run below its priority, and reload the Widget once at the end.
                personalReplenishmentTask = Task(priority: .utility) { [weak self] in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard let self else { return }
                    var attemptedPhotoIDs = result.attemptedPhotoIDs
                    var added = false
                    defer { if added { self.reloadAllWidgetTimelines() } }
                    for _ in 0..<10 {
                        guard !Task.isCancelled, generation == self.personalPreparationGeneration,
                              UIApplication.shared.applicationState == .active else { return }
                        await Task.yield()
                        LaunchWork.count("replenishRound")
                        do {
                            let batch = try await self.widgetCacheBuilder.replenishPersonal(
                                from: input, eligibilityRevision: revision,
                                skippingPhotoIDs: attemptedPhotoIDs,
                                priorityPhotoIDs: CloudyWindowStore.shared.albumPriorityPhotoIDs().union(cloudyPriorityPhotos),
                                probablePhotoIDs: probable)
                            attemptedPhotoIDs.formUnion(batch.attemptedPhotoIDs)
                            // 11/20: counted before the cloudy step, so its
                            // failure still reloads the Widgets on the way out.
                            if batch.addedCount > 0 { added = true }
                            try self.synchronizeCloudyWindowMetadata()
                            try await CloudyWindowImagePreparer.shared.prepare()
                            if !batch.hasMore { return }
                        } catch { return } // Next foreground/BG opportunity can resume.
                    }
                }
            }
        } catch {
            Self.logError(error, category: "widget-cache", operation: "rebuild_cache")
            if reportErrors { setError(error) }
        }
    }

    /// Unreadable records fail closed, except when they could not be read only
    /// because the iPhone was locked (prewarm, background launch): the album
    /// and Widget made from them stay, and the start runs again after unlock.
    /// 11/20: a failed start never changes the person's Photos library. The
    /// legacy managed album keeps its photos; only the app's own Widget
    /// output is cleared (it may show photos the app can no longer vouch for).
    private func clearOutputsAfterStartupFailure() async {
        guard !startupFailureMayBeLockedFiles else {
            SharedLog.app.info("lifecycle", "Kept album and Widget outputs after a locked startup failure")
            return
        }
        await clearWidgetOutput(reportErrors: false)
    }

    private func performClearManagedAlbum(reportErrors: Bool) async {
        do {
            try await albumService.removeAllAssets(
                existingAlbumIdentifier: snapshot.albumLocalIdentifier
            )
            albumStatus = .ready(photoCount: 0, updatedAt: .now)
        } catch {
            albumStatus = .failed(message: Self.userFacingMessage(for: error))
            Self.logError(error, category: "album", operation: "clear_album")
            if reportErrors { setError(error) }
        }
    }

    private func clearWidgetOutput(reportErrors: Bool) async {
        await enqueueManagedOutputMutation { model in
            await model.performClearWidgetOutput(reportErrors: reportErrors)
        }
    }

    private func performClearWidgetOutput(reportErrors: Bool) async {
        do {
            personalReplenishmentTask?.cancel()
            personalPreparationGeneration += 1
            forgetWidgetAuthoritySync()
            let revision = try PersonalRediscoveryStore.shared.updateEligibility(
                photoIDs: [], scopeIdentifier: "invalidated", isAuthorized: false, now: .now)
            try await widgetCacheBuilder.clearPersonal(expectedRevision: revision)
            // 11/20: the cloudy window's clear and cloudy copies go now too.
            try? CloudyWindowStore.shared.releasePreparedImages()
            reloadAllWidgetTimelines()
        } catch {
            Self.logError(error, category: "widget-cache", operation: "clear_cache")
            if reportErrors { setError(error) }
        }
    }

    private func hasEligibleDisplayCandidates(in value: LibrarySnapshot) -> Bool {
        let eligible = candidateSnapshot(value)
        return photoSelector.selectOne(
            from: eligible.assets,
            settings: eligible.settings
        ) != nil
    }

    private func hasEligibleAlbumCandidates(in value: LibrarySnapshot) -> Bool {
        !albumSelector.select(from: candidateSnapshot(value)).isEmpty
    }

    private func saveSnapshot(reportErrors: Bool) async {
        await saveSnapshot(snapshot, reportErrors: reportErrors, synchronizesWidgetAuthority: true)
    }

    /// `synchronizesWidgetAuthority` is false only for a scan's 1,000-photo
    /// resume checkpoint (11/14): it carries records not yet published, adds
    /// photos at most, and the scan's provisional and final results sync the
    /// Widget authority anyway. Revocations (permission, scope, deletion)
    /// never arrive through a checkpoint.
    private func saveSnapshot(
        _ value: LibrarySnapshot,
        reportErrors: Bool,
        synchronizesWidgetAuthority: Bool
    ) async {
        LaunchWork.count("saveSnapshot")
        guard catIdentityLoadState == .ready else {
            logCandidateAuthorityUnavailable(operation: "save_snapshot")
            return
        }
        guard let store else {
            if reportErrors,
               let storeInitializationError {
                errorMessage = storeInitializationError
            }
            return
        }
        do {
            // Publish permission/scope changes before an awaited disk operation
            // can let a Widget intent validate an obsolete candidate pool.
            if synchronizesWidgetAuthority {
                // Only `saveSnapshot(reportErrors:)` asks for it, with the
                // current snapshot, so the last sync can be reused.
                _ = try synchronizePersonalWidgetAuthority()
            }
            let wrote = try await store.save(value)
            if !wrote { LaunchWork.count("storeSaveUnchanged") }
        } catch {
            Self.logError(error, category: "storage", operation: "save_snapshot")
            if reportErrors { setError(error) }
        }
    }

    /// Everything the Widget authority and the cloudy-window metadata are
    /// derived from (11/14). The same key within 10 minutes means the same
    /// answer, so the sync is skipped; after launch it was asked for about
    /// 20 times (album refresh, cache rebuild, each scan stage, each save,
    /// each Widget refill) with nothing changed in between.
    private struct WidgetAuthorityKey: Equatable {
        var version: LibraryPresentationVersion
        var settings: AppSettings
        var authorized: Bool
        var received: Set<String>
        var day: DateComponents
        var cloudyWindow: Bool
    }
    private var widgetAuthoritySync = ReuseGate<WidgetAuthorityKey, String>(reuseSeconds: 600)
    private var cloudyMetadataCache = ReuseGate<WidgetAuthorityKey, [String: CloudyWindowPhotoMetadata]>(
        reuseSeconds: .infinity)

    private var widgetAuthorityKey: WidgetAuthorityKey {
        WidgetAuthorityKey(
            version: presentationVersion,
            settings: snapshot.settings,
            authorized: canPresentPhotoCandidates && catIdentityLoadState == .ready,
            received: receivedPhotoIdentifiers,
            day: Calendar.current.dateComponents([.year, .month, .day], from: .now),
            cloudyWindow: CloudyWindowAvailability.isAvailable)
    }

    /// Forgets the last sync, so the next one runs: the stored authority was
    /// changed outside it (suspended, cleared).
    private func forgetWidgetAuthoritySync() {
        widgetAuthoritySync.forget()
    }

    /// `input` nil means the current snapshot, the only case that may reuse
    /// the last result. Returns the eligibility revision.
    @discardableResult
    private func synchronizePersonalWidgetAuthority(input: LibrarySnapshot? = nil) throws -> String {
        try synchronizePersonalWidgetAuthorityReportingReuse(input: input).revision
    }

    private func synchronizePersonalWidgetAuthorityReportingReuse(
        input: LibrarySnapshot? = nil
    ) throws -> (revision: String, reused: Bool) {
        let key = input == nil ? widgetAuthorityKey : nil
        let uptime = ProcessInfo.processInfo.systemUptime
        if let revision = widgetAuthoritySync.reusable(for: key, uptime: uptime) {
            LaunchWork.count("personalWidgetSyncReused")
            return (revision, true)
        }
        let revision = try LaunchWork.measure("personalWidgetSync") {
            try performSynchronizePersonalWidgetAuthority(input: input)
        }
        widgetAuthoritySync.record(revision, for: key, uptime: uptime)
        return (revision, false)
    }

    private func performSynchronizePersonalWidgetAuthority(input: LibrarySnapshot? = nil) throws -> String {
        let now = Date.now
        let curated = candidateSnapshot(input ?? snapshot)
        let eligible = photoSelector.eligibleCandidates(from: curated.assets,
            settings: curated.settings, now: now)
        let dates = Dictionary(eligible.compactMap { record in
            record.sourceModificationDate.map { (record.localIdentifier, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let authorized = canPresentPhotoCandidates && catIdentityLoadState == .ready
        let eligibleIDs = Set(eligible.map(\.localIdentifier))
        var bootstrap: [PersonalRediscoveryCandidate] = []
        // Adopt usable cached photos atomically with the new authority. An
        // empty state would otherwise disable the old Provider fallback before
        // asynchronous PhotoKit preparation has produced its first image.
        if authorized {
            let current = try PersonalRediscoveryStore.shared.snapshot(now: now)
            let hasRetainedCandidate = current?.candidates.contains {
                eligibleIDs.contains($0.item.localIdentifier)
                    && $0.item.sourceModificationDate == dates[$0.item.localIdentifier]
            } ?? false
            if !hasRetainedCandidate,
               let manifestURL = SharedContainer.widgetManifestURL,
               let cache = SharedContainer.widgetCacheDirectoryURL {
                bootstrap = WidgetCacheBuilder.personalBootstrapCandidates(from: eligible,
                    manifest: try? AtomicJSON.read(WidgetManifest.self, from: manifestURL),
                    cacheDirectory: cache, now: now)
                let bootstrapIDs = Set(bootstrap.map { $0.item.localIdentifier })
                let accessibleIDs = Set(WidgetCacheBuilder.currentPersonalRecords(
                    from: eligible.filter { bootstrapIDs.contains($0.localIdentifier) }).map(\.localIdentifier))
                bootstrap.removeAll { !accessibleIDs.contains($0.item.localIdentifier) }
            }
        }
        let scope = "\(curated.settings.analysisFingerprint)|\(curated.settings.dateRange.rawValue)|\(curated.settings.minimumCatAreaRatio)|\(curated.settings.widgetEntryIntervalMinutes)"
        // 11/20: a very large library keeps a bounded set in the shared file
        // (PersonalRediscoveryStore.maximumPersistedEligibleCount); the new,
        // date and album photos the windows will ask for stay in it.
        var preferred = Set<String>()
        if eligibleIDs.count > PersonalRediscoveryStore.maximumPersistedEligibleCount,
           CloudyWindowAvailability.isAvailable {
            let cats = eligible.lazy.filter { $0.isCatCandidate && !$0.isScreenshot }
            preferred = CloudyWindowStore.newPhotoIDs(cats, now: now, id: { $0.localIdentifier },
                                                      takenAt: { $0.creationDate })
                .union(cloudyWindowDatePhotoIDs(cats))
                .union(CloudyWindowStore.shared.albumPriorityPhotoIDs(now: now))
                .union(CloudyWindowStore.shared.photoIDsInUse(now: now))
        }
        let revision = try PersonalRediscoveryStore.shared.updateEligibility(
            photoIDs: eligibleIDs, scopeIdentifier: scope,
            isAuthorized: authorized, now: now, photoModificationDates: dates,
            bootstrapCandidates: bootstrap, preferredPhotoIDs: preferred,
            interval: TimeInterval(curated.settings.widgetEntryIntervalMinutes * 60))
        if authorized {
            // 11/14: たぶん猫 go to the end of the daily plan; today's photo
            // and any slot already given to a Widget stay.
            try PersonalRediscoveryStore.shared.updateCatTiers(
                probablePhotoIDs: personalWidgetProbablePhotoIDs(eligible), now: now)
        }
        try synchronizeCloudyWindowMetadata(input: input == nil ? nil : curated)
        if !bootstrap.isEmpty { reloadAllWidgetTimelines() }
        return revision
    }

    /// 11/14: the daily photo's たぶん猫 (CatPickTier, with the user's vouching).
    private func personalWidgetProbablePhotoIDs(_ records: [AssetRecord]) -> Set<String> {
        Set(records.filter { !isConfidentCatForPicks($0) }.map(\.localIdentifier))
    }

    /// 11/13: adding the first or a second cat profile (or deleting back to
    /// one) changes which photos count for a cat. The per-cat 「くもりのまど」
    /// reads only the profile IDs written here, so write them now rather
    /// than waiting for the next Widget rebuild.
    private func synchronizeCloudyWindowProfilesAfterCountChange() {
        guard catIdentityLoadState == .ready, canReadPhotos else { return }
        do {
            try synchronizeCloudyWindowMetadata()
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
        } catch {
            Self.logError(error, category: "widget-cache", operation: "cloudy_profile_count")
        }
    }

    /// 11/15: the family notebook gained (or lost the last) cat that is not
    /// linked to a cat of this iPhone. Turning the single-cat rule off keeps
    /// the only cat's page photo first, as adding a second profile does.
    /// Called only when the value changes, never while scrolling.
    func setFamilyCatsOutsideProfiles(_ value: Bool) async {
        guard CatSingleCatRule.familyCatsOutsideProfiles != value else { return }
        if value, catIdentityLoadState == .ready, let shown = singleCatShownPhotoIdentifier() {
            do {
                _ = try await mutateCatHouseholdIdentity { state in
                    if shown.profileID == state.singleCatProfileID {
                        state.pinSingleCatPhotoBeforeAnotherProfile(shownPhotoIdentifier: shown.photo)
                    }
                }
            } catch {
                Self.logError(error, category: "cat-identity", operation: "pin_before_family_cat")
            }
        }
        CatSingleCatRule.familyCatsOutsideProfiles = value
        objectWillChange.send()
        synchronizeCloudyWindowProfilesAfterCountChange()
    }

    /// The photo the only cat's page shows now when it has no key photo: the
    /// newest of its photos, ordered as the page orders them (nil dates last,
    /// then identifier). nil unless the household has exactly one profile.
    private func singleCatShownPhotoIdentifier() -> (profileID: UUID, photo: String?)? {
        guard let profileID = catHouseholdIdentity?.singleCatProfileID else { return nil }
        let photos = catProfilePhotoIdentifiers[profileID] ?? []
        var datesByIdentifier: [String: Date] = [:]
        for asset in readableSourceSnapshot.assets where photos.contains(asset.localIdentifier) {
            if let date = asset.creationDate { datesByIdentifier[asset.localIdentifier] = date }
        }
        let newest = photos.min { lhs, rhs in
            let left = datesByIdentifier[lhs] ?? profilePhotoAlbumAssetDates[lhs]
            let right = datesByIdentifier[rhs] ?? profilePhotoAlbumAssetDates[rhs]
            switch (left, right) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs < rhs
            }
        }
        return (profileID, newest)
    }

    private func synchronizeCloudyWindowMetadata(input: LibrarySnapshot? = nil) throws {
        try LaunchWork.measure("cloudyMetadata") { try performSynchronizeCloudyWindowMetadata(input: input) }
    }

    private func performSynchronizeCloudyWindowMetadata(input: LibrarySnapshot? = nil) throws {
        guard CloudyWindowAvailability.isAvailable else { return }
        // The store still runs each time: it keeps only the photos its
        // current candidates need, and a Widget refill adds candidates.
        try CloudyWindowStore.shared.synchronize(metadata: cloudyWindowMetadata(input: input),
            profiles: Dictionary(uniqueKeysWithValues: catProfiles.map { ($0.id.uuidString.lowercased(), $0.displayName) }),
            milestones: cloudyWindowMilestones(),
            departed: cloudyWindowDepartedProfileIDs())
    }

    private func cloudyWindowMetadata(input: LibrarySnapshot? = nil) -> [String: CloudyWindowPhotoMetadata] {
        let key = input == nil ? widgetAuthorityKey : nil
        if let cached = cloudyMetadataCache.reusable(for: key, uptime: 0) { return cached }
        let metadata = makeCloudyWindowMetadata(source: input ?? candidateSnapshot(snapshot))
        cloudyMetadataCache.record(metadata, for: key, uptime: 0)
        return metadata
    }

    /// 11/15 節目: each living cat's coming birthday (its year known) and the
    /// day it came home, a year or more on, within the next year. The same
    /// dates and the same count as the cat's page (CatHomeFacts.make and
    /// CatHomeCareCore.heroDay). Keys as in the store's profiles.
    private func cloudyWindowMilestones(now: Date = .now) -> [String: [CloudyWindowMilestoneDay]] {
        let calendar = Calendar.nekoGregorian
        guard let today = CatCareDay(date: now, calendar: calendar) else { return [:] }
        let departed = Version1.isOn ? CatFarewell.departedIdentifiers() : []
        let records = CatCareStore.shared.state?.cats ?? []
        var result: [String: [CloudyWindowMilestoneDay]] = [:]
        for profile in catProfiles where !departed.contains(profile.id.uuidString) {
            let record = records.first { $0.profileID == profile.id }
            func lifeDay(_ kind: CatLifeReferenceKind) -> CatCareDay? {
                profile.lifeReference(for: kind)?.date.date().flatMap { CatCareDay(date: $0, calendar: calendar) }
            }
            let profileBirthday = lifeDay(.birthday)
            let birthday = profileBirthday ?? record?.birthday?.value
            let birthdayApproximate = profileBirthday != nil && profile.isLifeReferenceApproximate(for: .birthday)
            let adoption: CatCareDay? = if let shared = record?.adoptionDay { shared.value?.day } else { lifeDay(.adoptionDay) }
            var days = Set<CatCareDay>()
            for base in [birthday, adoption].compactMap({ $0 }) {
                for year in [today.year, today.year + 1] {
                    if let next = CatHomeCareCore.occurrence(of: base, in: year), next >= today { days.insert(next) }
                }
            }
            var marks: [CloudyWindowMilestoneDay] = []
            for day in days.sorted() {
                guard let start = CloudyWindowStore.calendar.date(
                    from: DateComponents(year: day.year, month: day.month, day: day.day)) else { continue }
                switch CatHomeCareCore.heroDay(birthday: birthday, birthdayYearKnown: !birthdayApproximate,
                                               adoption: adoption, today: day) {
                case let .birthday(years?)?:
                    marks.append(.init(day: start, kind: CloudyWindowMilestoneKind.birthday.rawValue, years: years))
                case let .adoption(years)?:
                    marks.append(.init(day: start, kind: CloudyWindowMilestoneKind.adoption.rawValue, years: years))
                default: break
                }
            }
            if !marks.isEmpty { result[profile.id.uuidString.lowercased()] = marks }
        }
        return result
    }

    /// 11/15: cats whose 旅立った日 is recorded, as the store's profile keys.
    private func cloudyWindowDepartedProfileIDs() -> Set<String> {
        guard Version1.isOn else { return [] }
        let departed = CatFarewell.departedIdentifiers()
        return Set(catProfiles.filter { departed.contains($0.id.uuidString) }.map { $0.id.uuidString.lowercased() })
    }

    /// 11/15: the coming week's date photos for the pool, never a photo of
    /// only cats that have died (it would never be chosen on a date day).
    private func cloudyWindowDatePhotoIDs<S: Sequence>(_ cats: S) -> Set<String> where S.Element == AssetRecord {
        let departed = cloudyWindowDepartedProfileIDs()
        let picks = CloudyWindowStore.datePhotoIDs(cats, id: { $0.localIdentifier }, takenAt: { $0.creationDate })
        guard !departed.isEmpty, !picks.isEmpty else { return picks }
        let metadata = cloudyWindowMetadata()
        return picks.filter { id in
            guard let profiles = metadata[id]?.profileIDs, !profiles.isEmpty else { return true }
            return !profiles.isSubset(of: departed)
        }
    }

    /// 11/15 節目: photos of the cats whose day comes within the week, so
    /// the bounded pool holds them: one with all of them first, then up to
    /// three of each (the app's heart and the Photos favorite first, then
    /// newest). Nothing to do on most days.
    private func cloudyWindowMilestonePhotoIDs(_ milestones: [String: [CloudyWindowMilestoneDay]],
                                               now: Date = .now) -> Set<String> {
        let end = now.addingTimeInterval(8 * 86_400)
        let cats = Set(milestones.filter { $0.value.contains { $0.day >= CloudyWindowStore.calendar.startOfDay(for: now)
            && $0.day <= end } }.keys)
        guard !cats.isEmpty else { return [] }
        let photos = cloudyWindowMetadata().filter { !$0.value.profileIDs.isDisjoint(with: cats) && $0.value.isProbableCat != true }
            .sorted { lhs, rhs in
                let a = (lhs.value.isLiked == true ? 2 : 0) + (lhs.value.isPhotosFavorite == true ? 1 : 0)
                let b = (rhs.value.isLiked == true ? 2 : 0) + (rhs.value.isPhotosFavorite == true ? 1 : 0)
                if a != b { return a > b }
                return (lhs.value.creationDate ?? .distantPast) > (rhs.value.creationDate ?? .distantPast)
            }
        var picked = Set<String>()
        if cats.count > 1, let together = photos.first(where: { cats.isSubset(of: $0.value.profileIDs) }) {
            picked.insert(together.key)
        }
        for cat in cats {
            picked.formUnion(photos.filter { $0.value.profileIDs.contains(cat) }.prefix(3).map { $0.key })
        }
        return picked
    }

    private func makeCloudyWindowMetadata(source: LibrarySnapshot) -> [String: CloudyWindowPhotoMetadata] {
        let records = source.assets
        let received = receivedPhotoIdentifiers
        // 11/13: the Widget extension only sees these profile IDs, so the app
        // writes the single-cat rule into them (the same derived set as the
        // cat's page). Nothing is added to the identity ledger.
        let singleCatID = catHouseholdIdentity?.singleCatProfileID
        let detected = Self.singleCatDetectedPhotoIdentifiers(
            catAssets: source.catAssets,
            received: received
        )
        let singleCatPhotos: Set<String> = singleCatID.flatMap { id in
            catHouseholdIdentity?.singleCatDerivedAssetIdentifiers(
                for: id,
                detectedCatAssetIdentifiers: detected
            )
        } ?? []
        // 11/22: with several cats, the only cat home the day it was taken.
        let homeCats: [String: UUID] = (catHouseholdIdentity?.profiles.count ?? 0) > 1
            ? catHouseholdIdentity?.homeDerivedProfileIDs(
                detectedCatPhotoDates: Self.detectedCatPhotoDates(catAssets: source.catAssets, detected: detected)
            ) ?? [:]
            : [:]
        var metadata: [String: CloudyWindowPhotoMetadata] = [:]
        metadata.reserveCapacity(records.count)
        let confirmation = catHouseholdIdentity.map(CatProfileConfirmationIndex.init)
        for record in records where !received.contains(record.localIdentifier) {
            var profiles = confirmation?.confirmedProfileIDs(for: record.localIdentifier) ?? []
            if let singleCatID, singleCatPhotos.contains(record.localIdentifier) {
                profiles.insert(singleCatID)
            }
            if let homeCat = homeCats[record.localIdentifier] {
                profiles.insert(homeCat)
            }
            metadata[record.localIdentifier] = .init(creationDate: record.creationDate,
                burstIdentifier: record.burstIdentifier,
                profileIDs: Set(profiles.map { $0.uuidString.lowercased() }),
                previouslyShown: record.shownCount > 0 || record.lastShownAt != nil,
                isProbableCat: !isConfidentCatForPicks(record),
                isLiked: record.liked, isPhotosFavorite: record.isFavorite)
        }
        return metadata
    }

    private func reconcilePersonalWidgetReadAuthority() async {
#if DEBUG
        if isUIFixture { return }
#endif
        guard catIdentityLoadState == .ready,
              !canReadPhotos || readablePhotoProjection.isResolved else { return }
        var reused = false
        // Nothing to redraw when the same authority was already published.
        defer { if !reused { reloadAllWidgetTimelines() } }
        do {
            let result = try synchronizePersonalWidgetAuthorityReportingReuse()
            reused = result.reused
            let revision = result.revision
            // Only derived personal Widget images are removed. A stale cleanup
            // cannot remove bytes published by a newer permission generation.
            try await widgetCacheBuilder.prunePersonalCache(expectedRevision: revision)
        } catch {
            Self.logError(error, category: "widget-cache", operation: "reconcile_read_authority")
            // Failed publication keeps the suspension. Failed cleanup leaves
            // revoked identifiers ineligible in the already committed authority.
            setError(error)
        }
    }

    private func suspendPersonalWidgetAuthority() -> Bool {
        do {
            forgetWidgetAuthoritySync()
            try PersonalRediscoveryStore.shared.suspend(now: .now)
            personalReplenishmentTask?.cancel()
            personalPreparationGeneration += 1
            return true
        } catch {
            setError(error)
            return false
        }
    }

    private func reloadAllWidgetTimelines() {
        LaunchWork.count("reloadAllTimelines")
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// What the personal Widget says when it has no photo (11/14, A1): only
    /// a cause known here. `hasCatPhotos` is passed where outputs are rebuilt;
    /// "no cat photos" is written only after a finished look.
    private func publishWidgetLibraryStatus(hasCatPhotos: Bool? = nil) {
        let defaults = UserDefaults(suiteName: SharedContainer.appGroupIdentifier)
        let value: WidgetLibraryStatus?
        switch authorizationStatus {
        case .authorized, .limited:
            if let hasCatPhotos {
                value = !hasCatPhotos && scanState.isComplete ? .noCatPhotos : nil
            } else {
                let current = WidgetLibraryStatus.read(from: defaults)
                value = current == .photoAccessNeeded ? nil : current
            }
        default:
            value = .photoAccessNeeded
        }
        if WidgetLibraryStatus.write(value, to: defaults) {
            WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
        }
    }

    private func setError(_ error: Error) {
        if Self.isProtectedDataReadFailure(error) { startupFailureMayBeLockedFiles = true }
        errorMessage = Self.userFacingMessage(for: error)
        Self.logError(error, category: "error", operation: "present_to_user")
    }

    /// NSFileReadNoPermissionError (257): a Data Protection file read while
    /// the iPhone was locked. Underlying errors are checked too.
    static func isProtectedDataReadFailure(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let value = current {
            if value.domain == NSCocoaErrorDomain, value.code == NSFileReadNoPermissionError { return true }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// One sentence for the alert. A cause is named only when the error type
    /// knows it; anything else gets the plain fallback (11/14, A3).
    static func userFacingMessage(for error: Error) -> String {
        if let value = error as? NekoWidgetError {
            switch value {
            case .appGroupUnavailable:
                return NSLocalizedString("データを保存できませんでした。アプリを開き直しても変わらないときは、設定の「お問い合わせ」からお知らせください。", comment: "")
            case .photoAccessDenied:
                return NSLocalizedString("写真へのアクセスが許可されていません。iPhoneの「設定」で、「ねこのまど」に写真へのアクセスを許可してください。", comment: "")
            case .albumCreationFailed:
                return NSLocalizedString("写真アルバムを更新できませんでした。もう一度お試しください。", comment: "")
            case .noCatPhotos:
                return NSLocalizedString("表示できる猫の写真がまだありません。", comment: "")
            case .exportFailed:
                return NSLocalizedString("データを書き出せませんでした。空き容量を確認して、もう一度お試しください。", comment: "")
            }
        }
        if let value = error as? CatCandidateCurationError {
            return value.errorDescription
                ?? NSLocalizedString("使う写真を読み込めませんでした。設定を開き直してください。", comment: "")
        }
        if let value = error as? CatProfilePhotoAlbumError {
            return value.errorDescription
                ?? NSLocalizedString("選んだアルバムを開けませんでした。もう一度お試しください。", comment: "")
        }
        if let value = error as? CatHouseholdIdentityStoreError {
            return value.errorDescription
                ?? NSLocalizedString("猫の名前と日付を保存できませんでした。もう一度お試しください。", comment: "")
        }
        if let value = error as? SharedLikeStoreError {
            switch value {
            case .appGroupUnavailable:
                return NSLocalizedString("「お気に入り」を保存できませんでした。アプリを開き直しても変わらないときは、設定の「お問い合わせ」からお知らせください。", comment: "")
            case .lockOpenFailed, .lockFailed:
                return NSLocalizedString("「お気に入り」を保存できませんでした。少し待って、もう一度お試しください。", comment: "")
            case .measurementNotInitialized:
                return NSLocalizedString("アプリを一度開き直してから、もう一度お試しください。", comment: "")
            }
        }
        if error is URLError {
            return NSLocalizedString("接続できません。電波のあるところで、もう一度お試しください。", comment: "")
        }
        return NSLocalizedString("うまくいきませんでした。もう一度お試しください。", comment: "")
    }

    private func logCandidateAuthorityUnavailable(operation: String) {
        SharedLog.app.warning(
            "cat-identity",
            "Candidate-authority operation skipped until identity state is ready",
            metadata: [
                "operation": operation,
                "state": catIdentityLoadState == .failed ? "failed" : "loading"
            ]
        )
    }

    private func candidateAuthorityIsReady(operation: String) -> Bool {
        guard catIdentityLoadState == .ready else {
            logCandidateAuthorityUnavailable(operation: operation)
            return false
        }
        return true
    }

    private static func logError(
        _ error: Error,
        category: String,
        operation: String
    ) {
        SharedLog.app.error(
            category,
            "Operation failed",
            metadata: SharedLog.errorMetadata(
                error,
                category: .appOperation,
                additional: ["operation": operation]
            )
        )
    }

    private static func scanLogMetadata(
        _ base: [String: String],
        state: ScanState
    ) -> [String: String] {
        var metadata = base
        metadata.merge(
            state.postureSummary?.logMetadata ?? [:],
            uniquingKeysWith: { current, _ in current }
        )
        metadata.merge(
            state.recoveryDiagnostics?.logMetadata ?? [:],
            uniquingKeysWith: { current, _ in current }
        )
        metadata["bboxAnalysisVersion"] = "\(CatAlbumTraits.currentAnalysisVersion)"
        metadata["scanPurpose"] = state.purpose?.rawValue ?? "none"
        metadata["scanDurationMs"] = state.scanDurationMilliseconds.map {
            String(format: "%.1f", $0)
        } ?? "unknown"
        metadata["widgetEligibleCats"] = "\(state.widgetEligibleAssets ?? 0)"
        return metadata
    }

    private static func authorizationName(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorized: return "authorized"
        case .limited: return "limited"
        @unknown default: return "unknown"
        }
    }

    private static func iso8601String(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

}
