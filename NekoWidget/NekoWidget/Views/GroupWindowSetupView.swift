import SwiftUI

// Group window screens (members, invitation, applying) built on the
// `GroupWindowClient` boundary from GroupWindowContract.swift. They hold no
// room key, credential, or network client; the production adapter supplies
// those behind the protocol. Until it exists, the DEBUG fixture drives them.

// MARK: - Presentation

/// User-facing words for the group window screens. Limits are explained as
/// people, iPhones, and windows. None of them is a reason to buy Plus.
enum GroupWindowPresentation {
    static let memberLimit = 6
    static let deviceLimitPerPerson = 3
    static let totalWindowLimit = 10
    /// The server's five-room limit (SharingService migration 0063).
    static let ownedWindowLimit = 5

    static func message(for error: Error) -> String {
        if let error = error as? GroupWindowManagementError {
            switch error {
            case .invalidName:
                return NSLocalizedString("名前を1行で入れてください。長いときは短くしてください。", comment: "")
            case .unavailable:
                return NSLocalizedString("このまどでは、まだこの機能を使えません。", comment: "")
            case .staleNameRevision:
                return NSLocalizedString("名前がすでに変わっていました。いまの名前を確かめて、もう一度お試しください。", comment: "")
            case .closed:
                return NSLocalizedString("このまどは終わりました。", comment: "")
            case .stateRefreshRequired:
                return NSLocalizedString("完了しました。画面に出るまで、少しお待ちください。", comment: "")
            case .reconciliationRequired:
                return NSLocalizedString("前の変更がうまくいったか分かりませんでした。画面を下に引いて、いまの内容を確かめてください。", comment: "")
            }
        }
        if let error = error as? GroupSubscriptionError {
            switch error {
            case .ownerPlusRequired:
                return NSLocalizedString("まどを作るには、Plusが必要です。", comment: "")
            case .windowPaused:
                return NSLocalizedString("このまどは止まっています。作った人がPlusを続けると、また写真を届けられます。", comment: "")
            case .firstPhotoNeedsMember:
                return NSLocalizedString("だれかが入ると、最初の1枚を届けられます。", comment: "")
            }
        }
        if let error = error as? GroupInvitationError {
            switch error {
            case .alreadyMember: return NSLocalizedString("もうこのまどに入っています。「まど」タブから開けます。", comment: "")
            case .windowClosed: return NSLocalizedString("このまどは終わりました。", comment: "")
            }
        }
        guard let error = error as? GroupClientError else {
            return NSLocalizedString("まどを読み込めませんでした。少し待ってから、もう一度お試しください。", comment: "")
        }
        switch error {
        case .offline:
            return NSLocalizedString("接続できません。電波のあるところで、もう一度お試しください。", comment: "")
        case .unavailable:
            return NSLocalizedString("いまはまどを使えません。少し待ってから、もう一度お試しください。", comment: "")
        case .invitationPaused:
            return invitationPausedMessage
        case .authenticationRequired:
            // 11/20: the relay refuses a request signed more than 5 minutes
            // off its clock; reopening cannot help then.
            if GroupClockSkew.isLikely { return GroupClockSkew.message }
            return NSLocalizedString("まどを開き直してから、もう一度お試しください。", comment: "")
        case .notMember:
            return NSLocalizedString("このまどのメンバーではありません。", comment: "")
        case .ownerRequired:
            return NSLocalizedString("この操作は、まどを作った人だけができます。", comment: "")
        case .staleRevision:
            return NSLocalizedString("まどの内容が変わっていました。いまの内容を確かめて、もう一度お試しください。", comment: "")
        case .staleEpoch, .rotationPending:
            return NSLocalizedString("まどを作った人がアプリを開くと、続けられます。少し待ってから、もう一度お試しください。", comment: "")
        case .memberLimit:
            return String(format: NSLocalizedString("このまどは、もう%@人でいっぱいです。", comment: ""), "\(memberLimit)")
        case .deviceLimit:
            return String(format: NSLocalizedString("1人が使えるiPhoneは%@台までです。", comment: ""), "\(deviceLimitPerPerson)")
        case .totalWindowLimit:
            return String(format: NSLocalizedString("まどは全部で%@個までです。使っていないまどから抜けると、新しく作ったり参加したりできます。", comment: ""), "\(totalWindowLimit)")
        case .ownedWindowLimit:
            return String(format: NSLocalizedString("自分で作れるまどは%@つまでです。", comment: ""), "\(ownedWindowLimit)")
        case .invitationExpired:
            return NSLocalizedString("招待リンクの期限が切れました。新しいリンクを送ってもらってください。", comment: "")
        case .invitationRevoked:
            return NSLocalizedString("この招待リンクは取り消されています。新しいリンクを送ってもらってください。", comment: "")
        case .requestNotPending:
            return NSLocalizedString("この人は、もう参加したか、参加をやめています。", comment: "")
        case .cannotRemoveOwner:
            return NSLocalizedString("まどを作った人は外せません。", comment: "")
        case .ownerCannotLeave:
            return NSLocalizedString("まどを作った人は抜けられません。", comment: "")
        case .invalidResponse:
            return NSLocalizedString("まどを読み込めませんでした。もう一度お試しください。", comment: "")
        case .idempotencyConflict:
            return NSLocalizedString("うまくいきませんでした。画面を開き直して、もう一度お試しください。", comment: "")
        case .dailyLimit:
            return dailyPhotoLimitMessage
        case .reservationExpired:
            return NSLocalizedString("うまく届けられませんでした。少し待ってから「もう一度届ける」を押してください。", comment: "")
        case .deliveryExpired:
            return NSLocalizedString("まどを読み込めませんでした。もう一度お試しください。", comment: "")
        }
    }

    /// 11/14: the server's daily limits, said instead of a failure.
    private static func dailyMessage(_ key: String) -> String {
        GroupQuotaClock.notice(key)
    }
    static var dailyPhotoLimitMessage: String { dailyMessage("写真の送信上限に達しました。") }
    static var dailyHeartLimitMessage: String { dailyMessage("ハートの送信上限に達しました。") }
    /// 11/22 (1122n): these are notices, not errors: shown calmly, with no 「もう一度」.
    static func isDailyLimitNotice(_ message: String) -> Bool {
        message == dailyPhotoLimitMessage || message == dailyHeartLimitMessage
    }

    /// The team paused new invitations and new people joining. Windows in use
    /// carry on; nobody is told why, and nothing is lost.
    static let invitationPausedMessage = NSLocalizedString("いまは、新しく招待したり参加したりできません。", comment: "")

    /// 11/14 (family journey A2): after joining or making a window, the way
    /// to the widget guide for it. The same words on both screens.
    static let placeOnHomeScreenAction = NSLocalizedString("ホーム画面に置く", comment: "")
    /// 11/14 (family journey A4): the server's invitation lifetime, 24 hours
    /// (SharingService group-windows.ts createGroupInvitation, and the family
    /// notebook's invitations in migration 0055).
    static let invitationLifetimeCaption = NSLocalizedString("24時間使えます。", comment: "")

    /// The window keeps everything; only new photos stop. Never says
    /// "deleted", never blames the members.
    static let pausedDetail = NSLocalizedString("これまでの写真はそのままで、新しい写真だけ届きません。", comment: "")

    static func pausedOwnerName(_ window: GroupWindow) -> String {
        window.members.first { $0.id == window.ownerParticipantID }?.displayName
            ?? window.members.first { $0.role == .owner }?.displayName
            ?? NSLocalizedString("作った人", comment: "")
    }

    /// 「作ったお母さん」, or 「まどを作った人」 when the name is not known.
    static func pausedOwnerPhrase(_ window: GroupWindow) -> String {
        let name = window.members.first { $0.id == window.ownerParticipantID }?.displayName
            ?? window.members.first { $0.role == .owner }?.displayName
        return name.map { String(format: NSLocalizedString("作った%@", comment: ""), GroupDisplayName.withSan($0)) } ?? NSLocalizedString("まどを作った人", comment: "")
    }

    /// 12/26: a first window before its owner's first photo is not stopped:
    /// it invites and shows as an open window does.
    static func isPaused(_ window: GroupWindow) -> Bool {
        window.isDeliveryStopped
    }

    /// 12/26: a first window before its owner's first photo, in one sentence:
    /// what can be delivered now.
    static func firstPhotoNote(_ window: GroupWindow) -> String {
        if !window.canManage {
            return String(format: NSLocalizedString("いま届けられるのは、%@の最初の1枚だけです。", comment: ""), pausedOwnerPhrase(window))
        }
        return window.memberCount > 1 ? NSLocalizedString("最初の1枚まで、申し込みなしで届けられます。", comment: "")
            : GroupWindowPresentation.message(for: GroupSubscriptionError.firstPhotoNeedsMember)
    }

    static func isMyWindow(_ window: GroupWindow) -> Bool {
        window.myRole == .owner
            || (window.ownerParticipantID != nil && window.ownerParticipantID == window.myParticipantID)
    }

    /// Never guess which cat to name in text handed to another app.
    static func inviteMessage(windowName: String, catName: String?) -> String {
        let window = windowName.isEmpty ? NekoOutput.invitation("まど", comment: "") : String(format: NekoOutput.invitation("「%@」", comment: ""), windowName)
        guard let catName else {
            return String(format: NekoOutput.invitation("%@に席をとったよ。うちの子の写真を届け合おう。無料で入れるよ", comment: ""), window)
        }
        let cat = String(format: NekoOutput.invitation("うちの%@", comment: ""), catName)
        return String(format: NekoOutput.invitation("%@に席をとったよ。%@の写真を届け合おう。無料で入れるよ", comment: ""), "\(window)", "\(cat)")
    }

    @MainActor static func inviteMessage(windowName: String) -> String {
        inviteMessage(windowName: windowName, catName: ownCatName)
    }

    @MainActor static var ownCatName: String? {
        invitationName(in: CatCareStore.shared.state?.cats ?? [])
    }

    static func invitationName(in cats: [CatCareRecord]) -> String? {
        let live = cats.filter { $0.deletedAt == nil }
        guard live.count == 1,
              let name = live.first?.name?.value.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    /// 11/23 (猫友のまど): the seats still open, under the same cap.
    static func openSeats(_ window: GroupWindow) -> Int { max(0, memberLimit - window.memberCount) }
    static func openSeatsText(_ count: Int) -> String { String(format: NSLocalizedString("あと%@人、無料で入れます", comment: ""), "\(count)") }

    /// 11/23: a young まど shows one row at the top of its photos. Young is
    /// fewer than 3 people and fewer than 10 photos kept on this iPhone;
    /// after that the まど is in use, and inviting stays on 「メンバー」.
    static let youngMemberLimit = 3
    static let youngPhotoLimit = 10
    static func offersSeatsRow(_ window: GroupWindow, photoCount: Int) -> Bool {
        window.canManage && window.state == .active && !isPaused(window) && openSeats(window) > 0
            && window.memberCount < youngMemberLimit && photoCount < youngPhotoLimit
    }

    static func memberCountText(_ window: GroupWindow) -> String {
        String(format: NSLocalizedString("メンバー%@人（%@人まで）", comment: ""), "\(window.memberCount)", "\(memberLimit)")
    }

    /// 11/24: the members screen's heading, 「メンバー 2 / 6」 (the まど's
    /// own name is the screen before; its count is the faces below).
    static func memberSeatsText(_ window: GroupWindow) -> String {
        String(format: NSLocalizedString("メンバー %@ / %@", comment: ""), "\(window.memberCount)", "\(memberLimit)")
    }

    /// 11/24 (F6): the young まど's row says what a press does first:
    /// 「招待する」, then 「あと4人」.
    static func openSeatsShortText(_ count: Int) -> String { String(format: NSLocalizedString("あと%@人", comment: ""), "\(count)") }

    /// 11/24 (M3): one sentence, without 「違っていたら…」.
    static func admittedText(_ names: [String]) -> String {
        String(format: NSLocalizedString("%@が参加しました", comment: ""), names.map(GroupDisplayName.withSan).joined(separator: NSLocalizedString("、", comment: "")))
    }

    /// 「あなた · まどを作った人 · iPhone 2台」, or 「参加しました」.
    static func memberDetail(_ member: GroupMember, in window: GroupWindow) -> String {
        var parts: [String] = []
        if member.id == window.myParticipantID { parts.append(NSLocalizedString("あなた", comment: "")) }
        if member.role == .owner { parts.append(NSLocalizedString("まどを作った人", comment: "")) }
        if member.devices.count > 1 { parts.append(String(format: NSLocalizedString("iPhone %@台", comment: ""), "\(member.devices.count)")) }
        return parts.isEmpty ? NSLocalizedString("メンバー", comment: "") : parts.joined(separator: " · ")
    }

    static func initial(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "？" }
        return String(first)
    }
}

// MARK: - Members and invitation (owner and member)

@MainActor
final class GroupWindowMembersModel: ObservableObject {
    @Published private(set) var window: GroupWindow?
    @Published private(set) var invitation: GroupInvitation?
    @Published private(set) var admissionResults: [GroupAdmissionResult] = []
    @Published private(set) var pendingRequests: [GroupJoinRequest] = []
    @Published private(set) var isWorking = false
    @Published private(set) var loadFailureMessage: String?
    @Published private(set) var actionErrorMessage: String?
    @Published private(set) var actionCompletionMessage: String?

    let windowID: String
    private let client: any GroupWindowClient
    private let now: () -> Date
    private let transform: (GroupWindow) -> GroupWindow
    /// One operation per action, kept while a retry must resend the same
    /// operation ID and body (offline, stale revision). Dropped on success
    /// or on a final rejection.
    private var retainedOperations: [String: GroupOperation] = [:]

    init(
        client: any GroupWindowClient,
        windowID: String,
        now: @escaping () -> Date = Date.init,
        transform: @escaping (GroupWindow) -> GroupWindow = { $0 },
        initialWindow: GroupWindow? = nil
    ) {
        self.client = client
        self.windowID = windowID
        self.now = now
        self.transform = transform
        // 11/26: the まど already open is shown at once; the read below
        // brings the latest (the screen was 「読み込んでいます…」 for seconds).
        if let initialWindow, initialWindow.id == windowID { _window = Published(initialValue: transform(initialWindow)) }
    }

    var activeInvitation: GroupInvitation? {
        guard let invitation, !invitation.revoked, invitation.expiresAt > now() else {
            return nil
        }
        return invitation
    }

    /// An invitation made on an earlier visit. Only its ID and expiry are kept
    /// on this iPhone. The production client recovers the capability from its private store.
    var earlierInvitation: GroupInvitationMemory.Saved? {
        guard activeInvitation == nil, let saved = GroupInvitationMemory.saved(windowID: windowID),
              saved.expiresAt > now() else { return nil }
        return saved
    }

    var canInvite: Bool {
        guard let window, window.canManage, window.state == .active,
              !GroupWindowPresentation.isPaused(window) else { return false }
        return window.memberCount < GroupWindowPresentation.memberLimit
    }

    /// Renaming and closing: the creator only, and only once the relay says
    /// it offers them (`nameRevision`). Nil is never taken as 0.
    var canManageWindow: Bool {
        guard let window, window.canManage, window.nameRevision != nil else { return false }
        return true
    }

    /// While people are being waited for, the list refreshes by itself (M2).
    var shouldAutoRefresh: Bool {
        activeInvitation != nil || !pendingRequests.isEmpty
    }

    /// The 8-second pass stays quiet: the orange line is for a load the person
    /// started, or when nothing is on screen yet (11/5: it came and went).
    /// Opening the screen, a pull, 「もう一度」: the person's own read (1115s).
    /// The quiet 8-second pass (`reportsFailure: false`) is automatic.
    func load(reportsFailure: Bool = true) async {
        if reportsFailure { await SharingPersonAction.run { await read(reportsFailure: true) } }
        else { await read(reportsFailure: false) }
    }

    private func read(reportsFailure: Bool) async {
        // 11/26: the admissions and the window are read side by side.
        let client = client, windowID = windowID
        async let admissions = (try? await client.reconcileAdmissions()) ?? []
        let fetched: Result<GroupWindow, Error>
        do { fetched = .success(try await client.window(id: windowID)) } catch { fetched = .failure(error) }
        admissionResults = (await admissions).filter { $0.windowID == windowID && !$0.joinedLocally }
        do {
            // 11/26: read once; the requests and the link reuse it (it was
            // read three times in a row each time the screen opened).
            let read = try fetched.get()
            var latest = transform(read)
            if latest.state == .rotationRequired, latest.canManage {
                // Someone left: renewing the key here lets the window go on.
                do {
                    let renewed = try await client.rotate(
                        windowID: windowID, operation: GroupOperation(expectedRevision: latest.revision))
                    latest = transform(renewed)
                } catch GroupClientError.staleRevision {
                    // 11/21s: renewed meanwhile by another pass: the window as it is now.
                    if let fresh = try? await client.window(id: windowID) { latest = transform(fresh) }
                } catch {}
            }
            window = latest
            loadFailureMessage = nil
            // 11/24 (M1): the まど itself was read, so it is not 「使えません」.
            // The people waiting and the invitation are read on their own:
            // a failure keeps what was shown, and the next pass reads again.
            if latest.canManage {
                // A renewed key (a new revision) is read again, as before.
                if latest.revision == read.revision {
                    if let requests = try? await client.pendingRequests(windowID: windowID, current: read) { pendingRequests = requests }
                    do { invitation = try await client.reusableInvitation(windowID: windowID, current: read) } catch {}
                } else {
                    if let requests = try? await client.pendingRequests(windowID: windowID) { pendingRequests = requests }
                    do { invitation = try await client.reusableInvitation(windowID: windowID) } catch {}
                }
            }
        } catch is CancellationError {
            // 11/26: the screen went away or was pulled again: not a failure.
        } catch {
            // Keep the last known window and requests. Only say that the
            // latest could not be checked; never clear a list on a failure.
            if reportsFailure || window == nil {
                loadFailureMessage = GroupWindowPresentation.message(for: error)
            }
        }
    }

    func createInvitation() async {
        await perform("invite") { operation in
            let made = try await client.createInvitation(
                windowID: windowID,
                operation: operation
            )
            invitation = made
            GroupInvitationMemory.remember(id: made.id, expiresAt: made.expiresAt, windowID: windowID)
        }
    }

    /// The link to send now: the active one, else the existing steps in
    /// their order (revoke a remembered older link, then make a new one).
    /// Nil when it cannot be sent; `actionErrorMessage` then says why (11/7, W3).
    func invitationToShare() async -> GroupInvitation? {
        if let invitation = activeInvitation { return invitation }
        if window == nil { await load() }
        if let invitation = activeInvitation { return invitation }
        if earlierInvitation != nil {
            await revokeInvitation()
            guard actionErrorMessage == nil else { return nil }
        }
        guard canInvite else { return nil }
        await createInvitation()
        guard actionErrorMessage == nil else { return nil }
        return activeInvitation
    }

    func revokeInvitation() async {
        guard let id = invitation?.id ?? earlierInvitation?.id else { return }
        await perform("revoke:\(id)") { operation in
            try await client.revokeInvitation(
                id: id,
                windowID: windowID,
                operation: operation
            )
            self.invitation = nil
            GroupInvitationMemory.forget(windowID: windowID)
        }
    }

    func reject(_ request: GroupJoinRequest) async {
        await perform("reject:\(request.id)") { operation in
            try await client.reject(
                requestID: request.id,
                windowID: windowID,
                operation: operation
            )
        }
    }

    func remove(_ member: GroupMember) async {
        await perform("remove:\(member.id)") { operation in
            _ = try await client.removeMember(
                participantID: member.id,
                windowID: windowID,
                operation: operation
            )
        }
        if actionErrorMessage == nil {
            actionCompletionMessage = String(format: NSLocalizedString("%@を外しました。", comment: ""), "\(GroupDisplayName.withSan(member.displayName))")
        }
    }

    /// Returns true when the new name was confirmed by the relay.
    func rename(to name: String) async -> Bool {
        guard let nameRevision = window?.nameRevision else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // The key holds the arguments: a different name is a new operation,
        // the same name again reuses the unsettled one.
        await perform("rename:\(nameRevision):\(trimmed)", durable: true) { operation in
            let renamed = try await client.renameWindow(
                windowID: windowID, name: trimmed,
                expectedNameRevision: nameRevision, operation: operation
            )
            self.window = transform(renamed)
        }
        if actionErrorMessage == nil { actionCompletionMessage = NSLocalizedString("名前を変えました。", comment: "") }
        return actionErrorMessage == nil
    }

    /// Returns true when the window was closed; the screen then goes back to
    /// the list. Photos kept on this iPhone stay.
    func close() async -> Bool {
        await perform("close", reloadsAfterSuccess: false, durable: true) { operation in
            _ = try await client.closeWindow(windowID: windowID, operation: operation)
        }
        return actionErrorMessage == nil
    }

    /// Returns true when this iPhone has left; the screen then closes.
    func leave() async -> Bool {
        await perform("leave", reloadsAfterSuccess: false) { operation in
            try await client.leave(windowID: windowID, operation: operation)
            // Right after the leave itself, not only when the screen closes:
            // the Widget must not keep a window this iPhone has left.
            try? GroupWidgetCache.remove(windowID: windowID)
        }
        return actionErrorMessage == nil
    }

    private func perform(
        _ key: String,
        reloadsAfterSuccess: Bool = true,
        durable: Bool = false,
        _ body: (GroupOperation) async throws -> Void
    ) async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard let window, !isWorking else { return }
            isWorking = true
            defer { isWorking = false }
            actionErrorMessage = nil
            actionCompletionMessage = nil
            // Compare-and-set against the revision shown on screen. A retry keeps
            // the operation ID so the relay can replay instead of applying twice.
            // Rename and close survive the app being closed: the same ID and
            // arguments come back from GroupManagementMemory.
            let saved = durable ? GroupManagementMemory.pending(windowID: windowID, key: key) : nil
            let operation = saved.map { GroupOperation(id: $0.id, expectedRevision: $0.expectedRevision) }
                ?? GroupOperation(id: retainedOperations[key]?.id ?? UUID(), expectedRevision: window.revision)
            retainedOperations[key] = operation
            if durable {
                GroupManagementMemory.remember(.init(key: key, id: operation.id,
                                                     expectedRevision: operation.expectedRevision), windowID: windowID)
            }
            @MainActor func settle() {
                retainedOperations[key] = nil
                if durable { GroupManagementMemory.forget(windowID: windowID) }
            }
            do {
                try await body(operation)
                settle()
                if reloadsAfterSuccess { await load() }
            } catch let error as GroupSubscriptionError {
                // Paused or not yet Plus: nothing to retry; show the latest state.
                retainedOperations[key] = nil
                if durable { GroupManagementMemory.forget(windowID: windowID) }
                actionErrorMessage = GroupWindowPresentation.message(for: error)
                await load()
            } catch let error as GroupWindowManagementError {
                // Accepted but not yet read back: keep the same operation for the
                // next try. Anything else is final; show the latest state.
                if error != .stateRefreshRequired { settle() }
                actionErrorMessage = GroupWindowPresentation.message(for: error)
                await load()
            } catch let error as GroupClientError {
                switch error {
                case .offline:
                    // Resend the same operation when the network returns.
                    break
                case .unavailable where durable:
                    // The outcome may be unknown: the same operation, never a new ID.
                    break
                case .staleRevision:
                    // Same operation; re-read the list before the next attempt.
                    await load()
                default:
                    settle()
                }
                actionErrorMessage = GroupWindowPresentation.message(for: error)
            } catch {
                settle()
                actionErrorMessage = GroupWindowPresentation.message(for: error)
            }
        }
    }
}

/// Which changes a window's members screen may offer. Today's two-person
/// window is read-only here; its pairing flow still owns every change.
struct GroupWindowScreenCapabilities: Equatable, Sendable {
    var invitations: Bool
    var leave: Bool
    var removal: Bool

    static let full = GroupWindowScreenCapabilities(invitations: true, leave: true, removal: true)
    static let readOnly = GroupWindowScreenCapabilities(invitations: false, leave: false, removal: false)
}

struct GroupWindowMembersView: View {
    @ObservedObject var model: GroupWindowMembersModel
    /// 11/21e: this person's reports here, for 「通報への返答」.
    @ObservedObject private var safety = GroupSafety.shared
    var capabilities: GroupWindowScreenCapabilities = .full
    /// After leaving: closes the window the members screen was opened from.
    var onLeft: (() -> Void)? = nil
    /// 11/14 (family journey A2): opened right after making the window, so
    /// it offers 「ホーム画面に置く」 for it (one row under its name).
    var offersWidgetPlacement = false
    @State private var showsWidgetGuide = false
    @Environment(\.dismiss) private var dismiss
    @State private var removalTarget: GroupMember?
    @State private var showsRemoval = false
    @State private var showsRevokeConfirmation = false
    @State private var showsLeaveConfirmation = false
    @State private var showsRename = false
    @State private var showsCloseConfirmation = false
    @State private var rejectionTarget: GroupJoinRequest?
    /// The button whose action is running, so only it says so (11/6). Set in
    /// the confirm action; cleared when the model stops working.
    @State private var running: String?
    /// 「もう一度」 was pressed and its load is running. Kept here, not on the
    /// model, so the 8-second pass does not redraw this screen (11/6).
    @State private var reloading = false
    /// 11/7 (W3): the invitation handed to the share sheet, and a renewal
    /// (old link revoked, new one made) on its way there.
    @State private var sharingInvitation: GroupInvitation?
    /// 11/24 (M9): 「＋ 招待する」 is making or renewing the link on its way to the sheet.
    @State private var preparingInvitation = false
    /// 11/7 (W10): people this iPhone hides or blocks in this window, and
    /// the one whose 「表示しない」/「ブロック中」 was pressed.
    @State private var hiddenMembers: [GroupWindowLocalPhotoStore.HiddenMember] = []
    @State private var restoreTarget: GroupWindowLocalPhotoStore.HiddenMember?
    /// Renaming, Plus or a confirmation is open: the list underneath is not
    /// redrawn by the 8-second pass (11/5: the screen moved under the person).
    private var presentsSheet: Bool {
        showsRename || showsRemoval || showsRevokeConfirmation
            || showsLeaveConfirmation || showsCloseConfirmation || rejectionTarget != nil
            || sharingInvitation != nil || restoreTarget != nil || showsWidgetGuide
    }
    /// Admissions already shown once, so 「〇〇さんが参加しました」 is said once
    /// and not every time the screen opens. Written only when leaving.
    @AppStorage("group.admissionsSeen.v1") private var seenAdmissions = ""

    private var newAdmissions: [GroupAdmissionResult] {
        let seen = Set(seenAdmissions.split(separator: ",").map(String.init))
        return model.admissionResults.filter { !seen.contains($0.id) }
    }

    var body: some View {
        Form {
            if let window = model.window {
                if GroupWindowPresentation.isPaused(window) {
                    pausedSection(window)
                }
                statusSection(window)
                // 11/24: who is here first, as faces; the rest as quiet rows.
                membersSection(window)
                rowsSection(window)
                safetySection
                if capabilities.invitations, model.canManageWindow {
                    manageSection(window)
                }
                if capabilities.leave {
                    leaveSection(window)
                }
            } else if let message = model.loadFailureMessage {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("group-window-load-failure")
                        .announcesWhenShown(model.loadFailureMessage)
                    Button {
                        reloading = true
                        Task { defer { reloading = false }; await model.load() }
                    } label: {
                        WorkingLabel(title: NSLocalizedString("もう一度", comment: ""), workingTitle: NSLocalizedString("読み込んでいます…", comment: ""), working: reloading)
                    }
                        .disabled(model.isWorking || reloading)
                        .accessibilityIdentifier("group-window-load-retry")
                }
            } else {
                Section {
                    HStack {
                        ProgressView()
                        Text("読み込んでいます…")
                    }
                }
            }
        }
        // One title, the same word as the button that opens it (11/7).
        .navigationTitle("メンバー")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.isWorking) { _, working in if !working { running = nil } }
        .task { await model.load() }
        .task(id: model.shouldAutoRefresh) {
            // No manual "check again" button: while an invitation is open or
            // someone is waiting, the list refreshes on its own (M2).
            guard model.shouldAutoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                // 11/15 (1115q): automatic (unmarked), within this iPhone's call budget.
                if !presentsSheet { await model.load(reportsFailure: false) }
            }
        }
        .refreshable { await model.load() }
        .onDisappear {
            let shown = newAdmissions.map(\.id)
            guard !shown.isEmpty else { return }
            let kept = seenAdmissions.split(separator: ",").map(String.init) + shown
            seenAdmissions = kept.suffix(200).joined(separator: ",")
        }
        .confirmationDialog(
            removalTarget.map { String(format: NSLocalizedString("%@をこのまどから外しますか？", comment: ""), "\(GroupDisplayName.withSan($0.displayName))") } ?? NSLocalizedString("外しますか？", comment: ""),
            isPresented: $showsRemoval,
            titleVisibility: .visible,
            presenting: removalTarget
        ) { member in
            Button("外す", role: .destructive) { running = "外す:\(member.id)"; Task { await model.remove(member) } }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("すでに届いた写真は、その人のiPhoneに残ります。")
        }
        .confirmationDialog(
            NSLocalizedString("招待を取り消しますか？", comment: ""),
            isPresented: $showsRevokeConfirmation,
            titleVisibility: .visible
        ) {
            Button("招待を取り消す", role: .destructive) { running = "招待を取り消す"; Task { await model.revokeInvitation() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("取り消すと、このリンクからは誰も参加できなくなります。")
        }
        .sheet(isPresented: $showsRename) {
            if let window = model.window {
                GroupWindowRenameSheet(model: model, currentName: window.name)
            }
        }
        .confirmationDialog(
            NSLocalizedString("このまどを終わりにしますか？", comment: ""),
            isPresented: $showsCloseConfirmation,
            titleVisibility: .visible
        ) {
            Button("終わりにする", role: .destructive) {
                running = "終わりにする"
                Task {
                    guard await model.close() else { return }
                    if let onLeft { onLeft() } else { dismiss() }
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("メンバー全員が写真を届けられなくなり、元に戻せません。届いた写真は「前のまど」で見られます。")
        }
        .confirmationDialog(
            NSLocalizedString("このまどから抜けますか？", comment: ""),
            isPresented: $showsLeaveConfirmation,
            titleVisibility: .visible
        ) {
            Button("抜ける", role: .destructive) {
                running = "抜ける"
                Task {
                    guard await model.leave() else { return }
                    if let onLeft { onLeft() } else { dismiss() }
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("これから届く写真は見られなくなります。届いた写真は「前のまど」で見られます。")
        }
        .confirmationDialog(rejectionTitle, isPresented: rejectionPresented, titleVisibility: .visible,
                            presenting: rejectionTarget, actions: rejectionActions)
        .sheet(item: $sharingInvitation) { invitation in invitationShareSheet(invitation) }
        .sheet(isPresented: $showsWidgetGuide) {
            if let window = model.window { OfficialWindowWidgetGuide(displayName: window.name) }
        }
        .modifier(GroupHiddenMemberDialogs(windowID: model.windowID, target: $restoreTarget, hidden: $hiddenMembers))
    }

    /// Replies to this person's reports only. The policy, the standards and
    /// the contact page live in 設定 › サポート, not here as well.
    @ViewBuilder private var safetySection: some View {
        // 11/21e: shown whenever this person has reports here (their answers
        // are read on the list itself), not only within a minute of a photo.
        let reports = safety.service.isAvailable || !(safety.records[model.windowID] ?? []).isEmpty
        // 11/26: no note on where 通報 and ブロック are: they
        // sit in the photo's 「…」, and the review note shows them.
        Section {
            if reports {
                NavigationLink("通報への返答") { GroupReportsView(windowID: model.windowID) }
                    .accessibilityIdentifier("group-window-reports")
            }
        }
        .task { await safety.loadRecords(windowID: model.windowID) }
    }

    /// Shown while the creator's Plus is not active. Everything stays; only
    /// new photos stop. 11/8 (30): 「このまどを続ける」 is on the window's own
    /// card only; here the state and one sentence.
    private func pausedSection(_ window: GroupWindow) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("このまどは止まっています", systemImage: "pause.circle")
                    .font(.headline)
                if !GroupWindowPresentation.isMyWindow(window) {
                    Text(String(format: NSLocalizedString("%@がPlusを続けると、また届くようになります。", comment: ""), "\(GroupWindowPresentation.pausedOwnerPhrase(window))"))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("group-window-paused-member")
                } else {
                    Text(GroupWindowPresentation.pausedDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("group-window-paused")
            // A member of a paused window is told who can resume it, and
            // nothing more: this screen does not sell a window of their own.
        }
    }

    /// 11/24 (M2): one line at a time, the one that matters most: a failed
    /// action, a read that failed, the key renewal, the end of the まど, then
    /// good news. Success and failure are never shown together.
    private enum StatusLine {
        case actionError(String), loadFailure(String), rotationPending, closed, completed(String), admitted(String)
    }

    private func statusLine(_ window: GroupWindow) -> StatusLine? {
        if let message = model.actionErrorMessage { return .actionError(message) }
        if let message = model.loadFailureMessage { return .loadFailure(message) }
        if window.state == .rotationRequired { return .rotationPending }
        if window.state == .closed { return .closed }
        if let message = model.actionCompletionMessage { return .completed(message) }
        // Who this iPhone let in by itself since the creator last looked.
        // 11/24: only people still in the まど. Someone who joined and has since
        // left (or erased their data) is not announced under their old name.
        let present = Set(window.activeMembers.filter { $0.id != window.myParticipantID }.map(\.displayName))
        let stillHere = newAdmissions.filter { present.contains($0.displayName) }
        if !stillHere.isEmpty { return .admitted(GroupWindowPresentation.admittedText(stillHere.map(\.displayName))) }
        return nil
    }

    @ViewBuilder
    private func statusSection(_ window: GroupWindow) -> some View {
        if let line = statusLine(window) {
            Section {
                switch line {
                case .actionError(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("group-window-action-error")
                        .announcesWhenShown(model.actionErrorMessage)
                case .loadFailure(let message):
                    Label(message, systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("group-window-load-failure")
                        .announcesWhenShown(model.loadFailureMessage)
                case .rotationPending:
                    Label(
                        GroupWindowPresentation.message(for: GroupClientError.rotationPending),
                        systemImage: "key"
                    )
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("group-window-rotation-pending")
                case .closed:
                    Label("このまどは終わりました。", systemImage: "person.2.slash")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("group-window-closed")
                case .completed(let message):
                    // 11/24: good news is a small mark and ordinary text, not green words.
                    goodNews(message, systemImage: "checkmark.circle.fill")
                        .accessibilityIdentifier("group-window-action-completed")
                case .admitted(let message):
                    goodNews(message, systemImage: "person.crop.circle.badge.checkmark")
                        .accessibilityIdentifier("group-window-admitted")
                }
            }
        }
    }

    private func goodNews(_ message: String, systemImage: String) -> some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(.green)
        }
        .font(.subheadline)
    }

    /// 11/24 (M7): the quiet rows under the faces. 「ホーム画面に置く」 stays
    /// (the only way to it for a まど's creator) and 「名前を変える」 joins it.
    @ViewBuilder
    private func rowsSection(_ window: GroupWindow) -> some View {
        let places = offersWidgetPlacement && window.state != .closed
        let renames = capabilities.invitations && model.canManageWindow
        if places || renames {
            Section {
                if places {
                    Button {
                        GroupWidgetCache.offerForPlacement(windowID: window.id, windowName: window.name)
                        showsWidgetGuide = true
                    } label: {
                        Label(GroupWindowPresentation.placeOnHomeScreenAction, systemImage: "square.grid.2x2")
                    }
                    .accessibilityIdentifier("group-window-place-widget")
                }
                if renames {
                    Button { showsRename = true } label: {
                        Label("名前を変える", systemImage: "pencil")
                    }
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("group-window-rename")
                }
            }
        }
    }

    /// 11/24 (M4・M5・M8・M9): everyone as a face in one grid: the members,
    /// the people about to join (faded), and an empty seat 「＋ 招待する」.
    /// The rare actions (外す・断る・ブロックの解除) are in the menu a face opens.
    private func membersSection(_ window: GroupWindow) -> some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                      alignment: .center, spacing: 14) {
                ForEach(window.activeMembers) { member in
                    memberRow(member, window: window)
                }
                ForEach(model.pendingRequests) { request in
                    requestRow(request, window: window)
                }
                if showsInviteSeat(window) {
                    inviteSeat
                }
            }
            .padding(.vertical, 6)
            if showsInviteSeat(window) { InvitationLanguagePicker().disabled(preparingInvitation) }
            invitationLine(window)
        } header: {
            Text(GroupWindowPresentation.memberSeatsText(window))
                .accessibilityLabel(String(format: NSLocalizedString("メンバー%@人、%@人まで", comment: ""), "\(window.memberCount)", "\(GroupWindowPresentation.memberLimit)"))
                .accessibilityIdentifier("group-window-member-count")
        } footer: {
            inviteFooter(window)
        }
    }

    /// The face, the name, and one short line under it, the same height in
    /// every seat so the faces line up (M6).
    private func face(name: String, shownName: String, caption: String?, captionColor: Color = .secondary,
                      faded: Bool = false) -> some View {
        VStack(spacing: 6) {
            GroupMemberAvatar(name: name, size: 52)
                .opacity(faded ? 0.4 : 1)
            Text(shownName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(faded ? Color.secondary : Color.primary)
                .lineLimit(1)
            Text(caption ?? " ")
                .font(.caption2)
                .foregroundStyle(captionColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    static func memberCaption(isMe: Bool, isOwner: Bool) -> String? {
        switch (isMe, isOwner) {
        case (true, true): return NSLocalizedString("あなた・作った人", comment: "")
        case (true, false): return NSLocalizedString("あなた", comment: "")
        case (false, true): return NSLocalizedString("作った人", comment: "")
        case (false, false): return nil
        }
    }

    @ViewBuilder
    private func memberRow(_ member: GroupMember, window: GroupWindow) -> some View {
        let canRemove = capabilities.removal
            && window.canManage
            && member.role != .owner
            && member.id != window.myParticipantID
        let hidden = hiddenMembers.first { $0.id == member.id && member.id != window.myParticipantID }
        let caption: String? = running == "外す:\(member.id)" ? NSLocalizedString("外しています…", comment: "")
            : hidden.map { $0.blocked == true ? NSLocalizedString("ブロック中", comment: "") : NSLocalizedString("表示しない", comment: "") }
            ?? Self.memberCaption(isMe: member.id == window.myParticipantID, isOwner: member.role == .owner)
        // 11/26: one's own name under one's own face (its letter came from
        // it, and it is what the family sees), 「あなた」 in the line below.
        let shown = face(name: member.displayName,
                         shownName: member.displayName,
                         caption: caption, captionColor: hidden != nil ? .orange : .secondary)
        let label = "\(member.displayName)、\(GroupWindowPresentation.memberDetail(member, in: window))"
            + (hidden.map { $0.blocked == true ? NSLocalizedString("、ブロック中", comment: "") : NSLocalizedString("、表示しない", comment: "") } ?? "")
        if canRemove || hidden != nil {
            Menu {
                if let hidden {
                    // 11/7 (W10): who is hidden or blocked here is shown again from here, not only from 設定.
                    Button(hidden.blocked == true ? NSLocalizedString("ブロックを解除", comment: "") : NSLocalizedString("表示する", comment: ""), systemImage: "eye") { restoreTarget = hidden }
                        .accessibilityIdentifier("group-window-member-hidden")
                }
                if canRemove {
                    Button(role: .destructive) {
                        removalTarget = member
                        showsRemoval = true
                    } label: {
                        WorkingLabel(title: NSLocalizedString("外す", comment: ""), workingTitle: NSLocalizedString("外しています…", comment: ""), working: running == "外す:\(member.id)")
                    }
                    .accessibilityIdentifier("group-window-remove-member")
                }
            } label: {
                shown
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .disabled(model.isWorking)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityHint("操作を選べます")
            .accessibilityAddTraits(.isButton)
            .accessibilityActions {
                // 11/14: only for someone who can be removed (it did nothing for the others).
                if canRemove {
                    Button("外す") {
                        guard !model.isWorking else { return }
                        removalTarget = member
                        showsRemoval = true
                    }
                }
                if let hidden {
                    Button(hidden.blocked == true ? NSLocalizedString("ブロックを解除", comment: "") : NSLocalizedString("表示する", comment: "")) { restoreTarget = hidden }
                }
            }
            .accessibilityIdentifier("group-window-member")
        } else {
            shown
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityIdentifier("group-window-member")
        }
    }

    // Kept out of the body chain so the type checker stays fast.
    private var rejectionTitle: String { String(format: NSLocalizedString("%@さんの参加を断りますか？", comment: ""), "\(rejectionTarget?.displayName ?? "")") }
    private var rejectionPresented: Binding<Bool> {
        Binding(get: { rejectionTarget != nil }, set: { if !$0 { rejectionTarget = nil } })
    }
    @ViewBuilder private func rejectionActions(_ request: GroupJoinRequest) -> some View {
        Button("断る", role: .destructive) { running = "断る:\(request.id)"; Task { await model.reject(request) } }
        Button("キャンセル", role: .cancel) {}
    }

    /// 11/24 (M4): someone about to join is a faded face. 11/26: 「招待中」,
    /// not 「参加中…」 (read as if they had joined, or as this person's
    /// own wait): the request goes through by itself on the creator's iPhone.
    /// Joining goes through by itself on the creator's iPhone, so 「断る」
    /// is in the face's menu, not a button on a yellow card.
    @ViewBuilder
    private func requestRow(_ request: GroupJoinRequest, window: GroupWindow) -> some View {
        let caption = running == "断る:\(request.id)" ? NSLocalizedString("断っています…", comment: "")
            : request.admissionPaused == true ? NSLocalizedString("いまは参加できません", comment: "") : NSLocalizedString("招待中", comment: "")
        let shown = face(name: request.displayName, shownName: request.displayName, caption: caption, faded: true)
        if window.canManage {
            Menu {
                Button(role: .destructive) {
                    rejectionTarget = request
                } label: {
                    WorkingLabel(title: NSLocalizedString("断る", comment: ""), workingTitle: NSLocalizedString("断っています…", comment: ""), working: running == "断る:\(request.id)")
                }
                .accessibilityIdentifier("group-window-reject")
            } label: {
                shown
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .disabled(model.isWorking)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(request.displayName)、\(caption)")
            .accessibilityHint("操作を選べます")
            .accessibilityAddTraits(.isButton)
            .accessibilityActions {
                Button("断る") { if !model.isWorking { rejectionTarget = request } }
            }
            .accessibilityIdentifier("group-window-request")
        } else {
            shown
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(request.displayName)、\(caption)")
                .accessibilityIdentifier("group-window-request")
        }
    }

    private func showsInviteSeat(_ window: GroupWindow) -> Bool {
        capabilities.invitations && window.canManage && model.canInvite
    }

    /// 11/24 (M8・M9): an empty seat, the same as right after 「作る」. One
    /// press makes the link when needed (an older one is revoked first) and
    /// opens the share sheet.
    private var inviteSeat: some View {
        Button(action: shareInvitation) {
            VStack(spacing: 6) {
                Circle()
                    .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: 52, height: 52)
                    .overlay {
                        if preparingInvitation {
                            ProgressView()
                        } else {
                            Image(systemName: "plus").font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                        }
                    }
                Text("招待する")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                Text(" ").font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(model.isWorking || preparingInvitation)
        .accessibilityLabel(preparingInvitation ? NSLocalizedString("招待を用意しています", comment: "") : NSLocalizedString("招待する", comment: ""))
        .accessibilityIdentifier("group-window-share-invitation")
    }

    private func shareInvitation() {
        preparingInvitation = true
        Task {
            defer { preparingInvitation = false }
            // The members screen's own steps, as on the seats screen (11/7, W3).
            guard let invitation = await model.invitationToShare() else { return }
            sharingInvitation = invitation
        }
    }

    /// While a link is live: how long it lasts, and 「招待を取り消す」, small.
    @ViewBuilder
    private func invitationLine(_ window: GroupWindow) -> some View {
        if capabilities.invitations, window.canManage {
            if model.activeInvitation != nil {
                // The link itself is never drawn; it travels only through the share sheet.
                HStack(spacing: 8) {
                    Text("招待リンクは24時間使えます。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("group-window-invitation-lifetime")
                    Spacer(minLength: 8)
                    Button(role: .destructive) {
                        showsRevokeConfirmation = true
                    } label: {
                        WorkingLabel(title: NSLocalizedString("招待を取り消す", comment: ""), workingTitle: NSLocalizedString("取り消しています…", comment: ""), working: running == "招待を取り消す")
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("group-window-revoke-invitation")
                }
            } else if let earlier = model.earlierInvitation, !model.canInvite {
                // No new link now (paused or full): the old one can still be revoked.
                HStack(spacing: 8) {
                    Text(String(format: NSLocalizedString("前に作った招待：%@まで", comment: ""), earlier.expiresAt.formatted(.dateTime.month().day().hour().minute())))
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(role: .destructive) {
                        showsRevokeConfirmation = true
                    } label: {
                        WorkingLabel(title: NSLocalizedString("招待を取り消す", comment: ""), workingTitle: NSLocalizedString("取り消しています…", comment: ""), working: running == "招待を取り消す")
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("group-window-revoke-earlier-invitation")
                }
            }
        }
    }

    /// Why there is no 「＋」 seat, for the creator, in one line.
    @ViewBuilder
    private func inviteFooter(_ window: GroupWindow) -> some View {
        if capabilities.invitations, window.canManage, !model.canInvite {
            if GroupWindowPresentation.isPaused(window) {
                Text("止まっている間は招待できません。")
                    .accessibilityIdentifier("group-window-invite-paused")
            } else if window.memberCount >= GroupWindowPresentation.memberLimit {
                Text(GroupWindowPresentation.message(for: GroupClientError.memberLimit))
                    .accessibilityIdentifier("group-window-member-limit")
            } else if window.state != .closed {
                Text("いまは招待できません。")
            }
        }
    }

    /// The one place the link leaves this screen: the system share sheet.
    private func invitationShareSheet(_ invitation: GroupInvitation) -> some View {
        GroupInvitationShareSheet(
            item: invitation.shareText,
            message: GroupWindowPresentation.inviteMessage(windowName: model.window?.name ?? "")
        ) { sharingInvitation = nil }
        .presentationDetents([.medium, .large])
        .ignoresSafeArea()
    }

    /// The creator's closing of the window (its name is in the rows above).
    private func manageSection(_ window: GroupWindow) -> some View {
        Section {
            Button(role: .destructive) { showsCloseConfirmation = true } label: {
                WorkingLabel(title: NSLocalizedString("このまどを終わりにする", comment: ""), workingTitle: NSLocalizedString("終わりにしています…", comment: ""), working: running == "終わりにする")
            }
                .disabled(model.isWorking)
                .accessibilityIdentifier("group-window-close")
        }
    }

    @ViewBuilder
    private func leaveSection(_ window: GroupWindow) -> some View {
        if window.myRole == .owner {
            // The creator does not leave (closing is offered above when this
            // iPhone manages the まど). 11/26: no standing sentence about it;
            // there is no 「抜ける」 to press, so nothing needs saying.
            EmptyView()
        } else {
            Section {
                Button(role: .destructive) {
                    showsLeaveConfirmation = true
                } label: {
                    WorkingLabel(title: NSLocalizedString("このまどから抜ける", comment: ""), workingTitle: NSLocalizedString("抜けています…", comment: ""), working: running == "抜ける")
                }
                .disabled(model.isWorking || window.state == .closed)
                .accessibilityIdentifier("group-window-leave")
            }
        }
    }
}

/// 11/7 (W10): who this iPhone hides or blocks in the window, read from what
/// it keeps, and the question before showing them again. The restore is the
/// same one 設定「ブロックした人」 uses (people hidden before 11/8 included).
private struct GroupHiddenMemberDialogs: ViewModifier {
    let windowID: String
    @Binding var target: GroupWindowLocalPhotoStore.HiddenMember?
    @Binding var hidden: [GroupWindowLocalPhotoStore.HiddenMember]
    @ObservedObject private var safety = GroupSafety.shared

    func body(content: Content) -> some View {
        content
            .confirmationDialog(question, isPresented: targetShown, titleVisibility: .visible,
                                presenting: target) { member in
                Button(member.blocked == true ? NSLocalizedString("ブロックを解除", comment: "") : NSLocalizedString("表示する", comment: "")) { restore(member) }
                Button("キャンセル", role: .cancel) {}
            } message: { member in
                Text(member.blocked == true
                     ? NSLocalizedString("このまどで、お互いの写真がまた届くようになります。", comment: "")
                     : NSLocalizedString("この人の写真が、このまどにまた表示されます。", comment: ""))
            }
            .alert("まど", isPresented: failureShown) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(safety.failureMessage) }
            .task { await reload() }
    }

    private var question: String {
        guard let target else { return "" }
        return target.blocked == true
            ? String(format: NSLocalizedString("%@のブロックを解除しますか？", comment: ""), "\(GroupDisplayName.withSan(target.name))")
            : String(format: NSLocalizedString("%@の写真を表示しますか？", comment: ""), "\(GroupDisplayName.withSan(target.name))")
    }

    private var targetShown: Binding<Bool> {
        Binding(get: { target != nil }, set: { if !$0 { target = nil } })
    }

    private var failureShown: Binding<Bool> {
        Binding(get: { safety.failure != nil }, set: { if !$0 { safety.failure = nil } })
    }

    private func restore(_ member: GroupWindowLocalPhotoStore.HiddenMember) {
        Task {
            _ = await GroupHiddenMembersView.restore(member, windowID: windowID)
            await reload()
        }
    }

    private func reload() async {
        hidden = await GroupWindowLocalPhotoStore.shared.knownWindows()
            .first { $0.id == windowID }?.hiddenMembers ?? []
    }
}

/// Renaming the window: one field, saved by the relay before it closes.
struct GroupWindowRenameSheet: View {
    @ObservedObject var model: GroupWindowMembersModel
    let currentName: String
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    /// The keyboard goes away when 「保存」 is pressed, so the progress shows (11/6).
    @FocusState private var typing: Bool

    init(model: GroupWindowMembersModel, currentName: String) {
        self.model = model
        self.currentName = currentName
        _name = State(initialValue: currentName)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { !GroupDisplayName.fits(trimmed) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例：実家のまど", text: VisibleTextInput.binding($name))
                        .focused($typing)
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("group-window-rename-field")
                } footer: {
                    Text(tooLong ? GroupDisplayName.tooLongMessage : NSLocalizedString("名前はメンバー全員に表示されます。", comment: ""))
                        .foregroundStyle(tooLong ? .red : .secondary)
                }
                if let message = model.actionErrorMessage {
                    Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red).announcesWhenShown(model.actionErrorMessage) }
                }
            }
            .navigationTitle("名前を変える")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 11/25: the rename is sent to the end, so 「キャンセル」 waits too.
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(model.isWorking) }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isWorking {
                        ProgressView()
                    } else {
                        Button("保存") {
                            typing = false
                            Task { if await model.rename(to: trimmed) { dismiss() } }
                        }
                        .disabled(trimmed.isEmpty || trimmed == currentName || tooLong)
                        .accessibilityIdentifier("group-window-rename-save")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.isWorking)
    }
}

/// A person is a coloured circle with the usual person shape (as in 連絡先):
/// the colour comes from the name, so the same person is the same colour
/// everywhere. No initials.
struct GroupMemberAvatar: View {
    let name: String
    var size: CGFloat = 36

    private static let palette: [Color] = [
        Color(red: 0.77, green: 0.49, blue: 0.40), Color(red: 0.49, green: 0.55, blue: 0.64),
        Color(red: 0.56, green: 0.60, blue: 0.43), Color(red: 0.82, green: 0.64, blue: 0.29),
        Color(red: 0.58, green: 0.47, blue: 0.66), Color(red: 0.36, green: 0.62, blue: 0.66)
    ]

    private var color: Color {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
            .reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Self.palette[key % Self.palette.count]
    }

    /// 11/12 (review 12): the name's first letter, as in Messages; the
    /// person symbol only when there is no name to take it from.
    private var initial: String? {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0) }
    }

    var body: some View {
        Group {
            if let initial {
                Text(verbatim: initial)
                    .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(color, in: Circle())
        .accessibilityHidden(true)
    }
}

// MARK: - Applying from an invitation

@MainActor
final class GroupJoinModel: ObservableObject {
    enum Phase: Equatable {
        case enteringName
        case pending(GroupJoinRequest)
        case approved
        case rejected
        case expired
        case cancelled
    }

    @Published var displayName = ""
    @Published private(set) var phase: Phase = .enteringName
    @Published private(set) var isWorking = false
    @Published private(set) var errorMessage: String?
    /// This iPhone is already in the window the link is for (its own link,
    /// or one opened again after joining): open it, nothing to apply (11/6).
    @Published private(set) var alreadyMember = false

    let invitationID: String
    let invitationContext: GroupInvitationContext?
    /// The window the link is for, so 「ホーム画面に置く」 can name it (A2).
    let windowID: String?
    /// Nil until the production adapter exists in this build; the screen
    /// then explains that applying is not available yet.
    private let client: (any GroupWindowClient)?
    /// Kept so an offline retry resends the same application, not a second.
    private let applyOperationID = UUID()

    init(client: (any GroupWindowClient)?, invitationID: String, context: GroupInvitationContext? = nil,
         windowID: String? = nil) {
        self.client = client
        self.invitationID = invitationID
        self.invitationContext = context
        self.windowID = windowID
        displayName = GroupDisplayName.remembered
        // The home-screen copy only holds windows this iPhone is in (pruned
        // after every list load), so it answers before any request.
        alreadyMember = windowID.map { GroupWidgetCache.entry(windowID: $0) != nil } ?? false
    }

    var isAvailable: Bool { client != nil }

    /// The joined window's name for the widget guide: the invitation's own,
    /// else the home-screen copy's. Nil when neither is known (an older link).
    var placementWindowName: String? {
        if let name = invitationContext?.windowName, !name.isEmpty { return name }
        return windowID.flatMap { GroupWidgetCache.entry(windowID: $0)?.windowName }
    }

    var trimmedName: String {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 11/20: the same 80-byte limit as making or renaming a window, said
    /// before 「参加する」 rather than refused by the relay afterwards.
    var nameTooLong: Bool { !GroupDisplayName.fits(trimmedName) }
    var canApply: Bool { isAvailable && !trimmedName.isEmpty && !nameTooLong && !isWorking }

    var isPending: Bool {
        if case .pending = phase { return true }
        return false
    }

    func resume() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard let client else { return }
            do {
                if let saved = try await client.resumableJoin(invitationID: invitationID) {
                    displayName = saved.displayName; update(with: saved)
                }
            } catch is CancellationError {
            } catch { errorMessage = GroupWindowPresentation.message(for: error) }
        }
    }

    func apply() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard let client else {
                errorMessage = GroupWindowPresentation.message(for: GroupClientError.unavailable)
                return
            }
            guard canApply else { return }
            isWorking = true
            defer { isWorking = false }
            errorMessage = nil
            do {
                // 11/20: the person's own 参加: after a device was taken off, a fresh start first.
                _ = try await (client as? ProductionGroupWindowClient)?.startFreshAfterRevocation()
                let request = try await client.apply(
                    invitationID: invitationID,
                    displayName: trimmedName,
                    operationID: applyOperationID
                )
                GroupDisplayName.remember(trimmedName)
                update(with: request)
                Task { await GroupAdmissionService.shared.refresh(requestPermission: true) }
            } catch GroupInvitationError.alreadyMember {
                alreadyMember = true
            } catch {
                errorMessage = GroupWindowPresentation.message(for: error)
            }
        }
    }

    /// The 8-second check stays quiet; a pull to refresh says what failed
    /// (11/5: the red line came and went while waiting).
    func refresh(reportsFailure: Bool = false) async {
        // 1115s: a pull is the person's own read; the 8-second pass is automatic.
        if reportsFailure { await SharingPersonAction.run { await check(reportsFailure: true) } }
        else { await check(reportsFailure: false) }
    }

    private func check(reportsFailure: Bool) async {
        guard case let .pending(request) = phase, let client else { return }
        do {
            let latest = try await client.joinStatus(requestID: request.id)
            update(with: latest)
            // A quiet pass leaves the last result on screen unless the state moved on.
            if reportsFailure || !isPending { errorMessage = nil }
        } catch is CancellationError {
        } catch {
            // Keep waiting; the application is still on the relay.
            if reportsFailure { errorMessage = GroupWindowPresentation.message(for: error) }
        }
    }

    func cancel() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            guard case let .pending(request) = phase, let client, !isWorking else { return }
            isWorking = true
            defer { isWorking = false }
            do {
                try await client.cancel(requestID: request.id, operationID: UUID())
                phase = .cancelled
                if let windowID { GroupFirstPhotoMemory.forget(windowID: windowID) }
                errorMessage = nil
            } catch {
                errorMessage = GroupWindowPresentation.message(for: error)
            }
        }
    }

    private func update(with request: GroupJoinRequest) {
        switch request.state {
        case .pending: phase = .pending(request)
        case .approved:
            // Usage (11/7): only when this applying or waiting turns into a join, not on reopening.
            if isPending || isWorking { UsageCounter.shared.count(.madoJoined) }
            phase = .approved
        case .rejected: phase = .rejected
        case .expired: phase = .expired
        case .cancelled: phase = .cancelled
        }
        // 11/23: a first photo chosen while waiting is for this まど only.
        if [Phase.rejected, .expired, .cancelled].contains(phase), let windowID {
            GroupFirstPhotoMemory.forget(windowID: windowID)
        }
    }
}

struct GroupJoinView: View {
    @State private var confirmsCancel = false
    /// 「参加をやめる」 was confirmed, so that button says it is working (11/6).
    @State private var running: String?
    /// The keyboard goes away when 「参加する」 is pressed, so the progress shows (11/6).
    @FocusState private var typingName: Bool
    @ObservedObject var model: GroupJoinModel
    var onOpenWindow: (() -> Void)? = nil
    /// 11/14 (A2): the widget guide for the joined window, over this screen.
    @State private var showsWidgetGuide = false

    var body: some View {
        Form {
            switch model.phase {
            case .enteringName:
                nameSection
            case let .pending(request):
                pendingSection(request)
            case .approved:
                approvedSection
            case .rejected:
                resultSection(
                    NSLocalizedString("参加できませんでした。", comment: ""),
                    detail: NSLocalizedString("まどを作った人が、参加を見送りました。", comment: ""),
                    systemImage: "xmark.circle"
                )
            case .expired:
                resultSection(
                    GroupWindowPresentation.message(for: GroupClientError.invitationExpired),
                    detail: nil,
                    systemImage: "clock.badge.xmark"
                )
            case .cancelled:
                resultSection(
                    NSLocalizedString("参加をやめました。", comment: ""),
                    detail: NSLocalizedString("参加するときは、新しい招待リンクを送ってもらってください。", comment: ""),
                    systemImage: "arrow.uturn.backward.circle"
                )
            }
            if let message = model.errorMessage {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("group-join-error")
                }
            }
        }
        .navigationTitle("まどに参加")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsWidgetGuide) {
            if let windowName = model.placementWindowName {
                OfficialWindowWidgetGuide(displayName: windowName)
            }
        }
        .onChange(of: model.isWorking) { _, working in if !working { running = nil } }
        // 11/25: no swipe-down while 「参加する」 is being sent (see GroupJoinCloseButton).
        .interactiveDismissDisabled(model.isWorking)
        .task { await model.resume() }
        .task(id: model.isPending) {
            // Approval shows up by itself; nothing to press while waiting (M2).
            guard model.isPending else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                // 11/15 (1115q): automatic (unmarked), within this iPhone's call budget.
                await model.refresh()
            }
        }
        .refreshable { await model.refresh(reportsFailure: true) }
    }

    @ViewBuilder
    private var nameSection: some View {
        if let context = model.invitationContext {
            Section { Text(String(format: NSLocalizedString("%@から「%@」に招待されています", comment: ""), "\(GroupDisplayName.withSan(context.inviterName))", "\(context.windowName)")) }
        }
        if !model.isAvailable {
            Section {
                Label("いまのアプリでは参加できません", systemImage: "hourglass")
                    .font(.headline)
                    .accessibilityIdentifier("group-join-unavailable")
                Text("App Storeでアプリを最新にしてから、もう一度リンクを開いてください。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if model.alreadyMember {
            Section {
                Label("もうこのまどに入っています", systemImage: "checkmark.circle")
                    .font(.headline)
                    .accessibilityIdentifier("group-join-already-member")
                if let onOpenWindow {
                    Button("まどを開く") { onOpenWindow() }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("group-join-open-own-window")
                }
            }
        } else {
            applySection
        }
    }

    private var applySection: some View {
        Section {
            TextField("まどでの名前（例：みか・お父さん）", text: VisibleTextInput.binding($model.displayName))
                .focused($typingName)
                .disabled(model.isWorking)
                .accessibilityIdentifier("group-join-name")
            Button {
                typingName = false
                Task { await model.apply() }
            } label: {
                Group {
                    // While the relay takes the application, the button says so (11/6).
                    if model.isWorking {
                        WorkingLabel(title: NSLocalizedString("参加する", comment: ""), workingTitle: NSLocalizedString("参加しています…", comment: ""), working: true)
                    } else {
                        Label("参加する", systemImage: "person.badge.plus")
                    }
                }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canApply)
            .accessibilityIdentifier("group-join-apply")
        } header: {
            Text("あなたの名前")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.nameTooLong ? GroupDisplayName.tooLongMessage : NSLocalizedString("まどを作った人に、この名前が届きます。", comment: ""))
                    .foregroundStyle(model.nameTooLong ? .red : .secondary)
                GroupWindowStandardsAgreement(action: NSLocalizedString("参加する", comment: ""))
            }
        }
    }

    private func pendingSection(_ request: GroupJoinRequest) -> some View {
        Section {
            Label("参加の手続き中です", systemImage: "hourglass")
                .font(.headline)
                .accessibilityIdentifier("group-join-pending")
            // 11/24: what the wait is for. The inviter's iPhone lets the
            // person in, at the latest when the inviter opens the app.
            Text("招待した人がアプリを開くと、参加できます。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // 11/23: while waiting, the first photo can be chosen; it is
            // offered for sending once this まど opens as a member.
            if let windowID = model.windowID {
                GroupFirstPhotoChoiceRow(windowID: windowID)
            }
            if request.admissionPaused == true {
                Label("いまは一時的に参加できません。", systemImage: "pause.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("group-join-admission-paused")
            }
            Button(role: .destructive) { confirmsCancel = true } label: {
                WorkingLabel(title: NSLocalizedString("参加をやめる", comment: ""), workingTitle: NSLocalizedString("やめています…", comment: ""), working: running == "参加をやめる")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("group-join-cancel")
            .confirmationDialog("参加をやめますか？", isPresented: $confirmsCancel, titleVisibility: .visible) {
                Button("参加をやめる", role: .destructive) { running = "参加をやめる"; Task { await model.cancel() } }
            } message: { Text("もう一度参加するには、新しい招待リンクが要ります。") }
        }
    }

    private var approvedSection: some View {
        Section {
            Label("参加できました", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)
                .accessibilityIdentifier("group-join-approved")
            if let onOpenWindow {
                Button {
                    onOpenWindow()
                } label: {
                    Label("まどを開く", systemImage: "rectangle.on.rectangle")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("group-join-open-window")
            }
            // 11/14 (family journey A2): the second, quieter way on. The same
            // guide as のわのまど, with this window's name in its last line.
            if let windowName = model.placementWindowName, let windowID = model.windowID {
                Button {
                    GroupWidgetCache.offerForPlacement(windowID: windowID, windowName: windowName)
                    showsWidgetGuide = true
                } label: {
                    Label(GroupWindowPresentation.placeOnHomeScreenAction, systemImage: "square.grid.2x2")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("group-join-place-widget")
            }
        }
    }

    private func resultSection(_ title: String, detail: String?, systemImage: String) -> some View {
        Section {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .accessibilityIdentifier("group-join-result")
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Today's two-person window through the same boundary

/// Read-only view of the current two-person window as a group, so the
/// members screen exists before the relay does (1-5). Every change is
/// refused as unavailable; the pairing flow still owns connection changes.
/// Names are placeholders until the group roster carries display names.
struct LegacyPairingGroupWindowClient: GroupWindowClient {
    struct Snapshot: Equatable, Sendable {
        let windowID: String
        let name: String
        let myParticipantID: String
        let peerParticipantID: String?
        let isOwner: Bool
        let isClosed: Bool
    }

    let snapshot: Snapshot

    private var window: GroupWindow {
        var members = [
            GroupMember(
                id: snapshot.myParticipantID,
                personID: snapshot.myParticipantID,
                displayName: NSLocalizedString("自分", comment: ""),
                role: snapshot.isOwner ? .owner : .member,
                state: .active,
                devices: [GroupDevice(id: "this-iphone", displayName: NSLocalizedString("このiPhone", comment: ""), isThisDevice: true)]
            ),
        ]
        if let peer = snapshot.peerParticipantID {
            members.append(GroupMember(
                id: peer,
                personID: peer,
                displayName: NSLocalizedString("相手", comment: ""),
                role: snapshot.isOwner ? .member : .owner,
                state: .active,
                devices: [GroupDevice(id: "peer-iphone", displayName: "iPhone", isThisDevice: false)]
            ))
        }
        return GroupWindow(
            id: snapshot.windowID,
            name: snapshot.name,
            revision: 0,
            keyEpoch: 0,
            myParticipantID: snapshot.myParticipantID,
            myRole: snapshot.isOwner ? .owner : .member,
            state: snapshot.isClosed ? .closed : .active,
            members: members
        )
    }

    private func validate(_ id: String) throws {
        guard id == snapshot.windowID else { throw GroupClientError.notMember }
    }

    func windows() async throws -> [GroupWindow] { [window] }
    func window(id: String) async throws -> GroupWindow { try validate(id); return window }
    func createWindow(name: String, operationID: UUID) async throws -> GroupWindow {
        throw GroupClientError.unavailable
    }
    func createInvitation(windowID: String, operation: GroupOperation) async throws -> GroupInvitation {
        throw GroupClientError.unavailable
    }
    func revokeInvitation(id: String, windowID: String, operation: GroupOperation) async throws {
        throw GroupClientError.unavailable
    }
    func apply(invitationID: String, displayName: String, operationID: UUID) async throws -> GroupJoinRequest {
        throw GroupClientError.unavailable
    }
    func joinStatus(requestID: String) async throws -> GroupJoinRequest {
        throw GroupClientError.unavailable
    }
    func pendingRequests(windowID: String) async throws -> [GroupJoinRequest] {
        try validate(windowID)
        return []
    }
    func approve(requestID: String, windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        throw GroupClientError.unavailable
    }
    func reject(requestID: String, windowID: String, operation: GroupOperation) async throws {
        throw GroupClientError.unavailable
    }
    func cancel(requestID: String, operationID: UUID) async throws {
        throw GroupClientError.unavailable
    }
    func addDevice(participantID: String, windowID: String, displayName: String,
                   operation: GroupOperation) async throws -> GroupWindow {
        throw GroupClientError.unavailable
    }
    func removeMember(participantID: String, windowID: String,
                      operation: GroupOperation) async throws -> GroupWindow {
        throw GroupClientError.unavailable
    }
    func leave(windowID: String, operation: GroupOperation) async throws {
        throw GroupClientError.unavailable
    }
    func rotate(windowID: String, operation: GroupOperation) async throws -> GroupWindow {
        throw GroupClientError.unavailable
    }
    func photos(windowID: String) async throws -> [GroupPhoto] {
        try validate(windowID)
        return []
    }
    func setHeart(photoID: String, windowID: String, active: Bool,
                  operationID: UUID) async throws -> GroupPhoto {
        throw GroupClientError.unavailable
    }
}

/// The settings entry for today's window. Owns the model so the list is not
/// rebuilt while the parent settings screen re-renders.
struct LegacyWindowMembersScreen: View {
    @StateObject private var model: GroupWindowMembersModel

    init(snapshot: LegacyPairingGroupWindowClient.Snapshot) {
        _model = StateObject(wrappedValue: GroupWindowMembersModel(
            client: LegacyPairingGroupWindowClient(snapshot: snapshot),
            windowID: snapshot.windowID
        ))
    }

    var body: some View {
        GroupWindowMembersView(model: model, capabilities: .readOnly)
    }
}

// MARK: - Joining with a copied invitation (12/27)

/// 12/27: someone invited before installing copies the invitation on its web
/// page, installs, and joins with one tap, instead of going back to the
/// message to open the link again. The clipboard is only asked whether it
/// probably holds a link (that shows no system notice). Its content is read
/// only when the person presses the system's paste button. The link goes to
/// the same inbox as an opened link, and is never logged or saved
/// (`InvitationPaste`, beside the link's own checks).
/// Whether the paste row is offered. Refreshed when the app becomes active.
@MainActor
final class InvitationClipboard: ObservableObject {
    static let shared = InvitationClipboard()
    @Published fileprivate(set) var mayHoldLink = false

    func refresh() async {
        guard GroupWindowClientProvider.ui != nil else { return }
        let wanted: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [\.probableWebURL]
        let found = try? await UIPasteboard.general.detectedPatterns(for: wanted)
        mayHoldLink = found?.isEmpty == false
    }
}

/// Nothing at all unless the clipboard probably holds a link.
struct InvitationPasteRow: View {
    @ObservedObject private var clipboard = InvitationClipboard.shared
    @State private var notFound = false

    var body: some View {
        if clipboard.mayHoldLink {
            VStack(spacing: 8) {
                Text("招待リンクをコピーしてある方は、ペーストで参加できます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                PasteButton(payloadType: String.self) { strings in
                    let link = strings.lazy.compactMap { InvitationPaste.invitation(in: $0) }.first
                    Task { @MainActor in
                        guard let link else { notFound = true; return }
                        notFound = false
                        clipboard.mayHoldLink = false
                        GroupInvitationInbox.shared.receive(link)
                    }
                }
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("invitation-paste")
                if notFound {
                    Text("コピーした内容に、招待リンクが見つかりませんでした。届いたリンクをもう一度開いてください。")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("invitation-paste-not-found")
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Opening an invitation link

/// The invitation link that was opened, held in memory only, until the join
/// sheet consumes or closes it. Nothing here persists or logs the link.
@MainActor
final class GroupInvitationInbox: ObservableObject {
    static let shared = GroupInvitationInbox()

    @Published private(set) var pending: GroupInvitationLink?
    /// Closed in the まど tab: kept, but not shown again by itself.
    @Published private(set) var isSetAside = false
    /// Its join waits for approval: the まど tab offers it again.
    @Published private(set) var isWaiting = false

    func receive(_ link: GroupInvitationLink) {
        pending = link
        isSetAside = false
        isWaiting = false
    }

    func discard() {
        pending = nil
        isSetAside = false
        isWaiting = false
    }

    func setAside() { isSetAside = pending != nil }
    func markWaiting() { isWaiting = pending != nil }
    func reopen() { isSetAside = false }
}

/// Where the group screens get their client. The production adapter exists
/// only in builds that turn group windows on (`GroupWindowsEnabled` = YES, the
/// media-staging release mode, and a reviewed sharing endpoint); every other
/// build has none, and the join screen says applying is not available yet.
enum GroupWindowClientProvider {
    /// Fixed in the staging rollout plan (10/20). Changing it starts a new
    /// identity, so it never follows build numbers; production uses another.
    static var namespace: String {
        SharingAPIConfiguration.current.releaseMode == "production"
            ? "jp.nekowidget.app.group-v3.production" : "jp.nekowidget.app.group-v3.staging"
    }

    static let production: ProductionGroupWindowClient? = {
        let configuration = SharingAPIConfiguration.current
        guard (Bundle.main.object(forInfoDictionaryKey: "GroupWindowsEnabled") as? String) == "YES",
              configuration.isGroupRuntimeAvailable,
              let endpoint = configuration.baseURL
        else { return nil }
        return try? ProductionGroupWindowClient(endpoint: endpoint, namespace: namespace,
            recoveryEnabled: SharingAPIConfiguration.groupRecoveryRuntimeEnabled)
    }()

    /// What the まど tab and the photo screens use: the production adapter, or
    /// in DEBUG the screen fixture (`--group-window-screens-fixture`).
    static var ui: (any GroupWindowMediaClient)? {
#if DEBUG
        if GroupWindowUIFixture.showsScreens { return GroupWindowScreenFixture.shared }
#endif
        return production
    }

    /// The on-device sensitive-content check the window screens use.
    static var moderation: any MomentModerating {
#if DEBUG
        if GroupWindowUIFixture.showsScreens { return GroupWindowFixtureModeration() }
#endif
        return MomentModerationService()
    }

    /// The client and invitation ID for an opened link. The production path
    /// hands the link to the adapter, which keeps its key out of this file.
    static func joinClient(
        for invitation: GroupInvitationLink
    ) async -> (client: any GroupWindowClient, invitationID: String)? {
#if DEBUG
        if GroupWindowUIFixture.isRequested {
            return (
                GroupWindowFixture(
                    scenario: GroupWindowUIFixture.scenario,
                    now: GroupWindowUIFixture.fixtureNow
                ),
                invitation.invitationID
            )
        }
#endif
        guard let production, let url = invitation.url,
              let invitationID = try? await production.stageInvitation(url: url)
        else { return nil }
        return (production, invitationID)
    }
}

/// Presented by the まど tab when an invitation link was opened.
struct GroupInvitationJoinSheet: View {
    let invitation: GroupInvitationLink
    @Environment(\.dismiss) private var dismiss
    @State private var model: GroupJoinModel?
    @State private var openedWindow = false

    init(invitation: GroupInvitationLink) {
        self.invitation = invitation
    }

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    GroupJoinView(model: model, onOpenWindow: {
                        // Joined: not offered again, and the rebuilt まど tab
                        // does not show this sheet a second time.
                        openedWindow = true
                        GroupInvitationInbox.shared.discard()
                        // The group list in the まど tab opens it once this iPhone is a member.
                        GroupWindowOpenInbox.shared.open(windowID: invitation.windowID)
                        dismiss()
                    })
                } else {
                    ProgressView("招待を開いています…")
                }
            }
                .task {
                    guard model == nil else { return }
                    if let joined = await GroupWindowClientProvider.joinClient(for: invitation) {
                        model = GroupJoinModel(client: joined.client, invitationID: joined.invitationID, context: invitation.context,
                                               windowID: invitation.windowID)
                    } else {
                        model = GroupJoinModel(client: nil, invitationID: invitation.invitationID)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        GroupJoinCloseButton(model: model) { dismiss() }
                    }
                }
        }
        .onDisappear { settleInvitation() }
    }

    /// A used invitation is not offered again. Joined and closed with 「閉じる」:
    /// the まど tab still opens the window. Waiting: it stays, and the まど tab
    /// offers it again.
    private func settleInvitation() {
        // Another link opened while this sheet was up now holds the inbox:
        // settling this one must not clear or relabel that one (11/6).
        let inbox = GroupInvitationInbox.shared
        let isCurrent = inbox.pending?.id == invitation.id
        switch model?.phase {
        case .approved?:
            if !openedWindow, GroupWindowOpenInbox.shared.pendingWindowID == nil {
                GroupWindowOpenInbox.shared.open(windowID: invitation.windowID)
            }
            if isCurrent { inbox.discard() }
        case .rejected?, .expired?, .cancelled?:
            if isCurrent { inbox.discard() }
        case .pending?:
            if isCurrent { inbox.markWaiting() }
        default:
            // Closed in the まど tab before applying: not offered again. The
            // first-run guide keeps it for the まど tab (AppRootView).
            if isCurrent, inbox.isSetAside { inbox.discard() }
        }
    }
}

/// 11/25: 「閉じる」 waits while 「参加する」 is being sent. Closed mid-send,
/// the sheet settled as "not applied yet" and dropped the invitation while
/// the relay already had the request.
private struct GroupJoinCloseButton: View {
    let model: GroupJoinModel?
    let close: () -> Void

    var body: some View {
        if let model {
            Observed(model: model, close: close)
        } else {
            Button("閉じる", action: close).accessibilityIdentifier("group-join-close")
        }
    }

    private struct Observed: View {
        @ObservedObject var model: GroupJoinModel
        let close: () -> Void
        var body: some View {
            Button("閉じる", action: close)
                .disabled(model.isWorking)
                .accessibilityIdentifier("group-join-close")
        }
    }
}

// MARK: - DEBUG fixture entry

#if DEBUG
/// Launch-argument entry for building these screens before the relay exists.
/// `--group-window-ui-fixture` shows the member/invitation screen; add
/// `--group-window-join` for the applicant's screen, and
/// `--group-window-scenario=<normal|fivePeople|sixPeople|threeDevices|offline|conflict|expiredInvitation|rotationPending>`
/// to pick the fixture state. Nothing here reaches a server or stored keys.
enum GroupWindowUIFixture {
    static var isRequested: Bool {
        CommandLine.arguments.contains("--group-window-ui-fixture")
    }

    static var showsJoin: Bool {
        CommandLine.arguments.contains("--group-window-join")
    }

    /// The まど tab and window screens on the screen fixture.
    static var showsScreens: Bool {
        CommandLine.arguments.contains("--group-window-screens-fixture")
    }

    /// 11/25: the send confirmation frozen at 「届けています…」.
    static var showsSendingSheet: Bool {
        CommandLine.arguments.contains("--group-window-screens-sending-sheet")
    }

    /// 11/26: the same send confirmation before 「届ける」 (ひとこと empty and
    /// editable), for the in-between screen check. Sent only to the fixture.
    static var showsSendSheet: Bool {
        CommandLine.arguments.contains("--group-window-screens-send-sheet")
    }

    static var showsFailedDelivery: Bool {
        CommandLine.arguments.contains("--group-window-screens-failed-send")
    }

    /// Same instant the fixture uses, so expiry labels stay deterministic.
    static let fixtureNow = Date(timeIntervalSince1970: 1_792_454_400)

    /// `--group-window-delivery=paused` (creator's view) or `pausedMember`;
    /// 12/26: `firstPhoto` and `firstPhotoMember`, before a first window's
    /// first photo.
    static func applyDelivery(_ window: GroupWindow) -> GroupWindow {
        let prefix = "--group-window-delivery="
        let raw = CommandLine.arguments
            .first { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        guard let raw, ["paused", "pausedMember", "firstPhoto", "firstPhotoMember"].contains(raw) else { return window }
        let owner = window.members.first { $0.role == .owner }
        let viewer = raw.hasSuffix("Member")
            ? window.members.first { $0.role != .owner } ?? owner
            : owner
        var result = GroupWindow(
            id: window.id,
            name: window.name,
            revision: window.revision,
            keyEpoch: window.keyEpoch,
            myParticipantID: viewer?.id ?? window.myParticipantID,
            myRole: viewer?.role ?? window.myRole,
            state: window.state,
            members: window.members,
            deliveryStatus: .paused,
            deliveryReason: .ownerPlusRequired,
            ownerParticipantID: owner?.id
        )
        if raw.hasPrefix("firstPhoto") { result.firstPhotoAvailable = true }
        return result
    }

    static var scenario: GroupWindowFixture.Scenario {
        let prefix = "--group-window-scenario="
        let raw = CommandLine.arguments
            .first { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
        switch raw {
        case "fivePeople": return .fivePeople
        case "sixPeople": return .sixPeople
        case "threeDevices": return .threeDevices
        case "offline": return .offline
        case "conflict": return .conflict
        case "expiredInvitation": return .expiredInvitation
        case "rotationPending": return .rotationPending
        default: return .normal
        }
    }
}

struct GroupWindowUIFixtureRoot: View {
    @StateObject private var membersModel = GroupWindowMembersModel(
        client: GroupWindowFixture(
            scenario: GroupWindowUIFixture.scenario,
            now: GroupWindowUIFixture.fixtureNow
        ),
        windowID: "fixture-window",
        now: { GroupWindowUIFixture.fixtureNow },
        transform: GroupWindowUIFixture.applyDelivery
    )
    @StateObject private var joinModel = GroupJoinModel(
        client: GroupWindowFixture(
            scenario: GroupWindowUIFixture.scenario,
            now: GroupWindowUIFixture.fixtureNow
        ),
        invitationID: "fixture-invite"
    )

    var body: some View {
        if GroupWindowUIFixture.showsJoin {
            GroupJoinView(model: joinModel, onOpenWindow: {})
        } else {
            GroupWindowMembersView(model: membersModel)
        }
    }
}
#endif
