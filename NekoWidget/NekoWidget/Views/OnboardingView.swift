import Photos
import SwiftUI

/// First-run permission and scan screens. Trying a photo changes only this
/// preview. Widget placement is optional and can be replayed later.
///
/// Navigation is intentionally driven through `page`: the owner can persist
/// every transition without this view knowing about UserDefaults. The action
/// closures are limited to work that has to leave the presentation layer.
struct OnboardingView: View {
    @Binding var page: OnboardingPresentationPage

    let authorizationStatus: PHAuthorizationStatus
    let isPhotoRequestReady: Bool
    /// The app's records could not be read, so the Photos request cannot
    /// start: page two offers 「もう一度」 instead of a spinner (11/10).
    var isStartupLoadFailed = false
    var retryStartupLoad: () -> Void = {}
    let scan: ScanPresentation
    let resultPhotos: [PhotoPresentation]
    let scanErrorMessage: String?
    let isLimitedAccess: Bool
    /// WidgetKit sees the Widget while the guide is open: the guide becomes
    /// the one 「置けました」 screen that ends the first run (11/10).
    var isWidgetPlaced = false

    let requestPhotoAccess: () -> Void
    let skipPhotoAccess: () -> Void
    let openPhotoSettings: () -> Void
    let chooseMorePhotos: () -> Void
    let rescan: () -> Void
    let finishWithoutWidgetPhoto: () -> Void
    let finish: () -> Void
    /// "あとで" on the optional Plus page. Defaults to `finish`.
    var skipPlusOffer: (() -> Void)? = nil
    /// Opens a found photo over the scan page; closing it returns there, and
    /// 「ウィジェットを置く」 is still below (11/12).
    let openPhoto: (PhotoPresentation) -> Void
    /// のわのまど over the scan page when no cat was found (11/12). nil when
    /// the build has no official window.
    var openNowaWindow: (() -> Void)? = nil
    /// 11/22 (A7): 「前のiPhoneから戻す」 under 「猫を探す」 opens 自動保存 over
    /// page one. nil when the build has no 自動保存.
    var openRestore: (() -> Void)? = nil
    var receivedPhotoIDs: Set<String> = []
    var makeAlbumOffer: (() -> MembershipOfferModel)? = nil
    /// 12/25: leaving the scan page with a found cat passes that offer once,
    /// if this says a free trial can be shown right now. The app asks the
    /// catalog it already loads. nil (a fixture that only walks past the scan
    /// page) keeps the direct path.
    var trialOfferIsReady: (() async -> Bool)? = nil
    /// The answer, asked once the scan page is up. A tap before it comes goes
    /// straight on, and the later first offer still applies.
    @State private var canOfferOnLeaving = false
    // It stays within scanResult and is never a persisted paywall.
    @State private var albumOffer: MembershipOfferModel?
    /// The photo that offer opened with. Held, so the search still running
    /// behind it cannot change the sample.
    @State private var albumOfferPhoto: PhotoPresentation?
    /// Where the person was heading when it opened: the 写真 tab, or the guide.
    @State private var albumOfferLeadsToApp = false
    /// Once per first run, also where nothing is persisted (a preview model).
    @State private var albumOfferWasShown = false
    /// 11/21: a message that is not about the search, closed by the person.
    @State private var dismissedOtherMessage: String?
    @State private var requestPending = false
    @State private var sampleID: String?

    private var selectedSample: PhotoPresentation? {
        resultPhotos.first { $0.localIdentifier == sampleID }
    }

    var body: some View {
        Group {
            switch page {
            case .purpose:
                OnboardingPurposePage(continueAction: {
                    requestPending = authorizationStatus == .notDetermined
                    page = .photoPermission
                }, skip: skipPhotoAccess, restoreAction: openRestore)

            case .photoPermission:
                photoPermissionPage

            case .scanResult:
                if let albumOffer {
                    albumOfferPage(albumOffer)
                } else {
                    scanPage
                }

            case .widgetGuide:
                if isWidgetPlaced {
                    OnboardingWidgetPlacedPage(photo: selectedSample, close: finish)
                } else {
                    WidgetPlacementGuideView(
                        onComplete: finish,
                        onSkip: finish
                    )
                }

            case .plusOffer:
                OnboardingPlusOfferPage(
                    finishAfterPurchase: finish,
                    skip: skipPlusOffer ?? finish
                )
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        // Once, when 「置けました」 takes the guide's place (never on a redraw).
        .sensoryFeedback(.success, trigger: page == .widgetGuide && isWidgetPlaced) { old, new in !old && new }
        .onChange(of: authorizationStatus, initial: true) { previous, status in
            // Respect a fresh refusal. Settings remains available in 写真,
            // without an immediate second request after the system sheet.
            if page == .photoPermission, previous == .notDetermined, status == .denied {
                skipPhotoAccess()
                return
            }
            routePastPermissionIfAuthorized(status)
        }
        .onChange(of: resultPhotos.map(\.localIdentifier)) { _, visible in
            if let sampleID, !visible.contains(sampleID) { self.sampleID = nil }
        }
        // Asked when the scan page is up with something to offer.
        .task(id: page == .scanResult && makeAlbumOffer != nil) {
            guard page == .scanResult, makeAlbumOffer != nil, !canOfferOnLeaving,
                  let trialOfferIsReady else { return }
            let ready = await trialOfferIsReady()
            if ready, !Task.isCancelled { canOfferOnLeaving = true }
        }
        .onChange(of: page, initial: true) { _, newPage in
            if newPage != .scanResult { albumOffer = nil }
            if newPage != .photoPermission { requestPending = false }
            guard newPage == .photoPermission else { return }
            routePastPermissionIfAuthorized(authorizationStatus)
        }
    }

    @ViewBuilder
    private var photoPermissionPage: some View {
        switch authorizationStatus {
        case .notDetermined:
            OnboardingPhotoPermissionPage(
                isRequestReady: isPhotoRequestReady,
                isLoadFailed: isStartupLoadFailed,
                requestPending: $requestPending,
                requestAccess: requestPhotoAccess,
                retryLoad: retryStartupLoad,
                skip: skipPhotoAccess
            )

        case .denied, .restricted:
            VStack(spacing: 0) {
                PhotoPermissionView(
                    status: authorizationStatus,
                    openSettings: openPhotoSettings
                )

                Button(OnboardingPresentationCopy.permissionSkipAction) {
                    skipPhotoAccess()
                }
                .font(.subheadline.weight(.semibold))
                .padding(.bottom, 24)
                .accessibilityIdentifier("onboarding-photo-permission-skip")
            }

        case .authorized, .limited:
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel("写真を探す準備をしています")

        @unknown default:
            PhotoPermissionView(
                status: .denied,
                openSettings: openPhotoSettings
            )
        }
    }

    /// A sample album opens only over the person's own dated photo, never a
    /// received copy.
    private func canOpenBook(_ photo: PhotoPresentation) -> Bool {
        (authorizationStatus == .authorized || authorizationStatus == .limited)
            && photo.creationDate != nil
            && !receivedPhotoIDs.contains(photo.localIdentifier)
    }

    private var bookPhoto: PhotoPresentation? {
        guard let photo = selectedSample, canOpenBook(photo) else { return nil }
        return photo
    }

    /// 12/25: someone who chose no photo gets the first found photo that can
    /// open a sample. Their own choice still comes first.
    private var firstDayBookPhoto: PhotoPresentation? {
        bookPhoto ?? resultPhotos.first { canOpenBook($0) }
    }

    /// The photo the offer opened with, while it can still open a sample.
    private var offeredBookPhoto: PhotoPresentation? {
        guard let photo = albumOfferPhoto, canOpenBook(photo) else { return nil }
        return photo
    }

    // The direct Widget path is always available, even without StoreKit.
    private var showAlbumOffer: (() -> Void)? {
        guard bookPhoto != nil, let makeAlbumOffer else { return nil }
        return {
            guard page == .scanResult, albumOffer == nil, let photo = bookPhoto else { return }
            albumOfferPhoto = photo
            albumOfferLeadsToApp = false
            albumOfferWasShown = true
            albumOffer = makeAlbumOffer()
        }
    }

    /// 12/25: leaving the scan page with a found cat passes the sample album
    /// and the trial once, whichever button was pressed (only 4 of 22 first
    /// days reached it behind a chosen photo). False when there is nothing to
    /// offer (Plus, already seen, no price or no free trial from StoreKit, no
    /// dated photo): the caller then goes straight on, as before.
    private func passesAlbumOffer(toApp: Bool) -> Bool {
        guard canOfferOnLeaving, page == .scanResult, albumOffer == nil, !albumOfferWasShown,
              scan.displayedCatCount > 0, let makeAlbumOffer,
              let photo = firstDayBookPhoto else { return false }
        albumOfferPhoto = photo
        albumOfferLeadsToApp = toApp
        albumOfferWasShown = true
        albumOffer = makeAlbumOffer()
        return true
    }

    private func albumOfferPage(_ model: MembershipOfferModel) -> some View {
        MembershipOfferSheet(model: model, context: .onboarding, onboardingPhoto: offeredBookPhoto) { result in
            guard page == .scanResult, albumOffer != nil else { return }
            albumOffer = nil
            if result == .completed {
                NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
            }
            // On to where the person was heading before the offer.
            if albumOfferLeadsToApp {
                finishWithoutWidgetPhoto()
            } else {
                page = .widgetGuide
            }
            NotificationCenter.default.post(name: .onboardingPlusSheetClosed, object: nil)
        }
        // If that photo can no longer open a sample there is no fallback to a different cat.
        .environment(\.plusOfferPhoto, nil)
        .onAppear {
            guard !model.isPreview else { return }
            FirstPlusOfferPolicy.promptedThisLaunch = true
            FirstPlusOfferPolicy.noteShown()
        }
    }

    /// A message while the search has stopped or failed is a loading
    /// failure; any other (a save, a network call) is said once in an alert.
    private var scanFailureMessage: String? {
        guard let scanErrorMessage,
              !scanErrorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let searchStopped = scan.hasFailed || scan.startupLoadFailed
            || (!scan.isScanning && !scan.hasPreliminaryResult)
        return searchStopped ? scanErrorMessage : nil
    }

    private var otherMessage: String? {
        guard let scanErrorMessage, scanFailureMessage == nil,
              !scanErrorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              scanErrorMessage != dismissedOtherMessage else { return nil }
        return scanErrorMessage
    }

    @ViewBuilder
    private var scanPage: some View {
        scanPageContent
            .alert(
                otherMessage ?? "",
                isPresented: Binding(
                    get: { otherMessage != nil },
                    set: { if !$0 { dismissedOtherMessage = scanErrorMessage } }
                )
            ) {
                Button("閉じる", role: .cancel) { dismissedOtherMessage = scanErrorMessage }
            }
    }

    @ViewBuilder
    private var scanPageContent: some View {
        if let scanErrorMessage = scanFailureMessage, !scan.hasPreliminaryResult {
            OnboardingScanErrorPage(
                message: scanErrorMessage,
                retry: rescan,
                continueToApp: finishWithoutWidgetPhoto
            )
        } else {
            // One page from the first found cat to the final count: the grid
            // fills while the scan runs. The zero and partial branches stay
            // tied to the same ScanPresentation the app uses.
            OnboardingScanPage(
                sampleID: $sampleID,
                scan: scan,
                previewPhotos: resultPhotos,
                isLimitedAccess: isLimitedAccess,
                scanErrorMessage: scanFailureMessage,
                chooseMorePhotos: chooseMorePhotos,
                rescan: rescan,
                openPreviewPhoto: openPhoto,
                openNowaWindow: openNowaWindow,
                showAlbumOffer: showAlbumOffer,
                // 12/25: both ways out pass the sample album and the trial once.
                placeWidget: {
                    if !passesAlbumOffer(toApp: false) { page = .widgetGuide }
                },
                // The secondary action goes to the 写真 tab, straight after it.
                continueToApp: {
                    if !passesAlbumOffer(toApp: true) { finishWithoutWidgetPhoto() }
                }
            )
        }
    }

    private func routePastPermissionIfAuthorized(_ status: PHAuthorizationStatus) {
        switch status {
        case .authorized, .limited:
            if page == .photoPermission {
                page = .scanResult
            }
        case .notDetermined, .denied, .restricted:
            if page == .scanResult {
                page = .photoPermission
            }
        @unknown default:
            break
        }
    }
}

private struct OnboardingScanErrorPage: View {
    let message: String
    let retry: () -> Void
    let continueToApp: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                Text("写真を探せませんでした")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.top, 64)
            .padding(.bottom, 30)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button("もう一度探す", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("onboarding-scan-retry")

                Button("このまま進む", action: continueToApp)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("onboarding-scan-skip")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .background(Color(.systemBackground))
        }
    }
}

/// The first run and the optional Widget walkthrough share the same actions.
private struct OnboardingPurposePage: View {
    let continueAction: () -> Void
    let skip: () -> Void
    var restoreAction: (() -> Void)? = nil
    var isReplay = false

    var body: some View {
        OnboardingIntroduction(isReplay: isReplay)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(action: continueAction) {
                        Text(isReplay ? NSLocalizedString("写真を選ぶ", comment: "") : OnboardingPresentationCopy.purposeAction)
                            .font(.headline).frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("onboarding-purpose-start")

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 24) { secondaryActions }
                        VStack(spacing: 0) { secondaryActions }
                    }
                    if SharingAPIConfiguration.current.isReviewVisible {
                        // 12/27: a copied invitation joins from here.
                        InvitationPasteRow()
                        Text(OnboardingPresentationCopy.purposeInvitationLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("onboarding-purpose-invitation-line")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color(.systemBackground))
            }
    }

    @ViewBuilder
    private var secondaryActions: some View {
        Button(isReplay ? NSLocalizedString("閉じる", comment: "") : NSLocalizedString("写真はあとで", comment: ""), action: skip)
            .buttonStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .accessibilityIdentifier("onboarding-purpose-skip")
        if let restoreAction {
            Button(OnboardingPresentationCopy.purposeRestoreAction, action: restoreAction)
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .accessibilityIdentifier("onboarding-purpose-restore")
        }
    }
}

/// The permission sheet retains the first-run preview. Only the walkthrough
/// opened from Settings starts with the Widget illustration.
private struct OnboardingIntroduction: View {
    var isReplay = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            fittedPage
            ScrollView {
                VStack(spacing: 22) {
                    example
                    purposeText
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var fittedPage: some View {
        VStack(spacing: 22) {
            GeometryReader { proxy in
                let width = isReplay
                    ? min(proxy.size.width, proxy.size.height * HomeWidgetSample.largeAspectRatio)
                    : proxy.size.width
                example
                    .frame(width: width, height: proxy.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 160)
            purposeText
        }
    }

    @ViewBuilder
    private var example: some View {
        if isReplay {
            HomeWidgetSample(localIdentifier: nil, showsLargeWidget: true, showsMascot: true)
                .accessibilityHidden(true)
        } else {
            // Bundled examples only. Never request, display, or count a Photos asset here.
            VStack(spacing: 8) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { row in
                                HStack(spacing: 4) {
                                    ForEach(0..<3, id: \.self) { column in
                                        Image(decorative: "onboarding-cat-\(row * 3 + column + 1)")
                                            .resizable()
                                    }
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .accessibilityHidden(true)
                Text("写真一覧の見本")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding-example-caption")
            }
            .frame(maxWidth: 320)
        }
    }

    private var purposeText: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isReplay ? OnboardingPresentationCopy.replayTitle : OnboardingPresentationCopy.purposeTitle)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(isReplay ? OnboardingPresentationCopy.purposeBody : OnboardingPresentationCopy.firstRunPrivacy)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Only a fresh tap on 「猫を探す」 can carry an outstanding request. Resuming
/// this page after a relaunch offers the choice without prompting again.
private struct OnboardingPhotoPermissionPage: View {
    let isRequestReady: Bool
    var isLoadFailed = false
    @Binding var requestPending: Bool
    let requestAccess: () -> Void
    var retryLoad: () -> Void = {}
    let skip: () -> Void

    var body: some View {
        OnboardingIntroduction()
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if isLoadFailed {
                    Text(OnboardingPresentationCopy.loadFailedTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("onboarding-load-failed")
                    Button(action: retryLoad) {
                        Text(OnboardingPresentationCopy.loadFailedAction)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("onboarding-load-retry")
                } else {
                    Button {
                        requestPending = false
                        requestAccess()
                    } label: {
                        HStack(spacing: 9) {
                            if !isRequestReady {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(OnboardingPresentationCopy.permissionAction)
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!isRequestReady)
                    .accessibilityIdentifier("onboarding-photo-permission-allow")
                    .accessibilityHint(
                        isRequestReady
                            ? NSLocalizedString("写真へのアクセス方法を選びます", comment: "")
                            : NSLocalizedString("アプリの準備が終わると操作できます", comment: "")
                    )
                }

                // 「あとで」 is quiet grey text on every first-run page (11/12).
                Button(OnboardingPresentationCopy.permissionSkipAction) {
                    requestPending = false
                    skip()
                }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("onboarding-photo-permission-skip")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(.systemBackground))
        }
        // A failed load cancels the tap. Unlocking or retrying later is
        // not a new decision to open the Photos permission sheet.
        .onChange(of: requestPending && (isRequestReady || isLoadFailed), initial: true) { _, ready in
            guard ready else { return }
            requestPending = false
            if !isLoadFailed { requestAccess() }
        }
    }
}

/// Page three: the cats appear as they are found. A grid of up to nine,
/// the count, a thin progress bar until the scan is final, and the one next
/// step. Zero photos keeps the recovery actions; a partial failure keeps the
/// photos found so far and says so.
private struct OnboardingScanPage: View {
    @Binding var sampleID: String?
    let scan: ScanPresentation
    let previewPhotos: [PhotoPresentation]
    let isLimitedAccess: Bool
    let scanErrorMessage: String?
    let chooseMorePhotos: () -> Void
    let rescan: () -> Void
    let openPreviewPhoto: (PhotoPresentation) -> Void
    var openNowaWindow: (() -> Void)? = nil
    let showAlbumOffer: (() -> Void)?
    let placeWidget: () -> Void
    let continueToApp: () -> Void
    var isReplay = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// From the first cat on, the title says it was found (11/12).
    private var title: String {
        if isReplay { return NSLocalizedString("写真を選ぶ", comment: "") }
        if isFinalZero { return OnboardingPresentationCopy.scanZeroTitle }
        // 11/21: never 「見つかりました」 over 0 cats (a final 0 while the
        // search is still finishing flashed it).
        return scan.displayedCatCount > 0
            ? OnboardingPresentationCopy.scanFoundTitle
            : OnboardingPresentationCopy.scanTitle
    }

    private var isFinalZero: Bool {
        scan.hasFinalResult && scan.displayedCatCount == 0 && !scan.isScanning
    }

    private var showsProgress: Bool {
        OnboardingPartialScanRecovery.showsProgress(
            hasFinalResult: scan.hasFinalResult,
            hasPreliminaryResult: scan.hasPreliminaryResult,
            error: scanErrorMessage)
    }

    private var selectedSample: PhotoPresentation? {
        guard scan.displayedCatCount > 0 else { return nil }
        return shownPhotos.first { $0.localIdentifier == sampleID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let picked = selectedSample {
                    HStack(spacing: 12) {
                        Button { sampleID = nil } label: {
                            Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("写真一覧に戻る")
                        .accessibilityIdentifier("initial-sample-back")
                        Text("ホーム画面の見本")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .accessibilityAddTraits(.isHeader)
                        Button { openPreviewPhoto(picked) } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("写真を大きく見る")
                        .accessibilityIdentifier("initial-sample-open")
                    }
                    .padding(.top, 8)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title)
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        if !isReplay, OnboardingPartialScanRecovery.showsCount(
                            hasPreliminaryResult: scan.hasPreliminaryResult,
                            displayedCount: scan.displayedCatCount), !isFinalZero {
                            countLabel
                        }
                    }
                    .padding(.top, 28)
                }

                if isFinalZero {
                    zeroResult
                } else {
                    // Only the chosen photos are searched: said here too, with
                    // the 写真 tab's own banner (11/10).
                    if isLimitedAccess {
                        LimitedAccessBanner(chooseMorePhotos: chooseMorePhotos)
                            .accessibilityIdentifier("onboarding-limited-access")
                    }
                    if let picked = selectedSample {
                        OnboardingWidgetSample(photos: shownPhotos, picked: picked, selectedID: $sampleID)
                    } else {
                        if scan.displayedCatCount > 0, !shownPhotos.isEmpty {
                            Text("1枚選んで、ホーム画面での見え方を試せます。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        photoGrid
                    }

                    if showsProgress {
                        ProgressView(value: scan.totalAssets > 0 ? scan.progress : nil)
                            .tint(.accentColor)
                        Text(OnboardingPresentationCopy.scanBodyLines.joined(separator: "\n"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    if let message = OnboardingPartialScanRecovery.message(
                        hasPreliminaryResult: scan.hasPreliminaryResult, error: scanErrorMessage) {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("途中までの写真を表示しています", systemImage: "exclamationmark.triangle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text(message).font(.footnote).foregroundStyle(.secondary)
                            Button("もう一度探す", systemImage: "arrow.clockwise", action: rescan)
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("onboarding-partial-scan-retry")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("onboarding-partial-scan-error")
                    } else if scan.hasDeferredAssets, scan.hasFinalResult {
                        Text(String(format: NSLocalizedString("読み込めなかった写真が%@枚あります。", comment: ""), "\(scan.deferredAssets.formatted())"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if scan.displayedCatCount > 0 {
                    if let showAlbumOffer, selectedSample != nil {
                        Button(action: showAlbumOffer) {
                            Text("アルバムの見本とPlusを見る")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("initial-sample-book")
                        widgetGuideButton.buttonStyle(.plain).foregroundStyle(.secondary)
                    } else {
                        widgetGuideButton.buttonStyle(.borderedProminent)
                        continueButton.buttonStyle(.plain).foregroundStyle(.secondary).font(.subheadline)
                    }
                } else if isFinalZero {
                    zeroBottomActions
                } else {
                    // 11/24: while searching, 「あとで」 stays quiet grey too;
                    // there is no blue button until a cat is found.
                    continueButton.buttonStyle(.plain).foregroundStyle(.secondary).font(.subheadline)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(.systemBackground))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: scan.displayedCatCount)
        // Once, when the title first says a cat was found.
        .sensoryFeedback(.success, trigger: title == OnboardingPresentationCopy.scanFoundTitle) { old, new in !old && new }
    }

    private var widgetGuideButton: some View {
        Button(action: placeWidget) {
            Text(OnboardingPresentationCopy.scanWidgetAction)
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("initial-scan-widget-guide")
    }

    private var continueButton: some View {
        labeledContinueButton(isReplay ? NSLocalizedString("閉じる", comment: "") :
            (scan.displayedCatCount > 0 ? NSLocalizedString("先に写真を見る", comment: "") : OnboardingPresentationCopy.scanContinueAction))
    }

    private func labeledContinueButton(_ title: String) -> some View {
        Button(action: continueToApp) {
            Text(title)
                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
        }
        .accessibilityIdentifier("initial-scan-continue")
    }

    /// 「32枚」, with 「まだ探しています」 under it until the scan is final.
    private var countLabel: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(NekoDisplayLocale.photoCount(scan.displayedCatCount.formatted()))
                .font(.title2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            if !scan.hasFinalResult {
                Text(OnboardingPresentationCopy.scanStillSearching)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// No cat found (11/12): one sentence for the state and its one next
    /// step. Limited access: choose more photos. Full access: cats taken
    /// later are found by themselves, so there is nothing to retry here.
    private var zeroResult: some View {
        VStack(alignment: .leading, spacing: 14) {
            nowaWindow
            Text(isLimitedAccess ? OnboardingPresentationCopy.scanZeroLimitedBody
                                 : OnboardingPresentationCopy.scanZeroBody)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("onboarding-scan-zero-body")
            // 11/20: zero found can mean many photos could not be read; say
            // so with the same line the result with cats shows.
            if scan.hasDeferredAssets {
                Text(String(format: NSLocalizedString("読み込めなかった写真が%@枚あります。", comment: ""), "\(scan.deferredAssets.formatted())"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // 11/24: no 「もう一度探す」 here; choosing photos searches again by itself.
            if isLimitedAccess {
                Button(OnboardingPresentationCopy.scanZeroLimitedAction,
                       systemImage: "photo.badge.plus", action: chooseMorePhotos)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// のわ in a warm window (11/12: two lines on a blank page read as a
    /// failure). The window keeps the black cat visible in dark mode too.
    private var nowaWindow: some View {
        NekoPalette.cream
            .frame(maxWidth: .infinity)
            .frame(height: 210)
            .overlay(alignment: .bottom) {
                Image("Nowa-sit-up")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: 170)
            }
            .clipShape(RoundedRectangle(cornerRadius: NekoRadius.hero, style: .continuous))
            .padding(.vertical, 6)
            .accessibilityHidden(true)
    }

    /// 12/28: no cat in the photos often means the cat lives somewhere else
    /// (the family home). The one way its photos get here is a まど the
    /// family delivers to. It ends the first run in the まど tab, at its way
    /// in, as the invitation after a placed Widget does. nil where windows
    /// are not available, for a person already in one, and on a replay.
    private var askFamily: (() -> Void)? {
        guard !isReplay, GroupWindowClientProvider.ui != nil, GroupWindowListNavigation.shared.lastListed.isEmpty else { return nil }
        return {
            GroupWindowOpenInbox.shared.openList()
            continueToApp()
        }
    }

    /// Full access: 「はじめる」 is the main button. Limited: choosing photos
    /// above is, so the way on stays quiet. のわのまど, when the build has
    /// it, gives the Widget a cat to show meanwhile.
    @ViewBuilder
    private var zeroBottomActions: some View {
        if !isLimitedAccess {
            labeledContinueButton(OnboardingPresentationCopy.scanZeroStartAction)
                .buttonStyle(.borderedProminent)
        }
        if let askFamily {
            VStack(spacing: 2) {
                Text(OnboardingPresentationCopy.scanZeroFamilyLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(action: askFamily) {
                    Text(OnboardingPresentationCopy.scanZeroFamilyAction)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("initial-scan-zero-family")
            }
            .multilineTextAlignment(.center)
        }
        if let openNowaWindow {
            Button(action: openNowaWindow) {
                Text(OnboardingPresentationCopy.scanZeroNowaAction)
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            // Still a button on black in dark mode (11/12).
            .buttonStyle(GuideSecondaryButtonStyle())
            .accessibilityIdentifier("initial-scan-zero-nowa")
        }
        if isLimitedAccess {
            continueButton.buttonStyle(.plain).foregroundStyle(.secondary).font(.subheadline)
        }
    }

    private var shownPhotos: [PhotoPresentation] { Array(previewPhotos.prefix(9)) }

    /// 11/12: the found cats fill the page. While the scan runs, three
    /// columns with empty windows for the cats to come; once it is final,
    /// a few photos are large (one alone, two or four in pairs, three as
    /// one large and two under it) and five or more keep three columns.
    @ViewBuilder
    private var photoGrid: some View {
        let photos = shownPhotos
        Group {
            if showsProgress || photos.count >= 5 {
                LazyVGrid(columns: Self.columns(3), spacing: 4) {
                    ForEach(photos) { photo in photoTile(photo, columns: 3) }
                    // Empty windows for the cats still to come.
                    if showsProgress {
                        ForEach(0 ..< max(0, 9 - photos.count), id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.secondarySystemBackground))
                                .aspectRatio(1, contentMode: .fit)
                                .accessibilityHidden(true)
                        }
                    }
                }
            } else if photos.count == 3 {
                VStack(spacing: 4) {
                    photoTile(photos[0], columns: 1)
                    LazyVGrid(columns: Self.columns(2), spacing: 4) {
                        ForEach(Array(photos.dropFirst())) { photo in photoTile(photo, columns: 2) }
                    }
                }
            } else {
                let count = photos.count == 1 ? 1 : 2
                LazyVGrid(columns: Self.columns(count), spacing: 4) {
                    ForEach(photos) { photo in photoTile(photo, columns: count) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("見つかった猫写真の一部")
    }

    private static func columns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 4), count: count)
    }

    private func photoTile(_ photo: PhotoPresentation, columns: Int) -> some View {
        let side: CGFloat = columns == 1 ? 1_080 : (columns == 2 ? 600 : 360)
        return Button { sampleID = photo.localIdentifier } label: {
            PhotoAssetImageView(
                localIdentifier: photo.localIdentifier,
                catBoundingBox: photo.catBoundingBox,
                targetPixelSize: CGSize(width: side, height: side),
                networkAccessAllowed: false
            )
            .aspectRatio(1, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: columns == 3 ? 10 : 14, style: .continuous))
        }
        .buttonStyle(.plain)
        // Keep the image's loaded/loading/failed label: a fixed button
        // label hides its failure state.
        .accessibilityHint("ホーム画面の見本に表示します")
        .accessibilityIdentifier("initial-scan-photo-\(photo.localIdentifier)")
        .transition(reduceMotion ? AnyTransition.opacity : .opacity.combined(with: .scale(scale: 0.9)))
    }
}

/// The phone and its decorative home-screen labels are local artwork. The
/// selected asset stays in PhotoKit. No widget choice, share or upload here.
struct HomeWidgetSample: View {
    let localIdentifier: String?
    var catBoundingBox: CGRect? = nil
    var family = false
    var showsLargeWidget = false
    var showsMascot = false

    @State private var loadedID: String?

    // Both plates share the same 1254-wide design grid and widget origin.
    // Keep the photo's aspect ratio identical to that of the widget renderer.
    private var size: WidgetImageVariant { showsLargeWidget ? .large : .medium }
    private static func height(for size: WidgetImageVariant) -> CGFloat {
        819 * CGFloat(size.pixelHeight) / CGFloat(size.pixelWidth)
    }
    static var largeAspectRatio: CGFloat { 1152 / (620 + height(for: .large)) }
    private var photoHeight: CGFloat { Self.height(for: size) }
    private var plateHeight: CGFloat { showsLargeWidget ? 1672 : 1254 }
    private var sampleHeight: CGFloat { 280 + photoHeight + 340 }

    var body: some View {
        Color.clear
            .aspectRatio(1152 / sampleHeight, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let unit = proxy.size.width / 1152
                    ZStack {
                        Image(showsLargeWidget ? "onboarding-home-large" : "onboarding-home-device").resizable()
                        if NekoDisplayLocale.usesEnglish {
                            englishInterface(unit)
                        } else {
                            Image(showsLargeWidget ? "onboarding-home-large-interface" : "onboarding-home-interface").resizable()
                        }
                    }
                    .frame(width: 1254 * unit, height: plateHeight * unit)
                    .position(x: 576 * unit, y: plateHeight * unit / 2)
                    .accessibilityHidden(true)

                    sample(unit)
                        .frame(width: 819 * unit, height: photoHeight * unit)
                        .clipShape(RoundedRectangle(cornerRadius: 62 * unit, style: .continuous))
                        .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                        .position(x: 576 * unit, y: (280 + photoHeight / 2) * unit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .frame(maxWidth: showsLargeWidget ? 272 : 430)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(family ? NSLocalizedString("家族のホーム画面の表示例", comment: "") : NSLocalizedString("ホーム画面の大きなウィジェットの表示例", comment: ""))
            .accessibilityIdentifier("home-widget-sample")
    }

    @ViewBuilder
    private func sample(_ unit: CGFloat) -> some View {
        if let localIdentifier {
            PhotoAssetImageView(localIdentifier: localIdentifier, catBoundingBox: catBoundingBox,
                                targetPixelSize: CGSize(width: CGFloat(size.pixelWidth), height: CGFloat(size.pixelHeight)),
                                targetAspectRatio: CGFloat(size.pixelWidth) / CGFloat(size.pixelHeight),
                                networkAccessAllowed: false,
                                onLoadResult: { loadedID = $0 ? localIdentifier : nil })
                .id(localIdentifier)
                .overlay(alignment: .bottom) {
                    if loadedID == localIdentifier {
                        sampleFooter(unit).accessibilityHidden(true)
                    }
                }
        } else if showsMascot {
            NekoPalette.cream.overlay(alignment: .bottom) {
                Image("Nowa-sit-up")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: photoHeight * unit * 0.8)
            }
        } else {
            Color.white.opacity(0.88)
                .overlay {
                    VStack(spacing: 8) {
                        Image(systemName: "photo").font(.system(size: 64 * unit))
                        Text("選んだ写真がここに映ります").font(.system(size: 36 * unit, weight: .medium))
                    }
                    .foregroundStyle(Color(red: 0.22, green: 0.33, blue: 0.47))
                }
        }
    }

    // The Japanese plate includes lettering. Keep only its status bar and
    // three text-free icons. Both layouts use the same 1254-point design grid.
    private func englishInterface(_ unit: CGFloat) -> some View {
        let iconY: CGFloat = showsLargeWidget ? 1307 : 839
        let names = ["Calendar", "Clock", "Mail", "Camera"]
        return ZStack {
            Image(showsLargeWidget ? "onboarding-home-large-interface" : "onboarding-home-interface")
                .resizable()
                .mask {
                    ZStack {
                        Rectangle().frame(height: 220 * unit)
                            .position(x: 627 * unit, y: 110 * unit)
                        Rectangle().frame(width: 630 * unit, height: 162 * unit)
                            .position(x: 738 * unit, y: iconY * unit)
                    }
                }
            Text("ねこのまど")
                .position(x: 627 * unit, y: (iconY - 139) * unit)
            RoundedRectangle(cornerRadius: 34 * unit, style: .continuous)
                .fill(.white)
                .frame(width: 150 * unit, height: 150 * unit)
                .overlay {
                    VStack(spacing: 0) {
                        Text(verbatim: "SUN").font(.system(size: 25 * unit, weight: .semibold)).foregroundStyle(.red)
                        Text(verbatim: "13").font(.system(size: 83 * unit, weight: .light)).foregroundStyle(.black)
                    }
                }
                .position(x: 294 * unit, y: iconY * unit)
            ForEach(names.indices, id: \.self) { index in
                Text(verbatim: names[index])
                    .position(x: CGFloat(294 + 222 * index) * unit, y: (iconY + 103) * unit)
            }
        }
        .font(.system(size: 30 * unit, weight: .medium))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.4), radius: 5 * unit, y: 3 * unit)
        .lineLimit(1)
    }

    // Decorative marks mirror the revealed widget. Only the real widget acts.
    private func sampleFooter(_ unit: CGFloat) -> some View {
        HStack {
            if family {
                mark("heart", unit)
                Spacer()
                VStack(spacing: 2) {
                    Text("あなたから").font(.system(size: 31 * unit, weight: .semibold))
                    Text("家族のまど").font(.system(size: 24 * unit))
                }
            }
            Spacer()
            mark("bookmark", unit)
        }
        .foregroundStyle(.white)
        .padding(30 * unit)
        .background {
            if family {
                LinearGradient(colors: [.clear, .black.opacity(0.64)], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func mark(_ symbol: String, _ unit: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 35 * unit, weight: .medium))
            .frame(width: 72 * unit, height: 72 * unit)
            .background(.black.opacity(0.5), in: Circle())
    }
}

/// Keep only the choice's ID. Replacing the scan results or narrowing permission
/// must not keep showing an old photo, or silently substitute another cat.
private struct OnboardingWidgetSample: View {
    let photos: [PhotoPresentation]
    let picked: PhotoPresentation
    @Binding var selectedID: String?

    var body: some View {
        VStack(spacing: 14) {
            HomeWidgetSample(localIdentifier: picked.localIdentifier, catBoundingBox: picked.catBoundingBox,
                             showsLargeWidget: true)
                .containerRelativeFrame(.horizontal) { width, _ in min(272, width * 0.62) }
            if photos.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(photos.enumerated()), id: \.element.localIdentifier) { index, photo in
                                sampleButton(photo, index: index)
                                    .id(photo.localIdentifier)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onChange(of: picked.localIdentifier, initial: true) { _, value in
                        proxy.scrollTo(value, anchor: .center)
                    }
                }
            }
            Text("写真は毎日、自動で選ばれます。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("initial-widget-sample")
    }

    private func sampleButton(_ photo: PhotoPresentation, index: Int) -> some View {
        let selected = picked.localIdentifier == photo.localIdentifier
        return Button { selectedID = photo.localIdentifier } label: {
            PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                                targetPixelSize: CGSize(width: 240, height: 240), networkAccessAllowed: false)
                .frame(width: 62, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor).padding(4)
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: NSLocalizedString("写真%@", comment: ""), String(index + 1)))
        .accessibilityHint("ホーム画面の見本に表示します")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("initial-widget-sample-photo")
    }
}

/// The first run's end once WidgetKit sees the Widget (11/10): one state, one
/// sentence, one button into the 写真 tab. Plus is not offered here; the
/// person has not met their cat on the Home Screen yet.
private struct OnboardingWidgetPlacedPage: View {
    /// Reprise only an explicitly chosen, still-available sample. A direct
    /// trip to the guide or an unavailable choice gets the checkmark.
    let photo: PhotoPresentation?
    let close: () -> Void
    /// 12/26: the cat is on the Home Screen: the one place the first run
    /// says a family's Home Screen can show it too. It ends the first run
    /// in the まど tab, at its way in. nil where windows are not available,
    /// and for a person already in a window (they came by an invitation).
    private var invite: (() -> Void)? {
        guard GroupWindowClientProvider.ui != nil, GroupWindowListNavigation.shared.lastListed.isEmpty else { return nil }
        return {
            GroupWindowOpenInbox.shared.openList()
            close()
        }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var photoLoaded = false
    @State private var photoFailed = false
    @State private var cleared = false

    /// About a Small Widget's size, with the Widget's corner (NekoRadius.hero).
    private static let photoSide: CGFloat = 148

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            if let photo, !photoFailed {
                CloudyFrostPhoto(isCloudy: !cleared && !reduceMotion, reduceMotion: reduceMotion) {
                    PhotoAssetImageView(
                        localIdentifier: photo.localIdentifier,
                        catBoundingBox: photo.catBoundingBox,
                        targetPixelSize: CGSize(width: 480, height: 480),
                        networkAccessAllowed: false,
                        onLoadResult: { loaded in
                            if loaded { photoLoaded = true } else { photoFailed = true }
                        }
                    )
                }
                .frame(width: Self.photoSide, height: Self.photoSide)
                .clipShape(RoundedRectangle(cornerRadius: NekoRadius.hero, style: .continuous))
                .accessibilityHidden(true)
                // Once, a moment after the photo is there (never on a redraw).
                .task(id: photoLoaded) {
                    guard photoLoaded, !cleared, !reduceMotion else { return }
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    cleared = true
                }
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56, weight: .regular))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Text(OnboardingPresentationCopy.widgetPlacedTitle)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(OnboardingPresentationCopy.widgetPlacedBody)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 28)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button(action: close) {
                    Text(OnboardingPresentationCopy.widgetPlacedAction)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("onboarding-widget-placed-close")
                if let invite {
                    // 12/26: second to 「写真を見る」, never in its way.
                    VStack(spacing: 2) {
                        Text("この1枚を、家族のホーム画面に。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button(action: invite) {
                            Text("まどを作って招待する")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .accessibilityIdentifier("onboarding-widget-placed-invite")
                    }
                    .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(.systemBackground))
        }
        .accessibilityIdentifier("onboarding-widget-placed")
    }
}

/// The optional Plus page (ADR-027 1章), now reached only by resuming a first
/// run saved on it before 11/10. It comes after Photos access, the scan, and
/// the Widget guide, so it never stands between a person and their photos. The page is the one Plus screen itself, price
/// and trial from StoreKit (11/7: a page with the same heading and values
/// opened a second, identical screen); "あとで" is one tap.
private struct OnboardingPlusOfferPage: View {
    let finishAfterPurchase: () -> Void
    let skip: () -> Void

    var body: some View {
        MembershipOfferSheet(model: .live(), context: .onboarding, showsClose: false) { result in
            NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
            // A purchase (or a restore that found Plus) enters the app; nothing
            // else leaves this page, so "あとで" stays the person's choice.
            if result == .completed { finishAfterPurchase() }
            // The Plus screen is done: an invitation held behind it is offered.
            NotificationCenter.default.post(name: .onboardingPlusSheetClosed, object: nil)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button("あとで", action: skip)
                    .font(.headline)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("onboarding-plus-offer-skip")
                Text("Plusにしなくても、このまま無料で使えます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .background(Color(.systemBackground))
        }
        .accessibilityIdentifier("onboarding-plus-offer")
    }
}


private struct OnboardingReplayPhotosKey: EnvironmentKey {
    static let defaultValue: [PhotoPresentation] = []
}

extension EnvironmentValues {
    var onboardingReplayPhotos: [PhotoPresentation] {
        get { self[OnboardingReplayPhotosKey.self] }
        set { self[OnboardingReplayPhotosKey.self] = newValue }
    }
}

/// A local route through the same pages. No AppState, persisted first-run
/// flags, permission prompts, purchase handlers, or first-day milestones.
struct OnboardingGuideReplay: View {
    private enum Stage { case intro, photos, book, guide }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.onboardingReplayPhotos) private var photos
    @State private var stage = Stage.intro
    @State private var sampleID: String?
    @State private var enlarged = false
    @State private var quote: MembershipOfferPresentation?

    private var selected: PhotoPresentation? {
        photos.first { $0.localIdentifier == sampleID }
    }

    private var openBook: (() -> Void)? {
        guard selected?.creationDate != nil else { return nil }
        return { stage = .book }
    }

    var body: some View {
        Group {
            switch stage {
            case .intro:
                OnboardingPurposePage(continueAction: { stage = .photos },
                                      skip: { dismiss() }, isReplay: true)
            case .photos, .book:
                if photos.isEmpty {
                    ContentUnavailableView {
                        Label("見本に使える写真がありません", systemImage: "photo")
                    } description: {
                        Text("「写真」に猫の写真が表示されると、ここで試せます。")
                    } actions: {
                        Button("ウィジェットの置き方を見る") { stage = .guide }
                            .buttonStyle(.borderedProminent)
                        Button("閉じる") { dismiss() }.frame(minHeight: 44)
                    }
                } else if stage == .book, let selected, selected.creationDate != nil {
                    NavigationStack {
                        MembershipOfferView(
                            context: .onboarding, offer: quote, isWorking: false,
                            canPurchase: false, canRestore: false, message: nil,
                            onPurchase: {}, onRestore: {}, onClose: { stage = .guide },
                            onboardingPhoto: selected, isGuideReplay: true
                        )
                    }
                    .task {
                        quote = await MembershipOfferModel.guideQuote()
                    }
                } else {
                    OnboardingScanPage(
                        sampleID: $sampleID,
                        scan: ScanPresentation(scannedAssets: photos.count, totalAssets: photos.count,
                                               finalCatAssets: photos.count),
                        previewPhotos: photos, isLimitedAccess: false, scanErrorMessage: nil,
                        chooseMorePhotos: {}, rescan: {},
                        openPreviewPhoto: { _ in enlarged = true },
                        showAlbumOffer: openBook, placeWidget: { stage = .guide },
                        continueToApp: { dismiss() }, isReplay: true
                    )
                }
            case .guide:
                WidgetPlacementGuideView(onComplete: { dismiss() }, onSkip: { dismiss() },
                                         countsOpening: false)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .sheet(isPresented: $enlarged) {
            NavigationStack {
                if let selected {
                    PhotoAssetImageView(localIdentifier: selected.localIdentifier,
                                        showsFullImage: true, allowsZoom: true,
                                        networkAccessAllowed: false)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                SheetCloseButton(action: { enlarged = false })
                            }
                        }
                }
            }
        }
        .onChange(of: photos) { _, _ in
            guard selected == nil else { return }
            enlarged = false
            sampleID = nil
            if stage == .book { stage = .photos }
        }
    }
}
