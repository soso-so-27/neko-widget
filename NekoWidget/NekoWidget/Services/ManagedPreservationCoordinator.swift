import Foundation
import AuthenticationServices
import Combine

/// The same export transaction is used by the screen and the runtime boundary check.
enum ManagedPreservationExport {
    typealias Reauthenticate = @MainActor @Sendable (ManagedPreservationClient.SessionCheckpoint) async throws -> ManagedPreservationClient.SessionCheckpoint

    /// One explicit export owns this state. A replacement is accepted only after
    /// visible user authentication, same-owner validation and a fresh inventory fence.
    private actor ExportSession {
        let client: ManagedPreservationClient
        let reauthenticate: Reauthenticate?
        var checkpoint: ManagedPreservationClient.SessionCheckpoint
        var generation: Int?
        init(client: ManagedPreservationClient, checkpoint: ManagedPreservationClient.SessionCheckpoint,
             reauthenticate: Reauthenticate?) {
            self.client = client; self.checkpoint = checkpoint; self.reauthenticate = reauthenticate
        }
        func bind(_ value: Int) { generation = value }
        func requireCurrent() async throws { try await client.requireSessionCheckpoint(checkpoint) }
        func atCompleteBoundary() async throws {
            try Task.checkCancellation()
            // Leave room for a 120-second page and one bounded 60-second wait.
            if try await client.exportNeedsReauthentication(checkpoint, minimumLifetime: 210),
               let reauthenticate {
                let previous = checkpoint
                let replacement = try await reauthenticate(previous)
                try Task.checkCancellation()
                try await client.requireExportReplacement(replacement, for: previous)
                if let generation {
                    let current = try await client.list(forExport: true)
                    try await client.requireSessionCheckpoint(replacement)
                    guard current.generation == generation else { throw ManagedPreservationError.conflict }
                }
                checkpoint = replacement
            }
            try await requireCurrent()
        }
        func finalCheck(validate: ManagedPreservationCoordinator.ExportValidation? = nil) async throws {
            try await atCompleteBoundary()
            guard let generation else { throw ManagedPreservationError.invalidResponse }
            if let validate { try await validate() }
            try await requireCurrent()
            let current = try await client.list(forExport: true)
            try await requireCurrent()
            guard current.generation == generation else { throw ManagedPreservationError.conflict }
            if let validate { try await validate() }
            try await requireCurrent()
        }
    }

    private actor CompletedExport {
        var session: ExportSession?
        func set(_ value: ExportSession) { session = value }
        func verify(validate: @escaping ManagedPreservationCoordinator.ExportValidation) async throws {
            if let session { try await session.finalCheck(validate: validate) }
            else { try await validate() }
        }
    }

    @MainActor static func prepare(_ snapshot: ManagedPreservationExportSnapshot,
                                  using exporter: RecordExportController,
                                  validate: @escaping ManagedPreservationCoordinator.ExportValidation) {
        exporter.prepare(build: { try archive(snapshot) }, verify: validate)
    }

    static func archive(_ snapshot: ManagedPreservationExportSnapshot) throws -> PhotoMemoryNoteExportPayload {
        let document = try snapshot.document.validated()
        guard (document.photoFile != nil) == (snapshot.jpegData != nil) else {
            throw ManagedPreservationError.invalidRecord
        }
        return try PhotoMemoryNoteExporter.createArchive(text: document.text,
            capturedAt: document.capturedAt, writtenAt: document.writtenAt,
            updatedAt: document.updatedAt, catNames: document.catNames, jpegData: snapshot.jpegData, weight: document.weight,
            toolBackupJSON: try document.toolBackup.map { try JSONEncoder().encode($0) })
    }

    @MainActor static func prepareAll(client: ManagedPreservationClient,
                                      using exporter: RecordExportController,
                                      validate: @escaping ManagedPreservationCoordinator.ExportValidation,
                                      reauthenticate: Reauthenticate? = nil,
                                      progress: @escaping @Sendable (Int, Int) async -> Void,
                                      phase: @escaping @Sendable (PreservationExportPhase) async -> Void = { _ in }) {
        let completed = CompletedExport()
        // 1115v-4: the person's own export, wherever the exporter runs it.
        exporter.prepare(build: {
            try await PreservationBulkRead.run {
                let (payload, session) = try await archiveAll(client: client, reauthenticate: reauthenticate, progress: progress, phase: phase)
                await completed.set(session)
                return payload
            }
        }, verify: {
            // The first invocation precedes construction. Later verification may
            // pause for explicit authentication before checking the view's owner.
            try await PreservationBulkRead.run { try await completed.verify(validate: validate) }
        })
    }

    private static func archiveAll(client: ManagedPreservationClient,
                                   reauthenticate: Reauthenticate?,
                                   progress: @escaping @Sendable (Int, Int) async -> Void,
                                   phase: @escaping @Sendable (PreservationExportPhase) async -> Void)
        async throws -> (PhotoMemoryNoteExportPayload, ExportSession) {
        let session = ExportSession(client: client, checkpoint: try await client.captureSessionCheckpoint(),
                                    reauthenticate: reauthenticate)
        try await session.atCompleteBoundary()
        // A flat-list fallback omits v4 fragments and cannot guarantee a complete export.
        let expectedHead = try await client.automaticRecordHeadID()
        let first = try await client.exportPage()
        await session.bind(first.generation)
        let pages = ExportPages(client: client, session: session, first: first)
        var payload: PhotoMemoryNoteExportPayload?
        do {
            try await session.requireCurrent()
            let result = try await ReadablePreservationExport.build(count: first.totalRecords, expectedHead: expectedHead,
                fetch: { index in try await pages.next(index) }, progress: progress,
                validateContents: { index, directory in try await ToolBackupValidation.validate(index, at: directory) },
                renderContents: { tool, data, photos in
                    if tool == "FamilyNotebook" {
                        return try FamilyNotebookReadableText.render(FamilyNotebookBackup.decode(data).copies.map(\.snapshot))
                    }
                    return try ReadablePreservationText.render(data, title: ReadablePreservationText.title(tool), photoPaths: photos)
                }, phase: phase)
            payload = result
            try await pages.finish()
            try await session.requireCurrent()
            try await session.finalCheck()
            return (result, session)
        } catch {
            // Remove both incomplete page and archive, even if either removal fails.
            var pending = (error as? PhotoMemoryNoteExportCleanupPending)?.payloads ?? []
            do { try await pages.cleanup() }
            catch let failure as PhotoMemoryNoteExportCleanupPending { pending += failure.payloads }
            if let payload {
                do { try payload.cleanup() }
                catch { pending.append(payload) }
            }
            if let first = pending.first {
                throw PhotoMemoryNoteExportCleanupPending(payload: first, additionalPayloads: Array(pending.dropFirst()))
            }
            throw error
        }
    }

    private actor ExportPages {
        let client: ManagedPreservationClient
        let session: ExportSession
        let generation: Int
        let totalRecords: Int
        var page: ManagedPreservationExportPageFile
        var completed = 0
        init(client: ManagedPreservationClient, session: ExportSession,
             first: ManagedPreservationExportPageFile) {
            self.client = client; self.session = session; self.page = first
            self.generation = first.generation; self.totalRecords = first.totalRecords
        }
        func next(_ index: Int) async throws -> ManagedPreservationExportSnapshot {
            guard index == completed, completed < totalRecords else { throw ManagedPreservationError.invalidResponse }
            try await session.requireCurrent()
            var data = try page.nextRecordData()
            if data == nil {
                guard let cursor = try page.nextCursor() else { throw ManagedPreservationError.invalidResponse }
                try page.cleanup()
                try await session.atCompleteBoundary()
                page = try await client.exportPage(after: cursor, generation: generation)
                guard page.generation == generation, page.totalRecords == totalRecords else {
                    throw ManagedPreservationError.conflict
                }
                data = try page.nextRecordData()
            }
            guard let data else { throw ManagedPreservationError.invalidResponse }
            let snapshot = try await client.decodeExportRecord(data)
            try await session.requireCurrent()
            _ = try snapshot.document.validated()
            completed += 1
            return snapshot
        }
        func finish() async throws {
            try await session.requireCurrent()
            guard completed == totalRecords, try page.nextRecordData() == nil, try page.nextCursor() == nil else {
                throw ManagedPreservationError.invalidResponse
            }
            try page.cleanup()
        }
        func cleanup() throws { try page.cleanup() }
    }

    private static func archiveAllLegacy(client: ManagedPreservationClient,
                                         progress: @escaping @Sendable (Int, Int) async -> Void)
        async throws -> (PhotoMemoryNoteExportPayload, Int, ManagedPreservationClient.SessionCheckpoint) {
        let session = try await client.captureSessionCheckpoint()
        var listing: [ManagedPreservationRecord] = []
        var seen: Set<UUID> = []
        var cursor: String?
        var generation: Int?
        var previousID: String?
        repeat {
            try Task.checkCancellation()
            try await client.requireSessionCheckpoint(session)
            let page = try await client.list(after: cursor)
            try await client.requireSessionCheckpoint(session)
            if let generation, page.generation != generation { throw ManagedPreservationError.conflict }
            generation = page.generation
            guard !page.items.isEmpty || page.nextCursor == nil else {
                throw ManagedPreservationError.invalidResponse
            }
            for record in page.items {
                let identifier = record.id.uuidString.lowercased()
                if let previousID, identifier <= previousID {
                    throw ManagedPreservationError.invalidResponse
                }
                guard seen.insert(record.id).inserted else {
                    throw ManagedPreservationError.invalidResponse
                }
                previousID = identifier
                listing.append(record)
            }
            if let next = page.nextCursor,
               next.lowercased() != page.items.last?.id.uuidString.lowercased() {
                throw ManagedPreservationError.invalidResponse
            }
            cursor = page.nextCursor
        } while cursor != nil
        guard let generation else { throw ManagedPreservationError.invalidResponse }
        let records = listing
        let payload = try await PhotoMemoryNoteExporter.createBulkArchive(
            recordCount: records.count, fetch: { index in
                let listed = records[index]
                try await client.requireSessionCheckpoint(session)
                let snapshot = try await client.detail(listed.id)
                try await client.requireSessionCheckpoint(session)
                guard snapshot.record.revision == listed.revision,
                      snapshot.document == listed.document else {
                    throw ManagedPreservationError.conflict
                }
                let document = try snapshot.document.validated()
                return PhotoMemoryNoteBulkEntry(recordID: listed.id, revision: listed.revision,
                    text: document.text, capturedAt: document.capturedAt,
                    writtenAt: document.writtenAt, updatedAt: document.updatedAt,
                    catNames: document.catNames, jpegData: snapshot.jpegData, weight: document.weight,
                    toolBackupJSON: try document.toolBackup.map { try JSONEncoder().encode($0) })
            }, progress: progress)
        do {
            try Task.checkCancellation()
            try await client.requireSessionCheckpoint(session)
            let current = try await client.list()
            try await client.requireSessionCheckpoint(session)
            guard current.generation == generation else { throw ManagedPreservationError.conflict }
            return (payload, generation, session)
        } catch {
            do { try payload.cleanup() }
            catch { throw PhotoMemoryNoteExportCleanupPending(payload: payload) }
            throw error
        }
    }
}

/// One bounded read retry; cancellation and identity failures are never hidden.
enum PreservationOpeningCheck {
    @MainActor static func read<T>(observingOnly: Bool,
        pause: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) },
        operation: () async throws -> T) async throws -> T {
        do { return try await operation() }
        catch {
            guard observingOnly, (error as? ManagedPreservationError) == .unavailable else { throw error }
            try Task.checkCancellation()
            try await pause()
            try Task.checkCancellation()
            return try await operation()
        }
    }
}

/// Owns only this screen's state. Does not enroll PhotoKit, local notes, CloudKit
/// or shared windows, and never treats a purchase/account ID as preservation identity.
@MainActor
final class ManagedPreservationCoordinator: ObservableObject {
    enum CopyState: Equatable {
        case deviceOnly, saving, stored, failed, needsConfirmation, checking

        var title: String {
            switch self {
            case .deviceOnly: NSLocalizedString("このiPhoneだけ", comment: "")
            case .saving: NSLocalizedString("保存中…", comment: "")
            case .stored: NSLocalizedString("保存済み", comment: "")
            case .failed: NSLocalizedString("保存できませんでした", comment: "")
            case .needsConfirmation: NSLocalizedString("保存できたか確かめてください", comment: "")
            case .checking: NSLocalizedString("保存できたか確かめています…", comment: "")
            }
        }
    }
    typealias ExportValidation = @MainActor () async throws -> Void
    typealias ExportHandler = @MainActor (ManagedPreservationExportSnapshot, @escaping ExportValidation) async throws -> Void

    enum Purpose { case archive, account }

    let isEnabled: Bool
    let canExport: Bool
    @Published private(set) var isSignedIn = false
    @Published private(set) var isBusy = false
    @Published private(set) var accountDeletionState: ManagedPreservationSessionStore.DeletionReceipt.State?
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var preparedSignIn: ManagedPreservationChallenge?
    @Published private(set) var records: [ManagedPreservationRecord] = []
    @Published private(set) var selected: ManagedPreservationExportSnapshot?
    @Published private(set) var hasMore = false
    @Published private(set) var copyState: CopyState = .deviceOnly
    var draftWasSaved: Bool { copyState == .stored }
    @Published private(set) var pendingMemoDrafts: [ManagedPreservationSessionStore.PendingMemo] = []
    @Published private(set) var draftRecoveryWarning: String?
    @Published private(set) var hasUnsecuredMemo = false
    @Published private(set) var membership: ManagedPreservationMembership?
    @Published private(set) var membershipMessage: String?
    @Published private(set) var membershipLoading = false
    /// While 「購入を復元」 runs. A Plus check in progress never disables it.
    @Published private(set) var membershipRestoring = false
    @Published private(set) var saveFailureCode: String?
    @Published private(set) var saveFailureMessage: String?
    @Published private(set) var noticeContact: ManagedPreservationNoticeContact?
    @Published private(set) var retention: ManagedPreservationRetention?
    @Published private(set) var usage: ManagedPreservationUsage?
    @Published private(set) var usageLoading = false
    @Published private(set) var usageMessage: String?
    @Published private(set) var exportProgress: (completed: Int, total: Int)?
    @Published private(set) var exportPhase: PreservationExportPhase = .reading
    @Published private(set) var exportAuthenticationNeeded = false
    @Published private(set) var preparedExportSignIn: ManagedPreservationChallenge?
    @Published var consentToNewSave = false
    @Published var consentToToolBackup = false
    @Published private(set) var toolBackupProgress: String?
    @Published private(set) var restoredToolBackup: ToolBackupFiles.Saved?
    @Published private(set) var pendingToolBackupDate: Date?
    @Published private(set) var pendingToolDeletions: [ToolBackupFiles.Saved] = []
    @Published var editedText = ""

    let draft: ManagedPreservationDraft?
    private let toolBackupSource: UUID?
    private let client: ManagedPreservationClient
    private let purpose: Purpose
    private let onExport: ExportHandler?
    private let draftStore: ManagedPreservationSessionStore
    private var task: Task<Void, Never>?
    private var usageTask: Task<Void, Never>?
    private var usageRequestID = UUID()
    private var membershipTask: Task<Void, Never>?
    private var membershipRequestID = UUID()
    private var viewEpoch = UUID()
    private var nextCursor: String?
    private var listingGeneration: Int?
    private var authenticatedOwnerID: String?
    private var editingDraftID = UUID()
    // Fallback only when Keychain is locked/unavailable. Never published for another owner.
    private var volatileDrafts: [UUID: ManagedPreservationSessionStore.PendingMemo] = [:]
    private var unsecuredMemoIDs: Set<UUID> = []
    private var copyStates: [String: CopyState] = [:]
    private struct ExportRenewal {
        let id: UUID
        let ticket: UUID
        let checkpoint: ManagedPreservationClient.SessionCheckpoint
        let continuation: CheckedContinuation<ManagedPreservationClient.SessionCheckpoint, Error>
    }
    private var exportRenewal: ExportRenewal?

    private func setCopyState(_ state: CopyState, owner: String) {
        copyStates[owner] = state
        if authenticatedOwnerID == owner { copyState = state }
    }

    init(configuration: ManagedPreservationConfiguration = .current,
         draft: ManagedPreservationDraft? = nil, onExport: ExportHandler? = nil,
         client injectedClient: ManagedPreservationClient? = nil, toolBackupSource: UUID? = nil,
         purpose: Purpose = .archive) {
        self.purpose = purpose
        self.toolBackupSource = toolBackupSource
        isEnabled = configuration.isEnabled
        client = injectedClient ?? ManagedPreservationClient(configuration: configuration)
        draftStore = ManagedPreservationSessionStore(origin: configuration.origin?.absoluteString ?? "disabled")
        self.draft = draft; self.onExport = onExport; canExport = onExport != nil
    }

    func start(observingOnly: Bool = false) {
        guard isEnabled else { return }
        run(authenticatedOperation: false) { ticket in
            self.clearAccountPresentation()
            self.accountDeletionState = try await self.client.savedDeletionState()
            if self.accountDeletionState != nil {
                if self.accountDeletionState != .completed && self.accountDeletionState != .requestedElsewhere {
                    do { self.accountDeletionState = try await self.client.checkAccountDeletion() }
                    catch ManagedPreservationError.deletionNotReceived {
                        try await self.client.reloadSessionFromSecureStorage()
                        self.isSignedIn = try await self.client.hasSession()
                        if !self.isSignedIn { self.preparedSignIn = try await self.client.prepareSignIn() }
                        throw ManagedPreservationError.deletionNotReceived
                    }
                }
                // 11/24 (D4): 自動保存 does not keep saying 「消しています」 after
                // the deletion finished; the finished record is cleared here and
                // the screen goes on as signed out. The deleting screen still
                // shows 「消しました」 until its own 「閉じる」.
                guard self.purpose == .account, self.accountDeletionState == .completed else { return }
                try await self.client.dismissCompletedDeletion()
                try self.check(ticket)
                self.accountDeletionState = nil
            }
            // A launch-time renewal may finish between the two observations.
            // Re-read only: opening settings must never rotate a save's credential.
            let authenticated = try await PreservationOpeningCheck.read(observingOnly: observingOnly) {
                try self.check(ticket)
                try await self.client.reloadSessionFromSecureStorage()
                let available: Bool
                // 11/21: expired access is renewed quietly (no false 「通信できませんでした」).
                if observingOnly { available = try await self.client.observeSessionRenewingExpired() }
                else { available = try await self.client.prepareSessionIfAvailable() }
                try self.check(ticket)
                if available { try await self.loadPresentation(ticket) }
                return available
            }
            self.isSignedIn = authenticated
            if !authenticated {
                let challenge = try await self.client.prepareSignIn()
                try self.check(ticket)
                self.preparedSignIn = challenge
            }
        }
    }

    func prepareSignIn() {
        guard isEnabled, !isBusy else { return }
        // Remove the old Apple request before awaiting a replacement challenge.
        preparedSignIn = nil
        run(authenticatedOperation: false) { ticket in
            try await self.client.reloadSessionFromSecureStorage()
            let challenge = try await self.client.prepareSignIn()
            try self.check(ticket)
            self.preparedSignIn = challenge
        }
    }

    func completeSignIn(_ result: Result<ASAuthorization, Error>) {
        guard preparedSignIn != nil, !isBusy else { return }
        preparedSignIn = nil
        run(authenticatedOperation: false) { ticket in
            switch result {
            case .success(let authorization):
                guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
                      let token = apple.identityToken, let code = apple.authorizationCode else {
                    await self.client.cancelSignIn()
                    throw ManagedPreservationError.authenticationStepFailed(.credential)
                }
                try await self.client.finishSignIn(state: apple.state, identityToken: token, authorizationCode: code,
                                                   appleUserID: apple.user)
                try self.check(ticket)
                self.isSignedIn = true
                self.consentToNewSave = false
                self.membership = nil; self.membershipMessage = nil; self.linkFailure = nil
                self.noticeContact = nil
                self.retention = nil
                try await self.loadPresentation(ticket)
            case .failure(let error):
                await self.client.cancelSignIn()
                if (error as? ASAuthorizationError)?.code == .canceled {
                    self.statusMessage = NSLocalizedString("サインインをキャンセルしました。写真やメモは送られていません。", comment: "")
                    return
                }
                if let appleError = error as? ASAuthorizationError {
                    // Only a bounded system code, never the error's message or userInfo.
                    let code = appleError.code.rawValue
                    throw ManagedPreservationError.appleAuthorizationFailed((1000...1006).contains(code) ? code : 1099)
                }
                throw ManagedPreservationError.authenticationStepFailed(.appleResponse)
            }
        }
    }

    func signOut() {
        cancelCurrentWork()
        clearAccountPresentation()
        run { ticket in
            // 11/21: automatic saving cannot go on signed out; it turns off
            // (records stay) and starts again from 「保存を始める」 after sign-in.
            // The sign-in on this iPhone is gone even when telling the server fails.
            do { try await self.client.signOut() }
            catch {
                if (try? await self.client.hasSession()) != true {
                    NotificationCenter.default.post(name: .appRecordAccountEnded, object: nil)
                }
                throw error
            }
            NotificationCenter.default.post(name: .appRecordAccountEnded, object: nil)
            try self.check(ticket)
            self.statusMessage = NSLocalizedString("サインアウトしました。保存した記録は消えていません。", comment: "")
        }
    }

    func appleAuthorizationDidChange() {
        let ticket = viewEpoch
        Task { [weak self] in
            guard let self else { return }
            do {
                guard try await self.client.appleAuthorizationDidChange(), self.viewEpoch == ticket else { return }
                self.cancelCurrentWork(); self.clearAccountPresentation()
            } catch { /* Unknown status or a newer login is preserved. */ }
        }
    }

    func deleteServiceAccount() {
        guard !isBusy, !hasUnsecuredMemo else { return }
        run { ticket in
            do {
                try await self.client.requestAccountDeletion()
                NotificationCenter.default.post(name: .appRecordAccountEnded, object: nil)
                // 12/31: the 猫おみくじ slips kept on this iPhone go with it.
                OmikujiSlipRemoval.removeAll()
                try self.check(ticket)
                self.clearAccountPresentation()
                self.accountDeletionState = try await self.client.savedDeletionState()
            } catch {
                self.accountDeletionState = try? await self.client.savedDeletionState()
                throw error
            }
        }
    }

    func checkAccountDeletion() {
        run(authenticatedOperation: false) { ticket in
            let state = try await self.client.checkAccountDeletion()
            try self.check(ticket)
            self.clearAccountPresentation()
            self.accountDeletionState = state
        }
    }

    func dismissCompletedDeletion() {
        run(authenticatedOperation: false) { ticket in
            try await self.client.dismissCompletedDeletion()
            try self.check(ticket)
            self.accountDeletionState = nil
            self.preparedSignIn = try await self.client.prepareSignIn()
        }
    }

    func refresh() {
        run { ticket in try await self.loadPresentation(ticket) }
    }

    func refreshUsage() {
        guard isSignedIn, let owner = authenticatedOwnerID else { return }
        loadUsage(viewEpoch, owner: owner)
    }

    /// Eligibility is read-only and independent of listing/export. Linking is
    /// still an explicit, separately consented operation.
    func checkMembership() {
        guard isSignedIn, !isBusy, let owner = authenticatedOwnerID else { return }
        loadMembership(viewEpoch, owner: owner)
    }

    /// The one 「購入を復元」 (11/5): the purchase re-check and the App Store
    /// restore, then this screen's Plus check. A result other than Plus stays
    /// on screen until the next action.
    func restoreMembership() {
        guard isSignedIn, !membershipRestoring, let owner = authenticatedOwnerID else { return }
        let ticket = viewEpoch
        membershipRestoring = true
        Task { [weak self] in await SharingPersonAction.run {
            let note = await MembershipOfferModel.restoreForAnotherScreen()
            guard let self else { return }
            self.membershipRestoring = false
            guard self.viewEpoch == ticket, self.authenticatedOwnerID == owner else { return }
            let before = self.membershipRequestID
            self.checkMembership()
            guard self.membershipRequestID != before else { return }
            let requestID = self.membershipRequestID
            await self.membershipTask?.value
            guard let note, self.viewEpoch == ticket, self.authenticatedOwnerID == owner,
                  self.membershipRequestID == requestID, self.membership?.canSave != true,
                  self.membershipMessage == nil else { return }
            self.membershipMessage = note
        } }
    }

    func changeNoticeLanguage(_ language: String) {
        guard isSignedIn, !isBusy, let expected = authenticatedOwnerID,
              noticeContact?.canChangeLanguage(to: language) == true else { return }
        run { ticket in
            guard try await self.requireCurrentOwner(ticket) == expected else { throw ManagedPreservationError.staleSession }
            let updated = try await self.client.setNoticeLanguage(language, owner: expected)
            guard try await self.requireCurrentOwner(ticket) == expected else { throw ManagedPreservationError.staleSession }
            self.noticeContact = updated
        }
    }

    func checkNoticeContact() {
        guard isSignedIn, !isBusy else { return }
        noticeContact = nil
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            let result = try await self.client.noticeContact()
            guard try await self.requireCurrentOwner(ticket) == owner else {
                throw ManagedPreservationError.staleSession
            }
            self.noticeContact = result
        }
    }

    func checkRetention() {
        guard isSignedIn, !isBusy else { return }
        retention = nil
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            let result = try await self.client.retention()
            guard try await self.requireCurrentOwner(ticket) == owner else {
                throw ManagedPreservationError.staleSession
            }
            self.retention = result
        }
    }

    /// 11/24: why the last Plus link stopped, for the screen to show as its
    /// state (自動保存: 「このPlusはほかの保存で使われています」). Nothing is
    /// said before the link is tried; a new link or sign-in clears it.
    @Published private(set) var linkFailure: ManagedPreservationError?
    /// The person starts again (a new tap, or Plus bought): a new try.
    func clearLinkFailure() { linkFailure = nil }

    func connectMembership(consent: Bool) {
        guard isSignedIn, consent, !isBusy else { return }
        membershipTask?.cancel(); membershipTask = nil; membershipRequestID = UUID(); membershipLoading = false
        let before = membership
        membership = nil; membershipMessage = nil; linkFailure = nil
        retention = nil
        run(onFailure: { error in
            self.linkFailure = error as? ManagedPreservationError ?? .unavailable
            // Not linked: what was known before stays on screen, never an endless check.
            // A link whose answer was lost shows as linked on the next membership read.
            if self.membership == nil { self.membership = before }
        }) { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            let result = try await self.client.linkMembership(consent: true)
            guard try await self.requireCurrentOwner(ticket) == owner else { throw ManagedPreservationError.staleSession }
            self.membership = result; self.membershipMessage = nil
            self.retention = nil
            self.statusMessage = NSLocalizedString("このアカウントでPlusを使えるようになりました。購入や写真の保存は始まっていません。", comment: "")
        }
    }

    func loadMore() {
        guard let after = nextCursor, let generation = listingGeneration else { return }
        run { ticket in
            let page = try await self.visiblePage(after: after)
            try self.check(ticket)
            guard page.generation == generation,
                  Set(self.records.map(\.id)).isDisjoint(with: page.items.map(\.id)) else {
                self.nextCursor = nil; self.hasMore = false
                throw ManagedPreservationError.conflict
            }
            self.records.append(contentsOf: page.items)
            self.nextCursor = page.nextCursor; self.hasMore = page.nextCursor != nil
        }
    }

    func open(_ record: ManagedPreservationRecord) {
        guard !isBusy else { return }
        retainUnsentEdit()
        selected = nil; editedText = ""
        editingDraftID = UUID()
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            let snapshot = try await self.client.detail(record.id)
            guard try await self.requireCurrentOwner(ticket) == owner else {
                throw ManagedPreservationError.staleSession
            }
            self.selected = snapshot; self.editedText = snapshot.document.text
        }
    }

    func closeDetail() {
        guard !isBusy else { return }
        retainUnsentEdit()
        guard !hasUnsecuredMemo else { return }
        selected = nil; editedText = ""
    }

    func saveSelectedCopy() {
        guard let draft, !isBusy, copyState == .deviceOnly || copyState == .failed,
              consentToNewSave, membership?.canSave == true else { return }
        saveFailureCode = nil; saveFailureMessage = nil
        run { ticket in
            let owner: String
            do { owner = try await self.requireCurrentOwner(ticket) }
            catch { try self.check(ticket); self.rememberSaveFailure(error); throw error }
            self.setCopyState(.saving, owner: owner)
            do {
                _ = try await self.client.put(draft, consent: true)
                guard try await self.requireCurrentOwner(ticket) == owner else {
                    throw ManagedPreservationError.staleSession
                }
            }
            catch {
                try self.check(ticket)
                // A missing response does not prove that the server rejected the write.
                // Re-read this ID before permitting another PUT; never overwrite on conflict.
                let known = error as? ManagedPreservationError
                self.rememberSaveFailure(error)
                let rejected = known.map {
                    [ManagedPreservationError.membershipRequired, .accessUnconfirmed, .consentRequired,
                     .invalidRecord, .requestRejected, .capacityReached, .rateLimited, .accountingUnavailable].contains($0)
                } ?? false
                self.setCopyState(rejected ? .failed : .needsConfirmation, owner: owner)
                if let known = error as? ManagedPreservationError,
                   known == .membershipRequired || known == .accessUnconfirmed {
                    self.membership = nil
                    self.membershipMessage = NSLocalizedString("Plusを確認できませんでした。「もう一度確認」を押してから、もう一度お試しください。", comment: "")
                }
                throw error
            }
            try self.check(ticket)
            self.setCopyState(.stored, owner: owner)
            self.saveFailureCode = nil; self.saveFailureMessage = nil
            self.statusMessage = NSLocalizedString("選んだ記録のコピーを保存しました。元の写真やメモはそのままです。", comment: "")
            try await self.loadFirstPage(ticket)
        }
    }

    func saveTools() {
        guard consentToToolBackup, membership?.canSave == true, !isBusy else { return }
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            self.toolBackupProgress = NSLocalizedString("保存する内容を確認しています…", comment: "")
            defer { if self.viewEpoch == ticket { self.toolBackupProgress = nil } }
            let sourceID = self.toolBackupSource
            let pending = try ToolBackupFiles.pending(owner: owner, sourceSnapshotID: sourceID)
            let reusable = pending == nil ? try await ToolBackupTransfer.reusablePhotos(client: self.client) : []
            guard try await self.requireCurrentOwner(ticket) == owner else { throw ManagedPreservationError.staleSession }
            let prepared = try await Task.detached {
                let source = try sourceID.map { try ToolBackupFiles.restoredSource($0, owner: owner) }
                if let pending { return (pending, false) }
                return (try ToolBackupFiles.capture(owner: owner, source: source, sourceSnapshotID: sourceID,
                    reusablePhotos: reusable, indexVersion: 2), true)
            }.value
            let saved = prepared.0
            do { try await ToolBackupValidation.validate(saved.index, at: ToolBackupFiles.directory(saved.id)) }
            catch {
                if prepared.1 { try? FileManager.default.removeItem(at: ToolBackupFiles.directory(saved.id)) }
                throw error
            }
            try self.check(ticket)
            self.pendingToolBackupDate = saved.index.createdAt
            try await ToolBackupTransfer.upload(saved, client: self.client) { completed, total in
                await MainActor.run { if self.viewEpoch == ticket { self.toolBackupProgress = ToolBackupProgress.message(NSLocalizedString("保存", comment: ""), completed: completed, total: total) } }
            }
            guard try await self.requireCurrentOwner(ticket) == owner else { throw ManagedPreservationError.staleSession }
            self.statusMessage = NSLocalizedString("ツールの記録と写真を保存しました。この時点の内容に復元できます。", comment: "")
            self.consentToToolBackup = false
            try await self.loadFirstPage(ticket)
        }
    }

    func restoreTools(_ record: ManagedPreservationRecord) {
        guard record.document.toolBackup?.kind == "index", !isBusy else { return }
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            self.toolBackupProgress = NSLocalizedString("ツールの記録を復元中…", comment: "")
            defer { if self.viewEpoch == ticket { self.toolBackupProgress = nil } }
            let saved = try await PreservationBulkRead.run {
                try await ToolBackupTransfer.restore(record, client: self.client) { completed, total in
                    await MainActor.run { if self.viewEpoch == ticket { self.toolBackupProgress = ToolBackupProgress.message(NSLocalizedString("復元", comment: ""), completed: completed, total: total) } }
                }
            }
            guard try await self.requireCurrentOwner(ticket) == owner else { throw ManagedPreservationError.staleSession }
            self.restoredToolBackup = saved
            self.statusMessage = NSLocalizedString("復元しました。「復元したツール」から通信なしでも開けます。元の記録はそのままです。", comment: "")
        }
    }

    func resumeToolDeletion(_ saved: ToolBackupFiles.Saved) {
        guard !isBusy else { return }
        run { ticket in
            guard try await self.requireCurrentOwner(ticket) == saved.owner else { throw ManagedPreservationError.staleSession }
            self.toolBackupProgress = NSLocalizedString("コピーの削除を続けています…", comment: "")
            defer { if self.viewEpoch == ticket { self.toolBackupProgress = nil } }
            try await ToolBackupTransfer.delete(saved.index, client: self.client) { completed, total in
                await MainActor.run { if self.viewEpoch == ticket { self.toolBackupProgress = ToolBackupProgress.message(NSLocalizedString("削除", comment: ""), completed: completed, total: total) } }
            }
            try self.check(ticket)
            self.pendingToolDeletions = try ToolBackupFiles.pendingDeletions(owner: saved.owner)
            self.statusMessage = NSLocalizedString("このコピーを削除しました。ほかのコピーで使う写真は残っています。", comment: "")
            try await self.loadFirstPage(ticket)
        }
    }

    func discardPendingToolBackup() {
        guard !isBusy else { return }
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            guard let pending = try ToolBackupFiles.pending(owner: owner, sourceSnapshotID: self.toolBackupSource) else { return }
            self.toolBackupProgress = NSLocalizedString("途中のコピーを削除しています…", comment: "")
            defer { if self.viewEpoch == ticket { self.toolBackupProgress = nil } }
            try await ToolBackupTransfer.confirmPendingAttemptBeforeDeletion(pending, client: self.client)
            try await ToolBackupTransfer.delete(pending.index, client: self.client) { completed, total in
                await MainActor.run { if self.viewEpoch == ticket { self.toolBackupProgress = ToolBackupProgress.message(NSLocalizedString("削除", comment: ""), completed: completed, total: total) } }
            }
            guard try await self.requireCurrentOwner(ticket) == owner else { throw ManagedPreservationError.staleSession }
            let folder = ToolBackupFiles.directory(pending.id)
            // Remove only this prepared upload, preserving any restored edits.
            for name in Array(ToolBackupIndex.manifests.keys) + ["index-wire.json", "sent.json", "sent-v4", "attempt.json", "uploaded.json", "pending.json"] {
                let url = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
            self.pendingToolBackupDate = nil
            self.statusMessage = NSLocalizedString("途中のコピーを削除しました。ツールの記録は残っているので、保存し直せます。", comment: "")
            try await self.loadFirstPage(ticket)
        }
    }

    func confirmCopyResult() {
        guard let draft, !isBusy, copyState == .needsConfirmation else { return }
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            guard self.copyStates[owner] == .needsConfirmation else { throw ManagedPreservationError.staleSession }
            self.setCopyState(.checking, owner: owner)
            do {
                let existing = try await self.client.detail(draft.recordID)
                guard try await self.requireCurrentOwner(ticket) == owner else {
                    throw ManagedPreservationError.staleSession
                }
                // updatedAt belongs to the server. Every client-owned field and photo must match.
                // Compare the exact millisecond-precision wire representation, not Date() fractions.
                var expected = try ManagedPreservationWire.decoder().decode(ManagedPreservationDocument.self,
                    from: ManagedPreservationWire.encoder().encode(draft.document))
                expected.updatedAt = existing.document.updatedAt
                guard existing.document == expected, existing.jpegData == draft.jpegData else {
                    throw ManagedPreservationError.conflict
                }
                self.setCopyState(.stored, owner: owner)
                self.saveFailureCode = nil; self.saveFailureMessage = nil
                self.statusMessage = NSLocalizedString("選んだ写真とメモは保存されています。", comment: "")
                try await self.loadFirstPage(ticket)
            } catch {
                try self.check(ticket)
                if self.copyState != .stored, (error as? ManagedPreservationError) == .notFound {
                    self.setCopyState(.failed, owner: owner)
                    self.statusMessage = NSLocalizedString("この記録は保存されていませんでした。元の写真とメモはこのiPhoneに残っているので、もう一度保存できます。", comment: "")
                    return
                }
                if self.copyState != .stored {
                    self.setCopyState((error as? ManagedPreservationError) == .notFound ? .failed : .needsConfirmation,
                                      owner: owner)
                }
                throw error
            }
        }
    }

    func saveEditedNote() {
        guard let original = selected else { return }
        let text = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Persist before the first suspension, including a request that may expire.
        retainUnsentEdit()
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            var document = original.document
            document.text = text
            // The server owns updatedAt. Preserve both other dates, including null.
            let draft = ManagedPreservationDraft(recordID: original.record.id,
                                                  document: document, jpegData: original.jpegData)
            _ = try await self.client.put(draft, expectedRevision: original.record.revision, consent: false)
            try self.check(ticket)
            let updated = try await self.client.detail(original.record.id)
            guard try await self.requireCurrentOwner(ticket) == owner else {
                throw ManagedPreservationError.staleSession
            }
            self.removePendingMemo(self.editingDraftID, owner: owner)
            self.selected = updated; self.editedText = updated.document.text
            self.statusMessage = NSLocalizedString("保存したコピーのメモを更新しました。このiPhoneのメモはそのままです。", comment: "")
            self.records = self.records.map { $0.id == updated.record.id ? updated.record : $0 }
            self.nextCursor = nil; self.hasMore = false
        }
    }

    func deleteSelectedCopy() {
        guard let original = selected else { return }
        retainUnsentEdit()
        run { ticket in
            if let part = original.document.toolBackup {
                guard part.kind == "index", let bytes = Data(base64Encoded: part.payload) else { throw ToolBackupError.invalid }
                let index = try JSONDecoder().decode(ToolBackupIndex.self, from: bytes)
                guard index.snapshotID == original.record.id else { throw ToolBackupError.invalid }
                self.toolBackupProgress = NSLocalizedString("コピーを削除しています…", comment: "")
                defer { if self.viewEpoch == ticket { self.toolBackupProgress = nil } }
                try await ToolBackupTransfer.delete(index, client: self.client) { completed, total in
                    await MainActor.run { if self.viewEpoch == ticket { self.toolBackupProgress = ToolBackupProgress.message(NSLocalizedString("削除", comment: ""), completed: completed, total: total) } }
                }
            } else { try await self.client.delete(original.record) }
            try self.check(ticket)
            self.selected = nil; self.editedText = ""
            self.statusMessage = NSLocalizedString("保存したコピーを削除しました。このiPhoneの写真やメモは消えていません。", comment: "")
            try await self.loadFirstPage(ticket)
        }
    }

    func exportSelectedCopy() {
        guard let original = selected, let onExport else { return }
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            // Refetch to reject deletion/revision changes before handing data to the host.
            let verified = try await self.client.detail(original.record.id)
            guard try await self.requireCurrentOwner(ticket) == owner else {
                throw ManagedPreservationError.staleSession
            }
            guard verified.record.revision == original.record.revision else { throw ManagedPreservationError.conflict }
            let validate: ExportValidation = {
                try self.check(ticket)
                guard try await self.requireCurrentOwner(ticket) == owner else {
                    throw ManagedPreservationError.staleSession
                }
                let current = try await self.client.detail(original.record.id)
                guard try await self.requireCurrentOwner(ticket) == owner else {
                    throw ManagedPreservationError.staleSession
                }
                guard current.record.id == verified.record.id,
                      current.record.revision == verified.record.revision else {
                    throw ManagedPreservationError.conflict
                }
                try self.check(ticket)
            }
            // Host must invoke validate after building and immediately before sharing.
            try await onExport(verified, validate)
            try self.check(ticket)
        }
    }

    var canExportAllCopies: Bool { isSignedIn && !isBusy }

    func exportAllCopies(using exporter: RecordExportController) {
        guard isSignedIn, !isBusy, !exporter.preparing, exporter.payload == nil else { return }
        run(onFailure: { exporter.recordPreparationFailure($0) }) { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            self.usageTask?.cancel(); self.usageTask = nil; self.usageRequestID = UUID()
            self.membershipTask?.cancel(); self.membershipTask = nil; self.membershipRequestID = UUID()
            self.membershipLoading = false; self.usageLoading = false
            self.exportProgress = (0, 0)
            let validate: ExportValidation = {
                try self.check(ticket)
                guard try await self.requireCurrentOwner(ticket) == owner else {
                    throw ManagedPreservationError.staleSession
                }
            }
            ManagedPreservationExport.prepareAll(client: self.client, using: exporter,
                validate: validate, reauthenticate: { [weak self] checkpoint in
                    guard let self else { throw CancellationError() }
                    return try await self.requestExportReauthentication(checkpoint, ticket: ticket)
                }, progress: { [weak self] completed, total in
                    await MainActor.run {
                        guard let self, self.viewEpoch == ticket,
                              self.authenticatedOwnerID == owner else { return }
                        self.exportProgress = (completed, total)
                    }
                }, phase: { [weak self] phase in
                    await MainActor.run {
                        guard let self, self.viewEpoch == ticket, self.authenticatedOwnerID == owner else { return }
                        self.exportPhase = phase
                    }
                })
        }
    }

    private func requestExportReauthentication(_ checkpoint: ManagedPreservationClient.SessionCheckpoint,
                                               ticket: UUID) async throws -> ManagedPreservationClient.SessionCheckpoint {
        try check(ticket)
        _ = try await client.exportNeedsReauthentication(checkpoint, minimumLifetime: 0)
        try check(ticket)
        guard exportRenewal == nil, authenticatedOwnerID == checkpoint.ownerID else {
            throw ManagedPreservationError.staleSession
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let progress = exportProgress
                exportRenewal = ExportRenewal(id: id, ticket: ticket, checkpoint: checkpoint, continuation: continuation)
                exportAuthenticationNeeded = true
                clearAccountPresentation()
                exportProgress = progress
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelExportReauthentication(id: id) }
        }
    }

    /// A visible button is the only entry into a replacement Apple challenge.
    func prepareExportSignIn() {
        guard let renewal = exportRenewal, !isBusy else { return }
        run(authenticatedOperation: false) { ticket in
            do {
                guard ticket == renewal.ticket, self.exportRenewal?.id == renewal.id else { throw CancellationError() }
                let challenge = try await self.client.prepareExportSignIn(replacing: renewal.checkpoint)
                try self.check(ticket)
                guard self.exportRenewal?.id == renewal.id else { throw CancellationError() }
                self.preparedExportSignIn = challenge
            } catch {
                self.finishExportReauthentication(id: renewal.id, result: .failure(error))
                throw error
            }
        }
    }

    func completeExportSignIn(_ result: Result<ASAuthorization, Error>) {
        guard let renewal = exportRenewal, preparedExportSignIn != nil, !isBusy else { return }
        preparedExportSignIn = nil
        run(authenticatedOperation: false) { ticket in
            do {
                guard ticket == renewal.ticket, self.exportRenewal?.id == renewal.id else { throw CancellationError() }
                switch result {
                case .success(let authorization):
                    guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
                          let token = apple.identityToken, let code = apple.authorizationCode else {
                        throw ManagedPreservationError.authenticationStepFailed(.credential)
                    }
                    try await self.client.finishSignIn(state: apple.state, identityToken: token, authorizationCode: code,
                                                       appleUserID: apple.user)
                case .failure:
                    await self.client.cancelSignIn()
                    throw CancellationError()
                }
                let replacement = try await self.client.captureSessionCheckpoint()
                try await self.client.requireExportReplacement(replacement, for: renewal.checkpoint)
                try self.check(ticket)
                guard self.exportRenewal?.id == renewal.id else { throw CancellationError() }
                self.isSignedIn = true
                try await self.loadFirstPage(ticket)
                self.finishExportReauthentication(id: renewal.id, result: .success(replacement))
            } catch {
                self.finishExportReauthentication(id: renewal.id, result: .failure(error))
                throw error
            }
        }
    }

    private func finishExportReauthentication(id: UUID,
        result: Result<ManagedPreservationClient.SessionCheckpoint, Error>) {
        guard let renewal = exportRenewal, renewal.id == id else { return }
        exportRenewal = nil; exportAuthenticationNeeded = false; preparedExportSignIn = nil
        renewal.continuation.resume(with: result)
    }

    func cancelExportReauthentication(id: UUID? = nil) {
        guard let renewal = exportRenewal, id == nil || id == renewal.id else { return }
        task?.cancel()
        if let state = preparedExportSignIn?.state {
            Task { await client.cancelSignIn(ifState: state) }
        }
        finishExportReauthentication(id: renewal.id, result: .failure(CancellationError()))
    }

    /// View disappearance cancels network work and drops this screen's sensitive copies.
    /// A dispatched write might still have reached the server; re-read on returning.
    func stop() {
        retainUnsentEdit()
        if let owner = authenticatedOwnerID, copyState == .saving || copyState == .checking {
            setCopyState(.needsConfirmation, owner: owner)
        }
        cancelCurrentWork()
        preparedSignIn = nil; selected = nil; editedText = ""; records = []
        nextCursor = nil; listingGeneration = nil; hasMore = false
        consentToNewSave = false
        membership = nil; membershipMessage = nil
        saveFailureCode = nil; saveFailureMessage = nil
        noticeContact = nil
        retention = nil
        usage = nil; usageLoading = false; usageMessage = nil
        authenticatedOwnerID = nil; pendingMemoDrafts = []
        copyState = .deviceOnly
        exportProgress = nil
    }

    private func loadPresentation(_ ticket: UUID) async throws {
        guard purpose == .account else { return try await loadFirstPage(ticket) }
        // Automatic-save settings need authenticated membership, not an archive
        // inventory that can legitimately change while a save is in progress.
        let checkpoint = try await client.captureAccountObservationCheckpoint()
        try check(ticket)
        if authenticatedOwnerID != checkpoint.ownerID {
            clearAccountPresentation()
        }
        try await client.requireAccountObservationCheckpoint(checkpoint)
        try check(ticket)
        isSignedIn = true
        authenticatedOwnerID = checkpoint.ownerID
        loadMembership(ticket, owner: checkpoint.ownerID)
        loadUsage(ticket, owner: checkpoint.ownerID)
    }

    private func loadFirstPage(_ ticket: UUID) async throws {
        let requestedOwner = try await client.sessionOwnerID()
        try check(ticket)
        if authenticatedOwnerID != requestedOwner {
            // A local session change is enough to hide the former owner's presentation.
            // Drafts are still exposed only after this new session's list is accepted.
            records = []; pendingMemoDrafts = []; copyState = .deviceOnly
            authenticatedOwnerID = nil
        }
        let page = try await visiblePage()
        try check(ticket)
        records = page.items; nextCursor = page.nextCursor
        listingGeneration = page.generation; hasMore = page.nextCursor != nil
        // Only expose drafts after the service accepted this session's list request.
        guard let owner = try await client.sessionOwnerID() else {
            throw ManagedPreservationError.authenticationRequired
        }
        try check(ticket)
        guard owner == requestedOwner else { throw ManagedPreservationError.staleSession }
        authenticatedOwnerID = owner
        // A damaged local pending snapshot must not hide unrelated cloud records.
        pendingToolBackupDate = (try? ToolBackupFiles.pending(owner: owner, sourceSnapshotID: toolBackupSource))?.index.createdAt
        do { pendingToolDeletions = try ToolBackupFiles.pendingDeletions(owner: owner) }
        catch {
            errorMessage = NSLocalizedString("途中で止まった削除を確かめられませんでしたが、ほかのコピーは見られます。", comment: "")
        }
        copyState = copyStates[owner] ?? .deviceOnly
        var ownDrafts: [UUID: ManagedPreservationSessionStore.PendingMemo] = [:]
        do {
            ownDrafts = Dictionary(uniqueKeysWithValues: try draftStore.pendingMemos(ownerId: owner).map { ($0.id, $0) })
        } catch {
            draftRecoveryWarning = NSLocalizedString("まだ保存していないメモを読み込めません。iPhoneのロックを解除してから、一覧を更新してください。保存した記録は開けます。", comment: "")
        }
        for value in volatileDrafts.values where value.ownerId == owner { ownDrafts[value.id] = value }
        pendingMemoDrafts = ownDrafts.values.sorted { $0.id.uuidString < $1.id.uuidString }
        hasUnsecuredMemo = !unsecuredMemoIDs.isEmpty
        loadUsage(ticket, owner: owner)
        loadMembership(ticket, owner: owner)
    }

    private func rememberSaveFailure(_ error: Error) {
        let known = error as? ManagedPreservationError
        saveFailureCode = error is CancellationError ? "S05" : known?.preservationSupportCode ?? "S99"
        saveFailureMessage = error is CancellationError ? ManagedPreservationError.interrupted.errorDescription
            : known?.errorDescription ?? ManagedPreservationError.unavailable.errorDescription
    }

    /// Internal pieces never become empty user-facing pages. Advance through
    /// them with the same owner checkpoint and inventory generation fence.
    private func visiblePage(after: String? = nil) async throws -> ManagedPreservationPage {
        let checkpoint = try await client.captureSessionCheckpoint()
        var page = try await client.list(after: after, forExport: true, visibleOnly: true)
        let generation = page.generation
        while true {
            try await client.requireSessionCheckpoint(checkpoint)
            let visible = page.items.filter { record in
                if (try? AppRecordHead.decode(record.document)) != nil { return false }
                guard let part = record.document.toolBackup else { return true }
                guard part.kind == "index", let bytes = Data(base64Encoded: part.payload),
                      let index = try? JSONDecoder().decode(ToolBackupIndex.self, from: bytes) else { return false }
                return index.version < 3
            }
            if !visible.isEmpty || page.nextCursor == nil {
                return ManagedPreservationPage(items: visible, nextCursor: page.nextCursor, generation: generation)
            }
            let cursor = page.nextCursor!
            let next = try await client.list(after: cursor, forExport: true, visibleOnly: true)
            guard next.generation == generation,
                  next.items.allSatisfy({ $0.id.uuidString.lowercased() > cursor.lowercased() }),
                  next.nextCursor.map({ $0.lowercased() > cursor.lowercased() }) ?? true else { throw ManagedPreservationError.conflict }
            page = next
        }
    }

    private func loadMembership(_ ticket: UUID, owner: String) {
        membershipTask?.cancel(); membershipRequestID = UUID()
        let requestID = membershipRequestID
        membership = nil; membershipMessage = nil; membershipLoading = true; retention = nil
        membershipTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.viewEpoch == ticket && self.authenticatedOwnerID == owner
                    && self.membershipRequestID == requestID {
                    self.membershipLoading = false; self.membershipTask = nil
                }
            }
            do {
                if self.purpose != .account { _ = try await self.client.prepareSession(expectedOwner: owner) }
                try self.check(ticket)
                let result = try await self.client.membership(observingOnly: self.purpose == .account)
                try self.check(ticket)
                let currentOwner: String?
                if self.purpose == .account { currentOwner = try await self.client.accountObservationOwnerID() }
                else { currentOwner = try await self.client.sessionOwnerID() }
                guard currentOwner == owner,
                      self.authenticatedOwnerID == owner else { throw ManagedPreservationError.staleSession }
                guard self.membershipRequestID == requestID else { return }
                self.membership = result
            } catch {
                guard self.viewEpoch == ticket, self.authenticatedOwnerID == owner,
                      self.membershipRequestID == requestID, !(error is CancellationError) else { return }
                if let known = error as? ManagedPreservationError,
                   known == .authenticationRequired || known == .staleSession {
                    self.clearAccountPresentation()
                    return
                }
                self.membershipMessage = (error as? ManagedPreservationError)?.errorDescription
                    ?? ManagedPreservationError.unavailable.errorDescription
            }
        }
    }

    /// Usage must not hold the record list or old-photo access hostage to a
    /// delayed accounting response. It is never shown for a changed owner.
    private func loadUsage(_ ticket: UUID, owner: String) {
        usageTask?.cancel()
        usageRequestID = UUID()
        let requestID = usageRequestID
        usage = nil; usageMessage = nil; usageLoading = true
        usageTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.viewEpoch == ticket && self.authenticatedOwnerID == owner
                    && self.usageRequestID == requestID {
                    self.usageLoading = false; self.usageTask = nil
                }
            }
            do {
                if self.purpose == .account {
                    // Saving may have renewed the same owner's credential since this screen opened.
                    guard try await self.client.observeSessionIfAvailable(),
                          try await self.client.accountObservationOwnerID() == owner else {
                        throw ManagedPreservationError.staleSession
                    }
                } else { _ = try await self.client.prepareSession(expectedOwner: owner) }
                try self.check(ticket)
                let result = try await self.client.usage(observingOnly: self.purpose == .account)
                try self.check(ticket)
                let currentOwner: String?
                if self.purpose == .account { currentOwner = try await self.client.accountObservationOwnerID() }
                else { currentOwner = try await self.client.sessionOwnerID() }
                guard currentOwner == owner, self.authenticatedOwnerID == owner else {
                    throw ManagedPreservationError.staleSession
                }
                guard self.usageRequestID == requestID else { return }
                self.usage = result
            } catch {
                guard self.viewEpoch == ticket, self.authenticatedOwnerID == owner,
                      self.usageRequestID == requestID,
                      !(error is CancellationError) else { return }
                if let known = error as? ManagedPreservationError,
                   known == .authenticationRequired || known == .staleSession {
                    self.clearAccountPresentation()
                    return
                }
                self.usageMessage = (error as? ManagedPreservationError)?.errorDescription
                    ?? ManagedPreservationError.unavailable.errorDescription
            }
        }
    }

    func resumePendingMemo(_ memo: ManagedPreservationSessionStore.PendingMemo) {
        guard !isBusy, isSignedIn, memo.ownerId == authenticatedOwnerID else { return }
        retainUnsentEdit()
        run { ticket in
            guard try await self.requireCurrentOwner(ticket) == memo.ownerId else {
                throw ManagedPreservationError.staleSession
            }
            let current = try await self.client.detail(memo.recordId)
            guard try await self.requireCurrentOwner(ticket) == memo.ownerId else {
                throw ManagedPreservationError.staleSession
            }
            // Never silently rebase an old edit onto a newer/deleted record.
            guard current.record.revision == memo.baseRevision else { throw ManagedPreservationError.conflict }
            self.editingDraftID = memo.id
            self.selected = current; self.editedText = memo.text
            self.statusMessage = NSLocalizedString("保存していなかったメモを戻しました。内容を確かめて、「メモを保存」を押してください。", comment: "")
        }
    }

    func retryPendingMemoStorage() {
        guard isSignedIn, !isBusy else { return }
        retainUnsentEdit()
        run { ticket in
            let owner = try await self.requireCurrentOwner(ticket)
            for memo in self.pendingMemoDrafts where memo.ownerId == owner {
                try self.draftStore.savePendingMemo(memo)
                self.unsecuredMemoIDs.remove(memo.id)
            }
            self.hasUnsecuredMemo = !self.unsecuredMemoIDs.isEmpty
            if !self.hasUnsecuredMemo {
                self.draftRecoveryWarning = nil
                self.statusMessage = NSLocalizedString("メモをこのiPhoneに残しました。「メモを保存」を押すまで、保存したコピーは変わりません。", comment: "")
            }
        }
    }

    /// Explicitly discard only edits that failed durable local storage. No service record is touched.
    func discardUnsecuredMemos() {
        guard !isBusy else { return }
        if unsecuredMemoIDs.contains(editingDraftID) { editedText = selected?.document.text ?? "" }
        for id in unsecuredMemoIDs { volatileDrafts[id] = nil }
        pendingMemoDrafts.removeAll { unsecuredMemoIDs.contains($0.id) }
        unsecuredMemoIDs.removeAll()
        hasUnsecuredMemo = false; draftRecoveryWarning = nil
    }

    private func requireCurrentOwner(_ ticket: UUID) async throws -> String {
        guard let owner = try await client.sessionOwnerID() else { throw ManagedPreservationError.authenticationRequired }
        try check(ticket)
        guard owner == authenticatedOwnerID else { throw ManagedPreservationError.staleSession }
        return owner
    }

    /// Save while typing, so a locked/unavailable Keychain is visible before leaving.
    func retainUnsentEdit() {
        guard let owner = authenticatedOwnerID, let selected else { return }
        if editedText == selected.document.text {
            if volatileDrafts[editingDraftID] != nil || pendingMemoDrafts.contains(where: { $0.id == editingDraftID }) {
                removePendingMemo(editingDraftID, owner: owner)
            }
            return
        }
        let memo = ManagedPreservationSessionStore.PendingMemo(id: editingDraftID, ownerId: owner,
            recordId: selected.record.id, baseRevision: selected.record.revision, text: editedText)
        volatileDrafts[memo.id] = memo
        do {
            try draftStore.savePendingMemo(memo)
            unsecuredMemoIDs.remove(memo.id)
            if unsecuredMemoIDs.isEmpty { draftRecoveryWarning = nil }
        }
        catch {
            unsecuredMemoIDs.insert(memo.id)
            draftRecoveryWarning = NSLocalizedString("メモをこのiPhoneに保存できず、いまはこの画面にだけ残っています。閉じると消えるおそれがあるので、文章をコピーしておいてください。", comment: "")
        }
        if isSignedIn {
            pendingMemoDrafts.removeAll { $0.id == memo.id }
            pendingMemoDrafts.append(memo)
            hasUnsecuredMemo = !unsecuredMemoIDs.isEmpty
        }
    }

    private func removePendingMemo(_ id: UUID, owner: String) {
        do {
            try draftStore.removePendingMemo(id: id, ownerId: owner)
            volatileDrafts[id] = nil
            unsecuredMemoIDs.remove(id)
            pendingMemoDrafts.removeAll { $0.id == id && $0.ownerId == owner }
            hasUnsecuredMemo = !unsecuredMemoIDs.isEmpty
            if !hasUnsecuredMemo { draftRecoveryWarning = nil }
        } catch {
            draftRecoveryWarning = NSLocalizedString("前の下書きを消せませんでした。保存されている最新のメモと見比べて、同じ内容を二重に保存しないようにしてください。", comment: "")
        }
    }

    private func run(authenticatedOperation: Bool = true, onFailure: (@MainActor (Error) -> Void)? = nil,
                     _ operation: @escaping @MainActor (UUID) async throws -> Void) {
        guard isEnabled, !isBusy else { return }
        let ticket = viewEpoch
        isBusy = true; errorMessage = nil; statusMessage = nil
        // 1115v-4: every operation here is the person's own (a button, or
        // opening the screen), and so are the reads it starts.
        task = Task { [weak self] in await SharingPersonAction.run {
            guard let self else { return }
            defer { if self.viewEpoch == ticket { self.isBusy = false; self.task = nil } }
            do {
                if authenticatedOperation, self.isSignedIn {
                    _ = try await self.client.prepareSession(expectedOwner: self.authenticatedOwnerID)
                    try self.check(ticket)
                }
                try await operation(ticket)
            }
            catch {
                guard self.viewEpoch == ticket else { return }
                onFailure?(error)
                let known = error as? ManagedPreservationError
                if known == .authenticationRequired || known == .staleSession {
                    self.clearAccountPresentation()
                }
                if self.purpose == .archive, let owner = self.authenticatedOwnerID, self.isSignedIn {
                    self.pendingToolDeletions = (try? ToolBackupFiles.pendingDeletions(owner: owner)) ?? self.pendingToolDeletions
                }
                self.errorMessage = error is CancellationError
                    ? ManagedPreservationError.interrupted.errorDescription
                    : (known?.errorDescription ?? (error as? ToolBackupError)?.errorDescription ?? ManagedPreservationError.unavailable.errorDescription)
            }
        } }
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == viewEpoch else { throw ManagedPreservationError.staleSession }
    }

    private func cancelCurrentWork() {
        cancelExportReauthentication()
        viewEpoch = UUID(); task?.cancel(); task = nil; usageTask?.cancel(); usageTask = nil
        usageRequestID = UUID(); isBusy = false
        membershipTask?.cancel(); membershipTask = nil; membershipRequestID = UUID(); membershipLoading = false
        errorMessage = nil; statusMessage = nil
    }

    private func clearAccountPresentation() {
        retainUnsentEdit()
        saveFailureCode = nil; saveFailureMessage = nil
        usageTask?.cancel(); usageTask = nil; usageRequestID = UUID()
        membershipTask?.cancel(); membershipTask = nil; membershipRequestID = UUID(); membershipLoading = false
        isSignedIn = false; preparedSignIn = nil; selected = nil; editedText = ""
        records = []; nextCursor = nil; listingGeneration = nil; hasMore = false
        // Keep a possibly committed write bound to its owner until that owner can re-read it.
        if let owner = authenticatedOwnerID, copyState == .saving || copyState == .checking {
            setCopyState(.needsConfirmation, owner: owner)
        }
        consentToNewSave = false
        consentToToolBackup = false; restoredToolBackup = nil; toolBackupProgress = nil; pendingToolBackupDate = nil; pendingToolDeletions = []
        copyState = .deviceOnly
        membership = nil; membershipMessage = nil; linkFailure = nil
        noticeContact = nil
        retention = nil
        usage = nil; usageLoading = false; usageMessage = nil
        authenticatedOwnerID = nil; pendingMemoDrafts = []
        hasUnsecuredMemo = !unsecuredMemoIDs.isEmpty
        if !hasUnsecuredMemo { draftRecoveryWarning = nil }
        exportProgress = nil
    }
}
