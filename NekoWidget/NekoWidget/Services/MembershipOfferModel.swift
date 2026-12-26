import Combine
import Foundation
import StoreKit
import SwiftUI

/// Where the one Plus screen was opened from (ADR-027 5章). The sheet cannot
/// be created without one, so a new entry point is a deliberate code change
/// here and in `ci/run-cheap-safety-checks.sh`, never an accidental reuse.
/// Photo access, invitations, receiving, hearts, and favorites have no case.
///
/// Connected now: onboarding, Settings, a monthly summary or
/// seasonal movie, preservation, and the current group-window
/// creation/continuation screens. The personal Widget's daily photo is free
/// (11/11), so the Widget is not a Plus entry; neither is a new memo (free,
/// 11/13).
enum PlusOfferContext: Equatable, Sendable {
    /// The first Plus offer (11/10): once, on a later opening after the
    /// Widget was placed (FirstPlusOfferPolicy), or a resumed first-run page.
    case onboarding
    /// A monthly summary (1...12) or a seasonal movie (`nil`).
    case monthlySummary(month: Int?)
    case createWindow
    /// The person who made a window opened it after it stopped.
    case continueWindow
    /// 「家族の手帳を作る」 without Plus: the one who makes the family pays (11/7).
    case createFamily
    /// The family notebook stopped because the payer left (1029e). Whoever
    /// starts Plus first becomes the payer and sharing comes back.
    case continueFamily
    case preservation
    case settings

    /// The label of the control that opens the sheet at this place. Where the
    /// sheet opened by itself, this button is what stays after closing it, so
    /// it says Plus (11/12, review 6).
    var entryTitle: String {
        switch self {
        case .onboarding: NSLocalizedString("Plusについて見る", comment: "")
        case let .monthlySummary(month?) where (1...12).contains(month): String(format: NSLocalizedString("Plusで%@月の作品を見る", comment: ""), NekoDisplayLocale.monthName(month))
        // 11/22: 1.0 has no seasonal movie; nil is then the year's work only.
        case .monthlySummary: SeasonalMovieRelease.isAvailable ? NSLocalizedString("Plusで作品とムービーを見る", comment: "") : NSLocalizedString("Plusで作品を見る", comment: "")
        case .createWindow: NSLocalizedString("まどを作る", comment: "")
        case .continueWindow: NSLocalizedString("このまどを続ける", comment: "")
        case .createFamily: NSLocalizedString("家族の手帳を作る", comment: "")
        case .continueFamily: NSLocalizedString("家族の手帳を再開する", comment: "")
        // 11/24: 「保存を始める」 is 自動保存's own button; Plus is named Plus.
        case .preservation: NSLocalizedString("Plusを始める", comment: "")
        case .settings: NSLocalizedString("Plusについて", comment: "")
        }
    }

    static let windowHeading = NekoDisplayLocale.usesEnglish
        ? ["Send photos ", "to your ", "family’s ", "Home ", "Screen"]
        : ["まどを作ると、", "家族の", "ホーム画面に", "写真を", "届けられます。"]
    static let windowSubtitle = NekoDisplayLocale.usesEnglish
        ? ["Only the creator ", "needs Plus."]
        : ["Plusがいるのは", "作る人だけです。"]

    /// One line above the heading: what the person gets here, not a rule
    /// (11/12, review 5). The free days are the button's own words, so no
    /// line repeats them. Saving names records only, never photos (review 9).
    var reason: String? {
        switch self {
        // 11/11: the daily Widget photo is free, so the first offer has no
        // reason line; the cat photo header alone opens it.
        case .onboarding: nil
        case .settings: nil
        case let .monthlySummary(month?) where (1...12).contains(month): String(format: NSLocalizedString("%@月の作品ができています。Plusで開けます。", comment: ""), NekoDisplayLocale.monthName(month))
        case .monthlySummary: SeasonalMovieRelease.isAvailable
            ? NSLocalizedString("季節のムービーができています。Plusで見られます。", comment: "") : NSLocalizedString("作品ができています。Plusで開けます。", comment: "")
        case .createWindow: Self.windowHeading.joined() + (NekoDisplayLocale.usesEnglish ? ". " : "") + Self.windowSubtitle.joined()
        case .continueWindow: NSLocalizedString("このまどは、作った人のPlusで続きます。", comment: "")
        case .createFamily: NSLocalizedString("お世話の記録を、家族で一緒に書けます。Plusがいるのは作る人だけです。", comment: "")
        case .continueFamily: NSLocalizedString("家族の手帳は、家族の誰か1人のPlusで続きます。", comment: "")
        // 11/24: the list's own row already says it (「…新しいiPhoneに戻せる」).
        case .preservation: nil
        }
    }

    /// Nothing waits behind the screen (Settings, the first offer that opened
    /// by itself): a purchase ends on 「Plusが始まりました。」 and one next step.
    /// Everywhere else the place's own action goes on at once (11/12).
    func hasPendingAction(showsClose: Bool) -> Bool {
        switch self {
        case .settings: false
        // The first run's last page (no ×) goes on into the app by itself.
        case .onboarding: !showsClose
        default: true
        }
    }

    /// Stable suffix for accessibility identifiers and UI fixtures.
    var identifier: String {
        switch self {
        case .onboarding: "onboarding"
        case .monthlySummary: "monthly-summary"
        case .createWindow: "create-window"
        case .continueWindow: "continue-window"
        case .createFamily: "create-family"
        case .continueFamily: "continue-family"
        case .preservation: "preservation"
        case .settings: "settings"
        }
    }
}

/// The cat photo at the top of the Plus screen: the place that opens the
/// sheet names one of the person's own cat photos. Nothing is loaded until
/// the screen shows; without one, the screen keeps its cat symbol.
struct PlusOfferPhoto: Equatable, Sendable {
    let localIdentifier: String
    let catBoundingBox: CGRect?
}

private struct PlusOfferPhotoKey: EnvironmentKey {
    static var defaultValue: PlusOfferPhoto? { nil }
}

extension EnvironmentValues {
    var plusOfferPhoto: PlusOfferPhoto? {
        get { self[PlusOfferPhotoKey.self] }
        set { self[PlusOfferPhotoKey.self] = newValue }
    }
    var plusStartedNextStep: PlusStartedNextStepSource? {
        get { self[PlusStartedNextStepKey.self] }
        set { self[PlusStartedNextStepKey.self] = newValue }
    }
}

/// After Plus starts with nothing waiting behind the screen (11/12): the one
/// most useful next step, 「10月の作品を開く」 or 「まどを作る」.
struct PlusStartedNextStep {
    let title: String
    /// Runs after the Plus screen has closed.
    let open: @MainActor () -> Void
}

/// Asked only when a purchase ends, so the newest work is read then, not
/// on every redraw of the screen that provides it.
struct PlusStartedNextStepSource {
    let resolve: @MainActor () -> PlusStartedNextStep?
}

private struct PlusStartedNextStepKey: EnvironmentKey {
    static var defaultValue: PlusStartedNextStepSource? { nil }
}

/// The live sheet is offered only when the product and billing client are
/// both configured. Otherwise every entry stays hidden, as Settings did before.
enum PlusOfferAvailability {
    static var isLocalFirstRunTest: Bool {
#if DEBUG
        CommandLine.arguments.contains("--us-first-run-preview")
#else
        false
#endif
    }

    static var isConfigured: Bool {
        PlusPurchaseConfiguration.current.isConfigured
            && BillingClientConfiguration.current.isConfigured
    }
}

/// Every price and trial string comes from StoreKit (`displayPrice`,
/// `introductoryOffer`). The trial end uses that period in the app calendar.
struct MembershipOfferPresentation: Equatable {
    /// "月額¥980" — the billed amount, always shown.
    let priceText: String
    let renewalText: String
    /// "7日間無料" only when StoreKit reports introductory-offer eligibility.
    let trialText: String?
    let purchaseTitle: String
    /// "その後 月額¥980（自動更新）" under the trial button; `nil` without a trial.
    let afterTrialText: String?
    let isPreview: Bool
    /// StoreKit's trial length, weeks said in days (NSLocalizedString("7日間", comment: "")); `nil` without a trial.
    var trialPeriod: String? = nil

    /// The button without a trial: the price is said once, under it (11/10).
    static let startTitle = NSLocalizedString("Plusを始める", comment: "")

    /// The headline under the button: what is billed and that it renews, as
    /// prominent as the trial (guideline 3.1.2).
    var billingLine: String { afterTrialText ?? String(format: NSLocalizedString("%@（自動更新）", comment: ""), priceText) }

    /// One formatting path for the live offer and its previews.
    /// `displayPrice` and `trialPeriod` are StoreKit's values as given.
    static func monthly(displayPrice: String, trialPeriod: String?, isPreview: Bool, trialEnd: Date? = nil) -> Self {
        let price = String(format: NSLocalizedString("月額%@", comment: ""), displayPrice)
        guard let trialPeriod else {
            return Self(priceText: price, renewalText: NSLocalizedString("1か月ごとに自動で更新されます。次の更新日の24時間前までに解約すれば、次の料金はかかりません。", comment: ""),
                        trialText: nil, purchaseTitle: startTitle,
                        afterTrialText: nil, isPreview: isPreview)
        }
        let renewalText = trialEnd.map { end in
            let date = NekoDisplayLocale.usesEnglish
                ? end.formatted(Date.FormatStyle(locale: NekoDisplayLocale.dateLocale, calendar: .nekoGregorian).month(.abbreviated).day())
                : PlusRenewalPresentation.monthDay(end, calendar: .nekoGregorian)
            if !NekoDisplayLocale.usesEnglish { return "\(date)まで無料。以降は1か月ごとに自動更新されます。無料期間が終わる24時間前までに解約すれば、料金はかかりません。" }
            let format = NSLocalizedString("%@まで無料。そのあと 月額%@で、1か月ごとに自動で更新されます。次の更新日の24時間前までに解約すれば、次の料金はかかりません。", comment: "")
            return String(format: format, date, displayPrice)
        } ?? NSLocalizedString("無料期間が終わると、1か月ごとに自動で更新されます。無料期間が終わる24時間前までに解約すれば、料金はかかりません。", comment: "")
        return Self(priceText: price, renewalText: renewalText,
                    trialText: String(format: NSLocalizedString("%@無料", comment: ""), trialPeriod),
                    purchaseTitle: String(format: NSLocalizedString("%@無料で試す", comment: ""), trialPeriod),
                    afterTrialText: String(format: NSLocalizedString("その後 %@（自動更新）", comment: ""), price), isPreview: isPreview,
                    trialPeriod: trialPeriod)
    }
}

enum MembershipRestoreFailure: Equatable {
    case appleConfirmation, purchaseEvidence, localRegistration, connection, server, unknown

    static func recovering(_ error: Error) -> Self {
        guard let error = error as? BillingClientError else { return .unknown }
        switch error {
        case .billingAccountRecoveryUnavailable, .billingAccountRecoveryEvidenceChanged, .identityMismatch:
            return .purchaseEvidence
        case .protectedDataUnavailable, .keychainUnavailable, .localStateUnavailable,
             .malformedCredential, .billingCredentialMissing, .installationChanged, .credentialChanged:
            return .localRegistration
        case .transportUnavailable: return .connection
        case .requestRejected: return .server
        default: return .unknown
        }
    }

    /// 11/20: the Apple purchase on this iPhone cannot be matched to its
    /// Plus account (several or no account tokens, a family-shared or
    /// device-bound mismatch, a kept attempt for another account). Every
    /// later 「購入を復元」 gives the same answer, so waiting cannot fix it:
    /// the sheet offers お問い合わせ instead of another wait.
    var waitingCannotFix: Bool { self == .purchaseEvidence }

    var message: String {
        if waitingCannotFix {
            return NSLocalizedString("このiPhoneのPlusの購入情報を確認できません。購入し直さずに、お問い合わせください。", comment: "")
        }
        let reason: String
        switch self {
        case .connection: reason = NSLocalizedString("通信できませんでした。", comment: "")
        case .appleConfirmation, .purchaseEvidence, .localRegistration, .server, .unknown:
            reason = NSLocalizedString("購入を確かめられませんでした。", comment: "")
        }
        return reason + NSLocalizedString("もう一度購入せず、時間をおいて「購入を復元」をお試しください。", comment: "")
    }
}

enum MembershipOfferActionResult: Equatable {
    case completed, cancelled, waiting, denied, nothingToRestore, unavailable, failed, offerChanged
    case restoreFailed(MembershipRestoreFailure)

    var usageOutcome: UsagePurchaseOutcome {
        switch self {
        case .completed: .completed
        case .cancelled: .cancelled
        case .waiting: .pending
        case .denied, .nothingToRestore, .unavailable, .failed, .offerChanged, .restoreFailed: .failed
        }
    }
}

/// Ephemeral presentation state only. It never grants an entitlement, writes
/// a memo, sends a photo, or changes the caller's navigation or draft.
@MainActor
final class MembershipOfferModel: ObservableObject {
    @Published private(set) var offer: MembershipOfferPresentation?
    @Published private(set) var isWorking = true
    @Published private(set) var message: String?
    @Published private(set) var isWaiting = false
    @Published private(set) var isMember = false
    @Published private(set) var verificationRequired = false
    @Published private(set) var purchaseTitle: String?
    /// 「11月9日まで使えます」 when a member's Plus will not renew (11/9); nil while it renews.
    @Published private(set) var memberEndLine: String?
    /// 11/20: the last restore failed in a way waiting cannot fix; the sheet
    /// shows the お問い合わせ link under the message. Goes with the message.
    @Published private(set) var offersContact = false
    private var purchases: PlusPurchaseStore?
    private var observation: AnyCancellable?
    private var expiryTask: Task<Void, Never>?
    /// The result of the person's last purchase or restore tap (not found,
    /// unavailable, failed, a changed offer). Kept on screen until the next
    /// tap or a confirmed membership, as the restore failure (#786, 11/5).
    private var actionResult: String? {
        didSet { if offersContact { offersContact = false } }
    }
#if DEBUG || INTERNAL_PRESENTATION
    private var fixtureStatus: MembershipOfferFixtureStatus?
    private var fixtureExpiresAt: Date?
    private var fixtureAllowsPurchase = true
#endif
    private var observedCatalogRevision: UInt64?
    private var offerLoadGeneration: UInt64 = 0
    /// The price on screen. `offer` (what a tap may buy) is cleared during each
    /// reload; this keeps the last price instead, so a store refresh does not
    /// blink the price, the button and the unavailable line (11/10).
    @Published private(set) var displayedOffer: MembershipOfferPresentation?
    /// A settled load found no product at all; only then 「料金を確認できません…」.
    private var offerLoadFinishedWithoutOffer = false
    /// One offer read per catalog revision, shared by whoever asks (coalesced).
    private var offerReloadTask: Task<Void, Never>?

    var canRefresh: Bool { !isWorking && !isMember && (verificationRequired || isWaiting) }
    let isPreview: Bool
    private let presentsOffer: Bool
    private var hasLoaded = false
    private let loadAction: () async -> MembershipOfferPresentation?
    private let prepareOfferAction: () async -> Void
    private let purchaseAction: (MembershipOfferPresentation) async -> MembershipOfferActionResult
    private let restoreAction: () async -> MembershipOfferActionResult

    var canPurchase: Bool {
        offer != nil && !isWorking && !isWaiting && !isMember
            && !verificationRequired && (purchases?.canStartNewPurchase ?? permitsPreviewPurchase)
            && !(purchases?.isPurchasing ?? false) && !(purchases?.isRestoring ?? false)
    }
    private var permitsPreviewPurchase: Bool {
#if DEBUG || INTERNAL_PRESENTATION
        fixtureAllowsPurchase
#else
        false
#endif
    }

    var canRestore: Bool { !isWorking && !(purchases?.isPurchasing ?? false) && !(purchases?.isRestoring ?? false) }

    /// 11/24: a new purchase cannot start because the purchase state is
    /// unknown, or Apple already holds a subscription the server did not
    /// confirm. The main button is 「購入を復元」 (never a greyed trial or a
    /// state name): it restores instead of buying again.
    var restoresInsteadOfPurchase: Bool {
        guard !isMember, !isWaiting else { return false }
        if verificationRequired { return true }
        guard displayedOffer != nil else { return false }
        if let purchases {
            return !purchases.canStartNewPurchase && !purchases.isPurchasing && !purchases.isRestoring
                && purchases.entitlementState != .checking && !purchases.hasBillingIssue
        }
#if DEBUG || INTERNAL_PRESENTATION
        return fixtureStatus == .storeTransaction
#else
        return false
#endif
    }
    static let inactivePurchaseLine = NSLocalizedString("有効な購入が見つかりません。", comment: "")
    static let restoreTitle = NSLocalizedString("購入を復元", comment: "")
    /// 11/24: the one line while the main button restores.
    static let restoreLine = NSLocalizedString("購入を確かめられません。買い直す必要はありません。", comment: "")

    /// 11/15 (TestFlight 378): the line on screen tells the person to press
    /// 「購入を復元」, so the screen's one 「購入を復元」 stands right under it
    /// instead of among the links below the fold.
    /// 11/26 (98c): Apple holds the purchase; the button cannot buy again
    /// meanwhile, so one sentence says it all.
    static let applePendingLine = NSLocalizedString("Appleの手続きを待っています。終わると自動で使えます。", comment: "")

    var asksForRestore: Bool {
        let action = NekoDisplayLocale.usesEnglish ? Self.restoreTitle : NSLocalizedString("「購入を復元」", comment: "")
        return !isMember && (message?.contains(action) ?? false)
    }

    private init(
        isPreview: Bool,
        presentsOffer: Bool = true,
        load: @escaping () async -> MembershipOfferPresentation?,
        prepareOffer: @escaping () async -> Void = {},
        purchase: @escaping (MembershipOfferPresentation) async -> MembershipOfferActionResult,
        restore: @escaping () async -> MembershipOfferActionResult
    ) {
        self.isPreview = isPreview
        self.presentsOffer = presentsOffer
        loadAction = load
        prepareOfferAction = prepareOffer
        purchaseAction = purchase
        restoreAction = restore
    }

    deinit { expiryTask?.cancel() }

    func load() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard !hasLoaded else { return }
            hasLoaded = true
            // Restoring an existing purchase does not need a product quote. The
            // dedicated restore sheet has no price field or purchase action.
            guard presentsOffer else {
                updateMembershipState()
                isWorking = false
                return
            }
            isWorking = true
            await prepareOfferAction()
            await reloadOfferForCurrentCatalog()
            isWorking = false
            updateMembershipState()
            applyOfferUnavailableMessage()
        }
    }

    func purchase() async -> MembershipOfferActionResult {
        // 1115s: the person's own action, outside the automatic budget.
        return await SharingPersonAction.run {
            guard canPurchase, let presentedOffer = offer else { return .unavailable }
            actionResult = nil
            isWorking = true
            defer { isWorking = false }
            let result = await purchaseAction(presentedOffer)
            await reloadOfferPresentation()
    #if DEBUG || INTERNAL_PRESENTATION
            if result == .completed, fixtureStatus != nil { fixtureStatus = .active }
    #endif
            apply(result, restoring: false)
            updateMembershipState()
            if result == .offerChanged { apply(result, restoring: false) }
            return result
        }
    }

    /// The one 「購入を復元」 (11/5): the purchase re-check first, then the
    /// App Store restore. A member the re-check confirms needs no Apple sign-in.
    func restore() async -> MembershipOfferActionResult {
        // 1115s: the person's own action, outside the automatic budget.
        return await SharingPersonAction.run {
            guard canRestore else { return .unavailable }
            actionResult = nil
            isWorking = true
            defer { isWorking = false }
            if await recheckConfirmsMembership() {
                apply(.completed, restoring: true)
                updateMembershipState()
                if !isPreview { UsageCounter.shared.count(.plusRestored) }  // Usage (11/7)
                return .completed
            }
            let result = await restoreAction()
    #if DEBUG || INTERNAL_PRESENTATION
            if result == .completed, fixtureStatus != nil { fixtureStatus = .active }
    #endif
            apply(result, restoring: true)
            updateMembershipState()
            if result == .completed, !isPreview { UsageCounter.shared.count(.plusRestored) }  // Usage (11/7)
            return result
        }
    }

    /// The re-check half of 「購入を復元」: the shared purchase authority only,
    /// never a purchase or AppStore.sync. A preview moves its fixture as the
    /// server would.
    private func recheckConfirmsMembership() async -> Bool {
        if let purchases {
            await purchases.refreshAfterForegroundEntry()
            return purchases.entitlementState.permitsPersonalPlus
        }
#if DEBUG || INTERNAL_PRESENTATION
        if let fixtureStatus {
            switch fixtureStatus {
            case .unknown, .authorityPending:
                self.fixtureStatus = .active
                return true
            case .expired: self.fixtureStatus = .fresh
            case .fresh, .active, .applePending, .storeTransaction: break
            }
        }
#endif
        return false
    }

    /// 「購入を復元」 from a screen without the Plus sheet (saving): the same
    /// re-check and restore. Returns the result line to keep on that screen,
    /// or nil when Plus was found or there is nothing to tell.
    static func restoreForAnotherScreen() async -> String? {
        let model = live(presentsOffer: false)
        await model.load()
        switch await model.restore() {
        case .completed, .cancelled, .unavailable: return nil
        default: return model.message
        }
    }

    private func apply(_ result: MembershipOfferActionResult, restoring: Bool) {
        switch result {
        case .completed, .cancelled:
            actionResult = nil
            message = nil
            if result == .completed { isWaiting = false }
        case .denied:
            actionResult = nil
            isWaiting = false
        case .waiting:
            isWaiting = true
            // 11/26: one sentence; 「購入を復元」 stays among the links (one place).
            message = Self.applePendingLine
        case .nothingToRestore:
            actionResult = NSLocalizedString("Plusの購入が見つかりませんでした。購入したときと同じApple Accountでサインインしているか確かめてください。", comment: "")
        case .unavailable:
            actionResult = NSLocalizedString("いまは購入できません。写真やメモはそのままです。", comment: "")
        case .failed:
            actionResult = restoring
                ? NSLocalizedString("購入を確認できませんでした。写真やメモはそのままです。", comment: "")
                : NSLocalizedString("購入できたか確認できませんでした。「購入を復元」で確かめられます。", comment: "")
        case .offerChanged:
            actionResult = NSLocalizedString("料金か無料期間が変わりました。表示を確かめてから、もう一度お申し込みください。", comment: "")
        case let .restoreFailed(reason):
            actionResult = reason.message
            offersContact = reason.waitingCannotFix
        }
        if let actionResult { message = actionResult }
    }

    /// Use the already loaded catalog only. A walkthrough never starts
    /// a billing session, refreshes a receipt or presents a live offer.
    static func guideQuote() async -> MembershipOfferPresentation? {
        guard PlusOfferAvailability.isConfigured else { return nil }
        let store = PlusPurchaseStore.productionShared
        guard store.canStartNewPurchase else { return nil }
        let quote = await MembershipStoreKitClient(purchases: store).currentQuote()
        return store.canStartNewPurchase ? quote : nil
    }

    /// 12/25: whether the first day's sample album can offer a free trial
    /// right now. It joins the app's ordinary startup and reads the loaded
    /// catalog only: it never restores, refreshes a receipt or begins a
    /// purchase. The sheet and the purchase still check a fresh quote.
    static func firstDayTrialIsReady() async -> Bool {
        guard Version1.isOn, PlusOfferAvailability.isConfigured, !Task.isCancelled else { return false }
        await PlusPurchaseStore.productionShared.start()
        guard !Task.isCancelled, let quote = await guideQuote() else { return false }
        return quote.trialPeriod != nil && !quote.isPreview
    }

    static func live(presentsOffer: Bool = true) -> MembershipOfferModel {
        let store = PlusPurchaseStore.productionShared
        let client = MembershipStoreKitClient(purchases: store)
        let model = MembershipOfferModel(
            isPreview: false,
            presentsOffer: presentsOffer,
            load: { await client.load() },
            prepareOffer: { await store.refreshProductsForOffer() },
            purchase: { await client.purchase(presentedOffer: $0) },
            restore: { await client.restore() }
        )
        model.purchases = store
        model.observation = store.objectWillChange.sink { [weak model] _ in
            // @Published sends before its new value is installed.
            Task { @MainActor in
                guard let model else { return }
                model.updateMembershipState()
                // Only after the screen's own load began, once per settled
                // catalog: a refresh publishes many times (11/10).
                if model.presentsOffer && model.hasLoaded {
                    await model.reloadOfferForCurrentCatalog()
                }
            }
        }
        model.updateMembershipState()
        return model
    }

    /// Reject an earlier eligibility/price lookup completing after a newer one.
    /// Invalidating the offer also prevents taps from using its old price.
    private func reloadOfferPresentation() async {
        offerLoadGeneration &+= 1
        let generation = offerLoadGeneration
        let revision = purchases?.productCatalogRevision
        offer = nil
        let updated = await loadAction()
        guard generation == offerLoadGeneration else { return }
        offer = updated
        // Settled: the catalog this read used is still the current one. A read
        // overtaken by a newer catalog is followed by that catalog's own read.
        let settled = purchases.map {
            $0.productAvailability != .loading && $0.productCatalogRevision == revision
        } ?? true
        displayedOffer = PlusOfferReloadPolicy.displayed(previous: displayedOffer, loaded: updated, settled: settled)
        if updated != nil || settled { offerLoadFinishedWithoutOffer = updated == nil }
        applyOfferUnavailableMessage()
    }

    /// The screen's load and every store publication share this: one read per
    /// settled catalog revision, joined while it runs, never in a loop (11/10).
    private func reloadOfferForCurrentCatalog() async {
        guard let store = purchases else {
            await reloadOfferPresentation()
            return
        }
        let revision = store.productCatalogRevision
        if observedCatalogRevision == revision, let offerReloadTask {
            await offerReloadTask.value
            return
        }
        guard PlusOfferReloadPolicy.shouldReload(observedRevision: observedCatalogRevision,
                                                 currentRevision: revision,
                                                 catalogLoading: store.productAvailability == .loading)
        else { return }
        observedCatalogRevision = revision
        let task = Task { await self.reloadOfferPresentation() }
        offerReloadTask = task
        await task.value
        if offerReloadTask == task { offerReloadTask = nil }
    }

    /// 「料金を確認できません…」 only when a finished load found no product and
    /// no price is on screen; it goes away as soon as a price loads.
    private func applyOfferUnavailableMessage() {
        let shows = PlusOfferReloadPolicy.showsUnavailable(loadFinishedWithoutOffer: offerLoadFinishedWithoutOffer,
                                                           showsPrice: displayedOffer != nil, isMember: isMember)
        if shows, actionResult == nil, purchaseTitle == nil, message == nil {
            message = PlusOfferReloadPolicy.unavailableMessage
        } else if !shows, message == PlusOfferReloadPolicy.unavailableMessage {
            message = nil
        }
    }

    /// No price could be read (11/12, review 8): 「もう一度読み込む」 reads the
    /// products and the offer again. It never purchases or restores.
    var canReloadOffer: Bool {
        presentsOffer && hasLoaded && !isWorking && !isMember && !isWaiting
            && displayedOffer == nil && offerLoadFinishedWithoutOffer
    }

    func reloadOffer() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard canReloadOffer else { return }
            actionResult = nil
            isWorking = true
            await prepareOfferAction()
            await reloadOfferForCurrentCatalog()
            isWorking = false
            updateMembershipState()
            applyOfferUnavailableMessage()
        }
    }

    func refresh() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard canRefresh else { return }
            actionResult = nil
            isWorking = true
            if let purchases {
                await purchases.refreshAfterForegroundEntry()
            } else {
    #if DEBUG || INTERNAL_PRESENTATION
                if let fixtureStatus {
                    switch fixtureStatus {
                    case .unknown, .authorityPending: self.fixtureStatus = .active
                    case .expired: self.fixtureStatus = .fresh
                    case .fresh, .active, .applePending, .storeTransaction: break
                    }
                }
    #endif
            }
            updateMembershipState()
            isWorking = false
        }
    }

    /// Closing Apple's management sheet is not evidence of cancellation or expiry.
    /// Reconcile the shared authority even for a currently active member, without
    /// purchasing, invoking AppStore.sync, or changing preview entitlements.
    func refreshAfterSubscriptionManagement() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard !isPreview, !isWorking, let purchases else { return }
            isWorking = true
            await purchases.refreshAfterForegroundEntry()
            updateMembershipState()
            isWorking = false
        }
    }

    private func updateMembershipState() {
        // A repeated authority publication must not erase the explicit purchase
        // or restore result. A confirmed membership or a new user action clears it.
        defer {
            if isMember { actionResult = nil }
            else if let actionResult { message = actionResult }
        }
        expiryTask?.cancel()
        if let purchases {
            isMember = purchases.entitlementState.permitsPersonalPlus
            isWaiting = purchases.pendingProductID != nil || purchases.awaitingServerConfirmation
            // 11/16: only when no answer could be had. An ended Plus is not
            // 「確認できません」: it is offered again like a first purchase.
            verificationRequired = !isMember && !isWaiting && purchases.entitlementState.cannotBeConfirmed
            if isMember, let expiry = purchases.entitlementState.lastServerConfirmed?.expirationDate {
                expiryTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    self?.updateMembershipState()
                }
            }
        } else {
#if DEBUG || INTERNAL_PRESENTATION
            if let fixtureStatus {
                if fixtureStatus == .active, let fixtureExpiresAt {
                    if fixtureExpiresAt <= .now {
                        self.fixtureStatus = .expired
                        updateMembershipState()
                        return
                    }
                    expiryTask = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(max(0, fixtureExpiresAt.timeIntervalSinceNow))) }
                        catch { return }
                        guard !Task.isCancelled else { return }
                        self?.updateMembershipState()
                    }
                }
                isMember = fixtureStatus == .active
                isWaiting = fixtureStatus == .applePending || fixtureStatus == .authorityPending
                // 11/16: an ended Plus can be started again; only an unknown
                // state asks for 「購入を復元」.
                verificationRequired = fixtureStatus == .unknown
                fixtureAllowsPurchase = fixtureStatus == .fresh || fixtureStatus == .expired
            } else { return }
#else
            return
#endif
        }
        let renewal = purchases?.renewal
        let endLine = isMember ? PlusRenewalPresentation.offerEndLine(willAutoRenew: renewal?.willAutoRenew,
            expiration: renewal?.expirationDate, now: .now, calendar: .nekoGregorian) : nil
        if memberEndLine != endLine { memberEndLine = endLine }
        if isMember {
            purchaseTitle = PlusRenewalPresentation.renewingOfferTitle
            message = nil
        } else if isWaiting {
            purchaseTitle = NSLocalizedString("購入の確認待ちです", comment: "")
            var applePending = purchases?.pendingProductID != nil
#if DEBUG || INTERNAL_PRESENTATION
            applePending = applePending || fixtureStatus == .applePending
#endif
            message = applePending
                ? Self.applePendingLine
                : NSLocalizedString("購入の確認を待っています。もう一度購入せずに、「購入を復元」を押してください。", comment: "")
        } else if purchases?.hasBillingIssue == true {
            purchaseTitle = NSLocalizedString("お支払い方法の確認が必要です", comment: "")
            message = NSLocalizedString("Appleでお支払いを確認できていません。「サブスクリプションを管理」からお支払い方法を確認してください。\nApp Store で手続きが終わると、自動で使えるようになります。", comment: "")
        } else if verificationRequired || restoresInsteadOfPurchase {
            // 11/24: the one button is 「購入を復元」 (never a greyed trial or a
            // state name); the line says what to do, once.
            purchaseTitle = Self.restoreTitle
            message = purchases?.entitlementState == .inactive ? Self.inactivePurchaseLine : Self.restoreLine
        } else {
            purchaseTitle = nil
            message = nil
            applyOfferUnavailableMessage()
        }
    }

#if DEBUG || INTERNAL_PRESENTATION
    /// After the re-check, the restore answers as Apple would: a pending
    /// purchase is still waiting, and an ended Plus finds nothing.
    static func preview(state: MembershipOfferFixtureStatus, expiresAfter: TimeInterval? = nil) -> MembershipOfferModel {
        let restoreResult: MembershipOfferActionResult
        if state == .applePending { restoreResult = .waiting }
        else if state == .expired || state == .storeTransaction || expiresAfter != nil { restoreResult = .nothingToRestore }
        else { restoreResult = .completed }
        // 11/24: StoreKit can still call the account eligible for the trial
        // while its old transaction blocks a new purchase (the owner's iPhone).
        let model = preview(restoreResult: restoreResult, eligibleForIntroOffer: state == .storeTransaction)
        model.fixtureStatus = state
        if state == .active, let expiresAfter {
            model.fixtureExpiresAt = .now.addingTimeInterval(expiresAfter)
        }
        model.updateMembershipState()
        return model
    }

    /// The preview has no StoreKit/session/Keychain dependency. Its results
    /// only dismiss the preview and can never change purchase authority.
    /// The sample price and trial stand in for StoreKit's `displayPrice` and
    /// introductory offer, formatted by the same function as the live offer.
    static func preview(
        purchaseResult: MembershipOfferActionResult = .completed,
        restoreResult: MembershipOfferActionResult = .completed,
        eligibleForIntroOffer: Bool = true
    ) -> MembershipOfferModel {
        MembershipOfferModel(
            isPreview: true,
            load: {
                MembershipOfferPresentation.monthly(
                    displayPrice: ProcessInfo.processInfo.environment["NEKO_REVIEW_DISPLAY_PRICE"] ?? "¥980",
                    trialPeriod: eligibleForIntroOffer ? NSLocalizedString("7日間", comment: "") : nil,
                    isPreview: true, trialEnd: eligibleForIntroOffer && NekoDisplayLocale.usesEnglish
                        ? Calendar.nekoGregorian.date(byAdding: .day, value: 7, to: .now) : nil
                )
            },
            purchase: { _ in purchaseResult },
            restore: { restoreResult }
        )
    }

#endif
#if DEBUG
    /// The first restore fails and the next finds Plus. Apple's purchase is
    /// still pending, so the re-check cannot confirm Plus before the restore.
    static func restoreFailsOncePreview(presentsOffer: Bool) -> MembershipOfferModel {
        var attempts = 0
        let model = MembershipOfferModel(isPreview: true, presentsOffer: presentsOffer,
            load: {
                presentsOffer
                    ? MembershipOfferPresentation.monthly(displayPrice: "¥980", trialPeriod: nil, isPreview: true)
                    : nil
            },
            purchase: { _ in .unavailable },
            restore: {
                attempts += 1
                return attempts == 1 ? .restoreFailed(.appleConfirmation) : .completed
            })
        model.fixtureStatus = .applePending
        model.updateMembershipState()
        return model
    }

    /// The first price read finds no product (as in airplane mode or App
    /// Review's sandbox); 「もう一度読み込む」 then finds it (11/12, review 8).
    static func offerLoadFailsOncePreview() -> MembershipOfferModel {
        var reads = 0
        return MembershipOfferModel(isPreview: true,
            load: {
                reads += 1
                return reads == 1 ? nil
                    : MembershipOfferPresentation.monthly(displayPrice: "¥980", trialPeriod: NSLocalizedString("7日間", comment: ""), isPreview: true)
            },
            purchase: { _ in .completed },
            restore: { .nothingToRestore })
    }

    /// Deterministic rendering regression for a quote changing between display
    /// and an explicit tap. No StoreKit, identity, or network is involved.
    static func catalogRefreshPreview() -> MembershipOfferModel {
        var hasRefreshed = false
        return MembershipOfferModel(
            isPreview: true,
            load: {
                MembershipOfferPresentation.monthly(
                    displayPrice: hasRefreshed ? "¥980" : "$5.99",
                    trialPeriod: hasRefreshed ? NSLocalizedString("1週間", comment: "") : nil,
                    isPreview: true
                )
            },
            purchase: { _ in
                if !hasRefreshed { hasRefreshed = true; return .offerChanged }
                return .completed
            },
            restore: { .nothingToRestore }
        )
    }

    static func verifyOutOfOrderOfferLoads() async -> Bool {
        var pending: [CheckedContinuation<MembershipOfferPresentation?, Never>] = []
        let model = MembershipOfferModel(isPreview: true,
            load: { await withCheckedContinuation { pending.append($0) } },
            purchase: { _ in .unavailable }, restore: { .unavailable })
        let old = Task { await model.reloadOfferPresentation() }
        while pending.count < 1 { await Task.yield() }
        let current = Task { await model.reloadOfferPresentation() }
        while pending.count < 2 { await Task.yield() }
        let latest = MembershipOfferPresentation.monthly(displayPrice: "¥980", trialPeriod: NSLocalizedString("1週間", comment: ""), isPreview: true)
        pending[1].resume(returning: latest)
        await current.value
        pending[0].resume(returning: MembershipOfferPresentation.monthly(
            displayPrice: "$5.99", trialPeriod: nil, isPreview: true))
        await old.value
        guard model.offer == latest else { return false }
        let failed = Task { await model.reloadOfferPresentation() }
        while pending.count < 3 { await Task.yield() }
        guard model.offer == nil, !model.canPurchase else {
            pending[2].resume(returning: nil)
            await failed.value
            return false
        }
        pending[2].resume(returning: nil)
        await failed.value
        return model.offer == nil && !model.canPurchase
    }
#endif
}

#if DEBUG || INTERNAL_PRESENTATION
enum MembershipOfferFixtureStatus: String {
    case fresh, active, applePending, authorityPending, unknown, expired
    /// 11/24: Apple still holds a subscription transaction the server did
    /// not confirm as Plus (a new purchase cannot start; restore can).
    case storeTransaction
}

#endif
@MainActor
private final class MembershipStoreKitClient {
    private let configuration = PlusPurchaseConfiguration.current
    private let purchases: PlusPurchaseStore

    init(purchases: PlusPurchaseStore) { self.purchases = purchases }
    private let session = PlusBillingSession.configured(purchaseConfiguration: .current)

    func load() async -> MembershipOfferPresentation? {
        guard configuration.isConfigured, session != nil,
              AppPublicLinksConfiguration.current.privacyURL != nil else { return nil }
        await purchases.start()
        return await currentQuote()
    }

    func currentQuote() async -> MembershipOfferPresentation? {
        guard configuration.isConfigured, session != nil,
              AppPublicLinksConfiguration.current.privacyURL != nil else { return nil }
        let revision = purchases.productCatalogRevision
        guard purchases.productAvailability == .available else { return nil }
        guard let product = purchases.products.first(where: {
            $0.id == configuration.monthlyProductID
        }), let subscription = product.subscription,
           subscription.subscriptionPeriod.unit == .month,
           subscription.subscriptionPeriod.value == 1 else { return nil }

        // Eligibility (one introductory offer per Apple ID) and the trial
        // length both come from StoreKit. No local day count exists.
        var trialPeriod: String?
        var trialEnd: Date?
        if await subscription.isEligibleForIntroOffer,
           let introductory = subscription.introductoryOffer,
           introductory.paymentMode == .freeTrial,
           let period = Self.periodText(introductory.period, count: introductory.periodCount) {
            let component: Calendar.Component
            switch introductory.period.unit {
            case .day: component = .day
            case .week: component = .weekOfYear
            case .month: component = .month
            case .year: component = .year
            @unknown default: return nil
            }
            guard let end = PlusRenewalPresentation.trialEnd(from: .now, component: component,
                value: introductory.period.value, count: introductory.periodCount, calendar: .nekoGregorian) else { return nil }
            trialPeriod = period
            trialEnd = end
        }
        guard purchases.productCatalogRevision == revision,
              purchases.productAvailability == .available else { return nil }
        return MembershipOfferPresentation.monthly(
            displayPrice: product.displayPrice, trialPeriod: trialPeriod, isPreview: false, trialEnd: trialEnd)
    }

    func purchase(presentedOffer: MembershipOfferPresentation) async -> MembershipOfferActionResult {
        guard configuration.isConfigured, let session else { return .unavailable }
        // Re-evaluate eligibility immediately before the explicit purchase;
        // an old offer must not turn a later unknown state into a new purchase.
        await purchases.refreshAfterForegroundEntry()
        if purchases.entitlementState.grantsPlus { return .completed }
        guard purchases.canStartNewPurchase, purchases.pendingProductID == nil,
              !purchases.awaitingServerConfirmation else { return .unavailable }
        guard let currentOffer = await load() else { return .unavailable }
        guard currentOffer == presentedOffer else { return .offerChanged }
        let catalogRevision = purchases.productCatalogRevision
        do {
            let account = try await session.prepareAccountForExplicitPurchase()
            switch await purchases.purchase(.monthly, billingAccountID: account,
                                            expectedCatalogRevision: catalogRevision) {
            case .purchased: return .completed
            case .denied: return .denied
            case .cancelled: return .cancelled
            case .pending, .awaitingServerConfirmation: return .waiting
            case .unavailable: return .unavailable
            case .verificationFailed, .failed: return .failed
            }
        } catch BillingClientError.billingAccountRecoveryRequired {
            purchases.requirePurchaseVerification()
            return .waiting
        } catch {
            purchases.requirePurchaseVerification()
            return .failed
        }
    }

    func restore() async -> MembershipOfferActionResult {
        // 1115s: the person's own action, outside the automatic budget.
        return await SharingPersonAction.run {
            guard configuration.isConfigured, let session else { return .unavailable }
            var outcome = await purchases.restorePurchases()
            if outcome == .indeterminate {
                do {
                    _ = try await session.recoverBillingAccountExplicitly()
                    await purchases.refreshAfterForegroundEntry()
                    if purchases.entitlementState.grantsPlus { return .completed }
                    outcome = .indeterminate
                } catch {
                    // 11/21c: no Plus purchase on this Apple ID at all (the
                    // same scan that allows a fresh purchase): nothing to
                    // restore, not 「お問い合わせ」. A purchase that exists
                    // but cannot be proven keeps the contact answer.
                    if (error as? BillingClientError) == .billingAccountRecoveryUnavailable,
                       (try? await BillingFreshAccountAuthorizer().authorizeAfterCurrentEntitlementScan()) != nil {
                        return .nothingToRestore
                    }
                    return .restoreFailed(.recovering(error))
                }
            }
            switch outcome {
            case .entitlementFound: return .completed
            case .nothingToRestore: return .nothingToRestore
            case .indeterminate: return .waiting
            case .unavailable: return .unavailable
            case .failed: return .restoreFailed(.appleConfirmation)
            }
        }
    }

    private static func periodText(_ period: Product.SubscriptionPeriod, count: Int) -> String? {
        let (total, overflow) = period.value.multipliedReportingOverflow(by: count)
        guard !overflow, total > 0 else { return nil }
        // 12/26: weeks are said in days. The App Store gives a one-week
        // trial in days and Xcode's test store in weeks; the store page and
        // the site count days, so the button counts days either way.
        let shownUnit: Product.SubscriptionPeriod.Unit
        let value: Int
        if period.unit == .week {
            let (days, tooLong) = total.multipliedReportingOverflow(by: 7)
            guard !tooLong else { return nil }
            shownUnit = .day
            value = days
        } else {
            shownUnit = period.unit
            value = total
        }
        if NekoDisplayLocale.usesEnglish {
            var components = DateComponents()
            let unit: NSCalendar.Unit
            switch shownUnit {
            case .day: components.day = value; unit = .day
            case .week: components.weekOfMonth = value; unit = .weekOfMonth
            case .month: components.month = value; unit = .month
            case .year: components.year = value; unit = .year
            @unknown default: return nil
            }
            let formatter = DateComponentsFormatter()
            var calendar = Calendar.nekoGregorian
            calendar.locale = NekoDisplayLocale.dateLocale
            formatter.calendar = calendar
            formatter.allowedUnits = unit
            formatter.unitsStyle = .full
            return formatter.string(from: components)
        }
        switch shownUnit {
        case .day: return String(format: NSLocalizedString("%@日間", comment: ""), "\(value)")
        case .week: return String(format: NSLocalizedString("%@週間", comment: ""), "\(value)")
        case .month: return String(format: NSLocalizedString("%@か月間", comment: ""), "\(value)")
        case .year: return String(format: NSLocalizedString("%@年間", comment: ""), "\(value)")
        @unknown default: return nil
        }
    }
}

/// 「自動保存も始めますか？」 after buying Plus, from every entry but the
/// auto-save screens. 11/12 (review 1): never right after the purchase, which
/// is the moment for what the person bought Plus for. It is asked once, the
/// next time the app comes to the front after leaving it (or the next launch),
/// unless saving is on by then. Both marks live in UserDefaults.
@MainActor
enum AutoSaveAfterPurchase {
    /// A purchase is waiting for the question.
    static let pendingKey = "plusAutoSaveQuestionPending"
    /// The question was shown once; it is never shown again.
    static let askedKey = "plusAutoSaveQuestionAsked"
    /// Bought while the app has been in front: not asked until it has left.
    static var boughtThisActivation = false

    /// Not from the auto-save screens themselves: their own button is right there.
    static func applies(after context: PlusOfferContext) -> Bool {
        context != .preservation && ManagedPreservationConfiguration.current.isEnabled
            && !AppRecordPersistence.shared.enabled
    }

    /// Called when a purchase completes: remembered, not asked.
    static func noteBought(from context: PlusOfferContext, defaults: UserDefaults = .standard) {
        guard applies(after: context), !defaults.bool(forKey: askedKey) else { return }
        defaults.set(true, forKey: pendingKey)
        boughtThisActivation = true
    }

    /// Waiting, never asked, saving still off, and not in the opening that bought.
    static func isDue(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: pendingKey) && !defaults.bool(forKey: askedKey) && !boughtThisActivation
    }

    static func noteAsked(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: askedKey)
        defaults.removeObject(forKey: pendingKey)
    }

    /// A sheet or cover is up: the question waits for a later opening.
    static var isPresentingOverApp: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
    }
}

private struct AutoSaveOfferAlert: ViewModifier {
    @Binding var isPresented: Bool
    let start: () -> Void
    let later: () -> Void

    func body(content: Content) -> some View {
        content.alert("自動保存も始めますか？", isPresented: $isPresented) {
            // This tap is the start: the screen opens already starting (11/7).
            Button("保存を始める", action: start)
            Button("あとで", role: .cancel, action: later)
        } message: {
            Text(String(format: NSLocalizedString("%@を自動で保存して、新しいiPhoneでも戻せます。", comment: ""), "\(AutoSaveWording.contents)"))
        }
    }
}

/// The one place 「自動保存も始めますか？」 is asked (11/12): at the app's
/// root, on a later opening than the one that bought Plus, once the first
/// run has ended and nothing else is over the app.
@MainActor
private struct AutoSaveOfferLater: ViewModifier {
    let onboardingEnded: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var asks = false
    @State private var showsAutoSave = false
    @State private var attempt: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .modifier(AutoSaveOfferAlert(isPresented: $asks, start: { showsAutoSave = true }, later: {}))
            .sheet(isPresented: $showsAutoSave) {
                NavigationStack {
                    AppRecordSettingsView(startsOnOpen: true)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("閉じる") { showsAutoSave = false } }
                        }
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                // Leaving the app ends the opening that bought Plus.
                if phase == .background { AutoSaveAfterPurchase.boughtThisActivation = false }
                scheduleAsk(active: phase == .active)
            }
            .onChange(of: onboardingEnded) { _, _ in scheduleAsk(active: scenePhase == .active) }
    }

    private func scheduleAsk(active: Bool) {
        attempt?.cancel()
        attempt = nil
        guard active, onboardingEnded, AutoSaveAfterPurchase.isDue() else { return }
        attempt = Task { @MainActor in
            // Let an opening from the Widget or a link settle first.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
                  AutoSaveAfterPurchase.isDue(), !AutoSaveAfterPurchase.isPresentingOverApp else { return }
            AutoSaveAfterPurchase.noteAsked()
            // Saving was turned on meanwhile: nothing to ask, ever.
            if AutoSaveAfterPurchase.applies(after: .settings) { asks = true }
        }
    }
}

extension View {
    /// Put once at the app's root: asks 「自動保存も始めますか？」 once, on a
    /// later opening after Plus was bought anywhere (11/12). The name is kept
    /// from 11/7, when only the first run's page waited for the guide to end.
    @MainActor
    func autoSaveOfferAfterOnboarding(ended: Bool) -> some View {
        modifier(AutoSaveOfferLater(onboardingEnded: ended))
    }
}

@MainActor
/// The one Plus screen. Every entry passes its `PlusOfferContext`; the only
/// difference between entries is the one-line reason above the heading.
/// A completed purchase or restore closes the sheet at once, so the caller's
/// own action goes on (the work opens, the memo editor opens, 「作る」 goes
/// on). Only where nothing waits behind it (Settings, the first offer) does a
/// purchase end on 「Plusが始まりました。」 and one next step (11/12, review 1).
struct MembershipOfferSheet: View {
    @StateObject private var model: MembershipOfferModel
    @State private var showsSubscriptionManagement = false
    /// Bought here with nothing waiting: the one line and the one button.
    @State private var showsStarted = false
    @State private var nextStep: PlusStartedNextStep?
    /// 11/15: this sheet's purchase ended waiting for the server. When the
    /// store's own re-check then confirms Plus, it goes on as a purchase.
    @State private var awaitsConfirmation = false
    /// Counts purchases and restores that ended with Plus here: one haptic each.
    @State private var plusCompletions = 0
#if DEBUG || INTERNAL_PRESENTATION
    @State private var showsManagementPreview = false
#endif
    @Environment(\.plusOfferPhoto) private var placePhoto
    @Environment(\.plusStartedNextStep) private var nextStepSource
    /// The cat photo the screen opened with, kept while it is open: a new
    /// best candidate behind the sheet must not reload the header (11/10).
    @State private var heldPhoto: PlusOfferPhoto?
    @State private var recordedTrial = false
    private var showsTrial: Bool {
        !model.isPreview && !showsStarted && !model.restoresInsteadOfPurchase
            && model.canPurchase && model.displayedOffer?.trialPeriod != nil
    }
    let context: PlusOfferContext
    let photo: UIImage?
    /// False only where the screen is a page with its own 「あとで」 (onboarding, 11/7).
    let showsClose: Bool
    /// In place of the context's own line (the year's work, 11/12).
    let reasonOverride: String?
    /// False on the first offer when no work can be opened yet (11/22, ④).
    let worksFirst: Bool
    let onboardingPhoto: PhotoPresentation?
    let onFinish: (MembershipOfferActionResult) -> Void

    init(model: MembershipOfferModel, context: PlusOfferContext, photo: UIImage? = nil,
         showsClose: Bool = true, reasonOverride: String? = nil, worksFirst: Bool = true,
         onboardingPhoto: PhotoPresentation? = nil,
         onFinish: @escaping (MembershipOfferActionResult) -> Void) {
        _model = StateObject(wrappedValue: model)
        self.context = context
        self.photo = photo
        self.showsClose = showsClose
        self.reasonOverride = reasonOverride
        self.worksFirst = worksFirst
        self.onboardingPhoto = onboardingPhoto
        self.onFinish = onFinish
    }

    var body: some View {
        NavigationStack {
            if showsStarted {
                PlusStartedView(nextTitle: nextStep?.title, onNext: openNextStep,
                                onClose: { onFinish(.completed) })
            } else {
                offerScreen
            }
        }
        // While buying, a swipe must not drop the purchase the caller waits for.
        .interactiveDismissDisabled(model.isWorking)
        // Once per purchase or restore that ended with Plus (the count only grows then).
        .sensoryFeedback(.success, trigger: plusCompletions)
        // Usage (11/7): each time the one Plus screen is shown, by its entry place.
        .onAppear {
            if heldPhoto == nil { heldPhoto = placePhoto }
            if !model.isPreview { UsageCounter.shared.count(.plusOfferShown(.init(context))) }
        }
        .onChange(of: showsTrial, initial: true) { _, visible in
            guard visible, !recordedTrial else { return }
            recordedTrial = true
            UsageCounter.shared.count(.trialReady)
        }
        .manageSubscriptionsSheet(isPresented: $showsSubscriptionManagement)
        .onChange(of: showsSubscriptionManagement) { _, isPresented in
            if !isPresented {
                Task { await model.refreshAfterSubscriptionManagement() }
            }
        }
#if DEBUG || INTERNAL_PRESENTATION
        .alert("契約管理の操作確認", isPresented: $showsManagementPreview) {
            Button("閉じる", role: .cancel) { }
        } message: {
            Text("このプレビューではAppleの契約画面を開きません。契約や会員状態は変更していません。")
        }
#endif
        .task { await model.load() }
        .onChange(of: model.isWaiting) { _, waiting in
            if !waiting && !model.isMember { awaitsConfirmation = false }
        }
        .onChange(of: model.isMember) { _, member in
            guard member, awaitsConfirmation, !showsStarted else { return }
            completePurchase()
        }
    }

    private var offerScreen: some View {
        MembershipOfferView(
            context: context,
            photo: photo, photoAsset: heldPhoto ?? placePhoto, offer: model.displayedOffer,
            isWorking: model.isWorking,
            canPurchase: model.canPurchase, canRestore: model.canRestore,
            purchaseRestores: model.restoresInsteadOfPurchase,
            message: model.message, restoreNearMessage: model.asksForRestore,
            isMember: model.isMember, memberEndLine: model.memberEndLine,
            purchaseTitle: model.purchaseTitle,
            canRefresh: model.canRefresh,
            onRefresh: { Task { await model.refresh() } },
            canReloadOffer: model.canReloadOffer,
            onReloadOffer: { Task { await model.reloadOffer() } },
            onManageSubscription: manageSubscription,
            onPurchase: purchase,
            onRestore: {
                // The restore finishes the sheet itself; the waiting purchase
                // must not finish it a second time.
                awaitsConfirmation = false
                Task {
                    let result = await model.restore()
                    if result == .completed {
                        plusCompletions &+= 1
                        onFinish(result)
                    }
                }
            },
            onClose: { onFinish(model.isMember ? .completed : .cancelled) },
            showsClose: showsClose,
            reasonOverride: reasonOverride,
            supportURL: model.offersContact && !model.isMember
                ? AppPublicLinksConfiguration.current.supportURL : nil,
            onboardingPhoto: onboardingPhoto,
            worksFirst: worksFirst
        )
    }

    private func manageSubscription() {
#if DEBUG || INTERNAL_PRESENTATION
        if model.isPreview {
            showsManagementPreview = true
            return
        }
#endif
        showsSubscriptionManagement = true
    }

    private func purchase() {
        let entry = UsagePlusEntry(context)
        if !model.isPreview { UsageCounter.shared.count(.plusPurchaseTapped(entry)) }
        if showsTrial { UsageCounter.shared.count(.trialTapped) }
        Task {
            let result = await model.purchase()
            if !model.isPreview { UsageCounter.shared.count(.plusPurchaseResult(entry, result.usageOutcome)) }
            guard result == .completed else {
                awaitsConfirmation = result == .waiting && !model.isMember
                if model.isPreview && result == .cancelled { onFinish(result) }
                return
            }
            completePurchase()
        }
    }

    /// A purchase that ended with Plus, at once or after the server's
    /// confirmation came while this sheet waited (11/15).
    private func completePurchase() {
        let result = MembershipOfferActionResult.completed
        awaitsConfirmation = false
        plusCompletions &+= 1
        if !model.isPreview {
            UsageCounter.shared.count(.plusPurchased(.init(context)))  // Usage (11/7)
            // 11/12: 「自動保存も始めますか？」 is asked later, once, at the
            // app's root (AutoSaveOfferLater), never over what was bought.
            AutoSaveAfterPurchase.noteBought(from: context)
        }
        if context.hasPendingAction(showsClose: showsClose) {
            // The caller re-reads membership through the dismissal and
            // goes on with what the person asked for.
            onFinish(result)
        } else {
            nextStep = nextStepSource?.resolve()
            showsStarted = true
        }
    }

    /// Closes the sheet first; the next screen opens once it has gone.
    private func openNextStep() {
        let step = nextStep
        onFinish(.completed)
        guard let step else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            step.open()
        }
    }
}

/// 11/14 (family journey A3): what a place does once its Plus sheet has
/// closed. Only a purchase or restore that ended with Plus goes on to the
/// person's own action; cancelled, failed, pending (Ask to Buy) and the rest
/// leave the place as it was.
enum PlusPurchaseContinuation {
    static func continues(after result: MembershipOfferActionResult) -> Bool {
        result == .completed
    }

    /// 「まどを作る」: the names already typed are still there and valid, and
    /// nothing is being made or was made already.
    static func createsWindow(name: String, ownerName: String, namesFit: Bool,
                              isWorking: Bool, alreadyCreated: Bool) -> Bool {
        !name.isEmpty && !ownerName.isEmpty && namesFit && !isWorking && !alreadyCreated
    }

    /// 「Plusを始めて再開する」 in a family notebook nobody pays for: once
    /// bought, take it over with this Plus when the family now allows it.
    static func claimsFamilyPayer(bought: Bool, canClaim: Bool, handoverPending: Bool) -> Bool {
        bought && canClaim && !handoverPending
    }

    /// 11/15 (TestFlight 378): this iPhone has Plus, yet the family read just
    /// after still stops for want of it (the payer's own Plus, or nobody's to
    /// claim with). The notebook says so in place of 「確認できました」.
    static func familyStillAwaitsPlus(pause: FamilySharingPause?, hasPersonalPlus: Bool) -> Bool {
        guard hasPersonalPlus else { return false }
        switch pause {
        case .payerPlusUnverified(isPayer: true)?, .noPayer(canClaim: false, handoverPending: false)?: return true
        default: return false
        }
    }
}

/// Shown in place of a Plus feature at one of the entry places. A confirmed
/// "not a member" opens the one Plus screen directly (once per appearance;
/// for a new memo only the very first time, 11/12 review 6); closing it
/// leaves this short line with the place's own button. An unknown state
/// never offers a purchase: it shows the restore-only notice instead.
@MainActor
struct PlusOfferPrompt: View {
    let context: PlusOfferContext
    let decision: MembershipAccessDecision
    var presentsImmediately = true
    var bookSampleLine: String? = nil
    /// In place of the context's own line (the year's work, 11/12).
    var reasonOverride: String? = nil
    /// Closing the Plus screen without Plus also closes the place itself, so
    /// one × goes back (the album's work, 11/12 review 7).
    var onDeclined: (() -> Void)? = nil
    /// 11/14 (family journey A3): Plus was bought or restored here; the place
    /// goes on with what the person asked for (「作る」 makes the window).
    /// Called once the sheet has gone, never for a cancelled, failed or
    /// pending purchase.
    var onPurchased: (() -> Void)? = nil
    @State private var showsOffer = false
    @State private var didPresent = false
    @State private var finishedWithPlus = false

    var body: some View {
        // The sheet hangs on the prompt as a whole, not on one branch: buying
        // flips the state to 「確認中」 for a moment, and the sheet must not
        // close under the person mid-purchase (11/6).
        Group {
        if decision == .membershipRequired {
            VStack(spacing: 14) {
                if let reason = reasonOverride ?? context.reason {
                    Text(bookSampleLine ?? reason)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Group {
                    if bookSampleLine != nil {
                        Button("Plusの内容と料金を見る") { showsOffer = true }
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                            .tint(.accentColor)
                    } else {
                        Button(context.entryTitle) { showsOffer = true }
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("plus-offer-entry-\(context.identifier)")
            }
            .multilineTextAlignment(.center).padding(24)
            .frame(maxWidth: .infinity)
            // A container keeps the button's own identifier (11/8).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("plus-offer-prompt")
            .onAppear(perform: openByItselfIfDue)
        } else {
            MembershipAccessNotice(decision: decision)
        }
        }
        .sheet(isPresented: $showsOffer, onDismiss: {
            NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
            if !finishedWithPlus { onDeclined?() } else { onPurchased?() }
            finishedWithPlus = false
        }) {
            MembershipOfferSheet(model: .live(), context: context, reasonOverride: reasonOverride) { result in
                finishedWithPlus = result == .completed
                showsOffer = false
            }
        }
    }

    private func openByItselfIfDue() {
        guard presentsImmediately, !didPresent else { return }
        didPresent = true
        showsOffer = true
    }
}

/// The Plus row in Settings: "Plusについて" before joining, "Plus利用中" with
/// Apple's subscription management after, and "購入を復元" (the re-check and
/// the App Store restore in one) when the purchase state cannot be confirmed.
/// "購入を復元" stays inside this section in every state but a member's, and
/// restores right on the row (11/7: it opened a screen with the same button).
/// Hidden entirely (by the caller) while the product is not configured.
@MainActor
/// 11/24 (B2): 「アカウントとデータを消す」's Plus note only to someone who has
/// Plus, or whose Plus cannot be confirmed yet; never to someone without it.
enum PlusCancelNote {
    static func isShown(_ state: PlusEntitlementState) -> Bool {
        state.permitsPersonalPlus || state.cannotBeConfirmed || state == .checking
    }
}

struct PlusCancelNoteGate<Content: View>: View {
    @ObservedObject private var purchases = PlusPurchaseStore.productionShared
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        if PlusCancelNote.isShown(purchases.entitlementState) { content }
    }
}

struct PlusSettingsSection<Rows: View>: View {
    @ObservedObject private var purchases = PlusPurchaseStore.productionShared
    /// 11/25: 自動保存's view of the same Plus (the save server's answer).
    @ObservedObject private var saving = AppRecordPersistence.shared
    /// 11/24: 自動保存 (a Plus feature) sits in this section, after Plus's own rows.
    private let rows: Rows
    @State private var showsOffer = false
    @State private var showsManagement = false
    /// The last answer before a re-check: shown while it runs (11/10).
    @State private var lastAnswer: Status?
    /// 11/25: seconds waited for an answer on this opening (capped).
    @State private var waited: TimeInterval = 0

    private typealias Status = PlusSettingsRowStatus

    init(@ViewBuilder rows: () -> Rows) { self.rows = rows() }

#if DEBUG
    /// 11/24: a UI fixture's state, in place of the live store's.
    private var fixtureStatus: Status?
    init(fixtureStatus: PlusSettingsRowStatus, @ViewBuilder rows: () -> Rows) {
        self.rows = rows()
        self.fixtureStatus = fixtureStatus
    }
#endif

    /// Each refresh (launch, foreground, a closed sheet) is `.checking` again
    /// for a moment; the rows keep the last answer so the Plus sheet hung on
    /// this section is not rebuilt, which reloaded it over and over (11/10).
    private var status: Status { Status.steady(liveStatus, lastAnswer: lastAnswer) }

    private var liveStatus: Status {
#if DEBUG
        if PlusOfferAvailability.isLocalFirstRunTest { return .notMember }
        if let fixtureStatus { return fixtureStatus }
#endif
        // Just after launch: neither the offer nor restore until the answer is in (11/5).
        // 11/25: a working 自動保存's Plus (the save server's answer) settles an
        // open question as Plus; 「購入を確かめられません」 stood next to it.
        return Status.live(usableServerAnswer: purchases.entitlementState.permitsPersonalPlus,
                    firstCheck: purchases.entitlementState == .checking,
                    answerMissing: purchases.entitlementState.cannotBeConfirmed,
                    purchaseWaiting: purchases.pendingProductID != nil || purchases.awaitingServerConfirmation,
                    linkedPlusOnSave: ManagedPreservationConfiguration.current.isEnabled
                        && saving.linkedPlusSeenAt != nil,
                    stillWaiting: Status.stillWaiting(waited: waited))
    }

    /// 11/25: every state is ordinary rows of one grouped section (no clear
    /// rows, no pill outside a row: their separators floated on the owner's
    /// iPhone). One status, at most one line, one button.
    var body: some View {
        Section {
            switch status {
            case .notMember where billingIssue:
                // 11/12 (review 11): Apple could not take the payment. The way
                // to fix it, not an offer to buy again.
                SettingsActionRow(NSLocalizedString("サブスクリプションを管理", comment: ""), systemImage: "creditcard") { showsManagement = true }
                    .accessibilityIdentifier("settings-membership-billing-manage")
            case .notMember:
                SettingsActionRow(PlusOfferContext.settings.entryTitle, systemImage: "sparkles") { showsOffer = true }
                    .accessibilityIdentifier("settings-membership-offer")
            case .member:
                SettingsActionRow(NSLocalizedString("サブスクリプションを管理", comment: ""), systemImage: "checkmark.seal") { showsManagement = true }
                    .accessibilityIdentifier("settings-membership-manage")
            case .unknown:
                // One button for the re-check and the App Store restore (11/5);
                // its one line sits inside the same row.
                MembershipRestoreButton(look: .settingsRow, identifier: "settings-membership-restore")
            case .checking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("確認しています…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings-membership-checking")
            }
            // Restore stays reachable while checking: a check that never ends
            // must not leave a member without a way back (App Review requires it).
            // The unknown state already shows it as its one row. An ordinary
            // row, like the one above it.
            if status == .notMember || status == .checking {
                MembershipRestoreButton(look: .settingsRow, identifier: "settings-membership-restore")
            }
            rows
        } header: {
            // Presenters live on the header, which stays while the rows switch
            // between states (a list Section would copy them onto every row).
            // 11/24: unknown is said once, by the line under 「購入を復元」.
            Text(status == .member ? memberHeader : billingIssue ? NSLocalizedString("Plus（お支払いの確認が必要です）", comment: "") : "Plus")
                .accessibilityIdentifier(status == .member ? "settings-membership-active"
                                         : status == .unknown ? "settings-membership-unknown"
                                         : billingIssue ? "settings-membership-billing-issue" : "settings-membership-header")
                .sheet(isPresented: $showsOffer, onDismiss: {
                    refreshMembership()
                }) {
                    // 「自動保存も始めますか？」 is asked by the sheet itself, as from every entry (11/7).
                    MembershipOfferSheet(model: settingsOfferModel(), context: .settings) { _ in
                        showsOffer = false
                    }
                }
                .manageSubscriptionsSheet(isPresented: $showsManagement)
                .onChange(of: showsManagement) { _, isPresented in
                    // Closing Apple's sheet is not evidence of a cancellation.
                    if !isPresented { refreshMembership() }
                }
                .onChange(of: liveStatus, initial: true) { _, answer in
                    if answer != .checking { lastAnswer = answer }
                }
                // 11/16: opening Settings re-reads whether Plus renews, its
                // end and the price from StoreKit (no billing call).
                .task { await purchases.refreshForDisplay() }
                // 11/25: while this iPhone's own answer is open, the save
                // server's (one observing read, only while 自動保存 is on).
                .task(id: liveStatus) {
                    guard liveStatus != .member, ManagedPreservationConfiguration.current.isEnabled else { return }
                    await saving.refreshLinkedPlus()
                }
                // 11/25: an answer that does not come in 10 seconds is 「確かめられません」.
                .task {
                    do { try await Task.sleep(for: .seconds(Status.answerWait)) } catch { return }
                    waited = Status.answerWait
                }
        }
    }

    /// Not a member because Apple could not take the payment (the store's
    /// own `hasBillingIssue`; nothing here decides it).
    private var billingIssue: Bool { status == .notMember && purchases.hasBillingIssue }

    /// 「Plus（11月9日まで）」 once auto-renewal is off, so a cancellation shows
    /// it worked; 「Plus（利用中）」 while it renews (11/9).
    private var memberHeader: String {
#if DEBUG
        if fixtureStatus == .member, CommandLine.arguments.contains("--membership-settings-trial") {
            return PlusRenewalPresentation.settingsHeader(willAutoRenew: true, expiration: nil, now: .now,
                calendar: .nekoGregorian, trialEndsAt: Date.now.addingTimeInterval(7 * 86400),
                displayPrice: ProcessInfo.processInfo.environment["NEKO_REVIEW_DISPLAY_PRICE"])
        }
#endif
        return PlusRenewalPresentation.settingsHeader(willAutoRenew: purchases.renewal?.willAutoRenew,
            expiration: purchases.renewal?.expirationDate, now: .now, calendar: .nekoGregorian,
            trialEndsAt: purchases.renewal?.trialEndsAt,
            displayPrice: purchases.products.first { $0.id == purchases.renewal?.productID }?.displayPrice)
    }

    private func settingsOfferModel() -> MembershipOfferModel {
#if DEBUG
        if PlusOfferAvailability.isLocalFirstRunTest { return .preview() }
#endif
        return .live()
    }

    private func refreshMembership() {
        if PlusOfferAvailability.isLocalFirstRunTest { return }
        NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
    }
}

#if DEBUG || INTERNAL_PRESENTATION
/// Read-only, no-charge entry. This flag never grants purchase authority.
enum MembershipOfferPreviewAvailability {
    static var isAvailable: Bool {
        InternalBuildPresentationAvailability.isAvailable
    }
}

@MainActor
struct MembershipOfferPreviewView: View {
    @State private var offerContext: PlusOfferContext?
    @State private var resultText: String?
    var purchaseResult: MembershipOfferActionResult = .completed
    var membershipState: MembershipOfferFixtureStatus?
    var expiresAfter: TimeInterval?

    var body: some View {
        List {
            Section {
                Button("Plusの画面を開く") { offerContext = .settings }
                    .accessibilityIdentifier("membership-preview-open")
            } footer: {
                Text("操作の確認用です。申し込み・請求・現在の機能の制限は行いません。")
            }
            Section("入口ごとの確認") {
                ForEach(Self.entryContexts, id: \.identifier) { context in
                    Button(context.entryTitle) { offerContext = context }
                        .accessibilityIdentifier("membership-preview-open-\(context.identifier)")
                }
            }
        }
        // Above the list, not its last row: with every entry listed (11/7: 10
        // rows) a last row is below the screen and not loaded, so the result
        // of the action just taken was not shown.
        .safeAreaInset(edge: .top, spacing: 0) {
            if let resultText {
                Text(resultText)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(.bar)
                    .accessibilityIdentifier("membership-preview-result")
            }
        }
        .navigationTitle("Plusの画面の確認")
        .sheet(isPresented: Binding(get: { offerContext != nil },
                                    set: { if !$0 { offerContext = nil } })) {
            if let offerContext {
#if DEBUG
                if CommandLine.arguments.contains("--membership-recorded-expired") {
                    RecordedPurchasePreview(context: offerContext)
                } else if CommandLine.arguments.contains("--membership-restore-without-catalog") {
                    MembershipRestoreSheet(model: .restoreFailsOncePreview(presentsOffer: false))
                } else {
                    offerSheet(offerContext)
                }
#else
                offerSheet(offerContext)
#endif
            }
        }
        // Outside the sheet, so the sheet sees it: stands in for the app's
        // newest work after a purchase from Settings (11/12).
        .environment(\.plusStartedNextStep, Self.sampleNextStep)
    }

    private static var sampleNextStep: PlusStartedNextStepSource {
        PlusStartedNextStepSource { PlusStartedNextStep(title: NSLocalizedString("10月の作品を開く", comment: "")) {} }
    }

    private func offerSheet(_ offerContext: PlusOfferContext) -> some View {
        MembershipOfferSheet(model: previewModel, context: offerContext) { result in
            self.offerContext = nil
            resultText = result == .completed
                ? NSLocalizedString("確認を終えて、元の画面に戻りました。契約は変更していません。", comment: "")
                : NSLocalizedString("取り消して、元の画面に戻りました。", comment: "")
        }
    }

    /// Every case, so a fixture run shows each entry opens the same screen.
    static let entryContexts: [PlusOfferContext] = [
        .onboarding, .monthlySummary(month: 10),
        .createWindow, .continueWindow, .createFamily, .continueFamily, .preservation, .settings,
    ]

    private var previewModel: MembershipOfferModel {
#if DEBUG
        if CommandLine.arguments.contains("--membership-restore-apple-failure") {
            return .restoreFailsOncePreview(presentsOffer: true)
        }
        if CommandLine.arguments.contains("--membership-catalog-refresh") { return .catalogRefreshPreview() }
        if CommandLine.arguments.contains("--membership-offer-load-fails-once") { return .offerLoadFailsOncePreview() }
#endif
        return membershipState.map { .preview(state: $0, expiresAfter: expiresAfter) }
            ?? .preview(purchaseResult: purchaseResult,
                        eligibleForIntroOffer: !CommandLine.arguments.contains("--membership-offer-no-trial"))
    }
}


#if DEBUG
extension MembershipOfferModel {
    static func preview(purchases store: PlusPurchaseStore) async -> MembershipOfferModel {
        let model = preview(eligibleForIntroOffer: false)
        await model.load()
        model.purchases = store
        model.updateMembershipState()
        return model
    }

    fileprivate static func expiredPurchasePreview() async -> MembershipOfferModel {
        let product = "jp.sample.plus"
        let store = PlusPurchaseStore(configuration: .init(isEnabled: true, monthlyProductID: product,
                                                           annualProductID: nil),
            fetchAuthoritativeEntitlement: {
                let now = Int(Date().timeIntervalSince1970 * 1_000)
                return BillingAuthoritativeEntitlement(status: .expired, productId: product,
                    accessUntilMs: nil, authorityStaleAtMs: now + 60_000, evaluatedAtMs: now,
                    provisional: false, grantsPlus: false)
            })
        // This screenshot shows the denial after the confirmation window.
        let recordedAt = Date().addingTimeInterval(-PlusPurchaseStore.serverConfirmationWindow)
        _ = await store.confirmRecordedPurchase(recordedAt: recordedAt)
        store.stop()
        return await preview(purchases: store)
    }
}

@MainActor
private struct RecordedPurchasePreview: View {
    let context: PlusOfferContext
    @State private var model: MembershipOfferModel?
    var body: some View {
        if let model {
            MembershipOfferSheet(model: model, context: context) { _ in }
        } else {
            ProgressView().task { model = await MembershipOfferModel.expiredPurchasePreview() }
        }
    }
}
#endif

enum BillingSandboxOwnerEnrollmentAvailability {
    static var isAvailable: Bool {
#if DEBUG || INTERNAL_PRESENTATION
        let preservation = ManagedPreservationConfiguration.current
        return InternalBuildPresentationAvailability.isAvailable
            && Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
            && (Bundle.main.object(forInfoDictionaryKey: "SharingReleaseMode") as? String) == "media-staging"
            && preservation.isEnabled
            && preservation.origin?.absoluteString
                == "https://neko-preservation-staging-disabled.nakanishisoya.workers.dev"
            && preservation.membershipAudience == "neko-preservation-staging"
#else
        return false
#endif
    }
}

/// Internal setup stays local until the owner policy is admitted separately.
@MainActor
struct BillingSandboxOwnerEnrollmentView: View {
    @State private var ownerEnrollment: BillingSandboxOwnerEnrollment?
    @State private var enrollmentMessage: String?
    @State private var canPrepare = false
    @State private var isPreparing = false
    init() { }
#if DEBUG
    private var fixture: BillingOwnerEnrollmentFixtureState?
    init(fixture: BillingOwnerEnrollmentFixtureState) { self.fixture = fixture }
#endif

    var body: some View {
        List {
            if ownerEnrollmentAvailable {
                Section {
                    Button("端末確認情報を表示") { readOwnerEnrollment() }
                        .accessibilityIdentifier("billing-owner-enrollment-read")
                        .disabled(isPreparing)
                    if canPrepare {
                        Button(isPreparing ? "準備しています…" : "テストの準備をする") {
                            Task { await prepareOwnerEnrollment() }
                        }
                        .accessibilityIdentifier("billing-owner-enrollment-prepare")
                        .disabled(isPreparing)
                    }
                    if let ownerEnrollment {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("申込ID").font(.caption).foregroundStyle(.secondary)
                            Text(ownerEnrollment.bootstrapClientRequestID)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("billing-owner-enrollment-request")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("公開鍵の指紋").font(.caption).foregroundStyle(.secondary)
                            Text(ownerEnrollment.initialPublicKeySHA256)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("billing-owner-enrollment-fingerprint")
                        }
                    }
                    if let enrollmentMessage {
                        Text(enrollmentMessage).font(.footnote)
                            .accessibilityIdentifier("billing-owner-enrollment-status")
                    }
                } footer: {
                    Text("準備では、この端末だけに確認用の鍵と申込IDを保存します。購入・サーバーへの登録は始まりません。秘密鍵は端末の外へ送りません。")
                }
            } else {
                Text("このビルドでは端末確認を利用できません。")
            }
        }.navigationTitle("本人限定テストの端末確認")
    }

    private var ownerEnrollmentAvailable: Bool {
#if DEBUG
        if fixture != nil { return true }
#endif
        return BillingSandboxOwnerEnrollmentAvailability.isAvailable
    }

    private func readOwnerEnrollment() {
        ownerEnrollment = nil
        canPrepare = false
        guard ownerEnrollmentAvailable else { return }
#if DEBUG
        if let fixture {
            ownerEnrollment = fixture.enrollment
            canPrepare = fixture.enrollment == nil
            enrollmentMessage = canPrepare ? "この端末の準備はまだです。" : "購入はまだ開始していません。"
            return
        }
#endif
        do {
            // Read credentials first. A retained key with a missing marker
            // must never be mistaken for a clean installation.
            guard let credential = try BillingKeychainStore.load() else {
                _ = try BillingInstallationMarkerStore.loadExisting()
                canPrepare = true
                enrollmentMessage = "この端末の準備はまだです。「テストの準備をする」から進めてください。"
                return
            }
            guard let marker = try BillingInstallationMarkerStore.loadExisting() else {
                throw BillingClientError.installationChanged
            }
            ownerEnrollment = try BillingSandboxOwnerEnrollment.readExistingPending(
                credential: credential, installationMarker: marker
            )
            enrollmentMessage = "購入はまだ開始していません。本人確認のため、この2項目を運用者と照合してください。"
        } catch {
            enrollmentMessage = "この端末の申込準備を確認できません。状態は変更していません。"
        }
    }

    private func prepareOwnerEnrollment() async {
        guard ownerEnrollmentAvailable, canPrepare, !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        do {
#if DEBUG
            if let fixture {
                guard BillingKeychainStore.verifySandboxOwnerPreparation() else {
                    throw BillingClientError.credentialChanged
                }
                let marker = UUID()
                let credential = BillingCredential.pending(installationMarker: marker)
                fixture.enrollment = try BillingSandboxOwnerEnrollment.readExistingPending(
                    credential: credential, installationMarker: marker
                )
                ownerEnrollment = fixture.enrollment
                canPrepare = false
                enrollmentMessage = "準備できました。購入はまだ始まっていません。境界確認OK"
                return
            }
#endif
            let authorization = try await BillingFreshAccountAuthorizer()
                .authorizeForSandboxOwnerPreparation()
            ownerEnrollment = try BillingKeychainStore.prepareSandboxOwnerPending(
                authorizedBy: authorization
            )
            canPrepare = false
            enrollmentMessage = "準備できました。申込IDと公開鍵の指紋を運用者へ伝えてください。購入はまだ始まっていません。"
        } catch BillingClientError.billingAccountRecoveryRequired {
            canPrepare = false
            enrollmentMessage = "既存の購入が見つかりました。新しい申込情報は作らず、購入の復元が必要です。"
        } catch {
            enrollmentMessage = "準備を完了できませんでした。「端末確認情報を表示」で現在の状態を確認してください。"
            canPrepare = false
        }
    }
}

#endif
#if DEBUG
@MainActor
final class BillingOwnerEnrollmentFixtureState {
    var enrollment: BillingSandboxOwnerEnrollment?
}

@MainActor
struct MembershipOfferFixture: View {
    @State private var enrollmentFixture = BillingOwnerEnrollmentFixtureState()
    @State private var catalogBoundaryResult = NSLocalizedString("未確認", comment: "")
    private var configurationPasses: Bool {
        func config(_ enabled: Bool, _ monthly: String?, _ annual: String?) -> PlusPurchaseConfiguration {
            PlusPurchaseConfiguration(isEnabled: enabled, monthlyProductID: monthly, annualProductID: annual)
        }
        return config(true, "jp.neko.monthly", nil).isConfigured
            && config(true, "jp.neko.monthly", "").productIDs == ["jp.neko.monthly"]
            && config(true, "jp.neko.monthly", "jp.neko.annual").productIDs.count == 2
            && !config(false, "jp.neko.monthly", nil).isConfigured
            && !config(true, nil, "jp.neko.annual").isConfigured
            && !config(true, "jp.neko.monthly", "jp.neko.monthly").isConfigured
            && !config(true, "jp.neko.monthly", "invalid product").isConfigured
            && !config(true, " jp.neko.monthly", nil).isConfigured
    }

    var body: some View {
        NavigationStack {
            if CommandLine.arguments.contains("--billing-owner-enrollment-fixture") {
                BillingSandboxOwnerEnrollmentView(fixture: enrollmentFixture)
            } else if CommandLine.arguments.contains("--membership-settings-section") {
                // 11/24: 設定's Plus section while the purchase cannot be confirmed.
                // 11/25: and its other states (a working 自動保存's Plus is `.member`).
                let arguments = CommandLine.arguments
                let state: PlusSettingsRowStatus = arguments.contains("--membership-settings-member") ? .member
                    : arguments.contains("--membership-settings-not-member") ? .notMember
                    : arguments.contains("--membership-settings-checking") ? .checking : .unknown
                Form {
                    PlusSettingsSection(fixtureStatus: state) {
                        NavigationLink {} label: {
                            LabeledContent { Text(state == .member ? NSLocalizedString("オン・今日 8:35", comment: "") : NSLocalizedString("オフ", comment: "")) } label: {
                                Label("自動保存", systemImage: "icloud")
                            }
                        }
                    }
                    Section {
                        NavigationLink {} label: { Label("写真の表示と整理", systemImage: "photo.on.rectangle.angled") }
                    }
                }
                .navigationTitle("設定")
            } else {
                MembershipOfferPreviewView(purchaseResult: result, membershipState: membershipState,
                                           expiresAfter: CommandLine.arguments.contains("--membership-state-expiring") ? 6 : nil)
                .safeAreaInset(edge: .bottom) {
                    Text(configurationPasses ? "構成確認OK" : "構成確認失敗")
                        .font(.caption)
                        .accessibilityIdentifier("membership-fixture-configuration")
                }
            }
        }
        .task {
            if CommandLine.arguments.contains("--membership-catalog-refresh") {
                catalogBoundaryResult = await MembershipOfferModel.verifyOutOfOrderOfferLoads() ? "境界確認OK" : "境界確認失敗"
            }
        }
        .safeAreaInset(edge: .bottom) {
            if CommandLine.arguments.contains("--membership-catalog-refresh") {
                Text(catalogBoundaryResult).accessibilityIdentifier("membership-catalog-boundary")
            }
        }
    }

    private var result: MembershipOfferActionResult {
        if CommandLine.arguments.contains("--membership-purchase-waiting") { return .waiting }
        if CommandLine.arguments.contains("--membership-purchase-cancelled") { return .cancelled }
        return .completed
    }

    private var membershipState: MembershipOfferFixtureStatus? {
        let arguments = CommandLine.arguments
        if arguments.contains("--membership-state-expiring") { return .active }
        if arguments.contains("--membership-state-active") { return .active }
        if arguments.contains("--membership-state-unknown") { return .unknown }
        if arguments.contains("--membership-state-expired") { return .expired }
        if arguments.contains("--membership-state-apple-pending") { return .applePending }
        if arguments.contains("--membership-state-authority-pending") { return .authorityPending }
        if arguments.contains("--membership-state-fresh") { return .fresh }
        if arguments.contains("--membership-state-store-transaction") { return .storeTransaction }
        return nil
    }
}
#endif
