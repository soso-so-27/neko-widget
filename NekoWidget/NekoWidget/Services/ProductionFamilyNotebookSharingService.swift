import Foundation

/// A registered identity and private stores for one endpoint/person/device.
/// Construction does not import personal records or prototype membership.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
final class FamilyNotebookSession {
    let identity: GroupDeviceIdentity, endpoint: URL
    let journal: any GroupSecretStore
    let wire: FamilyNotebookTransport, keys: FamilyNotebookKeyCoordinator
    let admission: FamilyNotebookAdmissionClient, membership: FamilyNotebookMembershipClient
    let directory: URL
    /// The notebook's device-only Keychain (`.family.<scope>`): it outlives
    /// deleting the app, Application Support does not.
    let secrets: any GroupSecretStore
    /// 11/20: where the relay's 「taken off」 is marked (GroupDeviceRevocation).
    let revocations: (any GroupSecretStore)?
    private struct Participation: Codable { let familyID: UUID; let admittedGeneration: Int64 }
    private let account = "op:fnb-active-participation"
    private(set) var notebook: FamilyNotebookStore?
    private var participation: Participation?

    init(endpoint: URL, identity: GroupDeviceIdentity, transport: any GroupHTTPTransport,
         journal: any GroupSecretStore, secrets: any GroupSecretStore, directory: URL,
         pinSync: (any FamilyNotebookPinSync)? = nil, revocations: (any GroupSecretStore)? = nil) throws {
        self.identity = identity; self.endpoint = endpoint; self.journal = journal; self.directory = directory
        self.secrets = secrets; self.revocations = revocations
        wire = try .init(endpoint: endpoint, identity: identity, transport: transport, journal: journal, revocations: revocations)
        keys = try .init(endpoint: endpoint, identity: identity, network: wire, secrets: secrets, journal: journal, pinSync: pinSync)
        admission = .init(endpoint: endpoint, identity: identity, wire: wire, keys: keys, journal: journal, secrets: secrets)
        membership = try .init(endpoint: endpoint, identity: identity, transport: transport, journal: journal, revocations: revocations)
        if let bytes = try journal.read(account) {
            let saved = try GroupWire.decode(Participation.self, bytes)
            guard (1...1_000_000_000).contains(saved.admittedGeneration) else { throw FamilyNotebookError.corruptStorage }
            notebook = try open(saved); participation = saved
        }
    }
    private func open(_ value: Participation) throws -> FamilyNotebookStore {
        try .init(directory: directory.appendingPathComponent(value.familyID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent(String(value.admittedGeneration), isDirectory: true), familyID: value.familyID, deviceID: identity.deviceID)
    }
    func activate(family: UUID, admittedGeneration: Int64) throws -> FamilyNotebookStore {
        if let existing = participation, existing.familyID == family, existing.admittedGeneration == admittedGeneration, let notebook {
            guard try !notebook.snapshot().sharingEnded else { throw FamilySharingError.removedOrDissolved }
            return notebook
        }
        // A new admission is a new local participation. Never reopen a departed
        // copy's unsent outbox, overwrite it, or delete its records.
        if let notebook { _ = try notebook.endSharing(reason: .superseded) }
        let next = Participation(familyID: family, admittedGeneration: admittedGeneration), store = try open(next)
        guard try !store.snapshot().sharingEnded else { throw FamilySharingError.removedOrDissolved }
        if participation?.familyID == family, let notebook {
            // Only the private ID correspondence crosses admissions. Old edits,
            // acknowledgements and the departed outbox never resume.
            let links = try notebook.snapshot().activeMappings
            try store.applyLocalChanges(.init(familyID: family, entries: [], mappings: links),
                author: .init(personID: identity.personID, displayName: "local mapping"))
        }
        try journal.write(GroupWire.encode(next), account: account, createOnly: false)
        participation = next; notebook = store
        return store
    }
    /// 11/18 (TestFlight 389): how far apart two `family: null` answers must be
    /// before this iPhone stops sharing. One answer is not proof: a staging
    /// gate answered it to a member still in the signed roster, and the
    /// notebook ended for good. Removal by the payer reaches the removed
    /// person only as this answer (no signed roster says it), so it still
    /// ends the copy, once it has stayed so across this gap.
    static let absenceConfirmationGap: TimeInterval = 60 * 60
    private struct Absence: Codable { let familyID: UUID; let admittedGeneration: Int64; let firstSeen: Int64 }
    private let absenceAccount = "op:fnb-directory-absence"

    /// The directory answered `family: null`. Returns whether this iPhone is
    /// now outside the family (no active copy, or the absence was confirmed
    /// and the copy ended); false: not proven yet, keep everything and check
    /// again on the normal schedule.
    func observedOutsideFamily(now: Date) throws -> Bool {
        guard let notebook, let participation, try !notebook.snapshot().sharingEnded else {
            try forgetAbsence(); return true
        }
        let seconds = Int64(now.timeIntervalSince1970.rounded(.down))
        if let bytes = try journal.read(absenceAccount),
           let saved = try? GroupWire.decode(Absence.self, bytes),
           saved.familyID == participation.familyID, saved.admittedGeneration == participation.admittedGeneration {
            guard seconds - saved.firstSeen >= Int64(Self.absenceConfirmationGap) else { return false }
            // Keep the pointer and full copy for the reader. It is no longer an
            // active membership, and synchronize refuses its terminal outbox.
            _ = try notebook.endSharing(reason: .absentFromDirectory)
            try journal.remove(absenceAccount)
            return true
        }
        try journal.write(GroupWire.encode(Absence(familyID: participation.familyID,
            admittedGeneration: participation.admittedGeneration, firstSeen: seconds)), account: absenceAccount, createOnly: false)
        return false
    }
    /// The directory lists the family again with this person in it.
    func observedInFamily() throws { try forgetAbsence() }
    private func forgetAbsence() throws {
        if try journal.read(absenceAccount) != nil { try journal.remove(absenceAccount) }
    }
    /// The local copy of this participation ended without proof (see
    /// `FamilyNotebookEndReason.mayResume`), so a verified roster may reopen it.
    func mayResume(family: UUID, admittedGeneration: Int64) throws -> Bool {
        guard matchesParticipation(family: family, admittedGeneration: admittedGeneration), let notebook else { return false }
        let snapshot = try notebook.snapshot()
        return snapshot.sharingEnded && FamilyNotebookEndReason.mayResume(snapshot.endedReason)
    }
    /// Reopen it once `roster` (verified against this iPhone's pin) lists this
    /// person and this device. What waited to be sent goes again (11/21).
    func resume(family: UUID, admittedGeneration: Int64, roster: VerifiedFamilyNotebookRoster) throws {
        guard try mayResume(family: family, admittedGeneration: admittedGeneration), let notebook,
              roster.roster.familyID == family,
              let own = roster.roster.device(try identity.deviceID),
              own.person.personID == identity.personID,
              own.person.identityPublicKey == identity.personPublicKey else { throw FamilySharingError.removedOrDissolved }
        _ = try notebook.resumeSharingAfterUnconfirmedEnd()
        try observedInFamily()
    }
    func matchesParticipation(family: UUID, admittedGeneration: Int64) -> Bool {
        participation?.familyID == family && participation?.admittedGeneration == admittedGeneration
    }
    /// 11/20: the relay said this session's pair was taken off (Keychain only).
    func isRevoked() throws -> Bool {
        guard let revocations else { return false }
        return try GroupDeviceRevocation.isMarked(identity, in: revocations)
    }
}

/// Explicitly enabled builds use this adapter. Every membership decision comes
/// from authenticated HTTP; cryptographic trust still comes from the accepted
/// invitation or our own acknowledged creation, never directory JSON.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
final class ProductionFamilyNotebookSharingService: FamilyNotebookSharingService {
    typealias SessionProvider = @MainActor () async throws -> FamilyNotebookSession
    private let provider: SessionProvider
    private let billing: @MainActor () async throws -> Void
    private let hasExistingIdentity: @MainActor () async throws -> Bool
    private let hasPersonalPlus: @MainActor () -> Bool
    private let displayName: @MainActor () throws -> String
    private let rememberName: @MainActor (String) -> Void
    private let catNames: @MainActor () -> [String]
    private let privateFarewellDay: @MainActor (UUID, UUID?) throws -> String?
    private let now: @MainActor () -> Date
    private struct PreparedFarewell {
        let preview: FamilyFarewellPreview
        let toolCatID: UUID, profileID: UUID?
        let directory: URL
        let generation: Int64
        let sharedOperationID: UUID?
    }
    private var farewellPreviews: [UUID: PreparedFarewell] = [:]
    private var session: FamilyNotebookSession?
    private var working = false
    /// 11/20: a call is running (FamilyNotebookSharing.stopForIdentityDeletion waits for it).
    var callRunning: Bool { working }
    private(set) var needsAnotherPass = false
    /// 11/21: writing waits for a newly approved person to be signed into the
    /// family's roster (the notebook says so in one line); reading goes on.
    private(set) var awaitingNewMember = false
    /// 11/15 (1115q): what the last key pass saw; a changed value is progress.
    private(set) var lastKeyObservation = ""
    /// 11/16: what the last whole read did about this iPhone's writing (nil:
    /// it did not get as far as sending, e.g. paused or keys still moving
    /// without an error). Kinds only (FamilyNotebookSendHealth).
    private(set) var lastSend: FamilyNotebookSendHealth.Outcome?
    /// The person's 「もう一度」: the next read tries the set-aside writing too.
    var retriesHeldOnce = false
    private(set) var currentFamilyID: UUID?
    private(set) var memberNames: [String: String] = [:]
    private(set) var lastJoinResults: [FamilyNotebookAdmissionClient.JoinResult] = []
    /// 11/21: requests waiting on this person's invitation from another
    /// iPhone (FamilyNotebookAdmissionClient.Requests.elsewhere), last read.
    private(set) var requestsElsewhere = 0
    private(set) var lastMembers: [FamilyNotebookAdmissionClient.Member] = []
    // 11/17: the family's representative photo (FamilyNotebookRepresentativePhoto).
    // The roster and keys of the last read stay in this service; the screens
    // get only pixels to show and what happened (the extension below).
    fileprivate struct PhotoMaterial { let familyID: UUID; let generation: Int64; let material: FamilyNotebookKeyMaterial }
    fileprivate var photoMaterial: PhotoMaterial?
    /// 11/21: the last pass read without writing (keys not ready: a newly
    /// approved person not signed in yet). The photo is not prepared or sent
    /// then: the relay refuses it for good once the family moves on, and the
    /// sealed copy stayed behind.
    fileprivate var photoWritesWait = false
    private var photoClient: (familyID: UUID, client: FamilyNotebookRepresentativePhotoClient, journal: any GroupSecretStore)?
    /// The pixels last shown for each asset: a report sends exactly these.
    private var shownPhotos: [UUID: Data] = [:]
    /// This session's delivery of each cat, sent again by 「もう一度」.
    private var photoRetries: [UUID: UUID] = [:]
    private let photoRuntimeEnabled: Bool
    /// 11/19: what the relay said about the photo in this process. Closed
    /// (503 `photo_feature_disabled`): nothing more is asked or shown.
    fileprivate(set) var photoServer: FamilyPhotoServerState = .unknown
    private let photoTransport: any GroupHTTPTransport
    /// 11/18: one line per stage of a delivery (FamilyPhotoDeliveryLog).
    private let photoTrace: FamilyPhotoDeliveryTrace
    private let moderationRecipient: @MainActor () -> (keyID: String, publicKey: Data)?
    var notebook: FamilyNotebookStore? { session?.notebook }
    var author: FamilyNotebookAuthor? {
        guard let identity = session?.identity else { return nil }
        if let name = try? displayName() { return .init(personID: identity.personID, displayName: name) }
        // 11/20: deleting the app wipes the remembered name while the keys
        // stay. A member of the family read last writes under the name the
        // family already knows, worked out on each read (FamilyNotebookAuthorName).
        guard currentFamilyID != nil else { return nil }
        let found = FamilyNotebookAuthorName.recovered(
            written: FamilyNotebookAuthorName.written(by: identity.personID, in: try? notebook?.snapshot()),
            known: memberNames[identity.personID])
        if found.remember { rememberName(found.name) }
        return .init(personID: identity.personID, displayName: found.name)
    }
    var sendsInvitations: Bool { true }

    init(provider: @escaping SessionProvider, billing: @escaping @MainActor () async throws -> Void,
         displayName: @escaping @MainActor () throws -> String,
         rememberName: @escaping @MainActor (String) -> Void = { _ in },
         catNames: @escaping @MainActor () -> [String],
         privateFarewellDay: @escaping @MainActor (UUID, UUID?) throws -> String? = { _, _ in nil },
         now: @escaping @MainActor () -> Date = { Date() },
         hasPersonalPlus: @escaping @MainActor () -> Bool = { false },
         hasExistingIdentity: @escaping @MainActor () async throws -> Bool = { true },
         photoRuntimeEnabled: Bool = false, photoTransport: any GroupHTTPTransport = GroupURLSessionTransport(),
         moderationRecipient: @escaping @MainActor () -> (keyID: String, publicKey: Data)? = { nil },
         photoTrace: @escaping FamilyPhotoDeliveryTrace = { FamilyPhotoDeliveryLog.system($0) },
         revocations: (any GroupSecretStore)? = nil,
         forgetRevoked: @escaping @MainActor (GroupDeviceRevocation.Pair) async -> Void = { _ in },
         renewForEntrance: @escaping @MainActor () async throws -> Bool = { false }) {
        self.provider = provider; self.billing = billing; self.displayName = displayName; self.catNames = catNames
        self.rememberName = rememberName
        self.privateFarewellDay = privateFarewellDay; self.now = now
        self.hasPersonalPlus = hasPersonalPlus; self.hasExistingIdentity = hasExistingIdentity
        self.photoRuntimeEnabled = photoRuntimeEnabled; self.photoTransport = photoTransport; self.photoTrace = photoTrace
        self.moderationRecipient = moderationRecipient
        self.revocations = revocations; self.forgetRevoked = forgetRevoked; self.renewForEntrance = renewForEntrance
    }

    // MARK: 11/20 A device taken off by another iPhone of the same person

    private let revocations: (any GroupSecretStore)?
    /// What else points at the pair (the factory: its 機種変更 link).
    private let forgetRevoked: @MainActor (GroupDeviceRevocation.Pair) async -> Void
    /// The person's own create or join at the entrance: a fresh start (a new
    /// person and device) when the usual one was taken off (the factory:
    /// ProductionGroupWindowClient.startFreshAfterRevocation). Never by itself;
    /// coming back as the same person is 機種変更's alone.
    private let renewForEntrance: @MainActor () async throws -> Bool
    /// Counts the sessions let go of because their pair was taken off.
    private var revocationDetaches = 0
    /// A session was let go of and the screens have not been told yet
    /// (FamilyNotebookSharing: the notebook's entrance, its binding removed).
    private(set) var revokedDetachPending = false
    func takeRevokedDetach() -> Bool {
        defer { revokedDetachPending = false }
        return revokedDetachPending
    }

    /// The pair is marked on this iPhone (Keychain only, no network).
    func isRevoked(personID: String, deviceID: String) -> Bool {
        guard let revocations else { return false }
        return (try? GroupDeviceRevocation.isMarked(.init(personID: personID, deviceID: deviceID), in: revocations)) ?? true
    }

    /// The session's pair was taken off: nothing of it is used or shown
    /// again. The copy and its unsent writing stay on disk with that pair
    /// (the next session of another pair has its own); nothing is deleted.
    private func detachRevoked(_ context: FamilyNotebookSession) async {
        guard session === context else { return }
        session = nil; currentFamilyID = nil; lastMembers = []; memberNames = [:]; lastJoinResults = []
        photoMaterial = nil; photoClient = nil; shownPhotos = [:]; photoRetries = [:]; farewellPreviews = [:]
        needsAnotherPass = false; lastKeyObservation = ""
        pushRegistered = [:]; pushRemoved = []; pushFamilies = []
        revocationDetaches += 1; revokedDetachPending = true
        let pair = GroupDeviceRevocation.Pair(personID: context.identity.personID, deviceID: (try? context.identity.deviceID) ?? "")
        await forgetRevoked(pair)
    }

    /// 11/20: before the person's own create or join (never on a schedule).
    private func renewIfRevoked() async throws {
        let renewed: Bool
        do { renewed = try await renewForEntrance() }
        catch is CancellationError { throw CancellationError() }
        catch { throw Self.presentation(error) }
        // The next call opens a session with the new person, not the pair taken off.
        if renewed, let session, (try? session.isRevoked()) == true { await detachRevoked(session) }
    }
    /// 11/19 (機種変更 水準2): the recovery screen linked this iPhone to the
    /// person's notebook; the next call opens a session with the identity
    /// FamilyNotebookIdentityChoice now picks.
    private var restartRequested = false
    func restartSession() { restartRequested = true }
    /// A restart was asked and no read has opened the new session yet: a
    /// read that ends now belongs to the identity before it.
    var restartPending: Bool { restartRequested }

    // MARK: The notebook's own push registration (11/19)

    /// What GroupAdmissionService last saw: the token (nil: notifications are
    /// not allowed, so the registration is removed) and the APNs environment.
    private var pushPreference: (token: Data?, environment: String)?
    /// Sent this launch, per family: the token's digest, its environment and
    /// when it is sent again (the relay's lease is renewed as a まど's is).
    private var pushRegistered: [UUID: (digest: Data, environment: String, language: String?, renewAt: Date)] = [:]
    private var pushRemoved = Set<UUID>()
    private var pushing = false
    private var pushAgain: [UUID]?
    /// The families the last read says this iPhone's push is for: its own,
    /// or the ones it asked to join. Empty: nothing to register.
    private(set) var pushFamilies: [UUID] = []
    /// No permission or token has reached the notebook yet this launch.
    var needsPushPreference: Bool { pushPreference == nil && !pushFamilies.isEmpty }

    /// GroupAdmissionService, with the same permission and environment as the
    /// まど: allowed with a token registers it, not allowed removes it. The
    /// notebook's reads register it too once the family is known.
    func updatePushSubscription(token: Data?, environment: String) async {
        pushPreference = (token, environment)
        guard let session, !restartRequested, !pushFamilies.isEmpty else { return }
        await syncPush(session, families: pushFamilies)
    }
    /// Push is optional: a failure never stops a read, and the next read or
    /// token tries again.
    private func syncPush(_ context: FamilyNotebookSession, families: [UUID]) async {
        pushFamilies = families
        guard pushPreference != nil, !families.isEmpty else { return }
        if pushing { pushAgain = families; return }
        pushing = true; defer { pushing = false }
        var next: [UUID]? = families
        while let current = next, let preference = pushPreference {
            pushAgain = nil
            for family in current {
                if Task.isCancelled { return }
                // 11/20: a pair taken off registers nothing more.
                if (try? context.isRevoked()) != false { return }
                do {
                    if let token = preference.token {
                        let digest = GroupCanonical.hash(token)
                        if let saved = pushRegistered[family], saved.digest == digest, saved.environment == preference.environment,
                           saved.language == FamilyNotebookPushSubscription.language, saved.renewAt > now() { continue }
                        try await context.wire.pushSubscription(family: family, token: token, environment: preference.environment)
                        pushRegistered[family] = (digest, preference.environment, FamilyNotebookPushSubscription.language, now().addingTimeInterval(3600))
                        pushRemoved.remove(family)
                    } else {
                        guard !pushRemoved.contains(family) else { continue }
                        try await context.wire.pushSubscription(family: family, token: nil, environment: preference.environment)
                        pushRegistered[family] = nil; pushRemoved.insert(family)
                    }
                } catch { continue }
            }
            next = pushAgain
        }
    }
    /// Leaving or ending the family: its registration goes, whatever the permission.
    private func removePush(_ context: FamilyNotebookSession, family: UUID) async {
        pushRegistered[family] = nil; pushFamilies.removeAll { $0 == family }
        do {
            try await context.wire.pushSubscription(family: family, token: nil, environment: pushPreference?.environment ?? "")
            pushRemoved.insert(family)
        } catch {}
    }
    private func run<T>(_ action: (FamilyNotebookSession) async throws -> T) async throws -> T {
        guard !working else { throw FamilySharingError.unknownOutcome }
        working = true; defer { working = false }
        if restartRequested {
            restartRequested = false
            session = nil; currentFamilyID = nil; lastMembers = []; photoMaterial = nil; photoClient = nil
            // Another identity is another device to the relay.
            pushRegistered = [:]; pushRemoved = []; pushFamilies = []
        }
        do {
            let context: FamilyNotebookSession
            if let session { context = session } else { context = try await provider(); session = context }
            // 11/20: a pair already marked (by the まど, or an earlier read)
            // signs nothing more.
            if try context.isRevoked() {
                await detachRevoked(context)
                throw FamilySharingError.signInExpired
            }
            return try await action(context)
        } catch is CancellationError { throw CancellationError() }
        catch {
            // 11/20: this call's own reply said the pair was taken off (the
            // transport marked it first).
            if let context = session, (try? context.isRevoked()) == true { await detachRevoked(context) }
            throw Self.presentation(error)
        }
    }
    private static func presentation(_ error: Error) -> FamilySharingError {
        if let error = error as? FamilySharingError { return error }
        if let error = error as? FamilyNotebookTransportError, case .server(let code, _) = error {
            switch code {
            // 11/21: expired, replaced by a newer invitation, or the family
            // ended: the link is dead either way.
            case "family_notebook_invitation_unavailable": return .invitationRevoked
            case "family_notebook_already_in_family": return .alreadyInFamily
            case "family_notebook_member_limit": return .memberLimit
            default: break
            }
        }
        if error is FamilyNotebookCryptoError { return .unsupported }
        if let error = error as? FamilyNotebookError {
            switch error {
            case .staleConsent, .consentOperationConflict: return .farewellPreviewChanged
            case .sharingEnded: return .removedOrDissolved
            default: break
            }
        }
        return FamilyNotebookMembershipClient.presentation(error)
    }
    private func family(_ context: FamilyNotebookSession) async throws -> FamilyNotebookAdmissionClient.Family {
        guard let value = try await context.admission.directory().family else { throw FamilySharingError.removedOrDissolved }
        return value
    }
    private func payer(_ context: FamilyNotebookSession) async throws -> FamilyNotebookPayerState {
        let family = try await family(context)
        return try await context.membership.loadPayer(familyID: family.familyID, minimumGeneration: family.generation)
    }
    /// 11/20: this iPhone holds an identity the notebook could open with
    /// (the usual one or a recovered one): Keychain reads only, no network.
    func hasLocalIdentity() async -> Bool {
        (try? await hasExistingIdentity()) == true
    }

    func loadState() async throws -> FamilySharingState {
        guard try await hasExistingIdentity() else {
            // 11/20: the session's pair was taken off (the まど heard it first).
            if let session, (try? session.isRevoked()) == true { await detachRevoked(session) }
            currentFamilyID = nil; lastMembers = []; session = nil; photoMaterial = nil; photoClient = nil; pushFamilies = []
            return .notInFamily
        }
        lastSend = nil
        let retryHeld = retriesHeldOnce
        retriesHeldOnce = false
        let detachesBefore = revocationDetaches
        do {
        return try await run { context in
          do {
            needsAnotherPass = false; awaitingNewMember = false
            try await context.admission.resumePending()
            try await context.membership.resumePending(notebook: context.notebook)
            let directory = try await context.admission.directory()
            lastJoinResults = directory.joinRequests ?? []
            guard let family = directory.family else {
                // 11/18: one `family: null` is not proof (observedOutsideFamily).
                // Until it is, nothing changes here: the copy, the screens and
                // what waits to be sent stay, and the next pass asks again.
                guard try context.observedOutsideFamily(now: now()) else { throw FamilySharingError.serviceUnavailable }
                if let left = currentFamilyID { await removePush(context, family: left) }
                currentFamilyID = nil; lastMembers = []; photoMaterial = nil
                // 11/21: no family: no photo delivery of this iPhone can be sent.
                discardPhotoDeliveries(context)
                // 11/19: waiting to be let in, the relay tells this iPhone so.
                await syncPush(context, families: Array(Set(directory.pendingRequests.map(\.familyID)).sorted { $0.uuidString < $1.uuidString }.prefix(4)))
                return directory.pendingRequests.isEmpty ? .notInFamily : .pendingApproval
            }
            // Both reads use fresh signed requests. Validate the combined generation
            // before activation; concurrent reads never authorize stale membership.
            async let memberRead = context.admission.members(family.familyID)
            async let payerRead = context.membership.loadPayer(familyID: family.familyID, minimumGeneration: family.generation)
            let members = try await memberRead
            guard members.generation >= family.generation,
                  let own = members.members.first(where: { $0.personID == context.identity.personID }),
                  own.identityPublicKey == context.identity.personPublicKey else { throw FamilyNotebookTransportError.invalidResponse }
            let state = try await payerRead.validated(family: family.familyID.uuidString.lowercased(),
                person: context.identity.personID, minimumGeneration: members.generation)
            try context.observedInFamily()
            // 11/18: a copy that ended only on `family: null` comes back when the
            // same family, at this admission, lists this person and device in a
            // roster that verifies against this iPhone's pin. Leaving, ending
            // the family and a newer admission stay final.
            var resumedMaterial: FamilyNotebookKeyMaterial?
            if try context.mayResume(family: family.familyID, admittedGeneration: own.admittedGeneration) {
                guard let material = try await context.keys.prepare(family: family.familyID) else {
                    throw FamilySharingError.removedOrDissolved
                }
                try context.resume(family: family.familyID, admittedGeneration: own.admittedGeneration, roster: material.current)
                photoRetries = [:]
                resumedMaterial = material
            }
            let store = try context.activate(family: family.familyID, admittedGeneration: own.admittedGeneration)
            currentFamilyID = family.familyID; lastMembers = members.members
            memberNames = try await context.admission.knownNames(family: family.familyID)
            // 11/19: before the keys: a device still waiting for them is the
            // one the others' pushes are for once they are its.
            await syncPush(context, families: [family.familyID])
            // Paused sharing still has a real membership and a retained local
            // notebook. Do not turn a write-gate rejection into an endless spinner.
            if state.sharingStatus == .paused { return .inFamily(.init(role: state.role == .payer ? .payer : .member)) }
            let prepared: FamilyNotebookKeyMaterial?
            if let resumedMaterial { prepared = resumedMaterial } else { prepared = try await context.keys.prepare(family: family.familyID) }
            lastKeyObservation = await context.keys.observation
            guard let material = prepared else { needsAnotherPass = true; photoWritesWait = true; return .waitingForKeys }
            guard material.ready, !material.moreWork else {
                needsAnotherPass = true; photoWritesWait = true
                // 11/21: approving a person stopped every member's sync until
                // they opened the app and the approving iPhone signed them in.
                // A member whose roster verifies and who holds every key reads
                // on (no write: the outbox waits) and keeps the notebook open.
                guard material.readable else { return .waitingForKeys }
                awaitingNewMember = material.awaitsMember
                let sync = try FamilyNotebookSync(familyID: family.familyID, identity: context.identity, store: store,
                    network: context.wire, journal: context.journal, endpointID: context.endpoint.absoluteString)
                _ = try await sync.synchronize(current: material.current, history: material.history,
                                               keys: material.keys, uploads: false)
                return .inFamily(.init(role: state.role == .payer ? .payer : .member))
            }
            photoMaterial = .init(familyID: family.familyID, generation: members.generation, material: material)
            photoWritesWait = false
            let sync = try FamilyNotebookSync(familyID: family.familyID, identity: context.identity, store: store,
                network: context.wire, journal: context.journal, endpointID: context.endpoint.absoluteString)
            let result = try await sync.synchronize(current: material.current, history: material.history,
                                                    keys: material.keys, retryHeld: retryHeld)
            lastSend = result.paused || result.needsRotation ? nil
                : .sent(heldBack: result.heldBack, failure: result.heldFailure?.rawValue)
            needsAnotherPass = result.moreHistory || result.needsRotation
            if needsAnotherPass { return .waitingForKeys }
            return .inFamily(.init(role: state.role == .payer ? .payer : .member))
          } catch {
            // 11/16: the kind, before it becomes the screens' error.
            lastSend = .failed(FamilyNotebookSendFailure.kind(of: error).rawValue)
            throw error
          }
        }
        } catch {
            // 11/20: taken off by another iPhone of the same person: the
            // entrance, as for a person with no notebook; no error, no retry.
            if revocationDetaches != detachesBefore { lastSend = nil; return .notInFamily }
            throw error
        }
    }
    func loadPause() async throws -> FamilySharingPause? {
        try await run { context in
            // An existing member who just purchased/restored must connect that
            // verified billing credential before the relay can offer payer claim.
            // This neither creates family membership nor buys a subscription.
            _ = try await family(context)
            if hasPersonalPlus() { try await billing() }
            return FamilySharingPause(try await payer(context))
        }
    }

    private func farewellMapping(_ context: FamilyNotebookSession, tool: UUID) throws -> (FamilyNotebookStore, FamilyNotebookLocalMapping) {
        guard let store = context.notebook else { throw FamilySharingError.membershipChecking }
        let snapshot = try store.snapshot()
        guard !snapshot.sharingEnded else { throw FamilySharingError.removedOrDissolved }
        let mappings = snapshot.activeMappings.filter { $0.recordID == nil && $0.toolCatID == tool }
        guard let mapping = mappings.first, Set(mappings.map(\.familyCatID)).count == 1,
              Set(mappings.compactMap(\.profileID)).count <= 1 else { throw FamilySharingError.notAllowed }
        return (store, mapping)
    }
    private func farewellFamily(_ context: FamilyNotebookSession, store: FamilyNotebookStore) async throws -> FamilyNotebookAdmissionClient.Family {
        let value = try await family(context)
        let members = try await context.admission.members(value.familyID)
        let snapshot = try store.snapshot()
        guard value.familyID == snapshot.familyID,
              let own = members.members.first(where: { $0.personID == context.identity.personID }),
              own.identityPublicKey == context.identity.personPublicKey,
              members.generation == value.generation,
              context.matchesParticipation(family: value.familyID, admittedGeneration: own.admittedGeneration)
        else { throw FamilySharingError.farewellPreviewChanged }
        return value
    }
    private func sharedFarewell(_ snapshot: FamilyNotebookSnapshot, cat: UUID) -> (String?, FamilyNotebookAuthor?) {
        guard let field = snapshot.fieldState(for: .init(familyCatID: cat, field: .farewellDay)),
              !field.isDeleted, case .day(let day) = field.operation.value else { return (nil, nil) }
        return (day, FamilyNotebookAuthorName.shownAuthor(field.operation.author, operations: snapshot.operations, known: memberNames))
    }
    func loadFarewellSharing(toolCatID: UUID) async throws -> FamilyFarewellSharingState {
        try await run { context in
            let (store, mapping) = try farewellMapping(context, tool: toolCatID), snapshot = try store.snapshot()
            let decision = snapshot.farewellDecisions.last { $0.familyCatID == mapping.familyCatID && $0.personID == context.identity.personID }
            let shared = sharedFarewell(snapshot, cat: mapping.familyCatID)
            let pending = decision?.sharedOperationID.map { id in snapshot.outbox.contains { $0.id == id } } ?? false
            let ownDates = snapshot.operations.filter { operation in
                guard operation.target.familyCatID == mapping.familyCatID, operation.target.field == .farewellDay,
                      operation.author.personID == context.identity.personID, case .day = operation.value else { return false }
                return true
            }
            var possiblyShared = false
            for operation in ownDates {
                let attempted = try context.journal.read("op:family:" + operation.id.uuidString.lowercased()) != nil
                // A received/restored copy may have no local HTTP journal.
                // Absence of that journal never proves the date stayed private.
                let stillPendingHere = snapshot.outbox.contains { $0.id == operation.id }
                if attempted || !stillPendingHere || operation.version.deviceID != store.localDeviceID ||
                    snapshot.acknowledgements.contains(where: { $0.operationID == operation.id }) { possiblyShared = true }
            }
            return try .init(familyID: snapshot.familyID, familyCatID: mapping.familyCatID,
                localDay: privateFarewellDay(toolCatID, mapping.profileID), consentedDay: decision?.day,
                sharedDay: shared.0, sharedAuthor: shared.1,
                sharingPending: pending && decision?.day != nil, revocationPending: pending && decision?.day == nil,
                mayAlreadyHaveBeenShared: possiblyShared)
        }
    }
    func previewFarewellSharing(toolCatID: UUID) async throws -> FamilyFarewellPreview {
        try await run { context in
            let (store, mapping) = try farewellMapping(context, tool: toolCatID)
            let family = try await farewellFamily(context, store: store), snapshot = try store.snapshot()
            guard let day = try privateFarewellDay(toolCatID, mapping.profileID) else { throw FamilySharingError.farewellDayMissing }
            try FamilyNotebookCore.validate(target: .init(familyCatID: mapping.familyCatID, field: .farewellDay), value: .day(day))
            let shared = sharedFarewell(snapshot, cat: mapping.familyCatID)
            guard let name = snapshot.fieldState(for: .init(familyCatID: mapping.familyCatID, field: .name)),
                  !name.isDeleted, case .text(let catName) = name.operation.value else { throw FamilySharingError.notAllowed }
            let preview = FamilyFarewellPreview(id: UUID(), familyID: family.familyID, familyCatID: mapping.familyCatID,
                catName: catName, day: day, currentSharedDay: shared.0, currentSharedAuthor: shared.1, expiresAt: now().addingTimeInterval(600))
            farewellPreviews = farewellPreviews.filter { $0.value.preview.expiresAt > now() }
            farewellPreviews[preview.id] = .init(preview: preview, toolCatID: toolCatID, profileID: mapping.profileID,
                directory: store.localDirectory, generation: family.generation,
                sharedOperationID: snapshot.fieldState(for: .init(familyCatID: mapping.familyCatID, field: .farewellDay))?.operation.id)
            return preview
        }
    }
    func consentToShareFarewell(previewID: UUID, operationID: UUID) async throws {
        try await run { context in
            guard let store = context.notebook, try !store.snapshot().sharingEnded else { throw FamilySharingError.removedOrDissolved }
            if let saved = try store.farewellDecision(actionID: operationID) {
                guard saved.personID == context.identity.personID, saved.previewID == previewID, saved.day != nil else { throw FamilySharingError.farewellPreviewChanged }
                return // Durable receipt; a retry never renews a revoked decision.
            }
            guard let prepared = farewellPreviews[previewID], prepared.preview.expiresAt > now(),
                  prepared.directory == store.localDirectory else { throw FamilySharingError.farewellPreviewChanged }
            let (_, mapping) = try farewellMapping(context, tool: prepared.toolCatID)
            let family = try await farewellFamily(context, store: store)
            guard prepared.preview.expiresAt > now(), family.familyID == prepared.preview.familyID, family.generation == prepared.generation,
                  mapping.familyCatID == prepared.preview.familyCatID, mapping.profileID == prepared.profileID,
                  try privateFarewellDay(prepared.toolCatID, prepared.profileID) == prepared.preview.day else { throw FamilySharingError.farewellPreviewChanged }
            try store.consentFarewell(cat: mapping.familyCatID, day: prepared.preview.day,
                author: .init(personID: context.identity.personID, displayName: displayName()), previewID: previewID,
                expectedSharedOperationID: prepared.sharedOperationID, actionID: operationID, now: now())
        }
    }
    func revokeFarewellSharing(toolCatID: UUID, operationID: UUID) async throws {
        try await run { context in
            let (store, mapping) = try farewellMapping(context, tool: toolCatID)
            try store.revokeFarewell(cat: mapping.familyCatID,
                author: .init(personID: context.identity.personID, displayName: displayName()), actionID: operationID, now: now())
        }
    }
    private func admissionAllowed(_ context: FamilyNotebookSession) async throws {
        guard try await !context.membership.hasPendingOperation() else { throw FamilySharingError.unknownOutcome }
    }
    private func managementAllowed(_ context: FamilyNotebookSession) async throws {
        guard try await !context.admission.hasPendingOperation() else { throw FamilySharingError.unknownOutcome }
    }
    func createFamily(operationID: UUID) async throws {
        try await renewIfRevoked()
        try await run { context in
            try await admissionAllowed(context)
            // Reconcile a prior receipt even when current billing is unavailable.
            if try await !context.admission.hasPendingOperation() {
                guard try await context.admission.directory().family == nil else { throw FamilySharingError.alreadyInFamily }
                try await billing()
            }
            try await context.admission.create(operation: operationID)
        }
    }
    func createInvitation(operationID: UUID) async throws -> FamilyInvitation {
        try await run { context in
            try await admissionAllowed(context)
            let family = try await family(context), state = try await context.membership.loadPayer(familyID: family.familyID, minimumGeneration: family.generation)
            let prepared = try await context.keys.prepare(family: family.familyID)
            guard let material = prepared, material.ready, !material.moreWork else {
                // 11/21: the notebook stays open while a newly approved person
                // is not signed in (loadState), so 「招待する」 shows; it said
                // 「Plusを確認しています」 here.
                if prepared?.awaitsMember == true { throw FamilySharingError.awaitingNewMember }
                throw FamilySharingError.membershipChecking
            }
            return try await context.admission.invite(family: family.familyID, generation: state.generation,
                roster: material.current, payer: state.payerPersonId, name: displayName(), catNames: catNames(), operation: operationID)
        }
    }
    func previewInvitation(_ link: URL?) async throws -> FamilyInvitationPreview {
        guard let link else { throw FamilySharingError.invitationExpired }
        try await renewIfRevoked()
        return try await run { context in
            // 11/21: the invitation was made at a family generation that has
            // moved (someone was let in, or a newer invitation): the link no
            // longer opens. It used to say 「アプリを最新に」.
            do { return try await context.admission.preview(link) }
            catch FamilyNotebookCryptoError.stale { throw FamilySharingError.invitationRevoked }
        }
    }
    func join(_ invitation: FamilyInvitationPreview, operationID: UUID) async throws -> FamilyJoinResult {
        try await renewIfRevoked()
        return try await run { context in
            try await admissionAllowed(context)
            do { try await context.admission.join(invitation, name: displayName(), operation: operationID) }
            catch FamilyNotebookCryptoError.stale { throw FamilySharingError.invitationRevoked }
            catch FamilyNotebookTransportError.stale { throw FamilySharingError.invitationRevoked }
            return .pendingApproval
        }
    }
    func loadHandover() async throws -> FamilyPayerHandover {
        try await run { context in
            let family = try await family(context)
            return try await context.membership.loadHandover(familyID: family.familyID, minimumGeneration: family.generation)
        }
    }
    func nominatePayer(personID: String, expectedGeneration: Int64, operationID: UUID) async throws {
        try await run { context in
            try await managementAllowed(context); let family = try await family(context)
            try await context.membership.nominatePayer(familyID: family.familyID, personID: personID, expectedGeneration: expectedGeneration, operationID: operationID)
        }
    }
    func acceptPayer(nominationID: UUID, expectedGeneration: Int64, operationID: UUID) async throws {
        try await run { context in
            try await managementAllowed(context)
            if try await !context.membership.hasPendingOperation() { try await billing() }
            let family = try await family(context)
            try await context.membership.acceptPayer(familyID: family.familyID, nominationID: nominationID, expectedGeneration: expectedGeneration, operationID: operationID)
        }
    }
    func cancelPayerNomination(nominationID: UUID, expectedGeneration: Int64, operationID: UUID) async throws {
        try await run { context in
            try await managementAllowed(context); let family = try await family(context)
            try await context.membership.cancelPayerNomination(familyID: family.familyID, nominationID: nominationID, expectedGeneration: expectedGeneration, operationID: operationID)
        }
    }
    func claimPayer(operationID: UUID) async throws {
        try await run { context in
            try await managementAllowed(context)
            if try await !context.membership.hasPendingOperation() { try await billing() }
            let family = try await family(context)
            try await context.membership.claimPayer(familyID: family.familyID, expectedGeneration: family.generation, operationID: operationID)
        }
    }
    func removeMember(personID: String, operationID: UUID) async throws {
        try await run { context in
            try await managementAllowed(context); let family = try await family(context)
            try await context.membership.removeMember(familyID: family.familyID, personID: personID, expectedGeneration: family.generation, operationID: operationID)
        }
    }
    func leaveFamily(operationID: UUID) async throws -> FamilyExitResult { try await exit(operationID, dissolve: false) }
    func dissolveFamily(operationID: UUID) async throws -> FamilyExitResult { try await exit(operationID, dissolve: true) }
    private func exit(_ operation: UUID, dissolve: Bool) async throws -> FamilyExitResult {
        try await run { context in
            try await managementAllowed(context)
            if try await context.membership.hasPendingOperation() {
                do { try await context.membership.resumePending(notebook: context.notebook) }
                catch FamilySharingError.unknownOutcome { return .pending }
                // A resumed management action may have been a different one.
                if try context.notebook?.snapshot().sharingEnded == true {
                    if let left = try context.notebook?.snapshot().familyID { await removePush(context, family: left) }
                    return .confirmed
                }
            }
            let family = try await family(context), members = try await context.admission.members(family.familyID)
            guard let own = members.members.first(where: { $0.personID == context.identity.personID }) else { throw FamilySharingError.notAllowed }
            let store = try context.activate(family: family.familyID, admittedGeneration: own.admittedGeneration)
            // 11/20: leaving ends the outbox for good (endSharing), so what was
            // written just before goes first, once. Ending the family for all
            // has no one left to read it, so nothing is sent then.
            var generation = members.generation
            if !dissolve, await sendBeforeLeaving(context, family: family.familyID, store: store) {
                // The keys' step may have moved the family on; leave from where it is now.
                generation = try await context.admission.members(family.familyID).generation
            }
            let result = try await (dissolve
                ? context.membership.dissolveFamily(familyID: family.familyID, expectedGeneration: generation, operationID: operation, notebook: store)
                : context.membership.leaveFamily(familyID: family.familyID, expectedGeneration: generation, operationID: operation, notebook: store))
            // 11/19: out of the family, its pushes stop for this iPhone.
            if result == .confirmed { await removePush(context, family: family.familyID) }
            return result
        }
    }
    /// One pass of the usual read and send (FamilyNotebookSync.synchronize:
    /// at most 64 writes, the same operation IDs, so a write the relay already
    /// took is not sent twice), only when something waits. Best effort: a
    /// failure, a pause or keys still moving leave it unsent, and leaving
    /// goes on as before. Inside run(), so no other pass overlaps it.
    /// Returns whether it reached the relay (false: nothing waited).
    private func sendBeforeLeaving(_ context: FamilyNotebookSession, family: UUID, store: FamilyNotebookStore) async -> Bool {
        guard (try? store.pendingOperations().isEmpty) == false else { return false }
        do {
            guard let material = try await context.keys.prepare(family: family), material.ready, !material.moreWork else { return true }
            let sync = try FamilyNotebookSync(familyID: family, identity: context.identity, store: store,
                network: context.wire, journal: context.journal, endpointID: context.endpoint.absoluteString)
            _ = try await sync.synchronize(current: material.current, history: material.history, keys: material.keys)
        } catch {}
        return true
    }
    func pendingRequests() async throws -> [FamilyNotebookJoinRequest] {
        try await run { context in
            let family = try await family(context), result = try await context.admission.requests(family.familyID)
            requestsElsewhere = result.elsewhere
            return try await result.requests.asyncNames(context.admission, family: family.familyID, generation: result.generation)
        }
    }
    func decide(requestID: UUID, approve: Bool, operationID: UUID) async throws {
        try await run { context in
            try await admissionAllowed(context)
            // A pending approval already contains the explicitly selected root;
            // resolve it before a consumed request disappears from the list.
            if try await context.admission.hasPendingOperation() {
                try await context.admission.resumePending()
                throw FamilySharingError.staleRoster // Reload; do not claim this newly selected request was approved.
            }
            let family = try await family(context), result = try await context.admission.requests(family.familyID)
            guard let request = result.requests.first(where: { $0.requestID == requestID }) else { throw FamilySharingError.staleRoster }
            try await context.admission.decide(family: family.familyID, request: request, generation: result.generation, approve: approve, operation: operationID)
        }
    }
}

/// 11/17: one family cat's representative photo, as the screens get it.
enum FamilyNotebookPhotoLoad: Equatable, Sendable {
    /// Pixels to show on the cat's page only: never the photo list, a
    /// widget, the archive or the library.
    case shown(assetID: UUID, authorID: String, jpeg: Data)
    /// This person chose not to show this author's photos here.
    case hidden(authorID: String)
    /// None, cleared, reported, stopped or replaced: のわ again.
    case none
}

/// 11/19: the relay's answer about the representative photo (its own gate).
enum FamilyPhotoServerState: Equatable, Sendable { case unknown, on, off }

enum FamilyNotebookPhotoFailure: Error, Equatable {
    /// 「家族の手帳の写真が上限です」.
    case limited
    case failed
    /// Off, or nothing to send (no shown photo, no moderation recipient).
    case unavailable
}

/// 11/17: the representative photo (FamilyNotebookRepresentativePhotoClient
/// behind it). Every call starts from a person's tap or a page that is shown;
/// nothing here sends a photo by itself. Off (`photoRuntimeEnabled` false),
/// every call throws before any network.
@available(iOS 17.0, macOS 14.0, *)
extension ProductionFamilyNotebookSharingService {
    var representativePhotosEnabled: Bool { photoRuntimeEnabled && photoServer != .off }
    /// 11/19: the creator's photo can be written now (the family's keys of
    /// the last pass are here); no network.
    var representativePhotoWritable: Bool {
        representativePhotosEnabled && photoMaterial != nil && !photoWritesWait && session?.notebook != nil
    }

    /// 11/21: a delivery this session cannot send again is let go from the
    /// photo journal (up to ~200 KB each, kept for good before): delivered,
    /// replaced by a newer one, refused for good, or of a family this iPhone
    /// is no longer in. Only deliveries; reports, choices and the cache stay.
    fileprivate func discardPhotoDeliveries(_ session: FamilyNotebookSession) {
        let folder = photoJournalDirectory(session)
        guard FileManager.default.fileExists(atPath: folder.path),
              let journal = try? GroupOperationStore(directory: folder, maximumRecordBytes: 2_100_000) else { return }
        try? FamilyNotebookRepresentativePhotoClient.discardDeliveries(in: journal, except: [])
        photoRetries = [:]
    }
    fileprivate func photoJournalDirectory(_ session: FamilyNotebookSession) -> URL {
        session.directory.deletingLastPathComponent().appendingPathComponent("representative-photo", isDirectory: true)
    }

    /// 11/19: an answer from the relay's photo routes. A served call opens
    /// it; only its own 503 `photo_feature_disabled` closes it; anything else
    /// leaves what was known.
    fileprivate func notePhotoServer(_ error: Error?) {
        guard let error else { photoServer = .on; return }
        if case FamilyNotebookTransportError.server(let code, let status) = error,
           code == "photo_feature_disabled", status == 503 { photoServer = .off }
    }

    /// 11/19: one read of the slots, only while the relay's answer is not
    /// known (FamilyRepresentativePhotos, once a family cat is on screen).
    func probeRepresentativePhotos() async {
        guard photoServer == .unknown, let context = try? photoContext() else { return }
        do { _ = try await context.client.slots(); notePhotoServer(nil) }
        catch { notePhotoServer(error) }
    }
    var personID: String? { session?.identity.personID }

    fileprivate func photoContext() throws -> (session: FamilyNotebookSession, store: FamilyNotebookStore, material: PhotoMaterial,
                                          client: FamilyNotebookRepresentativePhotoClient, journal: any GroupSecretStore) {
        guard representativePhotosEnabled else { throw FamilyNotebookPhotoFailure.unavailable }
        guard let session, let store = session.notebook, let material = photoMaterial,
              let snapshot = try? store.snapshot(), !snapshot.sharingEnded, snapshot.familyID == material.familyID,
              // 11/20: no photo call for a pair taken off (the next read lets it go).
              (try? session.isRevoked()) == false
        else { throw FamilySharingError.membershipChecking }
        if let photoClient, photoClient.familyID == material.familyID {
            return (session, store, material, photoClient.client, photoClient.journal)
        }
        // Its own journal beside the notebook's: ciphertext, receipts and this
        // person's 「表示しない」, never the notebook's keys. 11/20: the
        // 「表示しない」 and reported photos also in the notebook's Keychain,
        // so deleting the app does not show them again.
        let journal = try GroupOperationStore(directory: photoJournalDirectory(session), maximumRecordBytes: 2_100_000)
        let client = FamilyNotebookRepresentativePhotoClient(familyID: material.familyID, endpoint: session.endpoint,
            identity: session.identity, transport: photoTransport, journal: journal, runtimeEnabled: photoRuntimeEnabled,
            kept: session.secrets)
        // 11/21: what this session cannot send again (another family's, or
        // one from before this launch: 「もう一度」 sends only this session's).
        try? FamilyNotebookRepresentativePhotoClient.discardDeliveries(in: journal, except: Set(photoRetries.values))
        photoClient = (material.familyID, client, journal)
        return (session, store, material, client, journal)
    }

    /// The reference in the verified notebook and who wrote it; nil: none or cleared.
    private func photoReference(_ snapshot: FamilyNotebookSnapshot, cat: UUID, familyID: UUID) throws
        -> (reference: FamilyNotebookRepresentativePhotoReference, authorID: String)? {
        guard let field = snapshot.fieldState(for: .init(familyCatID: cat, field: .representativePhoto)),
              !field.isDeleted, case .text(let text) = field.operation.value else { return nil }
        let reference = try GroupWire.decode(FamilyNotebookRepresentativePhotoReference.self, Data(text.utf8))
        try reference.validate()
        guard reference.slotID == FamilyNotebookRepresentativePhotoCrypto.slotID(familyID: familyID, catID: cat)
        else { throw FamilyNotebookCryptoError.untrusted }
        return (reference, field.operation.author.personID)
    }

    /// The roster of an earlier key epoch, through the chain to the current one.
    private func photoRoster(_ material: FamilyNotebookKeyMaterial, epoch: Int) throws -> VerifiedFamilyNotebookRoster {
        var context = FamilyNotebookKeyContext.current(material.current)
        while context.source.roster.epoch > epoch {
            guard let previous = material.history[context.source.roster.epoch - 1] else { throw FamilyNotebookCryptoError.untrusted }
            context = try context.previous(previous)
        }
        guard context.source.roster.epoch == epoch else { throw FamilyNotebookCryptoError.untrusted }
        return context.source
    }

    /// Who delivered the cat's photo, from this copy only (no network).
    func representativePhotoAuthor(familyCatID: UUID) -> String? {
        guard photoRuntimeEnabled, let familyID = photoMaterial?.familyID,
              let snapshot = try? session?.notebook?.snapshot() else { return nil }
        do { return try photoReference(snapshot, cat: familyCatID, familyID: familyID)?.authorID } catch { return nil }
    }

    /// The photo the cat's reference points to, from this copy only (no network).
    func representativePhotoAsset(familyCatID: UUID) -> UUID? {
        guard photoRuntimeEnabled, let familyID = photoMaterial?.familyID,
              let snapshot = try? session?.notebook?.snapshot() else { return nil }
        do { return try photoReference(snapshot, cat: familyCatID, familyID: familyID)?.reference.assetID } catch { return nil }
    }

    /// The photos to show. A cat missing from the answer could not be read
    /// this time: the screen keeps what it shows. Thrown: nothing was read.
    func representativePhotos(familyCatIDs: [UUID]) async throws -> [UUID: FamilyNotebookPhotoLoad] {
        let context = try photoContext()
        let snapshot = try context.store.snapshot()
        var result: [UUID: FamilyNotebookPhotoLoad] = [:]
        var references: [UUID: (reference: FamilyNotebookRepresentativePhotoReference, authorID: String)] = [:]
        for cat in familyCatIDs {
            do {
                if let found = try photoReference(snapshot, cat: cat, familyID: context.material.familyID) { references[cat] = found }
                else { result[cat] = FamilyNotebookPhotoLoad.none }
            } catch { continue }
        }
        guard !references.isEmpty else { return result }
        let hidden = try await context.client.hiddenAuthors()
        let slots: [FamilyNotebookRepresentativePhotoClient.Slot]
        do { slots = try await context.client.slots(); notePhotoServer(nil) }
        catch { notePhotoServer(error); throw error }
        for (cat, found) in references {
            if hidden.contains(found.authorID) { result[cat] = .hidden(authorID: found.authorID); continue }
            guard let slot = slots.first(where: { $0.slotID == found.reference.slotID }), let asset = slot.assetID else {
                result[cat] = FamilyNotebookPhotoLoad.none; continue
            }
            // A newer photo than this copy has read: keep what is shown until the next read.
            guard asset == found.reference.assetID else { continue }
            do {
                let roster = try photoRoster(context.material.material, epoch: found.reference.keyEpoch)
                if let jpeg = try await context.client.image(slot: slot, reference: found.reference, roster: roster,
                                                             verifiedAuthorID: found.authorID) {
                    shownPhotos[asset] = jpeg
                    result[cat] = .shown(assetID: asset, authorID: found.authorID, jpeg: jpeg)
                } else {
                    shownPhotos[asset] = nil
                    result[cat] = FamilyNotebookPhotoLoad.none
                }
            } catch is CancellationError { throw CancellationError() } catch { continue }
        }
        return result
    }

    /// 11/19: the creator's iPhone only, by itself (FamilyRepresentativePhotos
    /// .syncCreatorPhotos). The client keeps the encrypted delivery, and the
    /// next try sends the same one.
    func deliverRepresentativePhoto(familyCatID: UUID, source: Data) async throws {
        let trace = photoTrace
        let context: (session: FamilyNotebookSession, store: FamilyNotebookStore, material: PhotoMaterial,
                      client: FamilyNotebookRepresentativePhotoClient, journal: any GroupSecretStore)
        do {
            context = try photoContext()
            // 11/21: keys not ready (a newly approved person not signed in):
            // nothing is sealed now; a later pass that writes sends it.
            guard !photoWritesWait else { throw FamilySharingError.membershipChecking }
        }
        catch { trace(.init(stage: .contextUnavailable, code: Self.photoTraceCode(error))); throw error }
        guard let author else { trace(.init(stage: .authorMissing)); throw FamilySharingError.signInExpired }
        let snapshot = try context.store.snapshot()
        guard snapshot.activeMappings.contains(where: { $0.familyCatID == familyCatID }) else {
            trace(.init(stage: .catNotInNotebook)); throw FamilySharingError.notAllowed
        }
        let current = context.material.material.current
        guard let key = context.material.material.keys[current.roster.epoch] else {
            trace(.init(stage: .keyMissing)); throw FamilySharingError.membershipChecking
        }
        trace(.init(stage: .keyReady))
        let slotID = FamilyNotebookRepresentativePhotoCrypto.slotID(familyID: context.material.familyID, catID: familyCatID)
        let revision: Int
        do { revision = try await context.client.slots().first { $0.slotID == slotID }?.revision ?? 0; notePhotoServer(nil) }
        catch {
            notePhotoServer(error)
            trace(.init(stage: .stateListFailed, status: Self.photoTraceStatus(error), code: FamilyPhotoDeliveryLog.code(of: error)))
            throw Self.photoFailure(error)
        }
        trace(.init(stage: .stateListed))
        let target = FamilyNotebookTarget(familyCatID: familyCatID, field: .representativePhoto)
        let pending: FamilyNotebookRepresentativePhotoClient.Pending
        do {
            pending = try FamilyNotebookRepresentativePhotoClient.prepare(source: source, familyID: context.material.familyID,
                catID: familyCatID, expectedRevision: revision, generation: context.material.generation,
                nextClock: snapshot.clock + 1, author: author, identity: context.session.identity, roster: current,
                epochKey: key, observedOperationIDs: FamilyNotebookCore.observedFrontier(target: target, operations: snapshot.operations))
        } catch { trace(.init(stage: .prepareFailed, code: FamilyPhotoDeliveryLog.code(of: error))); throw error }
        trace(.init(stage: .imagePrepared))
        // 11/21: a newer photo of the cat replaces the one still waiting.
        if let replaced = photoRetries[familyCatID] { try? await context.client.discardDelivery(replaced) }
        photoRetries[familyCatID] = pending.reservation.operationID
        try await send(pending, context.client, context.store, context.material.material)
        photoRetries[familyCatID] = nil
    }

    /// A delivery stopped after it was prepared: the next try sends that one.
    func hasPendingRepresentativePhoto(familyCatID: UUID) -> Bool { photoRetries[familyCatID] != nil }

    /// The same encrypted delivery, never a second one. When it is no longer
    /// waiting, it is forgotten (the next try starts over from the photo).
    func retryRepresentativePhoto(familyCatID: UUID) async throws {
        let context = try photoContext()
        guard !photoWritesWait else { throw FamilySharingError.membershipChecking }
        guard let id = photoRetries[familyCatID] else {
            photoTrace(.init(stage: .retryNothingPending)); throw FamilyNotebookPhotoFailure.failed
        }
        guard let pending = try await context.client.pendingDeliveries().first(where: { $0.reservation.operationID == id }) else {
            photoRetries[familyCatID] = nil
            photoTrace(.init(stage: .retryNothingPending)); throw FamilyNotebookPhotoFailure.failed
        }
        // 11/21: sealed for a family generation or key that has moved on (a
        // person let in since): the relay refuses it every time. Forgotten,
        // so the next try starts over from the photo instead of failing on.
        guard pending.reservation.expectedGeneration == context.material.generation,
              pending.reservation.keyEpoch == context.material.material.current.roster.epoch else {
            try? await context.client.discardDelivery(id)
            photoRetries[familyCatID] = nil
            photoTrace(.init(stage: .retryNothingPending)); throw FamilyNotebookPhotoFailure.failed
        }
        try await send(pending, context.client, context.store, context.material.material)
        photoRetries[familyCatID] = nil
    }

    private func send(_ pending: FamilyNotebookRepresentativePhotoClient.Pending, _ client: FamilyNotebookRepresentativePhotoClient,
                      _ store: FamilyNotebookStore, _ material: FamilyNotebookKeyMaterial) async throws {
        do { try await client.deliver(pending, trace: photoTrace) }
        catch {
            // 11/21: the relay's final no to this sealed delivery: it is not
            // sent again (「もう一度」 starts over from the photo).
            if case FamilyNotebookTransportError.server(let code, _) = error,
               ["key_epoch_pending", "revision_conflict", "photo_retired"].contains(code) {
                photoRetries = photoRetries.filter { $0.value != pending.reservation.operationID }
                // 11/21: and its sealed copy leaves the journal.
                try? await client.discardDelivery(pending.reservation.operationID)
            }
            notePhotoServer(error)
            photoTrace(.init(stage: .deliveryFailed, status: Self.photoTraceStatus(error), code: FamilyPhotoDeliveryLog.code(of: error)))
            throw Self.photoFailure(error)
        }
        // 11/21: delivered: its record is not needed again (only 「もう一度」
        // of this session would send the same one).
        try? await client.discardDelivery(pending.reservation.operationID)
        // Into this copy at once, as a received operation: its clock moves
        // past it, and the next read finds the reference here.
        if let key = material.keys[pending.reservation.keyEpoch],
           let roster = try? photoRoster(material, epoch: pending.reservation.keyEpoch),
           let received = try? FamilyNotebookOperationCrypto.openRetaining(pending.operation, roster: roster, key: key) {
            try? store.receiveRetaining([received])
        }
    }

    /// 11/21: a 4xx answer to a report that sending the same one again can
    /// never change (not sign-in, not too many, not an upgrade).
    static func reportRefusedForGood(_ error: Error) -> Bool {
        guard case FamilyNotebookTransportError.server(let code, let status) = error,
              (400...499).contains(status), ![401, 403, 408, 429].contains(status) else { return false }
        return !["rate_limited", "invalid_authentication", "report_gate_changed", "upgrade_required",
                 "photo_protocol_upgrade_required"].contains(code)
    }

    private static func photoTraceStatus(_ error: Error) -> Int? {
        if case FamilyNotebookTransportError.server(_, let status) = error { return status }
        return nil
    }

    /// The fixed word for a local failure before the network (FamilyPhotoDeliveryLog).
    private static func photoTraceCode(_ error: Error) -> String {
        if let error = error as? FamilySharingError {
            switch error {
            case .membershipChecking: return "membership_checking"
            case .signInExpired: return "sign_in_expired"
            case .notAllowed: return "not_allowed"
            default: return "sharing_other"
            }
        }
        if let error = error as? FamilyNotebookPhotoFailure {
            switch error {
            case .unavailable: return "photo_off"
            case .failed: return "photo_failed"
            case .limited: return "photo_limited"
            }
        }
        return FamilyPhotoDeliveryLog.code(of: error)
    }

    private static func photoFailure(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if case FamilyNotebookTransportError.server(let code, _) = error, code == "photo_slots_full" {
            return FamilyNotebookPhotoFailure.limited
        }
        return FamilyNotebookPhotoFailure.failed
    }

    /// 11/19: the creator took the key photo away: an ordinary notebook write
    /// (the sync sends it with its clearPhoto effect). The next pass sends it.
    func clearRepresentativePhoto(familyCatID: UUID) throws {
        let context = try photoContext()
        guard let author else { throw FamilySharingError.signInExpired }
        _ = try context.store.edit(target: .init(familyCatID: familyCatID, field: .representativePhoto), value: .clear, author: author)
    }

    func hideRepresentativePhotos(of personID: String) async throws { try await photoContext().client.hideAuthor(personID) }
    func showRepresentativePhotos(of personID: String) async throws { try await photoContext().client.unhideAuthor(personID) }

    /// The photo shown, encrypted for the team only after the person chose a
    /// reason and 「送る」. The encrypted report is kept until it is received,
    /// so 「もう一度送る」 sends the same one. Returns the report's number.
    func reportRepresentativePhoto(assetID: UUID, reasonCode: String) async throws -> String {
        let context = try photoContext()
        let account = "op:fp:report:" + assetID.uuidString.lowercased()
        let pending: FamilyNotebookRepresentativePhotoClient.PendingReport
        if let saved = try context.journal.read(account) {
            pending = try GroupWire.decode(FamilyNotebookRepresentativePhotoClient.PendingReport.self, saved)
        } else {
            guard let jpeg = shownPhotos[assetID], let recipient = moderationRecipient() else { throw FamilyNotebookPhotoFailure.unavailable }
            pending = try await context.client.prepareReport(canonicalJPEG: jpeg, assetID: assetID, reasonCode: reasonCode,
                moderationKeyID: recipient.keyID, moderationPublicKey: recipient.publicKey)
            try context.journal.write(GroupWire.encode(pending), account: account, createOnly: true)
        }
        let receipt: FamilyNotebookRepresentativePhotoClient.ReportReceipt
        do { receipt = try await context.client.report(pending) }
        catch {
            // 11/21: the relay's final no to this kept report (too old a
            // consent, the photo no longer reportable, a retired key...): it
            // is let go, so the next 「送る」 makes a new one from the photo
            // shown, and the report sheet says it once. Kept otherwise.
            guard Self.reportRefusedForGood(error) else { throw error }
            try? context.journal.remove(account)
            throw FamilyNotebookPhotoFailure.unavailable
        }
        try? context.journal.remove(account)
        shownPhotos[assetID] = nil
        return receipt.reportID
    }
}

struct FamilyNotebookJoinRequest: Equatable, Sendable {
    let id: UUID, personID: String, displayName: String, generation: Int64
}
private extension Array where Element == FamilyNotebookAdmissionClient.Request {
    func asyncNames(_ client: FamilyNotebookAdmissionClient, family: UUID, generation: Int64) async throws -> [FamilyNotebookJoinRequest] {
        var result: [FamilyNotebookJoinRequest] = []
        for request in self {
            result.append(try await .init(id: request.requestID, personID: request.personID,
                displayName: client.requestName(request, family: family), generation: generation))
        }
        return result
    }
}

/// 11/20: the name a member writes under when this iPhone has no remembered
/// one (an iPhone whose name was lost from UserDefaults before
/// GroupRememberedName kept it in the Keychain; the keys and membership stay).
extension FamilyNotebookAuthorName {
    /// The names this person's own writing in the notebook carries, newest first.
    static func written(by personID: String, in snapshot: FamilyNotebookSnapshot?) -> [String] {
        (snapshot?.operations ?? []).filter { $0.author.personID == personID }
            .sorted { $0.version > $1.version }.map(\.author.displayName)
    }

    /// The newest valid name of the person's own writing, else the name the
    /// family's admission gave this iPhone; either is kept as the remembered
    /// name. Neither known: `unnamed`, not kept, so a later read can still
    /// find the real one.
    static func recovered(written: [String], known: String?) -> (name: String, remember: Bool) {
        let candidates = written + (known.map { [$0] } ?? [])
        for candidate in candidates where candidate != unnamed {
            if let name = try? GroupWire.name(candidate) { return (name, true) }
        }
        return (unnamed, false)
    }
}
