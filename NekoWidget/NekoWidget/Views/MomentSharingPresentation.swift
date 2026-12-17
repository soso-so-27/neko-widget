import Foundation

/// A photo-bound display state. It neither advances the outbox nor schedules I/O.
struct MomentPhotoDeliveryProgress: Equatable, Identifiable, Sendable {
    enum Phase: Equatable, Sendable {
        case preparing, sending, confirming, waiting, quotaWaiting, attention, resultUnknown, accepted
        case supportRequired, supportUnverified
    }
    let id: String
    let thumbnailJPEG: Data?
    let startedAt: Date
    let phase: Phase

    func title(at now: Date) -> String {
        switch phase {
        case .accepted: return NSLocalizedString("届けました", comment: "")
        case .supportRequired: return NSLocalizedString("いまはこのまどに届けられません", comment: "")
        case .supportUnverified: return NSLocalizedString("届けられるか確かめられません", comment: "")
        case .quotaWaiting: return NSLocalizedString("届けられる時間まで待っています", comment: "")
        case .attention: return NSLocalizedString("確認が必要です", comment: "")
        case .resultUnknown: return NSLocalizedString("届いたか分かりません", comment: "")
        case .waiting: return NSLocalizedString("時間がかかっています", comment: "")
        default:
            if now.timeIntervalSince(startedAt) >= 10 { return NSLocalizedString("時間がかかっています", comment: "") }
            return phase == .preparing ? NSLocalizedString("写真を準備しています", comment: "") : NSLocalizedString("届けています", comment: "")
        }
    }

    func detail(at now: Date) -> String? {
        switch phase {
        case .accepted: return nil
        case .supportRequired: return NSLocalizedString("写真はこのiPhoneに残しています。まどを作った人がPlusを続けると、また届けられます。", comment: "")
        case .supportUnverified: return NSLocalizedString("写真は残してあり、あとでもう一度試します。買い直す必要はありません。", comment: "")
        case .attention: return NSLocalizedString("タップして、どうすればいいか確かめてください。", comment: "")
        case .resultUnknown: return NSLocalizedString("届いているかもしれません。送り直す前に、「届けている写真」で確かめてください。", comment: "")
        case .quotaWaiting: return NSLocalizedString("届けられる時間になったら自動で届けます。送り直さなくて大丈夫です。", comment: "")
        case .waiting: return NSLocalizedString("自動でもう一度試すので、送り直さなくて大丈夫です。", comment: "")
        default:
            return now.timeIntervalSince(startedAt) >= 10
                ? NSLocalizedString("写真は残してあるので、送り直さなくて大丈夫です。", comment: "") : nil
        }
    }

    func animates(at now: Date) -> Bool {
        (phase == .preparing || phase == .sending || phase == .confirming)
            && now.timeIntervalSince(startedAt) < 10
    }

    func withThumbnail(_ jpeg: Data?) -> Self {
        Self(id: id, thumbnailJPEG: jpeg, startedAt: startedAt, phase: phase)
    }
}

/// Success is shown only for a photo observed pending in this presentation
/// session and then found in the committed ledger. Disappearance alone is not
/// success (cancel, expiry, revocation and a failed snapshot can also remove it).
struct MomentPhotoDeliveryProgressTracker {
    /// Long enough to notice "届けました" after the confirmation sheet closes.
    static let completionDisplayDuration: TimeInterval = 4
    private var previous: [String: MomentPhotoDeliveryProgress] = [:]
    private var completions: [String: (photo: MomentPhotoDeliveryProgress, until: Date)] = [:]

    mutating func update(
        photos: [MomentPhotoDeliveryProgress], acceptedIDs: Set<String>, now: Date
    ) -> [MomentPhotoDeliveryProgress] {
        let current = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, photo) in previous where current[id] == nil && acceptedIDs.contains(id) {
            completions[id] = (MomentPhotoDeliveryProgress(id: id,
                thumbnailJPEG: photo.thumbnailJPEG, startedAt: photo.startedAt, phase: .accepted),
                now.addingTimeInterval(Self.completionDisplayDuration))
        }
        previous = current
        completions = completions.filter {
            $0.value.until > now && acceptedIDs.contains($0.key) && current[$0.key] == nil
        }
        return (photos + completions.values.map(\.photo)).sorted {
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id < $1.id
        }
    }

    var nextCompletionExpiry: Date? { completions.values.map(\.until).min() }
}

struct MomentSynchronizationFailure: Equatable, Sendable {
    let spaceID: String
    let message: String
    let occurredAt: Date

    func canRecover(
        after completedAt: Date,
        synchronizedSpaceID: String,
        currentSpaceID: String?,
        currentMessage: String?
    ) -> Bool {
        synchronizedSpaceID == spaceID
            && currentSpaceID == spaceID
            && completedAt >= occurredAt
            && currentMessage == message
    }
}

/// Foreground polling is deliberately bounded to an active, paired and
/// consented app session. It never depends on Photos authorization, and it
/// makes no background-delivery promise when the app is locked or terminated.
enum MomentForegroundRefreshPolicy {
    static let interval: Duration = .seconds(30)

    static func shouldPoll(
        isSceneActive: Bool,
        isMediaAvailable: Bool,
        isPaired: Bool,
        hasCurrentConsent: Bool
    ) -> Bool {
        isSceneActive && isMediaAvailable && isPaired && hasCurrentConsent
    }
}

enum MomentFamilyWindowItemState: Equatable, Sendable {
    case available
    case acknowledged
    case blocked
    case revoked
}

/// Persistence-independent input for the Home/Widget selection boundary.
/// The caller supplies a URL only after validating the canonical filename,
/// JPEG metadata, and local file existence.
struct MomentFamilyWindowPresentationInput: Equatable, Sendable {
    let stableID: String
    let state: MomentFamilyWindowItemState
    let imageURL: URL?
    let committedAt: Date
    let receivedAt: Date
    let changeSequence: Int?
    let moderationHidden: Bool

    init(
        stableID: String,
        state: MomentFamilyWindowItemState,
        imageURL: URL?,
        committedAt: Date,
        receivedAt: Date,
        changeSequence: Int? = nil,
        moderationHidden: Bool = false
    ) {
        self.stableID = stableID
        self.state = state
        self.imageURL = imageURL
        self.committedAt = committedAt
        self.receivedAt = receivedAt
        self.changeSequence = changeSequence
        self.moderationHidden = moderationHidden
    }
}

struct MomentFamilyWindowPresentation: Equatable, Sendable {
    let latestStableID: String?
    let latestImageURL: URL?
    let latestReceivedAt: Date?
    let priorityUntil: Date?
    let safeCount: Int
    let isPriority: Bool

    static let empty = Self(
        latestStableID: nil,
        latestImageURL: nil,
        latestReceivedAt: nil,
        priorityUntil: nil,
        safeCount: 0,
        isPriority: false
    )
}

/// One selection rule feeds both the top-level Window and the family Widget.
/// Hidden states and unreadable files are excluded before ordering or counts,
/// so neither surface can reveal that an unsafe photo existed.
enum MomentFamilyWindowPresentationPolicy {
    static let priorityDuration: TimeInterval = 2 * 60 * 60

    static func make(
        inputs: [MomentFamilyWindowPresentationInput],
        now: Date
    ) -> MomentFamilyWindowPresentation {
        let displayable = inputs.filter {
            ($0.state == .available || $0.state == .acknowledged)
                && !$0.moderationHidden
                && $0.imageURL != nil
        }.sorted {
            if $0.committedAt != $1.committedAt {
                return $0.committedAt > $1.committedAt
            }
            if let lhsSequence = $0.changeSequence,
               let rhsSequence = $1.changeSequence,
               lhsSequence != rhsSequence {
                return lhsSequence > rhsSequence
            }
            if $0.receivedAt != $1.receivedAt {
                return $0.receivedAt > $1.receivedAt
            }
            return $0.stableID < $1.stableID
        }
        guard let latest = displayable.first,
              let latestImageURL = latest.imageURL
        else { return .empty }

        let age = now.timeIntervalSince(latest.receivedAt)
        let priorityUntil = latest.receivedAt.addingTimeInterval(priorityDuration)
        return MomentFamilyWindowPresentation(
            latestStableID: latest.stableID,
            latestImageURL: latestImageURL,
            latestReceivedAt: latest.receivedAt,
            priorityUntil: priorityUntil,
            safeCount: displayable.count,
            isPriority: age >= 0 && now < priorityUntil
        )
    }
}

/// Sanitized, persistence-independent input describing one Share Extension
/// handoff. It intentionally contains no image, path, admission identifier, or
/// Server identifier.
struct MomentPreparationPresentationInput: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case pending
        case processing
    }

    let destinationKey: String
    let phase: Phase
    let lastErrorCode: String?
    let updatedAt: Date
    let expiresAt: Date
    let nextRetryAt: Date?
    let isCancellable: Bool
    /// Local correlation only; never rendered or exported to diagnostics.
    var stableID: String? = nil
    var createdAt: Date? = nil
}

/// Persistence-independent input for one encrypted outbound item. Keeping the
/// destination as an opaque grouping key lets the policy represent multiple
/// windows without exposing that key in user-facing copy.
struct MomentDeliveryPresentationInput: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case prepared
        case reserved
        case uploaded
        case committing
        case committed
        case deliveryResultUnknown
        case failed
    }

    let stableID: String
    let destinationKey: String
    let phase: Phase
    let updatedAt: Date
    let retryAt: Date?
    let lastErrorCode: String?
    let committedAt: Date?
    let unreceivedExpiresAt: Date?
    let recipientCount: Int?
    let recipientDeliveryConfirmedAt: Date?
    /// True only when the sender's reaction feed contains a receipt whose
    /// opaque moment ID matches this committed delivery's relay moment ID.
    /// No recipient identity or reaction timestamp crosses this presentation
    /// boundary.
    let hasReceivedHeart: Bool
    /// Opaque relay identifier used only to match a notification target to its
    /// local delivery row. It is never rendered or included in accessibility
    /// copy.
    let serverMomentID: String?
    /// Optional, metadata-free preview retained only on this sender's device.
    /// It is never required for a delivery row and never comes from the relay.
    let localThumbnailJPEG: Data?
    /// User-authored text for the matching local photograph; never diagnostic metadata.
    let localCaption: String?
    let senderPolicyVersion: Int
    let createdAt: Date

    init(
        stableID: String,
        destinationKey: String,
        phase: Phase,
        updatedAt: Date,
        retryAt: Date?,
        lastErrorCode: String?,
        committedAt: Date?,
        unreceivedExpiresAt: Date?,
        recipientCount: Int?,
        recipientDeliveryConfirmedAt: Date? = nil,
        hasReceivedHeart: Bool = false,
        serverMomentID: String? = nil,
        localThumbnailJPEG: Data? = nil,
        localCaption: String? = nil,
        senderPolicyVersion: Int = 1,
        createdAt: Date? = nil
    ) {
        self.stableID = stableID
        self.destinationKey = destinationKey
        self.phase = phase
        self.updatedAt = updatedAt
        self.retryAt = retryAt
        self.lastErrorCode = lastErrorCode
        self.committedAt = committedAt
        self.unreceivedExpiresAt = unreceivedExpiresAt
        self.recipientCount = recipientCount
        self.recipientDeliveryConfirmedAt = recipientDeliveryConfirmedAt
        self.hasReceivedHeart = hasReceivedHeart
        self.serverMomentID = serverMomentID
        self.localThumbnailJPEG = localThumbnailJPEG
        self.localCaption = localCaption
        self.senderPolicyVersion = senderPolicyVersion
        self.createdAt = createdAt ?? updatedAt
    }
}

enum MomentOutgoingOutcomePresentationReason: Int, CaseIterable, Sendable, Hashable {
    case sensitiveContent
    case invalidPhoto
    case photoTooLarge
    case preparationExpired
    case preparationFailed
}

struct MomentOutgoingOutcomePresentationInput: Equatable, Sendable {
    let reason: MomentOutgoingOutcomePresentationReason
    let createdAt: Date
    let expiresAt: Date
}

struct MomentOutgoingOutcomeGroupPresentation: Equatable, Identifiable, Sendable {
    let reason: MomentOutgoingOutcomePresentationReason
    let count: Int
    let latestCreatedAt: Date
    let noticeExpiresAt: Date

    var id: MomentOutgoingOutcomePresentationReason { reason }

    var title: String {
        switch reason {
        case .sensitiveContent: String(format: NSLocalizedString("安全のため届けなかった写真 %@枚", comment: ""), "\(count)")
        case .invalidPhoto: String(format: NSLocalizedString("準備できなかった写真 %@枚", comment: ""), "\(count)")
        case .photoTooLarge: String(format: NSLocalizedString("大きすぎて届けられなかった写真 %@枚", comment: ""), "\(count)")
        case .preparationExpired: String(format: NSLocalizedString("時間内に準備できなかった写真 %@枚", comment: ""), "\(count)")
        case .preparationFailed: String(format: NSLocalizedString("途中で止まった写真 %@枚", comment: ""), "\(count)")
        }
    }

    var detail: String {
        switch reason {
        case .sensitiveContent:
            NSLocalizedString("センシティブな内容の可能性があるため、届けませんでした。届けるために用意したコピーは削除します。", comment: "")
        case .invalidPhoto:
            NSLocalizedString("写真をうまく準備できなかったため、届けませんでした。届けるために用意したコピーは削除します。", comment: "")
        case .photoTooLarge:
            NSLocalizedString("写真が大きすぎて、届けられませんでした。届けるために用意したコピーは削除します。", comment: "")
        case .preparationExpired:
            NSLocalizedString("準備に時間がかかりすぎたため、届けませんでした。届けるために用意したコピーは削除します。", comment: "")
        case .preparationFailed:
            NSLocalizedString("途中で止まったため届けず、届けるために用意したコピーは削除します。もう一度お試しください。", comment: "")
        }
    }
}

enum MomentOutgoingStatusKind: Int, CaseIterable, Identifiable, Sendable, Hashable {
    case safetyCheckWaiting
    case preparing
    case preparationRetryWaiting
    case waiting
    case dailyQuotaWaiting
    case sending
    case confirming
    case resultUnknown
    case failed
    case supportRequired
    case supportUnverified

    var id: Int { rawValue }
}

struct MomentOutgoingStatusPresentation: Equatable, Identifiable, Sendable {
    let kind: MomentOutgoingStatusKind
    let count: Int
    let destinationCount: Int
    let processingCount: Int
    let retryDeferredCount: Int
    let cancellableCount: Int
    let latestUpdatedAt: Date
    let earliestExpiryAt: Date?
    let nextRetryAt: Date?
    let requiresSensitiveContentWarning: Bool
    let isServerRuntimeUnavailable: Bool
    let isOutboxCapacityBlocked: Bool
    let hasOtherRetryReason: Bool
    var quotaResetAt: Date? = nil
    var isSharedPhotoCapacityBlocked = false

    var id: MomentOutgoingStatusKind { kind }

    var title: String {
        switch kind {
        case .supportRequired: String(format: NSLocalizedString("いまは届けられない写真（%@枚）", comment: ""), "\(count)")
        case .supportUnverified: String(format: NSLocalizedString("届けられるか確かめられない写真（%@枚）", comment: ""), "\(count)")
        case .safetyCheckWaiting: String(format: NSLocalizedString("準備を待っている写真 %@枚", comment: ""), "\(count)")
        case .preparing: String(format: NSLocalizedString("写真を準備中 %@枚", comment: ""), "\(count)")
        case .preparationRetryWaiting: String(format: NSLocalizedString("準備をやり直す写真 %@枚", comment: ""), "\(count)")
        case .waiting:
            hasOtherRetryReason || isServerRuntimeUnavailable
                ? String(format: NSLocalizedString("まだ届けられていません（%@枚）", comment: ""), "\(count)")
                : String(format: NSLocalizedString("届ける順番待ち %@枚", comment: ""), "\(count)")
        case .dailyQuotaWaiting: String(format: NSLocalizedString("今日届けられる上限に達しました（%@枚が待っています）", comment: ""), "\(count)")
        case .sending: String(format: NSLocalizedString("届けています %@枚", comment: ""), "\(count)")
        case .confirming: String(format: NSLocalizedString("届いたか確かめています %@枚", comment: ""), "\(count)")
        case .resultUnknown: String(format: NSLocalizedString("届いたか分からない写真 %@枚", comment: ""), "\(count)")
        case .failed: String(format: NSLocalizedString("届けられなかった写真 %@枚", comment: ""), "\(count)")
        }
    }

    var detail: String {
        switch kind {
        case .supportRequired:
            return NSLocalizedString("まどを作った人のPlusが切れているため、いまは届けられません。写真はこのiPhoneに残してあり、届いた写真もこれまでどおり見られます。", comment: "")
        case .supportUnverified:
            return NSLocalizedString("このまどに届けられるか確かめられなかったため、写真を残してあとでもう一度試します。買い直す必要はありません。", comment: "")
        case .safetyCheckWaiting:
            return NSLocalizedString("これから届ける準備をします。まだ届けていません。", comment: "")
        case .preparing:
            return NSLocalizedString("届ける準備をしています。まだ届けていません。", comment: "")
        case .preparationRetryWaiting:
            var reasons: [String] = []
            if requiresSensitiveContentWarning {
                reasons.append(
                    NSLocalizedString("「設定」→「プライバシーとセキュリティ」→「センシティブな内容の警告」をオンにすると届けられる写真があります。", comment: "")
                )
            }
            if isOutboxCapacityBlocked {
                reasons.append(NSLocalizedString("届ける写真がたまっているため、順番を待っている写真があります。", comment: ""))
            }
            if hasOtherRetryReason || reasons.isEmpty {
                reasons.append(NSLocalizedString("準備をもう一度試すのを待っている写真があります。", comment: ""))
            }
            reasons.append(NSLocalizedString("どの写真もまだ届けていません。", comment: ""))
            return reasons.joined(separator: " ")
        case .waiting:
            var reasons: [String] = []
            if isServerRuntimeUnavailable {
                reasons.append(NSLocalizedString("つながりにくいため、届いたかまだ分からない写真があります。", comment: ""))
            }
            if hasOtherRetryReason {
                reasons.append(NSLocalizedString("届けられなかった写真があります。時間をおいて自動でもう一度試します。", comment: ""))
            }
            if reasons.isEmpty {
                return NSLocalizedString("届ける順番を待っています。", comment: "")
            }
            reasons.append(NSLocalizedString("まだ届いていません。", comment: ""))
            return reasons.joined(separator: " ")
        case .dailyQuotaWaiting:
            return NSLocalizedString("まだ届けていません。届けられる時間になったら自動で届けるので、送り直さなくて大丈夫です。", comment: "")
        case .sending:
            var reasons: [String] = []
            if isServerRuntimeUnavailable {
                reasons.append(NSLocalizedString("つながりにくいため、届いたかまだ分からない写真があります。", comment: ""))
            }
            if hasOtherRetryReason {
                reasons.append(NSLocalizedString("届けるのをもう一度試している写真があります。", comment: ""))
            }
            if reasons.isEmpty {
                return NSLocalizedString("届けています。まだ相手には届いていません。", comment: "")
            }
            reasons.append(NSLocalizedString("まだ届いていません。", comment: ""))
            return reasons.joined(separator: " ")
        case .confirming:
            return NSLocalizedString("届いたか確かめています。終わるまでは取り消せません。", comment: "")
        case .resultUnknown:
            return NSLocalizedString("届いたかどうか分かりませんでした。届いている場合もあるため自動では送り直さず、届けるために用意したコピーは削除します。", comment: "")
        case .failed:
            if isSharedPhotoCapacityBlocked {
                return NSLocalizedString("このまどに残せる写真・メモがいっぱいです。今回の写真は届けていません（これまでの写真は残っています）。", comment: "")
            }
            return NSLocalizedString("届けられませんでした（自動では送り直しません）。届けるために用意したコピーは削除するので、必要ならもう一度写真を選んでください。", comment: "")
        }
    }
}

struct MomentLatestServerAcceptancePresentation: Equatable, Sendable {
    let stableID: String
    let destinationKey: String
    let acceptedAt: Date
    let unreceivedExpiresAt: Date?
    let recipientCount: Int?

    var title: String { NSLocalizedString("最後に届けた写真", comment: "") }

    var detail: String {
        if let recipientCount {
            if recipientCount == 1 { return NSLocalizedString("1人に届けました。相手のiPhoneに届いたか、見たかどうかは、まだ分かりません。", comment: "") }
            return String(format: NSLocalizedString("%@人に届けました。相手のiPhoneに届いたか、見たかどうかは、まだ分かりません。", comment: ""), "\(recipientCount)")
        }
        return NSLocalizedString("届けました。相手のiPhoneに届いたか、見たかどうかは、まだ分かりません。", comment: "")
    }
}

enum MomentSentRecordDeliveryState: Equatable, Sendable {
    case serverAccepted
    case recipientDeviceArrivalConfirmed
}

/// A bounded delivery entry with the photograph and optional text originating
/// on this device. System metadata contains no path, URL, filename, or recipient
/// identity. The caption is user-authored content, not diagnostic metadata.
struct MomentSentRecordPresentation: Equatable, Identifiable, Sendable {
    let id: String
    /// Opaque relay identifier retained only for notification-target matching.
    /// It is never shown to the person using the app.
    let momentID: String?
    let serverAcceptedAt: Date
    let recipientDeliveryConfirmedAt: Date?
    let hasReceivedHeart: Bool
    let localThumbnailJPEG: Data?
    /// User-authored text for the matching local photograph; never diagnostic metadata.
    let localCaption: String?
    let senderPolicyVersion: Int

    init(
        id: String,
        momentID: String? = nil,
        serverAcceptedAt: Date,
        recipientDeliveryConfirmedAt: Date?,
        hasReceivedHeart: Bool,
        localThumbnailJPEG: Data? = nil,
        localCaption: String? = nil,
        senderPolicyVersion: Int = 1
    ) {
        self.id = id
        self.momentID = momentID
        self.serverAcceptedAt = serverAcceptedAt
        self.recipientDeliveryConfirmedAt = recipientDeliveryConfirmedAt
        self.hasReceivedHeart = hasReceivedHeart
        self.localThumbnailJPEG = localThumbnailJPEG
        self.localCaption = localCaption
        self.senderPolicyVersion = senderPolicyVersion
    }

    var deliveryState: MomentSentRecordDeliveryState {
        recipientDeliveryConfirmedAt == nil
            ? .serverAccepted
            : .recipientDeviceArrivalConfirmed
    }

    var title: String {
        switch deliveryState {
        case .serverAccepted: NSLocalizedString("届けました", comment: "")
        case .recipientDeviceArrivalConfirmed: NSLocalizedString("相手に届きました", comment: "")
        }
    }

    var detail: String {
        switch deliveryState {
        case .serverAccepted:
            NSLocalizedString("届けました。相手のiPhoneに届いたかは、まだ分かりません。", comment: "")
        case .recipientDeviceArrivalConfirmed:
            NSLocalizedString("相手のiPhoneに届きました。相手が写真を見たかどうかは分かりません。", comment: "")
        }
    }
}

struct MomentOutgoingPresentation: Equatable, Sendable {
    let statuses: [MomentOutgoingStatusPresentation]
    let outcomes: [MomentOutgoingOutcomeGroupPresentation]
    let latestServerAcceptance: MomentLatestServerAcceptancePresentation?
    let sentRecords: [MomentSentRecordPresentation]
    var photoProgress: [MomentPhotoDeliveryProgress] = []

    static let empty = Self(
        statuses: [],
        outcomes: [],
        latestServerAcceptance: nil,
        sentRecords: []
    )

    /// Encrypted outbox cancellation remains separate from claim-safe
    /// plaintext preparation cancellation so the confirmation copy never
    /// implies that a relay upload and a local handoff have the same boundary.
    var cancellableEncryptedDeliveryCount: Int {
        statuses
            .filter { $0.kind == .waiting || $0.kind == .dailyQuotaWaiting || $0.kind == .sending
                || $0.kind == .supportRequired || $0.kind == .supportUnverified }
            .reduce(0) { $0 + $1.cancellableCount }
    }

    var cancellablePreparationCount: Int {
        statuses
            .filter {
                $0.kind == .safetyCheckWaiting
                    || $0.kind == .preparing
                    || $0.kind == .preparationRetryWaiting
            }
            .reduce(0) { $0 + $1.cancellableCount }
    }

    var hasActivity: Bool {
        !statuses.isEmpty
            || !outcomes.isEmpty
            || latestServerAcceptance != nil
            || !sentRecords.isEmpty
    }

    var outcomeCount: Int {
        outcomes.reduce(0) { $0 + $1.count }
    }

    var terminalDeliveryResultCount: Int {
        statuses
            .filter { $0.kind == .failed || $0.kind == .resultUnknown }
            .reduce(0) { $0 + $1.count }
    }

    /// One entry into delivery details, without putting the entire ledger in
    /// front of the photographs. An unknown result is never called unsent.
    var activitySummary: String? {
        guard !statuses.isEmpty || !outcomes.isEmpty else { return nil }
        if statuses.count == 1, outcomes.isEmpty,
           let status = statuses.first, status.kind == .dailyQuotaWaiting {
            return String(format: NSLocalizedString("上限のため待っています %@枚", comment: ""), "\(status.count)")
        }
        let unknown = statuses.filter { $0.kind == .resultUnknown }.reduce(0) { $0 + $1.count }
        let failed = statuses.filter { $0.kind == .failed }.reduce(0) { $0 + $1.count }
        let settings = statuses.filter {
            $0.kind != .failed && $0.kind != .resultUnknown && $0.requiresSensitiveContentWarning
        }.reduce(0) { $0 + $1.count }
        let retrying = statuses.reduce(0) { $0 + Self.automaticRetryCount($1) }
        let waiting = statuses.filter {
            $0.kind == .waiting && !Self.needsAttention($0)
        }.reduce(0) { $0 + $1.count - Self.automaticRetryCount($1) }
        let progressing = statuses.filter {
            $0.kind != .waiting && !Self.needsAttention($0)
        }.reduce(0) { $0 + $1.count - Self.automaticRetryCount($1) }
        var parts: [String] = []
        let paused = statuses.filter { $0.kind == .supportRequired }.reduce(0) { $0 + $1.count }
        let unverified = statuses.filter { $0.kind == .supportUnverified }.reduce(0) { $0 + $1.count }
        if paused > 0 { parts.append(String(format: NSLocalizedString("いまは届けられない %@枚", comment: ""), "\(paused)")) }
        if unverified > 0 { parts.append(String(format: NSLocalizedString("届けられるか確認中 %@枚", comment: ""), "\(unverified)")) }
        if unknown > 0 { parts.append(String(format: NSLocalizedString("届いたか分からない %@枚", comment: ""), "\(unknown)")) }
        if failed > 0 { parts.append(String(format: NSLocalizedString("届けられなかった %@枚", comment: ""), "\(failed)")) }
        if outcomeCount > 0 { parts.append(String(format: NSLocalizedString("届けなかった %@枚", comment: ""), "\(outcomeCount)")) }
        if settings > 0 { parts.append(String(format: NSLocalizedString("設定の変更が必要 %@枚", comment: ""), "\(settings)")) }
        if retrying > 0 { parts.append(String(format: NSLocalizedString("もう一度試す予定 %@枚", comment: ""), "\(retrying)")) }
        if waiting > 0 { parts.append(String(format: NSLocalizedString("順番待ち %@枚", comment: ""), "\(waiting)")) }
        if progressing > 0 { parts.append(String(format: NSLocalizedString("届けている途中 %@枚", comment: ""), "\(progressing)")) }
        return parts.joined(separator: NSLocalizedString("・", comment: ""))
    }

    var activityNeedsAttention: Bool {
        !outcomes.isEmpty || statuses.contains(where: Self.needsAttention)
    }

    private static func needsAttention(_ status: MomentOutgoingStatusPresentation) -> Bool {
        status.kind == .failed || status.kind == .resultUnknown
            || status.kind == .supportRequired || status.kind == .supportUnverified
            || status.requiresSensitiveContentWarning
    }

    private static func automaticRetryCount(_ status: MomentOutgoingStatusPresentation) -> Int {
        guard !needsAttention(status) else { return 0 }
        if status.kind == .dailyQuotaWaiting || status.kind == .preparationRetryWaiting { return status.count }
        // Error flags describe a whole group and may apply to only one photo.
        // Use the actual deferred count instead of calling every queued photo
        // a retry when new and previously attempted sends share a group.
        return min(status.count, max(0, status.retryDeferredCount))
    }
}

/// Pure policy that translates handoff/outbox persistence phases into precise
/// user-visible states. The policy works on arrays and destination grouping
/// keys so additional windows and concurrent sends do not require UI-specific
/// branching.
enum MomentSharingPresentationPolicy {
    /// Matches the bounded local delivery ledger. The view reveals these in
    /// small pages so retained photos never disappear behind a second limit.
    static let sentRecordLimit = 200

    static func make(
        preparations: [MomentPreparationPresentationInput],
        deliveries: [MomentDeliveryPresentationInput],
        outcomes: [MomentOutgoingOutcomePresentationInput] = [],
        notificationTargetMomentID: String? = nil,
        now: Date
    ) -> MomentOutgoingPresentation {
        var groups: [MomentOutgoingStatusKind: Accumulator] = [:]

        for preparation in preparations {
            let kind = preparationStatusKind(for: preparation)
            var accumulator = groups[kind] ?? Accumulator()
            accumulator.count += 1
            accumulator.destinationKeys.insert(preparation.destinationKey)
            accumulator.processingCount += preparation.phase == .processing ? 1 : 0
            accumulator.retryDeferredCount += kind == .preparationRetryWaiting ? 1 : 0
            accumulator.cancellableCount += preparation.isCancellable ? 1 : 0
            if let errorCode = preparation.lastErrorCode {
                accumulator.errorCodes.insert(errorCode)
            }
            accumulator.latestUpdatedAt = max(
                accumulator.latestUpdatedAt ?? preparation.updatedAt,
                preparation.updatedAt
            )
            accumulator.earliestExpiryAt = min(
                accumulator.earliestExpiryAt ?? preparation.expiresAt,
                preparation.expiresAt
            )
            if let retryAt = preparation.nextRetryAt, retryAt > now {
                accumulator.nextRetryAt = min(accumulator.nextRetryAt ?? retryAt, retryAt)
            }
            groups[kind] = accumulator
        }

        for delivery in deliveries {
            let kind: MomentOutgoingStatusKind
            if delivery.phase == .prepared && delivery.lastErrorCode == "window-support-required" {
                kind = .supportRequired
            } else if delivery.phase == .prepared && delivery.lastErrorCode == "window-support-unavailable" {
                kind = .supportUnverified
            } else if delivery.phase == .prepared,
               delivery.lastErrorCode == "daily-quota-exceeded" {
                kind = .dailyQuotaWaiting
            } else {
                guard let phaseKind = statusKind(for: delivery.phase) else { continue }
                kind = phaseKind
            }
            var accumulator = groups[kind] ?? Accumulator()
            accumulator.count += 1
            accumulator.destinationKeys.insert(delivery.destinationKey)
            accumulator.retryDeferredCount += isRetryDeferred(delivery, at: now) ? 1 : 0
            accumulator.cancellableCount += isCancellable(delivery.phase) ? 1 : 0
            if let errorCode = delivery.lastErrorCode {
                accumulator.errorCodes.insert(errorCode)
            }
            accumulator.latestUpdatedAt = max(
                accumulator.latestUpdatedAt ?? delivery.updatedAt,
                delivery.updatedAt
            )
            if let retryAt = delivery.retryAt, retryAt > now {
                accumulator.nextRetryAt = min(accumulator.nextRetryAt ?? retryAt, retryAt)
            }
            if kind == .dailyQuotaWaiting, let resetAt = delivery.retryAt {
                accumulator.quotaResetAt = min(accumulator.quotaResetAt ?? resetAt, resetAt)
            }
            groups[kind] = accumulator
        }

        let statuses: [MomentOutgoingStatusPresentation] =
            MomentOutgoingStatusKind.allCases.compactMap {
                kind -> MomentOutgoingStatusPresentation? in
                guard let value = groups[kind],
                      value.count > 0,
                      let latestUpdatedAt = value.latestUpdatedAt
                else { return nil }
                return MomentOutgoingStatusPresentation(
                    kind: kind,
                    count: value.count,
                    destinationCount: value.destinationKeys.count,
                    processingCount: value.processingCount,
                    retryDeferredCount: value.retryDeferredCount,
                    cancellableCount: value.cancellableCount,
                    latestUpdatedAt: latestUpdatedAt,
                    earliestExpiryAt: value.earliestExpiryAt,
                    nextRetryAt: value.nextRetryAt,
                    requiresSensitiveContentWarning:
                        value.errorCodes.contains("moderation-disabled"),
                    isServerRuntimeUnavailable:
                        value.errorCodes.contains("moment-runtime-disabled"),
                    isOutboxCapacityBlocked: value.errorCodes.contains("outbox-full"),
                    hasOtherRetryReason: value.errorCodes.contains(where: {
                        $0 != "moderation-disabled"
                            && $0 != "outbox-full"
                            && $0 != "moment-runtime-disabled"
                            && $0 != "daily-quota-exceeded"
                    }),
                    quotaResetAt: value.quotaResetAt,
                    isSharedPhotoCapacityBlocked: value.errorCodes.contains("shared-photo-capacity")
                )
            }

        let outcomeGroups = Dictionary(
            grouping: outcomes.filter { $0.expiresAt > now },
            by: \.reason
        )
            .compactMap { entry -> MomentOutgoingOutcomeGroupPresentation? in
                let (reason, values) = entry
                guard let latestCreatedAt = values.map(\.createdAt).max(),
                      let noticeExpiresAt = values.map(\.expiresAt).min()
                else { return nil }
                return MomentOutgoingOutcomeGroupPresentation(
                    reason: reason,
                    count: values.count,
                    latestCreatedAt: latestCreatedAt,
                    noticeExpiresAt: noticeExpiresAt
                )
            }
            .sorted {
                if $0.latestCreatedAt != $1.latestCreatedAt {
                    return $0.latestCreatedAt > $1.latestCreatedAt
                }
                return $0.reason.rawValue < $1.reason.rawValue
            }

        let committedDeliveries = deliveries
            .filter { $0.phase == .committed }
            .sorted {
                let lhsAcceptedAt = $0.committedAt ?? $0.updatedAt
                let rhsAcceptedAt = $1.committedAt ?? $1.updatedAt
                if lhsAcceptedAt != rhsAcceptedAt { return lhsAcceptedAt > rhsAcceptedAt }
                return $0.stableID < $1.stableID
            }

        var presentedDeliveries = Array(committedDeliveries.prefix(sentRecordLimit))
        if let notificationTargetMomentID {
            let targetMatches = committedDeliveries.filter {
                $0.serverMomentID == notificationTargetMomentID
            }
            if targetMatches.count != 1 {
                // A duplicated opaque identifier is corrupt state. Remove any
                // bounded copy as well so the caller cannot mistake it for a
                // uniquely authenticated notification target.
                presentedDeliveries.removeAll {
                    $0.serverMomentID == notificationTargetMomentID
                }
            } else if !presentedDeliveries.contains(where: {
                $0.serverMomentID == notificationTargetMomentID
            }), let target = targetMatches.first {
                // Keep the ordinary ledger bounded while admitting the one
                // exact row named by a validated notification. FamilyWindow
                // moves it to the front without exposing the opaque ID.
                presentedDeliveries.append(target)
            }
        }

        let sentRecords = presentedDeliveries
            .map { delivery in
                let serverAcceptedAt = delivery.committedAt ?? delivery.updatedAt
                let confirmedAt = delivery.recipientDeliveryConfirmedAt.flatMap {
                    $0 >= serverAcceptedAt ? $0 : nil
                }
                return MomentSentRecordPresentation(
                    id: delivery.stableID,
                    momentID: delivery.serverMomentID,
                    serverAcceptedAt: serverAcceptedAt,
                    recipientDeliveryConfirmedAt: confirmedAt,
                    hasReceivedHeart: delivery.hasReceivedHeart,
                    localThumbnailJPEG: delivery.localThumbnailJPEG,
                    localCaption: delivery.localCaption,
                    senderPolicyVersion: delivery.senderPolicyVersion
                )
            }

        let latestServerAcceptance = committedDeliveries
            .first
            .map {
                MomentLatestServerAcceptancePresentation(
                    stableID: $0.stableID,
                    destinationKey: $0.destinationKey,
                    acceptedAt: $0.committedAt ?? $0.updatedAt,
                    unreceivedExpiresAt: $0.unreceivedExpiresAt,
                    recipientCount: $0.recipientCount
                )
            }

        return MomentOutgoingPresentation(
            statuses: statuses,
            outcomes: outcomeGroups,
            latestServerAcceptance: latestServerAcceptance,
            sentRecords: sentRecords,
            photoProgress: photoProgress(preparations: preparations, deliveries: deliveries, now: now)
        )
    }

    private static func photoProgress(
        preparations: [MomentPreparationPresentationInput],
        deliveries: [MomentDeliveryPresentationInput],
        now: Date
    ) -> [MomentPhotoDeliveryProgress] {
        let deliveryIDs = Set(deliveries.map(\.stableID))
        let preparing = preparations.compactMap { item -> MomentPhotoDeliveryProgress? in
            guard let id = item.stableID, !deliveryIDs.contains(id) else { return nil }
            let phase: MomentPhotoDeliveryProgress.Phase
            if item.lastErrorCode == "moderation-disabled" { phase = .attention }
            else if item.lastErrorCode != nil || (item.nextRetryAt.map { $0 > now } ?? false) { phase = .waiting }
            else { phase = .preparing }
            return MomentPhotoDeliveryProgress(id: id, thumbnailJPEG: nil,
                startedAt: item.createdAt ?? item.updatedAt, phase: phase)
        }
        let sending = deliveries.compactMap { item -> MomentPhotoDeliveryProgress? in
            let phase: MomentPhotoDeliveryProgress.Phase
            switch item.phase {
            case .committed: return nil
            case .failed: phase = .attention
            case .deliveryResultUnknown: phase = .resultUnknown
            default:
                if item.phase == .prepared && item.lastErrorCode == "window-support-required" {
                    phase = .supportRequired
                } else if item.phase == .prepared && item.lastErrorCode == "window-support-unavailable" {
                    phase = .supportUnverified
                } else if item.phase == .prepared && item.lastErrorCode == "daily-quota-exceeded" {
                    phase = .quotaWaiting
                } else if (item.retryAt.map { $0 > now } ?? false) || isRetryDeferred(item, at: now) {
                    phase = .waiting
                } else if item.phase == .committing {
                    phase = .confirming
                } else { phase = .sending }
            }
            return MomentPhotoDeliveryProgress(id: item.stableID,
                thumbnailJPEG: item.localThumbnailJPEG, startedAt: item.createdAt, phase: phase)
        }
        return (preparing + sending).sorted { $0.startedAt > $1.startedAt }
    }

    private static func preparationStatusKind(
        for preparation: MomentPreparationPresentationInput
    ) -> MomentOutgoingStatusKind {
        if preparation.lastErrorCode != nil {
            return .preparationRetryWaiting
        }
        return preparation.phase == .processing ? .preparing : .safetyCheckWaiting
    }

    private static func statusKind(
        for phase: MomentDeliveryPresentationInput.Phase
    ) -> MomentOutgoingStatusKind? {
        switch phase {
        case .prepared: .waiting
        case .reserved, .uploaded: .sending
        case .committing: .confirming
        case .failed: .failed
        case .deliveryResultUnknown: .resultUnknown
        case .committed: nil
        }
    }

    private static func isCancellable(
        _ phase: MomentDeliveryPresentationInput.Phase
    ) -> Bool {
        phase == .prepared || phase == .reserved || phase == .uploaded
    }

    private static func isRetryDeferred(
        _ delivery: MomentDeliveryPresentationInput,
        at now: Date
    ) -> Bool {
        delivery.lastErrorCode != nil
            && (delivery.retryAt == nil || delivery.retryAt! > now)
    }

    private struct Accumulator {
        var quotaResetAt: Date?
        var count = 0
        var destinationKeys: Set<String> = []
        var processingCount = 0
        var retryDeferredCount = 0
        var cancellableCount = 0
        var latestUpdatedAt: Date?
        var earliestExpiryAt: Date?
        var nextRetryAt: Date?
        var errorCodes: Set<String> = []
    }
}
