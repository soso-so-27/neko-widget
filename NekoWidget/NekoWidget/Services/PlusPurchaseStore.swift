import Combine
import Foundation
import Security
import StoreKit
#if canImport(UIKit)
import UIKit
#endif

/// A pseudonymous purchase correlation identifier. It is deliberately not a
/// window participant, device, Keychain credential account, or window owner.
/// The future billing bootstrap owns creation/recovery of this value.
struct BillingAccountID: Equatable, Hashable, Sendable {
    let rawValue: UUID
}

enum PlusProductPlan: String, CaseIterable, Sendable {
    case annual
    case monthly

    fileprivate var sortOrder: Int {
        switch self {
        case .annual: 0
        case .monthly: 1
        }
    }
}

struct PlusPurchaseConfiguration: Equatable, Sendable {
    let isEnabled: Bool
    let monthlyProductID: String?
    let annualProductID: String?
    private let hasInvalidAnnualProductID: Bool

    init(
        isEnabled: Bool,
        monthlyProductID: String?,
        annualProductID: String?
    ) {
        self.isEnabled = isEnabled
        self.monthlyProductID = Self.validatedProductID(monthlyProductID)
        self.annualProductID = Self.validatedProductID(annualProductID)
        hasInvalidAnnualProductID = annualProductID.map {
            !$0.isEmpty && Self.validatedProductID($0) == nil
        } ?? false
    }

    var isConfigured: Bool {
        guard isEnabled, !hasInvalidAnnualProductID,
              let monthlyProductID
        else { return false }
        return monthlyProductID != annualProductID
    }

    var productIDs: [String] {
        guard isConfigured else { return [] }
        return [annualProductID, monthlyProductID].compactMap { $0 }
    }

    func productID(for plan: PlusProductPlan) -> String? {
        switch plan {
        case .annual: annualProductID
        case .monthly: monthlyProductID
        }
    }

    func plan(for productID: String) -> PlusProductPlan? {
        if productID == annualProductID { return .annual }
        if productID == monthlyProductID { return .monthly }
        return nil
    }

    static var current: Self {
        let info = Bundle.main.infoDictionary ?? [:]
        return Self(
            isEnabled: explicitFlag(info["PlusStorefrontEnabled"]),
            monthlyProductID: info["PlusMonthlyProductID"] as? String,
            annualProductID: info["PlusAnnualProductID"] as? String
        )
    }

    private static func validatedProductID(_ value: String?) -> String? {
        guard let value,
              !value.isEmpty,
              value.count <= 100,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.contains("$("),
              value.unicodeScalars.allSatisfy({ scalar in
                  let codePoint = scalar.value
                  return (48 ... 57).contains(codePoint)
                      || (65 ... 90).contains(codePoint)
                      || (97 ... 122).contains(codePoint)
                      || codePoint == 45
                      || codePoint == 46
                      || codePoint == 95
              })
        else { return nil }
        return value
    }

    private static func explicitFlag(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return ["1", "true", "yes"].contains(string.lowercased())
        }
        return false
    }
}

struct PlusVerifiedEntitlement: Equatable, Sendable {
    let plan: PlusProductPlan
    let status: BillingAuthoritativeEntitlementStatus
    let accessUntilDate: Date
    let authorityStaleAt: Date
    let serverEvaluatedAt: Date
    /// 11/21: the same deadline on the iPhone's monotonic clock, so moving
    /// the clock back while the app runs cannot keep an answer longer. Nil
    /// only for values made outside a server read (checks).
    var monotonicDeadline: ContinuousClock.Instant? = nil

    /// Both Apple's access boundary and the server observation freshness bound
    /// are authoritative. Neither may be used to extend the other.
    var expirationDate: Date { min(accessUntilDate, authorityStaleAt) }

    func isUsable(at date: Date = .now) -> Bool {
        if let monotonicDeadline, ContinuousClock.now >= monotonicDeadline { return false }
        return status.grantsAccess && date >= serverEvaluatedAt && expirationDate > date
    }

    /// 11/21: an iPhone clock a little behind the server made a paid member
    /// not Plus (`serverEvaluatedAt` was "in the future"). The server's own
    /// 300 s signed-request window and `BillingAuthoritativeEntitlement`'s
    /// 5-minute skew rule already bound how far behind a device that gets an
    /// answer can be; this is the same bound.
    static let maximumDeviceClockLag: TimeInterval = 5 * 60

    /// A validated server answer in the iPhone's own clock. When the server
    /// is ahead, all three server times move back by that same lag, so each
    /// deadline falls at the same real moment the server meant: never later,
    /// never rounded. A device clock ahead of the server is left as is (its
    /// deadlines only come earlier). Nil when the lag is beyond the bound.
    static func received(plan: PlusProductPlan, status: BillingAuthoritativeEntitlementStatus,
                         accessUntilMs: Int, authorityStaleAtMs: Int, evaluatedAtMs: Int,
                         receivedAt: Date, receivedInstant: ContinuousClock.Instant) -> PlusVerifiedEntitlement? {
        let evaluated = Date(timeIntervalSince1970: Double(evaluatedAtMs) / 1_000)
        let lag = evaluated.timeIntervalSince(receivedAt)
        guard lag.isFinite, lag <= maximumDeviceClockLag else { return nil }
        let shift = max(0, lag)
        let accessUntil = Date(timeIntervalSince1970: Double(accessUntilMs) / 1_000).addingTimeInterval(-shift)
        let staleAt = Date(timeIntervalSince1970: Double(authorityStaleAtMs) / 1_000).addingTimeInterval(-shift)
        let remaining = max(0, min(accessUntil, staleAt).timeIntervalSince(receivedAt))
        return PlusVerifiedEntitlement(plan: plan, status: status, accessUntilDate: accessUntil,
            authorityStaleAt: staleAt, serverEvaluatedAt: evaluated.addingTimeInterval(-shift),
            monotonicDeadline: receivedInstant.advanced(by: .seconds(remaining)))
    }
}

/// The purchase entitlement state. Even a server-confirmed purchase is not a
/// sponsorship for any particular window and must never delete existing data.
enum PlusEntitlementState: Equatable, Sendable {
    case disabled
    case checking
    case inactive
    case serverConfirmed(PlusVerifiedEntitlement)
    case indeterminate(lastServerConfirmed: PlusVerifiedEntitlement?)

    var lastServerConfirmed: PlusVerifiedEntitlement? {
        switch self {
        case let .serverConfirmed(entitlement): entitlement
        case let .indeterminate(lastServerConfirmed): lastServerConfirmed
        case .disabled, .checking, .inactive: nil
        }
    }

    var grantsPlus: Bool {
        switch self {
        case let .serverConfirmed(entitlement):
            return entitlement.isUsable()
        case .disabled, .checking, .inactive, .indeterminate:
            return false
        }
    }
    /// Personal UI/access may use the existing bounded fallback. This does
    /// not turn an offline cache into a new server confirmation or purchase.
    var permitsPersonalPlus: Bool { lastServerConfirmed?.isUsable() == true }

    /// 11/16: 「購入状況を確認できません」 only here: no usable server answer
    /// could be had (no connection, no answer, a broken signature). An ended
    /// Plus (`.inactive`) and the first check (`.checking`) are not this.
    var cannotBeConfirmed: Bool {
        if case .indeterminate = self { return !permitsPersonalPlus }
        return false
    }
}

enum PlusProductAvailability: Equatable, Sendable {
    case disabled
    case loading
    case available
    case unavailable
}

enum PlusPurchaseOutcome: Equatable, Sendable {
    case purchased
    case denied
    case awaitingServerConfirmation
    case pending
    case cancelled
    case unavailable
    case verificationFailed
    case failed
}

enum PlusRestoreOutcome: Equatable, Sendable {
    case entitlementFound
    case nothingToRestore
    case indeterminate
    case unavailable
    case failed
}

/// Records every verified event for an expected product, including renewal,
/// revocation, upgrade and unsupported ownership. The server validates and
/// records the signed transaction idempotently; recording alone never grants
/// or withdraws the account entitlement.
struct PlusVerifiedTransactionEvent: Sendable {
    let transaction: Transaction
    /// The compact Apple-signed JWS from VerificationResult. The unsigned
    /// Transaction JSON representation is never an acceptable substitute.
    let signedTransactionInfo: String
}

typealias PlusVerifiedTransactionEventRecorder = @Sendable (
    _ event: PlusVerifiedTransactionEvent,
    _ billingAccountID: BillingAccountID
) async throws -> BillingTransactionRecordAcknowledgement

typealias PlusAuthoritativeEntitlementFetcher = @Sendable () async throws
    -> BillingAuthoritativeEntitlement

private enum PlusPurchaseRecordingFailure: Error {
    case invalidAcknowledgement
}

/// 11/21: Apple's Ask to Buy waiting, kept across launches. Presentation
/// guard only: it never grants Plus, and it ends by itself after 24 hours,
/// so it can never lock the buy button. A later approval still arrives as
/// a transaction (`Transaction.updates`) and is recorded as usual.
struct PlusAskToBuyPendingRecord: Codable, Equatable, Sendable {
    static let lifetime: TimeInterval = 24 * 60 * 60

    let productID: String
    let since: Date

    /// A clock moved back before `since` also ends it (never a longer wait).
    static func isCurrent(since: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(since)
        return age.isFinite && age >= 0 && age < lifetime
    }

    /// App-only, device-only Keychain item, as the authority cache. A read or
    /// write failure only loses the guard (the button is offered as before).
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "jp.nekowidget.billing.ask-to-buy-pending.v1.host",
         kSecAttrAccount: "primary", kSecAttrSynchronizable: kCFBooleanFalse as Any]
    }

    static func load() -> Self? {
        var request = query
        request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, data.count <= 1_024 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let attributes: [CFString: Any] = [kSecValueData: data,
                                           kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(Self.query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = Self.query; attributes.forEach { item[$0.key] = $0.value }
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func clear() { SecItemDelete(query as CFDictionary) }
}

@MainActor
final class PlusPurchaseStore: ObservableObject {
    /// One live observer and one transaction recorder for the production app.
    static let productionShared = PlusPurchaseStore()
    @Published private(set) var products: [Product] = []
    @Published private(set) var productAvailability: PlusProductAvailability
    /// Changes when a catalog is invalidated or replaced; never grants access.
    @Published private(set) var productCatalogRevision: UInt64 = 0
    @Published private(set) var entitlementState: PlusEntitlementState {
        didSet {
            let access = MembershipAccessContext(entitlement: entitlementState)
            membershipActions.update(enforcementEnabled: access.enforcementEnabled, personal: access.personal)
            scheduleAuthorityExpiry()
        }
    }
    /// Updated synchronously with authority, independent of View lifetimes.
    let membershipActions = MembershipActionAccess(enforcementEnabled: MembershipAccessContext.enforcementConfigured)
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    /// 11/21: kept across launches (`PlusAskToBuyPendingRecord`), so the
    /// buy button stays off while Apple's Ask to Buy waits. Cleared by the
    /// matching transaction, or after `PlusAskToBuyPendingRecord.lifetime`
    /// (a declined or lapsed request sends nothing).
    @Published private(set) var pendingProductID: String? {
        didSet { if pendingProductID != oldValue { persistPendingAskToBuy() } }
    }
    private var pendingAskToBuySince: Date?
    @Published private(set) var awaitingServerConfirmation = false
    /// Presentation eligibility only; this never grants an entitlement.
    @Published private(set) var canStartNewPurchase = false
    @Published private(set) var hasBillingIssue = false
    /// Presentation only (11/9): StoreKit's auto-renewal and end date, so a
    /// cancelled member sees until when Plus lasts. Never grants or withdraws
    /// access; nil when StoreKit has no current Plus subscription to describe.
    @Published private(set) var renewal: PlusRenewalSnapshot?
    @Published private(set) var workHistory: PlusWorkHistory?
    private var workHistoryGeneration: UInt64 = 0
    private var authorityExpiryTask: Task<Void, Never>?

    private struct EntitlementScan {
        var events: [PlusVerifiedTransactionEvent] = []
        var encounteredUnverifiedOrUnsupported = false
    }

    enum ServerAuthorityRefresh: Equatable {
        case confirmed
        case denied
        case indeterminate
    }

    private let configuration: PlusPurchaseConfiguration
    private let recordVerifiedTransactionEvent: PlusVerifiedTransactionEventRecorder?
    private let fetchAuthoritativeEntitlement: PlusAuthoritativeEntitlementFetcher?
    private var transactionUpdatesTask: Task<Void, Never>?
    private var storefrontUpdatesTask: Task<Void, Never>?
    /// 11/16: cancelling, undoing it, and the end date change no transaction.
    private var subscriptionStatusUpdatesTask: Task<Void, Never>?
    private var productLoadGeneration: UInt64 = 0
    private var productStorefrontID: String?
    private var hasStarted = false
    private var startTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var reconciliationTask: Task<Void, Never>?
    /// The few re-checks after a purchase the server has not confirmed yet.
    private var serverConfirmationRecheckTask: Task<Void, Never>?
    /// 10 minutes after a purchase the server had not confirmed yet.
    private var serverConfirmationDeadline: Date?
    var confirmationNow: () -> Date = Date.init
    private var authorityAllowsNewPurchase = false
    private var purchaseEligibilityGeneration: UInt64 = 0
    private var usesLiveCache = false
    private var purchaseCache: PlusPurchaseCache?
    private var cacheContext: PlusCacheContext?
    private var authorityGeneration: UInt64 = 0

    init(
        configuration: PlusPurchaseConfiguration = .current,
        recordVerifiedTransactionEvent: PlusVerifiedTransactionEventRecorder? = nil,
        fetchAuthoritativeEntitlement: PlusAuthoritativeEntitlementFetcher? = nil
    ) {
        self.configuration = configuration
        if recordVerifiedTransactionEvent == nil,
           fetchAuthoritativeEntitlement == nil,
           let liveSession = PlusBillingSession.configured(
               purchaseConfiguration: configuration
           ) {
            usesLiveCache = true
            self.recordVerifiedTransactionEvent = { event, billingAccountID in
                try await liveSession.recordVerifiedTransactionEvent(
                    event,
                    billingAccountID: billingAccountID
                )
            }
            self.fetchAuthoritativeEntitlement = {
                try await liveSession.fetchAuthoritativeEntitlement()
            }
        } else {
            self.recordVerifiedTransactionEvent = recordVerifiedTransactionEvent
            self.fetchAuthoritativeEntitlement = fetchAuthoritativeEntitlement
        }
        if configuration.isEnabled {
            productAvailability = .loading
            entitlementState = .checking
        } else {
            productAvailability = .disabled
            entitlementState = .disabled
        }
    }

    deinit {
        transactionUpdatesTask?.cancel()
        storefrontUpdatesTask?.cancel()
        subscriptionStatusUpdatesTask?.cancel()
        authorityExpiryTask?.cancel()
        serverConfirmationRecheckTask?.cancel()
    }

    /// Refresh at the existing signed deadline even if the app stays foreground.
    /// A failed refresh never extends that deadline or makes a new purchase eligible.
    private func scheduleAuthorityExpiry() {
        authorityExpiryTask?.cancel()
        guard let expiry = entitlementState.lastServerConfirmed?.expirationDate,
              expiry > .now else { return }
        authorityExpiryTask = Task { @MainActor [weak self] in
            // 1115v: automatic even when a tap started it.
            await SharingPersonAction.automatic {
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                await self.refreshAfterForegroundEntry()
            }
        }
    }

    func start() async {
        if let startTask { await startTask.value; return }
        guard !hasStarted else { return }
        hasStarted = true
        let task = Task { await self.performStart() }
        startTask = task
        await task.value
        startTask = nil
    }

    private func performStart() async {

        guard configuration.isEnabled else {
            productAvailability = .disabled
            entitlementState = .disabled
            return
        }
        guard configuration.isConfigured else {
            productAvailability = .unavailable
            entitlementState = .indeterminate(lastServerConfirmed: nil)
            return
        }

        restorePendingAskToBuy()
        startTransactionUpdatesListener()
        startStorefrontUpdatesListener()
        startSubscriptionStatusUpdatesListener()
        await refreshWorkHistory()
        await reconcileCurrentEntitlements()
        await refreshRenewal()
        await loadProducts()
    }

    /// Reconciles time-sensitive subscription state after foreground entry.
    /// This remains a no-op while the source-controlled storefront flag is off.
    func refreshAfterForegroundEntry() async {
        await start()
        guard configuration.isConfigured else { return }
        if let refreshTask { await refreshTask.value; return }
        let task = Task { await self.performRefresh() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    /// A background wake never purchases, restores, or invents a grace period.
    /// Only a validated server response replaces the Widget's finite grant.
    func refreshWidgetAuthorityInBackground() async {
        guard configuration.isConfigured, !Task.isCancelled,
              !isPurchasing, !isRestoring else { return }
        let result = await refreshServerAuthority()
        guard !Task.isCancelled else { return }
        switch result {
        case .confirmed, .denied:
            try? PersonalWidgetMembershipStore.publish(
                MembershipAccessContext(entitlement: entitlementState).personal)
        case .indeterminate:
            break // Keep the existing exact deadline; never extend it offline.
        }
    }

    private func performRefresh() async {
        await refreshWorkHistory()
        await reconcileCurrentEntitlements()
        await refreshRenewal()
        await loadProducts()
    }

    /// Reads whether the current Plus subscription renews, for the words on
    /// screen only. Runs with every launch/foreground/Settings refresh, which
    /// includes returning from Apple's subscription management sheet.
    /// A failed read keeps the last answer; it never changes entitlementState.
    private func refreshRenewal() async {
        guard configuration.isConfigured else { renewal = nil; return }
        var groupIDs = Set<String>()
        for await result in Transaction.currentEntitlements {
            if case let .verified(transaction) = result, isEligibleStoreKitTransaction(transaction),
               let groupID = transaction.subscriptionGroupID {
                groupIDs.insert(groupID)
            }
        }
        var snapshots: [PlusRenewalSnapshot] = []
        for groupID in groupIDs.sorted() {
            guard let statuses = try? await Product.SubscriptionInfo.status(for: groupID) else { return }
            for status in statuses {
                guard case let .verified(transaction) = status.transaction,
                      isEligibleStoreKitTransaction(transaction),
                      case let .verified(renewalInfo) = status.renewalInfo else { continue }
                snapshots.append(PlusRenewalSnapshot(willAutoRenew: renewalInfo.willAutoRenew,
                    expirationDate: transaction.expirationDate,
                    trialEndsAt: Self.isFreeTrial(transaction) ? transaction.expirationDate : nil,
                    productID: transaction.productID))
            }
        }
        let latest = PlusRenewalSnapshot.combined(snapshots)
        if renewal != latest { renewal = latest }
    }

    private static func isFreeTrial(_ transaction: Transaction) -> Bool {
        if #available(iOS 17.2, *) { return transaction.offer?.paymentMode == .freeTrial }
        // This payload belongs to a transaction already verified by StoreKit.
        // Unlike today's product offer, it describes this actual purchase.
        let payload = try? JSONSerialization.jsonObject(with: transaction.jsonRepresentation) as? [String: Any]
        return payload?["offerDiscountType"] as? String == "FREE_TRIAL"
    }

    private func refreshWorkHistory() async {
        guard configuration.isConfigured else { workHistory = nil; return }
        workHistoryGeneration &+= 1
        let generation = workHistoryGeneration
        var periods: [PlusWorkHistory.Period] = []
        var complete = true
        // StoreKit supplies its signed on-device history offline too. Scanning
        // it again after reinstall/restore needs no app-local earned flags.
        for await result in Transaction.all {
            guard !Task.isCancelled, generation == workHistoryGeneration else { return }
            switch result {
            case let .verified(transaction):
                guard configuration.plan(for: transaction.productID) != nil,
                      transaction.productType == .autoRenewable,
                      let end = transaction.expirationDate else { continue }
                periods.append(.init(originalID: transaction.originalID,
                    start: transaction.purchaseDate, end: end,
                    purchased: transaction.ownershipType == .purchased,
                    revoked: transaction.revocationDate != nil, upgraded: transaction.isUpgraded))
            case .unverified: complete = false
            }
        }
        guard !Task.isCancelled, generation == workHistoryGeneration else { return }
        workHistory = PlusWorkHistory(periods: periods, complete: complete)
    }

    /// Fetch a fresh offer when its sheet is opened. This does not purchase,
    /// restore, prepare an account, or change subscription authority.
    func refreshProductsForOffer() async {
        await start()
        guard configuration.isConfigured else { return }
        await loadProducts()
    }

    /// 11/16: the words only (whether Plus renews, its end, the price), read
    /// again from StoreKit on this iPhone when Settings opens and on every
    /// coming to the front, even when the billing check is skipped there.
    /// No billing call; never grants, withdraws or offers anything.
    func refreshForDisplay() async {
        await start()
        guard configuration.isConfigured else { return }
        await refreshRenewal()
        // A catalog from another storefront is read again (11/16: ¥980 on
        // Apple's screen beside a price in dollars in the app).
        let storefrontID = await Storefront.current?.id
        if productAvailability != .loading, !isPurchasing, storefrontID != productStorefrontID {
            await loadProducts()
        }
    }

    func stop() {
        authorityExpiryTask?.cancel()
        startTask?.cancel()
        refreshTask?.cancel()
        reconciliationTask?.cancel()
        serverConfirmationRecheckTask?.cancel()
        serverConfirmationRecheckTask = nil
        serverConfirmationDeadline = nil
        transactionUpdatesTask?.cancel()
        transactionUpdatesTask = nil
        storefrontUpdatesTask?.cancel()
        storefrontUpdatesTask = nil
        subscriptionStatusUpdatesTask?.cancel()
        subscriptionStatusUpdatesTask = nil
        productLoadGeneration &+= 1
        products = []
        productStorefrontID = nil
        productCatalogRevision &+= 1
        workHistoryGeneration &+= 1
        workHistory = nil
        hasStarted = false
    }

    /// A failed explicit account preparation cannot retain an older scan's
    /// permission to offer a new purchase. This never removes a current grant.
    func requirePurchaseVerification() {
        purchaseEligibilityGeneration &+= 1
        canStartNewPurchase = false
        if !entitlementState.grantsPlus { markServerConfirmationIndeterminate() }
    }

    /// The live offer must obtain a stable independent BillingAccountID first.
    /// Internal previews never call this method; source-controlled gates stay off.
    func purchase(
        _ plan: PlusProductPlan,
        billingAccountID: BillingAccountID,
        expectedCatalogRevision: UInt64
    ) async -> PlusPurchaseOutcome {
        guard configuration.isConfigured,
              recordVerifiedTransactionEvent != nil,
              fetchAuthoritativeEntitlement != nil,
              !isPurchasing,
              !isRestoring,
              !entitlementState.grantsPlus,
              canStartNewPurchase,
              !awaitingServerConfirmation,
              pendingProductID == nil,
              productAvailability == .available,
              productCatalogRevision == expectedCatalogRevision,
              let productID = configuration.productID(for: plan),
              let product = products.first(where: { $0.id == productID })
        else { return .unavailable }

        isPurchasing = true
        purchaseEligibilityGeneration &+= 1
        let eligibilityGeneration = purchaseEligibilityGeneration
        canStartNewPurchase = false
        defer { isPurchasing = false }

        do {
            // Account preparation can suspend after the offer was displayed.
            // Never use a Product from a storefront that changed in that gap.
            let currentStorefrontID = await Storefront.current?.id
            guard currentStorefrontID != nil,
                  currentStorefrontID == productStorefrontID,
                  productCatalogRevision == expectedCatalogRevision,
                  purchaseEligibilityGeneration == eligibilityGeneration,
                  !entitlementState.grantsPlus, !awaitingServerConfirmation,
                  pendingProductID == nil, !isRestoring else {
                return .unavailable
            }
            let result = try await product.purchase(options: [
                .appAccountToken(billingAccountID.rawValue)
            ])
            switch result {
            case let .success(verification):
                switch verification {
                case let .verified(transaction):
                    guard isEligibleStoreKitTransaction(transaction),
                          transaction.appAccountToken == billingAccountID.rawValue
                    else {
                        entitlementState = .indeterminate(
                            lastServerConfirmed: entitlementState.lastServerConfirmed
                        )
                        return .verificationFailed
                    }
                    if Self.isFreeTrial(transaction) { UsageCounter.shared.countFirstTime(.trialVerified) }
                    await refreshWorkHistory()
                    await refreshRenewal()
                    do {
                        try await recordVerifiedTransactionEvent(
                            PlusVerifiedTransactionEvent(
                                transaction: transaction,
                                signedTransactionInfo: verification.jwsRepresentation
                            ),
                            billingAccountID
                        )
                        let recordedAt = confirmationNow()
                        await transaction.finish()
                        pendingProductID = nil
                        return await confirmRecordedPurchase(recordedAt: recordedAt)
                    } catch {
                        recheckServerConfirmationAfterPurchase(recordedAt: confirmationNow())
                        markServerConfirmationIndeterminate()
                        return .awaitingServerConfirmation
                    }
                case .unverified:
                    entitlementState = .indeterminate(
                        lastServerConfirmed: entitlementState.lastServerConfirmed
                    )
                    return .verificationFailed
                }
            case .pending:
                pendingProductID = product.id
                return .pending
            case .userCancelled:
                await reconcileCurrentEntitlements()
                return .cancelled
            @unknown default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    /// StoreKit's verified event has already been recorded and finished.
    func confirmRecordedPurchase(recordedAt: Date) async -> PlusPurchaseOutcome {
        recheckServerConfirmationAfterPurchase(recordedAt: recordedAt)
        switch await refreshServerAuthority() {
        case .confirmed:
            return .purchased
        case .denied:
            return .denied
        case .indeterminate:
            // Another read may have resolved the purchase while this one was in flight.
            if !awaitingServerConfirmation { return entitlementState.grantsPlus ? .purchased : .denied }
            return .awaitingServerConfirmation
        }
    }

    /// 11/15 (TestFlight 378): just after a purchase the server's first answer
    /// may not be Plus yet (it reads Apple's subscription status as the
    /// transaction arrives; that time it took about 4 minutes), and nothing
    /// asked again until 「購入を復元」. Ask again by itself, as 「購入を復元」's
    /// re-check does: the signed transaction is sent again (the server reads
    /// Apple's status again) and only the server's answer may grant Plus.
    /// Nothing is bought, restored or extended here. First these three tries,
    /// then every 30 s until 10 minutes after the purchase, only while the
    /// app is in front and wherever the person is (the Plus screen may be
    /// closed). In the background it stops; coming back resumes it
    /// (`resumeServerConfirmationRechecksIfDue`). After that the screen keeps
    /// 「購入を復元」 right under its line.
    ///
    /// 1115q: the billing relay allows 10 calls a minute (transactions and
    /// entitlements apart), so three tries in the first minute (5, 20, 45 s)
    /// and an automatic try only while the last 60 s hold at most 4 of each
    /// (`PlusConfirmationSchedule`); a 429 pauses them at least a minute.
    static let serverConfirmationRecheckDelays = PlusConfirmationSchedule.firstMinuteDelays
    static let serverConfirmationFollowUpInterval = PlusConfirmationSchedule.followUpInterval
    static let serverConfirmationWindow = PlusConfirmationSchedule.window

    /// 1115v: the gate every billing call passes at the send (unmarked:
    /// automatic). Kept so checks can drive the store's own entrances.
    var billingBudget = BillingCallBudget.shared
    /// Verified StoreKit events the gate held back: sent when it opens, never
    /// finished before the relay took them (StoreKit also hands unfinished
    /// ones back at the next launch).
    private var deferredUpdates: [VerificationResult<Transaction>] = []
    /// An automatic authority read the gate held back (a deadline, the
    /// Widget's background pass): read once when the gate opens.
    private var deferredAuthorityRead = false
    /// 11/16: a check that ended without an answer about Plus (held at the
    /// gate, no connection, the relay's minute full, a server error): the
    /// whole check runs once more, by itself, when the gate opens.
    private var deferredReconcile = false
    private var deferredBillingTask: Task<Void, Never>?

    /// 11/16: a failure that says nothing about Plus. The last server answer
    /// stays (never extended), and the check is tried once more by itself.
    static func isTransientBillingFailure(_ error: Error) -> Bool {
        if error is BillingCallDeferred { return true }
        switch error {
        case BillingClientError.transportUnavailable: return true
        case BillingClientError.requestRejected(let status, _): return status == 429 || status >= 500
        default: return false
        }
    }

    /// An automatic billing check fits: not paused after a 429, and each
    /// kind of call has room for one more automatic call.
    func allowsAutomaticBillingCheck(at now: Date = Date()) -> Bool {
        billingBudget.nextAutomatic(.transaction, at: now) == nil
            && billingBudget.nextAutomatic(.entitlement, at: now) == nil
            && PlusConfirmationSchedule.allowsAutomaticCheck(
                transactions: billingBudget.automaticCalls(.transaction, at: now),
                entitlements: billingBudget.automaticCalls(.entitlement, at: now))
    }

    /// A 429 from the billing relay: automatic calls wait at least a minute
    /// from when it came back.
    private func noteBillingFailure(_ error: Error) {
        if case .requestRejected(429, _)? = error as? BillingClientError {
            billingBudget.noteRateLimited(at: Date())
        }
    }

    /// Held-back work is retried once the gate opens: the held StoreKit
    /// events (until each is taken), and a held authority read once.
    private func scheduleDeferredBillingWork() {
        guard deferredBillingTask == nil else { return }
        deferredBillingTask = Task { @MainActor [weak self] in
            // 1115v: automatic even when a tap started it.
            await SharingPersonAction.automatic {
                while !Task.isCancelled {
                    guard let store = self,
                          !store.deferredUpdates.isEmpty || store.deferredAuthorityRead || store.deferredReconcile
                    else { break }
                    let now = Date()
                    let opens = [store.billingBudget.nextAutomatic(.transaction, at: now),
                                 store.billingBudget.nextAutomatic(.entitlement, at: now)].compactMap { $0 }.max()
                    let wait = max(1, opens.map { $0.timeIntervalSince(now) } ?? 1)
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    guard !Task.isCancelled else { return }
                    let updates = store.deferredUpdates
                    store.deferredUpdates.removeAll()
                    for update in updates { await store.handleTransactionUpdate(update) }
                    if store.deferredReconcile {
                        // Once: a failure inside this pass is not held again.
                        store.deferredReconcile = false
                        store.deferredAuthorityRead = false
                        store.retriesDeferredAuthorityRead = false
                        if !store.isPurchasing, !store.isRestoring { await store.reconcileCurrentEntitlements() }
                        store.retriesDeferredAuthorityRead = true
                    }
                    if store.deferredAuthorityRead {
                        store.deferredAuthorityRead = false
                        store.retriesDeferredAuthorityRead = false
                        _ = await store.refreshServerAuthority()
                        store.retriesDeferredAuthorityRead = true
                    }
                }
                self?.deferredBillingTask = nil
            }
        }
    }
    /// The one retry of a held authority read is not held again into a loop.
    private var retriesDeferredAuthorityRead = true

    /// Coming to the front (1115q): the usual refresh, unless this minute's
    /// billing calls are already near the relay's limit (a burst of openings).
    func refreshOnForegroundEntry() async {
        // 11/16: the words are read again either way (no billing call).
        guard allowsAutomaticBillingCheck() else {
            await refreshForDisplay()
            // 11/20: the first answer is still due (just after launch): it is
            // read once the gate opens, not at the next coming to the front.
            if configuration.isConfigured, entitlementState == .checking {
                deferredReconcile = true
                scheduleDeferredBillingWork()
            }
            return
        }
        await refreshAfterForegroundEntry()
    }

    private func recheckServerConfirmationAfterPurchase(recordedAt: Date) {
        authorityGeneration &+= 1
        awaitingServerConfirmation = true
        serverConfirmationDeadline = recordedAt.addingTimeInterval(Self.serverConfirmationWindow)
        runServerConfirmationRechecks(first: Self.serverConfirmationRecheckDelays)
    }

    /// Called when the app comes to the front (its own refresh there is the
    /// one immediate check). Continues the remaining time; never a second loop.
    func resumeServerConfirmationRechecksIfDue() {
        guard serverConfirmationRecheckTask == nil, serverConfirmationDeadline != nil,
              awaitingServerConfirmation, !entitlementState.grantsPlus else { return }
        runServerConfirmationRechecks(first: [])
    }

    private var isInFront: Bool {
#if canImport(UIKit)
        UIApplication.shared.applicationState == .active
#else
        true
#endif
    }

    /// The one recheck loop: starting it again replaces the running one.
    private func runServerConfirmationRechecks(first: [Duration]) {
        serverConfirmationRecheckTask?.cancel()
        serverConfirmationRecheckTask = Task { @MainActor [weak self] in
            // 1115v: automatic even when a tap started it.
            await SharingPersonAction.automatic {
                var delays = first
                while true {
                    let delay = delays.isEmpty ? Self.serverConfirmationFollowUpInterval : delays.removeFirst()
                    guard let deadline = self?.serverConfirmationDeadline, let now = self?.confirmationNow() else { return }
                    let remaining = deadline.timeIntervalSince(now)
                    // Wake at the deadline. If billing is busy then, keep its normal cadence.
                    let wait = remaining > 0 ? min(delay, .seconds(remaining)) : delay
                    do { try await Task.sleep(for: wait) } catch { return }
                    guard let store = self, !Task.isCancelled else { return }
                    guard !store.entitlementState.grantsPlus else {
                        store.finishServerConfirmationRechecks(); return
                    }
                    // In the background: stop here; coming back to the front resumes.
                    guard store.isInFront else { store.serverConfirmationRecheckTask = nil; return }
                    // The person's own purchase or restore is running: it reads
                    // the same answer, so this pass waits for the next try. Near
                    // the billing relay's limit, this try is skipped too (1115q).
                    guard !store.isPurchasing, !store.isRestoring,
                          store.allowsAutomaticBillingCheck() else { continue }
                    // Make one last eligible read at or after the deadline. A
                    // denial seen before it cannot settle the purchase.
                    let finalCheck = store.confirmationNow() >= deadline
                    await store.refreshAfterForegroundEntry()
                    guard !Task.isCancelled else { return }
                    if finalCheck || !store.awaitingServerConfirmation { store.finishServerConfirmationRechecks(); return }
                }
            }
        }
    }

    private func endPurchaseConfirmation() {
        awaitingServerConfirmation = false
        serverConfirmationRecheckTask?.cancel()
        finishServerConfirmationRechecks()
    }

    private func finishServerConfirmationRechecks() {
        serverConfirmationRecheckTask = nil
        serverConfirmationDeadline = nil
    }

    /// AppStore.sync can show Apple Account authentication. Call this only
    /// from an explicit future "購入を復元" action, never at launch. This scan
    /// may resume the billing credential already registered on this exact
    /// installation; it intentionally cannot claim an older account after a
    /// reinstall or on another iPhone until a dedicated recovery protocol is
    /// implemented.
    func restorePurchases() async -> PlusRestoreOutcome {
        guard configuration.isConfigured,
              recordVerifiedTransactionEvent != nil,
              fetchAuthoritativeEntitlement != nil,
              !isPurchasing,
              !isRestoring
        else { return .unavailable }

        isRestoring = true
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
        } catch {
            // Apple authentication/transport failure does not make a recent
            // server status invalid. It also cannot manufacture a grant: a
            // missing old-account credential stays indeterminate.
            switch await refreshServerAuthority() {
            case .confirmed:
                return .entitlementFound
            case .denied:
                return .nothingToRestore
            case .indeterminate:
                return .failed
            }
        }
        await refreshWorkHistory()
        await reconcileCurrentEntitlements()
        await refreshRenewal()
        switch entitlementState {
        case .serverConfirmed:
            return .entitlementFound
        case .inactive:
            return .nothingToRestore
        case .indeterminate, .checking:
            return .indeterminate
        case .disabled:
            return .unavailable
        }
    }

    private func loadProducts() async {
        productLoadGeneration &+= 1
        let generation = productLoadGeneration
        products = []
        productStorefrontID = nil
        productAvailability = .loading
        productCatalogRevision &+= 1
        do {
            let storefrontID = await Storefront.current?.id
            let fetched = try await Product.products(for: configuration.productIDs)
            let currentStorefrontID = await Storefront.current?.id
            guard generation == productLoadGeneration, !Task.isCancelled else { return }
            guard let storefrontID, storefrontID == currentStorefrontID else {
                productAvailability = .unavailable
                productCatalogRevision &+= 1
                return
            }
            let expectedIDs = Set(configuration.productIDs)
            let eligible = fetched.filter {
                expectedIDs.contains($0.id) && $0.type == .autoRenewable
            }
            guard Set(eligible.map(\.id)) == expectedIDs else {
                products = []
                productAvailability = .unavailable
                productCatalogRevision &+= 1
                return
            }
            products = eligible.sorted { lhs, rhs in
                let left = configuration.plan(for: lhs.id)?.sortOrder ?? .max
                let right = configuration.plan(for: rhs.id)?.sortOrder ?? .max
                return left < right
            }
            productAvailability = .available
            productStorefrontID = storefrontID
            productCatalogRevision &+= 1
        } catch {
            guard generation == productLoadGeneration, !Task.isCancelled else { return }
            products = []
            productAvailability = .unavailable
            productCatalogRevision &+= 1
        }
    }

    private func startStorefrontUpdatesListener() {
        guard storefrontUpdatesTask == nil else { return }
        storefrontUpdatesTask = Task { @MainActor [weak self] in
            // 1115v: automatic even when a tap started it.
            await SharingPersonAction.automatic {
                for await _ in Storefront.updates {
                    guard !Task.isCancelled else { return }
                    self?.workHistoryGeneration &+= 1
                    self?.workHistory = nil
                    await self?.refreshWorkHistory()
                    await self?.loadProducts()
                }
            }
        }
    }

    /// 11/16 (TestFlight 384): undoing a cancellation in Apple's screen is no
    /// new transaction, and Settings kept 「Plus（11月16日まで）」 until the
    /// app was closed. StoreKit's subscription status updates re-read the
    /// words. Only an ended or revoked status asks the server, once, as an
    /// automatic call through the billing gate.
    private func startSubscriptionStatusUpdatesListener() {
        guard subscriptionStatusUpdatesTask == nil else { return }
        subscriptionStatusUpdatesTask = Task { @MainActor [weak self] in
            await SharingPersonAction.automatic {
                for await status in Product.SubscriptionInfo.Status.updates {
                    guard !Task.isCancelled, let store = self else { return }
                    guard case let .verified(transaction) = status.transaction,
                          store.configuration.plan(for: transaction.productID) != nil else { continue }
                    await store.refreshRenewal()
                    if status.state == .expired || status.state == .revoked,
                       store.entitlementState.permitsPersonalPlus {
                        await store.refreshOnForegroundEntry()
                    }
                }
            }
        }
    }

    private func startTransactionUpdatesListener() {
        guard transactionUpdatesTask == nil else { return }
        transactionUpdatesTask = Task { @MainActor [weak self] in
            // 1115v: automatic even when a tap started it.
            await SharingPersonAction.automatic {
                for await update in Transaction.updates {
                    guard !Task.isCancelled else { return }
                    // Withdraw stale historical rights before the server round trip.
                    self?.workHistoryGeneration &+= 1
                    self?.workHistory = nil
                    await self?.refreshWorkHistory()
                    await self?.handleTransactionUpdate(update)
                    await self?.refreshRenewal()
                }
            }
        }
    }

    private func handleTransactionUpdate(
        _ result: VerificationResult<Transaction>
    ) async {
        switch result {
        case let .verified(transaction):
            guard configuration.plan(for: transaction.productID) != nil else { return }
            authorityGeneration &+= 1
            if !isEligibleStoreKitTransaction(transaction) { discardCachedAuthority() }
            purchaseEligibilityGeneration &+= 1
            canStartNewPurchase = false
            guard let billingToken = transaction.appAccountToken,
                  recordVerifiedTransactionEvent != nil,
                  fetchAuthoritativeEntitlement != nil
            else {
                entitlementState = .indeterminate(
                    lastServerConfirmed: entitlementState.lastServerConfirmed
                )
                return
            }
            do {
                // Non-entitling verified events must also reach the server so
                // refunds/upgrades withdraw access and family sharing is denied.
                try await recordVerifiedTransactionEvent(
                    PlusVerifiedTransactionEvent(
                        transaction: transaction,
                        signedTransactionInfo: result.jwsRepresentation
                    ),
                    BillingAccountID(rawValue: billingToken)
                )
                await transaction.finish()
                if pendingProductID == transaction.productID {
                    if isEligibleStoreKitTransaction(transaction), Self.isFreeTrial(transaction) {
                        UsageCounter.shared.countFirstTime(.trialVerified)
                    }
                    pendingProductID = nil
                }
                _ = await refreshServerAuthority()
            } catch is BillingCallDeferred {
                // 1115v: held back at the gate, not sent: kept unfinished and
                // sent when the gate opens. Meanwhile nothing is extended.
                if !deferredUpdates.contains(where: {
                    if case let .verified(held) = $0 { return held.id == transaction.id }
                    return false
                }) { deferredUpdates.append(result) }
                markServerConfirmationIndeterminate()
                scheduleDeferredBillingWork()
            } catch {
                markServerConfirmationIndeterminate()
            }
        case let .unverified(transaction, _):
            guard configuration.plan(for: transaction.productID) != nil else { return }
            authorityGeneration &+= 1
            discardCachedAuthority()
            purchaseEligibilityGeneration &+= 1
            canStartNewPurchase = false
            entitlementState = .indeterminate(
                lastServerConfirmed: entitlementState.lastServerConfirmed
            )
        }
    }

    private func reconcileCurrentEntitlements() async {
        if let reconciliationTask { await reconciliationTask.value; return }
        let task = Task { await self.performCurrentEntitlementReconciliation() }
        reconciliationTask = task
        await task.value
        reconciliationTask = nil
    }

    private func performCurrentEntitlementReconciliation() async {
        canStartNewPurchase = false
        expirePendingAskToBuyIfDue()
        let eligibilityGeneration = purchaseEligibilityGeneration
        let scan = await scanCurrentEntitlements()

        guard !scan.encounteredUnverifiedOrUnsupported else {
            discardCachedAuthority()
            markServerConfirmationIndeterminate()
            return
        }
        guard scan.events.isEmpty || recordVerifiedTransactionEvent != nil else {
            markServerConfirmationIndeterminate()
            return
        }

        // Establish the CURRENT signed StoreKit environment/account first.
        // Then unlock from the bounded cache before any POST or authority GET.
        // Do not guess Sandbox from a receipt filename or silently bootstrap.
        restoreCachedAuthority(from: scan.events)

        do {
            for event in scan.events {
                let transaction = event.transaction
                guard let billingToken = transaction.appAccountToken else {
                    markServerConfirmationIndeterminate()
                    return
                }
                try await recordVerifiedTransactionEvent(
                    event,
                    BillingAccountID(rawValue: billingToken),
                    allowAcknowledgedReplay: !isRestoring && !isPurchasing
                        && pendingProductID == nil && !awaitingServerConfirmation
                )
                await transaction.finish()
                // An empty foreground/restore scan cannot resolve an Apple
                // pending purchase. Only an acknowledged matching event may
                // release the duplicate-purchase guard.
                if pendingProductID == transaction.productID {
                    pendingProductID = nil
                }
            }
            if scan.events.isEmpty, pendingProductID == nil,
               !awaitingServerConfirmation,
               await hasFreshLocalPurchaseEligibility() {
                guard purchaseEligibilityGeneration == eligibilityGeneration else { return }
                // A verified empty local history with fresh-account eligibility
                // is not a failed verification. All paid entry points may offer Plus.
                entitlementState = .inactive
                canStartNewPurchase = true
                return
            }
            _ = await refreshServerAuthority()
            guard scan.events.isEmpty, pendingProductID == nil,
                  !awaitingServerConfirmation, !entitlementState.grantsPlus,
                  purchaseEligibilityGeneration == eligibilityGeneration else { return }
            if authorityAllowsNewPurchase {
                canStartNewPurchase = true
            }
        } catch {
            // Do not fetch after a newer StoreKit event failed to reach the
            // server; that could revive an older, now-revoked status.
            markServerConfirmationIndeterminate()
            // 11/16: the whole check (the event first) once more by itself.
            if Self.isTransientBillingFailure(error), retriesDeferredAuthorityRead {
                deferredReconcile = true
                scheduleDeferredBillingWork()
            }
        }
    }

    @discardableResult
    func refreshServerAuthority() async -> ServerAuthorityRefresh {
        canStartNewPurchase = false
        authorityAllowsNewPurchase = false
        guard let fetchAuthoritativeEntitlement else {
            markServerConfirmationIndeterminate()
            return .indeterminate
        }
        // 1115v: the billing gate, at the send. Held back: nothing is sent and
        // nothing changes; an automatic read is tried once when it opens.
        guard billingBudget.admit(.entitlement, personAction: SharingAutoCallBudget.isPersonAction) else {
            if !SharingAutoCallBudget.isPersonAction, retriesDeferredAuthorityRead {
                deferredAuthorityRead = true
                scheduleDeferredBillingWork()
            } else if entitlementState == .checking {
                // 11/20: nothing reads again by itself (a tap at the iPhone's
                // limit, or the one held retry): never a 確認中 with no end.
                // The last known answer is kept; without one, 「購入を復元」.
                markServerConfirmationIndeterminate()
            }
            return .indeterminate
        }
        let expectedContext = cacheContext
        let generation = authorityGeneration
        do {
            // Validate again even for injected clients. Only this response,
            // never a transaction-recording acknowledgement, may grant Plus.
            let response = try await fetchAuthoritativeEntitlement()
            // A newer transaction/denial wins over an older suspended GET.
            guard generation == authorityGeneration else { return .indeterminate }
            let authority = try response.validated()
            if let expectedContext, cacheContext != expectedContext
                || hasKnownCacheIdentityChange(from: expectedContext, events: []) {
                discardCachedAuthority()
                throw BillingClientError.credentialChanged
            }
            if authority.status == .unconfirmed {
                authorityAllowsNewPurchase = !awaitingServerConfirmation && authority.productId == nil
                    && authority.accessUntilMs == nil && authority.authorityStaleAtMs == nil
                discardCachedAuthority()
                if authorityAllowsNewPurchase {
                    hasBillingIssue = false
                    entitlementState = .inactive
                    return .denied
                }
                markServerConfirmationIndeterminate()
                return .indeterminate
            }
            hasBillingIssue = authority.status == .billingRetry
            guard authority.status.grantsAccess else {
                return resolveServerDenial(status: authority.status)
            }
            guard authority.grantsPlus,
                  let productID = authority.productId,
                  let plan = configuration.plan(for: productID),
                  let accessUntilMs = authority.accessUntilMs,
                  let authorityStaleAtMs = authority.authorityStaleAtMs
            else { throw BillingClientError.invalidServerResponse }

            // 11/21: the validated answer in this iPhone's clock (a clock a
            // little behind no longer reads as "not Plus"). Never extended.
            let receivedAt = Date()
            guard let entitlement = PlusVerifiedEntitlement.received(
                plan: plan, status: authority.status,
                accessUntilMs: accessUntilMs, authorityStaleAtMs: authorityStaleAtMs,
                evaluatedAtMs: authority.evaluatedAtMs,
                receivedAt: receivedAt, receivedInstant: ContinuousClock.now
            ) else {
                // Beyond the bound: no answer about Plus, not a denial.
                markServerConfirmationIndeterminate()
                return .indeterminate
            }
            guard entitlement.isUsable() else {
                return resolveServerDenial(status: authority.status)
            }
            entitlementState = .serverConfirmed(entitlement)
            if var cache = purchaseCache, cache.context == expectedContext {
                cache.authority = PlusCachedAuthority(status: authority.status.rawValue, productID: productID,
                    accessUntil: entitlement.accessUntilDate, authorityStaleAt: entitlement.authorityStaleAt,
                    serverEvaluatedAt: entitlement.serverEvaluatedAt, receivedAt: receivedAt)
                purchaseCache = cache
                PlusAuthorityKeychainCache.save(cache)
            }
            endPurchaseConfirmation()
            return .confirmed
        } catch {
            noteBillingFailure(error)
            guard generation == authorityGeneration else { return .indeterminate }
            if usesLiveCache {
                switch error {
                case BillingClientError.transportUnavailable, BillingClientError.protectedDataUnavailable,
                     BillingClientError.keychainUnavailable, BillingClientError.localStateUnavailable: break
                // 11/16: a 429 (the relay's minute is full, e.g. two iPhones
                // on one Wi-Fi) says nothing about Plus either; it emptied the
                // last answer and Settings said 「購入状況を確認できません」.
                case BillingClientError.requestRejected(let status, _) where status >= 500 || status == 429: break
                default: discardCachedAuthority()
                }
            }
            markServerConfirmationIndeterminate()
            if Self.isTransientBillingFailure(error), retriesDeferredAuthorityRead {
                deferredAuthorityRead = true
                scheduleDeferredBillingWork()
            }
            return .indeterminate
        }
    }

    private func resolveServerDenial(status: BillingAuthoritativeEntitlementStatus) -> ServerAuthorityRefresh {
        discardCachedAuthority()
        let ended = status == .expired || status == .revoked
        // An ended subscription or an already unusable grant can describe
        // the old transaction while Apple and the server catch up.
        if ended || status.grantsAccess, awaitingServerConfirmation,
           let deadline = serverConfirmationDeadline, confirmationNow() < deadline {
            authorityAllowsNewPurchase = false
            return .indeterminate
        }
        authorityAllowsNewPurchase = ended
        endPurchaseConfirmation()
        entitlementState = .inactive
        return .denied
    }

    private func markServerConfirmationIndeterminate() {
        canStartNewPurchase = false
        entitlementState = .indeterminate(
            lastServerConfirmed: entitlementState.lastServerConfirmed
        )
    }

    /// 11/21: the Ask to Buy wait is written only by the live store; injected
    /// stores (checks) keep it in memory. Its start time is never renewed.
    private func persistPendingAskToBuy() {
        if let pendingProductID {
            let since = pendingAskToBuySince ?? Date()
            pendingAskToBuySince = since
            if usesLiveCache { PlusAskToBuyPendingRecord(productID: pendingProductID, since: since).save() }
        } else {
            pendingAskToBuySince = nil
            if usesLiveCache { PlusAskToBuyPendingRecord.clear() }
        }
    }

    /// At launch: a wait from the last run comes back with its first time.
    private func restorePendingAskToBuy() {
        guard usesLiveCache, pendingProductID == nil,
              let record = PlusAskToBuyPendingRecord.load() else { return }
        guard configuration.plan(for: record.productID) != nil,
              PlusAskToBuyPendingRecord.isCurrent(since: record.since, now: Date())
        else { PlusAskToBuyPendingRecord.clear(); return }
        pendingAskToBuySince = record.since
        pendingProductID = record.productID
    }

    /// A declined or unanswered request sends nothing; after the 24 hours
    /// the button may be offered again (eligibility is re-checked).
    private func expirePendingAskToBuyIfDue() {
        guard pendingProductID != nil, let since = pendingAskToBuySince,
              !PlusAskToBuyPendingRecord.isCurrent(since: since, now: Date()) else { return }
        pendingProductID = nil
    }

    private func currentCacheContext(environment: String) -> PlusCacheContext? {
        guard usesLiveCache, ["Sandbox", "Production"].contains(environment),
              let credential = try? BillingKeychainStore.load(),
              let checked = try? credential.validated(), checked.phase == .registered,
              let marker = try? BillingInstallationMarkerStore.loadExisting(),
              checked.installationMarker == marker.uuidString.lowercased(),
              let account = checked.billingAccountID, let key = checked.billingKeyID,
              let endpoint = BillingClientConfiguration.current.baseURL?.absoluteString
        else { return nil }
        return PlusCacheContext(billingAccountID: account, billingKeyID: key,
            installationMarker: checked.installationMarker, environment: environment, endpoint: endpoint)
    }

    private func restoreCachedAuthority(from events: [PlusVerifiedTransactionEvent]) {
        guard usesLiveCache else { return }
        let context = events.first.flatMap {
            currentCacheContext(environment: $0.transaction.environment.rawValue)
        }
        let identityChanged = cacheContext.map { hasKnownCacheIdentityChange(from: $0, events: events) } == true
            || context.map { hasKnownCacheIdentityChange(from: $0, events: events) } == true
        let canRestoreCache = context.map { context in
            events.allSatisfy { $0.transaction.environment.rawValue == context.environment
                && $0.transaction.appAccountToken?.uuidString.lowercased() == context.billingAccountID }
        } == true
        if !identityChanged, canRestoreCache, let context, cacheContext != context {
            authorityGeneration &+= 1
            let stored = PlusAuthorityKeychainCache.load()
            purchaseCache = stored?.context == context ? stored : PlusPurchaseCache(context: context)
            cacheContext = context
        }
        let cachedAuthority = canRestoreCache ? context.flatMap {
            purchaseCache?.usableAuthority(context: $0, now: .now)
        } : nil
        switch PlusAuthorityRestoreDecision.resolve(
            memoryIsUsable: entitlementState.lastServerConfirmed?.isUsable() == true,
            identityChanged: identityChanged, cachedAuthority: cachedAuthority
        ) {
        case .keepMemory:
            return
        case .identityChanged:
            discardCachedAuthority()
            entitlementState = .checking
        case .checking:
            entitlementState = .checking
        case let .restore(authority):
            guard let plan = configuration.plan(for: authority.productID),
                  let status = BillingAuthoritativeEntitlementStatus(rawValue: authority.status)
            else { entitlementState = .checking; return }
            // 11/21: from here on the monotonic clock also bounds it (the
            // time left now, never more than the stored deadline gives).
            let remaining = max(0, min(authority.accessUntil, authority.authorityStaleAt).timeIntervalSinceNow)
            entitlementState = .indeterminate(lastServerConfirmed: PlusVerifiedEntitlement(plan: plan, status: status,
                accessUntilDate: authority.accessUntil, authorityStaleAt: authority.authorityStaleAt,
                serverEvaluatedAt: max(authority.serverEvaluatedAt, authority.receivedAt),
                monotonicDeadline: ContinuousClock.now.advanced(by: .seconds(remaining))))
        }
    }

    private func hasKnownCacheIdentityChange(from expected: PlusCacheContext,
                                             events: [PlusVerifiedTransactionEvent]) -> Bool {
        if BillingClientConfiguration.current.baseURL?.absoluteString != expected.endpoint { return true }
        // Keychain/file protection and an incomplete registration are absence
        // of evidence, not a different identity. Compare values we did read.
        if let credential = try? BillingKeychainStore.load(), let checked = try? credential.validated() {
            if checked.installationMarker != expected.installationMarker { return true }
            if let account = checked.billingAccountID, account != expected.billingAccountID { return true }
            if let key = checked.billingKeyID, key != expected.billingKeyID { return true }
        }
        do {
            let marker = try BillingInstallationMarkerStore.loadExisting()
            if marker?.uuidString.lowercased() != expected.installationMarker { return true }
        } catch { /* A temporarily unreadable marker is not a reinstall. */ }
        return events.contains {
            $0.transaction.environment.rawValue != expected.environment
                || $0.transaction.appAccountToken.map { $0.uuidString.lowercased() != expected.billingAccountID } == true
        }
    }

    private func discardCachedAuthority() {
        authorityGeneration &+= 1
        purchaseCache = nil; cacheContext = nil
        if usesLiveCache { PlusAuthorityKeychainCache.clear() }
        entitlementState = .indeterminate(lastServerConfirmed: nil)
    }

    private func hasFreshLocalPurchaseEligibility() async -> Bool {
        do {
            let existing = try BillingKeychainStore.load()
            let marker = try BillingInstallationMarkerStore.loadExisting()
            guard entitlementState.lastServerConfirmed == nil else { return false }
            // 11/21c: a credential kept in the Keychain from an earlier
            // installation (a reinstall) is no account for this one. Like no
            // credential at all, only the scan below (no current Plus
            // purchase on this Apple ID) makes a new purchase possible; the
            // purchase then replaces it (`replaceRetainedCredential`).
            let retainedFromAnotherInstallation = try existing.map {
                try $0.validated().installationMarker != marker?.uuidString.lowercased()
            } ?? false
            if let existing, !retainedFromAnotherInstallation {
                guard let marker else { return false }
                _ = try BillingSandboxOwnerEnrollment.readExistingPending(
                    credential: existing, installationMarker: marker
                )
            }
            let authorization = try await BillingFreshAccountAuthorizer()
                .authorizeAfterCurrentEntitlementScan()
            try authorization.validatedForBootstrap()
            // No other operation may have replaced credentials across the await.
            guard try BillingKeychainStore.load() == existing,
                  try BillingInstallationMarkerStore.loadExisting() == marker,
                  pendingProductID == nil, !awaitingServerConfirmation,
                  !entitlementState.grantsPlus else { return false }
            return true
        } catch { return false }
    }

    private func scanCurrentEntitlements() async -> EntitlementScan {
        var scan = EntitlementScan()
        for await result in Transaction.currentEntitlements {
            switch result {
            case let .verified(transaction):
                if isEligibleStoreKitTransaction(transaction) {
                    scan.events.append(PlusVerifiedTransactionEvent(
                        transaction: transaction,
                        signedTransactionInfo: result.jwsRepresentation
                    ))
                } else if configuration.plan(for: transaction.productID) != nil {
                    scan.encounteredUnverifiedOrUnsupported = true
                }
            case let .unverified(transaction, _):
                if configuration.plan(for: transaction.productID) != nil {
                    scan.encounteredUnverifiedOrUnsupported = true
                }
            }
        }
        return scan
    }

    private func isEligibleStoreKitTransaction(
        _ transaction: Transaction
    ) -> Bool {
        guard configuration.plan(for: transaction.productID) != nil,
              transaction.productType == .autoRenewable,
              transaction.ownershipType == .purchased,
              transaction.revocationDate == nil,
              !transaction.isUpgraded,
              transaction.expirationDate != nil
        else { return false }
        return true
    }

    private func recordVerifiedTransactionEvent(
        _ event: PlusVerifiedTransactionEvent,
        _ billingAccountID: BillingAccountID,
        allowAcknowledgedReplay: Bool = false
    ) async throws {
        guard let recordVerifiedTransactionEvent else {
            throw PlusPurchaseRecordingFailure.invalidAcknowledgement
        }
        let context = currentCacheContext(environment: event.transaction.environment.rawValue)
        let stamp = PlusRecordedTransaction(transactionID: String(event.transaction.id),
            originalTransactionID: String(event.transaction.originalID),
            signedContentDigest: PlusRecordedTransaction.digest(event.signedTransactionInfo), recordedAt: .now)
        if allowAcknowledgedReplay, isEligibleStoreKitTransaction(event.transaction),
           let context, context.billingAccountID == billingAccountID.rawValue.uuidString.lowercased(),
           purchaseCache?.alreadyRecorded(stamp, context: context, now: .now) == true {
            return
        }
        // 1115v: the billing gate, at the send. Held back: thrown before
        // anything is sent, so the transaction is not finished.
        guard billingBudget.admit(.transaction, personAction: SharingAutoCallBudget.isPersonAction) else {
            throw BillingCallDeferred()
        }
        let acknowledgement: BillingTransactionRecordAcknowledgement
        do {
            acknowledgement = try await recordVerifiedTransactionEvent(event, billingAccountID)
        } catch {
            noteBillingFailure(error)
            if context == cacheContext {
                switch error {
                case BillingClientError.requestRejected(let status, _) where (400..<500).contains(status) && status != 429:
                    discardCachedAuthority()
                case BillingClientError.identityMismatch, BillingClientError.credentialChanged,
                     BillingClientError.billingAccountRecoveryRequired, BillingClientError.installationChanged:
                    discardCachedAuthority()
                default: break
                }
            }
            throw error
        }
        let transaction = event.transaction
        guard acknowledgement.billingAccountID == billingAccountID,
              acknowledgement.transactionID == String(transaction.id),
              acknowledgement.originalTransactionID == String(transaction.originalID)
        else {
            discardCachedAuthority()
            throw PlusPurchaseRecordingFailure.invalidAcknowledgement
        }
        if let context, context == currentCacheContext(environment: context.environment),
           var cache = purchaseCache, cache.context == context {
            cache.acknowledge(stamp)
            purchaseCache = cache
            PlusAuthorityKeychainCache.save(cache)
        }
    }

}
