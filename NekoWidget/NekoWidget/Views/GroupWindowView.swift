import Combine
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit
import UniformTypeIdentifiers

// Group windows in the まど tab: the list, one window's photos, sending, and
// receiving. Signing, keys, and the relay stay inside
// `ProductionGroupWindowClient`; this file only keeps verified photos on this
// iPhone and draws them. It is reached only when
// `GroupWindowClientProvider.ui` exists (GroupWindowsEnabled builds).

// MARK: - What the window screens need from a client

/// A photo fetched and verified, waiting to be kept on this iPhone. Only the
/// production adapter can carry a verified photo; screens see the JPEG.
struct GroupFetchedPhoto: Sendable {
    let photo: GroupPhoto
    let jpeg: Data
    fileprivate let verified: GroupVerifiedIncomingPhoto?
}

/// The window screens' needs on top of the members/invitation boundary:
/// fetch one photo, keep it before the relay is told, and send one.
protocol GroupWindowMediaClient: GroupWindowClient {
    func fetchPhoto(photoID: String, windowID: String) async throws -> GroupFetchedPhoto
    func keep(_ fetched: GroupFetchedPhoto, outgoingOperationID: UUID?,
              persist: @escaping @Sendable (GroupPhoto, Data) async throws -> Void) async throws
    func sendPhoto(normalizedJPEG: Data, windowID: String, operationID: UUID) async throws -> GroupPhoto
    func sendPhoto(normalizedJPEG: Data, caption: String?, windowID: String, operationID: UUID) async throws -> GroupPhoto
    func stagePhoto(normalizedJPEG: Data, caption: String?, windowID: String, participantID: String, operationID: UUID) async throws
    func sendStagedPhoto(_ preview: GroupShareDeliveryPreview, caption: String?,
                         reserved: @escaping @Sendable (String) -> Void) async throws -> GroupPhoto
    func stagedDeliveries(windowID: String) async -> [GroupPendingDelivery]
    /// A photo sealed on this iPhone whose sending never finished (the app
    /// was closed mid-send). Nil when there is none.
    func pendingDelivery(windowID: String) async -> GroupPendingDelivery?
    /// Removes that sealed copy once the person stops sending it.
    func discardPendingDelivery(operationID: UUID) async
    /// 11/20: windows the last list read could not verify. They are left out
    /// of the list (never shown unverified), and their kept copies stay.
    func unreadableWindowIDs() async -> Set<String>
    /// 11/22: why each of those could not be read, as a short code (type and
    /// case of the error). Shown only in test builds, to find the failing stage.
    func unreadableReasons() async -> [String: String]
    /// 11/20: tells the relay again about photos kept here whose receipt did
    /// not reach it, among the photos it still lists for this iPhone.
    func retryAcknowledgements(windowID: String, listed: Set<String>) async
}

extension GroupWindowMediaClient {
    func pendingDelivery(windowID: String) async -> GroupPendingDelivery? { nil }
    func unreadableWindowIDs() async -> Set<String> { [] }
    func unreadableReasons() async -> [String: String] { [:] }
    func retryAcknowledgements(windowID: String, listed: Set<String>) async {}
}

extension ProductionGroupWindowClient: GroupWindowMediaClient {
    func sendStagedPhoto(_ preview: GroupShareDeliveryPreview, caption: String?,
                         reserved: @escaping @Sendable (String) -> Void) async throws -> GroupPhoto {
        try await sendSharePhoto(normalizedJPEG: preview.jpeg, caption: caption, windowID: preview.windowID,
            operationID: preview.operationID, stagedParticipantID: preview.participantID, onReservation: reserved)
    }

    func fetchPhoto(photoID: String, windowID: String) async throws -> GroupFetchedPhoto {
        let incoming = try await downloadPhoto(photoID: photoID, windowID: windowID)
        return GroupFetchedPhoto(photo: incoming.photo, jpeg: incoming.jpeg, verified: incoming)
    }

    func keep(_ fetched: GroupFetchedPhoto, outgoingOperationID: UUID?,
              persist: @escaping @Sendable (GroupPhoto, Data) async throws -> Void) async throws {
        guard let verified = fetched.verified else { throw GroupClientError.invalidResponse }
        _ = try await storeAndAcknowledge(verified, outgoingOperationID: outgoingOperationID) { kept in
            try await persist(kept.photo, kept.jpeg)
        }
    }
}

// MARK: - Picking a photo

/// The same metadata-free JPEG the two-person window sends.
private struct PickedGroupPhoto: Transferable {
    let jpeg: Data

    static func captured(_ image: UIImage) throws -> Self {
        guard let data = image.jpegData(compressionQuality: 0.95) else { throw GroupClientError.invalidResponse }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        return try Self(jpeg: MomentShareIngressService().prepare(fromFileURL: file).canonicalJPEG)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(jpeg: try MomentShareIngressService().prepare(fromFileURL: received.file).canonicalJPEG)
        }
    }
}

/// Sensitive-content check on a temporary, protected file, deleted at once.
private enum GroupPhotoModeration {
    /// The production check never stops when the system's sensitive-content
    /// warning is off (11/6: off delivers and shows): no "turn it on" verdict.
    enum Verdict { case safe, hidden, retryLater }

    /// Why a picked photo cannot be delivered.
    static func sendMessage(_ verdict: Verdict) -> String? {
        switch verdict {
        case .safe: return nil
        // 11/22 (1122n): the share sheet's words; trying the same photo again cannot help.
        case .hidden: return NSLocalizedString("センシティブな内容が含まれている可能性があります。別の写真を選んでください。", comment: "")
        case .retryLater: return NSLocalizedString("写真を確かめられませんでした。少し待ってから、もう一度お試しください。", comment: "")
        }
    }

    /// Why arrived photos are not shown yet. They wait on the relay until then.
    static func receiveMessage(_ verdict: Verdict) -> String {
        NSLocalizedString("届いた写真を、まだ表示できません。少し待ってから、画面を下に引いて更新してください。", comment: "")
    }

    static func check(_ jpeg: Data, with moderation: any MomentModerating) async -> Verdict {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
#if os(iOS)
            try jpeg.write(to: file, options: [.atomic, .completeFileProtection])
#else
            try jpeg.write(to: file, options: .atomic)
#endif
            try await moderation.requireSafeImage(at: file)
            return .safe
        } catch MomentSharingError.sensitiveContent {
            return .hidden
        } catch {
            return .retryLater
        }
    }
}

// MARK: - One window

@MainActor
final class GroupWindowScreenModel: ObservableObject {
    @Published private(set) var window: GroupWindow?
    @Published private(set) var entries: [GroupWindowLocalPhotoStore.Entry] = []
    @Published private(set) var hearts: [String: [GroupHeart]] = [:]
    @Published private(set) var isSyncing = false
    @Published private(set) var isSending = false
    @Published private(set) var isPreparing = false
    @Published private(set) var message: String?
    @Published private(set) var sendCompleted = false
    /// Arrived photos that wait for the iPhone's safety check.
    @Published private(set) var receiveNotice: String?
    /// The photo that could not be delivered, kept to send again.
    @Published private(set) var failedDelivery: FailedDelivery?
    /// 11/22 (1122n): the words of the last failed read of the window. Only
    /// that line offers 「もう一度」 (a re-read); a picked photo's check or a
    /// limit cannot be helped by reading again.
    private var reloadMessage: String?
    /// The line's 「もう一度」: after a failed read, and not while a photo
    /// waits with its own 「もう一度届ける」 (one retry on the screen). With no
    /// window read yet that row cannot send, so the re-read stays.
    var messageOffersReload: Bool {
        message != nil && message == reloadMessage && (failedDelivery == nil || window == nil)
    }
    /// A daily limit is not a failure: said quietly, with nothing to press.
    var messageIsNotice: Bool { message.map(GroupWindowPresentation.isDailyLimitNotice) ?? false }
    /// The result of 「お気に入りに追加」 or 「自分のまどから消す」.
    @Published var actionMessage: String?
    /// The photo being copied by 「お気に入りに追加」, so its button says so (11/6).
    @Published private(set) var addingFavoriteID: String?
    /// 11/20: the photos the relay lists for this iPhone now. Only these take
    /// a heart (the relay refuses older ones); nil until the first read.
    @Published private(set) var heartablePhotoIDs: Set<String>?
    /// 11/20: people hidden or blocked here. Their hearts are not shown or counted.
    @Published private(set) var hiddenPeople: Set<String> = []
    /// 11/20: more photos wait on the relay than this pass could fetch within
    /// the iPhone's call limit; the rest follow by themselves.
    @Published private(set) var morePhotosComing = false
    private var continueReceiving: Task<Void, Never>?

    let windowID: String
    let client: any GroupWindowMediaClient
    /// Set for a window this iPhone has left: its kept photos only.
    let formerName: String?
    private let store: GroupWindowLocalPhotoStore
    private let moderation: any MomentModerating

    init(client: any GroupWindowMediaClient, windowID: String, formerName: String? = nil,
         store: GroupWindowLocalPhotoStore = .shared,
         moderation: any MomentModerating = GroupWindowClientProvider.moderation) {
        self.client = client
        self.windowID = windowID
        self.formerName = formerName
        self.store = store
        self.moderation = moderation
        // 11/7 ("サクサク"): the name and state this iPhone already has, from
        // the first frame, instead of 「まど」 and a spinner until the relay answers.
        listedWindow = GroupWindowListNavigation.shared.listedWindows[windowID]
        if let cached = GroupWidgetCache.entry(windowID: windowID) {
            knownName = cached.windowName
            knowsPhotos = true
        }
    }

    /// The list's last read of this window, shown until the relay answers.
    /// Also opens the picker. Preparing a delivery still waits for the relay.
    @Published private(set) var listedWindow: GroupWindow?
    /// The name kept on this iPhone from an earlier visit (11/7).
    @Published private(set) var knownName: String?
    /// This window was read here before (or just now), so no kept photos
    /// means none yet, not "still loading" (11/7).
    @Published private(set) var knowsPhotos = false
    /// 11/26: the first read of this opening is done (the relay answered or
    /// failed). Until then no 「まだ写真はありません」: kept photos may still
    /// be on their way (96b: a まど with photos showed as empty for a moment).
    @Published private(set) var finishedFirstRead = false

    var shownWindow: GroupWindow? { isGone ? nil : window ?? listedWindow }
    var shownName: String? { window?.name ?? formerName ?? listedWindow?.name ?? knownName }

    var isFormer: Bool { formerName != nil }
    /// The relay no longer counts this iPhone in the window: its owner ended
    /// it, or took this person out. Nothing can be sent; what arrived stays
    /// (11/6: 「写真を届ける」 stayed and failed every time).
    @Published private(set) var isGone = false

    var isPaused: Bool { window.map(GroupWindowPresentation.isPaused) ?? false }

    private func acceptsPhoto(_ candidate: GroupWindow?) -> Bool {
        guard !isFormer, !isGone, let candidate else { return false }
        return GroupWindowPhotoSelection.acceptsPhoto(candidate)
    }

    var eligibleCameraParticipant: String? {
        guard let window = shownWindow, acceptsPhoto(window),
              window.activeMembers.contains(where: { $0.id == window.myParticipantID }) else { return nil }
        return window.myParticipantID
    }

    var canChoosePhoto: Bool { acceptsPhoto(shownWindow) && !isSending && !isPreparing }
    var canSend: Bool { acceptsPhoto(window) && !isSending && !isPreparing }

    /// A selection made from the list's snapshot joins the opening read, including
    /// its failure path. A later selection after a failed read retries the window.
    private func waitForDeliveryWindow() async -> Bool {
        if window == nil && finishedFirstRead {
            guard await loadWindow() else { return false }
        } else if window == nil {
            for await (reply, finished) in $window.combineLatest($finishedFirstRead).values {
                if reply != nil || finished { break }
            }
        }
        return !Task.isCancelled && acceptsPhoto(window)
    }

    /// A checked photo waiting on the confirmation screen.
    struct PreparedPhoto: Identifiable {
        let id = UUID()
        let jpeg: Data
        /// Kept for a retry, so a photo the relay already took is not sent twice.
        var operationID = UUID()
        var source: WindowPhotoSource? = nil
    }

    /// A photo not delivered yet, with its ひとこと for 「もう一度届ける」.
    struct FailedDelivery {
        let photo: PreparedPhoto
        let memo: String
        var confirmationPhotoID: String? = nil
    }

    func imageURL(for entry: GroupWindowLocalPhotoStore.Entry) async -> URL? {
        await store.imageURL(photoID: entry.id, windowID: windowID)
    }

    /// Who this iPhone is in the window: from the relay, or as last remembered.
    private var rememberedMe: String?
    /// Hearts tapped here and not yet confirmed: photo → the state the
    /// person wants now (11/20: only this last state is sent).
    private var pendingHearts: [String: Bool] = [:]
    /// The relay's last answer for a photo with a tap on its way.
    private var confirmedHearts: [String: [GroupHeart]] = [:]
    /// One heart request at a time per photo.
    private var sendingHearts = Set<String>()
    /// 11/25: photos already sent again by themselves after leaving the app
    /// cut their send: only once, then 「もう一度届ける」 is the person's.
    private var resentAfterLeaving = Set<UUID>()
    private var me: String? { window?.myParticipantID ?? rememberedMe }
    var outgoingParticipant: String? { shownWindow?.myParticipantID ?? rememberedMe }

    func myHeartIsActive(_ photoID: String) -> Bool {
        guard let me else { return false }
        return hearts[photoID]?.contains { $0.participantID == me && $0.active } ?? false
    }

    /// The hearts shown and counted: not from someone hidden or blocked here (11/20).
    func shownHearts(_ photoID: String) -> [GroupHeart] {
        (hearts[photoID] ?? []).filter { $0.active && !hiddenPeople.contains($0.participantID) }
    }

    /// 11/24 (F4): a person's name as 「メンバー」 shows it (the まど's own
    /// list), so their circle has the same letter and colour everywhere.
    /// Someone no longer listed keeps the name the photo or heart carried.
    func memberName(_ participantID: String, fallback: String) -> String {
        shownWindow?.members.first { $0.id == participantID }?.displayName ?? fallback
    }

    /// 11/24 (V3): who sent a heart, as the opened photo shows them: this
    /// iPhone's person is 「あなた」; someone who left has no name (nil).
    func heartGiver(_ heart: GroupHeart) -> (avatarName: String, shownName: String?) {
        if let me, heart.participantID == me {
            return (memberName(me, fallback: heart.displayName), NSLocalizedString("あなた", comment: ""))
        }
        let name = memberName(heart.participantID, fallback: heart.displayName)
        let left = shownWindow?.members.contains { $0.id == heart.participantID } == false
            && heart.displayName == GroupHeartGivers.formerMemberName
        return left ? ("", nil) : (name, name)
    }

    /// Whether the relay still takes a heart for this photo (11/20): it
    /// does for the photos it lists for this iPhone, 7 days after arrival.
    func acceptsHearts(_ photoID: String) -> Bool {
        guard !isFormer, !isGone else { return false }
        return heartablePhotoIDs?.contains(photoID) ?? true
    }

    private func loadHiddenPeople() async {
        let hidden = Set((await store.knownWindows().first { $0.id == windowID }?.hiddenMembers ?? []).map(\.id))
        if hiddenPeople != hidden { hiddenPeople = hidden }
    }

    /// Photos and hearts already kept on this iPhone appear at once, before the relay answers.
    func showStored() async {
        if entries.isEmpty { entries = await store.entries(windowID: windowID) }
        if hearts.isEmpty { hearts = await store.hearts(windowID: windowID) }
        if rememberedMe == nil { rememberedMe = await store.myParticipantID(windowID: windowID) }
        await loadHiddenPeople()
        // Read here before: its name, and an empty window shows as empty at once (11/7).
        if let known = await store.knownWindows().first(where: { $0.id == windowID }) {
            if knownName == nil { knownName = known.name }
            knowsPhotos = true
        }
        showedStored = true
    }

    /// Set once the first read above is done, after the report records.
    /// 11/22 (D): published, so a tile reads its hearts as kept, not before.
    @Published private(set) var showedStored = false

    /// 11/22 (D): the ♡ count each of this person's own photos showed last
    /// on this iPhone. Read once per opening; written with `markSeen`, never
    /// while scrolling.
    private lazy var heartsShown: [String: Int] = GroupHeartsShown.load(windowID: windowID)
    private var heartsShownChanged = false

    /// Whether `count` is more than this photo showed last here: hearts
    /// arrived since. A photo with no record yet is only recorded.
    func takeArrivedHearts(_ photoID: String, count: Int) -> Bool {
        guard showedStored else { return false }
        let last = heartsShown[photoID]
        guard last != count else { return false }
        heartsShown[photoID] = count
        heartsShownChanged = true
        return last.map { count > $0 } ?? false
    }

    /// Keeps the counts above for this person's own photos still here only.
    func saveHeartsShown() {
        guard heartsShownChanged else { return }
        heartsShownChanged = false
        let own = Set(entries.lazy.filter(\.isOwn).map(\.id))
        GroupHeartsShown.save(heartsShown.filter { own.contains($0.key) }, windowID: windowID)
    }

    /// Back from the members screen, where a hidden person may have been
    /// shown again (11/7, W10): the kept photos as they are now.
    func reloadStored() async {
        // The first appearance waits for showStored, which runs after the
        // report records load, so a reported photo is never drawn bare (11/7).
        guard showedStored else { return }
        entries = await store.entries(windowID: windowID)
        await loadHiddenPeople()
    }

    /// Reads the window, keeps every new photo on this iPhone, then tells the
    /// relay it arrived. A failed step keeps what is already shown.
    /// Opening the まど, pulling to refresh, 「もう一度」: the person's own read
    /// (1115s). A background pass calls `sync(background: true)`: automatic.
    func sync() async { await SharingPersonAction.run { await sync(background: false) } }

    func sync(background: Bool) async { await sync(background: background, newestOnly: false) }

    /// `newestOnly` (11/22, A4): the まど list's pass for its cards. The same
    /// read, check and keep as opening the まど, for the newest listed photo
    /// alone; the rest come when the まど is opened.
    func sync(background: Bool, newestOnly: Bool) async {
        guard !Task.isCancelled else { return }
        if isFormer {
            // A window this iPhone left: only what is kept here.
            entries = await store.entries(windowID: windowID)
            knowsPhotos = true
            finishedFirstRead = true
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            var latest = try await client.window(id: windowID)
            if !background, latest.state == .rotationRequired, latest.canManage {
                // Someone left: the creator's iPhone renews the key, so the window goes on.
                do {
                    latest = try await client.rotate(
                        windowID: windowID, operation: GroupOperation(expectedRevision: latest.revision))
                } catch GroupClientError.staleRevision {
                    // 11/21s: renewed meanwhile by the list's or a notification's
                    // pass (the relay takes one): the window as it is now.
                    if let fresh = try? await client.window(id: windowID) { latest = fresh }
                } catch {}
            }
            if !background, latest.canManage, latest.deliveryStatus == .paused,
               await client.connectMembershipIfPresent(),
               let fresh = try? await client.window(id: windowID) {
                // 12/26: a first window is made before Plus. A membership
                // started since is tied to its owner here, so the window goes on.
                latest = fresh
            }
            window = latest
            if !GroupDeliverySuggestions.canDeliver(latest) { GroupDeliverySuggestions.remove(windowID) }
            // 11/20: names for blocks kept across a reinstall (GroupWindowKept).
            await store.remember(windowID: windowID, name: latest.name, myParticipantID: latest.myParticipantID,
                                 memberNames: Dictionary(latest.members.map { ($0.id, $0.displayName) },
                                                         uniquingKeysWith: { first, _ in first }))
            let photos = try await client.photos(windowID: windowID)
            // 11/20: the relay lists a photo only while it holds it for this
            // iPhone (7 days after arrival). Hearts already known for older
            // photos stay; only listed photos take the relay's newer answer.
            let listed = Set(photos.map(\.id))
            let kept = Set(await store.entries(windowID: windowID).map(\.id))
            var merged = hearts.filter { listed.contains($0.key) || kept.contains($0.key) }
            for photo in photos { merged[photo.id] = photo.hearts }
            hearts = merged
            heartablePhotoIDs = listed
            // 11/21s: a photo the relay stopped listing well before its time
            // was taken down (the moderation team, or its sender's data
            // deleted): it leaves the home screen with this pass (opening,
            // a notification, the background refresh), not later.
            if let production = client as? ProductionGroupWindowClient {
                let until = await production.listedUntil(windowID: windowID, photoIDs: listed)
                GroupWidgetCache.noteListedPhotos(windowID: windowID, listed: until)
            }
            // The relay's list may predate a tap still on its way; keep the tap.
            for (photoID, wanted) in pendingHearts { applyMyHeart(wanted, to: photoID) }
            await store.saveHearts(hearts, windowID: windowID)
            await loadHiddenPeople()
            var waiting: GroupPhotoModeration.Verdict?
            await GroupSafety.shared.loadRecords(windowID: windowID)
            // 11/20: a block or unblock not sent yet goes before anything else.
            await GroupSafety.shared.sendPendingBlocks(windowID: windowID)
            // 11/21e: a report that did not reach the team goes again (quiet).
            if !background { let id = windowID; Task { await GroupSafety.shared.catchUp(windowIDs: [id]) } }
            var triedNew = false
            defer {
                // The まど tab's badge and the list's new marks read again (11/7, W1).
                if triedNew { NotificationCenter.default.post(name: .groupWindowNewPhotosDidChange, object: nil) }
            }
            var stopped = false
            let receiving = newestOnly
                ? (photos.max(by: { $0.createdAt < $1.createdAt }).map { [$0] } ?? [])
                : photos
            for photo in receiving {
                try Task.checkCancellation()
                guard !(await store.contains(photoID: photo.id, windowID: windowID)) else { continue }
                triedNew = true
                switch await receive(photo, me: latest.myParticipantID) {
                case .waiting(let deferred): waiting = deferred
                case .mustWait: stopped = true
                case .kept, .failed: break
                }
                // Each photo shows as soon as it is kept, not after all of them.
                entries = await store.entries(windowID: windowID)
                // 11/20: the call limit (or the connection) ran out: the rest
                // come by themselves, and the window says more are coming.
                if stopped { break }
            }
            morePhotosComing = stopped
            // The list's newest-only pass has no page to fill: its model goes
            // away with the pass, so a later receive never runs (weak self).
            if stopped { receiveLater() }
            // 11/20: receipts that did not reach the relay are sent again, so
            // it does not keep a photo this iPhone already has for 30 days.
            if !stopped { await client.retryAcknowledgements(windowID: windowID, listed: listed) }
            receiveNotice = waiting.map(GroupPhotoModeration.receiveMessage)
            message = nil
            isGone = false
            let outbox = WindowDeliveryQueue.shared
            for saved in await client.stagedDeliveries(windowID: windowID) where saved.stagedParticipantID == latest.myParticipantID {
                outbox.restore(saved, windowID: windowID, participantID: latest.myParticipantID)
                if let id = saved.confirmationPhotoID,
                   let sent = photos.first(where: { $0.id == id && $0.senderParticipantID == latest.myParticipantID }),
                   outbox.items[saved.operationID]?.preview.record.phase == .unconfirmed,
                   await store.contains(photoID: id, windowID: windowID) {
                    await client.discardPendingDelivery(operationID: saved.operationID)
                    outbox.confirmed(saved.operationID, photo: sent, window: latest)
                }
            }
            for (operation, item) in outbox.items where item.preview.record.phase == .delivered
                && item.preview.record.windowID == windowID && item.preview.record.participantID == latest.myParticipantID {
                if let sent = photos.first(where: { $0.id == item.preview.record.photoID && $0.senderParticipantID == latest.myParticipantID }),
                   await store.contains(photoID: sent.id, windowID: windowID) {
                    await client.discardPendingDelivery(operationID: operation)
                    outbox.confirmed(operation, photo: sent, window: latest)
                }
            }
            // A photo whose sending stopped when the app closed: offer it again.
            if failedDelivery == nil, !isSending, latest.state == .active,
               let pending = await client.pendingDelivery(windowID: windowID) {
                failedDelivery = FailedDelivery(
                    photo: PreparedPhoto(jpeg: pending.jpeg, operationID: pending.operationID),
                    memo: pending.caption ?? "", confirmationPhotoID: pending.confirmationPhotoID)
            }
            if let pending = failedDelivery, let photoID = pending.confirmationPhotoID,
               photos.contains(where: { $0.id == photoID && $0.senderParticipantID == latest.myParticipantID }),
               await store.contains(photoID: photoID, windowID: windowID) {
                await client.discardPendingDelivery(operationID: pending.photo.operationID)
                failedDelivery = nil
                if let sent = photos.first(where: { $0.id == photoID }) {
                    GroupDeliverySuggestions.rememberDelivery(to: windowID, at: sent.createdAt)
                    GroupDeliverySuggestions.donate(latest)
                }
                completeDelivery(operationID: pending.photo.operationID)
            }
        } catch GroupClientError.notMember {
            window = nil; failedDelivery = nil; message = nil; isGone = true; morePhotosComing = false
            GroupDeliverySuggestions.left(windowID)
        } catch is CancellationError {
            // 11/26: a read the app itself stopped (the screen went away or
            // opened again; the transport turns URLError.cancelled into this)
            // is not a failure: no 「まどを読み込めませんでした」, the next read goes on.
        } catch {
            message = GroupWindowPresentation.message(for: error)
            reloadMessage = message
            morePhotosComing = false
        }
        knowsPhotos = true
        entries = await store.entries(windowID: windowID)
        finishedFirstRead = true
        await updateHomeScreenPhoto()
    }

    /// The Widget reads only this copy, written after verification and the
    /// on-device check. Hidden and reported photos are never handed over.
    /// The window's name comes from the widget's own copy when the relay
    /// could not be read, so hiding or reporting offline still takes the
    /// photo off the home screen (11/6).
    func updateHomeScreenPhoto() async {
        if isGone || window?.state == .closed {
            try? GroupWidgetCache.remove(windowID: windowID)
            return
        }
        guard !isFormer, let windowName = window?.name ?? GroupWidgetCache.entry(windowID: windowID)?.windowName
                ?? listedWindow?.name ?? (GroupWidgetCache.missingEntry(windowID: windowID) == .ended ? nil : knownName) else { return }
        await GroupWidgetCache.refreshKept(windowID: windowID, store: store, windowName: windowName,
                                           isPaused: shownWindow.map(GroupWindowPresentation.isPaused)) { photoID in
            self.hearts[photoID] == nil ? nil : self.myHeartIsActive(photoID)
        }
    }

    /// What happened to one photo of a sync.
    private enum ReceiveOutcome {
        case kept
        /// Waits for the safety check (kept on the relay until then).
        case waiting(GroupPhotoModeration.Verdict)
        /// The iPhone's call limit or the connection ran out: stop this pass.
        case mustWait
        /// This photo alone could not be read; the next one is tried.
        case failed
    }

    /// The automatic budget or the iPhone's own limit is spent now (1115s).
    private static var callLimitReached: Bool {
        let budget = SharingAutoCallBudget.shared
        if budget.pausedUntil() != nil || budget.allCalls() >= SharingAutoCallBudget.devicePerMinute { return true }
        return !SharingAutoCallBudget.isPersonAction && budget.automaticCalls() >= SharingAutoCallBudget.perMinute
    }

    /// 11/20: the rest of the photos, once the call limit allows (automatic).
    private func receiveLater() {
        guard continueReceiving == nil else { return }
        let wait = max(15, (SharingAutoCallBudget.shared.pausedUntil()?.timeIntervalSinceNow ?? 0) + 1)
        continueReceiving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.continueReceiving = nil
            await SharingPersonAction.automatic { await self.sync(background: true) }
        }
    }

    @discardableResult
    private func receive(_ photo: GroupPhoto, me: String,
                         outgoingOperationID: UUID? = nil) async -> ReceiveOutcome {
        do {
            let incoming = try await client.fetchPhoto(photoID: photo.id, windowID: windowID)
            let verifiedMomentID = incoming.verified?.clientMomentID
            let isOwn = incoming.photo.senderParticipantID == me
            let alreadyReceived: Bool
            if let verifiedMomentID {
                alreadyReceived = try await store.hasReceived(verifiedMomentID: verifiedMomentID, windowID: windowID)
            } else {
                alreadyReceived = false
            }
            // A sent photo was checked before sending. A replay is not shown
            // or written again: the store rechecks its signed ID before saving.
            let verdict: GroupPhotoModeration.Verdict
            if isOwn || alreadyReceived {
                verdict = .safe
            } else {
                verdict = await GroupPhotoModeration.check(incoming.jpeg, with: moderation)
            }
            // Keep it unacknowledged; it is tried again next time.
            guard verdict != .retryLater else { return .waiting(verdict) }
            let store = self.store
            let windowID = self.windowID
            let hidden = verdict == .hidden
            try await client.keep(incoming, outgoingOperationID: outgoingOperationID) { kept, jpeg in
                if alreadyReceived {
                    // Forgetting a window between the two checks must not
                    // turn an acknowledged replay into an unchecked write.
                    guard let verifiedMomentID,
                          try await store.hasReceived(verifiedMomentID: verifiedMomentID, windowID: windowID)
                    else { throw GroupClientError.invalidResponse }
                    return
                }
                try await store.save(
                    .init(
                        id: kept.id,
                        senderParticipantID: kept.senderParticipantID,
                        senderDisplayName: kept.senderDisplayName,
                        createdAt: kept.createdAt,
                        isHidden: hidden,
                        isOwn: isOwn, caption: hidden ? nil : kept.caption
                    ),
                    jpeg: hidden ? nil : jpeg,
                    windowID: windowID,
                    verifiedMomentID: verifiedMomentID
                )
                await self.updateHomeScreenPhoto()
            }
            return .kept
        } catch is CancellationError {
            return .mustWait
        } catch GroupClientError.offline {
            return .mustWait
        } catch {
            // Leave it for the next sync; the relay keeps it until acknowledged.
            // A call the limit refused is not this photo's fault (11/20).
            return Self.callLimitReached ? .mustWait : .failed
        }
    }

    func keepStagedReceipt(_ photo: GroupPhoto, participantID: String, operationID: UUID) async {
        await receive(photo, me: participantID, outgoingOperationID: operationID)
        entries = await store.entries(windowID: windowID)
        NotificationCenter.default.post(name: .groupWindowNewPhotosDidChange, object: nil)
    }

    func checkStagedReceipt(photoID: String) async {
        if isSyncing {
            for await syncing in $isSyncing.values { if !syncing { break } }
        }
        if !entries.contains(where: { $0.id == photoID }) { await sync() }
    }

    func showDailyPhotoLimit() {
        reloadMessage = nil
        message = GroupWindowPresentation.dailyPhotoLimitMessage
    }

    /// Reads and checks a picked photo, before the confirmation screen.
    /// Nothing is sent here.
    func prepare(_ item: PhotosPickerItem, forCard: Bool = false) async -> PreparedPhoto? {
        await prepare(source: .library, forCard: forCard) { try await item.loadTransferable(type: PickedGroupPhoto.self) }
    }

    func prepare(capture: UIImage, forCard: Bool = false) async -> PreparedPhoto? {
        await prepare(source: .camera, forCard: forCard) {
            try await Task.detached(priority: .userInitiated) { try PickedGroupPhoto.captured(capture) }.value
        }
    }

    private func prepare(source: WindowPhotoSource, forCard: Bool, load: () async throws -> PickedGroupPhoto?) async -> PreparedPhoto? {
        guard forCard || canChoosePhoto else { return nil }
        let participant = shownWindow?.myParticipantID
        isPreparing = true
        sendCompleted = false
        defer { isPreparing = false }
        if !forCard { guard await waitForDeliveryWindow(), window?.myParticipantID == participant else { return nil } }
        guard let picked = try? await load() else {
            message = NSLocalizedString("写真を読み込めませんでした。別の写真でお試しください。", comment: "")
            return nil
        }
        if let reason = GroupPhotoModeration.sendMessage(
            await GroupPhotoModeration.check(picked.jpeg, with: moderation)) {
            message = reason
            return nil
        }
        guard !Task.isCancelled, forCard || (acceptsPhoto(window) && window?.myParticipantID == participant) else { return nil }
        message = nil
        return PreparedPhoto(jpeg: picked.jpeg, source: source)
    }

    private func completeDelivery(operationID: UUID) {
        GroupFirstPhotoMemory.forget(windowID: windowID)
        sendCompleted = true
        UsageCounter.shared.windowPhotoDelivered(operation: operationID)
    }

    enum DeliveryResult {
        case delivered, dailyLimit, failed
    }

    private func refreshAfterDelivery() async {
        await sync()
        if let window, !isGone { GroupDeliverySuggestions.donate(window) }
    }

    /// Sends the confirmed photo with its ひとこと (encrypted with the window's
    /// key). Sending never writes the photo's own memo: the memo is this
    /// iPhone's alone, the ひとこと is the まど's (11/9, one-way).
    @discardableResult
    func deliver(_ prepared: PreparedPhoto, memo: String, waitForRefresh: Bool = true) async -> DeliveryResult {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard canSend, let me = window?.myParticipantID else {
                // 11/21e: the window stopped or ended while the confirm sheet
                // was open: its state is said, never nothing. A window that
                // only waits (paused, key renewal) keeps the photo to resend.
                if !isSending && !isPreparing { holdUndeliverable(prepared, memo: memo) }
                return .failed
            }
            isSending = true
            sendCompleted = false
            // Only this photo's own retry clears its row; a different photo sent
            // meanwhile leaves the earlier undelivered one offered (11/7).
            if failedDelivery?.photo.operationID == prepared.operationID { failedDelivery = nil }
            defer { isSending = false }
            // 11/25: switching apps right after 「届ける」 must not read as
            // no internet. The app keeps running for a short while
            // (SharingPersonAction), and a send cut anyway is sent again here.
            let leaveMark = AppLeaveCounter.shared.mark()
            // 11/20: a block not sent yet reaches the relay before a new photo does.
            await GroupSafety.shared.sendPendingBlocks(windowID: windowID)
            do {
                let operationID = prepared.operationID
                UsageCounter.shared.rememberWindowPhoto(prepared.source, operation: operationID)
                let sent = try await client.sendPhoto(normalizedJPEG: prepared.jpeg, caption: memo,
                                                      windowID: windowID, operationID: operationID)
                GroupDeliverySuggestions.rememberDelivery(to: windowID, at: sent.createdAt)
                await receive(sent, me: me, outgoingOperationID: operationID)
                completeDelivery(operationID: operationID)
                isSending = false
                message = nil
                if waitForRefresh {
                    await refreshAfterDelivery()
                } else {
                    Task { await self.refreshAfterDelivery() }
                }
                return .delivered
            } catch let pending as GroupDeliveryConfirmationPending {
                // 11/25: never 「届けています…」 and a sentence at once.
                isSending = false
                failedDelivery = FailedDelivery(photo: prepared, memo: memo, confirmationPhotoID: pending.photoID)
                message = NSLocalizedString("届いたか確かめています。", comment: "")
                await sync()
                return sendCompleted ? .delivered : .failed
            } catch {
                // The same operation resends safely, unless the window's key changed.
                let keepsOperation: Bool
                switch error as? GroupClientError {
                case .some(.staleEpoch), .some(.rotationPending), .some(.idempotencyConflict),
                     // 11/20: the relay refused the reservation for good (the
                     // members changed, or it ran out), so nothing was delivered.
                     .some(.staleRevision), .some(.reservationExpired): keepsOperation = false
                default: keepsOperation = true
                }
                // 11/25: cut by leaving the app, not by the network: once the
                // app is back, the same operation goes again (the relay keeps
                // one photo per operation, so it is never delivered twice).
                // The button keeps 「届けています…」 meanwhile, with no error.
                if keepsOperation, SendAfterLeaving.resendsByItself(
                    error, leftDuringSend: AppLeaveCounter.shared.left(since: leaveMark),
                    alreadyResent: resentAfterLeaving.contains(prepared.operationID)) {
                    resentAfterLeaving.insert(prepared.operationID)
                    await SendAfterLeaving.untilActive()
                    isSending = false
                    let result = await deliver(prepared, memo: memo, waitForRefresh: waitForRefresh)
                    resentAfterLeaving.remove(prepared.operationID)
                    return result
                }
                // 11/25: the spinner ends before the sentence shows.
                isSending = false
                message = Self.deliveryMessage(for: error)
                if error as? GroupClientError == .dailyLimit {
                    // 11/22 (1122n): today's limit is not a failure. Nothing was
                    // delivered and 「もう一度届ける」 could not work until tomorrow,
                    // so the photo is not kept to resend: it is chosen again then.
                    UsageCounter.shared.forgetWindowPhoto(operation: prepared.operationID)
                    await client.discardPendingDelivery(operationID: prepared.operationID)
                } else if !(error is GroupSubscriptionError) {
                    var retry = prepared
                    if !keepsOperation {
                        // The old sealed copy can no longer be sent; the retry seals anew.
                        await client.discardPendingDelivery(operationID: prepared.operationID)
                        retry.operationID = UUID()
                        retry.source = prepared.source ?? UsageCounter.shared.windowPhotoSource(operation: prepared.operationID)
                        UsageCounter.shared.forgetWindowPhoto(operation: prepared.operationID)
                    }
                    failedDelivery = FailedDelivery(photo: retry, memo: memo)
                }
                let reason = message
                await sync()
                // A sync that works must not erase why this photo was not sent.
                if message == nil, !isGone { message = reason }
                return error as? GroupClientError == .dailyLimit ? .dailyLimit : .failed
            }
        }
    }

    /// 11/21e: 「届ける」 pressed after the window stopped taking photos.
    private func holdUndeliverable(_ prepared: PreparedPhoto, memo: String) {
        // A window this iPhone is no longer in already says so on its page.
        if isFormer || isGone { return }
        message = Self.undeliverableMessage(for: window)
        if window?.state == .closed { return }
        failedDelivery = FailedDelivery(photo: prepared, memo: memo)
    }

    static func undeliverableMessage(for room: GroupWindow?) -> String {
        if room?.state == .closed { return GroupWindowPresentation.message(for: GroupWindowManagementError.closed) }
        if let room, GroupWindowPresentation.isPaused(room) {
            return GroupWindowPresentation.message(for: GroupSubscriptionError.windowPaused)
        }
        // 12/26: a first window before its first photo.
        if let room, room.state == .active, room.awaitsFirstPhoto, !room.deliveryOpenToMe {
            return GroupWindowPresentation.firstPhotoNote(room)
        }
        if room?.state == .rotationRequired { return GroupWindowPresentation.message(for: GroupClientError.rotationPending) }
        return NSLocalizedString("このまどには、いま写真を届けられません。", comment: "")
    }

    /// After a failed send: what happened to that photo, and what to do next.
    static func deliveryMessage(for error: Error) -> String {
        switch error as? GroupClientError {
        case .some(.offline):
            return NSLocalizedString("インターネットにつながらず、届けられませんでした。つながったら「もう一度届ける」を押してください。", comment: "")
        case .some(.unavailable), .some(.staleRevision), .some(.reservationExpired):
            return NSLocalizedString("うまく届けられませんでした。少し待ってから「もう一度届ける」を押してください。", comment: "")
        default:
            return GroupWindowPresentation.message(for: error)
        }
    }

    /// 11/25: the ひとこと this photo was sealed with, while a send of it may
    /// still reach the relay (it is sent again as it is: a changed ひとこと
    /// under the same operation is refused). Nil when it can be edited.
    func sentMemo(for prepared: PreparedPhoto) -> String? {
        Self.sentMemo(failed: failedDelivery, for: prepared)
    }

    static func sentMemo(failed: FailedDelivery?, for prepared: PreparedPhoto) -> String? {
        guard let failed, failed.photo.operationID == prepared.operationID else { return nil }
        return failed.memo
    }

    /// 11/25: the confirmation sheet holds still while 「届けています…」, and
    /// after a send that may have reached the relay.
    func locksCaption(for prepared: PreparedPhoto) -> Bool {
        Self.locksCaption(isSending: isSending, failed: failedDelivery, for: prepared)
    }

    static func locksCaption(isSending: Bool, failed: FailedDelivery?, for prepared: PreparedPhoto) -> Bool {
        isSending || sentMemo(failed: failed, for: prepared) != nil
    }

    func retryFailedDelivery() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard let failed = failedDelivery else { return }
            await deliver(failed.photo, memo: failed.memo)
        }
    }

    func discardFailedDelivery() {
        if let operationID = failedDelivery?.photo.operationID {
            UsageCounter.shared.forgetWindowPhoto(operation: operationID)
            Task { await client.discardPendingDelivery(operationID: operationID) }
        }
        failedDelivery = nil
        message = nil
    }

#if DEBUG
    /// Screen check only (11/25): the confirmation sheet while 「届けています…」.
    func showFixtureSending() -> PreparedPhoto? {
        guard let jpeg = AppStoreScreenshotFixture.image(for: "app-store-screenshot-fixture-4")?
            .jpegData(compressionQuality: 0.8) else { return nil }
        isSending = true
        return PreparedPhoto(jpeg: jpeg)
    }

    /// Screen check only (11/26): the same photo before 「届ける」.
    func showFixtureSendSheet() -> PreparedPhoto? {
        guard let jpeg = AppStoreScreenshotFixture.image(for: "app-store-screenshot-fixture-4")?
            .jpegData(compressionQuality: 0.8) else { return nil }
        return PreparedPhoto(jpeg: jpeg)
    }

    /// Screen check only: shows the 「もう一度届ける」 row with a fixture photo.
    func showFixtureFailedDelivery() {
        guard let jpeg = AppStoreScreenshotFixture.image(for: "app-store-screenshot-fixture-4")?
            .jpegData(compressionQuality: 0.8) else { return }
        message = Self.deliveryMessage(for: GroupClientError.offline)
        failedDelivery = FailedDelivery(photo: PreparedPhoto(jpeg: jpeg), memo: "")
    }
#endif

    // MARK: Keeping a received photo

    /// 「お気に入りに追加」: the same copy into the Photos app as the
    /// two-person window, then the ordinary favorite, so it can join albums.
    /// The ひとこと is never copied into the memo; the photo screen shows it
    /// read-only beside 「○○から」 (11/9).
    func addToFavorites(_ entry: GroupWindowLocalPhotoStore.Entry) async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard !entry.isOwn, !entry.isHidden else { return }
            addingFavoriteID = entry.id
            defer { addingFavoriteID = nil }
            let service = ReceivedPhotoMemoryImportService()
            do {
                var identifier = entry.favoriteLocalIdentifier
                if identifier == nil {
                    guard let url = await store.imageURL(photoID: entry.id, windowID: windowID),
                          let jpeg = try? Data(contentsOf: url) else {
                        actionMessage = NSLocalizedString("写真を読み込めませんでした。", comment: "")
                        return
                    }
                    try await service.requestMemoryImportAuthorization()
                    let token = entry.favoriteImportToken ?? UUID()
                    if entry.favoriteImportToken == nil {
                        try await store.setFavoriteImport(photoID: entry.id, windowID: windowID, token: token, localIdentifier: nil)
                    } else {
                        // An earlier copy may have finished before the app stopped.
                        identifier = try? await service.recoverImportedAsset(importToken: token)
                    }
                    if identifier == nil {
                        identifier = try await service.importMemory(
                            MomentPhotoLibraryCopyPayload(jpegData: jpeg, capturedAt: entry.createdAt),
                            importToken: token
                        )
                    }
                    if let identifier {
                        try await store.setFavoriteImport(photoID: entry.id, windowID: windowID,
                                                          token: token, localIdentifier: identifier)
                    }
                }
                guard let favorite = identifier else { throw ReceivedPhotoMemoryImportError.importFailed }
                try SharedLikeStore.set(localIdentifier: favorite, isLiked: true, source: "received-memory")
                NotificationCenter.default.post(name: .receivedMemoryImportNeedsRefresh, object: favorite)
                entries = await store.entries(windowID: windowID)
                actionMessage = NSLocalizedString("お気に入りに追加しました。写真アプリにも保存しました。", comment: "")
            } catch {
                entries = await store.entries(windowID: windowID)
                actionMessage = (error as? LocalizedError)?.errorDescription
                    ?? NSLocalizedString("お気に入りに追加できませんでした。少し待ってから、もう一度お試しください。", comment: "")
            }
        }
    }

    /// Removes a photo from this iPhone only.
    func remove(_ entry: GroupWindowLocalPhotoStore.Entry) async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            do {
                try await store.remove(photoID: entry.id, windowID: windowID)
            } catch {
                actionMessage = NSLocalizedString("消せませんでした。もう一度お試しください。", comment: "")
                return
            }
            Self.withdrawSavedCopies([entry])
            entries = await store.entries(windowID: windowID)
            await updateHomeScreenPhoto()
        }
    }

    /// 11/20: a photo removed, reported or blocked here is no longer shown by
    /// the app anywhere, its 「お気に入りに追加」 copy included: the like is
    /// cleared and the copy leaves the app's own photos (albums, works,
    /// widgets) as a hidden photo does. The Photos app's copy is not touched.
    static func withdrawSavedCopies(_ entries: [GroupWindowLocalPhotoStore.Entry]) {
        let identifiers = entries.filter { !$0.isOwn }.compactMap(\.favoriteLocalIdentifier)
        guard !identifiers.isEmpty else { return }
        for identifier in identifiers {
            _ = try? SharedLikeStore.set(localIdentifier: identifier, isLiked: false, source: "received-memory")
        }
        NotificationCenter.default.post(name: .groupWindowSavedCopiesWithdrawn, object: identifiers)
    }

    /// Blocks this person here; they are not told. 11/8: 「表示しない」 was
    /// folded into ブロック, so the window offers only ブロック and 通報.
    /// People hidden before stay hidden (their saved state is kept as it was).
    func blockSender(of entry: GroupWindowLocalPhotoStore.Entry) async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            // Read before hiding: afterwards the entries list leaves them out.
            let theirs = await store.entries(windowID: windowID).filter { $0.senderParticipantID == entry.senderParticipantID }
            await store.hide(memberID: entry.senderParticipantID, name: entry.senderDisplayName, windowID: windowID, blocked: true)
            Self.withdrawSavedCopies(theirs)
            await loadHiddenPeople()
            entries = await store.entries(windowID: windowID)
            await updateHomeScreenPhoto()
            // 11/8: where to undo it is said here only, once.
            actionMessage = String(format: NSLocalizedString("%@をブロックしました。設定の「ブロックした人」から戻せます。", comment: ""), "\(GroupDisplayName.withSan(entry.senderDisplayName))")
        }
    }

    /// For a window this iPhone left: deletes every kept photo.
    func forgetFormerWindow() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            await store.forget(windowID: windowID)
            try? GroupWidgetCache.remove(windowID: windowID)
        }
    }

    /// Reads only the window (state, name, members), so a delivery from a
    /// photo's detail can check it without downloading every photo.
    func loadWindow() async -> Bool {
        await SharingPersonAction.run {
            do {
                window = try await client.window(id: windowID)
                message = nil
                return true
            } catch GroupClientError.notMember {
                window = nil
                isGone = true
            } catch is CancellationError {
            } catch {
                message = GroupWindowPresentation.message(for: error)
                reloadMessage = message
            }
            return false
        }
    }

    /// The same checks as a picked photo, for a photo opened in the 写真 tab or an album.
    func prepare(localIdentifier: String, forCard: Bool = false) async -> PreparedPhoto? {
        guard forCard || canChoosePhoto else { return nil }
        let participant = shownWindow?.myParticipantID
        isPreparing = true
        sendCompleted = false
        defer { isPreparing = false }
        if !forCard { guard await waitForDeliveryWindow(), window?.myParticipantID == participant else { return nil } }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let jpeg: Data
        do {
            let source: Data
#if DEBUG && targetEnvironment(simulator)
            // Generated gallery entries have no PHAsset. Keep the real JPEG
            // preparation and moderation path for the delayed-room scenario.
            var fixturePhoto = CommandLine.arguments.contains("--delay-paused-window-reply")
#if MADO_SHARE_CAPTURE
            fixturePhoto = fixturePhoto || CommandLine.arguments.contains("--mado-delivery-capture")
#endif
            if fixturePhoto, client is GroupWindowScreenFixture,
               CommandLine.arguments.contains("--app-store-screenshot-fixture"),
               let image = AppStoreScreenshotFixture.image(for: localIdentifier) {
                guard let data = image.jpegData(compressionQuality: 0.9) else { throw GroupClientError.invalidResponse }
                source = data
            } else {
                source = try await PhotoLibraryJPEGExporter().export(localIdentifier: localIdentifier).jpeg
            }
#else
            source = try await PhotoLibraryJPEGExporter().export(localIdentifier: localIdentifier).jpeg
#endif
#if os(iOS)
            try source.write(to: file, options: [.atomic, .completeFileProtection])
#else
            try source.write(to: file, options: .atomic)
#endif
            jpeg = try MomentShareIngressService().prepare(fromFileURL: file).canonicalJPEG
        } catch {
            message = NSLocalizedString("写真を読み込めませんでした。別の写真でお試しください。", comment: "")
            return nil
        }
        if let reason = GroupPhotoModeration.sendMessage(
            await GroupPhotoModeration.check(jpeg, with: moderation)) {
            message = reason
            return nil
        }
        guard !Task.isCancelled, forCard || (acceptsPhoto(window) && window?.myParticipantID == participant) else { return nil }
        message = nil
        return PreparedPhoto(jpeg: jpeg)
    }

    func toggleHeart(_ photoID: String) async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard acceptsHearts(photoID) else { return }
            let active = !myHeartIsActive(photoID)
            // Show the heart at once; the relay confirms (or corrects) it after.
            if pendingHearts[photoID] == nil { confirmedHearts[photoID] = hearts[photoID] ?? [] }
            pendingHearts[photoID] = active
            applyMyHeart(active, to: photoID)
            // 11/20: one request at a time for a photo. Taps meanwhile change
            // only what is sent next, so the relay ends where the screen ends,
            // and a quick off-and-on sends nothing at all.
            guard sendingHearts.insert(photoID).inserted else { return }
            defer { sendingHearts.remove(photoID) }
            // 11/25: a heart cut by switching apps goes again once the app is back.
            let leaveMark = AppLeaveCounter.shared.mark()
            var heartResent = false
            while let wanted = pendingHearts[photoID] {
                let relayHas = (confirmedHearts[photoID] ?? []).contains { $0.participantID == me && $0.active }
                if wanted == relayHas { pendingHearts[photoID] = nil; break }
                do {
                    let updated = try await client.setHeart(
                        photoID: photoID, windowID: windowID,
                        active: wanted, operationID: UUID()
                    )
                    confirmedHearts[photoID] = updated.hearts
                    hearts[photoID] = updated.hearts
                    if wanted { UsageCounter.shared.count(.madoHeart) }  // Usage (11/7)
                    if let next = pendingHearts[photoID], next != wanted { applyMyHeart(next, to: photoID) }
                    else { pendingHearts[photoID] = nil }
                } catch {
                    // The heart is a state (on or off), so sending it again
                    // never adds a second one.
                    if SendAfterLeaving.resendsByItself(
                        error, leftDuringSend: AppLeaveCounter.shared.left(since: leaveMark),
                        alreadyResent: heartResent) {
                        heartResent = true
                        await SendAfterLeaving.untilActive()
                        continue
                    }
                    pendingHearts[photoID] = nil
                    hearts[photoID] = confirmedHearts[photoID]
                    if error as? GroupClientError == .deliveryExpired {
                        // The relay no longer takes hearts for this photo: its ♥ is shown as unavailable.
                        heartablePhotoIDs?.remove(photoID)
                        if heartablePhotoIDs == nil { heartablePhotoIDs = [] }
                    } else {
                        message = error as? GroupClientError == .dailyLimit
                            ? GroupWindowPresentation.dailyHeartLimitMessage
                            : GroupWindowPresentation.message(for: error)
                    }
                    break
                }
            }
            confirmedHearts[photoID] = nil
            await store.saveHearts(hearts, windowID: windowID)
        }
    }

    private func applyMyHeart(_ active: Bool, to photoID: String) {
        guard let me else { return }
        var current = hearts[photoID] ?? []
        if let index = current.firstIndex(where: { $0.participantID == me }) {
            current[index].active = active
        } else {
            let name = window?.activeMembers.first { $0.id == me }?.displayName ?? NSLocalizedString("あなた", comment: "")
            current.append(GroupHeart(participantID: me, displayName: name, active: active, updatedAt: Date()))
        }
        hearts[photoID] = current
    }
}

/// The app's own cat photos, handed to the window screens so 「写真を届ける」
/// starts from cats rather than the whole Photos library.
struct GroupWindowCatPhotosKey: EnvironmentKey {
    static let defaultValue: [PhotoPresentation] = []
}

extension EnvironmentValues {
    var groupWindowCatPhotos: [PhotoPresentation] {
        get { self[GroupWindowCatPhotosKey.self] }
        set { self[GroupWindowCatPhotosKey.self] = newValue }
    }
}

/// Picks one of the app's cat photos to deliver; the Photos app stays one
/// tap away for anything else.
private struct GroupCatPhotoPickerSheet: View {
    let photos: [PhotoPresentation]
    @Binding var pickedItem: PhotosPickerItem?
    var dismissOnSystemPick = true
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { allPhotos }
    }

    private var photoGrid: some View {
        let choices = photos.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            ForEach(choices) { photo in
                Button {
                    choose(photo.localIdentifier)
                } label: {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay {
                            PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                                                targetPixelSize: CGSize(width: 360, height: 360), networkAccessAllowed: false)
                        }
                        .clipped()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(photo.creationDate ?? .now, style: .date))
                .accessibilityIdentifier("group-window-cat-photo-" + photo.localIdentifier)
            }
        }
    }

    private var allPhotos: some View {
        ScrollView { photoGrid }
            .navigationTitle("届ける写真を選ぶ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) {
                    Label("写真アプリから選ぶ", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                // 11/12 (review, dark): a gray button with words in the text
                // colour, on the sheet's own colour, so it does not vanish.
                .buttonStyle(.bordered)
                .tint(Color.primary)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Color(uiColor: .systemBackground))
                .accessibilityIdentifier("group-window-send-photo-library")
            }
            .onChange(of: pickedItem) { _, item in
                if item != nil && dismissOnSystemPick { dismiss() }
            }
    }
}

private struct GroupLibraryDeliveryRequest: Identifiable {
    let localIdentifier: String
    var source: WindowPhotoSource? = nil
    var id: String { localIdentifier }
}

/// 11/23: 「うちの子を1枚えらぶ」 on the waiting screen after 「参加する」.
struct GroupFirstPhotoChoiceRow: View {
    let windowID: String
    @Environment(\.groupWindowCatPhotos) private var catPhotos
    @State private var chosen: String?
    @State private var showsCatPicker = false
    @State private var pickedItem: PhotosPickerItem?

    var body: some View {
        Group {
            if catPhotos.isEmpty {
                PhotosPicker(selection: $pickedItem, matching: .images, photoLibrary: .shared()) { label }
            } else {
                Button { showsCatPicker = true } label: { label }
            }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("group-join-choose-first-photo")
        .sheet(isPresented: $showsCatPicker) {
            GroupCatPhotoPickerSheet(photos: catPhotos, pickedItem: $pickedItem) { identifier in
                showsCatPicker = false
                remember(identifier)
            }
        }
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            pickedItem = nil
            if let identifier = item.itemIdentifier { remember(identifier) }
        }
        .onAppear { chosen = GroupFirstPhotoMemory.chosen(windowID: windowID) }
    }

    private func remember(_ identifier: String) {
        GroupFirstPhotoMemory.choose(identifier, windowID: windowID)
        chosen = identifier
    }

    private var label: some View {
        HStack(spacing: 12) {
            if let chosen {
                PhotoAssetImageView(localIdentifier: chosen, targetPixelSize: CGSize(width: 120, height: 120),
                                    networkAccessAllowed: false)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            Text(chosen == nil ? NSLocalizedString("うちの子を1枚えらぶ", comment: "") : NSLocalizedString("参加できたら、この1枚を届けられます", comment: ""))
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

/// Wakes visible cards and the open window when the other process finishes.
@MainActor
final class GroupSharePreviewChanges: ObservableObject {
    static let shared = GroupSharePreviewChanges()
    @Published private(set) var revision = 0
    private var scanning = false
    private var needsScan = false

    private init() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), { _, _, _, _, _ in
            Task { @MainActor in
                let changes = GroupSharePreviewChanges.shared
                changes.revision += 1
                if UIApplication.shared.applicationState == .active { await changes.receiveDelivered() }
            }
        }, GroupSharePreviewStore.notification as CFString, nil, .deliverImmediately)
    }

    /// Notifications have no payload and can be missed while suspended.
    /// Re-read confirmed receipts on activation and after an overlapping scan.
    func receiveDelivered() async {
        needsScan = true
        guard !scanning, let client = GroupWindowClientProvider.ui else { return }
        scanning = true
        defer { scanning = false }
        let store = GroupWindowLocalPhotoStore.shared
        repeat {
            needsScan = false
            let windows = await Task.detached(priority: .utility) {
                GroupSharePreviewStore.current?.windowIDsWithPreviews() ?? []
            }.value
            for windowID in windows {
                let receipts = await Task.detached(priority: .utility) {
                    GroupSharePreviewStore.forHost(windowID: windowID)?.deliveredReceipts(windowID: windowID) ?? [:]
                }.value
                guard !receipts.isEmpty else { continue }
                var owner = await store.myParticipantID(windowID: windowID)
                if owner == nil {
                    owner = await SharingPersonAction.automatic { try? await client.window(id: windowID).myParticipantID }
                }
                guard let owner, let ids = receipts[owner] else { continue }
                for id in ids {
                    guard !(await store.contains(photoID: id, windowID: windowID)) else { continue }
                    let model = GroupWindowScreenModel(client: client, windowID: windowID)
                    await SharingPersonAction.automatic { await model.sync(background: true, newestOnly: true) }
                    break
                }
            }
        } while needsScan
    }
}

private struct GroupSharePreviewImage {
    var record: GroupShareDeliveryPreview
    let image: UIImage

    private let version: UInt64

    init(record: GroupShareDeliveryPreview, image: UIImage) {
        self.record = record
        self.image = image
        version = GroupWidgetCache.visibilityVersion(windowID: record.windowID)
    }

    var isCurrent: Bool {
        version == GroupWidgetCache.visibilityVersion(windowID: record.windowID) && Date() < record.nextChangeAt
    }

    func cover(after date: Date?, windowID: String, participantID: String? = nil) -> UIImage? {
        guard isCurrent, record.windowID == windowID, participantID == nil || record.participantID == participantID else { return nil }
        return record.createdAt >= (date ?? .distantPast) ? image : nil
    }
}

private struct GroupSharePreviewReader: ViewModifier {
    let windowID: String
    let participantID: String?
    @Binding var preview: GroupSharePreviewImage?
    var waitsForCardCover = false
    var cardPhoto: WindowCardPhoto?
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var changes = GroupSharePreviewChanges.shared
    @State private var photosChanged = 0

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .groupWindowNewPhotosDidChange)) { _ in photosChanged += 1 }
            .onReceive(NotificationCenter.default.publisher(for: GroupWidgetCache.visibilityChanged)) { note in
                if note.object as? String == windowID { photosChanged += 1 }
            }
            .task(id: "\(windowID)/\(participantID ?? "")/\(scenePhase)/\(changes.revision)/\(photosChanged)/\(cardPhoto?.photoID ?? "")") {
                guard scenePhase == .active else { return }
                guard let store = GroupSharePreviewStore.forHost(windowID: windowID) else { preview = nil; return }
                let safety = GroupSafety.shared
                await safety.loadRecords(windowID: windowID)
                let version = GroupWidgetCache.visibilityVersion(windowID: windowID)
                let local = GroupWindowLocalPhotoStore.shared
                let remembered = await local.myParticipantID(windowID: windowID)
                guard let owner = participantID ?? remembered else { preview = nil; return }
                let withdrawn = GroupWidgetCache.withdrawnPhotoIDs(windowID: windowID)
                let result = await local.sharePreview(in: store, windowID: windowID, participantID: owner, excluding: withdrawn)
                guard !Task.isCancelled, version == GroupWidgetCache.visibilityVersion(windowID: windowID) else { return }
                let expiration: Date
                if let result, !safety.hasReported(result.displayEntry.id, in: windowID) {
                    if let existing = preview, existing.record.operationID == result.operationID,
                       existing.record.windowID == windowID, existing.record.participantID == owner {
                        preview = GroupSharePreviewImage(record: result, image: existing.image)
                    } else {
                        let image = await Task.detached(priority: .userInitiated) {
                            GroupPhotoDecoder.image(data: result.jpeg, maxPixel: 900)
                        }.value
                        guard !Task.isCancelled, let image, version == GroupWidgetCache.visibilityVersion(windowID: windowID)
                        else { return }
                        preview = GroupSharePreviewImage(record: result, image: image)
                    }
                    expiration = result.nextChangeAt
                } else {
                    // A verified receipt deletes the share file before the card
                    // finishes decoding. Bridge only that specific, visible receipt.
                    guard waitsForCardCover, let old = preview, old.isCurrent,
                          old.record.windowID == windowID, old.record.participantID == owner,
                          let id = old.record.photoID, !withdrawn.contains(id), !safety.hasReported(id, in: windowID),
                          let kept = await local.entry(photoID: id, windowID: windowID),
                          old.record.needsPreview(whileLoading: kept, cardPhoto: cardPhoto) else {
                        if !Task.isCancelled { preview = nil }
                        return
                    }
                    expiration = old.record.nextChangeAt
                }
                try? await Task.sleep(for: .seconds(max(0, expiration.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                photosChanged += 1
            }
    }
}

struct GroupTodayMember: Identifiable {
    let id: String
    let displayName: String
    let isMe: Bool
    let photo: GroupWindowLocalPhotoStore.Entry?

    static func row(window: GroupWindow, entries: [GroupWindowLocalPhotoStore.Entry], now: Date) -> [Self] {
        let today = GroupDeliveryDay.calendar.startOfDay(for: now)
        let tomorrow = today.addingTimeInterval(86_400)
        var latest: [String: GroupWindowLocalPhotoStore.Entry] = [:]
        for entry in entries where entry.createdAt >= today && entry.createdAt < tomorrow {
            if let previous = latest[entry.senderParticipantID], previous.createdAt >= entry.createdAt { continue }
            latest[entry.senderParticipantID] = entry
        }
        // Swift's stable sort keeps the roster order for people still waiting or tied.
        return window.activeMembers.map {
            Self(id: $0.id, displayName: $0.displayName, isMe: $0.id == window.myParticipantID, photo: latest[$0.id])
        }.sorted { lhs, rhs in
            if lhs.isMe != rhs.isMe { return lhs.isMe }
            return (lhs.photo?.createdAt ?? .distantPast) > (rhs.photo?.createdAt ?? .distantPast)
        }
    }
}

private struct GroupTodayCircle: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: GroupWindowScreenModel
    let member: GroupTodayMember
    var preview: GroupSharePreviewImage?
    let showPhoto: (String) -> Void

    private var name: String { member.isMe ? NSLocalizedString("あなた", comment: "") : GroupDisplayName.plain(member.displayName) }
    private var canAdd: Bool { member.isMe && model.canChoosePhoto }
    private var spoken: String {
        if preview?.record.phase == .failed { return name + NSLocalizedString("、届けられなかった写真", comment: "") }
        if let status = preview?.record.statusLabel { return name + "、" + status }
        return name + (member.photo == nil ? NSLocalizedString("、きょうはまだ", comment: "") : NSLocalizedString("、きょう届けました", comment: ""))
    }

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                if let photo = member.photo {
                    Button { showPhoto(photo.id) } label: {
                        if let preview {
                            Image(uiImage: preview.image).resizable().scaledToFill()
                                .frame(width: 48, height: 48).clipShape(Circle())
                        } else {
                            GroupTodayPhoto(model: model, photo: photo)
                                .id("today-thumbnail-" + photo.id)
                        }
                    }
                    .accessibilityLabel(spoken)
                    .accessibilityHint("一覧の写真に移動します")
                    .accessibilityIdentifier("group-today-photo-" + member.id)
                } else {
                    Circle().strokeBorder(Color.secondary.opacity(0.38), lineWidth: 1)
                        .overlay {
                            Text(String(name.prefix(1)))
                                .font(.headline)
                                .dynamicTypeSize(.large)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 48, height: 48)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken)
                        .accessibilityIdentifier("group-today-seat-" + member.id)
                }
            }
            .frame(width: 68, height: 50)
            Text(name)
                .font(.caption)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(member.photo == nil && !member.isMe ? Color.secondary : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.75 : 1)
                .accessibilityHidden(!canAdd)
        }
        .frame(width: 68)
        .buttonStyle(.plain)
    }
}

private extension View {
    func groupWindowActionSurface(minHeight: CGFloat) -> some View {
        padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct WindowPhotoButtons: View {
    static let diameter: CGFloat = 44
    static let spacing: CGFloat = 9
    static let inset: CGFloat = 13

    let client: any GroupWindowMediaClient
    var cardID: String? = nil
    var cardName: String? = nil
    var waitingForCamera: Bool? = nil
    let choose: (Bool) -> Void

    static func hasCamera(_ client: any GroupWindowMediaClient) -> Bool {
#if DEBUG && targetEnvironment(simulator)
        if client is GroupWindowScreenFixture, CommandLine.arguments.contains("--window-camera-fixture") { return true }
#endif
        return VeterinaryCapture.cameraAvailable
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            if Self.hasCamera(client) { button(camera: true) }
            button(camera: false)
        }
    }

    private func button(camera: Bool) -> some View {
        Button { choose(camera) } label: {
            Group {
                if waitingForCamera == camera { ProgressView().controlSize(.small) }
                else { Image(systemName: camera ? "camera" : "photo") }
            }
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75) }
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(waitingForCamera == camera ? NSLocalizedString("読み込み中", comment: "") : "")
        .accessibilityLabel((cardName.map { $0 + "、" } ?? "") + (camera ? NSLocalizedString("カメラ", comment: "") : NSLocalizedString("写真", comment: "")))
        .accessibilityIdentifier(cardID.map { (camera ? "card-camera-" : "card-photo-") + $0 }
                                 ?? (camera ? "group-window-camera" : "group-window-send-photo"))
    }
}

private struct GroupTodayPhoto: View {
    let model: GroupWindowScreenModel
    let photo: GroupWindowLocalPhotoStore.Entry
    @ObservedObject private var safety = GroupSafety.shared
    @State private var image: UIImage?

    private var covered: Bool {
        photo.isHidden || safety.hasReported(photo.id, in: model.windowID)
    }

    var body: some View {
        Circle().fill(Color(uiColor: .tertiarySystemFill))
            .frame(width: 48, height: 48)
            .overlay {
                if covered {
                    Image(systemName: "eye.slash").foregroundStyle(.secondary)
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipShape(Circle())
            .task(id: covered) {
                image = nil
                guard !covered, let url = await model.imageURL(for: photo) else { return }
                let thumbnail = await Task.detached { GroupPhotoDecoder.image(at: url, maxPixel: 160) }.value
                if !Task.isCancelled { image = thumbnail }
            }
    }
}

private extension GroupShareDeliveryPreview {
    var statusLabel: String? {
        switch phase {
        case .sending: NSLocalizedString("届けています…", comment: "")
        case .unconfirmed: NSLocalizedString("届いたか確かめています", comment: "")
        case .delivered, .failed: nil
        }
    }
}

private struct GroupSharePreviewTile: View {
    let preview: GroupSharePreviewImage
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(uiImage: preview.image).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("あなた")
                .accessibilityIdentifier("group-share-preview-photo")
            if let status = preview.record.statusLabel {
                HStack {
                    if preview.record.phase == .sending { ProgressView() }
                    Text(status).font(.footnote.weight(.semibold))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum GroupWindowPhotoSelection {
    static func acceptsPhoto(_ room: GroupWindow) -> Bool {
        room.state == .active && !GroupWindowPresentation.isPaused(room) && !room.hasUnknownDelivery
            && room.deliveryOpenToMe
    }

    static func canDeliver(_ room: GroupWindow) -> Bool {
        acceptsPhoto(room) && room.activeMembers.contains { $0.id == room.myParticipantID }
    }

    static func isAvailable(room: GroupWindow, listed: [GroupWindow], participant: String?) -> Bool {
        participant == room.myParticipantID && listed.contains {
            $0.id == room.id && $0.myParticipantID == room.myParticipantID && GroupWindowPhotoSelection.canDeliver($0)
        }
    }

    static func takeFirstPhotoForOffer(windowID: String, picking: Bool) -> String? {
        guard !picking, let chosen = GroupFirstPhotoMemory.chosen(windowID: windowID) else { return nil }
        GroupFirstPhotoMemory.forget(windowID: windowID)
        return chosen
    }
}

struct GroupWindowScreen: View {
    @ObservedObject private var queue = WindowDeliveryQueue.shared
    @State private var discardOperation: UUID?

    private var outgoing: [WindowDeliveryQueue.Item] {
        guard !model.isFormer, !model.isGone, model.shownWindow?.state != .closed,
              let participant = model.outgoingParticipant, !queue.items.isEmpty else { return [] }
        let withdrawn = GroupWidgetCache.withdrawnPhotoIDs(windowID: model.windowID)
        return queue.items.values.filter {
            let record = $0.preview.record
            return record.windowID == model.windowID && record.participantID == participant
                && !withdrawn.contains(record.photoID ?? "") && !model.entries.contains(where: { $0.id == record.photoID })
        }
    }

    private func preview(for id: String) -> GroupSharePreviewImage? {
        outgoing.first { $0.preview.record.displayEntry.id == id }?.preview
            ?? visiblePreview.flatMap { $0.record.displayEntry.id == id ? $0 : nil }
    }
    @State private var sharePreview: GroupSharePreviewImage?

    private var visiblePreview: GroupSharePreviewImage? {
        guard !model.isFormer, !model.isGone, model.shownWindow?.state != .closed,
              let sharePreview, sharePreview.isCurrent, !model.entries.contains(where: { $0.id == sharePreview.record.photoID }) else { return nil }
        return sharePreview
    }

    private var displayedEntries: [GroupWindowLocalPhotoStore.Entry] {
        let entries = visiblePreview?.record.entries(alongside: model.entries) ?? model.entries
        return outgoing.reduce(entries) { $1.preview.record.entries(alongside: $0) }
    }

    private func todayMembers(at date: Date) -> [GroupTodayMember] {
        if let window = model.shownWindow {
            return GroupTodayMember.row(window: window, entries: displayedEntries, now: date)
        }
        if let preview = visiblePreview?.record, GroupDeliveryDay.calendar.isDate(preview.createdAt, inSameDayAs: date) {
            return [.init(id: preview.participantID, displayName: NSLocalizedString("あなた", comment: ""), isMe: true, photo: preview.displayEntry)]
        }
        return []
    }
    @StateObject private var model: GroupWindowScreenModel
    @State private var cardAction: WindowCardAction?
    @State private var libraryDelivery: GroupLibraryDeliveryRequest?
    @State private var openedEntry: GroupWindowLocalPhotoStore.Entry?
    @State private var showsForgetConfirmation = false
    /// A window this person left keeps its reports: their answers stay
    /// readable from here, as the report sheet promises (11/7).
    @State private var showsFormerReports = false
    @State private var confirmsDiscardFailedDelivery = false
    /// 11/7 (W2): the creator continues a paused window from its own card.
    @State private var showsPlusOffer = false
    @Environment(\.membershipAccess) private var membershipAccess
    /// 11/7 (W4): the home-screen photo this page was opened for, shown once.
    private let startPhotoID: String?
    private let reopeningWindow: Bool
    @State private var showedStartPhoto = false
    @State private var countedOpen = false
    @Environment(\.dismiss) private var dismiss

    init(client: any GroupWindowMediaClient, windowID: String, formerName: String? = nil,
         startPhotoID: String? = nil, reopeningWindow: Bool = true) {
        _model = StateObject(wrappedValue: GroupWindowScreenModel(
            client: client, windowID: windowID, formerName: formerName))
        self.startPhotoID = startPhotoID
        self.reopeningWindow = reopeningWindow
    }

    /// What this page showed counts as seen for the new marks (W1). Called
    /// after a read and when the page goes away, never while scrolling (11/7).
    private func markSeen() {
        GroupWindowSeen.markSeen(model.entries, windowID: model.windowID)
        model.saveHeartsShown()
    }

    /// The photo a home-screen tap asked for opens once it is kept here (W4, 11/7).
    private func openStartPhoto(in entries: [GroupWindowLocalPhotoStore.Entry]) {
        guard !showedStartPhoto, let startPhotoID,
              let entry = entries.first(where: { $0.id == startPhotoID }) else { return }
        showedStartPhoto = true
        openedEntry = entry
    }

    /// After leaving from the members screen: back to the list. The members
    /// page is on top, so this page's own dismiss is not relied on.
    private func closeAfterLeaving() {
        GroupDeliverySuggestions.left(model.windowID)
        try? GroupWidgetCache.remove(windowID: model.windowID)
        NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
        let navigation = GroupWindowListNavigation.shared
        if navigation.openedWindow?.windowID == model.windowID { navigation.returnToList() } else { dismiss() }
    }

    /// 11/22 (A5): 「ホーム画面に置く」 left the screen right after 「作る」;
    /// it stays one row on 「メンバー」, under the まど's name.
    private var membersScreen: some View {
        GroupWindowMembersScreen(client: model.client, windowID: model.windowID, initialWindow: model.window,
                                 onLeft: closeAfterLeaving,
                                 offersWidgetPlacement: true)
    }


    /// The red error line, kept out of the body chain so the type checker
    /// stays fast. 11/22 (1122n): a daily limit is a quiet notice instead;
    /// 「もう一度」 only where re-reading can help.
    private func screenMessage(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: model.messageIsNotice ? "clock" : "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(model.messageIsNotice ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("group-window-screen-message")
            // sync() re-reads the window and its photos; a failed delivery
            // keeps its own 「もう一度届ける」 bar.
            if model.messageOffersReload {
                Button { Task { await model.sync() } } label: {
                    WorkingLabel(title: NSLocalizedString("もう一度", comment: ""), workingTitle: NSLocalizedString("読み込んでいます…", comment: ""), working: model.isSyncing)
                }
                    .font(.footnote)
                    .frame(minHeight: 44)
                    .disabled(model.isSyncing)
                    .accessibilityIdentifier("group-window-screen-retry")
            }
        }
        .padding(.horizontal, 16)
    }

    private func todayRow(_ scroll: ScrollViewProxy) -> some View {
        TimelineView(.periodic(from: GroupDeliveryDay.calendar.startOfDay(for: .now), by: 86_400)) { context in
            HStack(alignment: .top, spacing: 8) {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(todayMembers(at: context.date)) { member in
                            GroupTodayCircle(model: model, member: member,
                                preview: member.photo.flatMap { preview(for: $0.id) }) { photoID in
                                scroll.scrollTo(photoID, anchor: .top)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollIndicators(.hidden)
                .clipped()
                if let detailActions {
                    detailActions
                        .disabled(!model.canChoosePhoto)
                        .opacity(model.canChoosePhoto ? 1 : 0.45)
                        .fixedSize()
                        .frame(height: 50)
                        .padding(.trailing, WindowPhotoButtons.inset)
                }
            }
        }
    }

    private var feed: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // One name for a window this iPhone is no longer in: 「前のまど」,
                // as in the list (11/7).
                if model.isFormer {
                    Label("前のまどです。届いた写真は見られます。",
                          systemImage: "person.2.slash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("group-window-former")
                }
                if model.isGone {
                    Label("前のまどになりました。届いた写真は見られます。",
                          systemImage: "person.2.slash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("group-window-gone")
                }
                // The list's copy draws this before the relay answers (11/7).
                if let window = model.shownWindow, GroupWindowPresentation.isPaused(window) {
                    pausedCard(window)
                }
                // 12/26: a first window before its first photo: what can be
                // delivered now, in one sentence.
                if let window = model.shownWindow, window.state == .active, window.awaitsFirstPhoto {
                    Label(GroupWindowPresentation.firstPhotoNote(window), systemImage: "photo")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("group-window-first-photo-note")
                }
                // Someone left and the key is being renewed on the creator's
                // iPhone: say why sending waits, here and not only in メンバー.
                if let window = model.shownWindow, window.state == .rotationRequired, !window.canManage {
                    Label(GroupWindowPresentation.message(for: GroupClientError.rotationPending), systemImage: "key")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("group-window-rotation-wait")
                }
                if let message = model.message, !model.isSending {
                    screenMessage(message)
                }
                if let window = model.shownWindow, !model.isFormer, showsSeatsRow(window) {
                    seatsRow(window)
                }
                if let notice = model.receiveNotice {
                    Label(notice, systemImage: "hourglass")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("group-window-receive-notice")
                }
                // Photos already here stay as they are while new ones are checked
                // quietly; new photos simply appear. Only a window never read on
                // this iPhone shows a small spinner (11/7: a blank page for 3 s).
                if displayedEntries.isEmpty, detailActions != nil {
                    WindowCardEmptyCover()
                        .frame(height: 128)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 12)
                }
                if displayedEntries.isEmpty && (!model.finishedFirstRead || model.morePhotosComing) && !model.isFormer {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .accessibilityLabel("写真を読み込んでいます")
                        .accessibilityIdentifier("group-window-syncing")
                } else if displayedEntries.isEmpty {
                    // 11/24: a failed read is not 「まだ写真はありません」; the
                    // red line and its 「もう一度」 above say it alone.
                    if !model.messageOffersReload {
                        ContentUnavailableView(
                            NSLocalizedString("まだ写真はありません", comment: ""),
                            systemImage: "photo.on.rectangle",
                            description: Text(model.isFormer
                                ? NSLocalizedString("このiPhoneに残っている写真はありません。", comment: "")
                                : NSLocalizedString("届けた写真と届いた写真が、ここに並びます。", comment: ""))
                        )
                        .frame(minHeight: 240)
                    }
                } else {
                    // One photo per row, large, with who sent it and the hearts under it.
                    LazyVStack(spacing: 14) {
                        ForEach(displayedEntries) { entry in
                            if let item = outgoing.first(where: { $0.preview.record.displayEntry.id == entry.id }) {
                                outgoingRow(item).id(entry.id)
                            } else if let preview = visiblePreview, entry.id == preview.record.displayEntry.id {
                                GroupSharePreviewTile(preview: preview).id(entry.id)
                            } else {
                                GroupPhotoTile(model: model, entry: entry) { openedEntry = entry }
                                    .id(entry.id)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    // 11/20: more photos are still on their way (the call limit).
                    if model.morePhotosComing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .accessibilityLabel("写真を読み込んでいます")
                            .accessibilityIdentifier("group-window-more-coming")
                    }
                }
            }
            .padding(.vertical, 12)
        }
    }

    private func outgoingRow(_ item: WindowDeliveryQueue.Item) -> some View {
        let id = item.preview.record.operationID
        return VStack(alignment: .leading, spacing: 6) {
            GroupSharePreviewTile(preview: item.preview)
            if let failure = item.failure {
                if item.preview.record.phase != .unconfirmed { Text(failure).font(.footnote) }
                HStack {
                    Button(item.preview.record.phase == .unconfirmed ? NSLocalizedString("届いたか確かめる", comment: "") : NSLocalizedString("もう一度届ける", comment: "")) {
                        if let room = model.window { queue.retry(id, window: room, client: model.client) }
                    }
                    .disabled(model.window.map(GroupWindowPhotoSelection.canDeliver) != true)
                    .accessibilityIdentifier("group-window-send-retry")
                    Button("やめる") { discardOperation = id }
                }
                .buttonStyle(.bordered)
            }
        }
        .confirmationDialog("この写真を届けるのをやめますか？", isPresented: Binding(
            get: { discardOperation == id }, set: { if !$0 { discardOperation = nil } }), titleVisibility: .visible) {
            Button("届けるのをやめる", role: .destructive) { Task { await queue.discard(id, client: model.client) } }
        }
    }

    private var detailActions: WindowPhotoButtons? {
        guard !model.isFormer, let room = model.shownWindow, GroupWindowPhotoSelection.canDeliver(room) else { return nil }
        return WindowPhotoButtons(client: model.client) { camera in
            cardAction = WindowCardAction(room: room, camera: camera)
        }
    }

    private var windowFeed: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                if !model.isFormer, model.shownWindow != nil || visiblePreview != nil {
                    todayRow(scroll)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                }
                feed
            }
        }
        .modifier(GroupSharePreviewReader(windowID: model.windowID, participantID: model.shownWindow?.myParticipantID,
                                         preview: $sharePreview))
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(model.shownName ?? NSLocalizedString("まど", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        // 11/12 (review 13): the name stays readable over a light photo, as
        // on the official window's page.
        .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(isPresented: $showsFormerReports) {
            NavigationStack {
                GroupReportsView(windowID: model.windowID)
                    .navigationTitle("通報への返答")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("閉じる") { showsFormerReports = false }
                        }
                    }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // A window that ended or took this iPhone out while open gets
                // the 「前のまど」 menu, not a 「メンバー」 that would fail (11/7).
                if model.isFormer || model.isGone {
                    Menu {
                        if !(GroupSafety.shared.records[model.windowID] ?? []).isEmpty {
                            Button("通報への返答", systemImage: "exclamationmark.bubble") {
                                showsFormerReports = true
                            }
                        }
                        Button("このまどを一覧から消す", systemImage: "trash", role: .destructive) {
                            showsForgetConfirmation = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("このまどの操作")
                } else {
                    NavigationLink { membersScreen } label: {
                        Label("メンバー", systemImage: "person.2")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityLabel("メンバー")
                    .accessibilityIdentifier("group-window-open-members")
                }
            }
        }
        // 「このiPhoneから」 read as the Photos library (11/6): say what goes and what stays.
        .confirmationDialog("このまどと届いた写真を、一覧から消しますか？",
                            isPresented: $showsForgetConfirmation, titleVisibility: .visible) {
            Button("消す", role: .destructive) {
                Task {
                    await model.forgetFormerWindow()
                    NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
                    // Opened from a Widget, this page sits on the list's own route (11/7).
                    let navigation = GroupWindowListNavigation.shared
                    if navigation.openedWindow?.windowID == model.windowID { navigation.returnToList() } else { dismiss() }
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("写真アプリの写真は消えません。消したあとは元に戻せません。")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.isFormer && !model.isGone &&
                (model.isPreparing || model.isSending || model.sendCompleted || model.failedDelivery != nil) {
                deliveryStatus
            }
        }
        .sensoryFeedback(.success, trigger: model.sendCompleted) { old, new in !old && new }
    }

    private var windowWithPhotoSheets: some View {
        windowFeed
        .windowCardPresentation($cardAction) { action in
            WindowCardComposer(action: action, rooms: nil, model: model)
        }
        .modifier(GroupWindowSendingSheetFixture(model: model))
        .sheet(item: $libraryDelivery) { request in
            NavigationStack {
                GroupWindowCatPhotoDelivery(model: model, localIdentifier: request.localIdentifier, source: request.source) {
                    libraryDelivery = nil
                }
                .navigationTitle("まどに届ける")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    var body: some View {
        windowWithPhotoSheets
        // A report taken here takes the photo off the home screen at once.
        .onReceive(GroupSafety.shared.$records.dropFirst()) { _ in
            Task { await model.updateHomeScreenPhoto() }
        }
        .task {
            // Usage (11/7): once per opening, not again after a pushed screen.
            let firstOpen = !countedOpen && !model.isFormer
            if firstOpen { countedOpen = true; UsageCounter.shared.count(.madoOpened) }
            // Photos this person reported stay covered on this iPhone, from the first frame.
            await GroupSafety.shared.loadRecords(windowID: model.windowID)
            await model.showStored()
            await model.updateHomeScreenPhoto()
            await model.sync()
            guard !Task.isCancelled else { return }
            markSeen()
            offerFirstPhoto()
            if firstOpen, !Task.isCancelled, let window = model.window {
                GroupDeliverySuggestions.donate(window)
                // The creator may have quit while the first invitation was showing.
                if reopeningWindow, window.canManage,
                   await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined,
                   !Task.isCancelled {
                    await GroupAdmissionService.shared.refresh(requestPermission: true)
                }
            }
#if DEBUG
            if GroupWindowUIFixture.showsFailedDelivery { model.showFixtureFailedDelivery() }
#endif
        }
        .task(id: model.outgoingParticipant) {
            if !model.isFormer, !model.isGone, let participant = model.outgoingParticipant {
                await queue.restore(windowID: model.windowID, participantID: participant, client: model.client)
            }
        }
        .refreshable { await model.sync(); markSeen() }
        .onChange(of: model.entries) { _, entries in openStartPhoto(in: entries) }
        .onReceive(NotificationCenter.default.publisher(for: .groupWindowNewPhotosDidChange)) { _ in
            Task { await model.reloadStored() }
        }
        .onChange(of: sharePreview?.record.operationID) { _, operation in
            if operation == nil { Task { await model.reloadStored() } }
        }
        .onAppear {
            queue.visibleScreen = model
            Task { await model.reloadStored() }
        }
        .onDisappear {
            if queue.visibleScreen === model { queue.visibleScreen = nil }
            markSeen()
        }
        .modifier(GroupWindowContinueSheets(showsPlusOffer: $showsPlusOffer) {
            Task { await model.sync() }
        })
        .announcesWhenShown(model.message)
        .sheet(item: $openedEntry) { entry in
            GroupPhotoDetail(model: model, startID: entry.id)
        }
    }

    /// 11/23 (猫友のまど): a young まど with open seats. Never in the App
    /// Store screenshots, which stay as approved.
    private func showsSeatsRow(_ window: GroupWindow) -> Bool {
#if DEBUG
        if CommandLine.arguments.contains(AppStoreScreenshotFixture.launchArgument) { return false }
#endif
        return GroupWindowPresentation.offersSeatsRow(window, photoCount: model.entries.count)
    }

    /// One slim row, the same invitation as the seats screen.
    private func seatsRow(_ window: GroupWindow) -> some View {
        GroupSeatsInviteButton(client: model.client, windowID: model.windowID, windowName: window.name,
                               identifier: "group-window-seats-row") { preparing in
            HStack(spacing: 8) {
                if preparing { ProgressView() } else { Image(systemName: "person.badge.plus") }
                Text("招待する")
                Spacer(minLength: 8)
                Text(GroupWindowPresentation.openSeatsShortText(GroupWindowPresentation.openSeats(window)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .groupWindowActionSurface(minHeight: 44)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    /// 11/23: the photo chosen while waiting for approval, offered once with
    /// the usual confirmation when this まど can take photos.
    private func offerFirstPhoto() {
        guard libraryDelivery == nil, model.canSend,
              let chosen = GroupWindowPhotoSelection.takeFirstPhotoForOffer(windowID: model.windowID, picking: cardAction != nil) else { return }
        libraryDelivery = GroupLibraryDeliveryRequest(localIdentifier: chosen)
    }

    private func pausedCard(_ window: GroupWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("このまどは止まっています", systemImage: "pause.circle")
                .font(.headline)
            // 11/8 (15): the state, one sentence, and the one button.
            if GroupWindowPresentation.isMyWindow(window) {
                Text(GroupWindowPresentation.pausedDetail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // 11/7 (W2): Plus opens from here; the members screen asked
                // for the same press again. This iPhone has Plus: check it
                // again right here, as elsewhere (11/7), not a restore sheet.
                if membershipAccess.hasPersonalPlus() {
                    MembershipRestoreButton(title: NSLocalizedString("Plusをもう一度確かめる", comment: ""), look: .wide,
                                            identifier: "group-window-screen-restore-plus") {
                        Task { await model.sync() }
                    }
                } else {
                    Button {
                        showsPlusOffer = true
                    } label: {
                        Text("このまどを続ける")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("group-window-screen-continue-plus")
                }
            } else {
                // A member can do nothing here: one sentence, not a button.
                Text(String(format: NSLocalizedString("%@がPlusを続けると、また届くようになります。", comment: ""), "\(GroupWindowPresentation.pausedOwnerPhrase(window))"))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("group-window-screen-paused")
    }

    private func failedDeliveryRow(_ failed: GroupWindowScreenModel.FailedDelivery) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let image = UIImage(data: failed.photo.jpeg) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                }
                Text(failed.confirmationPhotoID == nil ? NSLocalizedString("届けられなかった写真があります", comment: "") : NSLocalizedString("届いたか確かめています", comment: ""))
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button("やめる") { confirmsDiscardFailedDelivery = true }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .confirmationDialog("この写真を届けるのをやめますか？", isPresented: $confirmsDiscardFailedDelivery,
                                        titleVisibility: .visible) {
                        Button("届けるのをやめる", role: .destructive) { model.discardFailedDelivery() }
                    } message: { Text(failed.confirmationPhotoID == nil ? NSLocalizedString("この写真はまどに届きません。iPhoneの写真はそのままです。", comment: "") : NSLocalizedString("このiPhoneでの確認をやめます。すでに届いた写真はまどに残ります。iPhoneの写真はそのままです。", comment: "")) }
                Button {
                    Task { await model.retryFailedDelivery() }
                } label: {
                    Label(failed.confirmationPhotoID == nil ? NSLocalizedString("もう一度届ける", comment: "") : NSLocalizedString("届いたか確かめる", comment: ""), systemImage: "arrow.clockwise")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSend)
                .accessibilityIdentifier("group-window-send-retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("group-window-send-failed")
    }

    private var deliveryStatus: some View {
        VStack(spacing: 6) {
            if let allowance = GroupPhotoAllowance.shared.message(for: model.window) {
                Text(allowance).font(.caption).foregroundStyle(.secondary)
            }
            if model.isPreparing || model.isSending {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(model.isPreparing ? NSLocalizedString("写真を確かめています…", comment: "") : NSLocalizedString("届けています…", comment: ""))
                        .font(.footnote.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("group-window-send-progress")
            } else if model.sendCompleted {
                Label("届けました", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.green)
            } else if let failed = model.failedDelivery {
                failedDeliveryRow(failed)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// 「このまどを続ける」 on a paused window's own card (11/7, W2): the one Plus
/// screen with the continue-window context. Kept apart so the window's body
/// stays quick to compile.
private struct GroupWindowContinueSheets: ViewModifier {
    @Binding var showsPlusOffer: Bool
    let reload: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showsPlusOffer, onDismiss: refresh) {
                MembershipOfferSheet(model: .live(), context: .continueWindow) { _ in
                    showsPlusOffer = false
                }
            }
    }

    private func refresh() {
        NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
        reload()
    }
}

/// One photo in the window's feed: the picture, then one line with who sent
/// it, when, and the hearts. Tap opens it; a double tap sends a heart.
/// Reads a kept JPEG at a size fit for the screen, off the main thread, so a
/// list of photos scrolls without stalls.
enum GroupPhotoDecoder {
    static func image(data: Data, maxPixel: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else { return nil }
        return image(source: source, maxPixel: maxPixel)
    }

    static func image(at url: URL, maxPixel: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else { return nil }
        return image(source: source, maxPixel: maxPixel)
    }

    private static func image(source: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// The shape of a tile in the window's list. Kept in memory only, for this
/// launch: nothing is added to the saved photo index. Read and written on
/// the main actor only (the tile's body and task).
enum GroupPhotoTileShape {
    static let wide: CGFloat = 4.0 / 3.0
    static let tall: CGFloat = 3.0 / 4.0
    static var remembered: [String: CGFloat] = [:]

    static func clamped(_ size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return wide }
        return min(max(size.width / size.height, tall), wide)
    }
}

/// The day under a まど photo: 「今日」「3日前」 within a week, else 「10月19日」,
/// with the year (「2025年10月19日」) only when it is not this year (11/22).
/// Worked out once per tile drawing; nothing runs while scrolling.
enum GroupPhotoTileDate {
    static func text(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.nekoGregorian
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return NSLocalizedString("今日", comment: "") }
        if days == 1 { return NSLocalizedString("昨日", comment: "") }
        if days > 1 && days < 7 { return String(format: NSLocalizedString("%@日前", comment: ""), "\(days)") }
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        if let year = day.year, let month = day.month, let dayOfMonth = day.day,
           year != calendar.component(.year, from: now) {
            return String(format: NSLocalizedString("%@年%@月%@日", comment: ""), "\(year)", "\(month)", "\(dayOfMonth)")
        }
        return date.formatted(.dateTime.month().day())
    }
}

/// What VoiceOver reads on a tile of the window's list (11/14).
enum GroupPhotoTileSpeech {
    /// The photo, which opens it: 「ママからの写真、3日前」, or
    /// 「自分が届けた写真、今日」.
    static func photo(sender: String, isOwn: Bool, day: String, reported: Bool, hidden: Bool) -> String {
        var parts = [isOwn ? NSLocalizedString("自分が届けた写真", comment: "") : String(format: NSLocalizedString("%@からの写真", comment: ""), GroupDisplayName.plain(sender)), day]
        if reported { parts.append(NSLocalizedString("通報した写真", comment: "")) } else if hidden { parts.append(NSLocalizedString("表示していない写真", comment: "")) }
        return parts.joined(separator: NSLocalizedString("、", comment: ""))
    }

    /// The heart, as in the photo's own page: whether this person sent one.
    static func heart(mine: Bool, canHeart: Bool) -> String {
        mine ? NSLocalizedString("ハートを送りました", comment: "") : canHeart ? NSLocalizedString("ハートを送る", comment: "") : NSLocalizedString("ハート", comment: "")
    }

    /// 11/24: a heart that is only shown, not pressed: on this person's own
    /// photo (「もらったハート」), or after the days for hearts are over.
    static func shownHearts(isOwn: Bool, mine: Bool) -> String {
        isOwn ? NSLocalizedString("もらったハート", comment: "") : heart(mine: mine, canHeart: false)
    }

    /// 11/24 (V3): who sent the hearts, read after the heart itself.
    static func givers(_ names: [String]) -> String {
        names.isEmpty ? "" : NSLocalizedString("ハートを送った人：", comment: "") + names.joined(separator: "、")
    }
}

/// 11/24 (F2・F3・F8): one rule for every ♡ in a まど. Colour says the
/// photo has hearts; filled says they concern this person: they sent one,
/// or the photo is theirs. A heart that cannot be sent and has none is not
/// shown at all.
enum GroupHeartLook: Equatable {
    case hidden, empty, othersOnly, filled

    init(count: Int, mine: Bool, isOwn: Bool, canHeart: Bool) {
        if isOwn {
            self = count > 0 ? .filled : .hidden
        } else if mine {
            self = .filled
        } else if count > 0 {
            self = .othersOnly
        } else {
            self = canHeart ? .empty : .hidden
        }
    }

    var isFilled: Bool { self == .filled }
    var color: Color { self == .empty ? Color.secondary : Color.red }
}

enum GroupHeartGivers {
    /// The relay's word for someone no longer in the まど
    /// (ProductionGroupWindowClient): shown as a plain person circle.
    static let formerMemberName = NSLocalizedString("以前のメンバー", comment: "")
    /// 11/24: up to this many people are named in words; more are circles.
    static let namedLimit = 3
    /// With more people than `namedLimit`, this many circles, then 「ほか◯人」.
    static let circleLimit = 3

    /// 1–3 people as words in the order they sent it (「お母さん・おばあちゃん」):
    /// circles with the same first letter cannot be told apart. nil for more.
    static func names(_ shownNames: [String?]) -> String? {
        guard (1...namedLimit).contains(shownNames.count) else { return nil }
        return shownNames.map { $0 ?? formerMemberName }.joined(separator: NSLocalizedString("・", comment: ""))
    }

    /// 「ほか◯人」 after the circles, or nil when every person has a circle.
    static func othersLabel(count: Int) -> String? {
        count > circleLimit ? String(format: NSLocalizedString("ほか%@人", comment: ""), "\(count - circleLimit)") : nil
    }
}

/// 11/24 (D): who sent a photo and when, the same on the feed and on the
/// opened photo: the circle with their first letter, the name, the day,
/// then whatever the screen puts at the end. The circle, name and day are
/// read by the photo's own label (feed) or by `spokenLabel` (opened photo).
/// At the accessibility text sizes the name has a line of its own (11/14).
struct GroupSenderRow<Trailing: View>: View {
    let avatarName: String
    let name: String
    let day: String
    var spokenLabel: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                spoken(HStack(spacing: 10) {
                    avatar
                    senderName.lineLimit(2)
                })
                HStack(spacing: 10) {
                    dayText.accessibilityHidden(true)
                    Spacer(minLength: 8)
                    trailing()
                }
            }
        } else {
            HStack(spacing: 10) {
                spoken(HStack(spacing: 10) {
                    avatar
                    senderName.lineLimit(1)
                    dayText
                })
                Spacer(minLength: 8)
                trailing()
            }
        }
    }

    @ViewBuilder
    private func spoken(_ content: some View) -> some View {
        if let spokenLabel {
            content.accessibilityElement(children: .ignore).accessibilityLabel(spokenLabel)
        } else {
            content.accessibilityHidden(true)
        }
    }

    private var avatar: some View {
        GroupMemberAvatar(name: avatarName, size: 30)
    }

    private var senderName: some View {
        Text(name)
            .font(.body.weight(.semibold))
    }

    private var dayText: some View {
        Text(day)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

private struct GroupPhotoTile: View {
    @ObservedObject var model: GroupWindowScreenModel
    let entry: GroupWindowLocalPhotoStore.Entry
    let open: () -> Void
    @State private var image: UIImage?
    @ObservedObject private var safety = GroupSafety.shared
    /// Hearts sent from this tile (not removed): one light haptic each, as
    /// the photo's own page gives. The page's taps do not count here.
    @State private var heartsSentHere = 0
    /// 11/22: hearts sent by a double-tap on the photo: a big ♥ over it each.
    @State private var heartBursts = 0
    /// 11/22 (D): hearts that arrived at this person's own photo since its
    /// ♡ count was last shown here: one bounce of the ♡. No haptic.
    @State private var arrivedHeartBounces = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var heartCount: Int { model.shownHearts(entry.id).count }
    /// The own photo's ♡ count, once the hearts kept here are read.
    private var arrivedHeartsCount: Int? { entry.isOwn && model.showedStored ? heartCount : nil }
    private var reported: Bool { safety.hasReported(entry.id, in: model.windowID) }
    private var canHeart: Bool {
        !entry.isHidden && !reported && !entry.isOwn && !model.isFormer && model.acceptsHearts(entry.id)
    }

    /// Width over height for the tile: the photo's own shape, kept between
    /// 3:4 (tall) and 4:3 (wide). A tall cat photo is no longer cut to a
    /// wide 4:3 (11/11). Until the photo is read, the shape seen last time
    /// in this launch, else 4:3, so the list does not jump twice.
    private var tileAspectRatio: CGFloat {
        if let image { return GroupPhotoTileShape.clamped(image.size) }
        return GroupPhotoTileShape.remembered[entry.id] ?? GroupPhotoTileShape.wide
    }

    var body: some View {
        VStack(spacing: 0) {
            Color(uiColor: .tertiarySystemFill)
                .aspectRatio(tileAspectRatio, contentMode: .fit)
                .overlay {
                    if reported {
                        Label("通報した写真", systemImage: "eye.slash")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if entry.isHidden {
                        Image(systemName: "eye.slash").font(.title2).foregroundStyle(.secondary)
                    } else if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .overlay { GroupHeartBurst(trigger: heartBursts) }
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { doubleTapHeart() }
                .onTapGesture(count: 1, perform: open)
                // 11/14: VoiceOver opens the photo here; it says who sent it
                // and when, so the name and the day under it are not read again.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(GroupPhotoTileSpeech.photo(
                    sender: entry.senderDisplayName, isOwn: entry.isOwn,
                    day: GroupPhotoTileDate.text(entry.createdAt), reported: reported, hidden: entry.isHidden))
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("大きく表示します")
                .accessibilityAction(.default) { open() }
                .accessibilityIdentifier("group-photo-tile-photo")
            // 11/12 (review 12): who sent it is the gift, so the name is a
            // size up and the circle carries its first letter; the day reads
            // as 「3日前」 for the first week. 11/24: the same row as on the
            // opened photo (GroupSenderRow).
            GroupSenderRow(avatarName: avatarName, name: shownName,
                           day: GroupPhotoTileDate.text(entry.createdAt)) {
                heartButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // 11/24 (F1): the ひとこと reaches the feed, two lines at most;
            // the rest is read on the opened photo.
            if let caption, !caption.isEmpty {
                Text(caption)
                    .font(.subheadline)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("group-photo-tile-caption")
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .task(id: entry.id) {
            guard !entry.isHidden, let url = await model.imageURL(for: entry) else { return }
            let decoded = await Task.detached(priority: .userInitiated) {
                GroupPhotoDecoder.image(at: url, maxPixel: 900)
            }.value
            if let decoded { GroupPhotoTileShape.remembered[entry.id] = GroupPhotoTileShape.clamped(decoded.size) }
            image = decoded
        }
        .onChange(of: reported) { _, covered in if covered { image = nil } }
        .onChange(of: arrivedHeartsCount, initial: true) { _, count in
            guard let count, model.takeArrivedHearts(entry.id, count: count), !reduceMotion else { return }
            arrivedHeartBounces &+= 1
        }
    }

    /// 11/24 (F4): the circle from the name 「メンバー」 shows, own photos too.
    private var avatarName: String {
        model.memberName(entry.senderParticipantID, fallback: entry.senderDisplayName)
    }

    private var shownName: String { entry.isOwn ? NSLocalizedString("あなた", comment: "") : entry.senderDisplayName }

    private var caption: String? {
        entry.isHidden || reported ? nil : entry.caption
    }

    private func toggleHeart() {
        guard canHeart else { return }
        if !model.myHeartIsActive(entry.id) { heartsSentHere &+= 1 }
        Task { await model.toggleHeart(entry.id) }
    }

    /// 11/22: a double-tap that sends a heart shows it on the photo; one
    /// that takes the heart back, or that cannot send one, does not.
    private func doubleTapHeart() {
        let sends = canHeart && !model.myHeartIsActive(entry.id)
        toggleHeart()
        if sends { heartBursts &+= 1 }
    }

    /// 11/24 (F2・F3・F8): colour says there are hearts; filled says they
    /// concern this person (sent by them, or given to their photo). A heart
    /// that cannot be sent is only shown, and not at all when there are none.
    private var heartLook: GroupHeartLook {
        GroupHeartLook(count: heartCount, mine: model.myHeartIsActive(entry.id), isOwn: entry.isOwn, canHeart: canHeart)
    }

    private func heartMark(_ look: GroupHeartLook) -> some View {
        HStack(spacing: 5) {
            Image(systemName: look.isFilled ? "heart.fill" : "heart")
                .font(.title3.weight(.semibold))
                .foregroundStyle(look.color)
                .symbolEffect(.bounce, value: model.myHeartIsActive(entry.id))
                .symbolEffect(.bounce, value: arrivedHeartBounces)
            if heartCount > 0 {
                Text(heartCount.formatted())
                    .foregroundStyle(look.color)
            }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var heartButton: some View {
        let look = heartLook
        if canHeart {
            Button(action: toggleHeart) { heartMark(look) }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(weight: .light), trigger: heartsSentHere)
                // 11/14: as on the photo's own page, it says whether this
                // person sent one (not only by its red).
                .accessibilityLabel(GroupPhotoTileSpeech.heart(mine: model.myHeartIsActive(entry.id), canHeart: canHeart))
                .accessibilityValue(heartCount > 0 ? "\(heartCount)" : "")
                .accessibilityIdentifier("group-photo-tile-heart")
        } else if look != .hidden {
            heartMark(look)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(GroupPhotoTileSpeech.shownHearts(isOwn: entry.isOwn, mine: model.myHeartIsActive(entry.id)))
                .accessibilityValue("\(heartCount)")
                .accessibilityIdentifier("group-photo-tile-heart")
        }
    }
}

/// 11/22: the answer to sending a heart from the photo: a big white ♥ over
/// it that grows from 0.6 to full size and fades, 0.7 s in all (with
/// Reduce Motion it only fades in and out). Each new `trigger` plays it
/// once; at rest it is not seen and never takes a tap.
private struct GroupHeartBurst: View {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Frame {
        var scale: CGFloat
        var opacity: Double = 0
    }

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 88, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.3), radius: 12, y: 3)
            .keyframeAnimator(initialValue: Frame(scale: reduceMotion ? 1 : 0.6), trigger: trigger) { content, frame in
                content.scaleEffect(frame.scale).opacity(frame.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    SpringKeyframe(1, duration: 0.3, spring: .bouncy)
                    LinearKeyframe(1, duration: 0.4)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(1, duration: 0.1)
                    LinearKeyframe(1, duration: 0.3)
                    LinearKeyframe(0, duration: 0.3)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Delivering from a photo's detail

/// 「まどに届ける」 from the 写真 tab or an album: choose a group window (not
/// asked when there is only one), then the same confirmation as in the window.
struct GroupLibraryDeliverySheet: View {
    @Environment(\.membershipAccess) private var access
    let client: any GroupWindowMediaClient
    let localIdentifier: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var list: GroupWindowListModel
    @State private var screen: GroupWindowScreenModel?
    /// The chosen window, pushed on the pick list. Emptied by 「届け先」.
    @State private var path: [String] = []
    /// Owned here, not by the step: going back to choose another まど keeps it.
    @State private var memo = ""
    /// The window last chosen from this sheet, shown first as the highlight.
    @State private var highlightedWindowID: String?

    /// `initialCaption`: the memo page's words, cut to the ひとこと limits
    /// (still editable). Empty from the photo screen.
    init(client: any GroupWindowMediaClient, localIdentifier: String, initialCaption: String = "") {
        self.client = client
        self.localIdentifier = localIdentifier
        _memo = State(initialValue: initialCaption)
        _list = StateObject(wrappedValue: GroupWindowListModel(client: client))
        _highlightedWindowID = State(initialValue: GroupDeliverySuggestions.lastWindowID)
    }

    /// Stopped windows stay in the list, greyed out, so the person sees why they can't send.
    private var windows: [GroupWindow] { list.windows.filter { $0.state == .active } }
    private var openWindows: [GroupWindow] { windows.filter { !GroupWindowPresentation.isPaused($0) } }

    /// One open まど: its step, not a list of one. When a fresh list no longer
    /// has exactly that one, the list is shown again.
    private func chooseOnlyWindow() {
        guard list.hasLoaded else { return }
        if openWindows.count == 1 {
            let only = openWindows[0].id
            if screen?.windowID != only { screen = GroupWindowScreenModel(client: client, windowID: only) }
        } else if screen != nil {
            screen = nil
        }
    }

    /// 11/23: with 2 or more まど, the まど delivered to last opens already
    /// chosen, once per opening; its 「届け先」 row goes back to the list.
    @State private var choseLastWindow = false
    private func chooseLastWindow() {
        guard list.hasLoaded, !choseLastWindow, openWindows.count > 1, path.isEmpty,
              let last = GroupDeliverySuggestions.lastWindowID,
              openWindows.contains(where: { $0.id == last }) else { return }
        choseLastWindow = true
        path = [last]
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let screen {
                    GroupLibraryDeliveryStep(model: screen, localIdentifier: localIdentifier, memo: $memo) { dismiss() }
                } else if !list.hasLoaded {
                    ProgressView("まどを読み込んでいます…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if windows.isEmpty, let message = list.message {
                    ContentUnavailableView {
                        Label("まどを読み込めませんでした", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("もう一度") { Task { await list.load() } }
                    }
                    .accessibilityIdentifier("group-library-delivery-failed")
                } else if windows.isEmpty {
                    // No photo upload, new permission or offer until the existing actions.
                    ScrollView {
                        VStack(spacing: 18) {
                            HomeWidgetSample(localIdentifier: localIdentifier, family: true)
                            Text("この1枚を、家族のホーム画面に。")
                                .font(.title3.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text("家族がまどに参加してウィジェットを置くと、届けた写真をホーム画面で見られます。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            NavigationLink {
                                GroupWindowCreateScreen(client: client)
                            } label: {
                                // 12/26: no Plus mark: a first window needs none.
                                Text("まどを作る")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .accessibilityIdentifier("group-library-delivery-create")
                            VStack(spacing: 6) {
                                if FamilyNotebookPlusMark.isShown(for: access) {
                                    Text("最初の1枚まで、申し込みなしで届けられます。")
                                        .fontWeight(.semibold)
                                }
                                Text("招待リンクからの参加は無料です。")
                                Text("名前は表示例です。この画面では写真は送られません。")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.footnote)
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("group-library-delivery-sample")
                    .onAppear { Task { await list.load() } }
                } else {
                    // 11/7: rows that look like rows to press (›), and the
                    // chosen window opens on top, so 「戻る」 comes back here.
                    List(windows) { window in
                        let paused = GroupWindowPresentation.isPaused(window)
                        let last = window.id == highlightedWindowID && !paused
                        NavigationLink(value: window.id) {
                            LabeledContent(window.name,
                                           value: paused ? NSLocalizedString("止まっています", comment: "") : GroupWindowPresentation.memberCountText(window))
                                .frame(minHeight: 44)
                        }
                        .disabled(paused)
                        .opacity(paused ? 0.45 : 1)
                        .listRowBackground(last ? Color.accentColor.opacity(0.12) : nil)
                        .accessibilityAddTraits(last ? .isSelected : [])
                    }
                    .accessibilityIdentifier("group-library-delivery-windows")
                }
            }
            .navigationDestination(for: String.self) { windowID in
                // 「届け先」 goes back to this list; the typed ひとこと stays.
                GroupLibraryDeliveryChosenWindow(client: client, windowID: windowID,
                                                 localIdentifier: localIdentifier, memo: $memo,
                                                 changeWindow: openWindows.count > 1 ? { path.removeAll() } : nil) { dismiss() }
            }
            .navigationTitle("まどに届ける")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if screen == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                }
            }
        }
        .onChange(of: path) { _, chosen in
            // Highlight this choice while composing. Only a confirmed send changes the shared default.
            guard let windowID = chosen.last else { return }
            highlightedWindowID = windowID
        }
        .task {
            // 11/10: the rows (or the one まど's step) from the last list at
            // once, not 「まどを読み込んでいます…」 on every open; then read again.
            list.showListed(GroupWindowListNavigation.shared.lastListed)
            chooseOnlyWindow()
            chooseLastWindow()
            await list.load()
            chooseOnlyWindow()
            chooseLastWindow()
        }
        .announcesWhenShown(list.message)
    }
}

/// A cat photo picked inside this まど: the destination is already this まど.
private struct GroupWindowCatPhotoDelivery: View {
    @ObservedObject var model: GroupWindowScreenModel
    let localIdentifier: String
    let source: WindowPhotoSource?
    let close: () -> Void
    @State private var memo = ""

    var body: some View {
        GroupLibraryDeliveryStep(model: model, localIdentifier: localIdentifier, memo: $memo, insideWindow: true, source: source, close: close)
    }
}

/// `--group-window-screens-sending-sheet` (DEBUG): the send confirmation as
/// opened from outside the まど, frozen at 「届けています…」 with a typed
/// ひとこと, for the screen check (11/25). Nothing is sent.
/// `--group-window-screens-send-sheet` (DEBUG, 11/26): the same sheet before
/// 「届ける」, ひとこと empty; 「届ける」 goes to the fixture client only.
private struct GroupWindowSendingSheetFixture: ViewModifier {
    @ObservedObject var model: GroupWindowScreenModel
    @State private var photo: GroupWindowScreenModel.PreparedPhoto?
    @State private var memo = NSLocalizedString("おなかを見せて寝ていた", comment: "")

    func body(content: Content) -> some View {
#if DEBUG
        content
            .task {
                guard GroupWindowUIFixture.showsSendingSheet || GroupWindowUIFixture.showsSendSheet,
                      photo == nil else { return }
                try? await Task.sleep(for: .milliseconds(800))
                if GroupWindowUIFixture.showsSendingSheet {
                    photo = model.showFixtureSending()
                } else {
                    memo = ""
                    photo = model.showFixtureSendSheet()
                }
            }
            .sheet(item: $photo) { prepared in
                NavigationStack {
                    GroupLibraryDeliveryStep(model: model, localIdentifier: "", memo: $memo,
                                             close: { photo = nil }, fixturePhoto: prepared)
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
#else
        content
#endif
    }
}

/// The chosen window: checks the photo, then the same confirmation as in the window.
private struct GroupLibraryDeliveryStep: View {
    @ObservedObject var model: GroupWindowScreenModel
    let localIdentifier: String
    /// The ひとこと, owned by the sheet so choosing another まど keeps it.
    @Binding var memo: String
    /// Opened from the list: the system 「戻る」 stays on the left (11/7).
    var pushed = false
    /// With 2 or more まど: back to the pick list from the 「届け先」 row.
    var changeWindow: (() -> Void)? = nil
    @ObservedObject private var queue = WindowDeliveryQueue.shared
    @State private var sealing = false
    @State private var sealMessage: String?
    var insideWindow = false
    var source: WindowPhotoSource? = nil
    let close: () -> Void
    /// DEBUG screen check: this photo instead of reading one from Photos.
    var fixturePhoto: GroupWindowScreenModel.PreparedPhoto? = nil
    @State private var prepared: GroupWindowScreenModel.PreparedPhoto?
    @State private var checked = false
    @FocusState private var captionFocused: Bool

    private var atLimit: Bool { model.window.map { queue.atLimit($0) } ?? false }

    private var unavailableReason: String {
        model.isPaused ? GroupWindowPresentation.message(for: GroupSubscriptionError.windowPaused)
            : NSLocalizedString("このまどには、いま写真を届けられません。", comment: "")
    }

    var body: some View {
        Group {
            if let prepared {
                ScrollViewReader { scroller in
                Form {
                    if let changeWindow, let name = model.window?.name {
                        Section {
                            Button(action: changeWindow) {
                                HStack(spacing: 8) {
                                    Text("届け先").foregroundStyle(.secondary)
                                    Spacer(minLength: 12)
                                    Text(name).foregroundStyle(.primary).lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.isSending || sealing)
                            .accessibilityLabel(String(format: NSLocalizedString("届け先 %@", comment: ""), "\(name)"))
                            .accessibilityHint("届けるまどを選び直します")
                            .accessibilityIdentifier("group-library-delivery-destination")
                        }
                    }
                    if !captionFocused, let image = UIImage(data: prepared.jpeg) {
                        Section {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 300)
                                .accessibilityLabel("届ける写真")
                        }
                    }
                    // 11/25: nothing on this sheet changes while it is sent
                    // (build 412: the ひとこと stayed editable under 「届けています…」).
                    GroupCaptionField(text: $memo, locked: sealing || model.locksCaption(for: prepared), focus: $captionFocused,
                                      thumbnail: captionFocused ? prepared.jpeg : nil)
                    // 11/25: while 「届けています…」, no earlier sentence beside it.
                    if let message = sealMessage ?? (atLimit ? GroupWindowPresentation.dailyPhotoLimitMessage : model.message), !model.isSending {
                        // 11/22 (1122n): today's limit is a quiet notice, not an error.
                        Section {
                            Label(message, systemImage: GroupWindowPresentation.isDailyLimitNotice(message) ? "clock" : "exclamationmark.triangle")
                                .foregroundStyle(GroupWindowPresentation.isDailyLimitNotice(message) ? Color.secondary : Color.red)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Button {
                        guard !sealing, let room = model.window else { return }
                        sealing = true
                        Task {
                            defer { sealing = false }
                            do {
                                let batch = try await queue.enqueue(prepared, memo: memo, windows: [room], client: model.client)
                                close()
                                WindowDeliveryQueue.announceSending()
                                queue.deliver(batch, client: model.client)
                            } catch {
                                sealMessage = GroupWindowScreenModel.deliveryMessage(for: error)
                            }
                        }
                    } label: {
                        Group {
                            if model.isSending || sealing {
                                HStack(spacing: 8) { ProgressView(); Text("届けています…") }
                            } else {
                                Label("届ける", systemImage: "paperplane")
                            }
                        }
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    // 11/25: 「届けています…」 keeps the button's colour so it is
                    // read (a disabled one faded almost away); a second press
                    // does nothing (deliver also refuses while sending).
                    .disabled(atLimit || (!model.isSending && (!model.canSend || GroupPhotoCaption.validationMessage(for: memo) != nil)))
                    .allowsHitTesting(!model.isSending && !sealing)
                    .accessibilityIdentifier("group-library-delivery-send")
                    .padding().background(.regularMaterial)
                }
                // 11/26 (96e): with the keyboard up, the ひとこと and 「100文字まで」
                // stay above 「届ける」: the photo gets smaller and the field
                // with its footer scrolls into view.
                .onChange(of: captionFocused) { _, focused in
                    guard focused else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        withAnimation { scroller.scrollTo(GroupCaptionField.footerID, anchor: .bottom) }
                    }
                }
                }
            } else if checked {
                // A window that cannot take photos (paused, closed, left) says
                // so instead of checking forever (11/5).
                ContentUnavailableView {
                    Label("届けられません", systemImage: "exclamationmark.triangle")
                } description: { Text(model.message ?? unavailableReason) } actions: {
                    Button("閉じる", action: close)
                }
            } else {
                ProgressView("写真を確かめています…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(model.window.map { String(format: NSLocalizedString("「%@」に届ける", comment: ""), "\($0.name)") } ?? NSLocalizedString("まどに届ける", comment: ""))
        // 11/26 (96e): the title in the middle of the bar, on one line.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(model.window.map { String(format: NSLocalizedString("「%@」に届ける", comment: ""), "\($0.name)") } ?? NSLocalizedString("まどに届ける", comment: ""))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: pushed ? .topBarTrailing : .cancellationAction) {
                Button("キャンセル", action: close).disabled(model.isSending || sealing)
            }
        }
        .interactiveDismissDisabled(model.isSending || sealing)
        .navigationBarBackButtonHidden(model.isSending || sealing)
        .announcesWhenShown(sealMessage ?? model.message)
        .task {
            if let fixturePhoto {
                prepared = fixturePhoto
                checked = true
                return
            }
            // Inside the window its opening read is already on the way. Other
            // destinations own a separate model and must start their own read.
            if insideWindow && !model.canChoosePhoto { close(); return }
            if !insideWindow {
                guard await model.loadWindow() else { checked = true; return }
            } else if model.window != nil {
                // 12/6: inside an open window a failed re-read (no connection)
                // keeps the chosen photo; the window it already holds decides.
                _ = await model.loadWindow()
            }
            await queue.readDailyLimit(in: GroupWindowListNavigation.shared.lastListed)
            prepared = await model.prepare(localIdentifier: localIdentifier)
            prepared?.source = source
            guard !Task.isCancelled else { return }
            if insideWindow && prepared == nil && !model.canSend { close(); return }
            checked = true
        }
    }
}

/// A window chosen from the list (11/7): owns its model, so going back and
/// choosing again starts fresh.
private struct GroupLibraryDeliveryChosenWindow: View {
    let localIdentifier: String
    @Binding var memo: String
    let changeWindow: (() -> Void)?
    let close: () -> Void
    @StateObject private var model: GroupWindowScreenModel

    init(client: any GroupWindowMediaClient, windowID: String, localIdentifier: String, memo: Binding<String>,
         changeWindow: (() -> Void)?, close: @escaping () -> Void) {
        self.localIdentifier = localIdentifier
        _memo = memo
        self.changeWindow = changeWindow
        self.close = close
        _model = StateObject(wrappedValue: GroupWindowScreenModel(client: client, windowID: windowID))
    }

    var body: some View {
        GroupLibraryDeliveryStep(model: model, localIdentifier: localIdentifier, memo: $memo,
                                 pushed: true, changeWindow: changeWindow, close: close)
    }
}

/// Shown after a photo is picked: the photo, where it goes, and ひとこと for
/// the window. Nothing is sent until 「届ける」.
/// ひとこと on the send confirmation: what the window will read. Empty sends
/// the photo alone. Who sees it is said right at the field (11/9). The photo's
/// own memo is separate: the ひとこと never comes from it or goes into it.
private struct GroupCaptionField: View {
    @Binding var text: String
    /// 11/25: while it is sent, the words hold still and look it (a disabled
    /// field alone kept its full colour).
    var locked = false
    /// 11/26: the send sheet's focus, so the field and its footer stay in view.
    var focus: FocusState<Bool>.Binding? = nil
    // Keep the entire preview next to the input while the keyboard is up.
    var thumbnail: Data? = nil
    static let footerID = "group-window-send-caption-footer"

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                if let thumbnail, let image = UIImage(data: thumbnail) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: 56, height: 56)
                        .accessibilityLabel("届ける写真")
                        .accessibilityIdentifier("group-caption-thumbnail")
                }
                TextField("例：おなかを見せて寝ていた", text: $text, axis: .vertical)
                    .lineLimit(2...5)
                    .modifier(GroupCaptionFocus(focus: focus))
                    .disabled(locked)
                    .foregroundStyle(locked ? Color.secondary : Color.primary)
                    .accessibilityIdentifier("group-window-send-caption")
            }
            if let message = GroupPhotoCaption.validationMessage(for: text) {
                Text(message).font(.footnote).foregroundStyle(.orange)
            }
        } header: { Text("ひとこと") }
          footer: {
              Text(GroupPhotoCaption.visibilityFooter)
                  .id(Self.footerID)
                  .accessibilityIdentifier("group-window-send-caption-footer")
          }
    }
}

private struct GroupCaptionFocus: ViewModifier {
    let focus: FocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let focus {
            content.focused(focus)
        } else {
            content
        }
    }
}

private struct GroupPhotoDetail: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: GroupWindowScreenModel
    @State private var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var showsFavoriteConfirmation = false
    @State private var showsRemoveConfirmation = false
    @State private var reportTarget: GroupWindowLocalPhotoStore.Entry?
    @State private var showsBlockConfirmation = false
    @State private var showsReportUnavailable = false
    /// 11/22: hearts sent from ♥ here: a big ♥ over the photo each.
    @State private var heartBursts = 0
    @ObservedObject private var safety = GroupSafety.shared

    init(model: GroupWindowScreenModel, startID: String) {
        self.model = model
        _selection = State(initialValue: startID)
    }

    private var current: GroupWindowLocalPhotoStore.Entry? {
        model.entries.first { $0.id == selection }
    }

    private func isShown(_ entry: GroupWindowLocalPhotoStore.Entry) -> Bool {
        !entry.isHidden && !safety.hasReported(entry.id, in: model.windowID)
    }

    private func canHeart(_ entry: GroupWindowLocalPhotoStore.Entry) -> Bool {
        isShown(entry) && !entry.isOwn && !model.isFormer && model.acceptsHearts(entry.id)
    }

    /// 11/24 (V5): a double-tap on the photo sends a heart, as on the feed.
    private func doubleTapHeart() {
        guard let current, canHeart(current) else { return }
        if !model.myHeartIsActive(current.id) { heartBursts &+= 1 }
        Task { await model.toggleHeart(current.id) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // Swipe left and right, as in the two-person window.
                TabView(selection: $selection) {
                    ForEach(model.entries) { entry in
                        GroupPhotoPage(model: model, entry: entry).tag(entry.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .overlay { GroupHeartBurst(trigger: heartBursts) }
                .onTapGesture(count: 2) { doubleTapHeart() }
                // 11/24 (V1): under the photo, everything starts at the left:
                // the ひとこと, who and when (the feed's row), then the hearts.
                if let current {
                    VStack(alignment: .leading, spacing: 8) {
                        if let caption = current.caption, isShown(current) {
                            Text(caption)
                                .font(.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("group-photo-caption")
                        }
                        details(current)
                        heartsRow(current)
                    }
                    .padding(.horizontal, 16)
                }
                if let message = model.actionMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("group-photo-action-message")
                }
            }
            .padding(.bottom, 12)
            .background(.black)
            // 11/24 (V6): no name over the photo; × and … only.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let current, !current.isOwn {
                            // Reporting and blocking are always offered (App Review 1.2);
                            // 11/8: they are the only two (「表示しない」 is ブロック now).
                            // When the report service cannot be reached, reporting
                            // hands over to the support contact instead of vanishing.
                            // 11/21e: a report that did not reach the team keeps this
                            // item, which resumes it (never a dead end).
                            if !safety.hasReported(current.id, in: model.windowID)
                                || safety.unsentReport(current.id, in: model.windowID) != nil {
                                Button("この写真を通報", systemImage: "exclamationmark.bubble") {
                                    openReport(current)
                                }
                                .accessibilityIdentifier("group-photo-report")
                            }
                            Button(String(format: NSLocalizedString("%@をブロック", comment: ""), "\(GroupDisplayName.withSan(current.senderDisplayName))"), systemImage: "hand.raised") {
                                showsBlockConfirmation = true
                            }
                            .accessibilityIdentifier("group-photo-block")
                        }
                        Button("自分のまどから消す", systemImage: "trash", role: .destructive) {
                            showsRemoveConfirmation = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("この写真の操作")
                    .accessibilityIdentifier("group-photo-menu")
                    .simultaneousGesture(TapGesture().onEnded {
                        // 11/21e: the person's tap, outside the automatic budget.
                        Task { await SharingPersonAction.run { await safety.load(windowID: model.windowID) } }
                    })
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .confirmationDialog("自分のお気に入りに追加しますか？",
                                isPresented: $showsFavoriteConfirmation, titleVisibility: .visible) {
                Button("お気に入りに追加") {
                    if let current { Task { await model.addToFavorites(current) } }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("写真アプリに保存して、お気に入りに入れます。届けた人には知らせません。")
            }
            .alert("いまは通報を受け付けられません", isPresented: $showsReportUnavailable) {
                if let url = SharingAPIConfiguration.current.supportURL { Link("お問い合わせ", destination: url) }
                Button("閉じる", role: .cancel) {}
            } message: {
                Text(GroupReportUnavailableText.message)
            }
            .modifier(GroupPhotoSafetyDialogs(windowID: model.windowID, current: current,
                                              reportTarget: $reportTarget,
                                              showsBlockConfirmation: $showsBlockConfirmation) { blocked in
                await model.blockSender(of: blocked)
                if model.entries.isEmpty { dismiss() } else if let first = model.entries.first { selection = first.id }
            })
            .confirmationDialog("この写真を、自分のまどから消しますか？",
                                isPresented: $showsRemoveConfirmation, titleVisibility: .visible) {
                Button("消す", role: .destructive) {
                    guard let current else { return }
                    let next = neighbor(of: current)
                    Task {
                        await model.remove(current)
                        if let next { selection = next } else { dismiss() }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("写真アプリの写真と、ほかの人のまどには残ります。消したあとは元に戻せません。")
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.actionMessage = nil }
        // 11/14: the passing line under the photo is read when it shows.
        .announcesWhenShown(model.actionMessage)
        .task(id: selection) { await safety.load(windowID: model.windowID) }
        .onChange(of: selection) { _, _ in model.actionMessage = nil }
    }

    /// 11/21e: the report sheet opens when the relay takes reports, when a
    /// report of this photo is waiting, or when only the connection is
    /// missing (the report is kept and goes later). The tap asks the relay
    /// itself, outside the automatic budget that viewing photos uses.
    private func openReport(_ entry: GroupWindowLocalPhotoStore.Entry) {
        if safety.service.isAvailable || safety.unsentReport(entry.id, in: model.windowID) != nil {
            reportTarget = entry
            return
        }
        Task {
            await SharingPersonAction.run { await safety.service.refreshAvailability() }
            if safety.service.isAvailable || safety.service.availabilityProblem?.isConnectionTrouble == true {
                reportTarget = entry
            } else {
                showsReportUnavailable = true
            }
        }
    }

    private func neighbor(of entry: GroupWindowLocalPhotoStore.Entry) -> String? {
        guard let index = model.entries.firstIndex(where: { $0.id == entry.id }) else { return nil }
        if index + 1 < model.entries.count { return model.entries[index + 1].id }
        return index > 0 ? model.entries[index - 1].id : nil
    }

    /// Who and when: the feed's own row (the same circle and 「今日」), with
    /// お気に入り at its end on someone else's photo.
    private func details(_ entry: GroupWindowLocalPhotoStore.Entry) -> some View {
        let day = GroupPhotoTileDate.text(entry.createdAt)
        let spokenDay = entry.isOwn ? String(format: NSLocalizedString("%@に届けました", comment: ""), "\(day)") : String(format: NSLocalizedString("%@に届きました", comment: ""), "\(day)")
        return GroupSenderRow(
            avatarName: model.memberName(entry.senderParticipantID, fallback: entry.senderDisplayName),
            name: entry.isOwn ? NSLocalizedString("あなた", comment: "") : GroupDisplayName.plain(entry.senderDisplayName),
            day: day,
            spokenLabel: entry.isOwn ? String(format: NSLocalizedString("あなたの写真、%@", comment: ""), "\(spokenDay)")
                : "\(GroupDisplayName.from(entry.senderDisplayName))、\(spokenDay)"
        ) {
            if isShown(entry) && !entry.isOwn { favoriteButton(entry) }
        }
    }

    /// 11/24 (V2・V3): ♥ and the circles of who sent one; with one person,
    /// their name too. Shown on this person's own photos as well (the hearts
    /// they got); the ♥ is pressed only on someone else's photo.
    @ViewBuilder
    private func heartsRow(_ entry: GroupWindowLocalPhotoStore.Entry) -> some View {
        let givers = model.shownHearts(entry.id).sorted { $0.updatedAt < $1.updatedAt }
        let mine = model.myHeartIsActive(entry.id)
        let heartable = canHeart(entry)
        let look = GroupHeartLook(count: givers.count, mine: mine, isOwn: entry.isOwn, canHeart: heartable)
        let people = givers.map { model.heartGiver($0) }
        let spoken = GroupPhotoTileSpeech.givers(people.map { $0.shownName ?? GroupHeartGivers.formerMemberName })
        if isShown(entry) && look != .hidden {
            // The names start under the sender's name: the ♥'s 44pt frame,
            // less 4, is the sender row's 30pt circle and 10pt gap. At the
            // accessibility sizes the ♥ itself is wider, so the plain gap.
            HStack(spacing: typeSize.isAccessibilitySize ? 10 : -4) {
                if heartable {
                    Button {
                        // 11/22: a heart sent (not taken back) shows on the photo.
                        if !mine { heartBursts &+= 1 }
                        Task { await model.toggleHeart(entry.id) }
                    } label: {
                        heartIcon(look)
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.impact(weight: .light), trigger: mine) { _, sent in sent }
                    .accessibilityLabel(mine ? NSLocalizedString("ハートを送りました", comment: "") : NSLocalizedString("ハートを送る", comment: ""))
                    .accessibilityValue(spoken)
                    .accessibilityIdentifier("group-photo-heart")
                } else {
                    heartIcon(look)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(GroupPhotoTileSpeech.shownHearts(isOwn: entry.isOwn, mine: mine))
                        .accessibilityValue(spoken)
                        .accessibilityIdentifier("group-photo-heart")
                }
                GroupHeartGiverCircles(people: people)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .animation(.snappy, value: givers.count)
        }
    }

    private func heartIcon(_ look: GroupHeartLook) -> some View {
        Image(systemName: look.isFilled ? "heart.fill" : "heart")
            .font(.title2.weight(.semibold))
            .foregroundStyle(look.color)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: look.isFilled)
            // Starts at the left edge, under the sender's circle; still 44pt to press.
            .frame(width: 44, height: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// お気に入り, as an icon at the end of the who-and-when row.
    @ViewBuilder
    private func favoriteButton(_ entry: GroupWindowLocalPhotoStore.Entry) -> some View {
        if entry.favoriteLocalIdentifier != nil {
            Image(systemName: "bookmark.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("お気に入りに追加済み")
                .accessibilityIdentifier("group-photo-favorite-done")
        } else {
            Button {
                showsFavoriteConfirmation = true
            } label: {
                Group {
                    if model.addingFavoriteID == entry.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "bookmark").font(.title3)
                    }
                }
                .foregroundStyle(Color.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.addingFavoriteID != nil)
            .accessibilityLabel(model.addingFavoriteID == entry.id ? NSLocalizedString("追加しています…", comment: "") : NSLocalizedString("自分のお気に入りに追加", comment: ""))
            .accessibilityIdentifier("group-photo-favorite")
        }
    }
}

/// 11/24 (V3): who sent a heart, in the order they sent it. One to three
/// people by name (「お母さん・おばあちゃん」), cut short at the end when the
/// row is too narrow; more as the first circles and 「ほか◯人」. Someone who
/// left the まど is 「以前のメンバー」 or a plain person circle. A 6-person
/// まど has at most 5.
private struct GroupHeartGiverCircles: View {
    let people: [(avatarName: String, shownName: String?)]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let names = GroupHeartGivers.names(people.map(\.shownName)) {
            Text(names)
                .font(.subheadline.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .truncationMode(.tail)
        } else {
            HStack(spacing: 6) {
                ForEach(0..<min(people.count, GroupHeartGivers.circleLimit), id: \.self) { index in
                    GroupMemberAvatar(name: people[index].avatarName, size: 26)
                }
                if let others = GroupHeartGivers.othersLabel(count: people.count) {
                    Text(others)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }
}

private struct GroupPhotoPage: View {
    @ObservedObject var model: GroupWindowScreenModel
    let entry: GroupWindowLocalPhotoStore.Entry
    /// Decoded once per photo off the main thread, not on every redraw of
    /// the model. A window's photos are at most 2048px, so this is the full photo.
    @State private var image: UIImage?
    @ObservedObject private var safety = GroupSafety.shared

    var body: some View {
        Group {
            if safety.hasReported(entry.id, in: model.windowID) {
                // 11/26: the state only; where the answer comes is said once,
                // when the report is sent.
                ContentUnavailableView("通報した写真", systemImage: "eye.slash",
                    description: Text("このiPhoneでは表示しません。"))
            } else if entry.isHidden {
                ContentUnavailableView("この写真は表示しません", systemImage: "eye.slash",
                    description: Text("センシティブな内容が含まれている可能性があります。"))
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel(entry.isOwn ? NSLocalizedString("自分が届けた写真", comment: "") : String(format: NSLocalizedString("%@届いた写真", comment: ""), "\(GroupDisplayName.from(entry.senderDisplayName))"))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: GroupPhotoPageImageKey(id: entry.id, isHidden: entry.isHidden)) {
            guard !entry.isHidden, let url = await model.imageURL(for: entry) else { return }
            image = await Task.detached(priority: .userInitiated) {
                GroupPhotoDecoder.image(at: url, maxPixel: 2048)
            }.value
        }
    }
}

private struct GroupPhotoPageImageKey: Hashable {
    let id: String
    let isHidden: Bool
}

// MARK: - Members screen with the production client

struct GroupWindowMembersScreen: View {
    @StateObject private var model: GroupWindowMembersModel
    private let onLeft: (() -> Void)?
    private let offersWidgetPlacement: Bool

    init(client: any GroupWindowClient, windowID: String, initialWindow: GroupWindow? = nil,
         onLeft: (() -> Void)? = nil, offersWidgetPlacement: Bool = false) {
        _model = StateObject(wrappedValue: GroupWindowMembersModel(client: client, windowID: windowID,
                                                                   initialWindow: initialWindow))
        self.onLeft = onLeft
        self.offersWidgetPlacement = offersWidgetPlacement
    }

    var body: some View {
        GroupWindowMembersView(
            model: model,
            onLeft: onLeft,
            offersWidgetPlacement: offersWidgetPlacement
        )
        // 11/24 (M11): no tab bar over the last rows, as in the まど itself.
        .toolbar(.hidden, for: .tabBar)
    }
}

// MARK: - Opening a window from the home screen

/// The window a home-screen photo asked to open, held in memory until the
/// group list in the まど tab shows it.
@MainActor
final class GroupWindowOpenInbox: ObservableObject {
    static let shared = GroupWindowOpenInbox()
    @Published private(set) var pendingWindowID: String?
    @Published private(set) var showsCreatePrompt = false

    /// A new value rebuilds the まど tab's stack at the list.
    @Published private(set) var listGeneration = UUID()

    /// The まど tab's stack is rebuilt for this; no window page comes back with it.
    func showCreateFromShare() {
        GroupWindowListNavigation.shared.openedWindow = nil
        pendingWindowID = nil; showsCreatePrompt = true
    }
    func dismissCreatePrompt() { showsCreatePrompt = false }

    /// The home-screen photo to show once its window is open (11/7). Set
    /// with `pendingWindowID`, read by the list before it consumes it.
    private(set) var pendingPhotoID: String?

    /// The list first, then this one window on it, so Back goes to the list
    /// and not to what was open before (11/6).
    func open(windowID: String, photoID: String? = nil) {
        GroupWindowListNavigation.shared.openedWindow = nil
        listGeneration = UUID()
        pendingPhotoID = photoID
        pendingWindowID = windowID
    }
    func consume() { pendingWindowID = nil; pendingPhotoID = nil }

    /// 11/20: a まど notification whose window could not be read (offline, or
    /// left): the まど tab at its list, never a silent tap. Read and cleared
    /// by the tab, so a tap that started the app still lands there.
    @Published var listRequested = false
    func openList() {
        GroupWindowListNavigation.shared.openedWindow = nil
        listGeneration = UUID()
        listRequested = true
    }
}

/// The window page over the まど list. Pushed from the list's root, outside
/// its lazy stacks, so Back and leaving both clear it. Kept apart from
/// GroupWindowOpenInbox so a push does not redraw the whole tab view.
@MainActor
final class GroupWindowListNavigation: ObservableObject {
    static let shared = GroupWindowListNavigation()
    @Published var openedWindow: GroupWindowRoute?
    /// 1/2: 「家族や友だちと」 was chosen after the ＋: the making screen opens.
    @Published var opensCreate = false
    private var handledTabVisit: UUID?

    func openOnlyWindow(for visit: UUID?, windows: [GroupWindow]) {
        guard let visit, visit != handledTabVisit else { return }
        handledTabVisit = visit
        guard openedWindow == nil, windows.count == 1,
              let window = windows.first, window.state != .closed else { return }
        openedWindow = GroupWindowRoute(windowID: window.id)
    }
    /// The windows the list last read, so an opened window draws its name
    /// and state at once (11/7). Not published: nothing redraws for it.
    private(set) var listedWindows: [String: GroupWindow] = [:]
    /// The same windows in the list's order, so 「まどに届ける」 draws its rows
    /// at once and reads the list again behind them (11/10).
    private(set) var lastListed: [GroupWindow] = []

    func rememberListed(_ windows: [GroupWindow]) {
        listedWindows = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        lastListed = windows
    }

    /// After leaving or ending a window: the list, with its page gone.
    func returnToList() { openedWindow = nil }
}

struct GroupWindowRoute: Hashable {
    let windowID: String
    /// 11/7: a home-screen photo to show on top of the window, when kept here.
    var photoID: String? = nil
    /// 11/7: set for a window this iPhone is no longer in (「前のまど」).
    var formerName: String? = nil
}

// MARK: - The list in the まど tab

@MainActor
final class GroupWindowListModel: ObservableObject {
    @Published private(set) var windows: [GroupWindow] = []
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    private(set) var readsInProgress = 0
    private(set) var lastReadSucceeded = false
    @Published private(set) var loadRevision = 0
    @Published private(set) var hasLoaded = false
    let client: any GroupWindowMediaClient

    init(client: any GroupWindowMediaClient) { self.client = client }

    /// The windows this app run last listed, shown until `load()` answers.
    /// Only before the first load: a load's answer always wins.
    func showListed(_ listed: [GroupWindow]) {
        guard !hasLoaded, !listed.isEmpty else { return }
        windows = listed
        hasLoaded = true
    }

    /// 11/22: where the last list read failed (the stage, and the error's
    /// type and case number; window IDs cut to 8 characters). Shown only
    /// after a long press on 「みんなのまど」, to find the cause on a device.
    @Published private(set) var lastFailure: String?
#if DEBUG || INTERNAL_PRESENTATION
    /// Test builds only: how long the last list load took, to find where the wait is.
    @Published private(set) var lastLoadTiming: String?
    private var completedLoads = 0
    private var firstLoadSeconds: TimeInterval?

#endif
    func load() async {
        readsInProgress += 1
        defer { readsInProgress -= 1 }
#if DEBUG || INTERNAL_PRESENTATION
        let started = ProcessInfo.processInfo.systemUptime
        let trace = InternalBuildPresentationAvailability.isAvailable ? GroupListTrace() : nil
        var outcome = "完了"
        defer {
            if let trace {
                let seconds = ProcessInfo.processInfo.systemUptime - started
                completedLoads += 1
                if firstLoadSeconds == nil { firstLoadSeconds = seconds }
                lastLoadTiming = String(format: "一覧の読み込み %.1f 秒（%d 回目・初回 %.1f 秒）・まど %d 個・%@",
                    seconds, completedLoads, firstLoadSeconds ?? seconds, windows.count, outcome)
                    + "\n" + trace.snapshot().text(total: seconds)
            }
        }
#endif
        do {
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
            if WindowListStudy.variant == "instant", !hasLoaded { try await Task.sleep(for: .seconds(12)) }
#endif
#if DEBUG || INTERNAL_PRESENTATION
            windows = try await GroupListMeasurement.$current.withValue(trace) { try await client.windows() }
#else
            windows = try await client.windows()
#endif
            // 11/20: a window that could not be verified is left out, said with
            // the list's usual sentence, and its home-screen copy is kept.
            let unreadable = await client.unreadableWindowIDs()
            GroupDeliverySuggestions.reconcile(windows, unreadable: unreadable)
            message = unreadable.isEmpty ? nil : GroupWindowPresentation.message(for: GroupClientError.invalidResponse)
            if unreadable.isEmpty {
                lastFailure = nil
            } else {
                let reasons = await client.unreadableReasons()
                lastFailure = "まどの確かめ: " + unreadable.sorted().map { id in
                    String(id.prefix(8)) + " " + (reasons[id] ?? "?")
                }.joined(separator: " / ")
            }
            hasLoaded = true
            lastReadSucceeded = true
            loadRevision += 1
            GroupWindowListNavigation.shared.rememberListed(windows)
            renewPendingKeys()
            refreshCovers()
            // 11/21e: unsent reports and the team's answers, for every window.
            let listedIDs = windows.map(\.id)
            Task { await GroupSafety.shared.catchUp(windowIDs: listedIDs) }
            GroupWidgetCache.keepOnly(windowIDs: Set(windows.map(\.id)).union(unreadable))
        } catch is CancellationError {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = NSLocalizedString("中断", comment: "")
#endif
            // The screen went away mid-request: nothing to tell.
        } catch {
#if DEBUG || INTERNAL_PRESENTATION
            outcome = NSLocalizedString("失敗", comment: "")
#endif
            message = GroupWindowPresentation.message(for: error)
            lastFailure = "一覧: " + ProductionGroupWindowClient.reasonCode(error)
            hasLoaded = true
            lastReadSucceeded = false
            loadRevision += 1
        }
    }

    /// 11/21e: a window this iPhone created that waits for its key after
    /// someone left is renewed from the list, without opening it. Quiet and
    /// in the background; the list shows the renewed window when it is done.
    private func renewPendingKeys() {
        let waiting = windows.filter { $0.canManage && $0.state == .rotationRequired }
        guard !waiting.isEmpty, let production = client as? ProductionGroupWindowClient else { return }
        Task { [weak self] in
            let renewed = await production.renewPendingKeys(listed: waiting)
            guard let self, !renewed.isEmpty else { return }
            self.windows = self.windows.map { item in renewed.first(where: { $0.id == item.id }) ?? item }
        }
    }

    /// 11/22 (A4): each card shows its まど's newest photo, not an empty
    /// window until the まど is opened. One まど after another, in the
    /// background and automatic (within the call budget), through the same
    /// receive path as opening it (`sync(background:newestOnly:)`): its
    /// decryption, safety check, keeping and Widget copy. A stopped or ended
    /// まど is skipped, and so is the one open now (its page reads it).
    private var coverRefresh: Task<Void, Never>?
    /// Shared by every list model (the tab's and 「まどを作る」's), so one
    /// まど is read at most once in 20 s for its card.
    private static var coverRefreshedAt: [String: Date] = [:]

    private func refreshCovers() {
        guard coverRefresh == nil else { return }
        let due = windows.filter {
            $0.state == .active && !GroupWindowPresentation.isPaused($0)
                && SharingForegroundGap.allows(since: Self.coverRefreshedAt[$0.id])
        }
        guard !due.isEmpty else { return }
        for window in due { Self.coverRefreshedAt[window.id] = .now }
        let client = self.client
        coverRefresh = Task { [weak self] in
            for window in due {
                guard !Task.isCancelled else { break }
                guard GroupWindowListNavigation.shared.openedWindow?.windowID != window.id else { continue }
                let model = GroupWindowScreenModel(client: client, windowID: window.id)
                await SharingPersonAction.automatic { await model.sync(background: true, newestOnly: true) }
            }
            self?.coverRefresh = nil
        }
    }

    /// Set when the relay answers that making a window needs Plus.
    @Published var needsPlus = false

    /// The creator's own name goes with the window (#470), so the others see
    /// it instead of a local word such as 「自分」.
    /// The same draft keeps its operation across retries, so a lost response
    /// does not make a second window.
    private var createOperation: (draft: String, id: UUID)?

    func create(name: String, ownerName: String) async -> GroupWindow? {
        // 1115s: the person's own action, outside the automatic budget.
        return await SharingPersonAction.run {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (try? GroupWire.name(trimmed)) != nil, (try? GroupWire.name(owner)) != nil, !isWorking else { return nil }
            isWorking = true
            defer { isWorking = false }
            let draft = trimmed + "\u{1F}" + owner
            let operationID: UUID
            if let createOperation, createOperation.draft == draft { operationID = createOperation.id }
            else { operationID = UUID(); createOperation = (draft, operationID) }
            do {
                // 11/20: the person's own 作る: after a device was taken off, a fresh start first.
                _ = try await (client as? ProductionGroupWindowClient)?.startFreshAfterRevocation()
                let window = try await client.createWindow(name: trimmed, ownerDisplayName: owner, operationID: operationID)
                createOperation = nil
                UsageCounter.shared.count(.madoCreated)  // Usage (11/7)
                GroupDisplayName.remember(owner)
                // Keep the created window on an invitation-network failure; retrying must not create another window.
                // 11/22 (A5): the next screen's 「招待リンクを送る」 makes the link then.
                _ = try? await client.createInvitation(windowID: window.id, operation: GroupOperation(expectedRevision: window.revision))
                await load()
                return window
            } catch {
                if (error as? GroupSubscriptionError) == .ownerPlusRequired {
                    message = nil
                    needsPlus = true
                } else {
                    message = GroupWindowPresentation.message(for: error)
                }
                return nil
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var requestFirstWindowNotifications: @MainActor () -> Void = {
        _ = Task { await GroupAdmissionService.shared.refresh(requestPermission: true) }
    }
}

/// Creating a window for up to six people (two people use it too). Reached
/// from 「まどを作る」 in the まど tab.
struct GroupWindowCreateScreen: View {
    @StateObject private var model: GroupWindowListModel
    @Environment(\.membershipAccess) private var membershipAccess
    @State private var name = ""
    @State private var ownerName = GroupDisplayName.remembered
    @State private var createdWindowID: String?
    /// 11/22 (A5): the invitation was sent, or 「あとで」 was pressed.
    @State private var invitedOrLater = false
    @Environment(\.requestFirstWindowNotifications) private var requestNotifications
    @State private var countedEntry = false
    @State private var requestedPermission = false
    private enum Field { case name, owner }
    @FocusState private var typing: Field?
    /// Plus was bought from the relay's 「Plus required」: make the window
    /// once more by itself, without a second 「作る」.
    @State private var createsAfterPurchase = false
    @State private var retriedAfterPurchase = false
    @State private var offeredBeforeCreation = false

    init(client: any GroupWindowMediaClient) {
        _model = StateObject(wrappedValue: GroupWindowListModel(client: client))
    }

    private func create() {
        // The keyboard goes away at once, so the button saying it is making shows (11/6).
        typing = nil
        Task { createdWindowID = await model.create(name: trimmed, ownerName: trimmedOwner)?.id }
    }

    private func requestNotificationsOnce() {
        guard !requestedPermission else { return }
        requestedPermission = true
        requestNotifications()
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedOwner: String { ownerName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { !GroupDisplayName.fits(trimmed) || !GroupDisplayName.fits(trimmedOwner) }

    /// 11/14 (family journey A3): Plus bought (or restored) from the prompt
    /// under the names: make the window with them, as 「作る」 would, without
    /// a second press. A cancelled, failed or pending purchase never calls this.
    private func createOfferModel() -> MembershipOfferModel {
#if DEBUG
        if CommandLine.arguments.contains("--empty-window-fixture") { return .preview() }
#endif
        return .live()
    }

    /// 12/26: a person's first window is asked of the relay without Plus (it
    /// allows one, up to the first photo). The relay decides: where it still
    /// needs Plus, it says so and the offer follows, as after any refusal.
    private var asksRelayWithoutPlus: Bool {
        !GroupWindowListNavigation.shared.lastListed.contains { $0.myRole == .owner }
    }

    private var validNames: Bool {
        (try? GroupWire.name(trimmed)) != nil && (try? GroupWire.name(trimmedOwner)) != nil
    }

    private func createAfterPromptPurchase() {
        guard PlusPurchaseContinuation.createsWindow(
            name: trimmed, ownerName: trimmedOwner, namesFit: validNames,
            isWorking: model.isWorking, alreadyCreated: createdWindowID != nil)
        else { return }
        // The relay can still refuse once (Plus not seen there yet): the
        // existing sheet then retries once more by itself.
        create()
    }

    var body: some View {
        // The new window takes this page's place, so Back goes to the list,
        // not to the form that already made it (11/6: Back reopened the form).
        if let createdWindowID {
            if invitedOrLater {
                // 11/22 (A5): then the new まど itself, with 「写真を届ける」.
                GroupWindowScreen(client: model.client, windowID: createdWindowID, reopeningWindow: false)
                    .onAppear(perform: requestNotificationsOnce)
            } else {
                // 11/22 (A5): just made, the one thing to do is inviting.
                GroupWindowFirstInviteScreen(client: model.client, windowID: createdWindowID,
                                             onLeave: requestNotificationsOnce) {
                    invitedOrLater = true
                }
            }
        } else {
            form.onAppear {
                guard !countedEntry else { return }
                countedEntry = true
                UsageCounter.shared.count(.madoCreateOpened)
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField("例：猫友のまど・実家のまど", text: VisibleTextInput.binding($name))
                    .focused($typing, equals: .name)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("group-window-create-name")
            } header: { Text("まどの名前") }
            Section {
                TextField("例：さや・お母さん", text: VisibleTextInput.binding($ownerName))
                    .textContentType(.nickname)
                    .focused($typing, equals: .owner)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("group-window-create-owner-name")
            } header: { Text("あなたの名前") }
              footer: {
                  Text(tooLong ? GroupDisplayName.tooLongMessage : NSLocalizedString("メンバーには、この名前で表示されます。", comment: ""))
                      .foregroundStyle(tooLong ? .red : .secondary)
              }
            if let message = model.message {
                Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            // The button sits right under the name, not at the bottom of an empty screen.
            Section {
                let decision = membershipAccess.decision(for: .createOwnWindow)
                if decision == .allowed || decision == .membershipRequired || asksRelayWithoutPlus || model.isWorking {
                    Button {
                        UsageCounter.shared.count(.madoCreateSubmitted)
                        typing = nil
                        retriedAfterPurchase = false
                        offeredBeforeCreation = false
                        if decision == .allowed || asksRelayWithoutPlus { create() }
                        else {
                            offeredBeforeCreation = true
                            model.needsPlus = true
                        }
                    } label: {
                        // While the relay makes it, the button says so instead of only graying out.
                        WorkingLabel(title: NSLocalizedString("作る", comment: ""), workingTitle: NSLocalizedString("作っています…", comment: ""), working: model.isWorking)
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!validNames || model.isWorking)
                    .accessibilityIdentifier("group-window-create-confirm")
                } else {
                    MembershipAccessNotice(decision: decision)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if asksRelayWithoutPlus, membershipAccess.decision(for: .createOwnWindow) == .membershipRequired {
                        Text("最初の1枚まで、申し込みなしで届けられます。")
                    }
                    GroupWindowStandardsAgreement(action: NSLocalizedString("作る", comment: ""))
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .navigationTitle("まどを作る")
        .navigationBarTitleDisplayMode(.inline)
        // 11/25: no 「戻る」 while it is being made (the invite step would be skipped).
        .navigationBarBackButtonHidden(model.isWorking)
        .announcesWhenShown(model.message)
        .sheet(isPresented: $model.needsPlus, onDismiss: {
            NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
            guard createsAfterPurchase, !retriedAfterPurchase else { return }
            createsAfterPurchase = false
            // A preflight purchase makes the first attempt. Only a relay refusal uses the retry.
            retriedAfterPurchase = !offeredBeforeCreation
            offeredBeforeCreation = false
            createAfterPromptPurchase()
        }) {
            // The relay said Plus is needed (for example, the trial ended on another iPhone).
            MembershipOfferSheet(model: createOfferModel(), context: .createWindow) { result in
                createsAfterPurchase = result == .completed
                model.needsPlus = false
            }
        }
    }
}

/// Under 「作る」 and 「参加する」: pressing it is agreeing to the community
/// standards, said before the press, with the standards one tap away (1.2).
struct GroupWindowStandardsAgreement: View {
    let action: String
    /// 「家族の手帳」 says words as well as photos; a window says photos.
    var isFamilyNotebook = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isFamilyNotebook
                 ? String(format: NSLocalizedString("「%@」を押すと、コミュニティ基準に同意したことになります。人を傷つける言葉や、写っている人の同意がない写真は載せられません。", comment: ""), "\(action)")
                 : String(format: NSLocalizedString("「%@」を押すと、コミュニティ基準に同意したことになります。人を傷つける写真や、写っている人の同意がない写真は届けられません。", comment: ""), "\(action)"))
            if let url = SharingAPIConfiguration.current.communityStandardsURL {
                Link("コミュニティ基準を読む", destination: url)
            }
        }
        .font(.footnote)
        .padding(.top, 8)
        .accessibilityIdentifier("group-window-standards-agreement")
    }
}

extension GroupWidgetCache {
    /// 11/14 (family journey A2): 「ホーム画面に置く」 right after joining or
    /// making a window. The Widget's 「表示する写真」 lists only windows in
    /// this copy, written when the window's page loads; before that, the new
    /// window is written by name alone (no photo yet), so it is there to pick.
    /// A window already here is left as it is.
    @MainActor static func offerForPlacement(windowID: String, windowName: String) {
        guard entry(windowID: windowID) == nil else { return }
        try? update(windowID: windowID, windowName: windowName, photoID: nil, thumbnail: nil,
                    senderDisplayName: nil, capturedAt: nil, isPaused: false)
    }

    /// Chooses a window's home-screen photo again from what this iPhone keeps,
    /// outside the window's own screen (11/7: 「表示する」 in Settings left the
    /// widget as it was). Only a window already on the home screen is touched.
    @MainActor static func refreshKept(windowID: String, store: GroupWindowLocalPhotoStore = .shared,
                                      windowName: String? = nil, isPaused: Bool? = nil, safety: GroupSafety? = nil,
                                      heart: (String) -> Bool? = { _ in nil }) async {
        let safety = safety ?? GroupSafety.shared
        await safety.loadRecords(windowID: windowID)
        let version = visibilityVersion(windowID: windowID)
        let previous = entry(windowID: windowID)
        guard let name = windowName ?? previous?.windowName,
              let entries = try? await store.coverEntries(windowID: windowID) else { return }
        // 11/21s: nor a photo the relay took down (GroupWidgetCache.noteListedPhotos).
        let withdrawn = GroupWidgetCache.withdrawnPhotoIDs(windowID: windowID)
        if let cover = GroupDeliverySuggestions.donatedCover(in: windowID),
           !entries.contains(where: { $0.id == cover && !$0.isHidden })
            || safety.hasReported(cover, in: windowID) || withdrawn.contains(cover) {
            GroupDeliverySuggestions.remove(windowID)
        }
        let newest = entries.first { !$0.isHidden && !safety.hasReported($0.id, in: windowID) && !withdrawn.contains($0.id) }
        let keepsCachedImage = previous?.photoID == newest?.id && previous?.imageFileName != nil
            && previous.flatMap(GroupWidgetCache.imageURL(for:)) != nil
        var thumbnail: Data?
        if !keepsCachedImage, let newest, let url = await store.imageURL(photoID: newest.id, windowID: windowID) {
            thumbnail = await Task.detached(priority: .utility) { GroupWidgetCache.thumbnail(at: url) }.value
        }
        // A foreground hide may happen while the photo is looked up above.
        guard let current = try? await store.coverEntries(windowID: windowID) else { return }
        let excluded = withdrawnPhotoIDs(windowID: windowID)
        guard newest?.id == current.first(where: {
            !$0.isHidden && !safety.hasReported($0.id, in: windowID) && !excluded.contains($0.id)
        })?.id else { return }
        let latest = entry(windowID: windowID)
        if latest != previous {
            // An overlapping repair or heart write won the race. Reuse its
            // metadata and JPEG, unless the window has since been removed.
            if latest != nil {
                await refreshKept(windowID: windowID, store: store, windowName: windowName, isPaused: isPaused,
                                  safety: safety, heart: heart)
            }
            return
        }
        do {
            try GroupWidgetCache.update(
                windowID: windowID, windowName: name, photoID: newest?.id, thumbnail: thumbnail,
                // No "から" line under a photo this iPhone sent.
                senderDisplayName: newest.flatMap { $0.isOwn ? nil : $0.senderDisplayName },
                capturedAt: newest?.createdAt, isPaused: isPaused ?? previous?.isPaused ?? false,
                caption: newest?.caption,
                myHeartActive: newest.flatMap { heart($0.id) } ?? (newest?.id == previous?.photoID && previous?.myHeartActive == true),
                visibilityVersion: version
            )
        } catch {
            return
        }
    }

    /// Reconcile every existing placement on foreground, including an empty
    /// entry left by an interrupted receive. Unchanged images need no JPEG.
    @MainActor static func repairMissingImages(store: GroupWindowLocalPhotoStore = .shared) async {
        for cached in entries() {
            await refreshKept(windowID: cached.windowID, store: store)
        }
    }
}

/// The system share sheet for an invitation, opened by code so
/// 「招待リンクを送る」 can renew an old link and share the new one in one
/// press (11/7, W3).
/// It only hands the items over; nothing is drawn or kept.
struct GroupInvitationShareSheet: UIViewControllerRepresentable {
    let item: String
    let message: String
    /// 11/14 (A5): the family notebook's invitation uses the same sheet.
    var completedUsage: UsageEvent = .madoInviteShared
    let onFinish: () -> Void
    /// 11/22 (A5): only when the link was actually handed to an app.
    var onCompleted: (() -> Void)? = nil

    var shareText: String { message.isEmpty ? item : message + "\n" + item }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        // One plain text item keeps the message and the complete link together on Copy.
        let controller = UIActivityViewController(activityItems: [shareText], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            if completed { UsageCounter.shared.count(completedUsage) }  // Usage (11/7)
            onFinish()
            if completed { onCompleted?() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// While a press is being done, the button says so instead of only graying out (11/6).
struct WorkingLabel: View {
    let title: String
    let workingTitle: String
    let working: Bool
    var body: some View {
        if working {
            HStack(spacing: 8) { ProgressView(); Text(LocalizedStringKey(workingTitle)) }
        } else {
            Text(LocalizedStringKey(title))
        }
    }
}

/// The selected cat's cover, then recent photos, fetched only from this iPhone.
struct WindowEntryCard<Destination: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let candidates: [PlusOfferPhoto]
    let destination: () -> Destination
    @Environment(\.membershipAccess) private var access
    @State private var unavailable = Set<String>()
    @State private var loadedID: String?

    var body: some View {
        let photo = candidates.first { !unavailable.contains($0.localIdentifier) }
        VStack(alignment: .leading, spacing: 0) {
            if let photo {
                Color.clear.aspectRatio(2, contentMode: .fit)
                    .overlay {
                        PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                                            targetPixelSize: CGSize(width: 1000, height: 500), targetAspectRatio: 2,
                                            networkAccessAllowed: false, onLoadResult: { success in
                            if success { loadedID = photo.localIdentifier }
                            else { unavailable.insert(photo.localIdentifier) }
                        })
                        .id(photo.localIdentifier)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("猫の写真")
                    .accessibilityIdentifier("window-entry-photo")
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Group {
                        if let photo, loadedID == photo.localIdentifier {
                            PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                                                targetPixelSize: CGSize(width: 100, height: 100), networkAccessAllowed: false)
                                .clipShape(Circle())
                        } else {
                            GroupMemberAvatar(name: GroupDisplayName.remembered, size: 36)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 2) }
                    ForEach(0..<3) { _ in
                        Circle().strokeBorder(.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                            .frame(width: 34, height: 34)
                    }
                }
                .accessibilityHidden(true)
                Text("家族や猫友と、猫の写真を届け合えます。")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                NavigationLink { destination() } label: {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        // 12/26: no Plus mark: a first window needs none.
                        Text("まどを作る").fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(typeSize.isAccessibilitySize ? .roundedRectangle(radius: 16) : .capsule)
                .accessibilityIdentifier("group-window-empty-create")
                // 12/27: invited before installing: join with the copied link.
                InvitationPasteRow()
            }
            .padding(16)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("group-window-empty")
    }
}

extension WindowEntryCard where Destination == EmptyView {
    static func photos(cover: CatProfilePhotoPresentation?, recent: [PhotoPresentation]) -> [PlusOfferPhoto] {
        let sorted = recent.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        let first = cover.map { [PlusOfferPhoto(localIdentifier: $0.localIdentifier, catBoundingBox: $0.catBoundingBox)] } ?? []
        return first + sorted.filter { $0.localIdentifier != cover?.localIdentifier }.map {
            PlusOfferPhoto(localIdentifier: $0.localIdentifier, catBoundingBox: $0.catBoundingBox)
        }
    }
}

/// Shown in the まど tab only in builds with group windows turned on.

#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
private enum WindowListStudy {
    static let arguments = CommandLine.arguments
    static let variant = arguments.first { $0.hasPrefix("--list-study=") }?.components(separatedBy: "=").last
    static let count = arguments.contains("--six-rooms") ? 6 : arguments.contains("--three-rooms") ? 3 : 1
    static let names = ["実家のまど", "猫友のまど", "わが家のまど", "姉のまど", "祖父母のまど", "友だちのまど"]

    static func coverNumber(for id: String) -> Int {
        Int(id.components(separatedBy: "study-room-").last ?? "") ?? 1
    }
}

#endif

private struct WindowCardAction: Identifiable {
    let id = UUID()
    let room: GroupWindow
    let camera: Bool

    @MainActor init(room: GroupWindow, camera: Bool) {
        self.room = room
        self.camera = camera
        UsageCounter.shared.count(camera ? .madoCameraTapped : .madoLibraryTapped)
    }
}

private extension View {
    func windowCardPresentation<Composer: View>(_ action: Binding<WindowCardAction?>,
                                                 @ViewBuilder content: @escaping (WindowCardAction) -> Composer) -> some View {
        func route(camera: Bool) -> Binding<WindowCardAction?> {
            Binding(get: { action.wrappedValue.flatMap { $0.camera == camera ? $0 : nil } },
                    set: { value in
                        if action.wrappedValue?.camera == camera { action.wrappedValue = value }
                    })
        }
        return sheet(item: route(camera: false), content: content)
            .fullScreenCover(item: route(camera: true), content: content)
    }
}

struct WindowCardRecipients {
    private(set) var selected: Set<String>
    init(target: String) { selected = [target] }

    mutating func removeUnavailable(in eligible: Set<String>) {
        selected.formIntersection(eligible)
    }

    mutating func toggle(_ id: String) {
        if selected.contains(id) {
            if selected.count > 1 { selected.remove(id) }
        } else {
            selected.insert(id)
        }
    }
}

/// Foreground views observe operations by window and participant. The sealed outbox
/// survives termination; dismissing a composer never owns or cancels its transfer.
@MainActor
private final class WindowDeliveryQueue: ObservableObject {
    static let shared = WindowDeliveryQueue()
    struct Item {
        var preview: GroupSharePreviewImage
        let memo: String
        var failure: String?
    }
    @Published private(set) var items: [UUID: Item] = [:]
    @Published private var limitedOn: [String: Date] = [:]
    weak var visibleScreen: GroupWindowScreenModel?
    // These sealed copies still belong to the confirmation sheet.
    private var awaitingDecision = Set<UUID>()
    // An outbox read already in flight can still return a discarded operation.
    private var discardedOperations = Set<UUID>()

    struct Batch {
        var staged: [(GroupWindow, Item)] = []
        var failures: [(window: GroupWindow, reason: String)] = []
        var message: String {
            if NekoDisplayLocale.usesEnglish {
                return failures.map { "\($0.window.name): \($0.reason)" }.joined(separator: "\n")
            }
            return failures.map { "「\($0.window.name)」は\($0.reason)" }.joined(separator: "、") + "。"
        }
    }

    static let failureNotice = NSLocalizedString("届けられなかった写真があります", comment: "")

    func hasFailure(windowID: String, participantID: String?) -> Bool {
        items.values.contains {
            $0.preview.record.windowID == windowID && $0.preview.record.participantID == participantID
                && $0.preview.record.phase == .failed
        }
    }

    // The relay allows five photos per person per JST day across their windows.
    // Count only this participant's verified receipts. Other devices may have used the remaining slots.
    func readDailyLimit(in windows: [GroupWindow]) async {
        let now = Date()
        var confirmed: [String: Set<String>] = [:]
        for window in windows {
            guard let person = window.activeMembers.first(where: { $0.id == window.myParticipantID })?.personID else { continue }
            let entries = await GroupWindowLocalPhotoStore.shared.entries(windowID: window.id)
            for entry in entries where entry.isOwn && entry.senderParticipantID == window.myParticipantID
                && GroupDeliveryDay.calendar.isDate(entry.createdAt, inSameDayAs: now) {
                confirmed[person, default: []].insert(entry.id)
            }
        }
        for (person, ids) in confirmed where ids.count >= 5 { limitedOn[person] = now }
    }

    func atLimit(_ window: GroupWindow) -> Bool {
        guard let person = window.activeMembers.first(where: { $0.id == window.myParticipantID })?.personID,
              let date = limitedOn[person] else { return false }
        return GroupDeliveryDay.calendar.isDate(date, inSameDayAs: .now)
    }

    func restore(windowID: String, participantID: String, client: any GroupWindowMediaClient) async {
        for saved in await client.stagedDeliveries(windowID: windowID) {
            guard !Task.isCancelled else { return }
            restore(saved, windowID: windowID, participantID: participantID)
        }
    }

    func restore(_ saved: GroupPendingDelivery, windowID: String, participantID: String) {
        guard saved.stagedParticipantID == participantID, !awaitingDecision.contains(saved.operationID),
              !discardedOperations.contains(saved.operationID), items[saved.operationID] == nil,
              let image = UIImage(data: saved.jpeg) else { return }
        let record = GroupShareDeliveryPreview(operationID: saved.operationID, windowID: windowID,
            participantID: participantID, jpeg: saved.jpeg, createdAt: saved.createdAt,
            phase: saved.confirmationPhotoID == nil ? .failed : .unconfirmed, photoID: saved.confirmationPhotoID)
        items[saved.operationID] = Item(preview: .init(record: record, image: image), memo: saved.caption ?? "",
            failure: saved.confirmationPhotoID == nil ? Self.failureNotice : NSLocalizedString("届いたか確かめています。", comment: ""))
    }

    func enqueue(_ photo: GroupWindowScreenModel.PreparedPhoto, memo: String, windows: [GroupWindow],
                 client: any GroupWindowMediaClient, continuing previous: Batch = Batch()) async throws -> Batch {
        guard let image = UIImage(data: photo.jpeg), !windows.isEmpty else { throw GroupClientError.invalidResponse }
        var batch = Batch(staged: previous.staged)
        var firstError: Error?
        for window in windows {
            let record = GroupShareDeliveryPreview(operationID: UUID(), windowID: window.id,
                participantID: window.myParticipantID, jpeg: photo.jpeg, createdAt: .now)
            let item = Item(preview: .init(record: record, image: image), memo: memo)
            awaitingDecision.insert(record.operationID)
            do {
                guard !atLimit(window) else { throw GroupClientError.dailyLimit }
                try await seal(item, client: client)
                UsageCounter.shared.rememberWindowPhoto(photo.source, operation: record.operationID)
                batch.staged.append((window, item))
            } catch {
                awaitingDecision.remove(record.operationID)
                firstError = firstError ?? error
                let message = GroupWindowScreenModel.deliveryMessage(for: error)
                let reason = message.split(separator: "。").first.map(String.init) ?? message
                batch.failures.append((window, reason))
            }
        }
        if windows.count == 1, batch.staged.isEmpty, let firstError { throw firstError }
        return batch
    }

    func deliver(_ batch: Batch, client: any GroupWindowMediaClient) {
        for (window, item) in batch.staged {
            let id = item.preview.record.operationID
            guard awaitingDecision.remove(id) != nil else { continue }
            items[id] = item
            start(id, window: window, client: client)
        }
    }

    func cancel(_ batch: Batch, client: any GroupWindowMediaClient) async {
        for (_, item) in batch.staged {
            let id = item.preview.record.operationID
            guard awaitingDecision.contains(id) else { continue }
            await client.discardPendingDelivery(operationID: id)
            awaitingDecision.remove(id)
            UsageCounter.shared.forgetWindowPhoto(operation: id)
        }
    }

    static func announceSending() {
        if UIAccessibility.isVoiceOverRunning { AccessibilityNotification.Announcement(NSLocalizedString("届けています", comment: "")).post() }
    }

    private func delivered(_ id: UUID, photo: GroupPhoto, window: GroupWindow) {
        guard let phase = items[id]?.preview.record.phase, phase != .delivered else { return }
        items[id]?.preview.record.photoID = photo.id
        items[id]?.preview.record.phase = .delivered
        items[id]?.failure = nil
        GroupDeliverySuggestions.rememberDelivery(to: window.id, at: photo.createdAt)
        GroupDeliverySuggestions.donate(window)
        GroupFirstPhotoMemory.forget(windowID: window.id)
        UsageCounter.shared.windowPhotoDelivered(operation: id)
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if UIAccessibility.isVoiceOverRunning { AccessibilityNotification.Announcement(NSLocalizedString("届けました", comment: "")).post() }
        }
    }

    func confirmed(_ id: UUID, photo: GroupPhoto, window: GroupWindow) {
        guard items[id]?.preview.record.phase != .sending else { return }
        delivered(id, photo: photo, window: window)
        items[id] = nil
    }

    private func seal(_ item: Item, client: any GroupWindowMediaClient) async throws {
        let record = item.preview.record
        try await client.stagePhoto(normalizedJPEG: record.jpeg, caption: item.memo, windowID: record.windowID,
            participantID: record.participantID, operationID: record.operationID)
    }

    func retry(_ id: UUID, window: GroupWindow, client: any GroupWindowMediaClient) {
        guard let item = items[id], item.failure != nil,
              window.id == item.preview.record.windowID, window.myParticipantID == item.preview.record.participantID,
              GroupWindowPhotoSelection.canDeliver(window) else { return }
        start(id, window: window, client: client)
    }

    private func start(_ id: UUID, window: GroupWindow, client: any GroupWindowMediaClient) {
        guard var item = items[id] else { return }
        item.failure = nil
        item.preview.record.phase = .sending
        items[id] = item
        let record = item.preview.record
        let leaveMark = AppLeaveCounter.shared.mark()
        Task {
            await SharingPersonAction.run {
                do {
                    let sent = try await SendAfterLeaving.sendStaged(record, since: leaveMark) { record in
                        await GroupSafety.shared.sendPendingBlocks(windowID: window.id)
                        return try await client.sendStagedPhoto(record, caption: item.memo) { photoID in
                            Task { @MainActor in
                                if self.items[id]?.preview.record.phase == .sending { self.items[id]?.preview.record.photoID = photoID }
                            }
                        }
                    }
                    delivered(id, photo: sent, window: window)
                    if let model = visibleScreen, model.windowID == window.id,
                       model.shownWindow?.myParticipantID == record.participantID {
                        await model.keepStagedReceipt(sent, participantID: record.participantID, operationID: id)
                        if model.entries.contains(where: { $0.id == sent.id }) { items[id] = nil }
                    } else {
                        NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
                    }
                } catch {
                    if let pending = error as? GroupDeliveryConfirmationPending {
                        items[id]?.preview.record.photoID = pending.photoID
                        items[id]?.preview.record.phase = .unconfirmed
                        items[id]?.failure = NSLocalizedString("届いたか確かめています。", comment: "")
                        if let model = visibleScreen, model.windowID == window.id,
                           model.shownWindow?.myParticipantID == record.participantID {
                            await model.checkStagedReceipt(photoID: pending.photoID)
                        } else {
                            NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
                        }
                    } else if error as? GroupClientError == .dailyLimit {
                        if let person = window.activeMembers.first(where: { $0.id == record.participantID })?.personID {
                            limitedOn[person] = .now
                        }
                        if let model = visibleScreen, model.windowID == window.id,
                           model.shownWindow?.myParticipantID == record.participantID {
                            model.showDailyPhotoLimit()
                        }
                        await discardPhoto(id, client: client)
                    } else {
                        items[id]?.preview.record.phase = .failed
                        items[id]?.failure = GroupWindowScreenModel.deliveryMessage(for: error)
                    }
                }
            }
        }
    }

    func discard(_ id: UUID, client: any GroupWindowMediaClient) async {
        guard items[id]?.failure != nil else { return }
        await discardPhoto(id, client: client)
    }

    private func discardPhoto(_ id: UUID, client: any GroupWindowMediaClient) async {
        discardedOperations.insert(id)
        items[id] = nil
        UsageCounter.shared.forgetWindowPhoto(operation: id)
        await client.discardPendingDelivery(operationID: id)
    }
}

private struct WindowListCardComposer: View {
    let action: WindowCardAction
    let rooms: [GroupWindow]
    @StateObject private var model: GroupWindowScreenModel

    init(action: WindowCardAction, rooms: [GroupWindow], client: any GroupWindowMediaClient) {
        self.action = action
        self.rooms = rooms
        _model = StateObject(wrappedValue: GroupWindowScreenModel(client: client, windowID: action.room.id))
    }

    var body: some View { WindowCardComposer(action: action, rooms: rooms, model: model) }
}

private struct WindowCardComposer: View {
    let action: WindowCardAction
    let rooms: [GroupWindow]?
    @ObservedObject var model: GroupWindowScreenModel
    @ObservedObject private var queue = WindowDeliveryQueue.shared
    @Environment(\.groupWindowCatPhotos) private var catPhotos
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var ready = false
    // A cached room may open the picker immediately. Do not expose a send
    // action for that selection until the first detail response confirms it.
    @State private var verifiedInitialTarget = false
    @State private var detailRooms: [GroupWindow]?
    @State private var reloadID = 0
    @State private var blocked: String?
    @State private var problem: String?
    @State private var pickedItem: PhotosPickerItem?
    @State private var prepared: GroupWindowScreenModel.PreparedPhoto?
    @State private var originalMembers: [String: String]
    @State private var recipients: WindowCardRecipients
    @State private var memo = ""
    @State private var working = false
    @State private var partial: WindowDeliveryQueue.Batch?
    @FocusState private var captionFocused: Bool

    init(action: WindowCardAction, rooms: [GroupWindow]?, model: GroupWindowScreenModel) {
        self.action = action
        self.rooms = rooms
        self.model = model
        _ready = State(initialValue: !action.camera && model.eligibleCameraParticipant == action.room.myParticipantID)
        _originalMembers = State(initialValue: Dictionary(uniqueKeysWithValues: (rooms ?? [action.room]).map { ($0.id, $0.myParticipantID) }))
        _recipients = State(initialValue: WindowCardRecipients(target: action.room.id))
    }

    private var listed: [GroupWindow] { rooms ?? detailRooms ?? [action.room] }

    private var eligibleRooms: [GroupWindow] {
        listed.filter {
            originalMembers[$0.id] == $0.myParticipantID && GroupWindowPhotoSelection.canDeliver($0)
                && ($0.id != action.room.id || targetAvailable)
        }
    }
    private var targetAvailable: Bool {
        GroupWindowPhotoSelection.isAvailable(room: action.room, listed: listed, participant: model.eligibleCameraParticipant)
    }
    private var eligibleIDs: Set<String> { Set(eligibleRooms.map(\.id)) }

    private var unavailableMessage: String {
        let listedTarget = listed.first { $0.id == action.room.id }
        let stopped = [model.shownWindow, listedTarget].compactMap { $0 }.first { !GroupWindowPhotoSelection.canDeliver($0) }
        return GroupWindowScreenModel.undeliverableMessage(for: stopped)
    }

    var body: some View {
        ZStack {
            if !verifiedInitialTarget && (working || prepared != nil) {
                ProgressView("写真を確かめています…")
                    .accessibilityIdentifier("group-window-checking-photo")
            } else if let prepared {
                confirmation(prepared)
            } else if working || !ready || blocked != nil || problem != nil {
                ProgressView()
            } else if action.camera {
                cameraView
            } else if catPhotos.isEmpty {
                NavigationStack {
                    PhotosPicker(selection: $pickedItem, matching: .images) { Image(systemName: "photo") }
                        .photosPickerStyle(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } } }
                }
            } else {
                GroupCatPhotoPickerSheet(photos: catPhotos, pickedItem: $pickedItem,
                                         dismissOnSystemPick: false) { identifier in
                    prepare { await model.prepare(localIdentifier: identifier, forCard: true) }
                }
            }
        }
        .interactiveDismissDisabled(working || partial != nil || (action.camera && prepared == nil))
        .task(id: reloadID) {
            if rooms == nil {
                do {
                    let latest = try await model.client.windows()
                    guard !Task.isCancelled else { return }
                    if detailRooms == nil {
                        for room in latest where room.id != action.room.id { originalMembers[room.id] = room.myParticipantID }
                    }
                    detailRooms = latest.sorted { $0.id == action.room.id && $1.id != action.room.id }
                } catch {
                    guard !Task.isCancelled else { return }
                    // Keep only the room being viewed. A previous list may already have removed it.
                    detailRooms = detailRooms?.filter { $0.id == action.room.id }
                }
            }
            let loaded = await model.loadWindow()
            guard !Task.isCancelled else { return }
            if !verifiedInitialTarget {
                guard loaded else {
                    problem = model.message ?? unavailableMessage
                    return
                }
                guard targetAvailable else {
                    if model.shownWindow.map(GroupWindowPresentation.isPaused) == true {
                        dismiss()
                    } else {
                        problem = unavailableMessage
                    }
                    return
                }
                verifiedInitialTarget = true
            }
            if ready {
                reconcileRecipients()
                return
            }
            guard targetAvailable else { problem = unavailableMessage; return }
            if action.camera {
#if DEBUG && targetEnvironment(simulator)
                if model.client is GroupWindowScreenFixture, CommandLine.arguments.contains("--window-camera-fixture") {
                    if CommandLine.arguments.contains("--window-camera-denied") { blocked = VeterinaryCapture.cameraPermissionMessage }
                } else { blocked = await VeterinaryCapture.cameraBlockedReason() }
#else
                blocked = await VeterinaryCapture.cameraBlockedReason()
#endif
            }
            guard !Task.isCancelled else { return }
            guard targetAvailable else { dismiss(); return }
            ready = true
        }
        .task(id: eligibleIDs) { await queue.readDailyLimit(in: eligibleRooms) }
        .onChange(of: eligibleIDs) { _, _ in reconcileRecipients() }
        .onReceive(NotificationCenter.default.publisher(for: .groupWindowListNeedsReload)) { _ in
            if ready { reloadID += 1 }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && ready { reloadID += 1 }
        }
        .onChange(of: pickedItem) { _, item in
            if let item { prepare { await model.prepare(item, forCard: true) } }
        }
        .alert(blocked ?? "", isPresented: Binding(get: { blocked != nil }, set: { if !$0 { blocked = nil } })) {
            Button("設定を開く") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                dismiss()
            }
            Button("キャンセル", role: .cancel) { dismiss() }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("閉じる") { if !verifiedInitialTarget || prepared == nil { dismiss() } }
        }
    }

    private func reconcileRecipients() {
        guard ready else { return }
        recipients.removeUnavailable(in: eligibleIDs)
        if prepared == nil && !working && pickedItem == nil && !targetAvailable {
            dismiss()
        }
    }

    @ViewBuilder private var cameraView: some View {
#if DEBUG && targetEnvironment(simulator)
        if let fixture = model.client as? GroupWindowScreenFixture, CommandLine.arguments.contains("--window-camera-fixture") {
            GeometryReader { geometry in
                Button("カメラ") { capture(AppStoreScreenshotFixture.image(for: "app-store-screenshot-fixture-7")) }
                    .accessibilityIdentifier("fixture-take-photo")
                    .accessibilityValue(String(Int(geometry.size.height.rounded())))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
#if MADO_SHARE_CAPTURE
                if WindowListStudy.variant == "pause-camera" {
                    Button("まどを停止") {
                        Task {
                            await fixture.pauseWindow(action.room.id)
                            NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
                        }
                    }
                    .position(x: geometry.size.width / 2, y: geometry.size.height * 0.7)
                }
#endif
            }.ignoresSafeArea()
        } else { PhotoOnlyCameraView(done: capture).ignoresSafeArea() }
#else
        PhotoOnlyCameraView(done: capture).ignoresSafeArea()
#endif
    }

    private func capture(_ image: UIImage?) {
        guard !working, prepared == nil else { return }
        guard let image, targetAvailable else { dismiss(); return }
        prepare { await model.prepare(capture: image, forCard: true) }
    }

    @MainActor private func prepare(_ read: @escaping @MainActor () async -> GroupWindowScreenModel.PreparedPhoto?) {
        guard !working else { return }
        // Mark the selection before yielding to the image read.
        working = true
        Task {
            defer { working = false }
            guard var photo = await read() else { problem = model.message ?? NSLocalizedString("届けられません", comment: ""); return }
            photo.source = action.camera ? .camera : .library
            prepared = photo
            recipients.removeUnavailable(in: eligibleIDs)
        }
    }

    private func confirmation(_ photo: GroupWindowScreenModel.PreparedPhoto) -> some View {
        NavigationStack {
            List {
                if eligibleRooms.count > 1 || (!eligibleRooms.isEmpty && recipients.selected.isEmpty) {
                    Section("届け先") {
                        ForEach(eligibleRooms) { room in
                            let checked = recipients.selected.contains(room.id)
                            Button {
                                recipients.toggle(room.id)
                            } label: {
                                HStack {
                                    Text(room.name).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(checked ? Color.accentColor : .secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(checked ? .isSelected : [])
                            .accessibilityIdentifier("card-destination-" + room.id)
                            .disabled(working || partial != nil)
                        }
                    }
                } else if let room = eligibleRooms.first, recipients.selected == [room.id] {
                    // One destination needs no picker, but it must still be visible before sending.
                    let destination = String(format: NSLocalizedString("「%@」に届ける", comment: ""), room.name)
                    Text(verbatim: destination)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("window-confirmed-recipient")
                }
                if selectedAtLimit {
                    Text(GroupWindowPresentation.dailyPhotoLimitMessage)
                }
                if recipients.selected.isEmpty && !targetAvailable {
                    Text(unavailableMessage)
                        .accessibilityIdentifier("card-undeliverable")
                }
                if !captionFocused, let image = UIImage(data: photo.jpeg) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220)
                        .accessibilityLabel("届ける写真")
                }
                GroupCaptionField(text: $memo, locked: working || partial != nil, focus: $captionFocused,
                                  thumbnail: captionFocused ? photo.jpeg : nil)
                if let partial {
                    Text(partial.message)
                        .font(.footnote)
                        .announcesWhenShown(partial.message)
                }
            }
            .navigationTitle("まどに届ける")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        if let partial {
                            working = true
                            Task {
                                await queue.cancel(partial, client: model.client)
                                self.partial = nil
                                dismiss()
                            }
                        } else { dismiss() }
                    }.disabled(working)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let partial {
                        Button("もう一度") { Task { await send(photo) } }
                            .buttonStyle(.borderedProminent)
                        if !partial.staged.isEmpty {
                            Button("封できたまどだけ届ける") { finish(partial) }
                                .buttonStyle(.bordered)
                        }
                    } else {
                        Button { Task { await send(photo) } } label: {
                            Label(working ? NSLocalizedString("届けています…", comment: "") : NSLocalizedString("届ける", comment: ""), systemImage: "paperplane")
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(recipients.selected.isEmpty || GroupPhotoCaption.validationMessage(for: memo) != nil ||
                                  !recipients.selected.isSubset(of: eligibleIDs) || selectedAtLimit)
                        .accessibilityIdentifier(action.camera ? "group-window-send-confirm" : "group-library-delivery-send")
                    }
                }
                .disabled(working)
                .padding().background(.regularMaterial)
            }
        }
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        .task(id: recipients.selected) {
            guard let fixture = model.client as? GroupWindowScreenFixture else { return }
            if await fixture.pauseAfterConfirmation(action.room.id, count: recipients.selected.count) {
                NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
            }
        }
#endif
    }

    private var selectedAtLimit: Bool {
        eligibleRooms.contains { recipients.selected.contains($0.id) && queue.atLimit($0) }
    }

    @MainActor private func send(_ photo: GroupWindowScreenModel.PreparedPhoto) async {
        guard !working, verifiedInitialTarget else { return }
        working = true
        defer { working = false }
        let targets = partial?.failures.map(\.window) ?? eligibleRooms.filter { recipients.selected.contains($0.id) }
        guard !targets.isEmpty, partial != nil || targets.count == recipients.selected.count else { return }
        do {
            let batch = try await queue.enqueue(photo, memo: memo, windows: targets, client: model.client,
                                                continuing: partial ?? .init())
            if batch.failures.isEmpty { finish(batch) } else { partial = batch }
        } catch {
            problem = GroupWindowScreenModel.deliveryMessage(for: error)
        }
    }

    private func finish(_ batch: WindowDeliveryQueue.Batch) {
        partial = nil
        dismiss()
        WindowDeliveryQueue.announceSending()
        queue.deliver(batch, client: model.client)
    }
}

struct GroupWindowListSection: View {
    @State private var pendingAction: (id: String, camera: Bool)?
    @State private var actionMessage: String?
    @State private var cardAction: WindowCardAction?
    @StateObject private var model: GroupWindowListModel
    /// 「もう一度」 was pressed and its load is running. Kept here, not on the
    /// model, so background loads do not redraw the list (11/6).
    @State private var reloading = false
    @State private var formerWindows: [GroupWindowLocalPhotoStore.KnownWindow] = []
    @State private var showsLeftWindowNotice = false
    /// 1115s: coming to the front reads the list again at most every 20 s.
    @State private var lastForegroundLoad: Date?
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var openInbox = GroupWindowOpenInbox.shared
    @ObservedObject private var invitationInbox = GroupInvitationInbox.shared
    @Environment(\.membershipAccess) private var membershipAccess

    /// Test builds' new まど layout: 「みんなのまど」 with a small 「＋」, and no
    /// large create button (making a window is rare; seeing them is daily).
    let compactHeader: Bool
    let tabVisit: UUID?
    let usageVisit: UUID?
    let entryPhotos: () -> [PlusOfferPhoto]
    @State private var countedVisit: UUID?
    @State private var checkedFormerWindows = false
    /// 11/22: a long press on 「みんなのまど」 shows where the last failed list
    /// read stopped (no words for anyone who does not look for it).
    @State private var showsDiagnosis = false
    /// 1/2: the ＋ is a menu of the two kinds wherever a window for everyone
    /// can be made. Once this iPhone has made its one, that kind stays on the
    /// menu, dimmed, so it is plain why another cannot be made.
    @State private var ownsPublicWindow = false
    @State private var showsPublicCreate = false

    @ViewBuilder private var headerCreateLabel: some View {
        if openInbox.showsCreatePrompt {
            Label("まどを作る", systemImage: "plus")
                .labelStyle(.titleAndIcon)
                .font(.body.weight(.semibold))
        } else {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
        }
    }

    private func readWindowKindsOffer() {
        ownsPublicWindow = PublicWindowMaking.isOn && !PublicWindowOwnerStore.ownedWindowIDs().isEmpty
    }

    init(client: any GroupWindowMediaClient, compactHeader: Bool = false, tabVisit: UUID? = nil,
         usageVisit: UUID? = nil, entryPhotos: @escaping () -> [PlusOfferPhoto] = { [] }) {
        self.entryPhotos = entryPhotos
        self.usageVisit = usageVisit
        self.tabVisit = tabVisit
        _model = StateObject(wrappedValue: GroupWindowListModel(client: client))
        self.compactHeader = compactHeader
    }

    var body: some View {
        let known = knownCards
        // No window yet: 「まどを作る」 below is the one way in, so the header
        // 「＋」 is hidden (11/7). A failed load keeps it, having no other.
        // 1/2: where a window for everyone can be made, the 「＋」 is the way to
        // it, so it stays: a shop with no family window had only the list's foot.
        let hidesHeaderCreate = model.windows.isEmpty && known.isEmpty && model.message == nil
            && !PublicWindowMaking.isOn
        VStack(alignment: .leading, spacing: 10) {
            // 11/23: no 「みんなのまど」 heading under the title 「まど」; the
            // 「＋」 sits on the title row (toolbar below), the cards say the rest.
            if !compactHeader {
                Text("みんなのまど")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .onLongPressGesture(minimumDuration: 1.5) { showsDiagnosis.toggle() }
            }
            if let invitation = invitationInbox.pending, invitationInbox.isSetAside, invitationInbox.isWaiting,
               !model.windows.contains(where: { $0.id == invitation.windowID }) {
                // A join still waiting, closed earlier: open it again from here.
                Button { invitationInbox.reopen() } label: { waitingInvitationRow }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("group-window-waiting-invitation")
            }
            // 1/2: the kind of window, said once above its cards, with the words
            // the ＋ uses. Windows for a family and windows for everyone looked alike.
            if compactHeader, !model.windows.isEmpty || (!known.isEmpty && (!model.hasLoaded || model.message != nil)) {
                Label("家族や友だち", systemImage: "person.2")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("window-list-family-heading")
            }
            // The window page is pushed by the まど list itself (openedWindow),
            // so a window opened from anywhere has the list under it.
            ForEach(model.windows) { window in
                let canDeliver = GroupWindowPhotoSelection.canDeliver(window)
                ZStack(alignment: .bottomTrailing) {
                    Button {
                        GroupWindowListNavigation.shared.openedWindow = GroupWindowRoute(windowID: window.id)
                    } label: {
                        GroupWindowCard(window: window, reservesActions: canDeliver,
                                        hasCamera: WindowPhotoButtons.hasCamera(model.client))
                    }
                    .buttonStyle(.plain)
                    .modifier(WindowFailureNotice(windowID: window.id, participantID: window.myParticipantID, client: model.client))
                    if canDeliver {
                        WindowPhotoButtons(client: model.client, cardID: window.id, cardName: window.name) { camera in
                            cardAction = WindowCardAction(room: window, camera: camera)
                        }
                        .padding(WindowPhotoButtons.inset)
                    }
                }
            }
            if model.windows.isEmpty, !model.hasLoaded || model.message != nil {
                // Names kept on this iPhone from the last visit: shown while the
                // list loads, and kept when the relay cannot be reached.
                ForEach(known, id: \.windowID) { entry in
                    ZStack(alignment: .bottomTrailing) {
                        let hasCamera = WindowPhotoButtons.hasCamera(model.client)
                        Button {
                            pendingAction = nil
                            GroupWindowListNavigation.shared.openedWindow = GroupWindowRoute(windowID: entry.windowID)
                        } label: {
                            KnownWindowCard(entry: entry, hasCamera: hasCamera)
                        }
                        .buttonStyle(.plain)
                        .modifier(WindowFailureNotice(windowID: entry.windowID, participantID: nil, client: model.client))
                        if !entry.isPaused {
                            WindowPhotoButtons(client: model.client, cardID: entry.windowID, cardName: entry.windowName,
                                waitingForCamera: pendingAction?.id == entry.windowID ? pendingAction?.camera : nil) { camera in
                                    if model.readsInProgress == 0, model.hasLoaded, let message = model.message {
                                        actionMessage = message
                                    } else {
                                        pendingAction = (entry.windowID, camera)
                                    }
                                }
                                .padding(WindowPhotoButtons.inset)
                        }
                    }
                }
                if !model.hasLoaded && known.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .accessibilityLabel("まどを読み込んでいます")
                        .accessibilityIdentifier("group-window-list-loading")
                }
            }
            if model.windows.isEmpty, model.hasLoaded, model.message == nil, known.isEmpty {
                if compactHeader, checkedFormerWindows, formerWindows.isEmpty,
                   !(invitationInbox.isSetAside && invitationInbox.isWaiting && invitationInbox.pending != nil) {
                    WindowEntryCard(candidates: entryPhotos()) {
                        GroupWindowCreateScreen(client: model.client)
                    }
                } else if checkedFormerWindows || !compactHeader {
                    // Nothing yet: what a まど is, in one line, and the way in
                    // (11/24). An invited person comes by the link, not here.
                    VStack(spacing: 12) {
                        Text("家族や猫友と、猫の写真を届け合えます。").font(.subheadline).foregroundStyle(.secondary)
                        if compactHeader {
                            NavigationLink {
                                GroupWindowCreateScreen(client: model.client)
                            } label: {
                                // 12/26: no Plus mark: a first window needs none.
                                Label("まどを作る", systemImage: "plus")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("group-window-empty-create")
                        }
                        // 12/27: invited before installing: join with the copied link.
                        InvitationPasteRow()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .accessibilityIdentifier("group-window-empty")
                }
            }
            if let message = model.message {
                if model.windows.isEmpty && known.isEmpty {
                    // Nothing to show and the relay could not be reached: say so, with a retry.
                    VStack(spacing: 12) {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Button {
                            reloading = true
                            Task {
                                defer { reloading = false }
                                await SharingPersonAction.run { await model.load() }
                                await loadFormerWindows()
                            }
                        } label: {
                            WorkingLabel(title: NSLocalizedString("もう一度", comment: ""), workingTitle: NSLocalizedString("読み込んでいます…", comment: ""), working: reloading)
                        }
                            .disabled(model.isWorking || reloading)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .accessibilityIdentifier("group-window-list-failed")
                }
                // 11/22: with the cards kept from last time on screen, a failed
                // refresh says nothing. Each card still opens, and the list is
                // read again the next time the tab is shown.
                // 11/26: test builds only (it shows an ID and an internal code).
                if InternalDiagnosis.isOn, showsDiagnosis, let failure = model.lastFailure {
                    // Only after a long press on 「みんなのまど」: the failing stage.
                    Text("診断　" + failure)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("group-window-list-diagnosis")
                }
            }
            if !compactHeader {
                NavigationLink {
                    GroupWindowCreateScreen(client: model.client)
                } label: {
                    Label("まどを作る", systemImage: "plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isWorking)
                .accessibilityIdentifier("group-window-create")
            }
            if !formerWindows.isEmpty {
                Text("前のまど")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                ForEach(formerWindows) { former in
                    NavigationLink {
                        GroupWindowScreen(client: model.client, windowID: former.id, formerName: former.name)
                    } label: {
                        formerRow(former.name)
                    }
                    .buttonStyle(.plain)
                }
                .accessibilityIdentifier("group-window-former-list")
            }
        }
        .onChange(of: model.loadRevision) { _, _ in resolvePendingAction() }
        .onDisappear { pendingAction = nil }
        .alert(actionMessage ?? "", isPresented: Binding(get: { actionMessage != nil }, set: { if !$0 { actionMessage = nil } })) {
            Button("閉じる") { actionMessage = nil }
        }
        .windowCardPresentation($cardAction) { action in
            WindowListCardComposer(action: action, rooms: model.windows, client: model.client)
        }
        .toolbar {
            if compactHeader {
                // The title, with the 11/22 long press for the diagnosis.
                ToolbarItem(placement: .principal) {
                    Text("まど")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .onLongPressGesture(minimumDuration: 1.5) { showsDiagnosis.toggle() }
                }
            }
            if compactHeader && !hidesHeaderCreate {
                ToolbarItem(placement: .topBarTrailing) {
                    Group {
                        if PublicWindowMaking.isOn {
                            Menu {
                                Button { GroupWindowListNavigation.shared.opensCreate = true } label: {
                                    Text("家族や友だちと")
                                    Text("招待した人だけ")
                                    Image(systemName: "person.2")
                                }
                                .accessibilityIdentifier("window-kind-family")
                                Button { showsPublicCreate = true } label: {
                                    Text("みんなに公開")
                                    Text(ownsPublicWindow ? "作成済み" : "だれでも見られる")
                                    Image(systemName: "globe")
                                }
                                .disabled(ownsPublicWindow)
                                .accessibilityIdentifier("window-kind-public")
                            } label: { headerCreateLabel }
                        } else {
                            NavigationLink {
                                GroupWindowCreateScreen(client: model.client)
                            } label: { headerCreateLabel }
                        }
                    }
                    .disabled(model.isWorking)
                    .accessibilityLabel("まどを作る")
                    .accessibilityIdentifier("group-window-create")
                }
            }
        }
        .onAppear { readWindowKindsOffer() }
        .sheet(isPresented: $showsPublicCreate, onDismiss: readWindowKindsOffer) { PublicWindowCreateView() }
        .onChange(of: model.hasLoaded && model.message == nil ? usageVisit : nil, initial: true) { _, visit in
            guard let visit, visit != countedVisit else { return }
            countedVisit = visit
            UsageCounter.shared.count(model.windows.isEmpty ? .madoTabEmpty : .madoTabPopulated)
        }
        .task(id: tabVisit) { await GroupSharePreviewStore.pruneForHost() }
        .task(id: tabVisit) {
            GroupWidgetCache.markGroupWindowsOn()
            // Once, then when the app comes back or on a pull: switching tabs
            // shows what was read, without reading the whole list again (11/7).
            if !model.hasLoaded || model.message != nil {
                await model.load()
                await loadFormerWindows()
            }
            guard !Task.isCancelled, model.hasLoaded, model.message == nil,
                  openInbox.pendingWindowID == nil, !openInbox.showsCreatePrompt,
                  invitationInbox.pending == nil else { return }
            if pendingAction != nil || cardAction != nil || actionMessage != nil {
                resolvePendingAction()
            } else {
                GroupWindowListNavigation.shared.openOnlyWindow(for: tabVisit, windows: model.windows)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Automatic (unmarked, within the budget); not again within 20 s (1115s).
            guard phase == .active, model.hasLoaded,
                  SharingForegroundGap.allows(since: lastForegroundLoad) else { return }
            lastForegroundLoad = .now
            Task { await model.load(); await loadFormerWindows() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .groupWindowListNeedsReload)) { _ in
            // 「前のまど」 too, so a window just left or forgotten shows where it now is (11/7).
            Task { await model.load(); await loadFormerWindows() }
        }
        .task(id: openInbox.pendingWindowID) {
            guard let requested = openInbox.pendingWindowID else { return }
            // 11/7: the photo the home screen showed opens on top of its window.
            let photoID = openInbox.pendingPhotoID
            openInbox.consume()
            // Opened from a notification or the Widget: the person's own read (1115s).
            if !model.windows.contains(where: { $0.id == requested }) {
                await SharingPersonAction.run { await model.load() }
                await loadFormerWindows()
            }
            // Open only a window this iPhone is still a member of.
            if model.windows.contains(where: { $0.id == requested }) {
                GroupWindowListNavigation.shared.openedWindow = GroupWindowRoute(windowID: requested, photoID: photoID)
            } else if model.hasLoaded, model.message == nil {
                // A Widget of a window left or ended: its 「前のまど」 page with
                // the photos kept here (11/7). Nothing kept: say so, once (E1).
                let store = GroupWindowLocalPhotoStore.shared
                let former = await store.knownWindows().first { $0.id == requested }
                let kept = await store.entries(windowID: requested)
                if let former, !kept.isEmpty {
                    GroupWindowListNavigation.shared.openedWindow = GroupWindowRoute(
                        windowID: requested, photoID: photoID, formerName: former.name)
                } else {
                    showsLeftWindowNotice = true
                }
            } else if model.message != nil, GroupWidgetCache.entry(windowID: requested) != nil {
                // Offline: open what this iPhone kept; the window reads again
                // when it can (11/7: the tap did nothing).
                GroupWindowListNavigation.shared.openedWindow = GroupWindowRoute(windowID: requested, photoID: photoID)
            }
        }
        .alert("このまどは終わりました", isPresented: $showsLeftWindowNotice) {
            Button("閉じる", role: .cancel) {}
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("group-window-list")
    }

    private var knownCards: [GroupWidgetCache.Entry] {
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if WindowListStudy.variant == "instant" {
            return [.init(windowID: "fixture-window", windowName: WindowListStudy.names[0], photoID: nil,
                          imageFileName: nil, senderDisplayName: nil, capturedAt: nil, isPaused: false)]
        }
#endif
        return GroupWidgetCache.entries()
    }

    private func resolvePendingAction() {
        guard let intent = pendingAction else { return }
        pendingAction = nil
        let room = model.lastReadSucceeded ? model.windows.first { $0.id == intent.id } : nil
        if let room, GroupWindowPhotoSelection.canDeliver(room) {
            cardAction = WindowCardAction(room: room, camera: intent.camera)
        } else {
            actionMessage = room == nil ? model.message ?? GroupWindowScreenModel.undeliverableMessage(for: nil)
                : GroupWindowScreenModel.undeliverableMessage(for: room)
        }
    }

    private var waitingInvitationRow: some View {
        HStack(spacing: 12) {
            Label("参加の手続き中です", systemImage: "hourglass")
                .font(.body.weight(.semibold))
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    /// Windows with photos kept here that the relay no longer lists for this
    /// iPhone. Only after a successful load, so being offline hides nothing.
    private func loadFormerWindows() async {
        guard model.hasLoaded, model.message == nil else { return }
        let store = GroupWindowLocalPhotoStore.shared
        let current = Set(model.windows.map(\.id))
        var former: [GroupWindowLocalPhotoStore.KnownWindow] = []
        for known in await store.knownWindows() where !current.contains(known.id) {
            if !(await store.entries(windowID: known.id)).isEmpty { former.append(known) }
        }
        formerWindows = former
        checkedFormerWindows = true
    }

    private func formerRow(_ name: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.semibold))
                Text("前のまどです。届いた写真は見られます").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }


}

/// A window is its newest photo: the card shows it (the Widget's copy, or the
/// newest photo kept on this iPhone; the list's own pass keeps the newest
/// one, 11/22), the name over it, and who is in it.
private struct WindowFailureNotice: ViewModifier {
    let windowID: String
    let participantID: String?
    let client: any GroupWindowMediaClient
    @ObservedObject private var queue = WindowDeliveryQueue.shared
    @State private var rememberedParticipant: String?

    func body(content: Content) -> some View {
        let failed = queue.hasFailure(windowID: windowID, participantID: participantID ?? rememberedParticipant)
        content
            .overlay(alignment: .topLeading) {
                if failed {
                    Text(WindowDeliveryQueue.failureNotice)
                        .font(.caption).padding(6)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(failed ? WindowDeliveryQueue.failureNotice : "")
            .task(id: participantID) {
                var owner = participantID
                if owner == nil {
                    owner = await GroupWindowLocalPhotoStore.shared.myParticipantID(windowID: windowID)
                    rememberedParticipant = owner
                }
                if let owner { await queue.restore(windowID: windowID, participantID: owner, client: client) }
            }
    }
}

private struct GroupWindowCard: View {
    private func memberSummary(paused: Bool) -> String {
        if paused { return NSLocalizedString("止まっています", comment: "") }
        if window.memberCount == 1 { return NSLocalizedString("1人", comment: "") }
        return String(format: NSLocalizedString("%lld人", comment: ""), Int64(window.memberCount))
    }

    let window: GroupWindow
    let reservesActions: Bool
    let hasCamera: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sharePreview: GroupSharePreviewImage?
    @ObservedObject private var covers = WindowCardCovers.shared
    #if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
    @State private var studyCover: UIImage?
    #endif
    @State private var coverRevision = 0
    /// 11/7 (W1): photos kept here that came after this window was last open.
    @State private var hasNew = false

    var body: some View {
        let photo = covers.photo(in: window.id)
        let checkedCover = sharePreview?.cover(after: photo?.date, windowID: window.id, participantID: window.myParticipantID) ?? photo?.image
        #if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        let shownCover = studyCover ?? checkedCover
        let showsEmpty = covers.isEmpty(window.id) || WindowListStudy.variant == "mixed"
        #else
        let shownCover = checkedCover
        let showsEmpty = covers.isEmpty(window.id)
        #endif
        let paused = GroupWindowPresentation.isPaused(window)
        ZStack(alignment: .bottomLeading) {
            // The card's height comes from the 16:10 box, never from the photo's pixels.
            Color(uiColor: .secondarySystemGroupedBackground)
                .aspectRatio(16 / 10, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    if let cover = shownCover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else if showsEmpty {
                        WindowCardEmptyCover(aboveActions: reservesActions)
                    }
                }
            .clipped()
            .overlay(alignment: .bottom) {
                if shownCover != nil {
                    LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 96)
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(window.name)
                        .font(.title3.bold())
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    Text(memberSummary(paused: paused))
                        .font(.footnote)
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(shownCover != nil ? Color.white : paused ? Color.orange : NekoPalette.ink)
                .shadow(color: shownCover != nil ? .black.opacity(0.5) : .clear, radius: 4, y: 1)
                Spacer(minLength: 0)
            }
            .padding(.trailing, reservesActions ? WindowPhotoButtons.diameter + (hasCamera ? WindowPhotoButtons.diameter + WindowPhotoButtons.spacing : 0) + 8 : 0)
            .padding(14)
        }
        .overlay(alignment: .topTrailing) {
            if hasNew {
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.name)、\(paused ? NSLocalizedString("止まっています", comment: "") : GroupWindowPresentation.memberCountText(window))\(hasNew ? NSLocalizedString("、新着あり", comment: "") : "")")
        .modifier(GroupSharePreviewReader(windowID: window.id, participantID: window.myParticipantID, preview: $sharePreview,
                                         waitsForCardCover: true, cardPhoto: photo))
        .onReceive(NotificationCenter.default.publisher(for: GroupWidgetCache.visibilityChanged)) { note in
            if note.object as? String == window.id { coverRevision += 1 }
        }
        .task(id: "\(window.id)/\(coverRevision)") { await loadCover(); await loadNewMark() }
        .onReceive(NotificationCenter.default.publisher(for: .groupWindowNewPhotosDidChange)) { _ in
            // 11/22 (A4): the list's pass just kept this まど's newest photo.
            coverRevision += 1
        }
    }

    /// Only what this iPhone keeps; nothing is fetched (11/7).
    private func loadNewMark() async {
        let entries = await GroupWindowLocalPhotoStore.shared.entries(windowID: window.id)
        hasNew = GroupWindowSeen.hasNew(entries, windowID: window.id)
    }

    private func loadCover() async {
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if WindowListStudy.variant != nil {
            let number = WindowListStudy.coverNumber(for: window.id)
            if WindowListStudy.variant == "mixed", number == 1 { studyCover = nil; return }
            if WindowListStudy.variant == "contrast" {
                let kind = number == 1 ? "bright" : "dark"
                studyCover = AppStoreScreenshotFixture.image(for: AppStoreScreenshotFixture.CatHomeStress.photoPrefix + kind + "-1")
                return
            }
            studyCover = AppStoreScreenshotFixture.image(for: "app-store-screenshot-fixture-\(WindowListStudy.coverNumber(for: window.id))")
            return
        }
#endif
        await covers.load(windowID: window.id)
    }

}

struct WindowCardPhoto {
    let windowID: String
    let photoID: String
    let date: Date
    let image: UIImage
    let visibilityVersion: UInt64
}

extension GroupShareDeliveryPreview {
    func needsPreview(whileLoading kept: GroupWindowLocalPhotoStore.Entry, cardPhoto: WindowCardPhoto?) -> Bool {
        guard kept.id == photoID, kept.isOwn, !kept.isHidden, kept.isRemoved != true,
              kept.senderParticipantID == participantID else { return false }
        guard let cardPhoto else { return true }
        return cardPhoto.windowID == windowID && cardPhoto.photoID != kept.id && cardPhoto.date < kept.createdAt
    }
}

enum WindowCardCover {
    case image(WindowCardPhoto)
    case empty
    case unknown
}

@MainActor
final class WindowCardCovers: ObservableObject {
    static let shared = WindowCardCovers()
    private struct Saved {
        let windowID: String
        let version: UInt64
        let photo: WindowCardPhoto?
    }
    @Published private var recent: [Saved] = []
    private var loading: [String: UUID] = [:]

    private func saved(in windowID: String) -> Saved? {
        let version = GroupWidgetCache.visibilityVersion(windowID: windowID)
        return recent.first { $0.windowID == windowID && $0.version == version }
    }

    func photo(in windowID: String) -> WindowCardPhoto? { saved(in: windowID)?.photo }
    func isEmpty(_ windowID: String) -> Bool { saved(in: windowID).map { $0.photo == nil } ?? false }

    func apply(_ result: WindowCardCover, to windowID: String) {
        let version = GroupWidgetCache.visibilityVersion(windowID: windowID)
        let next: WindowCardPhoto?
        switch result {
        case .unknown: return
        case .empty:
            guard !isEmpty(windowID) else { return }
            next = nil
        case .image(let value):
            guard value.windowID == windowID, value.visibilityVersion == version,
                  photo(in: windowID)?.photoID != value.photoID else { return }
            next = value
        }
        recent = [Saved(windowID: windowID, version: version, photo: next)] + recent.filter { $0.windowID != windowID }.prefix(11)
    }

    func load(windowID: String, store: GroupWindowLocalPhotoStore = .shared, safety: GroupSafety? = nil) async {
        let request = UUID()
        loading[windowID] = request
        defer { if loading[windowID] == request { loading[windowID] = nil } }
        let safety = safety ?? GroupSafety.shared
        await safety.loadRecords(windowID: windowID)
        let version = GroupWidgetCache.visibilityVersion(windowID: windowID)
        let result = await windowCardCover(windowID: windowID, store: store, safety: safety, version: version, request: request)
        guard !Task.isCancelled, loading[windowID] == request, version == GroupWidgetCache.visibilityVersion(windowID: windowID) else { return }
        apply(result, to: windowID)
    }

    private func windowCardCover(windowID: String, store: GroupWindowLocalPhotoStore,
                                 safety: GroupSafety, version: UInt64, request: UUID) async -> WindowCardCover {
        guard GroupWidgetCache.missingEntry(windowID: windowID) != .ended else { return .empty }
        guard let entries = try? await store.coverEntries(windowID: windowID) else { return .unknown }
        guard !Task.isCancelled, loading[windowID] == request else { return .unknown }
        let withdrawn = GroupWidgetCache.withdrawnPhotoIDs(windowID: windowID)
        let visible = entries.filter { !$0.isHidden && !safety.hasReported($0.id, in: windowID) && !withdrawn.contains($0.id) }
        guard let newest = visible.first else { return .empty }
        if let previous = photo(in: windowID) {
            if previous.photoID == newest.id { return .image(previous) }
            if !visible.contains(where: { $0.id == previous.photoID }) { recent.removeAll { $0.windowID == windowID } }
        } else if isEmpty(windowID) {
            recent.removeAll { $0.windowID == windowID }
        }
        let cached = GroupWidgetCache.entry(windowID: windowID)
        let widgetURL = cached?.photoID == newest.id ? cached.flatMap(GroupWidgetCache.imageURL(for:)) : nil
        let privateURL = await store.imageURL(photoID: newest.id, windowID: windowID)
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            for url in [widgetURL, privateURL].compactMap({ $0 }) {
                if let image = GroupPhotoDecoder.image(at: url, maxPixel: 800) { return image }
            }
            return nil
        }.value
        guard let image else { return .unknown }
        return .image(WindowCardPhoto(windowID: windowID, photoID: newest.id, date: newest.createdAt,
                                      image: image, visibilityVersion: version))
    }
}

/// A window with no photo kept on this iPhone yet (11/12 review 10): のわ
/// looking in from the corner of a warm window, never a small icon on an
/// empty card. The cream keeps the black cat visible in dark mode, so the
/// name over it is drawn in ink. Decorative.
private struct WindowCardEmptyCover: View {
    var aboveActions = false
    var body: some View {
        NekoPalette.cream
            .overlay(alignment: .bottomTrailing) {
                Image("Nowa-peek")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: aboveActions ? 64 : 76)
                    .padding(.bottom, aboveActions ? 60 : 0)
                    .padding(.trailing, 18)
            }
            .accessibilityHidden(true)
    }
}

/// A window this iPhone knows from last time, drawn like a loaded one so the
/// tab does not change shape when the relay answers.
private struct KnownWindowCard: View {
    let entry: GroupWidgetCache.Entry
    let hasCamera: Bool
    @State private var sharePreview: GroupSharePreviewImage?
    @ObservedObject private var covers = WindowCardCovers.shared
    @State private var coverRevision = 0

    /// A window known to be paused says so offline too, as a loaded card does (11/7).
    private var detail: String {
        entry.isPaused ? NSLocalizedString("止まっています", comment: "") : ""
    }

    var body: some View {
        let photo = covers.photo(in: entry.windowID)
        let shownCover = sharePreview?.cover(after: photo?.date, windowID: entry.windowID) ?? photo?.image
        ZStack(alignment: .bottomLeading) {
            Color(uiColor: .secondarySystemGroupedBackground)
                .aspectRatio(16 / 10, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    if let cover = shownCover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else if covers.isEmpty(entry.windowID) {
                        WindowCardEmptyCover(aboveActions: !entry.isPaused)
                    }
                }
                .clipped()
                .overlay(alignment: .bottom) {
                    if shownCover != nil {
                        LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 96)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.windowName).font(.title3.bold())
                if !detail.isEmpty { Text(detail).font(.footnote) }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(shownCover != nil ? Color.white : entry.isPaused ? Color.orange : NekoPalette.ink)
            .shadow(color: shownCover != nil ? .black.opacity(0.5) : .clear, radius: 4, y: 1)
            .padding(.trailing, entry.isPaused ? 0 : WindowPhotoButtons.diameter + (hasCamera ? WindowPhotoButtons.diameter + WindowPhotoButtons.spacing : 0) + 8)
            .padding(14)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.isEmpty ? entry.windowName : "\(entry.windowName)、\(detail)")
        .modifier(GroupSharePreviewReader(windowID: entry.windowID, participantID: nil, preview: $sharePreview,
                                         waitsForCardCover: true, cardPhoto: photo))
        .onReceive(NotificationCenter.default.publisher(for: .groupWindowNewPhotosDidChange)) { _ in coverRevision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: GroupWidgetCache.visibilityChanged)) { note in
            if note.object as? String == entry.windowID { coverRevision += 1 }
        }
        .task(id: "\(entry.windowID)/\(entry.photoID ?? "")/\(coverRevision)") {
            await covers.load(windowID: entry.windowID)
        }
    }
}

/// 11/23 (猫友のまど): 「招待する」 away from the seats screen (a young
/// まど's row, 設定). The same link steps and share sheet; the members
/// model reads the まど only when pressed.
struct GroupSeatsInviteButton<Content: View>: View {
    @StateObject private var model: GroupWindowMembersModel
    private let windowName: String
    private let identifier: String
    private let content: (_ preparing: Bool) -> Content
    @State private var sharing: GroupInvitation?
    @State private var preparing = false
    @State private var problem: String?

    init(client: any GroupWindowClient, windowID: String, windowName: String, identifier: String,
         @ViewBuilder content: @escaping (_ preparing: Bool) -> Content) {
        _model = StateObject(wrappedValue: GroupWindowMembersModel(client: client, windowID: windowID))
        self.windowName = windowName
        self.identifier = identifier
        self.content = content
    }

    var body: some View {
        Button(action: share) { content(preparing) }
            .disabled(preparing || model.isWorking)
            .accessibilityIdentifier(identifier)
            .alert("招待リンクを送れませんでした", isPresented: Binding(
                get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
            .sheet(item: $sharing) { invitation in
                GroupInvitationShareSheet(
                    item: invitation.shareText,
                    message: GroupWindowPresentation.inviteMessage(windowName: model.window?.name ?? windowName),
                    onFinish: { sharing = nil }
                )
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
            }
    }

    private func share() {
        preparing = true
        Task {
            defer { preparing = false }
            if let invitation = await model.invitationToShare() {
                sharing = invitation
            } else {
                problem = model.actionErrorMessage ?? model.loadFailureMessage
                    ?? NSLocalizedString("いまは招待できません。", comment: "")
            }
        }
    }
}

private struct FirstInviteNavigationExit: UIViewControllerRepresentable {
    let onPop: () -> Void

    func makeUIViewController(context: Context) -> Observer { Observer() }
    func updateUIViewController(_ controller: Observer, context: Context) { controller.onPop = onPop }

    final class Observer: UIViewController {
        var onPop: (() -> Void)?

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let navigation = navigationController else { return }
            var host: UIViewController = self
            while let parent = host.parent, parent !== navigation { host = parent }
            guard host.parent === navigation, let onPop else { return }
            let check = {
                if !navigation.viewControllers.contains(where: { $0 === host }) { onPop() }
            }
            if let transition = navigation.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { context in
                    if !context.isCancelled { check() }
                }
            } else {
                DispatchQueue.main.async { check() }
            }
        }
    }
}

/// UIKit can report success after SwiftUI has already dismissed the sheet.
/// Keep the two signals for one presentation, even when the same link is reopened.
struct FirstInviteShare {
    struct Presentation: Identifiable {
        let id = UUID()
        let invitation: GroupInvitation
    }

    var presentation: Presentation?
    // SwiftUI clears the sheet item on dismissal. Retain only the attempt ID.
    private var pendingID: UUID?
    private var dismissed = false
    private var completed = false

    mutating func present(_ invitation: GroupInvitation) {
        let item = Presentation(invitation: invitation)
        presentation = item
        pendingID = item.id
        dismissed = false
        completed = false
    }

    mutating func finish(_ attempt: UUID) {
        if pendingID == attempt { presentation = nil }
    }

    mutating func didComplete(_ attempt: UUID) -> Bool {
        guard pendingID == attempt else { return false }
        completed = true
        return advanceIfReady()
    }

    mutating func didDismiss() -> Bool {
        dismissed = true
        return advanceIfReady()
    }

    private mutating func advanceIfReady() -> Bool {
        guard completed, dismissed, pendingID != nil else { return false }
        pendingID = nil
        return true
    }
}

/// 11/23 (猫友のまど): right after 「作る」, the seats of the new まど: who
/// is in it, the open seats, and one 「招待する」. The link made with the
/// まど is sent from here (or made first, when that failed), with the
/// members screen's model and share sheet. Once it is sent, or with
/// 「あとで」, the new まど itself opens. Members, the home screen and the
/// rest stay on 「メンバー」.
struct GroupWindowFirstInviteScreen: View {
    @StateObject private var model: GroupWindowMembersModel
    private let onLeave: () -> Void
    private let onDone: () -> Void
    @State private var share = FirstInviteShare()
    @State private var preparing = false

    init(client: any GroupWindowClient, windowID: String, onLeave: @escaping () -> Void,
         onDone: @escaping () -> Void) {
        _model = StateObject(wrappedValue: GroupWindowMembersModel(client: client, windowID: windowID))
        self.onLeave = onLeave
        self.onDone = onDone
    }

    private var shownWindow: GroupWindow? {
        model.window ?? GroupWindowListNavigation.shared.listedWindows[model.windowID]
    }

    private var name: String { shownWindow?.name ?? "" }

    /// Not yet read (the press reads it first), or a link can be sent now.
    private var canSend: Bool {
        model.window == nil || model.activeInvitation != nil || model.canInvite
    }

    private var problem: String? { model.actionErrorMessage ?? model.loadFailureMessage }

    /// The creator first, then the others, in the order the relay lists them.
    private var seated: [GroupMember] {
        guard let window = shownWindow else { return [] }
        let active = window.activeMembers
        return active.filter { $0.role == .owner } + active.filter { $0.role != .owner }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // The new まど as its card will show it in the list.
                ZStack(alignment: .bottomLeading) {
                    Color(uiColor: .secondarySystemGroupedBackground)
                        .aspectRatio(16 / 10, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay { WindowCardEmptyCover() }
                        .clipped()
                    Text(name)
                        .font(.title3.bold())
                        .foregroundStyle(NekoPalette.ink)
                        .padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
                .accessibilityIdentifier("group-window-first-invite-name")
                seats
                if let window = shownWindow, GroupWindowPresentation.openSeats(window) > 0 {
                    Text(GroupWindowPresentation.openSeatsText(GroupWindowPresentation.openSeats(window)) + "。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("group-window-seats-open-line")
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("group-window-first-invite-problem")
                }
                Button(action: sendInvitation) {
                    Group {
                        if preparing {
                            WorkingLabel(title: NSLocalizedString("招待する", comment: ""), workingTitle: NSLocalizedString("用意しています…", comment: ""), working: true)
                        } else {
                            Text("招待する")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .disabled(preparing || model.isWorking || !canSend)
                .accessibilityIdentifier("group-window-first-invite-send")
                Button("あとで") { onDone() }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(preparing)
                    .accessibilityIdentifier("group-window-first-invite-later")
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .announcesWhenShown(problem)
        .task { await model.load() }
        .background(FirstInviteNavigationExit(onPop: onLeave))
        .sheet(item: $share.presentation, onDismiss: {
            if share.didDismiss() { onDone() }
        }) { presentation in
            // The sheet builder can capture the previous view state. The item
            // passed by SwiftUI identifies the sheet that actually opened.
            let attempt = presentation.id
            GroupInvitationShareSheet(
                item: presentation.invitation.shareText,
                message: GroupWindowPresentation.inviteMessage(windowName: name),
                onFinish: { share.finish(attempt) },
                onCompleted: { if share.didComplete(attempt) { onDone() } }
            )
            .presentationDetents([.medium, .large])
            .ignoresSafeArea()
        }
    }

    /// The まど's seats (its cap): people in it, then empty seats that
    /// invite, as 「招待する」 does.
    private var seats: some View {
        let people = seated
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 14) {
            ForEach(0..<GroupWindowPresentation.memberLimit, id: \.self) { index in
                if index < people.count {
                    VStack(spacing: 6) {
                        GroupMemberAvatar(name: people[index].displayName, size: 64)
                        Text(people[index].displayName)
                            .font(.footnote)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(people[index].displayName)
                    .accessibilityIdentifier("group-window-seat-\(index)")
                } else {
                    Button(action: sendInvitation) {
                        VStack(spacing: 6) {
                            Circle()
                                .strokeBorder(Color.accentColor.opacity(0.5),
                                              style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                .frame(width: 64, height: 64)
                                .overlay { Image(systemName: "plus").font(.title2).foregroundStyle(Color.accentColor) }
                            Text(" ").font(.footnote)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(preparing || model.isWorking || !canSend)
                    .accessibilityLabel("招待する")
                    .accessibilityIdentifier("group-window-seat-\(index)")
                }
            }
        }
    }

    /// The link made with the まど goes at once. When making it failed, or
    /// an older link is remembered, the members screen's own steps run first
    /// (revoke the old one, make a new one), then the sheet opens (11/7, W3).
    private func sendInvitation() {
        if let invitation = model.activeInvitation { share.present(invitation); return }
        preparing = true
        Task {
            defer { preparing = false }
            guard let made = await model.invitationToShare() else { return }
            share.present(made)
        }
    }
}

// MARK: - People blocked on this iPhone (設定「ブロックした人」)

struct GroupHiddenMembersView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var windows: [GroupWindowLocalPhotoStore.KnownWindow] = []
    @State private var loaded = false
    /// The row whose button was pressed, so only that one says it is working (11/6).
    @State private var running: String?
    @ObservedObject private var safety = GroupSafety.shared

    private struct Row: Identifiable {
        let window: GroupWindowLocalPhotoStore.KnownWindow
        let member: GroupWindowLocalPhotoStore.HiddenMember
        var id: String { window.id + "|" + member.id }
    }

    private var hidden: [Row] {
        windows.flatMap { window in (window.hiddenMembers ?? []).map { Row(window: window, member: $0) } }
    }

    var body: some View {
        List {
            ForEach(hidden) { item in
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout())
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(GroupDisplayName.withSan(item.member.name))")
                        Group {
                            if typeSize.isAccessibilitySize {
                                Text(verbatim: item.window.name)
                                if item.member.blocked == true { Text("ブロック中") }
                            } else {
                                Text(item.member.blocked == true ? item.window.name + NSLocalizedString("・ブロック中", comment: "") : item.window.name)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button {
                        running = item.id
                        // Cleared here, not on safety.isWorking: 「表示する」 never sets it.
                        Task { await restore(item); running = nil }
                    } label: {
                        WorkingLabel(title: item.member.blocked == true ? NSLocalizedString("ブロックを解除", comment: "") : NSLocalizedString("表示する", comment: ""),
                                     workingTitle: item.member.blocked == true ? NSLocalizedString("解除しています…", comment: "") : NSLocalizedString("表示しています…", comment: ""),
                                     working: running == item.id)
                    }
                    .buttonStyle(.bordered)
                    .disabled(safety.isWorking || running != nil)
                }
                .frame(minHeight: 44)
            }
        }
        .overlay {
            if loaded && hidden.isEmpty {
                ContentUnavailableView("ブロックした人はいません", systemImage: "hand.raised")
            }
        }
        .alert("まど", isPresented: Binding(get: { safety.failure != nil }, set: { if !$0 { safety.failure = nil } })) {
            Button("閉じる", role: .cancel) {}
        } message: { Text(safety.failureMessage) }
        // 11/8: 「表示しない」 is ブロック now. People hidden before 11/8 are
        // still listed here, still hidden, and shown again only from here.
        .navigationTitle("ブロックした人")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            windows = await GroupWindowLocalPhotoStore.shared.knownWindows()
            loaded = true
        }
    }

    /// 11/24 (B3): whether 設定 shows 「ブロックした人」 at all.
    static func hasHiddenMembers(_ windows: [GroupWindowLocalPhotoStore.KnownWindow]) -> Bool {
        windows.contains { !($0.hiddenMembers ?? []).isEmpty }
    }

    private func restore(_ item: Row) async {
        _ = await Self.restore(item.member, windowID: item.window.id)
        windows = await GroupWindowLocalPhotoStore.shared.knownWindows()
    }

    /// Shows this person's photos again; a block is lifted on the relay
    /// first. False when the block could not be lifted (its message is on
    /// GroupSafety). Shared by 設定 and the members screen (11/7, W10).
    @MainActor
    static func restore(_ member: GroupWindowLocalPhotoStore.HiddenMember, windowID: String) async -> Bool {
        let safety = GroupSafety.shared
        if member.blocked == true {
            // 11/21e: said in block words; an unblock with nothing left to
            // lift on the relay shows the person again (GroupSafety.setBlock).
            guard await safety.setBlock(windowID: windowID, participantID: member.id, active: false) else { return false }
        }
        await GroupWindowLocalPhotoStore.shared.unhide(memberID: member.id, windowID: windowID)
        await GroupWidgetCache.refreshKept(windowID: windowID)
        return true
    }
}

/// 設定「まどと家族の手帳のデータを消す」(A1): one state, one sentence, one button.
/// Named for its weight (11/7): it ends every window and the family notebook,
/// so it is not taken for leaving only the notebook (that is in the notebook).
/// 11/14 (App Review 5.1.1(v)): named for deleting, as its sentence says.
struct GroupIdentityDeletionView: View {
    let client: ProductionGroupWindowClient
    @State private var record: GroupIdentityDeletion?
    @State private var loaded = false
    @State private var working = false
    @State private var failure: String?
    @State private var confirms = false
    /// 11/20: the saved record could not be read, so whether a deletion is
    /// under way is not known: no 「消す」, the read again with 「確かめる」.
    @State private var readFailed = false

    var body: some View {
        List {
            Section {
                if readFailed {
                    Button { Task { await load() } } label: {
                        WorkingLabel(title: NSLocalizedString("確かめる", comment: ""), workingTitle: NSLocalizedString("確かめています…", comment: ""), working: working)
                    }
                        .frame(minHeight: 44)
                        .disabled(working)
                } else if let record, record.completedAt != nil {
                    Label("消しました", systemImage: "checkmark.circle")
                    Text("このiPhoneに届いた写真は「前のまど」に残ります。").foregroundStyle(.secondary)
                } else if let record, record.acceptedAt != nil {
                    Label("消しています", systemImage: "hourglass")
                    Text("終わるまで少しかかることがあります。").foregroundStyle(.secondary)
                    Button { Task { await refresh() } } label: {
                        WorkingLabel(title: NSLocalizedString("確かめる", comment: ""), workingTitle: NSLocalizedString("確かめています…", comment: ""), working: working)
                    }
                        .frame(minHeight: 44)
                        .disabled(working)
                } else {
                    // 11/8 (28): one sentence and the button. Plus is not cancelled
                    // here; that is said once, on 「アカウントとデータを消す」 (29).
                    Text("まどと家族の手帳から抜けて、あなたが届けた写真・ひとこと・ハートを消します。")
                    Button(role: .destructive) { confirms = true } label: {
                        WorkingLabel(title: NSLocalizedString("まどと家族の手帳のデータを消す", comment: ""), workingTitle: NSLocalizedString("消しています…", comment: ""), working: working)
                    }
                        .frame(minHeight: 44)
                        .disabled(working || !loaded)
                        .accessibilityIdentifier("group-identity-delete")
                }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                        .announcesWhenShown(failure)
                }
            } footer: {
                if let url = AppPublicLinksConfiguration.current.privacyURL {
                    Link("残る記録について（プライバシーポリシー）", destination: url)
                }
            }
        }
        .confirmationDialog("まどと家族の手帳のデータを消しますか？", isPresented: $confirms, titleVisibility: .visible) {
            Button("消す", role: .destructive) { Task { await delete() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            // 11/7: say that this cannot be undone, as the auto-save deletion does.
            Text("元に戻せません。あなたが作ったまども終わりになります。メンバーのiPhoneに届いた写真は残ります。")
        }
        .navigationTitle("まどと家族の手帳のデータを消す")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        working = true
        do {
            record = try await client.identityDeletion()
            readFailed = false; failure = nil
        } catch is CancellationError {
            working = false
            return
        } catch {
            // 11/20: not "nothing under way": that is not known.
            readFailed = true
            failure = GroupWindowPresentation.message(for: error)
            working = false
            return
        }
        working = false
        loaded = true
        // 11/20: a clean-up the app closing stopped is finished first.
        if record?.acceptedAt != nil { await GroupIdentityDeletionLocalData.resumeIfNeeded() }
        if record?.acceptedAt != nil, record?.completedAt == nil { await refresh() }
    }

    private func delete() async {
        working = true
        defer { working = false }
        failure = nil
        let windowIDs = (try? await client.localWindowIDs()) ?? []
        do {
            // 11/21: the person the notebook uses after 機種変更 goes too.
            _ = try await FamilyNotebookServiceFactory.deleteRecoveredPerson(client)
            record = try await client.requestIdentityDeletion()
            // 11/20: accepted: the rest of the sharing state on this iPhone.
            await GroupIdentityDeletionLocalData.resumeIfNeeded()
            for windowID in windowIDs { try? GroupWidgetCache.remove(windowID: windowID) }
            // 12/31: the 猫みくじ slips kept on this iPhone go with it.
            OmikujiSlipRemoval.removeAll()
            // The まど tab under this sheet: no page of a left window, and a fresh list.
            GroupWindowListNavigation.shared.returnToList()
            NotificationCenter.default.post(name: .groupWindowListNeedsReload, object: nil)
        } catch {
            failure = GroupWindowPresentation.message(for: error)
        }
    }

    private func refresh() async {
        working = true
        defer { working = false }
        do {
            if let latest = try await client.identityDeletionStatus() { record = latest }
            failure = nil
        } catch {
            failure = GroupWindowPresentation.message(for: error)
        }
    }
}

#if DEBUG
// MARK: - Screen fixture (simulator screenshots only)

/// `--group-window-screens-fixture`: the まど tab's group windows, one
/// window's photos, the photo detail and the members screen, on in-memory
/// data with code-drawn cat pictures. No relay, key, or account is touched.
actor GroupWindowScreenFixture: GroupWindowMediaClient {
    static let shared = GroupWindowScreenFixture()
    private var staged: [UUID: (windowID: String, photo: GroupPendingDelivery)] = [:]

    func stagePhoto(normalizedJPEG: Data, caption: String?, windowID: String, participantID: String, operationID: UUID) async throws {
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if WindowListStudy.variant == "partial-seal", windowID == "seal-room-2", !failedSeal {
            failedSeal = true
            throw GroupClientError.offline
        }
#endif
        let room = try await window(id: windowID)
        guard room.myParticipantID == participantID, room.state == .active, room.deliveryStatus != .paused else {
            throw GroupClientError.notMember
        }
        staged[operationID] = (windowID, .init(operationID: operationID, jpeg: normalizedJPEG, caption: caption,
                                              stagedParticipantID: participantID))
    }

    func stagedDeliveries(windowID: String) async -> [GroupPendingDelivery] {
        staged.values.filter { $0.windowID == windowID }.map { $0.photo }
    }
    func discardPendingDelivery(operationID: UUID) async { staged[operationID] = nil }


    func sendStagedPhoto(_ preview: GroupShareDeliveryPreview, caption: String?,
                         reserved: @escaping @Sendable (String) -> Void) async throws -> GroupPhoto {
        guard let saved = staged[preview.operationID], saved.windowID == preview.windowID,
              saved.photo.stagedParticipantID == preview.participantID else { throw GroupClientError.unavailable }
        if let existing = sent.first(where: { $0.id == "fixture-sent-" + preview.operationID.uuidString.lowercased() }) { return existing }
        let result = try await sendPhoto(normalizedJPEG: preview.jpeg, caption: caption, windowID: preview.windowID, operationID: preview.operationID)
        staged[preview.operationID] = nil
        return result
    }

#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
    private var pausedRoom: String?
    private var failedCardSend: UUID?
    private var failedSeal = false

    func pauseWindow(_ id: String) {
        pausedRoom = id
    }

    func pauseAfterConfirmation(_ id: String, count: Int) -> Bool {
        guard pausedRoom == nil,
              WindowListStudy.variant == "pause-confirm" || (WindowListStudy.variant == "pause-multi" && count == 2)
        else { return false }
        pausedRoom = id
        return true
    }


    static let todayScene = CommandLine.arguments.first { $0.hasPrefix("--today-scene=") }
        .map { String($0.dropFirst("--today-scene=".count)) }
    private static let captureNow = Date()
    static let capturePhotos: [PhotoPresentation] = {
        guard !CommandLine.arguments.contains("--no-recent-cat") else { return [] }
        // The fourth photo predates the previous delivery and belongs in the same grid.
        let now = Date()
        return [25, 26, 27, 72].enumerated().map { index, hours in
            PhotoPresentation(localIdentifier: "app-store-screenshot-fixture-\(7 + index)",
                              creationDate: now.addingTimeInterval(-Double(hours) * 3600))
        }
    }()
#endif

    private let members: GroupWindowFixture = {
        var id = "fixture-window"
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if let scene = GroupWindowScreenFixture.todayScene { id = "fixture-today-" + scene }
#endif
        // The real first-invite screen compares expiry to the current time.
        if CommandLine.arguments.contains("--empty-window-fixture") {
            return GroupWindowFixture(scenario: .empty, now: .now, windowID: id)
        }
        return GroupWindowFixture(scenario: GroupWindowUIFixture.scenario, now: GroupWindowUIFixture.fixtureNow, windowID: id)
    }()
    private var hearts: [String: [GroupHeart]] = [:]
    private var sent: [GroupPhoto] = []
    private var seededSharePreview = false
    private var refusedCreation = false
    static let captionExamples: [String?] = [nil, "きょうものんびり", String(repeating: "猫", count: 100), "朝のまど\nお昼寝\nまたあした"]


    private func photoList(_ window: GroupWindow) -> [GroupPhoto] {
        let others = window.members.filter { $0.id != window.myParticipantID }
        let now = GroupWindowUIFixture.fixtureNow
        if CommandLine.arguments.contains("--share-preview-fixture")
            || CommandLine.arguments.contains("--empty-window-fixture") { return [] }
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if let scene = Self.todayScene {
            if scene == "waiting" { return [] }
            if let mother = others.first {
                let photo = GroupPhoto(id: "fixture-today-mother", windowID: window.id, senderParticipantID: mother.id,
                                       senderDisplayName: mother.displayName, createdAt: Self.captureNow,
                                       fixtureAssetName: "app-store-screenshot-fixture-1", hearts: [])
                return sent.filter { $0.windowID == window.id } + [photo]
            }
        }
#endif
        if OwnerStoreCaptureFixture.isRequested {
            return [GroupPhoto(id: "fixture-owner-store-photo", windowID: window.id,
                senderParticipantID: "fixture-owner",
                senderDisplayName: "ママ", createdAt: Date().addingTimeInterval(-3600),
                fixtureAssetName: "app-store-screenshot-fixture-18",
                hearts: [GroupHeart(participantID: window.myParticipantID,
                    displayName: "パパ", active: true, updatedAt: now)],
                caption: "ふたりでくっついて寝ていた")]
        }
        let fixed = (1...6).map { index -> GroupPhoto in
            let sender = index % 3 == 0 || others.isEmpty ? nil : others[(index - 1) % others.count]
            let id = "fixture-group-photo-\(index)"
            return GroupPhoto(id: id, windowID: window.id,
                              senderParticipantID: sender?.id ?? window.myParticipantID,
                              senderDisplayName: sender?.displayName ?? NSLocalizedString("自分", comment: ""),
                              createdAt: now.addingTimeInterval(Double(-index) * 86_400),
                              fixtureAssetName: "app-store-screenshot-fixture-\(index)",
                              hearts: hearts[id] ?? (Self.showsHearts
                                  ? fixtureHearts(index, window: window, others: others)
                                  : index == 1 ? [GroupHeart(participantID: others.first?.id ?? "",
                                  displayName: others.first?.displayName ?? "", active: true, updatedAt: now)] : []),
                              caption: CommandLine.arguments.contains("--group-window-caption-fixture")
                                ? Self.captionExamples[(index - 1) % Self.captionExamples.count] : nil)
        }
        return sent.filter { $0.windowID == window.id } + fixed
    }

    /// `--group-window-hearts-fixture` (11/24): each kind of ♡ once. Photo
    /// 1 (someone else's): hearts from others only; 2: this person's heart;
    /// 3 (own): two people; 4: none; 5: this person and another; 6 (own): one.
    static var showsHearts: Bool { CommandLine.arguments.contains("--group-window-hearts-fixture") }

    private func fixtureHearts(_ index: Int, window: GroupWindow, others: [GroupMember]) -> [GroupHeart] {
        let now = GroupWindowUIFixture.fixtureNow
        let me = window.members.first { $0.id == window.myParticipantID }
        let first = others.first
        let second = others.dropFirst().first
        let people: [GroupMember?]
        switch index {
        case 1: people = [second]
        case 2: people = [me]
        case 3: people = [first, second]
        case 5: people = [second, me]
        case 6: people = [first]
        default: people = []
        }
        return people.compactMap { $0 }.enumerated().map { order, member in
            GroupHeart(participantID: member.id, displayName: member.displayName, active: true,
                       updatedAt: now.addingTimeInterval(Double(order) * 60))
        }
    }

    /// `--group-window-admitted-fixture` (11/24): someone this iPhone let
    /// in by itself, for the members screen's 「〇〇さんが参加しました」.
    func reconcileAdmissions() async throws -> [GroupAdmissionResult] {
        guard CommandLine.arguments.contains("--group-window-admitted-fixture") else { return [] }
        let window = try await members.window(id: "fixture-window")
        guard let newest = window.members.last(where: { $0.id != window.myParticipantID }) else { return [] }
        return [GroupAdmissionResult(id: "fixture-admitted-" + newest.id, windowID: window.id,
                                     displayName: newest.displayName, joinedLocally: false)]
    }

    func windows() async throws -> [GroupWindow] {
        var rooms = try await members.windows()
#if targetEnvironment(simulator)
        if CommandLine.arguments.contains("--share-preview-fixture"), let room = rooms.first,
           let store = GroupSharePreviewStore.current {
            if !seededSharePreview {
                let jpeg = await MainActor.run {
                    UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).image { context in
                        UIColor.magenta.setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
                    }.jpegData(compressionQuality: 1)
                }
                if let jpeg {
                    try store.begin(.init(operationID: UUID(), windowID: room.id, participantID: room.myParticipantID,
                                          jpeg: jpeg, createdAt: .now))
                    seededSharePreview = true
                }
            }
            rooms += try await GroupWindowFixture(windowID: "fixture-friends").windows()
        }
#endif
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--mado-delivery-capture") {
            if WindowListStudy.variant != nil {
                for offset in 1..<WindowListStudy.count {
                    let prefix = WindowListStudy.variant == "partial-seal" ? "seal-room-" : "study-room-"
                    var extra = try await GroupWindowFixture(windowID: prefix + String(offset + 1)).windows()
                    extra[0].name = WindowListStudy.names[offset]
                    rooms.append(extra[0])
                }
            }
            if CommandLine.arguments.contains("--two-windows") {
                rooms += try await GroupWindowFixture(windowID: "fixture-friends").windows()
            }
            for index in rooms.indices {
                rooms[index].deliveryStatus = .active
                if let scene = Self.todayScene {
                    let names = scene == "many" ? ["お父さん", "姉", "兄", "みどり", "ゆき", "さくら"] : ["お父さん"]
                    rooms[index].members += names.enumerated().map { offset, name in
                        GroupMember(id: "fixture-extra-\(offset)", personID: "extra-person-\(offset)",
                                    displayName: name, role: .member, state: .active, devices: [])
                    }
                    if scene == "paused" { rooms[index].deliveryStatus = .paused }
                }
            }
            if WindowListStudy.variant == "mixed", rooms.count == 3 {
                rooms[0].name = "春夏秋冬ずっと一緒に暮らす猫たちの家の窓"
                rooms[1].deliveryStatus = .paused
            }
            if let pausedRoom, let index = rooms.firstIndex(where: { $0.id == pausedRoom }) {
                rooms[index].deliveryStatus = .paused
            }
            try GroupDeliverySuggestions.seedCapture(rooms)
        }
#endif
        return rooms
    }
    func window(id: String) async throws -> GroupWindow {
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--mado-delivery-capture") {
            guard let room = try await windows().first(where: { $0.id == id }) else { throw GroupClientError.notMember }
            return room
        }
#endif
        if CommandLine.arguments.contains("--delay-paused-window-reply") {
            try await Task.sleep(for: .seconds(20))
        }
        return GroupWindowUIFixture.applyDelivery(try await members.window(id: id))
    }
    func createWindow(name: String, operationID: UUID) async throws -> GroupWindow {
        try await members.createWindow(name: name, operationID: operationID)
    }
    func createWindow(name: String, ownerDisplayName: String, operationID: UUID) async throws -> GroupWindow {
        // 12/26: this fixture's relay needs Plus for a window, once, so the
        // offer after a relay's refusal stays under test (a real relay may
        // allow a person's first window without Plus).
        if CommandLine.arguments.contains("--empty-window-fixture"),
           !CommandLine.arguments.contains("--window-entry-member"), !refusedCreation {
            refusedCreation = true
            throw GroupSubscriptionError.ownerPlusRequired
        }
        return try await members.createWindow(name: name, ownerDisplayName: ownerDisplayName, operationID: operationID)
    }
    func reusableInvitation(windowID: String) async throws -> GroupInvitation? {
        try await members.reusableInvitation(windowID: windowID)
    }
    func createInvitation(windowID: String, operation: GroupOperation) async throws -> GroupInvitation {
        try await members.createInvitation(windowID: windowID, operation: operation)
    }
    func revokeInvitation(id: String, windowID: String, operation: GroupOperation) async throws {
        try await members.revokeInvitation(id: id, windowID: windowID, operation: operation)
    }
    func apply(invitationID: String, displayName: String, operationID: UUID) async throws -> GroupJoinRequest {
        try await members.apply(invitationID: invitationID, displayName: displayName, operationID: operationID)
    }
    func joinStatus(requestID: String) async throws -> GroupJoinRequest { try await members.joinStatus(requestID: requestID) }
    func pendingRequests(windowID: String) async throws -> [GroupJoinRequest] {
        try await members.pendingRequests(windowID: windowID)
    }
    func approve(requestID: String, windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        try await members.approve(requestID: requestID, windowID: windowID, operation: operation)
    }
    func reject(requestID: String, windowID: String, operation: GroupOperation) async throws {
        try await members.reject(requestID: requestID, windowID: windowID, operation: operation)
    }
    func cancel(requestID: String, operationID: UUID) async throws {
        try await members.cancel(requestID: requestID, operationID: operationID)
    }
    func addDevice(participantID: String, windowID: String, displayName: String,
                   operation: GroupOperation) async throws -> GroupWindow {
        try await members.addDevice(participantID: participantID, windowID: windowID,
                                    displayName: displayName, operation: operation)
    }
    func removeMember(participantID: String, windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        try await members.removeMember(participantID: participantID, windowID: windowID, operation: operation)
    }
    func leave(windowID: String, operation: GroupOperation) async throws {
        try await members.leave(windowID: windowID, operation: operation)
    }
    func rotate(windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        try await members.rotate(windowID: windowID, operation: operation)
    }
    func photos(windowID: String) async throws -> [GroupPhoto] {
        photoList(try await self.window(id: windowID))
    }
    func setHeart(photoID: String, windowID: String, active: Bool, operationID: UUID) async throws -> GroupPhoto {
        let window = try await self.window(id: windowID)
        guard var photo = photoList(window).first(where: { $0.id == photoID }) else { throw GroupClientError.invalidResponse }
        photo.hearts.removeAll { $0.participantID == window.myParticipantID }
        photo.hearts.append(GroupHeart(participantID: window.myParticipantID, displayName: "自分",
                                       active: active, updatedAt: GroupWindowUIFixture.fixtureNow))
        hearts[photoID] = photo.hearts
        return photo
    }

    func fetchPhoto(photoID: String, windowID: String) async throws -> GroupFetchedPhoto {
        let window = try await self.window(id: windowID)
        guard let photo = photoList(window).first(where: { $0.id == photoID }) else { throw GroupClientError.invalidResponse }
        let asset = photo.fixtureAssetName ?? "app-store-screenshot-fixture-1"
        let jpeg = await MainActor.run {
            AppStoreScreenshotFixture.image(for: asset)?.jpegData(compressionQuality: 0.8)
        }
        guard let jpeg else { throw GroupClientError.invalidResponse }
        return GroupFetchedPhoto(photo: photo, jpeg: jpeg, verified: nil)
    }

    func keep(_ fetched: GroupFetchedPhoto, outgoingOperationID: UUID?,
              persist: @escaping @Sendable (GroupPhoto, Data) async throws -> Void) async throws {
        try await persist(fetched.photo, fetched.jpeg)
    }

    func sendPhoto(normalizedJPEG: Data, windowID: String, operationID: UUID) async throws -> GroupPhoto {
        try await sendPhoto(normalizedJPEG: normalizedJPEG, caption: nil, windowID: windowID, operationID: operationID)
    }
    func sendPhoto(normalizedJPEG: Data, caption: String?, windowID: String, operationID: UUID) async throws -> GroupPhoto {
        precondition(!CommandLine.arguments.contains("--delay-paused-window-reply"), "Unexpected photo submission to the paused fixture")
        let caption = try GroupPhotoCaption.normalized(caption)
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
        if WindowListStudy.variant == "daily-limit" {
            try await Task.sleep(for: .seconds(5))
            throw GroupClientError.dailyLimit
        }
        if WindowListStudy.variant == "slow-send" || WindowListStudy.variant == "instant" { try await Task.sleep(for: .seconds(10)) }
        if WindowListStudy.variant == "partial", windowID == "study-room-2", failedCardSend == nil {
            failedCardSend = operationID
            throw GroupClientError.offline
        }
#endif
        let window = try await self.window(id: windowID)
        let photo = GroupPhoto(id: "fixture-sent-" + operationID.uuidString.lowercased(), windowID: windowID,
                               senderParticipantID: window.myParticipantID, senderDisplayName: NSLocalizedString("自分", comment: ""),
                               createdAt: Date(), fixtureAssetName: "app-store-screenshot-fixture-7", hearts: [], caption: caption)
        sent.insert(photo, at: 0)
        return photo
    }
}

/// The fixture's on-device check: always safe.
struct GroupWindowFixtureModeration: MomentModerating {
    func requireSafeImage(at url: URL) async throws {}
}
#endif

/// Reporting one photo: why, and what is sent. Only this photo, as an
/// encrypted copy, kept 7 days for the team to check. Sent is not received:
/// the sheet says so only once the team has it.
struct GroupReportSheet: View {
    let windowID: String
    let entry: GroupWindowLocalPhotoStore.Entry
    @ObservedObject private var safety = GroupSafety.shared
    @Environment(\.dismiss) private var dismiss
    @State private var reason: GroupReportReason?
    @State private var record: GroupReportRecord?

    var body: some View {
        NavigationStack {
            Form {
                if let record, record.progress == .received {
                    Section {
                        Label("通報しました", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                    } footer: {
                        // Neutral: a window left later has it under 「…」, not 「メンバー」 (11/7).
                        Text("この写真は、このiPhoneではもう表示されません。運営が確かめて、結果をまどの画面の「通報への返答」でお知らせします。")
                    }
                    if let number = record.receiptNumber {
                        Section {
                            GroupReportReceiptRow(number: number)
                        } footer: {
                            Text("問い合わせるときは、この番号を添えてください。")
                        }
                    }
                } else {
                    Section {
                        ForEach(GroupReportReason.allCases, id: \.self) { candidate in
                            Button {
                                reason = candidate
                            } label: {
                                HStack {
                                    Text(candidate.title).foregroundStyle(.primary)
                                    Spacer()
                                    if reason == candidate { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                }
                            }
                            .disabled(record != nil || safety.isWorking)
                        }
                    } header: {
                        Text("理由")
                    } footer: {
                        Text("運営に送るのはこの写真1枚だけで、ひとことは送りません。送ると、この写真はこのiPhoneでは見えなくなります。")
                    }
                    if let record, record.progress == .retryable {
                        Section {
                            // 11/21e: no connection is said as such; the report waits.
                            Text(safety.service.availabilityProblem == .offline
                                 ? GroupSafetyError.offline.message : GroupSafetyError.unknownOutcome.message)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("この写真を通報")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(record?.progress == .received ? NSLocalizedString("閉じる", comment: "") : NSLocalizedString("キャンセル", comment: "")) { dismiss() }
                        .disabled(safety.isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    // While the report is being sent, the button's place says so (11/6).
                    if safety.isWorking {
                        ProgressView()
                            .accessibilityLabel("送っています")
                    } else if record?.progress != .received {
                        Button(record?.progress == .retryable ? NSLocalizedString("もう一度送る", comment: "") : NSLocalizedString("送る", comment: "")) { Task { await send() } }
                            .disabled(reason == nil || safety.isWorking)
                            .accessibilityIdentifier("group-report-send")
                    }
                }
            }
            .alert("通報", isPresented: Binding(get: { safety.failure != nil }, set: { if !$0 { safety.failure = nil } })) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(safety.failureMessage) }
        }
        .interactiveDismissDisabled(safety.isWorking)
        .task {
            // 11/21e: a report of this photo that did not reach the team is
            // resumed here (its reason fixed), not started again.
            guard record == nil, let waiting = safety.unsentReport(entry.id, in: windowID) else { return }
            record = waiting
            if waiting.isKeptCopy != true { reason = waiting.reason }
        }
    }

    /// The first tap fixes the photo, reason and consent; a retry sends the
    /// same draft again instead of making a second report.
    private func send() async {
        let service = safety.service
        // 11/20: a draft the relay will never take (its reservation ran out,
        // or it was refused) is made again below; any other goes on, with
        // this tap as the person's consent.
        if let draft = record, ![.expired, .unavailable, .authenticationRequired].contains(draft.progress) {
            record = await safety.run(windowID: windowID) {
                try await service.resumeReport(draftID: draft.id, consent: GroupReportConsent(acceptedAt: Date()))
            } ?? draft
            return
        }
        guard let reason else { return }
        let entry = entry
        record = await safety.run(windowID: windowID) {
            let draftID = try await service.prepareReport(windowID: windowID, photoID: entry.id,
                                                          senderName: entry.senderDisplayName, reason: reason,
                                                          consent: GroupReportConsent(acceptedAt: Date()))
            do {
                return try await service.submitReport(draftID: draftID)
            } catch let error as GroupSafetyError where error == .offline || error == .unknownOutcome {
                return try await service.refreshReport(draftID: draftID)
            }
        }
        // 11/20: covered here from now on, its 「お気に入りに追加」 copy included.
        if safety.hasReported(entry.id, in: windowID) { GroupWindowScreenModel.withdrawSavedCopies([entry]) }
    }
}

/// This person's reports in this window and the team's answers. Kept after
/// leaving the window; an answer never deletes a photo here.
struct GroupReportsView: View {
    let windowID: String
    @ObservedObject private var safety = GroupSafety.shared
    /// The report whose 「もう一度送る」 was pressed (11/6).
    @State private var running: String?

    private var records: [GroupReportRecord] { safety.records[windowID] ?? [] }

    var body: some View {
        List {
            if records.isEmpty {
                ContentUnavailableView("通報はありません", systemImage: "exclamationmark.bubble")
            }
            ForEach(records) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        // A kept copy (11/20) does not know the reason: the date and number only.
                        if record.isKeptCopy != true {
                            Text(record.reason.title).font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        Text(record.sentAt.formatted(.dateTime.month().day())).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(Self.text(record)).font(.footnote).foregroundStyle(.secondary)
                    if let number = record.receiptNumber, record.progress == .received {
                        Text(String(format: NSLocalizedString("通報番号 %@", comment: ""), "\(number)"))
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    // 11/21e: a report stopped by the relay can be sent again too.
                    if [.retryable, .authenticationRequired, .unavailable].contains(record.progress) {
                        Button {
                            running = record.id
                            Task {
                                await safety.run(windowID: windowID) {
                                    try await safety.service.resumeReport(draftID: record.id, consent: GroupReportConsent(acceptedAt: Date()))
                                }
                            }
                        } label: {
                            WorkingLabel(title: NSLocalizedString("もう一度送る", comment: ""), workingTitle: NSLocalizedString("送っています…", comment: ""), working: running == record.id)
                        }
                        .font(.footnote)
                        .disabled(safety.isWorking)
                    }
                }
                .padding(.vertical, 2)
            }
#if DEBUG || INTERNAL_PRESENTATION
            if let prototype = safety.service as? GroupReportingPrototype, !records.isEmpty {
                Section {
                    DisclosureGroup("テスト用") {
                        Button("返答が届いたときを試す") {
                            prototype.tryReply(windowID: windowID)
                            Task { await safety.load(windowID: windowID) }
                        }
                    }
                }
            }
#endif
        }
        .navigationTitle("通報への返答")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: safety.isWorking) { _, working in if !working { running = nil } }
        .task { await safety.refresh(windowID: windowID) }
        .refreshable { await SharingPersonAction.run { await safety.refresh(windowID: windowID) } }
    }

    /// What the answer means, in the app's own words. Never the server's.
    static func text(_ record: GroupReportRecord) -> String {
        // A received report keeps its answer after the photo's 7 days end.
        if record.reply != .none, record.progress == .received || record.progress == .expired {
            return replyText(record.reply)
        }
        switch record.progress {
        case .preparing, .sending: return NSLocalizedString("送っています。", comment: "")
        // 11/21s: not sent yet (offline, the app closed): said as such, with 「もう一度送る」.
        case .retryable: return NSLocalizedString("未送信です。", comment: "")
        case .expired: return NSLocalizedString("時間がたったため、送れませんでした。", comment: "")
        case .alreadyReported: return NSLocalizedString("この写真はもう通報しています。", comment: "")
        case .authenticationRequired, .unavailable: return NSLocalizedString("送れませんでした。", comment: "")
        case .received: break
        }
        return replyText(record.reply)
    }

    /// The same words whether a person or the 7-day rule stopped the photo.
    private static func replyText(_ reply: GroupReportReply) -> String {
        switch reply {
        case .none: return NSLocalizedString("通報しました。運営からの返答はまだありません。", comment: "")
        case .noAction: return NSLocalizedString("運営が確かめました。今回は、この写真はほかのメンバーには見えたままです。", comment: "")
        case .restricted: return NSLocalizedString("この写真を、このまどで見られないようにしました。", comment: "")
        case .released: return NSLocalizedString("止めていた写真を、また見られるようにしました。", comment: "")
        case .unknown: return NSLocalizedString("運営から返答があります。アプリを最新にすると読めます。", comment: "")
        }
    }
}

/// The number to quote when asking about a report. It opens nothing by itself.
private struct GroupReportReceiptRow: View {
    let number: String

    var body: some View {
        LabeledContent("通報番号") {
            Text(number).font(.body.monospaced()).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("group-report-receipt-number")
    }
}

/// 「いまは通報を受け付けられません」. The internal build's own sentence is
/// compiled only into internal and DEBUG builds (11/8, 38).
enum GroupReportUnavailableText {
    static var message: String {
#if DEBUG || INTERNAL_PRESENTATION
        if SharingAPIConfiguration.current.isOwnerInternalReportsDisabled {
            return "この内部版では通報の受付を停止しています。"
        }
#endif
        return NSLocalizedString("通信を確かめて、もう一度お試しください。急ぐときは、設定の「お問い合わせ」からご連絡ください。", comment: "")
    }
}

/// The photo's report sheet and block question, kept apart from the photo
/// screen so its long chain of modifiers stays quick to compile.
private struct GroupPhotoSafetyDialogs: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let windowID: String
    let current: GroupWindowLocalPhotoStore.Entry?
    @Binding var reportTarget: GroupWindowLocalPhotoStore.Entry?
    @Binding var showsBlockConfirmation: Bool
    let afterBlock: (GroupWindowLocalPhotoStore.Entry) async -> Void
    @ObservedObject private var safety = GroupSafety.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $reportTarget) { entry in
                GroupReportSheet(windowID: windowID, entry: entry)
            }
            // Blocking stops photos both ways in this window. What already
            // arrived stays; the other person is not told.
            .confirmationDialog(blockQuestion, isPresented: blockPresentation(expanded: false), titleVisibility: .visible) {
                Button("ブロックする", role: .destructive) { block() }
                Button("キャンセル", role: .cancel) {}
            } message: {
                blockExplanation
            }
            .sheet(isPresented: blockPresentation(expanded: true)) {
                // Keep the explanation and action in reading order, without a narrow popover.
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            Text(blockQuestion).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            blockExplanation
                            Button("ブロックする", role: .destructive) {
                                showsBlockConfirmation = false
                                block()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("キャンセル") { showsBlockConfirmation = false }
                        }
                    }
                }
            }
            .alert("まど", isPresented: failureShown) {
                if let pending = safety.pendingBlocks[windowID]?.first {
                    Button("もう一度試す") {
                        Task {
                            await safety.setBlock(windowID: windowID, participantID: pending.participantID,
                                                  active: pending.active, operationID: pending.id)
                        }
                    }
                }
                Button("閉じる", role: .cancel) {}
            } message: { Text(safety.failureMessage) }
    }

    private var blockExplanation: Text {
        Text("このまどで、お互いの写真が届かなくなります。相手には知らせません。")
    }

    private func blockPresentation(expanded: Bool) -> Binding<Bool> {
        Binding(get: { showsBlockConfirmation && typeSize.isAccessibilitySize == expanded },
                set: { showsBlockConfirmation = $0 })
    }

    private var blockQuestion: String {
        guard let current else { return "" }
        return String(format: NSLocalizedString("%@をブロックしますか？", comment: ""), GroupDisplayName.withSan(current.senderDisplayName))
    }

    private var failureShown: Binding<Bool> {
        Binding(get: { safety.failure != nil }, set: { if !$0 { safety.failure = nil } })
    }

    private func block() {
        guard let current else { return }
        let windowID = windowID
        Task {
            // The block takes effect on this iPhone first; the server is told
            // next. A failed call shows its own message and the local block stays.
            await afterBlock(current)
            await safety.setBlock(windowID: windowID, participantID: current.senderParticipantID, active: true)
        }
    }
}

/// 11/26: the まど list's 「診断」 line (an ID's start and an internal code)
/// only in test builds; the long press does nothing in the App Store build.
enum InternalDiagnosis {
#if DEBUG || INTERNAL_PRESENTATION
    static let isOn = true
#else
    static let isOn = false
#endif
}
