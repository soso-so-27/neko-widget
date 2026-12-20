import SwiftUI

/// Test builds only: the family notebook, working on this iPhone alone.
///
/// 「この子のこと」 stays the record every tool reads. The notebook is the
/// family's layer over it (Codex's local model): making the family copies
/// 「この子のこと」, 病院で見せる and 預けるとき in once (the originals stay as
/// they are); after that every save of 「この子のこと」 goes into the notebook,
/// and what the family writes comes back into 「この子のこと」. Nothing is sent:
/// there is no server yet, so "the family" is tried with the test buttons.
@MainActor
final class FamilyNotebookPrototype: ObservableObject {
    static let shared = FamilyNotebookPrototype()

    private static let familyKey = "debug.familyNotebook.familyID.v1"
    private static let deviceKey = "debug.familyNotebook.deviceID.v1"
    private static let seenKey = "debug.familyNotebook.seenClock.v1"
    private static let undoKey = "debug.familyNotebook.tryoutUndo.v1"
    private static let removedKey = "debug.familyNotebook.removedMembers.v1"
    private static let joinedKey = "debug.familyNotebook.joined.v1"
#if DEBUG
    /// `--isolated-app-records`: the test notebook also starts empty, is kept
    /// with this launch's isolated records and is never remembered, whatever
    /// earlier UI tests on the same Simulator made (a family seeded by one
    /// harness used to show its cats as pages of the この子 tab in the next).
    private static let isolated = CommandLine.arguments.contains("--isolated-app-records")
#else
    private static let isolated = false
#endif

    @Published private(set) var snapshot: FamilyNotebookSnapshot?
    @Published var message: String?
    /// Counts each time the family's writing was put into 「この子のこと」,
    /// so an open page can show it instead of keeping what it had.
    @Published private(set) var familyWritesToCatCare = 0

    private var store: FamilyNotebookStore?
    private var realAuthor: FamilyNotebookAuthor?
    private var realMemberIDs: [String] = []
    private var applyingRemote = false
    private var notebookObserver: NSObjectProtocol?
    private var readableObserver: NSObjectProtocol?
    private static let bindingKey = FamilyNotebookLocalBinding.key
    var isReal: Bool { FamilyNotebookServiceFactory.productionRequested }
    var currentAuthor: FamilyNotebookAuthor? { isReal ? realAuthor : Self.me }
    func isMe(_ author: FamilyNotebookAuthor) -> Bool { author.personID == currentAuthor?.personID }
    private func writer() throws -> FamilyNotebookAuthor {
        guard let value = currentAuthor else { throw FamilySharingError.signInExpired }; return value
    }
    private var currentSeenKey: String {
        guard isReal, let id = snapshot?.familyID, let person = realAuthor?.personID else { return Self.seenKey }
        return "familyNotebook.seen.v1." + person + "." + id.uuidString.lowercased() + "." + (store?.localDirectory.lastPathComponent ?? "")
    }

    static let me = FamilyNotebookAuthor(personID: "this-iphone", displayName: NSLocalizedString("あなた", comment: ""))
    /// The other person in the test buttons. Not a real member.
    static var tryout: FamilyNotebookAuthor {
        FamilyNotebookAuthor(personID: "tryout-family", displayName: CommandLine.arguments.contains("--localized-family-entry") ? "Alex" : "家族（試し）")
    }
    private static let tryoutDevice = "tryout-device"

    /// The items of 「この子のこと」 that go back and forth one by one.
    static let catFields: [FamilyNotebookField] = [
        .name, .sex, .neutered, .indoorOnly, .birthday, .adoptionDay, .coat, .marks, .microchip,
        .conditions, .allergyStatus, .allergyText, .specialDiet, .water, .litter, .temperament,
        .vetName, .vetPhone, .vetNote]

    var hasFamily: Bool { snapshot.map { !$0.sharingEnded } ?? false }
    /// 11/18: ended without proof (FamilyNotebookEndReason.mayResume): the
    /// schedule still asks the family, and a verified answer reopens it.
    var mayResumeEndedNotebook: Bool {
        isReal && snapshot.map { $0.sharingEnded && FamilyNotebookEndReason.mayResume($0.endedReason) } == true
    }

    /// This iPhone joined someone's family instead of making one. Everyone
    /// can invite and leave; only the payer removes others or dissolves it.
    var joinedSomeonesFamily: Bool { hasFamily && UserDefaults.standard.bool(forKey: Self.joinedKey) }

    /// The cats an invitation shows (test builds: this iPhone's own).
    var catNames: [String] {
        if isReal { return familyCats.map(\.name) }
        return (CatCareStore.shared.state?.cats ?? []).compactMap { $0.name?.value }.filter { !$0.isEmpty }
    }

    struct FamilyCat: Identifiable { let id: UUID; let toolID: UUID; let name: String }
    var familyCats: [FamilyCat] {
#if DEBUG
        if let fixtureCats { return fixtureCats.map { FamilyCat(id: $0.id, toolID: $0.toolID, name: $0.name) } }
#endif
        guard let snapshot else { return [] }
        return FamilyNotebookCatCareBridge.listedCats(in: snapshot).map { cat in
            FamilyCat(id: cat.familyCatID, toolID: cat.toolCatID, name: name(of: cat.familyCatID))
        }
    }

    /// 11/19: the notebook's list of cats in the family's order
    /// (FamilyNotebookCatOrder, worked out on each read), not in the order
    /// this iPhone happened to keep them.
    var orderedFamilyCats: [FamilyCat] {
        let cats = familyCats
        let places = Dictionary(familyOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return cats.enumerated().sorted { a, b in
            (places[a.element.id] ?? Int.max, a.offset) < (places[b.element.id] ?? Int.max, b.offset)
        }.map { $0.element }
    }

    /// The page of this iPhone a family cat is linked to, if any.
    func linkedProfile(of cat: UUID) -> UUID? {
        snapshot.flatMap { FamilyNotebookCatLink.linkedProfile(cat, in: $0) }
    }

    /// The family cats while this iPhone is in the family. 11/15: after
    /// leaving (or the family ending) the kept copy stays for the notebook's
    /// own screens, but no page of another home's cat stays in この子.
    var activeFamilyCats: [FamilyCat] {
#if DEBUG
        if fixtureCats != nil { return familyCats }
#endif
        return hasFamily ? familyCats : []
    }

    // MARK: The same cat on this iPhone (11/15, FamilyNotebookCatLink)

    private static let linkAnswersKey = FamilyCatLinkAnswersMemory.defaultsKey
    /// 11/20: the answers' Keychain copy was compared in this process.
    private var linkAnswersChecked = false
    /// The answers in UserDefaults with a copy in this iPhone's device-only
    /// Keychain (FamilyCatLinkAnswersMemory), so deleting the app does not ask
    /// 「同じ子ですか」 again. Review captures' sample cats keep no copy.
    private var linkAnswers: FamilyCatLinkAnswersMemory {
        let key = Self.linkAnswersKey
        var keeps = isReal
#if DEBUG
        if fixtureCats != nil { keeps = false }
#endif
        return FamilyCatLinkAnswersMemory(defaults: { UserDefaults.standard.stringArray(forKey: key) },
            setDefaults: { UserDefaults.standard.set($0, forKey: key) },
            keychain: {
                guard keeps else { return nil }
                return try? GroupKeychainStore(namespace: GroupWindowClientProvider.namespace + FamilyCatLinkAnswersMemory.namespaceSuffix)
            })
    }
    /// Asked and closed without an answer: not asked again until next launch.
    private var closedLinkQuestions = Set<UUID>()
    /// This iPhone's cats as この子 last drew them (their photos), for the
    /// question asked from the notebook too. Not saved.
    var deviceCats: [CatProfilePresentation] = []
#if DEBUG
    /// Review captures only: family cats without a notebook (sample names).
    private(set) var fixtureCats: [FamilyNotebookCatLink.Unlinked]?
    func useFixtureFamilyCats(_ names: [String], scenario: Int) {
        fixtureCats = names.enumerated().map { index, name in
            let id = UUID(uuidString: String(format: "FA417000-%04X-4000-8000-%012X", scenario & 0xFFFF, index))!
            let tool = UUID(uuidString: String(format: "FA417001-%04X-4000-8000-%012X", scenario & 0xFFFF, index))!
            return .init(id: id, toolID: tool, name: name)
        }
        // A family-shared 旅立った日 for the first cat (review capture only).
        if CommandLine.arguments.contains("--cat-home-stress-family-farewell"), let first = fixtureCats?.first,
           let day = Calendar.nekoGregorian.date(byAdding: .day, value: -20, to: Date()).flatMap({ CatCareDay(date: $0) }) {
            familyFarewellDays = ["tool-" + first.toolID.uuidString: day]
            CatFarewell.familyDays = familyFarewellDays
        }
        objectWillChange.send()
    }
#endif

    /// Family cats with no cat of this iPhone (each shows as its own page).
    /// Worked out when the notebook or 「この子のこと」 is read again, never
    /// per drawing (the この子 pages are drawn while they move).
    @Published private(set) var unlinkedCats: [FamilyNotebookCatLink.Unlinked] = []
    var unlinkedFamilyCats: [FamilyNotebookCatLink.Unlinked] {
#if DEBUG
        if let fixtureCats { return fixtureCats }
#endif
        return unlinkedCats
    }

    private func refreshUnlinked() {
#if DEBUG
        if fixtureCats != nil { return }
#endif
        var next: [FamilyNotebookCatLink.Unlinked] = []
        var order: [UUID] = []
        var farewells: [String: CatCareDay] = [:]
        if isReal, hasFamily, let snapshot {
            // 11/20: once per process, before any question is worked out.
            let linked = FamilyNotebookCatLink.linkedAnswerKeys(in: snapshot)
            linkAnswers.restore(checked: &linkAnswersChecked) { !linked.contains($0) }
            next = FamilyNotebookCatLink.unlinked(snapshot, care: CatCareStore.shared.state) { name(of: $0) }
            let cats = familyCats
            order = FamilyNotebookCatOrder.ordered(cats.map(\.id), in: snapshot)
            for cat in cats {
                guard let day = FamilyNotebookCatOrder.sharedFarewell(cat.id, in: snapshot) else { continue }
                // The key the page reads (CatHomeCat.farewellKey).
                if let profile = FamilyNotebookCatLink.linkedProfile(cat.id, in: snapshot) {
                    farewells[profile.uuidString] = day
                } else {
                    farewells["tool-" + cat.toolID.uuidString] = day
                }
            }
        }
        if next != unlinkedCats { unlinkedCats = next }
        if order != familyOrder { familyOrder = order }
        if farewells != familyFarewellDays {
            familyFarewellDays = farewells
            CatFarewell.familyDays = farewells
        }
    }

    /// 11/15: the family's order of its cats (FamilyNotebookCatOrder), and the
    /// 旅立った日 the family shared, by the key the page reads. Worked out when
    /// the notebook is read again, never per drawing.
    @Published private(set) var familyOrder: [UUID] = []
    @Published private(set) var familyFarewellDays: [String: CatCareDay] = [:]

    /// This iPhone's cats in their order (registration order), for the first
    /// places of the cats this person put into the notebook. Set by AppRootView.
    var profileOrder: [UUID] = [] {
        didSet { if profileOrder != oldValue { relinkOwnCats(); writeInitialPositions() } }
    }

    /// The first places, once per cat and iPhone (a ledger key), and only by
    /// the person who put the cat into the notebook (FamilyNotebookCatOrder).
    /// Local writes only; they go out with the next pass of the family.
    private func writeInitialPositions() {
        guard isReal, hasFamily, let store, let snapshot, let author = realAuthor, !profileOrder.isEmpty else { return }
        let first = FamilyNotebookCatOrder.initialPositions(snapshot, person: author.personID, profileOrder: profileOrder)
        guard !first.isEmpty else { return }
        let entries = first.map { item in
            FamilyNotebookImportEntry(ledgerKey: "position-init:" + item.cat.uuidString.lowercased(),
                                      target: .init(familyCatID: item.cat, field: .position),
                                      value: .integer(item.position), editedAt: Date())
        }
        _ = try? store.applyImport(.init(familyID: snapshot.familyID, entries: entries, mappings: []), author: author)
        reload()
    }

    /// 並べ替え: the family's cats in a new order. One operation per cat whose
    /// place changed, written together when the person finishes; sent by the
    /// person's own pass, not one call per move.
    func reorderFamilyCats(_ order: [UUID]) throws {
        guard isReal, hasFamily, let store, let snapshot, let author = realAuthor else { throw FamilySharingError.notAllowed }
        let known = Set(familyCats.map(\.id))
        guard Set(order) == known, order.count == known.count else { throw FamilySharingError.notAllowed }
        for item in FamilyNotebookCatOrder.positions(for: order, in: snapshot) {
            _ = try store.edit(target: .init(familyCatID: item.cat, field: .position), value: .integer(item.position), author: author)
        }
        reload()
        Task { _ = await SharingPersonAction.run { await FamilyNotebookSharing.shared.refresh() } }
    }

    /// Whether linking would keep the family's value over something this
    /// iPhone wrote differently (then the question asks once more).
    func linkReplacesOwnWriting(_ cat: UUID, profile: String) -> Bool {
#if DEBUG
        if fixtureCats != nil { return CommandLine.arguments.contains("--cat-home-stress-link-differs") }
#endif
        guard isReal, let snapshot, let id = UUID(uuidString: profile),
              let tool = FamilyNotebookCatLink.catMapping(cat, in: snapshot)?.toolCatID,
              let care = CatCareStore.shared.state else { return false }
        return FamilyNotebookCatLink.differs(care, toolCatID: tool, profile: id)
    }

    /// The family cat a cat of this iPhone is linked to, if any.
    func linkedFamilyCat(profile: String) -> UUID? {
        guard hasFamily, let snapshot, let id = UUID(uuidString: profile) else { return nil }
        return snapshot.activeMappings.first { $0.recordID == nil && $0.profileID == id }?.familyCatID
    }

    /// 「家族の手帳とのつながりを外す」 is offered for a cat this iPhone linked
    /// by an answer (never for the creator's own cats, which went in whole).
    func unlinkOffered(profile: String) -> Bool {
        guard isReal, let cat = linkedFamilyCat(profile: profile), let key = answerKey(cat) else { return false }
        return answeredLinks.contains(key)
    }

    /// Profiles already linked to a family cat.
    var linkedProfiles: Set<UUID> {
        guard hasFamily, let snapshot else { return [] }
        return FamilyNotebookCatLink.linkedProfiles(in: snapshot)
    }

    private var answeredLinks: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.linkAnswersKey) ?? [])
    }

    private func answerKey(_ cat: UUID) -> String? {
#if DEBUG
        if fixtureCats != nil { return "fixture:" + cat.uuidString.lowercased() }
#endif
        return snapshot.map { FamilyNotebookCatLink.answerKey(family: $0.familyID, cat: cat) }
    }

    /// The person answered for this family cat (same cat, or another cat):
    /// it is never asked again. Written once per answer, never while drawing.
    /// `linked`: 「同じ子」 (its Keychain copy is not kept, FamilyCatLinkAnswersMemory).
    func rememberLinkAnswer(_ cat: UUID, linked: Bool = false) {
        guard let key = answerKey(cat) else { return }
        let known = answeredLinks.contains(key)
        linkAnswers.remember(key, linked: linked)
        if !known { objectWillChange.send() }
    }

    func closeLinkQuestion(_ cat: UUID) {
        closedLinkQuestions.insert(cat)
        objectWillChange.send()
    }

    /// The one family cat to ask about now: arrived, not answered, and this
    /// iPhone has a cat it could be.
    func pendingLinkQuestion(profiles: [String]) -> FamilyNotebookCatLink.Unlinked? {
        let linked = linkedProfiles
        guard profiles.contains(where: { UUID(uuidString: $0).map { !linked.contains($0) } ?? false }) else { return nil }
        return FamilyNotebookCatLink.firstUnanswered(unlinkedFamilyCats, closed: closedLinkQuestions,
                                                     answered: answeredLinks) { answerKey($0) }
    }

    /// The profile's birthday is copied into 「この子のこと」 (CatCareStore.
    /// importBirthdays), so a linked profile without one takes the family's
    /// day; an empty one would clear it for everyone. Set by AppRootView.
    var fillProfileBirthday: ((UUID, CatCareDay) async -> Void)?

    /// Links a family cat to a cat of this iPhone: one page from now on.
    func link(_ cat: UUID, toProfile profile: UUID) async throws {
#if DEBUG
        if fixtureCats != nil { rememberLinkAnswer(cat, linked: true); return }
#endif
        guard isReal, hasFamily, let store, let snapshot, let author = realAuthor,
              let mapping = FamilyNotebookCatLink.catMapping(cat, in: snapshot), mapping.profileID == nil,
              let tool = mapping.toolCatID, CatCareStore.shared.canSave else { throw FamilySharingError.notAllowed }
        // The family's writing is in the record before this iPhone fills it.
        applyFamilyWrites()
        guard CatCareStore.shared.state?.record(catID: tool) != nil else { throw FamilyNotebookError.storageUnavailable }
        _ = try store.setLocalProfile(profile, forFamilyCat: cat)
        reload()
        // A normal save: what this iPhone had written goes into the notebook
        // the way any edit of a shared cat does (willSave, saveRealChanges).
        let saved = CatCareStore.shared.update { state in
            if let next = try? FamilyNotebookCatLink.linking(state, toolCatID: tool, profile: profile, now: Date()) { state = next }
        }
        guard saved, CatCareStore.shared.state?.record(catID: tool)?.profileID == profile else {
            _ = try? store.setLocalProfile(nil, forFamilyCat: cat)
            reload()
            throw FamilyNotebookError.storageUnavailable
        }
        // 預けるとき and 病院 of the cat go in as when a cat is added to the
        // notebook. If that fails, they join with their next edit.
        do {
            var handoff = CareHandoffStore.shared.loadError == nil ? CareHandoffStore.shared.plan : nil
            handoff?.cats.removeAll { $0.familyDetached == true || $0.profileID.flatMap(UUID.init(uuidString:)) != profile }
            let visits = try await VeterinaryVisitStore.shared.visits().filter { $0.catID == profile && $0.familyDetached != true }
            if !(handoff?.cats.isEmpty ?? true) || !visits.isEmpty, let current = try? store.snapshot() {
                let source = try FamilyNotebookMigrationSource(handoff: handoff?.cats.isEmpty == false ? handoff : nil, visits: visits)
                let prepared = try FamilyNotebookMigration.prepare(source: source, familyID: current.familyID,
                                                                   mappings: current.activeMappings)
                _ = try store.applyImport(prepared.plan, author: author)
            }
        } catch {}
        rememberLinkAnswer(cat, linked: true)
        reload(); applyFamilyWrites()
        if let birthday = CatCareStore.shared.state?.record(catID: tool)?.birthday?.value ?? nil {
            await fillProfileBirthday?(profile, birthday)
        }
    }

    /// 「家族の手帳とのつながりを外す」: the family cat is its own page again;
    /// this iPhone's cat keeps its photos and a copy of what was written.
    func unlink(profile: String) throws {
        guard isReal, hasFamily, let store, let snapshot, let id = UUID(uuidString: profile),
              let mapping = snapshot.activeMappings.first(where: { $0.recordID == nil && $0.profileID == id }),
              let tool = mapping.toolCatID, CatCareStore.shared.canSave else { throw FamilySharingError.notAllowed }
        _ = try store.setLocalProfile(nil, forFamilyCat: mapping.familyCatID)
        let saved = CatCareStore.shared.update { state in
            if let next = try? FamilyNotebookCatLink.unlinking(state, toolCatID: tool, profile: id) { state = next }
        }
        guard saved, CatCareStore.shared.state?.record(catID: tool)?.profileID == nil else {
            _ = try? store.setLocalProfile(id, forFamilyCat: mapping.familyCatID)
            reload()
            throw FamilyNotebookError.storageUnavailable
        }
        // Unlinked on purpose: not asked about again.
        rememberLinkAnswer(mapping.familyCatID)
        reload()
    }

    /// 11/21: this iPhone's profile of a family cat was deleted. The family's
    /// cat is its own page again (it can be linked to a cat here later, its
    /// photo and 旅立った日 show); no copy is made, nothing is sent.
    func forgetDeletedProfile(_ profile: String) {
        guard isReal, hasFamily, let store, let snapshot, let id = UUID(uuidString: profile),
              let mapping = snapshot.activeMappings.first(where: { $0.recordID == nil && $0.profileID == id }) else { return }
        _ = try? store.setLocalProfile(nil, forFamilyCat: mapping.familyCatID)
        reload()
    }

    /// Called after a service pass, including a failed network pass when a
    /// retained local copy is available. No prototype store is consulted.
    /// A background pass stays quiet; only a check the person asked for says
    /// that something could not be read (11/5).
    func attachReal(_ service: ProductionFamilyNotebookSharingService, reportsFailure: Bool = false) {
        guard isReal else { return }
        if let liveStore = service.notebook { store = liveStore }
        if let author = service.author { realAuthor = author }
        realMemberIDs = service.lastMembers.map(\.personID)
        realMemberNames = service.memberNames
        if let store, let author = realAuthor, let saved = try? store.snapshot(),
           let binding = try? FamilyNotebookLocalBinding(directory: store.localDirectory, support: AppRecordDataset.support,
               familyID: saved.familyID, deviceID: store.localDeviceID, author: author),
           let bytes = try? JSONEncoder().encode(binding),
           UserDefaults.standard.data(forKey: Self.bindingKey) != bytes {
            // Runs on open and every 5 s while a tool is shown: write only a
            // changed binding, never during scrolling (11/8).
            UserDefaults.standard.set(bytes, forKey: Self.bindingKey)
        }
        reload()
        guard hasFamily, let store, let snapshot, let author = realAuthor else { return }
        do {
            try FamilyNotebookCatCareBridge.linkFamilyCats(store, snapshot: snapshot,
                existingLocalIDs: Set(CatCareStore.shared.state?.cats.map(\.catID) ?? []),
                author: author, profiles: profileOrder)
            reload(); applyFamilyWrites(reportsFailure: reportsFailure)
            relinkOwnCats()
            writeInitialPositions()
        } catch { if reportsFailure { message = NSLocalizedString("家族の手帳を開けませんでした。少し待ってから、もう一度お試しください。", comment: "") } }
    }

    /// Explicit personal-to-family boundary. Only the selected tool cats and
    /// their text records are copied; photos and farewell dates are excluded.
    func sharePersonalCats(_ selected: Set<UUID>) async throws {
        guard isReal, hasFamily, let store, let snapshot, var care = CatCareStore.shared.state,
              CatCareStore.shared.canSave else { throw FamilySharingError.notAllowed }
        care.cats = care.cats.filter { selected.contains($0.catID) && $0.deletedAt == nil }
        guard Set(care.cats.map(\.catID)) == selected else { throw FamilyNotebookMigrationError.unreadableSource }
        let author = try writer()
        let profiles = Set(care.cats.compactMap(\.profileID))
        // 11/19: a cat this person already put in from the same page (a new
        // store on this iPhone) is that cat again, never a second one.
        let origins = FamilyNotebookCatOrigin.cats(in: snapshot, person: author.personID, profiles: Array(profiles))
        let mappings = Self.catMappings(snapshot.activeMappings, care: care, handoff: nil, visits: [], origins: origins)
        var handoff = CareHandoffStore.shared.loadError == nil ? CareHandoffStore.shared.plan : nil
        if var plan = handoff {
            plan.cats = plan.cats.filter { cat in
                selected.contains(cat.toolCatID ?? cat.id) || cat.profileID.flatMap(UUID.init(uuidString:)).map(profiles.contains) == true
            }
            handoff = plan
        }
        let visits = try await VeterinaryVisitStore.shared.visits().filter { selected.contains($0.catID) }
        let source = try FamilyNotebookMigrationSource(catCare: .init(state: care, unreadableCatCount: 0), handoff: handoff, visits: visits)
        let prepared = try FamilyNotebookMigration.prepare(source: source, familyID: snapshot.familyID, mappings: mappings)
        let relinked = try FamilyNotebookCatRelink.preserving(prepared.plan, previous: snapshot)
        let marked = FamilyNotebookCatOrigin.marking(relinked, previous: snapshot, person: author.personID)
        _ = try store.applyImport(marked, author: author)
        reload()
    }

    /// 11/19: a family cat this person put in from a page of this iPhone
    /// (FamilyNotebookCatOrigin) is that page, also when this iPhone's store
    /// started empty (a reinstall, a new iPhone) and the cat came back as the
    /// family's own page. What the page's own record has joins it as with
    /// 「同じ子」 (FamilyNotebookCatLink.linking); nothing is erased.
    private func relinkOwnCats() {
        guard isReal, hasFamily, let store, let snapshot, let author = realAuthor,
              !profileOrder.isEmpty, CatCareStore.shared.canSave else { return }
        let own = FamilyNotebookCatOrigin.cats(in: snapshot, person: author.personID, profiles: profileOrder)
        guard !own.isEmpty else { return }
        var changed = false
        for (profile, cat) in own.sorted(by: { $0.value.uuidString < $1.value.uuidString }) {
            guard let current = try? store.snapshot(), !FamilyNotebookCatLink.linkedProfiles(in: current).contains(profile),
                  let mapping = FamilyNotebookCatLink.catMapping(cat, in: current), mapping.profileID == nil,
                  let tool = mapping.toolCatID, CatCareStore.shared.state?.record(catID: tool)?.profileID == nil,
                  (try? store.setLocalProfile(profile, forFamilyCat: cat)) != nil else { continue }
            changed = true
        }
        if changed { reload(); applyFamilyWrites() }
        guard let current = self.snapshot else { return }
        for (profile, cat) in own {
            guard let mapping = FamilyNotebookCatLink.catMapping(cat, in: current), mapping.profileID == profile,
                  let tool = mapping.toolCatID, let care = CatCareStore.shared.state,
                  let record = care.record(catID: tool), record.deletedAt == nil,
                  record.profileID == nil || record.profileID == profile,
                  record.profileID == nil || care.cats.contains(where: { $0.profileID == profile && $0.deletedAt == nil && $0.catID != tool })
            else { continue }
            _ = CatCareStore.shared.update { state in
                if let next = try? FamilyNotebookCatLink.linking(state, toolCatID: tool, profile: profile, now: Date()) { state = next }
            }
            changed = true
        }
        if changed { reload() }
    }

    func unshareCat(_ cat: UUID) throws {
        guard isReal, hasFamily, let store, let snapshot,
              snapshot.activeMappings.contains(where: { $0.familyCatID == cat && $0.recordID == nil })
        else { throw FamilySharingError.notAllowed }
        _ = try store.edit(target: .init(familyCatID: cat, field: .sharingEnded), value: nil, author: writer(),
                           expectedRevision: snapshot.revision)
        reload()
    }

    private init() {
        if !isReal, !Self.isolated,
           let id = UserDefaults.standard.string(forKey: Self.familyKey).flatMap(UUID.init(uuidString:)) { open(id) }
        if isReal { openRealBinding() }
        CatCareStore.shared.willSave = { [weak self] before, after in
            guard let self, self.isReal, !self.applyingRemote else { return }
            try self.saveRealChanges(before, after)
        }
        CatCareStore.shared.didSave = { [weak self] before, after in self?.catCareDidSave(before, after) }
        readableObserver = NotificationCenter.default.addObserver(forName: .appRecordsReadableAgain, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.reopenIfUnread() }
        }
        notebookObserver = NotificationCenter.default.addObserver(forName: .appRecordsCommitted, object: nil, queue: nil) { [weak self] note in
            guard (note.object as? URL)?.lastPathComponent == "family-notebook.json" else { return }
            Task { @MainActor in
                guard let self else { return }
                self.reload(); self.applyFamilyWrites()
                // 11/16: written here and not sent yet (「この子のこと」, 病院,
                // 預けるとき): sent by the one schedule soon, also when the
                // page closes right after.
                if self.isReal, self.hasFamily, self.snapshot?.outbox.isEmpty == false {
                    FamilyNotebookAutoCheck.shared.sendSoon()
                }
            }
        }
    }

    /// 11/20: the copy shown is of a pair the relay said was taken off.
    func showsRevokedPair(_ service: ProductionFamilyNotebookSharingService) -> Bool {
        guard isReal, let store, let person = realAuthor?.personID else { return false }
        return service.isRevoked(personID: person, deviceID: store.localDeviceID)
    }

    /// 11/20: that pair was taken off by another iPhone of the same person.
    /// The screens let go of its copy and the kept binding (both versions), so
    /// the notebook opens at its entrance; the copy itself and its unsent
    /// writing stay on disk. Not the ended notice.
    func detachRevoked() {
        guard isReal else { return }
        store = nil; snapshot = nil; realAuthor = nil; realMemberIDs = []; realMemberNames = [:]
        UserDefaults.standard.removeObject(forKey: Self.bindingKey)
        UserDefaults.standard.removeObject(forKey: FamilyNotebookLocalBinding.legacyKey)
        refreshUnlinked()
    }

    /// 11/21: 「データを消す」 removed the notebook folders `scopes` of the
    /// deleted person. A copy held here from one of them is let go at once
    /// (as for a taken-off pair): it used to stay open and empty until the
    /// next launch (a missing file reads as an empty notebook), and a save of
    /// 「この子のこと」 wrote into it again.
    func forgetRemovedCopy(scopes: Set<String>) {
        guard isReal, let store, store.localDirectory.pathComponents.contains(where: { scopes.contains($0) }) else { return }
        detachRevoked()
    }

    private func openRealBinding() {
        do {
            if let binding = try FamilyNotebookLocalBinding.load(support: AppRecordDataset.support) {
                store = try .init(directory: binding.directory(support: AppRecordDataset.support), familyID: binding.familyID, deviceID: binding.deviceID)
                realAuthor = binding.author; reload()
                if snapshot != nil, message == Self.unreadMessage { message = nil }
            }
        } catch { message = Self.unreadMessage }
    }
    private static let unreadMessage = NSLocalizedString("家族の手帳を読み込めませんでした。少し待ってから、もう一度お試しください。", comment: "")

    /// 11/19 (build 394): a launch only for the family's silent push, or one
    /// before the first unlock, may find the notebook unread: it was kept
    /// unread for the whole launch. Opened again here (the push, unlock);
    /// an open notebook is left as it is.
    func reopenIfUnread() {
        guard isReal, store == nil else { return }
        openRealBinding()
    }

    private static var root: URL? {
#if DEBUG
        if isolated { return AppRecordDataset.support.appendingPathComponent("FamilyNotebookPrototype", isDirectory: true) }
#endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FamilyNotebookPrototype", isDirectory: true)
    }

    private static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: deviceKey) { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: deviceKey)
        return id
    }

    private func open(_ familyID: UUID) {
        guard let root = Self.root else { return }
        do {
            store = try FamilyNotebookStore(directory: root.appendingPathComponent(familyID.uuidString.lowercased(), isDirectory: true),
                                            familyID: familyID, deviceID: Self.deviceID)
            reload()
        } catch {
            store = nil; snapshot = nil
            message = NSLocalizedString("家族の手帳を読み込めませんでした。少し待ってから、もう一度お試しください。", comment: "")
        }
    }

    private func reload() {
        // Each background pass reads the notebook again; the same one is not
        // published again, so the open list is not redrawn for nothing (11/5).
        do { let next = try store?.snapshot(); if next != snapshot { snapshot = next } }
        catch { message = NSLocalizedString("家族の手帳を読み込めませんでした。少し待ってから、もう一度お試しください。", comment: "") }
        refreshUnlinked()
    }

    // MARK: Making the family, and copying the tools in

    func create() async {
        guard !isReal else { return }
        guard !hasFamily else { return }
        let retainedFamilyID = snapshot?.familyID
        let familyID = UUID()
        open(familyID)
        guard store != nil else {
            if let retainedFamilyID { open(retainedFamilyID) }
            return
        }
        do {
            try await copyTools()
            if !Self.isolated {
                for key in [Self.seenKey, Self.undoKey, Self.removedKey, Self.joinedKey] {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                UserDefaults.standard.set(familyID.uuidString, forKey: Self.familyKey)
            }
            markSeen()
        } catch {
            discard(familyID)
            if let retainedFamilyID { open(retainedFamilyID) }
            message = NSLocalizedString("「この子のこと」を家族の手帳に入れられませんでした。元の記録はそのままです。", comment: "")
        }
    }

    /// Test builds only: what joining from an invitation will do. With no
    /// server the family is made here, and the inviter is the tried member.
    func join() async {
        guard !isReal else { return }
        guard !hasFamily else { return }
        await create()
        guard hasFamily else { return }
        UserDefaults.standard.set(true, forKey: Self.joinedKey)
        objectWillChange.send()
    }

    /// Copies what the notebook does not have yet: new cats, entries, visits
    /// and care plans. Safe to run again: nothing is copied twice, and a cat
    /// is linked by its tool ID and profile, never by its name.
    func copyTools() async throws {
        guard !isReal else { return } // Real sharing starts only with explicit cat selection.
        let catCare = CatCareStore.shared
        guard catCare.loadError == nil, catCare.unreadableCatCount == 0 else { throw FamilyNotebookMigrationError.unreadableSource }
        let care = catCare.state
        let handoff = CareHandoffStore.shared.loadError == nil ? CareHandoffStore.shared.plan : nil
        let visits = try await VeterinaryVisitStore.shared.visits()
        guard let store, let snapshot else { return }
        let source = try FamilyNotebookMigrationSource(
            catCare: care.map { CatCareDecoding.Result(state: $0, unreadableCatCount: 0) }, handoff: handoff, visits: visits)
        let mappings = Self.catMappings(snapshot.activeMappings, care: care, handoff: handoff, visits: visits)
        let prepared = try FamilyNotebookMigration.prepare(source: source, familyID: snapshot.familyID, mappings: mappings)
        try store.applyImport(prepared.plan, author: Self.me)
        reload()
    }

    /// One family cat per cat the tools know, reusing the links already made.
    /// `origins`: family cats this person put in from these pages, by page
    /// (FamilyNotebookCatOrigin): reused, never a new family cat.
    private static func catMappings(_ existing: [FamilyNotebookLocalMapping], care: CatCareState?,
                                    handoff: CareHandoffPlan?, visits: [VeterinaryVisit],
                                    origins: [UUID: UUID] = [:]) -> [FamilyNotebookLocalMapping] {
        var mappings = existing
        func link(_ toolID: UUID, profile: UUID?) {
            let known = mappings.contains { mapping in
                mapping.recordID == nil && (mapping.toolCatID == toolID || mapping.profileID == toolID
                    || (profile != nil && (mapping.profileID == profile || mapping.toolCatID == profile)))
            }
            guard !known else { return }
            if let profile, let cat = origins[profile],
               !mappings.contains(where: { $0.familyCatID == cat && $0.recordID == nil }) {
                mappings.append(.init(sourceKey: "cat:" + toolID.uuidString.lowercased(), familyCatID: cat,
                                      profileID: profile, toolCatID: toolID))
                return
            }
            mappings.append(.init(sourceKey: "cat:" + toolID.uuidString.lowercased(), familyCatID: UUID(),
                                  profileID: profile, toolCatID: toolID))
        }
        for cat in care?.cats ?? [] { link(cat.catID, profile: cat.profileID) }
        for cat in handoff?.cats ?? [] { link(cat.toolCatID ?? cat.id, profile: cat.profileID.flatMap(UUID.init(uuidString:))) }
        for visit in visits { link(visit.catID, profile: nil) }
        return mappings
    }

    /// All participants, including the payer, may leave. Keep the notebook
    /// and personal copy unchanged; a failed durable stop leaves it active.
    /// The retained family pointer reopens the stopped copy after a restart.
    func leavePrototypeFamily() throws {
        guard !isReal else { throw FamilySharingError.notAllowed }
        guard let store, let snapshot else { throw FamilySharingError.notAllowed }
        if snapshot.sharingEnded { return }
        self.snapshot = try store.endSharing(reason: .left)
    }

    /// Test builds only: end the tried family on this iPhone. What the test
    /// buttons changed in 「この子のこと」 is put back; nothing else is touched.
    /// Never the real leaving: that keeps this person's copy and is the
    /// sharing service's (FamilyNotebookSharing).
    func endPrototypeFamily() {
        guard !isReal else { return }
        guard let familyID = snapshot?.familyID else { return }
        undoTryouts()
        discard(familyID)
    }

    private func discard(_ familyID: UUID) {
        guard !isReal else { return }
        store = nil; snapshot = nil
        if UserDefaults.standard.string(forKey: Self.familyKey).flatMap(UUID.init(uuidString:)) == familyID {
            for key in [Self.familyKey, Self.seenKey, Self.undoKey, Self.removedKey, Self.joinedKey] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        if let directory = Self.root?.appendingPathComponent(familyID.uuidString.lowercased(), isDirectory: true) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: 「この子のこと」 → the notebook

    /// Every save of 「この子のこと」 (the page, its lists, what the tools fill
    /// in) goes into the notebook as the items that changed.
    private func catCareDidSave(_ before: CatCareState, _ after: CatCareState) {
        guard !applyingRemote, hasFamily, let store, let snapshot else { return }
        if isReal { reload(); return }
        do {
            let mappings = Self.catMappings(snapshot.activeMappings, care: after, handoff: nil, visits: [])
            let now = try Self.plan(after, family: snapshot.familyID, mappings: mappings)
            // New cats, new entries and newly filled items come in whole.
            try store.applyImport(now, author: Self.me)
            let then = try Self.plan(before, family: snapshot.familyID, mappings: now.mappings)
            var oldValues: [FamilyNotebookTarget: FamilyNotebookValue] = [:]
            for entry in then.entries { if let value = entry.value { oldValues[entry.target] = value } }
            let oldDeleted = Set(then.entries.filter { $0.target.field == nil }.map(\.target))
            for entry in now.entries {
                // A snapshot reopens and validates the whole notebook. Check
                // the local delta first, then read fresh state for each edit
                // so earlier edits (including deletions) remain visible.
                if entry.target.field == nil {
                    guard !oldDeleted.contains(entry.target) else { continue }
                    guard try store.snapshot().fieldState(for: entry.target)?.isDeleted != true else { continue }
                } else {
                    guard let value = entry.value, let old = oldValues[entry.target], old != value else { continue }
                    guard try store.snapshot().fieldState(for: entry.target)?.operation.value != value else { continue }
                }
                do { try store.edit(target: entry.target, value: entry.value, author: Self.me) }
                catch FamilyNotebookError.deletedTarget { continue }
            }
            reload()
        } catch {
            // 「この子のこと」 itself is saved; only the notebook fell behind.
            message = NSLocalizedString("「この子のこと」の一部を家族の手帳に入れられませんでした。", comment: "")
        }
    }

    private func saveRealChanges(_ before: CatCareState, _ after: CatCareState) throws {
        guard hasFamily, let store, let snapshot else {
            // If a retained binding exists but could not be opened, do not let
            // a personal save hide an unresolved shared edit.
            if self.snapshot == nil && (UserDefaults.standard.data(forKey: Self.bindingKey) != nil
                || UserDefaults.standard.data(forKey: FamilyNotebookLocalBinding.legacyKey) != nil) {
                throw FamilyNotebookError.storageUnavailable
            }
            return
        }
        // 11/16: the same for a linked cat and a family cat shown on its own
        // (FamilyNotebookCatCareBridge.localChanges, checked with two phones).
        let local = try FamilyNotebookCatCareBridge.localChanges(before, after, snapshot: snapshot)
        if let initial = local.initial { try store.applyImport(initial, author: writer()) }
        try store.applyLocalChanges(local.changes, author: writer())
        reload()
    }

    private static func plan(_ state: CatCareState, family: UUID,
                             mappings: [FamilyNotebookLocalMapping]) throws -> FamilyNotebookImportPlan {
        let source = try FamilyNotebookMigrationSource(catCare: CatCareDecoding.Result(state: state, unreadableCatCount: 0))
        return try FamilyNotebookMigration.prepare(source: source, familyID: family, mappings: mappings).plan
    }

    // MARK: The notebook → 「この子のこと」

    /// Puts what someone else wrote into 「この子のこと」, so every tool reads it.
    /// Your own writes are already there. When two people changed an item at
    /// once, the newer one is kept without asking, as in shared Notes; the
    /// other stays in the item's history. Background passes stay quiet: a
    /// failure is said only when the person asked (11/5: the alert repeated).
    func applyFamilyWrites(reportsFailure: Bool = false) {
        if isReal {
            guard hasFamily, var snapshot, let care = CatCareStore.shared.state, CatCareStore.shared.canSave else { return }
            do {
                // 11/21: the notebook came back after a mistaken end. What
                // 「この子のこと」 got meanwhile goes into the notebook first
                // (FamilyNotebookCatCareBridge.editsWhileEnded); the family's
                // values used to be put over it. Not saved: nothing is put over
                // it, the next pass tries again.
                if let since = snapshot.endedEditsSince, let store {
                    let plan = try? FamilyNotebookCatCareBridge.editsWhileEnded(care, snapshot: snapshot, since: since)
                    try store.recordEditsWhileEnded(plan, author: writer())
                    reload()
                    guard let next = self.snapshot, next.endedEditsSince == nil else { return }
                    snapshot = next
                }
                let next = try FamilyNotebookCatCareBridge.apply(snapshot, to: care)
                applyingRemote = true; defer { applyingRemote = false }
                if next != care {
                    guard CatCareStore.shared.update(familyProjection: true, { $0 = next }) else { throw FamilyNotebookError.storageUnavailable }
                    familyWritesToCatCare += 1
                }
                try CareHandoffStore.shared.receiveFamilyChanges()
                Task {
                    do { try await VeterinaryVisitStore.shared.receiveFamilyChanges() }
                    catch { if reportsFailure { message = NSLocalizedString("家族が書いた診察メモを取り込めませんでした。少し待ってから、もう一度お試しください。", comment: "") } }
                }
            } catch { if reportsFailure { message = NSLocalizedString("家族が書いた内容を「この子のこと」に取り込めませんでした。少し待ってから、もう一度お試しください。", comment: "") } }
            return
        }
        guard hasFamily, let snapshot, let care = CatCareStore.shared.state,
              let here = try? Self.plan(care, family: snapshot.familyID, mappings: snapshot.activeMappings) else { return }
        var current: [FamilyNotebookTarget: FamilyNotebookValue] = [:]
        for entry in here.entries { if let value = entry.value { current[entry.target] = value } }
        var changes: [(UUID, FamilyNotebookField, FamilyNotebookValue, FamilyNotebookOperation)] = []
        for mapping in snapshot.activeMappings where mapping.recordID == nil {
            guard let toolID = mapping.toolCatID, care.record(catID: toolID) != nil else { continue }
            for field in Self.catFields {
                let target = FamilyNotebookTarget(familyCatID: mapping.familyCatID, field: field)
                guard let state = snapshot.fieldState(for: target), !state.isDeleted, let value = state.operation.value,
                      state.operation.author != Self.me, current[target] != value else { continue }
                changes.append((toolID, field, value, state.operation))
            }
        }
        guard !changes.isEmpty else { return }
        CatCareStore.shared.update(familyProjection: true) { state in
            for (toolID, field, value, operation) in changes {
                guard let index = state.cats.firstIndex(where: { $0.catID == toolID }) else { continue }
                Self.put(value, field, into: &state.cats[index], household: &state.household,
                         by: "family:" + operation.author.personID, at: operation.editedAt)
            }
        }
        familyWritesToCatCare += 1
    }

    private static func put(_ value: FamilyNotebookValue, _ field: FamilyNotebookField, into record: inout CatCareRecord,
                            household: inout CatCareHousehold, by author: String, at date: Date) {
        var text = ""
        if case let .text(written) = value { text = written }
        func stamp<Value: Codable & Equatable & Sendable>(_ value: Value) -> CatCareStamped<Value> { CatCareStamped(value: value, editedAt: date, editedBy: author) }
        switch field {
        case .name: record.name = stamp(text)
        case .coat: record.coat = stamp(text)
        case .marks: record.marks = stamp(text)
        case .microchip: record.microchip = stamp(text)
        case .conditions: record.conditions = stamp(text)
        case .specialDiet: record.specialDiet = stamp(text)
        case .water: record.water = stamp(text)
        case .litter: record.litter = stamp(text)
        case .temperament: record.temperament = stamp(text)
        case .sex: record.sex = stamp(CatCareSex(rawValue: text) ?? .unknown)
        case .neutered: record.neutered = stamp(CatCareTriState(rawValue: text) ?? .unknown)
        case .indoorOnly: record.indoorOnly = stamp(CatCareTriState(rawValue: text) ?? .unknown)
        case .adoptionDay:
            if value == .clear { record.adoptionDay = stamp(nil) }
            else if let date = try? FamilyNotebookAdoptionDate.decode(value), let day = CatCareDay(isoDay: date.day) {
                record.adoptionDay = stamp(.init(day: day, isApproximate: date.isApproximate))
            }
        case .birthday:
            var day: CatCareDay?
            if case let .day(written) = value {
                let parts = written.split(separator: "-").compactMap { Int($0) }
                if parts.count == 3 { day = CatCareDay(year: parts[0], month: parts[1], day: parts[2]) }
            }
            record.birthday = stamp(day)
        case .allergyStatus, .allergyText:
            var allergy = record.allergy?.value ?? CatCareAllergy()
            if field == .allergyStatus { allergy.status = CatCareAllergy.Status(rawValue: text) ?? .unknown } else { allergy.text = text }
            record.allergy = stamp(allergy)
        case .vetName, .vetPhone, .vetNote:
            // The page writes the household's vet; a cat with its own keeps its own.
            var vet = (record.vetOverride?.value ?? nil) ?? household.vet?.value ?? CatCareVet()
            switch field {
            case .vetName: vet.name = text
            case .vetPhone: vet.phone = text
            default: vet.note = text
            }
            if record.vetOverride != nil { record.vetOverride = stamp(Optional(vet)) } else { household.vet = stamp(vet) }
        default: break
        }
    }

    // MARK: Reading

    struct Record: Identifiable {
        let id: UUID
        let states: [FamilyNotebookField: FamilyNotebookFieldState]
        var latest: FamilyNotebookOperation? { states.values.map(\.operation).max { $0.version < $1.version } }
        func value(_ field: FamilyNotebookField) -> FamilyNotebookValue? { states[field]?.operation.value }
    }

    /// The cat's name here, or the one written on a visit or a care plan.
    private func name(of cat: UUID) -> String {
        if case let .text(text)? = state(cat, .name)?.operation.value, !text.isEmpty { return text }
        for collection in [FamilyNotebookCollection.handoff, .visit] {
            for record in records(cat, collection) {
                if case let .text(text)? = record.value(.catName), !text.isEmpty { return text }
            }
        }
        return NSLocalizedString("名前未設定の猫", comment: "")
    }

    func state(_ cat: UUID, _ field: FamilyNotebookField) -> FamilyNotebookFieldState? {
        snapshot?.fieldState(for: .init(familyCatID: cat, field: field))
    }

    /// The same item, from 「この子のこと」's side (a tool cat ID).
    func state(toolCatID: UUID?, _ field: FamilyNotebookField) -> FamilyNotebookFieldState? {
        guard let toolCatID, let cat = snapshot?.mappings.first(where: { $0.recordID == nil && $0.toolCatID == toolCatID })?.familyCatID
        else { return nil }
        return state(cat, field)
    }

    /// The entries of one list (weights, visits, …) that are not deleted.
    func records(_ cat: UUID, _ collection: FamilyNotebookCollection) -> [Record] {
        guard let snapshot else { return [] }
        let operations = snapshot.operations.filter { $0.target.familyCatID == cat && $0.target.collection == collection }
        var seen = Set<UUID>()
        let ids = operations.compactMap(\.target.recordID).filter { seen.insert($0).inserted }
        return ids.compactMap { id -> Record? in
            let mine = operations.filter { $0.target.recordID == id }
            let parent = mine.first?.target.parentRecordID
            if snapshot.fieldState(for: .init(familyCatID: cat, collection: collection, recordID: id,
                                              parentRecordID: parent, field: nil))?.isDeleted == true { return nil }
            var states: [FamilyNotebookField: FamilyNotebookFieldState] = [:]
            for field in Set(mine.compactMap(\.target.field)) {
                states[field] = snapshot.fieldState(for: .init(familyCatID: cat, collection: collection, recordID: id,
                                                               parentRecordID: parent, field: field))
            }
            return states.isEmpty ? nil : Record(id: id, states: states)
        }
    }

    /// What others wrote lately, newest first, one line per item.
    var recentFromFamily: [FamilyNotebookOperation] {
        guard let snapshot else { return [] }
        var seen = Set<FamilyNotebookTarget>()
        // 11/15: a new order of the cats is not a written item.
        return Array(snapshot.operations.filter { !isMe($0.author) && $0.target.field != nil && $0.target.field != .position
                && !snapshot.unsharedCatIDs.contains($0.target.familyCatID) }
            .sorted { $0.version > $1.version }
            .filter { seen.insert($0.target).inserted }
            .prefix(5))
    }

    /// 「ミケ・接し方」
    func place(of operation: FamilyNotebookOperation) -> String {
        String(format: NSLocalizedString("%@・%@", comment: ""), name(of: operation.target.familyCatID), FamilyNotebookWords.label(operation.target.field ?? .note))
    }

    /// The family, you first. Like Apple's family and shared lists, nobody
    /// is labelled; who can do what shows only on a person's own page.
    private var realMemberNames: [String: String] = [:]
    /// Who wrote an entry, as FamilyNotebookAuthorName shows it.
    func displayMemberName(_ member: FamilyNotebookAuthor) -> String {
        if !isReal, member == Self.me { return NSLocalizedString("あなた", comment: "") }
        return member.displayName
    }

    func shownName(_ author: FamilyNotebookAuthor) -> String {
        FamilyNotebookAuthorName.shown(author, operations: snapshot?.operations ?? [], known: realMemberNames)
    }
    var members: [FamilyNotebookAuthor] {
        if isReal {
            if realMemberIDs.isEmpty, let shown { return shown.members }
            return realMemberIDs.map { id in
                if id == realAuthor?.personID, let realAuthor { return realAuthor }
                let operations = snapshot?.operations ?? []
                let latest = operations.filter { $0.author.personID == id }.max { $0.version < $1.version }?.author
                    ?? .init(personID: id, displayName: FamilyNotebookAuthorName.unnamed)
                return FamilyNotebookAuthorName.shownAuthor(latest, operations: operations, known: realMemberNames)
            }
        }
        let removed = Set(UserDefaults.standard.stringArray(forKey: Self.removedKey) ?? [])
        var people = [Self.me]
        if joinedSomeonesFamily { people.append(Self.tryout) }
        for operation in snapshot?.operations ?? []
        where !people.contains(operation.author) && !removed.contains(operation.author.personID) {
            people.append(operation.author)
        }
        return people
    }

    /// The family as last shown, kept on this iPhone only, so the notebook
    /// opens in its own layout at once instead of a placeholder swapped out
    /// when the server answers (11/5 on 331: slow, then it jolted).
    private struct ShownFamily: Codable, Equatable {
        let familyID: UUID, personID: String, isPayer: Bool, members: [FamilyNotebookAuthor]
    }
    private static let shownKey = "familyNotebook.lastShown.v1"
    private var shown: ShownFamily? {
        guard isReal, hasFamily, let id = snapshot?.familyID, let me = realAuthor?.personID,
              let data = UserDefaults.standard.data(forKey: Self.shownKey),
              let value = try? JSONDecoder().decode(ShownFamily.self, from: data),
              value.familyID == id, value.personID == me else { return nil }
        return value
    }
    var lastShownMembership: FamilyMembership? { shown.map { FamilyMembership(role: $0.isPayer ? .payer : .member) } }
    /// Written only when something changed, after a pass, never while scrolling.
    func rememberShown(_ membership: FamilyMembership) {
        guard isReal, hasFamily, !realMemberIDs.isEmpty, let id = snapshot?.familyID, let me = realAuthor?.personID else { return }
        let value = ShownFamily(familyID: id, personID: me, isPayer: membership.role == .payer, members: members)
        guard value != shown, let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: Self.shownKey)
    }

    /// 11/19 (UI/UX 整理): the family stopped listing this person (taken out
    /// by the payer, or the family ended), not this iPhone's own leaving or
    /// ending. Said in one line on the notebook for a week from when this
    /// iPhone first saw it, instead of quietly showing 「家族の手帳を作る」.
    private static let endedNoticeKey = "familyNotebook.endedNotice.v1"
    static let endedNoticeDays = 7
    /// After a read that found this iPhone outside the family. Written once
    /// per family, never while drawing.
    func noteEndedNotice(now: Date = .now) {
        guard isReal, let snapshot, snapshot.sharingEnded, snapshot.endedReason == .absentFromDirectory else { return }
        let id = snapshot.familyID.uuidString.lowercased()
        if UserDefaults.standard.string(forKey: Self.endedNoticeKey)?.hasPrefix(id + "|") == true { return }
        UserDefaults.standard.set(id + "|" + String(Int(now.timeIntervalSince1970)), forKey: Self.endedNoticeKey)
    }
    var showsEndedNotice: Bool {
        guard isReal, let snapshot, snapshot.sharingEnded, snapshot.endedReason == .absentFromDirectory,
              let saved = UserDefaults.standard.string(forKey: Self.endedNoticeKey) else { return false }
        let parts = saved.split(separator: "|")
        guard parts.count == 2, parts[0] == snapshot.familyID.uuidString.lowercased(),
              let at = TimeInterval(parts[1]) else { return false }
        return Date.now.timeIntervalSince1970 - at < TimeInterval(Self.endedNoticeDays * 86_400)
    }

    /// Takes someone out of the family: what they wrote stays (test builds:
    /// the tried family member only).
    func removeMember(personID: String) {
        guard !isReal else { return }
        guard personID != Self.me.personID, !joinedSomeonesFamily else { return }
        let removed = (UserDefaults.standard.stringArray(forKey: Self.removedKey) ?? []) + [personID]
        UserDefaults.standard.set(removed, forKey: Self.removedKey)
        objectWillChange.send()
    }

    /// Someone else wrote after you last looked: a small dot on the tools tab.
    var hasNewFromFamily: Bool {
        guard hasFamily else { return false }
        let seen = UInt64(max(0, UserDefaults.standard.integer(forKey: currentSeenKey)))
        return snapshot?.operations.contains { !isMe($0.author) && $0.version.clock > seen } ?? false
    }

    func markSeen() {
        guard let clock = snapshot?.clock else { return }
        let next = Int(clamping: clock)
        guard UserDefaults.standard.integer(forKey: currentSeenKey) != next else { return }
        UserDefaults.standard.set(next, forKey: currentSeenKey)
        objectWillChange.send()
    }

    // MARK: Test buttons: what the family's writing will look like

    private struct Undo: Codable {
        let toolCatID: UUID
        let field: FamilyNotebookField
        let previous: FamilyNotebookValue?
        var written: [FamilyNotebookValue]
    }

    /// Another iPhone in the family writes one item; it arrives as shared and
    /// shows up in 「この子のこと」.
    func tryFamilyWrite() {
        guard !isReal else { return }
        guard let linked = firstLinkedCat() else { message = "「この子のこと」に猫がいないので試せません。"; return }
        let (cat, toolID) = linked
        let target = FamilyNotebookTarget(familyCatID: cat, field: .temperament)
        let value = FamilyNotebookValue.text(CommandLine.arguments.contains("--localized-family-entry") ? "Milo likes short cuddles and a quiet room at night." : "（試し）抱っこは短めに。夜はよく鳴きます")
        remember(toolID, .temperament, written: [value])
        let observed = snapshot?.operations.filter { $0.target == target }.map(\.id) ?? []
        arrive(target: target, value: value, observing: observed)
        applyFamilyWrites()
    }

    /// Two people change the same item at once, each without seeing the other.
    func tryConflict() {
        guard !isReal else { return }
        guard let linked = firstLinkedCat() else { message = "「この子のこと」に猫がいないので試せません。"; return }
        let (cat, toolID) = linked
        let target = FamilyNotebookTarget(familyCatID: cat, field: .litter)
        let mine = FamilyNotebookValue.text("（試し）砂は週に 1 回、全部かえる")
        let theirs = FamilyNotebookValue.text("（試し）砂は 2 週に 1 回、全部かえる")
        remember(toolID, .litter, written: [mine, theirs])
        let before = snapshot?.operations.filter { $0.target == target }.map(\.id) ?? []
        do { try store?.edit(target: target, value: mine, author: Self.me); reload() }
        catch { message = "試しの書き込みを入れられませんでした。"; return }
        arrive(target: target, value: theirs, observing: before)
        applyFamilyWrites()
    }

    private func firstLinkedCat() -> (UUID, UUID)? {
        guard let care = CatCareStore.shared.state else { return nil }
        let reviewProfile = "11111111-1111-4111-8111-111111111111"
        for mapping in snapshot?.mappings ?? [] where mapping.recordID == nil {
            if CommandLine.arguments.contains("--localized-family-entry"),
               let toolID = mapping.toolCatID, let record = care.record(catID: toolID),
               record.profileID?.uuidString != reviewProfile && record.catID.uuidString != reviewProfile { continue }
            if let toolID = mapping.toolCatID, care.record(catID: toolID) != nil,
               state(mapping.familyCatID, .name)?.isDeleted != true { return (mapping.familyCatID, toolID) }
        }
        return nil
    }

    private func arrive(target: FamilyNotebookTarget, value: FamilyNotebookValue, observing: [UUID]) {
        guard let store, let snapshot else { return }
        let operation = FamilyNotebookOperation(
            familyID: snapshot.familyID, target: target, value: value,
            version: .init(clock: snapshot.clock + 1, deviceID: Self.tryoutDevice, operationID: UUID()),
            author: Self.tryout, editedAt: Date(), observedOperationIDs: observing)
        do {
            try store.receive([operation])
            try store.acknowledge(.init(familyID: snapshot.familyID, operationID: operation.id, version: operation.version))
            reload()
        } catch {
            message = "試しの書き込みを入れられませんでした。"
        }
    }

    /// Keeps what 「この子のこと」 said before a test button, to put it back.
    private func remember(_ toolID: UUID, _ field: FamilyNotebookField, written: [FamilyNotebookValue]) {
        var undos = loadUndos()
        if let index = undos.firstIndex(where: { $0.toolCatID == toolID && $0.field == field }) {
            undos[index].written += written
        } else {
            undos.append(Undo(toolCatID: toolID, field: field, previous: catCareValue(toolID, field), written: written))
        }
        if let data = try? JSONEncoder().encode(undos) { UserDefaults.standard.set(data, forKey: Self.undoKey) }
    }

    private func loadUndos() -> [Undo] {
        guard let data = UserDefaults.standard.data(forKey: Self.undoKey) else { return [] }
        return (try? JSONDecoder().decode([Undo].self, from: data)) ?? []
    }

    private func catCareValue(_ toolID: UUID, _ field: FamilyNotebookField) -> FamilyNotebookValue? {
        guard let snapshot, let care = CatCareStore.shared.state,
              let cat = snapshot.activeMappings.first(where: { $0.recordID == nil && $0.toolCatID == toolID })?.familyCatID,
              let plan = try? Self.plan(care, family: snapshot.familyID, mappings: snapshot.activeMappings) else { return nil }
        return plan.entries.first { $0.target == FamilyNotebookTarget(familyCatID: cat, field: field) }?.value
    }

    /// Only items still showing a test value go back; anything you wrote stays.
    private func undoTryouts() {
        guard !isReal else { return }
        let undos = loadUndos().filter { undo in catCareValue(undo.toolCatID, undo.field).map { undo.written.contains($0) } ?? false }
        guard !undos.isEmpty else { return }
        CatCareStore.shared.update { state in
            for undo in undos {
                guard let index = state.cats.firstIndex(where: { $0.catID == undo.toolCatID }) else { continue }
                Self.put(undo.previous ?? .clear, undo.field, into: &state.cats[index], household: &state.household,
                         by: state.deviceID, at: Date())
            }
        }
        familyWritesToCatCare += 1
    }
}

// MARK: - The notebook

struct FamilyNotebookView: View {
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @ObservedObject private var sharing = FamilyNotebookSharing.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.membershipAccess) private var access
    @State private var invites = false
    @State private var triesInvitation = false
    @State private var showsPlusOffer = false
    /// 「家族の手帳を作る」 led to Plus: once bought, go on to the name (11/6:
    /// without Plus, 作る ended in an alert with only 「閉じる」).
    @State private var createsAfterPlus = false
    /// 11/14 (family journey A3): 「Plusを始めて再開する」 led to Plus: once
    /// bought, 「わたしのPlusで再開する」 is done for the person (no second press).
    @State private var claimsAfterPlus = false
    @State private var boughtPlus = false
    /// 11/15: 「Plusをもう一度確かめる」 found Plus, but the family read after
    /// it still says sharing is stopped. Said in place of 「確認できました」.
    @State private var familyAwaitsPlus = false
    @State private var showsName = false
    /// 「家族の手帳から抜ける」 at the bottom of the notebook (11/7).
    @State private var confirmsLeave = false
    /// 「家族の手帳を終わりにする」, the payer's, under it (11/19).
    @State private var confirmsDissolve = false
    /// This iPhone sent a family photo report: 「通報への返答」 shows.
    @AppStorage(FamilyReportReplies.sentKey) private var sentPhotoReport = false
    /// 11/20: this open already asked for replies after 機種変更.
    @State private var askedReportReplies = false
    @State private var showsCats = false
    /// 11/22: the cat whose page on この子 opened the notebook. A notebook made
    /// here starts with it, as 「手帳に入れる猫を選ぶ」→「決める」 would put it in.
    var startingCat: CatCareSubject? = nil
    /// The notebook was made here; the cat goes in once it is open.
    @State private var putsInStartingCat = false
    @State private var puttingInStartingCat = false
    /// 11/23: the notebook was made here; its invitation opens once it is open.
    @State private var invitesAfterCreate = false
    /// The server's answer, or before it comes, the family as last shown here.
    private var shownMembership: FamilyMembership? {
        sharing.state.membership ?? (sharing.state == .checking ? model.lastShownMembership : nil)
    }
    /// The notebook shows: the family is known, or this iPhone is in it and
    /// the first read has not answered (its role then waits, 11/19).
    private var showsNotebook: Bool {
        shownMembership != nil || (sharing.state == .checking && model.hasFamily)
    }
    /// The newest of this person's own join requests, when it ended in the
    /// last week without joining.
    private var endedJoinNotice: String? {
        guard let latest = sharing.ownJoinResults.max(by: { $0.expiresAt < $1.expiresAt }),
              Date(timeIntervalSince1970: TimeInterval(latest.expiresAt)) > Date.now.addingTimeInterval(-7 * 86_400)
        else { return nil }
        switch latest.state {
        case .rejected: return NSLocalizedString("家族の手帳に参加できませんでした。招待した人に、もう一度確かめてください。", comment: "")
        case .expired, .cancelled: return NSLocalizedString("参加の申し込みは終わりました。もう一度参加するには、新しい招待リンクを送ってもらってください。", comment: "")
        case .pending, .approved: return nil
        }
    }

    private var presentsSheet: Bool { invites || triesInvitation || showsPlusOffer || showsName || showsCats }
    @State private var decliningRequest: FamilyNotebookJoinRequest?
    /// 「運営に知らせる」 on someone else's entry was pressed (11/14).
    @State private var reportsEntry = false
    @Environment(\.scenePhase) private var scenePhase
    /// The pressed 受け入れる/受け入れない, so only it says it is working (11/6).
    @State private var running: String?
    /// 「もう一度」 after 「つながりませんでした」 is running (11/6, 11/19).
    @State private var rechecking = false
    /// 11/16: 「もう一度」 under the unsent line is sending.
    @State private var resending = false
    /// The line was held, or 「もう一度」 did not get it sent: its code shows.
    @State private var showsSendCode = false

    private var prototypeInvitationAction: (@MainActor () -> Void)? {
#if DEBUG || INTERNAL_PRESENTATION
        guard !model.isReal else { return nil }
        return { triesInvitation = true }
#else
        return nil
#endif
    }
    @ToolbarContentBuilder private var closeToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
        // A change started here (or on a member's page, which closes first)
        // shows in the bar, never as a new row: rows here must not move (11/6).
        ToolbarItem(placement: .topBarTrailing) {
            if sharing.isWorking { ProgressView().accessibilityLabel("家族の手帳を変えています") }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                // One branch for the notebook whether the server answered yet
                // or not, so the list is not rebuilt when it does. 11/19 (UI/UX
                // 整理): a member whose role is not read yet (no family shown
                // before on this iPhone, a first read that failed, or right
                // after the 機種変更 switch) sees the notebook too, never
                // the left-copy text; only what needs the role waits.
                if showsNotebook {
                    notebook(shownMembership)
                } else {
                switch sharing.state {
                case .checking:
                    // A notebook this iPhone left or that ended: the checking
                    // state, never another home's cats for a moment.
                    if sharing.readFailed { checkFailedView } else { ProgressView() }
                case .leaving:
                    ProgressView()
                case .notInFamily:
                    // A join this person asked for ended without them, or the
                    // family stopped listing them: say so once it has, instead
                    // of quietly showing the intro (11/6, 11/19).
                    if let ended = endedJoinNotice ?? (model.showsEndedNotice ? FamilyNotebookWords.sharingEnded : nil) {
                        Label(ended, systemImage: "person.crop.circle.badge.xmark")
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 20).padding(.top, 12)
                            .accessibilityIdentifier("family-notebook-join-ended")
                    }
                    FamilyNotebookIntroView(creating: sharing.isWorking, create: {
                        if model.isReal, access.decision(for: .createOwnWindow) == .membershipRequired {
                            createsAfterPlus = true; showsPlusOffer = true
                        } else if model.isReal { showsName = true }
                        else { Task { if await sharing.perform({ try await sharing.service.createFamily(operationID: $0) }) { UsageCounter.shared.count(.familyCreated) } } }
                    }, tryInvitation: prototypeInvitationAction)
                    // 11/18: replies stay readable after leaving the family.
                    .safeAreaInset(edge: .bottom) {
                        if sentPhotoReport || FamilyReportReplies.showsFixture { FamilyReportRepliesRow() }
                    }
                case .pendingApproval:
                    // 11/19 (UI/UX 整理): the same words wherever it waits.
                    ContentUnavailableView(FamilyNotebookWords.awaitingApproval, systemImage: "hourglass",
                                           description: Text(FamilyNotebookWords.awaitingApprovalNext))
                case .waitingForKeys:
                    ContentUnavailableView(FamilyNotebookWords.receiving, systemImage: "book.closed")
                case .inFamily:
                    EmptyView()
                }
                }
            }
            .navigationTitle("家族の手帳")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { closeToolbar }
            .sheet(isPresented: $invites) { FamilyNotebookInviteView() }
            .sheet(isPresented: $triesInvitation) { FamilyNotebookJoinView() }
            .sheet(isPresented: $showsName) {
                FamilyNotebookNameView {
                    showsName = false
                    Task {
                        if await sharing.perform({ try await sharing.service.createFamily(operationID: $0) }) {
                            UsageCounter.shared.count(.familyCreated)  // Usage (11/7)
                            putsInStartingCat = startingCat != nil
                            invitesAfterCreate = true
                        }
                    }
                }
            }
            .sheet(isPresented: $showsCats) { FamilyNotebookCatSelectionView() }
            .sheet(isPresented: $showsPlusOffer, onDismiss: {
                NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
                let claims = claimsAfterPlus && boughtPlus
                let bought = boughtPlus
                claimsAfterPlus = false
                Task {
                    // 11/15: a purchase is read by the family at once, never
                    // dropped behind a background pass.
                    if bought { await sharing.refreshAfterPlusChange() } else { await sharing.refresh() }
                    if claims { await claimPayerAfterPurchase() }
                }
                if createsAfterPlus { createsAfterPlus = false; showsName = boughtPlus }
                boughtPlus = false
            }) {
                // ADR-027 5章: the same single subscription. Making a family says
                // so (11/7: the reason read like resuming); a paused one continues.
                MembershipOfferSheet(model: .live(), context: createsAfterPlus ? .createFamily : .continueFamily) { result in
                    boughtPlus = result == .completed
                    showsPlusOffer = false
                }
            }
            .alert("家族の手帳", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(model.message ?? "") }
            .alert("家族の手帳", isPresented: Binding(get: { sharing.failure != nil }, set: { if !$0 { sharing.failure = nil } })) {
                // Making a family needs Plus: the way to it, not only 「閉じる」.
                if sharing.failure == .plusRequired {
                    Button("Plusについて") { createsAfterPlus = true; showsPlusOffer = true }
                }
                Button("閉じる", role: .cancel) {}
            } message: { Text(sharing.failure?.message ?? "") }
            .confirmationDialog(decliningTitle, isPresented: decliningPresented, titleVisibility: .visible,
                                presenting: decliningRequest, actions: decliningActions)
        }
        .onChange(of: sharing.isWorking) { _, working in if !working { running = nil } }
        // 11/15 (1115q): no loop of its own; the one schedule
        // (FamilyNotebookAutoCheck) reads 「参加を待っている人」 every 20 s and
        // the whole family every 60 s while this is open. An open sheet
        // (inviting, choosing cats) is not redrawn under the person (11/5).
        .onAppear {
            FamilyNotebookAutoCheck.shared.appeared(.notebook)
            // Test builds (the family on this iPhone alone) send nothing.
            // 11/20: nothing known yet and no read running: one read, so the
            // spinner ends in the family, the intro or 「もう一度」, never waits.
            if FamilyAutoCheckPolicy.screenReadsOnAppear(real: model.isReal, checking: sharing.state == .checking,
                                                         reading: sharing.isReading) { Task { await sharing.refresh() } }
        }
        .onDisappear { FamilyNotebookAutoCheck.shared.disappeared(.notebook); askedReportReplies = false }
        // 11/20: after 機種変更 or a reinstall, replies to reports sent before
        // (at most one read per open; none once the row shows or none was
        // found in this launch). The 「表示しない」 entries come back from the Keychain.
        .task(id: model.hasFamily) {
            FamilyHiddenOperations.restore()
            guard model.isReal, model.hasFamily, !askedReportReplies else { return }
            askedReportReplies = true
            await FamilyReportReplies.discoverReplies(notebookLoaded: model.hasFamily)
        }
        // 11/22: a notebook made from a cat's page starts with that cat
        // (right after creating, the 猫 section was empty). The same path as
        // the chooser's 「決める」; if it does not go through, the notebook
        // stays as made and the chooser is there as before.
        .task(id: putsInStartingCat && model.hasFamily) {
            guard putsInStartingCat, model.hasFamily, let startingCat else { return }
            putsInStartingCat = false
            puttingInStartingCat = true
            await putIn(startingCat)
            puttingInStartingCat = false
        }
        // 11/23: as a まど does, a notebook just made opens its invitation at
        // once (after the starting cat is in, so the message names it).
        // Only where 「招待する」 itself is offered.
        .task(id: invitesAfterCreate && model.hasFamily && !putsInStartingCat && !puttingInStartingCat
              && shownMembership?.canInvite == true && sharing.pause == nil) {
            guard invitesAfterCreate, model.hasFamily, !putsInStartingCat, !puttingInStartingCat,
                  shownMembership?.canInvite == true, sharing.pause == nil else { return }
            invitesAfterCreate = false
            invites = true
        }
        .onChange(of: presentsSheet, initial: true) { _, open in FamilyNotebookAutoCheck.shared.holdsRedraw = open }
        // 11/16: the notebook gone, nothing on screen waits for a sheet; a
        // hold left on would stop every automatic read until it opens again.
        .onDisappear { FamilyNotebookAutoCheck.shared.holdsRedraw = false }
        .onAppear { model.markSeen() }
        .onDisappear { model.markSeen() }
        // 11/19 (UI/UX 整理): 「同じ子ですか」 is asked by the この子 tab only,
        // not again when the notebook opens.
    }

    /// 11/22: the cat of the page the notebook was made from, put in with
    /// `sharePersonalCats`, as the chooser does. A cat already in it, or one
    /// whose record cannot be read, is left to the chooser.
    private func putIn(_ subject: CatCareSubject) async {
        guard model.isReal, CatCareStore.shared.canSave,
              let record = CatCareStore.shared.ensureRecord(for: subject),
              !model.familyCats.contains(where: { $0.toolID == record.catID }) else { return }
        do {
            try await model.sharePersonalCats([record.catID])
            await sharing.refresh()
        } catch {
            // Nothing said: the notebook is made, and 「手帳に入れる猫を選ぶ」 still puts it in.
        }
    }

    /// Who is in the family, and what they wrote lately (like the activity of
    /// a shared note). The writing itself lives in 「この子のこと」 and the tools.
    /// `membership` nil: this iPhone is in the family and its first read has
    /// not answered (11/19): inviting, leaving and a person's page wait for it.
    private func notebook(_ membership: FamilyMembership?) -> some View {
        List {
            // One state line at most (11/19 UI/UX 整理).
            if let pause = sharing.pause {
                pausedSection(pause)
            } else if sharing.awaitsNewMember {
                // 11/21: writing waits until the newly approved person is in
                // (reading goes on); one line instead of silence.
                Section {
                    Label(FamilyNotebookWords.awaitsNewMember, systemImage: "person.badge.clock")
                        .accessibilityIdentifier("family-notebook-awaits-member")
                }
            } else if sharing.showsUnsentLine {
                unsentSection
            } else if sharing.state == .checking && sharing.readFailed {
                checkFailedSection
            }
            Section {
                ForEach(model.members, id: \.personID) { member in
                    // A person's page only where something can be done there
                    // (the payer taking someone else out, 11/19); otherwise
                    // the row does not open an empty page.
                    if let membership, membership.canRemoveMember, !model.isMe(member) {
                        NavigationLink {
                            FamilyNotebookMemberView(member: member, membership: membership)
                        } label: {
                            Label(model.displayMemberName(member), systemImage: "person.crop.circle.fill")
                        }
                    } else {
                        Label(model.displayMemberName(member), systemImage: "person.crop.circle.fill")
                    }
                }
                // Everyone in the family invites (the family decision in #543),
                // while sharing goes on.
                if membership?.canInvite == true && sharing.pause == nil {
                    Button { invites = true } label: { Label("招待する", systemImage: "person.badge.plus") }
                        .accessibilityIdentifier("family-notebook-invite")
                }
            } header: {
                Text("家族")
            }
            // No footer here: on 332 its height flipped by 14px on every
            // redraw while the notebook loaded, and everything under 「招待する」
            // jolted (screen recording 11/5 21:39). The invite sheet already
            // says invited people are free.
            if model.isReal {
                Section("猫") {
                    ForEach(model.orderedFamilyCats) { cat in
                        FamilyNotebookSharedCatRow(name: cat.name, remove: {
                            do { try model.unshareCat(cat.id); Task { await sharing.refresh() } }
                            catch { sharing.failure = error as? FamilySharingError ?? .serviceUnavailable }
                        }) {
                            FamilyNotebookCatThumbnail(familyCat: cat.id, profile: model.linkedProfile(of: cat.id))
                        }
                    }
                    // Choosing which cats the notebook holds, not adding a new cat (11/7).
                    Button { showsCats = true } label: { Label("手帳に入れる猫を選ぶ", systemImage: "checklist") }
                        .accessibilityIdentifier("family-notebook-add-cat")
                }
                if !sharing.requests.isEmpty {
                    Section("参加を待っている人") {
                        ForEach(sharing.requests, id: \.id) { request in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(request.displayName)
                                HStack {
                                    Button { running = "受け入れる:\(request.id)"; decide(request, approve: true) } label: {
                                        WorkingLabel(title: NSLocalizedString("受け入れる", comment: ""), workingTitle: NSLocalizedString("返事をしています…", comment: ""),
                                                     working: running == "受け入れる:\(request.id)")
                                    }
                                    Button(role: .destructive) { decliningRequest = request } label: {
                                        WorkingLabel(title: NSLocalizedString("受け入れない", comment: ""), workingTitle: NSLocalizedString("返事をしています…", comment: ""),
                                                     working: running == "受け入れない:\(request.id)")
                                    }
                                }.buttonStyle(.bordered).disabled(sharing.isWorking)
                            }
                        }
                    }
                } else if sharing.requestsElsewhere {
                    // 11/21: the request is for an invitation sent from
                    // another iPhone, the only one that can answer it.
                    Section("参加を待っている人") {
                        Text(FamilyNotebookWords.requestElsewhere)
                            .accessibilityIdentifier("family-notebook-request-elsewhere")
                    }
                }
            }
            if !model.recentFromFamily.isEmpty {
                Section("最近の書き込み") {
                    ForEach(visibleRecentFromFamily) { operation in
                        // 11/26: a visible 「…」 (it was a long press only, so
                        // 「運営に知らせる」 could not be found by looking).
                        LabeledContent {
                            HStack(spacing: 4) {
                                Text(FamilyNotebookRecentDate.text(operation.editedAt))
                                Menu {
                                    // Hiding is local to this iPhone; nobody is told.
                                    Button("この書き込みを表示しない", systemImage: "eye.slash") { hide(operation) }
                                    // Review (11/14, 1.2): a way to tell us, through the same
                                    // contact page as Settings. Nothing about the entry is sent.
                                    if AppPublicLinksConfiguration.current.supportURL != nil {
                                        Button("運営に知らせる", systemImage: "exclamationmark.bubble") { reportsEntry = true }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis").frame(width: 36, height: 44)
                                }
                                .accessibilityLabel("その他")
                                .accessibilityIdentifier("family-notebook-recent-more")
                            }
                        } label: {
                            Text(model.place(of: operation))
                            Text(model.shownName(operation.author))
                        }
                    }
                    // Undo, in the same form as まど's 「表示しない・ブロックした人」.
                    if visibleRecentFromFamily.count < model.recentFromFamily.count {
                        NavigationLink {
                            FamilyHiddenOperationsView()
                        } label: {
                            Label("表示しない書き込み", systemImage: "eye.slash")
                        }
                        .accessibilityIdentifier("family-notebook-hidden-operations")
                    }
                }
            }
            if model.isReal || FamilyReportReplies.showsFixture, let author = model.currentAuthor, let family = model.snapshot?.familyID {
                NotebookDailyLimits(person: author.personID, family: family)
                    .id(author.personID + family.uuidString)
            }
            // Leaving only the notebook, where the notebook is (11/7): it was
            // behind your own name, and Settings' row ends every window too.
            // 11/19 (UI/UX 整理): ending the family for everyone is here too,
            // under it (it was on the payer's own page): one place to end.
            if let membership, membership.canLeave {
                Section {
                    Button("家族の手帳から抜ける", role: .destructive) { confirmsLeave = true }
                        .disabled(sharing.isWorking)
                        .accessibilityIdentifier("family-notebook-leave")
                } footer: {
                    Text(FamilyNotebookWords.leaveDetail(payer: membership.role == .payer))
                }
                if membership.canDissolve {
                    Section {
                        Button("家族の手帳を終わりにする", role: .destructive) { confirmsDissolve = true }
                            .disabled(sharing.isWorking)
                            .accessibilityIdentifier("family-notebook-dissolve")
                    } footer: {
                        Text(FamilyNotebookWords.dissolveDetail)
                    }
                }
            }
            // 11/18: only on an iPhone that sent a family photo report.
            if sentPhotoReport || FamilyReportReplies.showsFixture {
                Section {
                    NavigationLink { FamilyReportRepliesView() } label: {
                        Label("通報への返答", systemImage: "exclamationmark.bubble")
                    }
                    .accessibilityIdentifier("family-notebook-report-replies")
                }
            }
#if DEBUG || INTERNAL_PRESENTATION
            if model.isReal { sendDiagnosticsSection }
            if !model.isReal && !CommandLine.arguments.contains("--english-review-capture") { Section {
                DisclosureGroup("テスト用") {
                    Button("家族が書いたときを試す") { model.tryFamilyWrite() }
                    Button("2 人が同時に直したときを試す") { model.tryConflict() }
                    Button("家族（試し）がPlusを使っていて抜けたときを試す") {
                        prototype?.pretendPayerLeft(hasPlus: access.decision(for: .openGrowingSummary) == .allowed)
                        Task { await sharing.refresh() }
                    }
                }
            } footer: {
                Text("試した結果は、この画面のいちばん上に出ます。「家族が書いた」は「この子のこと」の接し方・トイレに（試し）の文が入ります。家族を終えると元に戻ります。")
            } }
#endif
        }
        .refreshable { if !sharing.isWorking { await sharing.refresh(reportsFailure: true) } }
        .alert("運営に知らせる", isPresented: $reportsEntry) {
            if let url = AppPublicLinksConfiguration.current.supportURL { Link("お問い合わせ", destination: url) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(FamilyNotebookWords.reportEntry)
        }
        // The only place to leave (11/7: your own page no longer offers it).
        .confirmationDialog("家族の手帳から抜けますか？", isPresented: $confirmsLeave, titleVisibility: .visible) {
            Button("抜ける", role: .destructive) {
                Task { await sharing.perform { _ = try await sharing.service.leaveFamily(operationID: $0) } }
            }
        }
        .confirmationDialog("家族の手帳を終わりにしますか？", isPresented: $confirmsDissolve, titleVisibility: .visible) {
            Button("終わりにする", role: .destructive) {
                Task { await sharing.perform { _ = try await sharing.service.dissolveFamily(operationID: $0) } }
            }
        }
    }

    /// 11/19 (UI/UX 整理): the read did not reach the family. One line and
    /// 「もう一度」, as 「通報への返答」 says it.
    private var checkFailedSection: some View {
        Section {
            // 11/22 (1122n): the app's one sentence for no connection.
            Label(FamilyNotebookOfflineText.sentence, systemImage: "exclamationmark.arrow.circlepath")
                .accessibilityIdentifier("family-notebook-check-failed")
            recheckButton
        }
    }

    /// The same, before anything of the notebook can show.
    private var checkFailedView: some View {
        ContentUnavailableView {
            Label(FamilyNotebookOfflineText.title, systemImage: "exclamationmark.arrow.circlepath")
        } description: {
            Text(FamilyNotebookOfflineText.next)
        } actions: {
            recheckButton
        }
        .accessibilityIdentifier("family-notebook-check-failed")
    }

    private var recheckButton: some View {
        Button {
            rechecking = true
            Task {
                defer { rechecking = false }
                // The person's own read (their call budget); the line says
                // the result, so no alert as well.
                await SharingPersonAction.run { _ = await sharing.refreshAfterPlusChange(reportsFailure: false) }
            }
        } label: {
            WorkingLabel(title: NSLocalizedString("もう一度", comment: ""), workingTitle: NSLocalizedString("確認しています…", comment: ""), working: rechecking)
        }
        .disabled(rechecking || sharing.isWorking)
        .accessibilityIdentifier("family-notebook-check-retry")
    }

    private var prototype: FamilyNotebookPrototypeSharing? { sharing.service as? FamilyNotebookPrototypeSharing }

    /// Entries this iPhone chose not to show. Kept here only (11/20: with a
    /// copy in its Keychain, FamilyHiddenOperations); the family and the
    /// server never learn about it.
    @AppStorage(FamilyHiddenOperationsMemory.defaultsKey) private var hiddenOperationIDs = ""
    private var visibleRecentFromFamily: [FamilyNotebookOperation] {
        let hidden = FamilyHiddenOperationsMemory.ids(hiddenOperationIDs)
        return model.recentFromFamily.filter { !hidden.contains(String(describing: $0.id)) }
    }
    private func hide(_ operation: FamilyNotebookOperation) {
        var hidden = FamilyHiddenOperationsMemory.ids(hiddenOperationIDs)
        hidden.insert(String(describing: operation.id))
        hiddenOperationIDs = FamilyHiddenOperationsMemory.text(hidden)
        FamilyHiddenOperations.keep(hiddenOperationIDs)
    }

    // Kept out of the body chain so the type checker stays fast.
    private var decliningTitle: String { String(format: NSLocalizedString("%@さんを受け入れませんか？", comment: ""), "\(decliningRequest?.displayName ?? "")") }
    private var decliningPresented: Binding<Bool> {
        Binding(get: { decliningRequest != nil }, set: { if !$0 { decliningRequest = nil } })
    }
    @ViewBuilder private func decliningActions(_ request: FamilyNotebookJoinRequest) -> some View {
        Button("受け入れない", role: .destructive) { running = "受け入れない:\(request.id)"; decide(request, approve: false) }
        Button("キャンセル", role: .cancel) {}
    }

    private func decide(_ request: FamilyNotebookJoinRequest, approve: Bool) {
        guard let real = sharing.service as? ProductionFamilyNotebookSharingService else { return }
        Task {
            // 11/15: the answered request leaves the list once the relay took
            // it; pressing a stale row again only finds it gone (staleRoster).
            if await sharing.perform({ try await real.decide(requestID: request.id, approve: approve, operationID: $0) }) {
                sharing.forgetRequest(request.id)
            }
        }
    }
}

extension FamilyNotebookView {
    /// 11/14 (family journey A3): after 「Plusを始めて再開する」 and a purchase,
    /// the same as pressing 「わたしのPlusで再開する」 — only when the family
    /// now offers it. Otherwise the section shows what it shows today
    /// (「Plusをもう一度確かめる」 while the family has not seen the Plus yet).
    private func claimPayerAfterPurchase() async {
        guard case let .noPayer(canClaim, handoverPending)? = sharing.pause,
              PlusPurchaseContinuation.claimsFamilyPayer(bought: true, canClaim: canClaim,
                                                         handoverPending: handoverPending)
        else { return }
        _ = await sharing.perform { try await sharing.service.claimPayer(operationID: $0) }
    }

    /// 11/15 (TestFlight 378): 「Plusをもう一度確かめる」 found Plus. Read the
    /// family again at once; the paused box goes when the family sees the
    /// Plus. If it still does not, say that, never 「確認できました」 under
    /// 「共有が止まっています」.
    private func recheckFamilyAfterPlus() async {
        familyAwaitsPlus = false
        guard await sharing.refreshAfterPlusChange() else { return }
        familyAwaitsPlus = PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: sharing.pause, hasPersonalPlus: access.hasPersonalPlus())
    }

    @ViewBuilder private var familyAwaitsPlusLine: some View {
        if familyAwaitsPlus {
            Text(FamilyNotebookWords.familyAwaitsPlus)
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("family-notebook-awaits-plus")
        }
    }

    /// 11/16: writing of this iPhone has not reached the family for a while
    /// (FamilyNotebookSendHealth). One line and 「もう一度」, nothing about why;
    /// gone once it is sent. Never while all is sent.
    private var unsentSection: some View {
        Section {
            Label("家族に届けられていない書き込みがあります。", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                .accessibilityIdentifier("family-notebook-unsent")
                // Held: the code to tell support (no explanation on screen).
                .onLongPressGesture { showsSendCode = true }
                // The same for VoiceOver, named with the line's own word.
                .accessibilityAction(named: NSLocalizedString("コード", comment: "")) { showsSendCode = true }
            if showsSendCode {
                Text(NSLocalizedString("コード：", comment: "") + sharing.sendCode)
                    .font(.caption2).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("family-notebook-unsent-code")
            }
            Button {
                resending = true
                Task {
                    defer { resending = false }
                    await sharing.resendUnsent()
                    if sharing.showsUnsentLine { showsSendCode = true }
                }
            } label: {
                WorkingLabel(title: NSLocalizedString("もう一度", comment: ""), workingTitle: NSLocalizedString("もう一度", comment: ""), working: resending)
            }
            .disabled(resending || sharing.isWorking)
            .accessibilityIdentifier("family-notebook-unsent-retry")
        }
    }

#if DEBUG || INTERNAL_PRESENTATION
    /// Internal builds only (11/16): why this iPhone's writing last failed to
    /// go, when, and how much waits. The kind only; never in the App Store app.
    private var sendDiagnosticsSection: some View {
        Section {
            DisclosureGroup("テスト用：送信") {
                LabeledContent("未送信", value: "\(sharing.unsentCount)")
                LabeledContent("最後の失敗", value: sharing.sendHealth.last?.kind ?? NSLocalizedString("なし", comment: ""))
                if let at = sharing.sendHealth.last?.at {
                    LabeledContent("時刻", value: at.formatted(date: .numeric, time: .standard))
                }
                LabeledContent("続けて失敗", value: "\(sharing.sendHealth.failures)")
            }
            .accessibilityIdentifier("family-notebook-send-diagnostics")
        }
    }
#endif

    /// Shown while new writing does not reach the family (1029e). Everything
    /// written stays; only sharing stops. After the payer left, anyone with
    /// Plus may carry it on, and someone without Plus may start it.
    private func pausedSection(_ pause: FamilySharingPause) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("家族との共有が止まっています", systemImage: "pause.circle")
                    .font(.headline)
                Text(FamilyNotebookWords.pausedDetail(pause))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("family-notebook-paused")
            if case .payerPlusUnverified(isPayer: true) = pause {
                // The payer's own Plus lapsed: renewing it brings everyone back
                // (11/6: the notebook said it would come back by itself). This
                // iPhone shows Plus: check it again right here (11/7).
                if access.hasPersonalPlus() {
                    // One row whatever the check shows (11/15: the app quit around
                    // this check while rows came and went); the box goes as a whole.
                    VStack(alignment: .leading, spacing: 8) {
                        MembershipRestoreButton(title: NSLocalizedString("Plusをもう一度確かめる", comment: ""), look: .wide,
                                                identifier: "family-notebook-payer-restore", showsFound: false) {
                            Task { await recheckFamilyAfterPlus() }
                        }
                        familyAwaitsPlusLine
                    }
                } else {
                    Button { showsPlusOffer = true } label: {
                        Text("Plusを続けて再開する").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("family-notebook-payer-renew")
                }
            }
            if case let .noPayer(canClaim, handoverPending) = pause, !handoverPending {
                if canClaim {
                    Button {
                        Task { await sharing.perform { try await sharing.service.claimPayer(operationID: $0) } }
                    } label: {
                        Group {
                            if sharing.isWorking { ProgressView() } else { Text("わたしのPlusで再開する").font(.headline) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(sharing.isWorking)
                    .accessibilityIdentifier("family-notebook-claim-payer")
                } else if access.hasPersonalPlus() {
                    // This iPhone has Plus but the family side does not see it yet:
                    // check it again right here, never the offer (11/5, 11/7).
                    // One row whatever the check shows (11/15: the app quit around
                    // this check while rows came and went); the box goes as a whole.
                    VStack(alignment: .leading, spacing: 8) {
                        MembershipRestoreButton(title: NSLocalizedString("Plusをもう一度確かめる", comment: ""), look: .wide,
                                                identifier: "family-notebook-restore-plus", showsFound: false) {
                            Task { await recheckFamilyAfterPlus() }
                        }
                        familyAwaitsPlusLine
                    }
                } else {
                    Button { claimsAfterPlus = true; showsPlusOffer = true } label: {
                        HStack(spacing: 8) {
                            Text("Plusを始めて再開する").font(.headline)
                            FamilyNotebookPlusMark()
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Plusを始めて再開する")
                    .accessibilityIdentifier("family-notebook-continue-plus")
                }
            }
            // 11/19 (UI/UX 整理): no footer; the one sentence above says it.
        }
    }
}

/// Sharing a farewell day with the family (1029h): only after this person
/// saw the cat, the day and what it means, and only what they saw. Saying
/// yes saves it for sending; it is never shown as delivered from that alone.
struct FamilyFarewellShareSheet: View {
    let toolCatID: UUID
    var changed: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var state: FamilyFarewellSharingState?
    @State private var preview: FamilyFarewellPreview?
    /// Kept until the outcome is known, so a retry is the same operation.
    @State private var consentOperation: UUID?
    @State private var revokeOperation: UUID?
    @State private var working = false
    @State private var errorMessage: String?
    @State private var confirmsRevoke = false
    /// The pressed button, so only it says it is working (11/6).
    @State private var running: String?

    private var service: any FamilyNotebookSharingService { FamilyNotebookSharing.shared.service }

    var body: some View {
        NavigationStack {
            Form {
                if let preview {
                    previewSections(preview)
                } else if let state {
                    stateSections(state)
                } else if errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let errorMessage {
                    Section { Label(errorMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
            }
            .navigationTitle("旅立った日")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 11/25: not while sharing is sent. 「戻る」 dropped the
                    // operation a retry needs, so it could be shared twice.
                    Group {
                        if preview != nil {
                            Button("戻る") { preview = nil; consentOperation = nil; errorMessage = nil }
                        } else {
                            Button("閉じる") { dismiss() }
                        }
                    }
                    .disabled(working)
                }
            }
            .confirmationDialog("この日付の共有をやめますか？", isPresented: $confirmsRevoke, titleVisibility: .visible) {
                Button("共有をやめる", role: .destructive) { running = "共有をやめる"; Task { await revoke() } }
            } message: {
                Text(state?.revocationExplanation ?? "")
            }
            .interactiveDismissDisabled(working)
            .onChange(of: working) { _, working in if !working { running = nil } }
        }
        .task { await load() }
    }

    @ViewBuilder
    private func previewSections(_ preview: FamilyFarewellPreview) -> some View {
        Section {
            LabeledContent("猫", value: preview.catName)
            LabeledContent("旅立った日", value: FamilyNotebookWords.dayText(preview.day))
        } footer: {
            Text(preview.explanation)
        }
        if let current = preview.currentSharedDay, current != preview.day {
            Section {
                Text(String(format: NSLocalizedString("いま家族の手帳には、%@が共有した%@が出ています。共有すると、この日付に替わります。", comment: ""), "\(preview.currentSharedAuthor?.displayName ?? NSLocalizedString("家族", comment: ""))", "\(FamilyNotebookWords.dayText(current))"))
                    .font(.subheadline)
            }
        }
        Section {
            Button {
                Task { await consent(preview) }
            } label: {
                Group {
                    if working { ProgressView() } else { Text("共有する").font(.headline) }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(working)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("family-farewell-consent")
        }
    }

    @ViewBuilder
    private func stateSections(_ state: FamilyFarewellSharingState) -> some View {
        Section {
            LabeledContent("このiPhoneの日付", value: state.localDay.map(FamilyNotebookWords.dayText) ?? NSLocalizedString("記録なし", comment: ""))
            if let shared = state.sharedDay {
                LabeledContent("家族の手帳", value: FamilyNotebookWords.dayText(shared))
            }
        } footer: {
            Text(FamilyNotebookWords.farewellDetail(state))
        }
        .accessibilityIdentifier("family-farewell-state")
        if state.localDay != nil, !state.hasConsentForLocalDay, !state.sharingPending {
            Section {
                Button {
                    running = NSLocalizedString("家族と共有する", comment: "")
                    Task { await loadPreview() }
                } label: {
                    WorkingLabel(title: state.consentedDay == nil ? NSLocalizedString("家族と共有する", comment: "") : NSLocalizedString("この日付を共有し直す", comment: ""),
                                 workingTitle: NSLocalizedString("準備しています…", comment: ""), working: running == "家族と共有する")
                }
                .disabled(working)
                .accessibilityIdentifier("family-farewell-share")
            }
        }
        if state.consentedDay != nil, !state.revocationPending {
            Section {
                Button(role: .destructive) { confirmsRevoke = true } label: {
                    WorkingLabel(title: NSLocalizedString("この日付の共有をやめる", comment: ""), workingTitle: NSLocalizedString("やめています…", comment: ""), working: running == "共有をやめる")
                }
                    .disabled(working)
                    .accessibilityIdentifier("family-farewell-revoke")
            } footer: {
                if state.mayAlreadyHaveBeenShared {
                    Text("すでに家族に届いているかもしれません。届いた日付は取り消せません。")
                }
            }
        }
    }

    private func load() async {
        do {
            state = try await FamilyNotebookSharing.waitingForCheck { try await service.loadFarewellSharing(toolCatID: toolCatID) }
        } catch is CancellationError {
        } catch {
            errorMessage = (error as? FamilySharingError ?? .serviceUnavailable).message
        }
    }

    private func loadPreview() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            working = true; defer { working = false }
            errorMessage = nil
            do {
                preview = try await FamilyNotebookSharing.waitingForCheck { try await service.previewFarewellSharing(toolCatID: toolCatID) }
                consentOperation = nil
            } catch {
                errorMessage = (error as? FamilySharingError ?? .serviceUnavailable).message
            }
        }
    }

    private func consent(_ preview: FamilyFarewellPreview) async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            working = true; defer { working = false }
            errorMessage = nil
            let operation = consentOperation ?? UUID()
            consentOperation = operation
            do {
                try await service.consentToShareFarewell(previewID: preview.id, operationID: operation)
                consentOperation = nil
                self.preview = nil
                await finish()
            } catch {
                let failure = error as? FamilySharingError ?? .unknownOutcome
                // Unknown or not sent yet: the same operation next time. A changed
                // date or family needs a new look first.
                if failure == .farewellPreviewChanged { self.preview = nil }
                if failure.recovery != .retry && failure != .unknownOutcome { consentOperation = nil }
                errorMessage = failure.message
            }
        }
    }

    private func revoke() async {
        // 1115s: the person's own action, outside the automatic budget.
        await SharingPersonAction.run {
            working = true; defer { working = false }
            errorMessage = nil
            let operation = revokeOperation ?? UUID()
            revokeOperation = operation
            do {
                try await service.revokeFarewellSharing(toolCatID: toolCatID, operationID: operation)
                revokeOperation = nil
                await finish()
            } catch {
                let failure = error as? FamilySharingError ?? .unknownOutcome
                if failure.recovery != .retry && failure != .unknownOutcome { revokeOperation = nil }
                errorMessage = failure.message
            }
        }
    }

    /// Saved for sending; the family's state is read again, and that is
    /// what says whether it went.
    private func finish() async {
        await FamilyNotebookSharing.shared.refresh()
        await load()
        changed()
    }
}

/// One person's page, as in Apple's family settings: what can be done about
/// this person, and what happens. Leaving and ending the family are only at
/// the bottom of the notebook (11/7, 11/19: one place), so a page opens only
/// for the payer taking someone else out.
struct FamilyNotebookMemberView: View {
    let member: FamilyNotebookAuthor
    let membership: FamilyMembership
    @ObservedObject private var sharing = FamilyNotebookSharing.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirms = false
    @State private var selectedAction: Action?

    private enum Action: Hashable { case remove }

    private var isMe: Bool { FamilyNotebookPrototype.shared.isMe(member) }
    private var actions: [Action] {
        !isMe && membership.canRemoveMember ? [.remove] : []
    }

    private func title(_ action: Action) -> String {
        switch action {
        case .remove: NSLocalizedString("この人を手帳から外す", comment: "")
        }
    }

    private func explanation(_ action: Action) -> String {
        switch action {
        case .remove: NSLocalizedString("この人がこれから書くことは、家族に届かなくなります。", comment: "")
        }
    }

    private func question(_ action: Action) -> String {
        switch action {
        case .remove: String(format: NSLocalizedString("%@さんを家族の手帳から外しますか？", comment: ""), "\(member.displayName)")
        }
    }

    private func confirmation(_ action: Action) -> String {
        switch action {
        case .remove: NSLocalizedString("外す", comment: "")
        }
    }

    /// Back to the notebook first, then the operation: its refresh replaces the
    /// list that opened this page, which must not happen under it (11/6). A
    /// failure shows on the notebook.
    private func run(_ action: Action) {
        let sharing = self.sharing
        let service = sharing.service
        let personID = member.personID
        dismiss()
        Task {
            await sharing.perform { operationID in
                switch action {
                case .remove: try await service.removeMember(personID: personID, operationID: operationID)
                }
            }
        }
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(member.displayName).font(.title2.bold())
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            ForEach(actions, id: \.self) { action in
                Section {
                    Button(title(action), role: .destructive) { selectedAction = action; confirms = true }
                        .disabled(sharing.isWorking)
                } footer: {
                    Text(explanation(action))
                }
            }
        }
        .navigationTitle(member.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(selectedAction.map(question) ?? "", isPresented: $confirms, titleVisibility: .visible) {
            if let action = selectedAction, actions.contains(action) {
                Button(confirmation(action), role: .destructive) { run(action) }
            }
        }
    }
}

/// Before there is a family: what it is, in a sentence, and the button.
struct FamilyNotebookIntroView: View {
    var creating = false
    var create: (@MainActor () -> Void)?
    /// Test builds only: open an invitation as the invited person sees it.
    var tryInvitation: (@MainActor () -> Void)?
    @Environment(\.membershipAccess) private var access

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            // 11/12 (review 22): のわ looking in from a warm window, not the
            // gray people symbol. The cream keeps the black cat visible in dark mode.
            NekoPalette.cream
                .frame(width: 168, height: 112)
                .overlay(alignment: .bottom) {
                    Image("Nowa-peek")
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(height: 82)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityHidden(true)
            Text("家族の手帳").font(.title2.bold())
            Text("この子のこと・病院・預けるときを、\n一緒にお世話する人と共有できます。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button { create?() } label: {
                Group {
                    if creating {
                        ProgressView()
                    } else {
                        HStack(spacing: 8) {
                            Text("家族の手帳を作る").font(.headline)
                            FamilyNotebookPlusMark()
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .disabled(create == nil || creating)
            .accessibilityLabel(FamilyNotebookPlusMark.isShown(for: access) ? NSLocalizedString("家族の手帳を作る、Plus", comment: "") : NSLocalizedString("家族の手帳を作る", comment: ""))
            Text("招待された人は無料です。")
                .font(.footnote).foregroundStyle(.secondary)
#if DEBUG || INTERNAL_PRESENTATION
            if let tryInvitation {
                Button("招待を受けたときを試す（テスト用）") { tryInvitation() }
                    .font(.footnote)
                    .accessibilityIdentifier("family-notebook-try-invitation")
            }
#endif
        }
        .padding(24)
    }
}

/// 「Plus」 on the button that needs it, the way apps mark a paid action.
/// Shown only when the same decision that gates the button says Plus is
/// needed. A member, even offline or while launch is still checking, does not
/// see it (11/5).
struct FamilyNotebookPlusMark: View {
    @Environment(\.membershipAccess) private var access

    static func isShown(for access: MembershipAccessContext, now: Date = .now) -> Bool {
        access.decision(for: .createOwnWindow, now: now) == .membershipRequired
    }

    var body: some View {
        if Self.isShown(for: access) {
            Text(verbatim: "Plus")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.white.opacity(0.25), in: Capsule())
                .accessibilityHidden(true)
        }
    }
}

/// What the invited person sees first: who asks, and for which cats. The
/// same card in the sending preview and on the invited iPhone.
struct FamilyNotebookInvitationCard: View {
    let from: String
    let cats: [String]

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 36))
                .foregroundStyle(.white)
                .accessibilityHidden(true)
                .frame(width: 76, height: 76)
                .background(Color.accentColor.gradient, in: Circle())
            Text(String(format: NSLocalizedString("%@から、家族の手帳への招待", comment: ""), "\(from)")).font(.headline).multilineTextAlignment(.center)
            if !cats.isEmpty {
                Text(cats.joined(separator: NSLocalizedString("・", comment: ""))).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .accessibilityElement(children: .combine)
    }
}

/// Inviting, as with TimeTree or a shared note: a link sent by Messages or
/// LINE. Nothing can be sent before the family works between iPhones, so
/// this shows the invitation as it will arrive.
struct FamilyNotebookInviteView: View {
    static func inviteMessage(cats: [String]) -> String {
        let who = cats.isEmpty ? NekoOutput.invitation("うちの猫", comment: "") : cats.joined(separator: NekoOutput.invitation("・", comment: ""))
        return String(format: NekoOutput.invitation("ねこのまどの家族の手帳で、%@のことを一緒に書こう。このリンクから参加してね。", comment: ""), "\(who)")
    }

    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @ObservedObject private var sharing = FamilyNotebookSharing.shared
    @Environment(\.dismiss) private var dismiss
    @State private var invitation: FamilyInvitation?
    /// 11/14 (family journey A5): one press makes the link and opens the
    /// share sheet once it is ready; the button shows progress meanwhile.
    @State private var creating = false
    @State private var sharesInvitation = false
    /// 11/21: when the last link made on this iPhone stops by itself. The
    /// relay keeps one open invitation per family: a new one ends the one
    /// before, so a second open of this sheet says so.
    @AppStorage(FamilyNotebookInviteView.lastLinkKey) private var lastLinkExpiresAt: Double = 0
    static let lastLinkKey = "familyNotebook.lastInvitationExpiresAt"
    static let replacesEarlierLink = NSLocalizedString("新しく送ると、前に送った招待リンクは使えなくなります。", comment: "")

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                FamilyNotebookInvitationCard(from: NSLocalizedString("あなた", comment: ""), cats: model.catNames)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                Spacer()
                InvitationLanguagePicker().disabled(creating)
                Button(action: send) {
                    Group {
                        if creating { ProgressView() } else {
                            Label("招待リンクを送る", systemImage: "square.and.arrow.up").font(.headline)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!sharing.service.sendsInvitations || (sharing.isWorking && !creating))
                .accessibilityIdentifier("family-notebook-send-invitation")
                if sharing.service.sendsInvitations {
                    // 11/14 (A4): the server's 24 hours (migration 0055).
                    Text(GroupWindowPresentation.invitationLifetimeCaption)
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("family-notebook-invitation-lifetime")
                    if invitation == nil, lastLinkExpiresAt > Date.now.timeIntervalSince1970 {
                        Text(Self.replacesEarlierLink)
                            .font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("family-notebook-invitation-replaces")
                    }
                }
                // 11/19 (UI/UX 整理): that invited people are free is said
                // before making the notebook and on the invitation itself.
                if !sharing.service.sendsInvitations {
                    Text("試作のため、まだ送れません。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("招待する")
            .navigationBarTitleDisplayMode(.inline)
            // 11/25: not while the link is being made (the old link already stops).
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() }.disabled(creating) } }
            .interactiveDismissDisabled(creating)
            // A line beside the link, as for a まど: a bare URL said nothing
            // about what it was (11/6). The same system sheet as a まど's.
            .sheet(isPresented: $sharesInvitation) {
                if let invitation {
                    GroupInvitationShareSheet(
                        item: invitation.link.absoluteString,
                        message: FamilyNotebookInviteView.inviteMessage(cats: model.catNames),
                        completedUsage: .familyInviteShared
                    ) { sharesInvitation = false }
                    .presentationDetents([.medium, .large])
                    .ignoresSafeArea()
                }
            }
            // The notebook's own error, here: the notebook is under this sheet.
            .alert("家族の手帳", isPresented: Binding(get: { sharing.failure != nil && !sharesInvitation },
                                                  set: { if !$0 { sharing.failure = nil } })) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(sharing.failure?.message ?? "") }
        }
    }

    /// Makes the link on the first press and shares it when it is ready; a
    /// press while it is being made does nothing (FamilyInviteSendTap).
    private func send() {
        let hasInvitation = invitation.map { $0.expiresAt > Date.now } ?? false
        switch FamilyInviteSendTap.action(isCreating: creating, hasInvitation: hasInvitation) {
        case .ignore:
            return
        case .share:
            sharesInvitation = true
        case .create:
            creating = true
            Task {
                defer { creating = false }
                let service = sharing.service
                var made: FamilyInvitation?
                // A failure is kept in `sharing.failure` and shown above; the
                // screen stays as it was.
                // 11/15: the share sheet opens as soon as the link exists; the
                // whole-family read that followed (sync included) is left to
                // the notebook's next pass, since a link changes nothing shown.
                await sharing.perform(readsAfter: false) { made = try await service.createInvitation(operationID: $0) }
                guard let made else { return }
                invitation = made
                lastLinkExpiresAt = made.expiresAt.timeIntervalSince1970
                sharesInvitation = true
            }
        }
    }
}

/// 11/14 (family journey A5): what one press on 「招待リンクを送る」 does.
enum FamilyInviteSendTap: Equatable {
    case ignore, create, share

    static func action(isCreating: Bool, hasInvitation: Bool) -> Self {
        if isCreating { return .ignore }
        return hasInvitation ? .share : .create
    }
}

/// Opening an invitation: who asks and for which cats, then 参加する. One
/// family at a time, as in Apple's family sharing. Joining is free.
struct FamilyNotebookJoinView: View {
    var link: URL? = nil
    /// Joined from a link: the caller opens the notebook after this sheet.
    var onJoined: (() -> Void)? = nil
    @ObservedObject private var sharing = FamilyNotebookSharing.shared
    @Environment(\.dismiss) private var dismiss
    @State private var preview: FamilyInvitationPreview?
    @State private var result: FamilyJoinResult?
    /// 11/21: the invitation could not be read (the error, if any, is shown).
    @State private var previewFailed = false
    /// 11/24: why it could not be read, said on the sheet itself (no
    /// alert, no name field or 「参加する」 that could not be pressed).
    @State private var previewError: FamilySharingError?
    @State private var displayName = GroupDisplayName.remembered
    /// The keyboard goes away when 「参加する」 is pressed, so the progress shows (11/6).
    @FocusState private var typingName: Bool

    private var inFamily: Bool { sharing.state.membership != nil }
    /// The link is verified to be another family's than this iPhone's (both
    /// family IDs read on this iPhone, 11/19). Unknown is not another's.
    private var otherFamilyLink: Bool {
        guard let link, let linked = try? FamilyNotebookInvitationCapability(url: link).familyID,
              let own = FamilyNotebookPrototype.shared.snapshot?.familyID, FamilyNotebookPrototype.shared.hasFamily
        else { return false }
        return linked != own
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Spacer()
                if let preview {
                    FamilyNotebookInvitationCard(from: preview.inviterName, cats: preview.catNames)
                } else if !previewFailed {
                    // 11/21: a link that could not be read (used, replaced)
                    // no longer spins here without end.
                    ProgressView()
                }
                Text("この子のこと・病院・預けるときを、一緒に書きます。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Spacer()
                if let previewError, preview == nil {
                    Text(previewError.message)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .accessibilityIdentifier("family-notebook-preview-failed")
                    if previewError.recovery == .retry {
                        Button("もう一度") { Task { await loadPreview() } }
                            .disabled(sharing.isWorking)
                    }
                    Button("閉じる") { dismiss() }
                } else if let prior = preview?.priorRequestState, ["rejected", "cancelled", "expired"].contains(prior), result == nil {
                    Text("この招待では参加できません。新しい招待リンクを送ってもらってください。")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else if result == .pendingApproval || result == .waitingForKeys
                            || (result == nil && (preview?.priorRequestState == "pending" || sharing.state == .pendingApproval)) {
                    // Sent is not joined: say what it is waiting for, in the
                    // notebook's words (11/19 UI/UX 整理).
                    Text(result == .waitingForKeys ? FamilyNotebookWords.receiving
                         : FamilyNotebookWords.awaitingApproval + "\n" + FamilyNotebookWords.awaitingApprovalNext)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("閉じる") { dismiss() }
                } else if inFamily && !otherFamilyLink {
                    // 11/19 (UI/UX 整理): a member opening their own family's
                    // link (or one not known to be another's) is never sent
                    // toward leaving: the notebook is where they already are.
                    Text(FamilyNotebookWords.alreadyInThisFamily)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .accessibilityIdentifier("family-notebook-already-in")
                    Button { onJoined?(); dismiss() } label: {
                        Text("手帳を開く").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("family-notebook-open-own")
                } else if inFamily {
                    Text(FamilySharingError.alreadyInFamily.message)
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    if sharing.service.sendsInvitations {
                        // 11/15: the name is filled in already, so the hint
                        // never showed and it read as the notebook's name. The
                        // same heading as the まど's join screen.
                        VStack(alignment: .leading, spacing: 6) {
                            Text("あなたの名前").font(.subheadline.weight(.semibold))
                            TextField("家族に表示するあなたの名前", text: VisibleTextInput.binding($displayName))
                                .textFieldStyle(.roundedBorder)
                                .focused($typingName)
                                .disabled(sharing.isWorking)
                                .accessibilityLabel("あなたの名前")
                                .accessibilityIdentifier("family-notebook-display-name")
                        }
                    }
                    Button {
                        typingName = false
                        guard let preview else { return }
                        if sharing.service.sendsInvitations {
                            guard let name = try? GroupWire.name(displayName) else { return }
                            GroupDisplayName.remember(name)
                        }
                        Task {
                            let service = sharing.service
                            var joined: FamilyJoinResult?
                            await sharing.perform { joined = try await service.join(preview, operationID: $0) }
                            result = joined
                            if joined == .joined { onJoined?(); dismiss() }
                        }
                    } label: {
                        Group { if sharing.isWorking { ProgressView() } else { Text("参加する").font(.headline) } }
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(sharing.isWorking || preview == nil || (sharing.service.sendsInvitations && (try? GroupWire.name(displayName)) == nil))
                    .accessibilityIdentifier("family-notebook-join")
                    GroupWindowStandardsAgreement(action: NSLocalizedString("参加する", comment: ""), isFamilyNotebook: true)
                }
                if result == nil && previewError == nil && !(inFamily && !otherFamilyLink) {
                    Button("今はやめておく") { dismiss() }
                        .disabled(sharing.isWorking)
                }
            }
            .padding(24)
            .navigationTitle("招待")
            .navigationBarTitleDisplayMode(.inline)
            // 11/25: no swipe-down while 「参加する」 is sent (the notebook would not open).
            .interactiveDismissDisabled(sharing.isWorking)
            .alert("招待", isPresented: Binding(get: { sharing.failure != nil }, set: { if !$0 { sharing.failure = nil } })) {
                Button("閉じる", role: .cancel) {}
            } message: { Text(sharing.failure?.message ?? "") }
        }
        // Once, when joining succeeds (the result is set once per 「参加する」).
        .sensoryFeedback(.success, trigger: result) { old, new in old != .joined && new == .joined }
        .task { await loadPreview() }
    }

    /// 1115s: opening the invitation link is the person's own action, and so
    /// is 「もう一度」 after it could not be read for the network (11/24).
    private func loadPreview() async {
        previewError = nil
        previewFailed = false
        await SharingPersonAction.run {
            await sharing.refresh()
            do { preview = try await sharing.service.previewInvitation(link) }
            catch {
                previewFailed = true
                // Already waiting, or already in this family: the used link
                // is not an error to this person (11/19).
                if sharing.state != .pendingApproval && !(inFamily && !otherFamilyLink) {
                    previewError = error as? FamilySharingError ?? .serviceUnavailable
                }
            }
        }
    }
}

struct FamilyNotebookNameView: View {
    let confirmed: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = GroupDisplayName.remembered
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("あなたの名前", text: VisibleTextInput.binding($name))
                } footer: { Text("書いた人の名前として、家族に表示されます。") }
                Button("この名前で手帳を作る") {
                    guard let valid = try? GroupWire.name(name) else { return }
                    GroupDisplayName.remember(valid); confirmed()
                }.disabled((try? GroupWire.name(name)) == nil)
                GroupWindowStandardsAgreement(action: NSLocalizedString("この名前で手帳を作る", comment: ""), isFamilyNotebook: true)
            }
            .navigationTitle("家族で使う名前")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } } }
        }
    }
}

struct FamilyNotebookCatSelectionView: View {
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @ObservedObject private var care = CatCareStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID> = []
    @State private var saving = false
    @State private var failed = false
    /// Fixed while the sheet is open, so a cat being shared does not drop out
    /// of the list under the person's finger (11/5: the list jumped).
    @State private var shown: [CatCareRecord]?
    /// 11/15: a chosen cat with the name of a family cat not on this iPhone:
    /// 「家族の手帳の「むぎ」」 / 「このiPhoneの子と同じですか。」 before anything is added.
    @State private var sameNameQuestion: SameName?
    @State private var linkedCats: [UUID: UUID] = [:]
    /// 「べつの子」, by chosen cat: the family cats it is not (11/19: one of
    /// several of the same name, so the next one is asked about).
    @State private var answeredDifferent: [UUID: Set<UUID>] = [:]
    struct SameName: Identifiable {
        let record: CatCareRecord
        let family: FamilyNotebookCatLink.Unlinked
        var id: UUID { record.catID }
    }
    private var available: [CatCareRecord] {
        let linked = Set(model.familyCats.map(\.toolID))
        return (care.state?.cats ?? []).filter { $0.deletedAt == nil && !linked.contains($0.catID) }
    }
    var body: some View {
        NavigationStack {
            Group {
                if let shown, shown.isEmpty {
                    ContentUnavailableView("追加できる猫はいません", systemImage: "cat",
                        description: Text("「この子」タブの「この子を追加」で猫を増やすと、ここから追加できます。"))
                        .accessibilityIdentifier("family-notebook-no-cats")
                } else {
                    selection(shown ?? available)
                }
            }
            .navigationTitle("手帳に入れる猫")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(saving) }
                // The action says what the title asks for (11/5: 「家族と共有する」
                // under 「追加する猫を選ぶ」 read as a different step; 11/19:
                // 「手帳に入れる猫」 / 「決める」).
                if shown?.isEmpty == false {
                    ToolbarItem(placement: .confirmationAction) {
                        if saving { ProgressView() }
                        else { Button("決める", action: add).disabled(selected.isEmpty || !care.canSave) }
                    }
                }
            }
            .alert("追加できませんでした", isPresented: $failed) { Button("閉じる", role: .cancel) {} }
                message: { Text("少し待ってから、もう一度お試しください。") }
            // 11/19 (UI/UX 整理): the same question as the この子 tab's.
            .alert(sameNameQuestion.map { String(format: NSLocalizedString("家族の手帳の「%@」", comment: ""), $0.family.name) } ?? "",
                   isPresented: Binding(get: { sameNameQuestion != nil }, set: { if !$0 { sameNameQuestion = nil } }),
                   presenting: sameNameQuestion) { question in
                Button("同じ子") { answer(question, same: true) }
                Button("べつの子") { answer(question, same: false) }
                Button("キャンセル", role: .cancel) { saving = false }
            } message: { _ in
                Text(FamilyNotebookWords.sameChildQuestion)
            }
        }
        .onAppear { if shown == nil { shown = available } }
    }

    /// The next chosen cat with a family cat's name, not answered yet.
    private func nextSameName() -> SameName? {
        let unlinked = model.unlinkedFamilyCats.filter { cat in !linkedCats.values.contains(cat.id) }
        for record in (shown ?? available) where selected.contains(record.catID) && linkedCats[record.catID] == nil {
            guard record.profileID != nil,
                  let family = FamilyNotebookCatLink.sameName(record.name?.value ?? "", in: unlinked,
                                                              skipping: answeredDifferent[record.catID] ?? []) else { continue }
            return SameName(record: record, family: family)
        }
        return nil
    }

    private func answer(_ question: SameName, same: Bool) {
        sameNameQuestion = nil
        if same { linkedCats[question.record.catID] = question.family.id }
        else { answeredDifferent[question.record.catID, default: []].insert(question.family.id) }
        add()
    }

    private func selection(_ cats: [CatCareRecord]) -> some View {
        List {
            Section {
                ForEach(cats) { cat in
                    Toggle(isOn: Binding(
                        get: { selected.contains(cat.catID) },
                        set: { if $0 { selected.insert(cat.catID) } else { selected.remove(cat.catID) } })) {
                        HStack(spacing: 12) {
                            FamilyNotebookCatThumbnail(familyCat: nil, profile: cat.profileID)
                            Text(cat.name?.value ?? NSLocalizedString("名前未設定の猫", comment: ""))
                        }
                    }
                }
            } footer: {
                Text("選んだ猫の代表写真と「この子のこと」、病院・預けるときに書いたことを家族と共有します。")
            }
        }
        .disabled(saving)
    }

    private func add() {
        saving = true
        if let question = nextSameName() { sameNameQuestion = question; return }
        Task {
            do {
                // 「同じ子」: linked to the family cat, never a second one.
                // 11/21: only cats still chosen; a cat linked here leaves the
                // choice, so 「決める」 again after a failure goes on with the
                // rest instead of failing on the link already made.
                linkedCats = linkedCats.filter { selected.contains($0.key) }
                for (record, family) in linkedCats {
                    guard let profile = shown?.first(where: { $0.catID == record })?.profileID else { continue }
                    try await model.link(family, toProfile: profile)
                    linkedCats[record] = nil; selected.remove(record)
                }
                let rest = selected.subtracting(linkedCats.keys)
                if !rest.isEmpty { try await model.sharePersonalCats(rest) }
                await FamilyNotebookSharing.shared.refresh(); dismiss()
            } catch { failed = true }
            saving = false
        }
    }
}

/// 11/19: a cat's photo in the notebook's lists, so two cats of one name can
/// be told apart: this iPhone's own photo of a cat of this iPhone, else the
/// family's photo (FamilyRepresentativePhotos, only while it is on), else
/// the plain cat. Shown only; no words.
struct FamilyNotebookCatThumbnail: View {
    let familyCat: UUID?
    let profile: UUID?
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @ObservedObject private var photos = FamilyRepresentativePhotos.shared

    var body: some View {
        Group {
            if let cover = ownCover {
                CatProfileThumbnail(photo: cover)
            } else if let shown = familyPhoto {
                Image(uiImage: shown.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            } else {
                CatProfileThumbnail(photo: nil)
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
        .task(id: familyCat) {
            guard let familyCat, ownCover == nil, photos.isOn else { return }
            await photos.read([familyCat])
        }
    }

    private var ownCover: CatProfilePhotoPresentation? {
        guard let profile else { return nil }
        return model.deviceCats.first { $0.identifier == profile.uuidString }?.coverPhoto
    }

    private var familyPhoto: FamilyRepresentativePhotos.Shown? {
        guard let familyCat, photos.isOn else { return nil }
        return photos.shown[familyCat]
    }
}

/// 11/15: 「家族の手帳の「むぎ」」 / 「このiPhoneの子と同じですか。」, this
/// iPhone's cats with their photos (the same name first) and 「べつの子」.
/// Asked once per family cat; an answer is never asked again.
struct FamilyNotebookLinkQuestionView: View {
    let cat: FamilyNotebookCatLink.Unlinked
    let cats: [CatProfilePresentation]
    let choose: (CatProfilePresentation) -> Void
    let other: () -> Void
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @Environment(\.dismiss) private var dismiss
    /// 11/15: the chosen cat has writing that differs from the family's:
    /// asked once more before the family's is kept.
    @State private var confirming: CatProfilePresentation?

    private func pick(_ profile: CatProfilePresentation) {
        if model.linkReplacesOwnWriting(cat.id, profile: profile.identifier) { confirming = profile } else { choose(profile) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(cats) { profile in
                        Button { pick(profile) } label: {
                            HStack(spacing: 14) {
                                CatProfileThumbnail(photo: profile.coverPhoto)
                                    .frame(width: 52, height: 52)
                                    .accessibilityHidden(true)
                                Text(profile.displayName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(String(format: NSLocalizedString("%@と同じ子", comment: ""), profile.displayName))
                        .accessibilityIdentifier("family-link-same")
                    }
                } header: {
                    Text("このiPhoneの子と同じですか。")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Button("べつの子") { other() }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("family-link-other")
                }
            }
            .navigationTitle(String(format: NSLocalizedString("家族の手帳の「%@」", comment: ""), cat.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            .alert("このiPhoneに書いたことは、家族の手帳の内容に合わせます。",
                   isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                   presenting: confirming) { profile in
                Button("つなぐ") { confirming = nil; choose(profile) }
                    .accessibilityIdentifier("family-link-confirm")
                Button("キャンセル", role: .cancel) { confirming = nil }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("family-link-question")
    }
}

/// Keep the existing authenticated service moving while a shared tool is open.
private struct FamilyNotebookToolSyncModifier: ViewModifier {
    var enabled: Bool
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @State private var counted = false
    func body(content: Content) -> some View {
        // 11/15 (1115q): the tool says it is on screen; the one schedule reads
        // the family every 30 s meanwhile (it was every 5 s, a loop of its own).
        content
            .onAppear { update(enabled && model.hasFamily) }
            .onChange(of: enabled && model.hasFamily) { _, on in update(on) }
            .onDisappear { update(false) }
    }
    private func update(_ on: Bool) {
        guard on != counted else { return }
        counted = on
        if on { FamilyNotebookAutoCheck.shared.appeared(.tool) } else { FamilyNotebookAutoCheck.shared.disappeared(.tool) }
    }
}
/// 11/19 (TestFlight 392): この子 shows a photo the family delivered. The
/// photo comes with the notebook, so the one schedule reads the family once a
/// minute meanwhile (FamilyAutoCheckPolicy), as an open notebook does.
private struct FamilyNotebookPhotoScreenModifier: ViewModifier {
    var enabled: Bool
    @State private var counted = false
    func body(content: Content) -> some View {
        content
            .onAppear { update(enabled) }
            .onChange(of: enabled) { _, on in update(on) }
            .onDisappear { update(false) }
    }
    private func update(_ on: Bool) {
        guard on != counted else { return }
        counted = on
        if on { FamilyNotebookAutoCheck.shared.appeared(.photo) } else { FamilyNotebookAutoCheck.shared.disappeared(.photo) }
    }
}

/// 11/15 (TestFlight 378): the person let in learned it only by opening the
/// notebook, so their device never registered for the key. Coming to the
/// front starts the one schedule (FamilyNotebookAutoCheck): someone in a
/// family, waiting to be let in, or not yet known to be neither, is read
/// once, and again on the schedule's terms (1115q: within this iPhone's
/// call budget). Photos access plays no part.
private struct FamilyNotebookOpeningCheck: ViewModifier {
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @ObservedObject private var purchases = PlusPurchaseStore.productionShared
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
        // 11/15: Plus confirmed later (the purchase re-checks run wherever the
        // person is): a family stopped for want of it is read again at once,
        // so 「共有が止まっています」 goes without opening anything.
        .onChange(of: purchases.entitlementState.permitsPersonalPlus) { _, plus in
            guard plus, model.isReal, model.hasFamily, FamilyNotebookSharing.shared.pause != nil else { return }
            Task { await FamilyNotebookSharing.shared.refreshAfterPlusChange(reportsFailure: false) }
        }
        .onChange(of: phase == .active, initial: true) { _, active in
            FamilyNotebookAutoCheck.shared.setActive(active)
        }
    }
}

extension View {
    /// Poll only while an actual shared tool is visible in the foreground.
    /// The sharing service still enforces participation, pause and entitlement.
    func familyNotebookToolSync(enabled: Bool = true) -> some View {
        modifier(FamilyNotebookToolSyncModifier(enabled: enabled))
    }

    /// 11/19: この子 while it shows a photo the family delivered.
    func familyNotebookPhotoScreen(enabled: Bool) -> some View {
        modifier(FamilyNotebookPhotoScreenModifier(enabled: enabled))
    }

    /// Put once at the app's root (11/15).
    func familyNotebookOpeningCheck() -> some View {
        modifier(FamilyNotebookOpeningCheck())
    }

    /// 11/16: pull down to read the family's notebook once, on a page of a
    /// cat in the notebook. Anywhere else (no family, a cat of this iPhone
    /// only) the page is not pulled at all.
    func familyNotebookPullToRead(enabled: Bool) -> some View {
        modifier(FamilyNotebookPullToRead(enabled: enabled))
    }
}

/// `enabled` already says the cat is one of the family's (activeFamilyCats,
/// empty outside a family); nothing is observed here, so the この子 pages
/// are not drawn again for the notebook's changes (11/14).
private struct FamilyNotebookPullToRead: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled && FamilyNotebookPrototype.shared.isReal {
            content.refreshable { await FamilyNotebookSharing.shared.readPulled() }
        } else {
            content
        }
    }
}

/// How the notebook's items read on screen.
enum FamilyNotebookWords {
    /// After 「運営に知らせる」 on a family entry (11/14). The contact page asks
    /// people not to send photos or others' names, so only this one sentence.
    static let reportEntry = NSLocalizedString("お問い合わせから、気になった書き込みのことを知らせてください。", comment: "")

    /// Under 「家族の手帳から抜ける」 at the bottom of the notebook.
    static func leaveDetail(payer: Bool) -> String {
        payer ? NSLocalizedString("抜けると、だれかがPlusを始めるまで共有が止まります。", comment: "")
            : NSLocalizedString("これから書くことは家族に届かなくなります。", comment: "")
    }

    /// Under the payer's 「家族の手帳を終わりにする」 (11/19 UI/UX 整理).
    static let dissolveDetail = NSLocalizedString("家族みんなの共有が終わります。書いたものは、それぞれのiPhoneに残ります。", comment: "")

    /// 11/19 (UI/UX 整理): one way to say each wait, wherever it shows (the
    /// notebook, the invitation, Settings' row).
    static let awaitingApproval = NSLocalizedString("家族が受け入れるのを待っています", comment: "")
    /// 11/26: what moves it on, under the wait (the notebook and the invitation).
    static let awaitingApprovalNext = NSLocalizedString("招待した人がアプリを開くと、受け入れられます。", comment: "")
    static let receiving = NSLocalizedString("家族の手帳を受け取っています", comment: "")
    /// 11/21: a newly approved person has not opened the app yet; what is
    /// written here stays and goes to the family after.
    static let awaitsNewMember = NSLocalizedString("新しい家族がアプリを開くと、書いたことが家族に届きます。", comment: "")
    /// 11/21: someone waits on an invitation sent from another iPhone.
    static let requestElsewhere = NSLocalizedString("別のiPhoneで送った招待です。そのiPhoneで受け入れてください。", comment: "")

    /// 11/19: the family stopped listing this person (taken out, or ended).
    static let sharingEnded = NSLocalizedString("この手帳の共有は終わりました。", comment: "")

    /// 11/19: a member opened an invitation to their own family.
    static let alreadyInThisFamily = NSLocalizedString("もう家族の手帳に入っています。", comment: "")

    /// 11/19: 「同じ子ですか」, asked the same way everywhere.
    static let sameChildQuestion = NSLocalizedString("このiPhoneの子と同じですか。", comment: "")
    /// 11/19: linking to this iPhone's cat did not go (it used to say nothing).
    static let linkFailedTitle = NSLocalizedString("つなげませんでした", comment: "")
    static let linkFailedMessage = NSLocalizedString("少し待ってから、もう一度お試しください。", comment: "")

    /// 11/15: this iPhone's Plus was found, but the family does not see it yet.
    static let familyAwaitsPlus = NSLocalizedString("家族の手帳には、まだPlusが届いていません。少しおいて、もう一度確かめてください。", comment: "")

    /// What brings sharing back, in one sentence (1029e; 11/19 UI/UX 整理:
    /// the reason is the help page's, the heading says it stopped).
    static func pausedDetail(_ pause: FamilySharingPause) -> String {
        switch pause {
        case .noPayer:
            return NSLocalizedString("だれか1人がPlusを始めると、また共有できます。", comment: "")
        case .payerPlusUnverified(isPayer: true):
            return NSLocalizedString("Plusを続けると、家族みんなの共有が戻ります。", comment: "")
        case .payerPlusUnverified(isPayer: false):
            return NSLocalizedString("書いたものは消えません。Plusが戻ると、また共有できます。", comment: "")
        }
    }

    /// "YYYY-MM-DD" as people write it.
    static func dayText(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return day }
        if NekoDisplayLocale.usesEnglish { return NekoDisplayLocale.englishDay(month: parts[1], day: parts[2], year: parts[0]) }
        return String(format: NSLocalizedString("%@年%@月%@日", comment: ""), "\(parts[0])", "\(parts[1])", "\(parts[2])")
    }

    /// One line for 「この子のこと」. Saved is not delivered: pending says so.
    static func farewellStatus(_ state: FamilyFarewellSharingState) -> String {
        if state.revocationPending { return NSLocalizedString("共有をやめるのを待っています", comment: "") }
        if state.sharingPending { return NSLocalizedString("家族に届けるのを待っています", comment: "") }
        if state.hasConsentForLocalDay { return NSLocalizedString("家族と共有しています", comment: "") }
        if state.consentedDay != nil { return NSLocalizedString("前の日付を共有しています", comment: "") }
        if state.localDay == nil, let shared = state.sharedDay { return dayText(shared) }
        return NSLocalizedString("共有していません", comment: "")
    }

    static func farewellDetail(_ state: FamilyFarewellSharingState) -> String {
        var lines: [String] = []
        if let shared = state.sharedDay, let author = state.sharedAuthor,
           !(state.consentedDay == shared && state.hasConsentForLocalDay) {
            lines.append(String(format: NSLocalizedString("家族の手帳の日付は、%@が共有しました。", comment: ""), "\(author.displayName)"))
        }
        if state.revocationPending {
            lines.append(NSLocalizedString("インターネットにつながったら、共有をやめます。", comment: ""))
        } else if state.sharingPending {
            lines.append(NSLocalizedString("インターネットにつながったら、この日付を家族に届けます。", comment: ""))
        } else if state.hasConsentForLocalDay {
            lines.append(NSLocalizedString("この日付を家族と共有しています。", comment: ""))
        } else if state.consentedDay != nil {
            lines.append(NSLocalizedString("前に共有した日付と、このiPhoneの日付が違います。", comment: ""))
        } else if state.localDay != nil {
            lines.append(NSLocalizedString("この日付は、まだ家族と共有していません。", comment: ""))
        }
        return lines.joined(separator: NekoDisplayLocale.usesEnglish ? " " : "")
    }

    static func byline(_ operation: FamilyNotebookOperation, name: String) -> String {
        let date = (operation.importedSourceEditedAt ?? operation.editedAt)
            .formatted(.dateTime.month(.defaultDigits).day())
        return String(format: NSLocalizedString("%@・%@", comment: ""), name, date)
    }

    static func label(_ field: FamilyNotebookField) -> String {
        switch field {
        case .name: NSLocalizedString("名前", comment: "")
        case .sex: NSLocalizedString("性別", comment: "")
        case .neutered: NSLocalizedString("去勢・避妊", comment: "")
        case .indoorOnly: NSLocalizedString("飼い方", comment: "")  // 11/20: was 「室内飼い」, as in CatCareView
        case .birthday: NSLocalizedString("誕生日", comment: "")
        case .adoptionDay: NSLocalizedString("迎えた日", comment: "")
        case .coat: NSLocalizedString("毛色・柄", comment: "")
        case .marks: NSLocalizedString("見分ける特徴", comment: "")
        case .microchip: NSLocalizedString("マイクロチップ", comment: "")
        case .conditions: NSLocalizedString("持病", comment: "")
        case .allergyStatus: NSLocalizedString("アレルギー", comment: "")
        case .allergyText: NSLocalizedString("アレルギーの内容", comment: "")
        case .specialDiet: NSLocalizedString("療法食など", comment: "")
        case .water: NSLocalizedString("水", comment: "")
        case .litter: NSLocalizedString("トイレ", comment: "")
        case .temperament: NSLocalizedString("接し方・苦手なこと", comment: "")
        case .vetName: NSLocalizedString("病院の名前", comment: "")
        case .vetPhone: NSLocalizedString("病院の電話", comment: "")
        case .vetNote: NSLocalizedString("病院のメモ", comment: "")
        // The tools' fields, so 最近の書き込み never shows an internal name
        // such as 「grams」 or 「usualFood」 (11/6).
        case .farewellDay: NSLocalizedString("旅立った日", comment: "")
        case .position: NSLocalizedString("並び順", comment: "")
        case .sharingEnded: NSLocalizedString("共有", comment: "")
        case .measuredOn: NSLocalizedString("体重を量った日", comment: "")
        case .grams: NSLocalizedString("体重", comment: "")
        case .medicationName: NSLocalizedString("薬の名前", comment: "")
        case .dose: NSLocalizedString("薬の量", comment: "")
        case .schedule: NSLocalizedString("飲ませる時間", comment: "")
        case .startedOn: NSLocalizedString("始めた日", comment: "")
        case .endedOn: NSLocalizedString("終えた日", comment: "")
        case .note, .text: NSLocalizedString("メモ", comment: "")
        case .kind: NSLocalizedString("種類", comment: "")
        case .givenOn: NSLocalizedString("受けた日", comment: "")
        case .nextDueOn: NSLocalizedString("次の予定", comment: "")
        case .time: NSLocalizedString("時間", comment: "")
        case .food, .meals: NSLocalizedString("ごはん", comment: "")
        case .amount: NSLocalizedString("量", comment: "")
        case .order: NSLocalizedString("順番", comment: "")
        case .catName: NSLocalizedString("猫の名前", comment: "")
        case .observations: NSLocalizedString("診察のときの様子", comment: "")
        case .questions: NSLocalizedString("聞きたいこと", comment: "")
        case .completedAt: NSLocalizedString("終えた日", comment: "")
        case .capturedAt: NSLocalizedString("撮った日", comment: "")
        case .writtenAt: NSLocalizedString("書いた日", comment: "")
        case .recipient: NSLocalizedString("預け先", comment: "")
        case .period: NSLocalizedString("預ける期間", comment: "")
        case .request: NSLocalizedString("お願い", comment: "")
        case .usualFood: NSLocalizedString("いつものごはん", comment: "")
        case .toilet: NSLocalizedString("トイレ", comment: "")
        case .handling: NSLocalizedString("接し方", comment: "")
        case .important: NSLocalizedString("大事なこと", comment: "")
        case .callWhen: NSLocalizedString("連絡してほしいとき", comment: "")
        case .healthStatus: NSLocalizedString("体調", comment: "")
        case .healthDetails: NSLocalizedString("体調のくわしいこと", comment: "")
        default: NSLocalizedString("記録", comment: "")
        }
    }

    /// The picked (not typed) items: what is stored, and what is shown.
    static func choices(_ field: FamilyNotebookField) -> [(String, String)]? {
        switch field {
        case .sex: [(CatCareSex.unknown.rawValue, NSLocalizedString("未記入", comment: "")), (CatCareSex.male.rawValue, NSLocalizedString("オス", comment: "")), (CatCareSex.female.rawValue, NSLocalizedString("メス", comment: ""))]
        case .neutered: [(CatCareTriState.unknown.rawValue, NSLocalizedString("未記入", comment: "")), (CatCareTriState.yes.rawValue, NSLocalizedString("済み", comment: "")), (CatCareTriState.no.rawValue, NSLocalizedString("まだ", comment: ""))]
        case .indoorOnly: [(CatCareTriState.unknown.rawValue, NSLocalizedString("未記入", comment: "")), (CatCareTriState.yes.rawValue, NSLocalizedString("室内だけ", comment: "")), (CatCareTriState.no.rawValue, NSLocalizedString("外にも出る", comment: ""))]
        case .allergyStatus: [(CatCareAllergy.Status.unknown.rawValue, NSLocalizedString("未確認", comment: "")), (CatCareAllergy.Status.none.rawValue, NSLocalizedString("なし", comment: "")),
                              (CatCareAllergy.Status.recorded.rawValue, NSLocalizedString("あり", comment: ""))]
        default: nil
        }
    }

    /// What a value reads as, or nil when nothing is written.
    static func text(_ value: FamilyNotebookValue?, _ field: FamilyNotebookField) -> String? {
        if field == .adoptionDay, let value, let date = try? FamilyNotebookAdoptionDate.decode(value) {
            return date.day + (date.isApproximate ? NSLocalizedString("ごろ", comment: "") : "")
        }
        switch value {
        case let .text(text)?:
            if let choices = choices(field) {
                guard let shown = choices.first(where: { $0.0 == text }), shown.0 != choices[0].0 else { return nil }
                return shown.1
            }
            return text.isEmpty ? nil : text
        case let .day(day)?:
            return dayText(day)
        case let .date(date)?:
            return date.formatted(.dateTime.year().month(.defaultDigits).day())
        case let .integer(number)?:
            return field == .order ? nil : "\(number)"
        default:
            return nil
        }
    }
}

// MARK: - In 「この子のこと」

/// Under an item of 「この子のこと」: who in the family wrote it. Nothing when
/// you wrote it or there is no family; the item itself stays where it is.
struct FamilyNotebookNote: ViewModifier {
    let toolCatID: UUID?
    let field: FamilyNotebookField

    /// This iPhone's writing still in the outbox a minute after it was
    /// written (a normal send takes one pass, 30 s at most on these pages).
    static func waitsToBeSent(_ state: FamilyNotebookFieldState, now: Date) -> Bool {
        state.status == .pendingShared && now.timeIntervalSince(state.operation.editedAt) > 60
    }
    @ObservedObject private var model = FamilyNotebookPrototype.shared

    @ViewBuilder
    func body(content: Content) -> some View {
        if !model.hasFamily {
            // No family (always so outside test builds): the item exactly as before.
            content
        } else {
            VStack(alignment: .leading, spacing: 4) {
                content
                if let state = model.state(toolCatID: toolCatID, field) {
                    if !model.isMe(state.operation.author) {
                        Label(FamilyNotebookWords.byline(state.operation, name: model.shownName(state.operation.author)), systemImage: "person.2")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if FamilyNotebookNote.waitsToBeSent(state, now: Date()) {
                        // 11/16: written here, not sent to the family for over
                        // a minute. A mark, no words (support asks about it).
                        Image(systemName: "icloud.slash")
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("未送信")
                            .accessibilityIdentifier("family-notebook-note-unsent")
                    }
                }
            }
        }
    }
}

extension View {
    func familyNotebookNote(_ toolCatID: UUID?, _ field: FamilyNotebookField) -> some View {
        modifier(FamilyNotebookNote(toolCatID: toolCatID, field: field))
    }
}

/// The family's entries this iPhone chose not to show, each with 「表示する」.
/// The same form as まど's 「表示しない・ブロックした人」; kept on this iPhone only.
struct FamilyHiddenOperationsView: View {
    @ObservedObject private var model = FamilyNotebookPrototype.shared
    @AppStorage(FamilyHiddenOperationsMemory.defaultsKey) private var hiddenOperationIDs = ""

    private var hidden: [FamilyNotebookOperation] {
        let ids = FamilyHiddenOperationsMemory.ids(hiddenOperationIDs)
        return model.recentFromFamily.filter { ids.contains(String(describing: $0.id)) }
    }

    var body: some View {
        List {
            ForEach(hidden) { operation in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.place(of: operation))
                        Text(String(format: NSLocalizedString("%@・%@", comment: ""), model.shownName(operation.author), operation.editedAt.formatted(.dateTime.month(.defaultDigits).day())))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("表示する") { show(operation) }
                        .buttonStyle(.bordered)
                }
                .frame(minHeight: 44)
            }
        }
        .overlay {
            if hidden.isEmpty {
                ContentUnavailableView("表示しない書き込みはありません", systemImage: "eye.slash")
            }
        }
        .navigationTitle("表示しない書き込み")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func show(_ operation: FamilyNotebookOperation) {
        var ids = FamilyHiddenOperationsMemory.ids(hiddenOperationIDs)
        ids.remove(String(describing: operation.id))
        hiddenOperationIDs = FamilyHiddenOperationsMemory.text(ids)
        FamilyHiddenOperations.keep(hiddenOperationIDs)
    }
}

/// 11/20: 「表示しない」 of family entries in UserDefaults (the screens'
/// @AppStorage) and in this iPhone's device-only Keychain
/// (FamilyHiddenOperationsMemory), so deleting the app does not show them again.
@MainActor
enum FamilyHiddenOperations {
    private static var keychainChecked = false
    private static var memory: GroupRememberedName {
        let key = FamilyHiddenOperationsMemory.defaultsKey
        return FamilyHiddenOperationsMemory.memory(defaults: { UserDefaults.standard.string(forKey: key) },
            setDefaults: { UserDefaults.standard.set($0, forKey: key) },
            keychain: { try? GroupKeychainStore(namespace: GroupWindowClientProvider.namespace + FamilyHiddenOperationsMemory.namespaceSuffix) })
    }
    /// When the notebook opens; one Keychain read per process.
    static func restore() { _ = memory.read(checked: &keychainChecked) }
    /// After 「表示しない」 or 「表示する」 (the person's tap only).
    static func keep(_ ids: String) {
        memory.write(ids)
        keychainChecked = true
    }
}

/// 11/18: the reporter's own answers to family photo reports. The row shows
/// only on an iPhone that sent one; nothing about the family is read here.
@MainActor
enum FamilyReportReplies {
    nonisolated static let sentKey = "family.photoReport.sent.v1"

    /// After a family photo report was received.
    static func markSent() { UserDefaults.standard.set(true, forKey: sentKey) }

    /// Review captures only: the row and three sample answers.
    static var showsFixture: Bool {
#if DEBUG
        CommandLine.arguments.contains("--app-store-screenshot-fixture")
            && CommandLine.arguments.contains(fixtureArgument)
#else
        false
#endif
    }

#if DEBUG
    nonisolated static let fixtureArgument = "--family-report-replies-fixture"

    /// Sample receipts, one of each answer. Synthetic numbers only.
    static var fixtureReplies: [FamilyPhotoReportReply] {
        let now = Int64(Date().timeIntervalSince1970)
        return [
            FamilyPhotoReportReply(receiptNumber: "FP-0000-0003", receivedAt: now - 3_600, status: .received),
            FamilyPhotoReportReply(receiptNumber: "FP-0000-0002", receivedAt: now - 3 * 86_400, status: .reviewed),
            FamilyPhotoReportReply(receiptNumber: "FP-0000-0001", receivedAt: now - 9 * 86_400, status: .photoStopped),
        ]
    }

    /// A family on this iPhone alone (the test builds' notebook), so the
    /// row is reached from 設定 → 家族の手帳 as a person reaches it.
    static func seedFixtureIfRequested() async {
        guard showsFixture, !FamilyNotebookPrototype.shared.isReal else { return }
        await FamilyNotebookPrototype.shared.create()
        if CommandLine.arguments.contains("--localized-family-entry") { FamilyNotebookPrototype.shared.tryFamilyWrite() }
        await FamilyNotebookSharing.shared.refresh()
    }
#endif

    /// 11/20: "no replies" was read in this process (FamilyReportRepliesDiscovery).
    private static var checkedNone = false

    /// 11/20: one silent read when the notebook opens without the flag (機種変更,
    /// or the app deleted and installed again); a reply sets it, none is
    /// remembered until the app ends (FamilyReportRepliesDiscovery).
    @MainActor static func discoverReplies(notebookLoaded: Bool) async {
        let outcome = await FamilyReportRepliesDiscovery.discover(flagSet: UserDefaults.standard.bool(forKey: sentKey),
            checkedNone: checkedNone, notebookLoaded: notebookLoaded,
            gateOpen: FamilyNotebookServiceFactory.representativePhotoBackend() != nil) {
            let replies = try await FamilyNotebookServiceFactory.reportReplies()
            return !replies.isEmpty
        }
        switch outcome {
        case .found: markSent()
        case .noReplies: checkedNone = true
        case .skipped, .failed: break
        }
    }

    static func load() async throws -> [FamilyPhotoReportReply] {
#if DEBUG
        if showsFixture { return fixtureReplies }
#endif
        return try await FamilyNotebookServiceFactory.reportReplies()
    }
}

/// The same 「通報への返答」 row under the notebook's intro, for someone
/// who reported and is no longer in a family.
private struct FamilyReportRepliesRow: View {
    var body: some View {
        NavigationLink { FamilyReportRepliesView() } label: {
            HStack {
                Label("通報への返答", systemImage: "exclamationmark.bubble")
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .accessibilityIdentifier("family-notebook-report-replies")
    }
}

/// 11/22 (1122n): the one sentence for a read that did not reach the family.
/// A full-screen state shows it as a title and the next step. 11/26: not
/// 「接続できません」: it showed on Wi‑Fi too, for any failed read (a busy
/// relay, a limit), and the person saw a working connection.
enum FamilyNotebookOfflineText {
    static let title = NSLocalizedString("家族の手帳を読み込めませんでした。", comment: "")
    static let next = NSLocalizedString("少し待ってから、もう一度お試しください。", comment: "")
    static let sentence = title + next
}

/// The day of a 「最近の書き込み」 row: 「10/19」, with the year
/// (「2025/10/19」) only when it is not this year (11/22).
enum FamilyNotebookRecentDate {
    static func text(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.nekoGregorian
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = day.year, let month = day.month, let dayOfMonth = day.day else { return "" }
        return year == calendar.component(.year, from: now) ? "\(month)/\(dayOfMonth)" : "\(year)/\(month)/\(dayOfMonth)"
    }
}

/// 「通報への返答」: one line per report, newest first.
struct FamilyReportRepliesView: View {
    private enum Phase: Equatable {
        case loading, loaded([FamilyPhotoReportReply]), failed
    }
    @State private var phase: Phase = .loading

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView()
            case .failed:
                ContentUnavailableView {
                    Label(FamilyNotebookOfflineText.title, systemImage: "exclamationmark.arrow.circlepath")
                } description: {
                    Text(FamilyNotebookOfflineText.next)
                } actions: {
                    Button("もう一度") { Task { await load() } }
                        .accessibilityIdentifier("family-report-replies-retry")
                }
            case let .loaded(replies) where replies.isEmpty:
                ContentUnavailableView("返答はまだありません", systemImage: "exclamationmark.bubble")
            case let .loaded(replies):
                List(replies) { reply in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(String(format: NSLocalizedString("通報番号 %@", comment: ""), "\(reply.receiptNumber)"))
                                .font(.subheadline.monospaced().weight(.semibold))
                                .textSelection(.enabled)
                            Spacer()
                            Text(reply.receivedDate.formatted(.dateTime.month().day()))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Text(reply.status.message).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
                .refreshable { await load(showsProgress: false) }
            }
        }
        .accessibilityIdentifier("family-report-replies")
        .navigationTitle("通報への返答")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    /// Opened or 「もう一度」 by the person: the person's call budget.
    private func load(showsProgress: Bool = true) async {
        if showsProgress { phase = .loading }
        do {
            let replies = try await SharingPersonAction.run { try await FamilyReportReplies.load() }
            phase = .loaded(replies.sorted { $0.receivedAt > $1.receivedAt })
        } catch is CancellationError {
            // 11/26: a pull or a screen that went away: keep what is shown.
        } catch {
            phase = .failed
        }
    }
}

private struct NotebookDailyLimits: View {
    @AppStorage private var pending: String?
    @AppStorage private var entries: Double
    @AppStorage private var photos: Double

    init(person: String, family: UUID) {
        // Read only. A preference from an earlier build is neither consent
        // to transmit it later nor proof that the relay accepted it.
        _pending = AppStorage("notebook.nextZone." + person)
        _entries = AppStorage(wrappedValue: 0, FamilyNotebookDailyLimits.entryKey(person))
        _photos = AppStorage(wrappedValue: 0, FamilyNotebookDailyLimits.photoKey(family))
    }

    var body: some View {
        Section {
            let now = Date().timeIntervalSince1970
            if entries > now {
                LabeledContent("次に書き込める日時", value: Date(timeIntervalSince1970: entries).formatted(date: .abbreviated, time: .shortened))
            }
            if photos > now {
                LabeledContent("次に代表写真を登録できる日時", value: Date(timeIntervalSince1970: photos).formatted(date: .abbreviated, time: .shortened))
            }
            if entries <= now && photos <= now {
                Text("家族の手帳の書き込みと代表写真の上限は、毎日、日本時間の午前0時にリセットされます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("family-notebook-daily-limits")
            }
            if pending != nil {
                Text("以前選んだ時間帯はこのiPhoneに残っています。自動では適用されません。")
                    .font(.footnote)
                    .accessibilityIdentifier("family-notebook-zone-on-hold")
            }
        }
    }
}
