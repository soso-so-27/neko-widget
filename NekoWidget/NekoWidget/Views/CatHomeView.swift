import Combine
import SwiftUI

// MARK: - The 「この子」 tab (11/12, 案D 「写真が主役」)
//
// One page per cat: the cat's key photo across the top with its name (the
// cat menu), a row of round buttons for the five tools, then one card ending
// in 「この子のこと」. With two
// or more cats the pages sit side by side; the chosen cat is remembered and
// is the cat the tools open for. Built apart from MainTabView so its body
// stays small for the type checker.

/// The tool pages, built by MainTabView (they need its photos and stores).
/// The String is the page's cat (`CatHomeCat.id`); the tool opens for it
/// and leaves out its own cat menu.
struct CatHomeTools {
    let vet: (String) -> AnyView
    let care: (String) -> AnyView
    let lost: (String) -> AnyView
    let evacuation: () -> AnyView
    /// The profile's identifier, or nil (no cat, or a cat without a profile).
    let showcase: (String?) -> Void
}

/// 11/14: DEBUG-only launch arguments that bring back one earlier way of
/// drawing the pager, so the speed sweep (ScreenSpeedSweepUITests,
/// testScroll2x) compares one cause at a time on the same runner. Always
/// off in Release.
enum CatHomeSpeedSwitch {
#if DEBUG
    /// Material circles behind the two round buttons.
    static let oldMaterials = CommandLine.arguments.contains("--cat-home-speed-old-materials")
    /// Every page drawn again whenever the pager's state changes.
    static let rebuildsPages = CommandLine.arguments.contains("--cat-home-speed-rebuild-pages")
#else
    static let oldMaterials = false
    static let rebuildsPages = false
#endif
}

/// What a page does, one object for the tab's life. Each drawing of
/// CatHomeView puts its latest closures in, so a page that is not drawn
/// again (CatHomePage is Equatable, 11/14) still calls the current ones.
@MainActor
final class CatHomePageActions {
    var showcase: (String?) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var choose: (String) -> Void = { _ in }
    var add: () -> Void = {}
    /// 11/15: 「写真を選ぶ」 on a family cat's page (its page ID).
    var choosePhoto: (String) -> Void = { _ in }
    /// VoiceOver's 「次の子」「前の子」: from a page (its index) by -1 or 1.
    var turn: (_ from: Int, _ by: Int) -> Void = { _, _ in }
    /// 11/22: a tapped page dot: that page (the cats' count is the add page).
    var go: (_ page: Int) -> Void = { _ in }
    var saveLifeDates: (String, CatProfileLifeDatesPresentation) async -> Bool = { _, _ in false }
}

/// A cat in the cat menu after the name.
struct CatHomeMenuCat: Identifiable, Equatable {
    let id: String
    let name: String
}

/// 「この子のこと」 of the page's cat, opened by value so a page holds no
/// view of it (11/14: the pages are compared, not rebuilt, while moving).
struct CatHomeAboutRoute: Hashable {
    let catID: String
}

/// A cat with a page: a profile, or a cat of 「この子のこと」 without one
/// here (a family cat, or one known only from the tools).
struct CatHomeCat: Identifiable, Equatable {
    enum Kind: Equatable {
        case profile(CatProfilePresentation)
        case toolCat(UUID)
    }

    /// The profile's identifier, or the household cat ID (`toolCatID`).
    let id: String
    let name: String
    let kind: Kind

    var profile: CatProfilePresentation? {
        if case let .profile(profile) = kind { return profile }
        return nil
    }

    /// The key 旅立った日 is kept under (as in CatCareSubject).
    var farewellKey: String {
        switch kind {
        case let .profile(profile): profile.identifier
        case let .toolCat(id): "tool-" + id.uuidString
        }
    }
}

/// What the tools have for each cat, read after the page is drawn: the
/// stores below read their files on first use, and the vet memos are read
/// off the main thread. Nothing is shown until it is known. Read again when
/// the tab appears and when a vet memo is saved.
@MainActor
final class CatHomeToolStates: ObservableObject {
    struct ToolCat: Equatable {
        let id: UUID
        let name: String
    }

    /// Cats written only in 預けるとき・避難に備える (the cats 病院で見せる offers too).
    @Published private(set) var toolCats: [ToolCat] = []
    /// Each cat's vet memos (upper-cased cat IDs), only what 「これからのこと」
    /// and the 病院 button need.
    @Published private(set) var memosByCat: [String: [CatHomeCareCore.VetMemo]] = [:]
    /// 迷子のとき drafts being searched with (`LostCatDraft.isSearching`).
    @Published private(set) var searchingKeys: Set<String> = []
    private var refreshing = false
    private var observer: AnyCancellable?

    init() {
        observer = NotificationCenter.default.publisher(for: .appRecordsCommitted)
            .compactMap { ($0.object as? URL)?.path }
            .filter { $0.contains("/VeterinaryVisits") }
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.refresh() } }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await Task.yield()
        let cats = SavedToolCatChoices.cats(care: .shared, evacuation: .shared)
            .map { ToolCat(id: $0.id, name: $0.name) }
        if cats != toolCats { toolCats = cats }
        // 11/13: searching, not a draft with a place typed in to try the flyer.
        let searching = Set(LostCatDraftStore.shared.drafts.filter { $0.value.isSearching }.map(\.key))
        if searching != searchingKeys { searchingKeys = searching }
        guard let visits = try? await VeterinaryVisitStore.shared.visits() else { return }
        let memos = Dictionary(grouping: visits) { $0.catID.uuidString.uppercased() }
            .mapValues { $0.map { CatHomeCareCore.VetMemo($0) } }
        if memos != memosByCat { memosByCat = memos }
    }

    /// The vet memos of the page's cat, under its own ID and its 「この子のこと」 ID.
    func vetMemos(for cat: CatHomeCat, record: CatCareRecord?) -> [CatHomeCareCore.VetMemo] {
        let keys = Set([cat.id.uppercased(), record?.catID.uuidString.uppercased()].compactMap { $0 })
        return keys.flatMap { memosByCat[$0] ?? [] }
    }

    func searching(_ cat: CatHomeCat) -> Bool {
        searchingKeys.contains(cat.id) || searchingKeys.contains("guest-tool-" + cat.id)
    }
}

/// What the page says about a cat, worked out once per drawing.
struct CatHomeFacts {
    /// 「メス・3歳2か月　／　うちに来て 1,204日」, or the 旅立った日 line. On
    /// the birthday 「きょうで5歳」 and on the day the cat came home
    /// 「うちに来て 4年」 take its place (11/14).
    var line: String?
    /// What VoiceOver reads for the photo: 「むぎ、オス、4歳2か月、うちに来て1204日」.
    var spoken: String
    var departed: Bool
    /// The birthday 「これからのこと」 counts to (the same day the age is from).
    var birthday: CatCareDay?
    /// 11/22: on the day itself only, the SF Symbol before the line:
    /// 「birthday.cake」 on the birthday, 「house」 on the day the cat came
    /// home. Nil on every other day and for a cat that has passed away.
    var daySymbol: String? = nil

    static func make(cat: CatHomeCat, record: CatCareRecord?, farewell: CatCareDay?, now: Date = Date(),
                     calendar: Calendar = .nekoGregorian) -> CatHomeFacts {
        let profile = cat.profile
        if let farewell {
            let day = CatFarewell.text(farewell)
            return CatHomeFacts(line: NSLocalizedString("旅立った日　", comment: "") + day, spoken: String(format: NSLocalizedString("%@、旅立った日、%@", comment: ""), "\(cat.name)", "\(day)"), departed: true,
                                birthday: nil)
        }
        let birthday: Date? = profile?.lifeDates.birthday?.date
            ?? (profile?.lifeReference?.kind == .birthday ? profile?.lifeReference?.date : nil)
            ?? record?.birthday?.value?.date(calendar: calendar)
        let adoption: Date?
        if let shared = record?.adoptionDay {
            adoption = shared.value?.day.date(calendar: calendar)
        } else {
            adoption = profile?.lifeDates.adoptionDay?.date
                ?? (profile?.lifeReference?.kind == .adoptionDay ? profile?.lifeReference?.date : nil)
        }
        let sex: String? = switch record?.sex?.value ?? .unknown {
        case .male: NSLocalizedString("オス", comment: "")
        case .female: NSLocalizedString("メス", comment: "")
        case .unknown: nil
        }
        let age: String? = birthday.flatMap { Self.age(from: $0, to: now, calendar: calendar) }
        let days: Int? = adoption.flatMap { Self.daysTogether(since: $0, now: now, calendar: calendar) }
        let about = [sex, age].compactMap { $0 }.joined(separator: NSLocalizedString("・", comment: ""))
        // 11/22: the day the cat came home is not 「0日」.
        let parts = [about.isEmpty ? nil : about,
                     days.map { $0 == 0 ? NSLocalizedString("きょう、うちに来ました", comment: "") : String(format: NSLocalizedString("うちに来て %@日", comment: ""), "\($0.formatted())") }].compactMap { $0 }
        let spoken = [cat.name, sex, age,
                      days.map { $0 == 0 ? NSLocalizedString("きょう、うちに来ました", comment: "") : String(format: NSLocalizedString("うちに来て%@日", comment: ""), "\($0)") }].compactMap { $0 }.joined(separator: "、")
        // 「だいたいの日付」: the day is kept, the age it gives is not said.
        let birthdayApproximate = profile?.lifeDates.birthday?.isApproximate
            ?? (profile?.lifeReference?.kind == .birthday ? profile?.lifeReference?.isApproximate : nil)
            ?? false
        let birthdayDay = birthday.flatMap { CatCareDay(date: $0, calendar: calendar) }
        let adoptionDay = adoption.flatMap { CatCareDay(date: $0, calendar: calendar) }
        let today = CatCareDay(date: now, calendar: calendar)
        let dayLine: String? = today.flatMap { today in
            CatHomeCareCore.heroDayLine(birthday: birthdayDay, birthdayYearKnown: !birthdayApproximate,
                                        adoption: adoptionDay, today: today)
        }
        if let dayLine {
            // The same day as the line (CatHomeCareCore.heroDay), so the mark
            // and the words never disagree.
            let symbol: String? = switch today.flatMap({ today in
                CatHomeCareCore.heroDay(birthday: birthdayDay, birthdayYearKnown: !birthdayApproximate,
                                        adoption: adoptionDay, today: today)
            }) {
            case .birthday?: "birthday.cake"
            case .adoption?: "house"
            case nil: nil
            }
            return CatHomeFacts(line: dayLine, spoken: "\(cat.name)、\(dayLine)", departed: false, birthday: birthdayDay,
                                daySymbol: symbol)
        }
        return CatHomeFacts(line: parts.isEmpty ? nil : parts.joined(separator: "　／　"), spoken: spoken,
                            departed: false, birthday: birthdayDay)
    }

    /// 「3歳2か月」, 「3歳」, or 「5か月」 under one year. Nil for a birthday ahead.
    static func age(from birthday: Date, to now: Date, calendar: Calendar) -> String? {
        guard birthday <= now else { return nil }
        let parts = calendar.dateComponents([.year, .month], from: birthday, to: now)
        let years = parts.year ?? 0, months = parts.month ?? 0
        if years == 0 { return NekoDisplayLocale.monthCount(months) }
        return months == 0 ? String(format: NSLocalizedString("%@歳", comment: ""), "\(years)") : String(format: NSLocalizedString("%@歳%@か月", comment: ""), "\(years)", "\(months)")
    }

    /// Days since the cat came home, from the day itself; nil for a day ahead.
    static func daysTogether(since adoption: Date, now: Date, calendar: Calendar) -> Int? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: adoption),
                                           to: calendar.startOfDay(for: now)).day
        return days.flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// The five tools, in the order of the page.
enum CatHomeTool: CaseIterable {
    case vet, care, lost, evacuation, showcase

    var shortTitle: String {
        switch self {
        case .vet: NSLocalizedString("病院", comment: "")
        case .care: NSLocalizedString("預ける", comment: "")
        case .lost: NSLocalizedString("迷子", comment: "")
        case .evacuation: NSLocalizedString("避難", comment: "")
        case .showcase: NekoDisplayLocale.usesEnglish
                ? NSLocalizedString("写真ギャラリー", comment: "") : NSLocalizedString("見せる", comment: "")
        }
    }

    var title: String {
        switch self {
        case .vet: NSLocalizedString("病院で見せる", comment: "")
        case .care: NSLocalizedString("預けるとき", comment: "")
        case .lost: NSLocalizedString("迷子のとき", comment: "")
        case .evacuation: NSLocalizedString("避難に備える", comment: "")
        case .showcase: NSLocalizedString("写真を見せる", comment: "")
        }
    }

    /// The tiles' symbols, as line icons.
    var systemImage: String {
        switch self {
        case .vet: "cross.case"
        case .care: "hand.raised"
        case .lost: "magnifyingglass"
        case .evacuation: "backpack"
        case .showcase: "square.grid.3x3"
        }
    }

    var identifier: String {
        switch self {
        case .vet: "tools-vet-open"
        case .care: "tools-care-open"
        case .lost: "tools-lost-cat-open"
        case .evacuation: "tools-evacuation-open"
        case .showcase: "tools-showcase-open"
        }
    }

    /// 避難に備える and 写真を見せる are for the whole home; they stay with no cat.
    static let household: [CatHomeTool] = [.evacuation, .showcase]
}

struct CatHomeView: View {
    let presentation: CatProfilesPresentation
    let actions: CatProfilesViewActions
    let tools: CatHomeTools
    let openSettings: () -> Void

    @ObservedObject private var careStore = CatCareStore.shared
    /// Shared cats with no profile on this iPhone (an invited family) have a
    /// page too, so 「この子のこと」 has one place for everyone (11/7).
    @ObservedObject private var familyNotebook = FamilyNotebookPrototype.shared
    /// 11/17: the photo a family delivered for such a cat (off: none).
    @ObservedObject private var familyPhotos = FamilyRepresentativePhotos.shared
    @StateObject private var states = CatHomeToolStates()
    @AppStorage(CatFarewell.key) private var farewellJSON = ""
    /// The cat whose page is shown, and the cat the tools open for.
    @AppStorage("catHome.selectedCat.v1") private var storedCatID = ""
    /// The page the pager rests on; kept in storedCatID once it settles.
    @State private var pageID: String?
    @State private var addsCat = false
    @State private var addedCat: String?
    /// 11/26 (95m/95n): a cat just added whose profile is not in the list
    /// yet. Its page opens once the list has it, never as an empty page.
    @State private var pendingAddedCat: String?
    /// The page the pager last came to rest on (the tick is for this).
    @State private var settledPageID: String?
    @State private var pageActions = CatHomePageActions()
    /// 11/15: 「このiPhoneの子と同じですか。」 for one family cat.
    @State private var linkQuestion: CatHomeLinkQuestion?
    /// 11/15: 「この子を追加」 with family cats not yet on this iPhone.
    @State private var choosesFamilyCat = false
    /// 11/15: the family cat a new cat of this iPhone is registered as.
    @State private var registeringFamilyCat: FamilyNotebookCatLink.Unlinked?
    /// The question shown and not answered yet (closed: not asked again
    /// until the next launch), and a cat to register once it is gone.
    @State private var unansweredLinkCat: UUID?
    @State private var registerAfterQuestion: FamilyNotebookCatLink.Unlinked?
    /// 11/19: 「つなげませんでした」.
    @State private var linkFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Up to this many cats, every page is built up front (CatHomeView.pager).
    static let eagerPages = 12
    /// The page after the last cat, where a cat is added (11/14: the one
    /// place). Never kept as the remembered page.
    static let addPageID = "cat-home-add-page"
    /// The round cat menu after the name shows from this many cats; with
    /// fewer, the cats are switched by swiping (11/14).
    static let menuMinimumCats = 5

    var body: some View {
        let _ = LaunchWork.count("catHomeBody")
        let cats = self.cats
        let current = currentCat(in: cats)
        let _ = updatePageActions()
        GeometryReader { proxy in
            let metrics = CatHomeMetrics(proxy)
            Group {
                if let current {
                    pager(cats, current: current, metrics: metrics)
                } else {
                    CatHomeNoCatPage(metrics: metrics, tools: tools, openSettings: openSettings) {
                        startAdding()
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        // 11/13: 設定 is part of each page's content (on top of the photo,
        // scrolling away with it), not pinned over the page; 11/14: the cat
        // menu is the name on the photo.
        // No title on this page: the photo runs under the status bar.
        .toolbar(.hidden, for: .navigationBar)
        // 11/16: the page of a cat in the family notebook is read like a
        // shared tool's screen (the one schedule, every 30 s while shown).
        .familyNotebookToolSync(enabled: current.map { isFamilyCat(record(for: $0)) } ?? false)
        .addingCatProfile(isStarted: $addsCat, presentation: presentation, actions: actions,
                          initialName: registeringFamilyCat?.name) { identifier in
            if let family = registeringFamilyCat {
                registeringFamilyCat = nil
                link(family, to: identifier)
            }
            storedCatID = identifier
            pageID = identifier
            if presentation.profiles.contains(where: { $0.identifier == identifier }) {
                addedCat = identifier
            } else {
                pendingAddedCat = identifier
            }
        }
        .onChange(of: presentation.profiles.map(\.identifier)) { _, identifiers in
            guard let pending = pendingAddedCat, identifiers.contains(pending) else { return }
            pendingAddedCat = nil
            addedCat = pending
        }
        // Once per cat added: set only here, and nil again when its page closes.
        .sensoryFeedback(.success, trigger: addedCat) { old, new in old == nil && new != nil }
        .sheet(item: $linkQuestion, onDismiss: {
            if let closed = unansweredLinkCat { familyNotebook.closeLinkQuestion(closed) }
            unansweredLinkCat = nil
            if let next = registerAfterQuestion { registerAfterQuestion = nil; register(next) }
        }) { question in
            FamilyNotebookLinkQuestionView(
                cat: question.cat, cats: linkCandidates(for: question.cat),
                choose: { profile in
                    unansweredLinkCat = nil
                    linkQuestion = nil
                    link(question.cat, to: profile.identifier)
                },
                other: {
                    unansweredLinkCat = nil
                    familyNotebook.rememberLinkAnswer(question.cat.id)
                    // From the page's 「このiPhoneの子とつなぐ」: another cat, so register it.
                    if question.registersOther { registerAfterQuestion = question.cat }
                    linkQuestion = nil
                })
        }
        .alert(FamilyNotebookWords.linkFailedTitle, isPresented: $linkFailed) {
            Button("閉じる", role: .cancel) {}
        } message: { Text(FamilyNotebookWords.linkFailedMessage) }
        .confirmationDialog("家族の手帳の子から選ぶ", isPresented: $choosesFamilyCat, titleVisibility: .visible) {
            ForEach(familyNotebook.unlinkedFamilyCats) { cat in
                Button(cat.name.isEmpty ? NSLocalizedString("名前未設定の猫", comment: "") : cat.name) { choosePhoto(for: cat) }
            }
            Button("新しい子を追加") { registeringFamilyCat = nil; addsCat = true }
            Button("キャンセル", role: .cancel) {}
        }
        // Asked once the tab is open and still, never as the app opens.
        .task(id: familyNotebook.unlinkedFamilyCats.map(\.id)) {
            familyNotebook.deviceCats = presentation.profiles
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            askLinkQuestionIfNeeded()
        }
        .navigationDestination(item: $addedCat) { identifier in
            if let profile = presentation.profiles.first(where: { $0.identifier == identifier }) {
                profilePage(profile)
            }
        }
        .navigationDestination(for: CatHomeRoute.self) { route in toolPage(route) }
        .navigationDestination(for: CatHomeAboutRoute.self) { route in
            if let cat = self.cats.first(where: { $0.id == route.catID }) { carePage(cat) }
        }
        .onAppear { Task { await states.refresh() } }
        // 11/21: a cat's deletion cleanup that could not finish goes on.
        .onAppear { CatProfileDeletionCleanup.retryPending(existingProfiles: presentation.profiles.map(\.identifier)) }
        // 11/17: the family's photos of the family cats with no cat here, read
        // when the tab shows them and when the notebook brings something
        // (at most once a minute per cat; never while off).
        .task(id: familyPhotoReadKey) {
            guard familyPhotos.isOn else { return }
            await familyPhotos.read(familyNotebook.unlinkedFamilyCats.map(\.id))
        }
        // 11/19: and the notebook is read while they are on screen, so a new
        // photo comes without the app leaving the front first.
        // 11/19: only once the relay said its photo is open.
        .familyNotebookPhotoScreen(enabled: familyPhotos.readsForPhotos && !familyNotebook.unlinkedFamilyCats.isEmpty)
        // Kept once the pages rest, never while they move.
        .task(id: pageID) {
            guard let pageID, pageID != Self.addPageID, pageID != storedCatID else { return }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            storedCatID = pageID
        }
    }

    /// The latest closures for the pages (CatHomePageActions).
    private func updatePageActions() {
        pageActions.showcase = tools.showcase
        pageActions.openSettings = openSettings
        pageActions.saveLifeDates = actions.updateLifeDates
        pageActions.choose = { id in show(id) }
        pageActions.add = { startAdding() }
        pageActions.choosePhoto = { id in
            if let cat = familyNotebook.unlinkedFamilyCats.first(where: { $0.toolID.uuidString == id }) { choosePhoto(for: cat) }
        }
        pageActions.turn = { index, by in turn(from: index, by: by) }
        pageActions.go = { page in go(to: page) }
    }

    // MARK: Cats

    /// 11/15: the family notebook's cats first, in the family's order (one
    /// order for everyone; a cat linked to a cat here shows as that cat),
    /// then this iPhone's other cats in their own order, then family cats
    /// kept only here, then cats known only from the tools; one page each.
    private var cats: [CatHomeCat] {
        var result: [CatHomeCat] = []
        var seen = Set<String>()
        let only = familyOnlyCats
        let shared = Dictionary(familyNotebook.activeFamilyCats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in familyNotebook.familyOrder {
            guard let family = shared[id] else { continue }
            if let profileID = careStore.state?.cats.first(where: { $0.catID == family.toolID && $0.deletedAt == nil })?.profileID,
               let profile = presentation.profiles.first(where: { $0.identifier == profileID.uuidString }) {
                if seen.insert(profile.identifier.uppercased()).inserted {
                    result.append(CatHomeCat(id: profile.identifier, name: profile.displayName, kind: .profile(profile)))
                }
            } else if let cat = only.first(where: { $0.toolID == family.toolID }),
                      seen.insert(cat.toolID.uuidString.uppercased()).inserted {
                result.append(CatHomeCat(id: cat.toolID.uuidString, name: cat.name, kind: .toolCat(cat.toolID)))
            }
        }
        for profile in presentation.profiles where seen.insert(profile.identifier.uppercased()).inserted {
            result.append(CatHomeCat(id: profile.identifier, name: profile.displayName, kind: .profile(profile)))
        }
        for cat in only where seen.insert(cat.toolID.uuidString.uppercased()).inserted {
            result.append(CatHomeCat(id: cat.toolID.uuidString, name: cat.name, kind: .toolCat(cat.toolID)))
        }
        for cat in states.toolCats where seen.insert(cat.id.uuidString.uppercased()).inserted {
            result.append(CatHomeCat(id: cat.id.uuidString, name: cat.name, kind: .toolCat(cat.id)))
        }
        return result
    }

    private func currentCat(in cats: [CatHomeCat]) -> CatHomeCat? {
        let chosen = pageID ?? storedCatID
        // On the add page the tools stay with the last cat.
        if chosen == Self.addPageID { return cats.last }
        return cats.first { $0.id == chosen } ?? cats.first
    }

    /// Shared cats without a profile, plus restored personal proofs that must
    /// open even before their cat reappears through a new invitation.
    private var familyOnlyCats: [FamilyNotebookPrototype.FamilyCat] {
        let profileIDs = Set(presentation.profiles.map(\.identifier))
        let shared = familyNotebook.activeFamilyCats.filter { cat in
            guard let profileID = careStore.state?.cats
                .first(where: { $0.catID == cat.toolID && $0.deletedAt == nil })?.profileID else { return true }
            return !profileIDs.contains(profileID.uuidString)
        }
        let listed = Set(shared.map(\.toolID))
        let restored = (careStore.state?.cats ?? []).compactMap { record -> FamilyNotebookPrototype.FamilyCat? in
            guard record.deletedAt == nil, !record.unmatchedVaccinationProofs.isEmpty, !listed.contains(record.catID),
                  record.profileID.map({ !profileIDs.contains($0.uuidString) }) ?? true else { return nil }
            let name = record.name?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .init(id: record.catID, toolID: record.catID, name: name.isEmpty ? NSLocalizedString("名前未設定の猫", comment: "") : name)
        }
        return shared + restored
    }

    private func record(for cat: CatHomeCat) -> CatCareRecord? {
        switch cat.kind {
        case let .profile(profile):
            // 11/21: never a deleted record (a cat brought back by a file).
            UUID(uuidString: profile.identifier).flatMap { careStore.state?.record(profileID: $0) }
        case let .toolCat(id):
            careStore.state?.record(catID: id)
        }
    }

    private func facts(for cat: CatHomeCat, record: CatCareRecord?) -> CatHomeFacts {
        // Cats whose farewell day is recorded (1.0 only, as in この子のこと).
        // 11/15: a day the family shared shows as one recorded here.
        let farewell = Version1.isOn
            ? (CatFarewell.days(farewellJSON)[cat.farewellKey] ?? familyNotebook.familyFarewellDays[cat.farewellKey]) : nil
        return CatHomeFacts.make(cat: cat, record: record, farewell: farewell)
    }

    /// 「これからのこと」 for a living cat: what exists for it (CatHomeCareView.swift).
    private func care(for cat: CatHomeCat, record: CatCareRecord?, facts: CatHomeFacts) -> CatHomeCareRows? {
        guard !facts.departed else { return nil }
        return CatHomeCareRows.make(hasProfile: cat.profile != nil, record: record, birthday: facts.birthday,
                                    vetMemos: states.vetMemos(for: cat, record: record))
    }

    // MARK: Pages

    /// The cats side by side, one page each; a swipe switches the cat.
    /// 11/14: plain paging, the page moves exactly with the finger (the
    /// card look, smaller pages with rounded corners while moving, made the
    /// content drift from the finger and cost frames; it is gone).
    ///
    /// 11/14: each page is Equatable, so a change of `pageID` mid-swipe
    /// re-draws only what depends on it (which page VoiceOver reads), not
    /// the pages.
    ///
    /// 11/14: up to `eagerPages` cats every page is built with the pager, so
    /// the next cat's photo is already drawn when a swipe starts (a lazy
    /// stack built it, and began loading its photo, only as it scrolled in).
    /// More cats than that: lazy, so a big home does not hold every photo.
    ///
    /// 11/14: after the last cat, one more page adds a cat (the one place a
    /// cat is added); its dot is a small 「＋」.
    private func pager(_ cats: [CatHomeCat], current: CatHomeCat, metrics: CatHomeMetrics) -> some View {
        let onAddPage = pageID == Self.addPageID
        let pageActions = self.pageActions
        @ViewBuilder func pages() -> some View {
            ForEach(Array(cats.enumerated()), id: \.element.id) { index, cat in
                page(cat, index: index, cats: cats, metrics: metrics).equatable()
                    .containerRelativeFrame(.horizontal)
                    // Only the page on screen is read and found by tests.
                    .accessibilityHidden(onAddPage || cat.id != current.id)
                    .id(cat.id)
            }
            CatHomeNoCatPage(metrics: metrics, tools: tools, openSettings: { pageActions.openSettings() },
                             sentence: NSLocalizedString("猫を増やすときは、ここから。", comment: ""), householdTools: false,
                             previous: { pageActions.turn(cats.count, -1) }) { pageActions.add() }
                .containerRelativeFrame(.horizontal)
                .accessibilityHidden(!onAddPage)
                .id(Self.addPageID)
        }
        return ScrollView(.horizontal) {
            if cats.count <= Self.eagerPages {
                HStack(spacing: 0) { pages() }
                    .scrollTargetLayout()
            } else {
                LazyHStack(spacing: 0) { pages() }
                    .scrollTargetLayout()
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $pageID)
        .scrollIndicators(.hidden)
#if DEBUG
        .modifier(CatHomeFrameProbeModifier())
#endif
        // A light tick once the pages rest on another page (11/14: not when
        // pageID changes mid-swipe; iOS 17 has no scroll phase and ticks on
        // pageID as before); never on the first appearance.
        .modifier(CatHomeSettledPage(pageID: pageID, settled: $settledPageID))
        .sensoryFeedback(.selection, trigger: settledPageID) { old, new in
            old != nil && new != nil && old != new
        }
        .onAppear {
            // 11/21: a page whose cat is gone (deleted) is not kept either.
            if pageID == nil || (pageID != Self.addPageID && !cats.contains(where: { $0.id == pageID })) { pageID = current.id }
        }
        // 11/21: the page's cat was deleted: the cat that took its place (or
        // the one before it) is the page, so VoiceOver reads a page again.
        .onChange(of: cats.map(\.id)) { old, new in
            guard let shown = pageID, shown != Self.addPageID, !new.contains(shown), !new.isEmpty else { return }
            let next = new[min(old.firstIndex(of: shown) ?? 0, new.count - 1)]
            pageID = next
            storedCatID = next
        }
    }

    private func page(_ cat: CatHomeCat, index: Int, cats: [CatHomeCat], metrics: CatHomeMetrics) -> CatHomePage {
        let record = self.record(for: cat)
        let facts = self.facts(for: cat, record: record)
        let pageActions = self.pageActions
        return CatHomePage(cat: cat, facts: facts, metrics: metrics,
                           pageIndex: index, pageCount: cats.count + 1,
                           vetUnfinished: states.vetMemos(for: cat, record: record).contains(where: \.isUnfinished),
                           searching: states.searching(cat),
                           care: care(for: cat, record: record, facts: facts),
                           careLinks: CatHomeCareLinks(cat: cat, catID: record?.catID,
                                                       saveLifeDates: { await pageActions.saveLifeDates($0, $1) }),
                           menuCats: cats.count >= Self.menuMinimumCats
                               ? cats.map { CatHomeMenuCat(id: $0.id, name: $0.name) } : nil,
                           choosesPhoto: unlinkedToolIDs.contains(cat.id),
                           linksHere: hasLinkCandidates(toolID: cat.id),
                           inFamilyNotebook: isFamilyCat(record),
                           familyPhoto: familyPhoto(for: cat),
                           pageNames: cats.map(\.name),
                           actions: pageActions)
    }

    private var familyPhotoReadKey: String {
        "\(familyPhotos.isOn)|\(familyNotebook.unlinkedFamilyCats.map(\.id))|\(familyNotebook.snapshot?.revision ?? 0)"
    }

    /// The family's photo in place of のわ: only a family cat with no cat of
    /// this iPhone (a cat of this iPhone keeps its own photo).
    private func familyPhoto(for cat: CatHomeCat) -> FamilyRepresentativePhotos.Shown? {
        guard familyPhotos.isOn, cat.profile == nil, case let .toolCat(toolID) = cat.kind,
              let family = familyNotebook.unlinkedFamilyCats.first(where: { $0.toolID == toolID }) else { return nil }
        return familyPhotos.shown[family.id]
    }

    /// 11/16: the page's cat is in the family notebook (linked to a cat of
    /// this iPhone, or the family's own page).
    private func isFamilyCat(_ record: CatCareRecord?) -> Bool {
        guard let record else { return false }
        return familyNotebook.activeFamilyCats.contains { $0.toolID == record.catID }
    }

    /// The page 「この子のこと」 opens: the cat's own page (CatProfileDetailView)
    /// for a profile, else its 「この子のこと」 under its name.
    @ViewBuilder
    private func carePage(_ cat: CatHomeCat) -> some View {
        switch cat.kind {
        case let .profile(profile):
            profilePage(profile)
        case let .toolCat(toolID):
            let profileID = careStore.state?.cats.first { $0.catID == toolID && $0.deletedAt == nil }?.profileID
            if let profile = presentation.profiles.first(where: { $0.identifier == profileID?.uuidString }) {
                profilePage(profile)
            } else {
                CatCareDetailView(toolCatID: toolID, name: cat.name)
                    .navigationTitle(cat.name.isEmpty ? NSLocalizedString("この子のこと", comment: "") : cat.name)
                    .navigationBarTitleDisplayMode(.inline)
                    // 11/16: 「…」→「並べ替え」 on a family cat's page too.
                    .environment(\.catOrderProfiles, presentation.profiles)
                    .environment(\.toolProfileActions, actions)
            }
        }
    }

    /// Exactly what the tiles opened; the per-cat tools for the page's cat.
    private func toolPage(_ route: CatHomeRoute) -> AnyView {
        guard let catID = route.catID else { return tools.evacuation() }
        switch route.tool {
        case .vet: return tools.vet(catID)
        case .care: return tools.care(catID)
        case .lost: return tools.lost(catID)
        case .evacuation, .showcase: return tools.evacuation()
        }
    }

    private func profilePage(_ profile: CatProfilePresentation) -> some View {
        CatProfileDetailView(
            profile: profile,
            allProfiles: presentation.profiles,
            manualCandidatePhotos: profile.manualCandidatePhotos,
            photoAlbumOptions: presentation.photoAlbumOptions,
            actions: actions
        )
        // 11/16: the cat's 「…」 offers 「並べ替え」 (the one way in).
        .environment(\.catOrderProfiles, presentation.profiles)
    }

    private func show(_ id: String) {
        withAnimation(reduceMotion ? nil : .snappy) { pageID = id }
        storedCatID = id
    }

    // MARK: The same cat in the family notebook (11/15)

    /// Pages of family cats not linked to a cat of this iPhone.
    private var unlinkedToolIDs: Set<String> {
        Set(familyNotebook.unlinkedFamilyCats.map(\.toolID.uuidString))
    }

    /// A family cat not on this iPhone that one of this iPhone's cats could be.
    private func hasLinkCandidates(toolID: String) -> Bool {
        guard let cat = familyNotebook.unlinkedFamilyCats.first(where: { $0.toolID.uuidString == toolID }) else { return false }
        return !linkCandidates(for: cat).isEmpty
    }

    /// This iPhone's cats that a family cat could be: same name first.
    private func linkCandidates(for cat: FamilyNotebookCatLink.Unlinked) -> [CatProfilePresentation] {
        FamilyNotebookCatLink.candidates(for: cat.name, among: presentation.profiles,
                                         id: { UUID(uuidString: $0.identifier) }, name: { $0.displayName },
                                         linked: familyNotebook.linkedProfiles)
    }

    private func askLinkQuestionIfNeeded() {
        guard linkQuestion == nil, !choosesFamilyCat, !addsCat,
              let cat = familyNotebook.pendingLinkQuestion(profiles: presentation.profiles.map(\.identifier))
        else { return }
        unansweredLinkCat = cat.id
        linkQuestion = CatHomeLinkQuestion(cat: cat, registersOther: false)
    }

    /// 「この子を追加」: the family's cats first when some are not here yet.
    private func startAdding() {
        registeringFamilyCat = nil
        if familyNotebook.unlinkedFamilyCats.isEmpty { addsCat = true } else { choosesFamilyCat = true }
    }

    /// A family cat gets this iPhone's photos: one of this iPhone's cats, or
    /// a cat registered now with the family cat's name.
    private func choosePhoto(for cat: FamilyNotebookCatLink.Unlinked) {
        if linkCandidates(for: cat).isEmpty { register(cat) }
        else { linkQuestion = CatHomeLinkQuestion(cat: cat, registersOther: true) }
    }

    private func register(_ cat: FamilyNotebookCatLink.Unlinked) {
        registeringFamilyCat = cat
        addsCat = true
    }

    private func link(_ cat: FamilyNotebookCatLink.Unlinked, to profile: String) {
        guard let id = UUID(uuidString: profile) else { return }
        let notebook = familyNotebook
        // 11/19 (UI/UX 整理): a link that did not go says so (it was dropped).
        Task {
            do { _ = try await notebook.link(cat.id, toProfile: id) }
            catch is CancellationError {}
            catch { linkFailed = true }
        }
    }

    /// VoiceOver's 「次の子」「前の子」 (11/14): the same move as a swipe;
    /// past the last cat, the add page (never kept as the remembered page).
    private func turn(from index: Int, by: Int) {
        let cats = self.cats
        guard let target = CatHomePageAccess.target(from: index, by: by, catCount: cats.count) else { return }
        if target == cats.count {
            withAnimation(reduceMotion ? nil : .snappy) { pageID = Self.addPageID }
        } else {
            show(cats[target].id)
        }
    }

    /// 11/22: a tapped page dot, with the same page move; the 「＋」 is the
    /// add page (never kept as the remembered page).
    private func go(to page: Int) {
        let cats = self.cats
        guard page >= 0, page <= cats.count else { return }
        if page == cats.count {
            withAnimation(reduceMotion ? nil : .snappy) { pageID = Self.addPageID }
        } else {
            show(cats[page].id)
        }
    }
}

/// The tick's page: on iOS 18 the page the pager rests on once its scroll
/// phase is idle (also after a jump from the cat menu); iOS 17 has no
/// scroll phase, so there it follows `pageID` as before.
private struct CatHomeSettledPage: ViewModifier {
    let pageID: String?
    @Binding var settled: String?
    @State private var moving = false

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollPhaseChange { _, phase in
                    moving = phase != .idle
                    if !moving, settled != pageID { settled = pageID }
                }
                .onChange(of: pageID, initial: true) { _, id in
                    if !moving, settled != id { settled = id }
                }
        } else {
            content.onChange(of: pageID, initial: true) { _, id in
                if settled != id { settled = id }
            }
        }
    }
}

/// The settings button, top right over the photo; it scrolls with the page.
/// 11/14: a fixed translucent fill that looks like the material at rest; a
/// material blurs the moving photo under it again on every frame.
private struct CatHomeSettingsBar: View {
    let open: () -> Void

    var body: some View {
        HStack(alignment: .center) {
            Spacer(minLength: 12)
            Button(action: open) {
                SettingsGearIcon()
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 40, height: 40)
                    .background(CatHomeGlass.light, in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("設定")
            .accessibilityIdentifier("tools-settings-button")
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
    }
}

/// The two round buttons' fills over the photo (11/14: no material while
/// moving; the DEBUG switch --cat-home-speed-old-materials brings it back).
enum CatHomeGlass {
    /// The settings button: the page's own background, see-through.
    static var light: AnyShapeStyle {
        CatHomeSpeedSwitch.oldMaterials ? AnyShapeStyle(.ultraThinMaterial)
            : AnyShapeStyle(Color(.systemBackground).opacity(0.72))
    }
    /// The cat menu after the name (dark, under white).
    static var dark: AnyShapeStyle {
        CatHomeSpeedSwitch.oldMaterials ? AnyShapeStyle(.ultraThinMaterial)
            : AnyShapeStyle(Color.black.opacity(0.34))
    }
}

#if DEBUG
/// 11/14: DEBUG-only frame probe for the speed sweep (--cat-home-frame-probe).
/// The simulator gives XCTest no hitch metrics, so a display link counts,
/// while the pager scrolls (iOS 18 scroll phase), how many frames came late
/// on the main thread and by how much. The totals are put on a hidden text
/// (identifier cat-home-frame-probe) only when the pager rests.
@MainActor
final class CatHomeFrameProbe: NSObject, ObservableObject {
    static let isOn = CommandLine.arguments.contains("--cat-home-frame-probe")
    @Published private(set) var summary = "frames=0 late=0 late_ms=0 max_ms=0"
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var frames = 0
    private var late = 0
    private var lateSeconds: CFTimeInterval = 0
    private var maxGap: CFTimeInterval = 0

    func setMoving(_ moving: Bool) {
        if moving {
            guard link == nil else { return }
            last = 0
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        } else {
            link?.invalidate()
            link = nil
            summary = String(format: "frames=%d late=%d late_ms=%.0f max_ms=%.0f",
                             frames, late, lateSeconds * 1000, maxGap * 1000)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { last = link.timestamp }
        guard last > 0 else { return }
        let gap = link.timestamp - last
        let expected = max(link.duration, 1.0 / 120)
        frames += 1
        maxGap = max(maxGap, gap)
        if gap > expected * 1.5 {
            late += 1
            lateSeconds += gap - expected
        }
    }
}

private struct CatHomeFrameProbeModifier: ViewModifier {
    @StateObject private var probe = CatHomeFrameProbe()

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            if CatHomeFrameProbe.isOn {
                content
                    .onScrollPhaseChange { _, phase in probe.setMoving(phase != .idle) }
                    .overlay(alignment: .topLeading) {
                        Text(probe.summary)
                            .font(.system(size: 1))
                            .foregroundStyle(Color.clear)
                            .frame(width: 1, height: 1)
                            .allowsHitTesting(false)
                            .accessibilityLabel(probe.summary)
                            .accessibilityIdentifier("cat-home-frame-probe")
                    }
            } else {
                content
            }
        } else {
            content
        }
    }
}
#endif

/// Sizes taken once from the screen: the photo is about 46% of its height
/// (40% on short screens, so the first buttons show on iPhone SE).
struct CatHomeMetrics {
    let width: CGFloat
    let heroHeight: CGFloat
    let topInset: CGFloat

    init(_ proxy: GeometryProxy) {
        let screen = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
        width = proxy.size.width
        topInset = proxy.safeAreaInsets.top
        heroHeight = (screen * (screen < 700 ? 0.40 : 0.46)).rounded()
    }
}

/// One cat's page: the photo with the name, the tools, then one card: the
/// four rows (11/14) and 「この子のこと」 last. Only what helps take care of
/// the cat: its photos and past records live in their own tabs.
private struct CatHomePage: View {
    let cat: CatHomeCat
    let facts: CatHomeFacts
    let metrics: CatHomeMetrics
    let pageIndex: Int
    let pageCount: Int
    let vetUnfinished: Bool
    let searching: Bool
    /// nil: a departed cat, or nothing to show for the four rows; the card
    /// is then 「この子のこと」 alone.
    let care: CatHomeCareRows?
    let careLinks: CatHomeCareLinks
    /// The cats of the cat menu after the name; nil with fewer than
    /// `CatHomeView.menuMinimumCats` cats (no button, swipe instead).
    let menuCats: [CatHomeMenuCat]?
    /// 11/15: a family cat with no cat of this iPhone: 「このiPhoneの子とつなぐ」
    /// (11/19; it was 「写真を選ぶ」, which opened the question, not photos).
    var choosesPhoto = false
    /// 11/19: this iPhone has a cat it could be; without one the button
    /// says what it does instead, 「この子を追加」.
    var linksHere = true
    /// 11/16: a cat in the family notebook: pulled down, the family is read
    /// once (when the page is taller than the screen; a page that fits does
    /// not move up and down, 11/14).
    var inFamilyNotebook = false
    /// 11/17: the photo the family delivered, shown in place of のわ.
    var familyPhoto: FamilyRepresentativePhotos.Shown?
    /// 11/22: every cat's name, in page order, for the tappable page dots.
    var pageNames: [String] = []
    /// 設定, 写真を見せる, the cat menu and the birthday editor's save.
    let actions: CatHomePageActions

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                CatHomeHero(cat: cat, facts: facts, metrics: metrics, pageIndex: pageIndex, pageCount: pageCount,
                            menuCats: menuCats, choose: { actions.choose($0) },
                            turn: { [pageIndex] by in actions.turn(pageIndex, by) }, familyPhoto: familyPhoto,
                            pageNames: pageNames, go: { actions.go($0) })
                // 18 (was 22): the page fits one screen on a standard iPhone (11/14).
                VStack(spacing: 18) {
                    // 11/26: not on a departed cat's page (nothing to add there).
                    if choosesPhoto && !facts.departed {
                        CatHomeChoosePhotoButton(name: cat.name, linksHere: linksHere) { actions.choosePhoto(cat.id) }
                    }
                    // A cat whose farewell day is recorded is not offered in the tools.
                    if !facts.departed {
                        CatHomeToolBar(cat: cat, toolsShown: CatHomeTool.allCases, width: metrics.width,
                                       vetUnfinished: vetUnfinished, searching: searching,
                                       showcase: { actions.showcase($0) })
                        // Until 「この迷子の記録を終える」 clears the place, day and log.
                        if searching { CatHomeSearchingLine(cat: cat) }
                    }
                    // 「この子のこと」 is the card's last row (11/14), so the
                    // card is there for every cat, departed ones too.
                    CatHomeCareCard(rows: care, links: careLinks, showsWeight: !facts.departed)
                    WebRecordButton()
                }
                .padding(.horizontal, 16)
                // Up into the photo's fade.
                .padding(.top, facts.departed ? 4 : -18)
                // Clear of the floating tab bar.
                .padding(.bottom, 32)
            }
            // Where the pinned bar rested: just under the status bar.
            .overlay(alignment: .top) {
                CatHomeSettingsBar { actions.openSettings() }.padding(.top, metrics.topInset)
            }
        }
        .scrollIndicators(.hidden)
        .familyNotebookPullToRead(enabled: inFamilyNotebook)
        // 11/14: a page that fits the screen does not move up and down at
        // all, so a slightly slanted swipe between cats stays sideways; a
        // taller page (iPhone SE, large text, 迷子) still scrolls.
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// 11/14: the pages are compared, not rebuilt, when the pager's state
/// changes mid-swipe (`.equatable()` in CatHomeView.pager).
extension CatHomePage: Equatable {
    /// Values only: the actions are one object whose closures are kept
    /// current, so a page is drawn again only when what it shows changes.
    static func == (lhs: CatHomePage, rhs: CatHomePage) -> Bool {
        if CatHomeSpeedSwitch.rebuildsPages { return false }
        return lhs.cat == rhs.cat && lhs.facts == rhs.facts && lhs.metrics == rhs.metrics
            && lhs.pageIndex == rhs.pageIndex && lhs.pageCount == rhs.pageCount
            && lhs.vetUnfinished == rhs.vetUnfinished && lhs.searching == rhs.searching
            && lhs.care == rhs.care && lhs.careLinks.catID == rhs.careLinks.catID
            && lhs.menuCats == rhs.menuCats && lhs.choosesPhoto == rhs.choosesPhoto && lhs.linksHere == rhs.linksHere
            && lhs.inFamilyNotebook == rhs.inFamilyNotebook && lhs.familyPhoto == rhs.familyPhoto
            && lhs.pageNames == rhs.pageNames && lhs.actions === rhs.actions
    }
}

extension CatHomeFacts: Equatable {}
extension CatHomeMetrics: Equatable {}

/// The cat's key photo from the very top, its name and one line on it.
/// 11/14: the name is the cat menu (a small chevron after it), so the name
/// is not said twice on the page.
private struct CatHomeHero: View {
    let cat: CatHomeCat
    let facts: CatHomeFacts
    let metrics: CatHomeMetrics
    let pageIndex: Int
    let pageCount: Int
    /// The cat menu's cats; nil: the name alone, no button.
    let menuCats: [CatHomeMenuCat]?
    let choose: (String) -> Void
    /// VoiceOver's 「次の子」「前の子」 (pages by -1 or 1).
    let turn: (Int) -> Void
    /// 11/17: a family cat with no cat of this iPhone: the family's photo.
    var familyPhoto: FamilyRepresentativePhotos.Shown? = nil
    /// 11/22: the cats' names for the page dots, and a dot's tap (its page).
    var pageNames: [String] = []
    var go: (Int) -> Void = { _ in }
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var nameSize: CGFloat = 56
    /// The round cat-menu button after the name (40 at most).
    @ScaledMetric(relativeTo: .body) private var menuCircle: CGFloat = 30

    /// How tall the fade into the page is, under the name.
    static let fade: CGFloat = 44

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // VoiceOver: the photo is one header read once (name, sex, age,
            // days); the name over it is the cat menu, reached on its own.
            // 11/14: with more cats it also says which one (「3匹中1匹目」)
            // and offers 「次の子」「前の子」, as a swipe does.
            photoLayer
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(CatHomePageAccess.spoken(facts.spoken, index: pageIndex, catCount: pageCount - 1))
                .accessibilityAddTraits(.isHeader)
                .accessibilityActions {
                    ForEach(CatHomePageAccess.actions(index: pageIndex, catCount: pageCount - 1), id: \.self) { action in
                        Button(action.name) { turn(action.by) }
                    }
                }
                .accessibilityIdentifier("cat-home-hero")
            words
        }
        .frame(width: metrics.width, height: metrics.heroHeight)
        .clipped()
    }

    private var photoLayer: some View {
        backdrop
            .frame(width: metrics.width, height: metrics.heroHeight)
            .overlay {
                // Only as much as the white name needs (11/13): nothing over the
                // upper half, so a dim photo keeps its own light there.
                LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.5),
                                       .init(color: .black.opacity(0.3), location: 0.72),
                                       .init(color: .black.opacity(0.6), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .top) {
                // The clock and battery sit on the photo (11/14): white in dark
                // mode, black in light mode. A short wash of the opposite tone
                // keeps them readable on a very bright or very dark photo.
                LinearGradient(colors: [(colorScheme == .dark ? Color.black : Color.white).opacity(0.32),
                                        (colorScheme == .dark ? Color.black : Color.white).opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: metrics.topInset + 36)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [Color(.systemGroupedBackground).opacity(0), Color(.systemGroupedBackground)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fade)
            }
    }

    @ViewBuilder private var backdrop: some View {
        ZStack {
            // A calm neutral for a cat without a key photo; 11/15: with のわ
            // on it, so a page with no photo (a family cat, a cat without
            // photos yet) does not look unfinished.
            LinearGradient(colors: [Color(red: 0.62, green: 0.59, blue: 0.55), Color(red: 0.36, green: 0.34, blue: 0.32)],
                           startPoint: .top, endPoint: .bottom)
            if cat.profile?.coverPhoto == nil {
                if let familyPhoto {
                    // Shown only: never the photo list, a widget or the archive.
                    Image(uiImage: familyPhoto.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: metrics.width, height: metrics.heroHeight)
                        .clipped()
                        .accessibilityHidden(true)
                } else {
                    CatHomeNoPhotoArt(metrics: metrics)
                }
            }
            if let photo = cat.profile?.coverPhoto {
                PhotoAssetImageView(
                    localIdentifier: photo.localIdentifier,
                    catBoundingBox: Self.faceBiased(photo.catBoundingBox),
                    targetPixelSize: pixelSize,
                    targetAspectRatio: aspectRatio
                )
                .frame(width: metrics.width, height: metrics.heroHeight)
                .accessibilityHidden(true)
            }
        }
    }

    private var words: some View {
        // 11/14: the name takes at most 62% of the photo's width at rest.
        let nameWidth = (metrics.width * CGFloat(CatHomeHeroLayout.nameWidthShare)).rounded(.down)
        let fit = nameFit(maxWidth: nameWidth)
        return VStack(alignment: .leading, spacing: 6) {
            nameRow(fit, maxWidth: nameWidth)
            // The line and the dots are in the photo's spoken summary.
            if let line = facts.line {
                // Two lines (three at the accessibility sizes) before it
                // gets any smaller, and never below 0.85. 11/22: on the
                // birthday and the day the cat came home, the day's symbol
                // before it at the text's size and colour, a little heavier.
                // The day's line is one short line: centred with its symbol.
                HStack(spacing: 5) {
                    if let symbol = facts.daySymbol {
                        Image(systemName: symbol)
                    }
                    Text(line)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline.weight(facts.daySymbol == nil ? .semibold : .bold))
                .foregroundStyle(.white.opacity(0.92))
                .accessibilityHidden(true)
            }
            if pageCount > 1 {
                // 11/22: each dot is a button (that cat, or 「＋」 the add page).
                CatHomePageDots(count: pageCount, current: pageIndex, names: pageNames, go: go)
                    .padding(.top, 4)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 8, y: 1)
        .padding(.horizontal, 20)
        .padding(.bottom, Self.fade + 6)
    }

    /// The largest size of the ladder (56, 48, 40, 34, each scaled by
    /// Dynamic Type up to 1.5×) at which the name fits on one line in
    /// `maxWidth`; else two lines at the smallest. A short name (up to
    /// three full-width characters) stays at 56.
    private func nameFit(maxWidth: CGFloat) -> CatHomeHeroLayout.NameFit {
        let name = cat.name as NSString
        // On a short photo (iPhone SE) the ladder does not grow with the
        // text size: at the accessibility sizes a larger name pushed the
        // name above the top of the photo (capture 45_home_text_ax3, se).
        let scale = metrics.heroHeight < CatHomeHeroLayout.shortHero ? min(nameSize / 56, 1) : nameSize / 56
        return CatHomeHeroLayout.nameFit(scale: Double(scale), maxWidth: Double(maxWidth), width: { size in
            let font = UIFont.systemFont(ofSize: CGFloat(size), weight: .heavy)
            return Double(ceil(name.size(withAttributes: [.font: font]).width))
        }, lines: { size in
            // Broken as nameLines breaks them (11/14: a 20-character name).
            lineFragments(size: CGFloat(size), maxWidth: maxWidth).count
        })
    }

    /// The name as plain text, then (from five cats) the cat menu: a
    /// chevron in a small round button just after it, centred on the name's glyphs (on its last
    /// line when it takes two).
    ///
    /// 11/14: a Menu shows the system's lifted highlight around its whole
    /// label while it opens, and SwiftUI has no API to turn that off for a
    /// Menu (`ContentShapeKinds.contextMenuPreview` is documented for context
    /// menu previews only). With the name as the label that highlight was a
    /// faint rectangle around the big name; on a round button it is a small
    /// circle that looks intended.
    @ViewBuilder
    private func nameRow(_ fit: CatHomeHeroLayout.NameFit, maxWidth: CGFloat) -> some View {
        let size = CGFloat(fit.size)
        let gap = max((size * 0.12).rounded(), 6)
        if fit.lines == 1 {
            HStack(alignment: .lastTextBaseline, spacing: gap) {
                nameText(cat.name, fit: fit, maxWidth: maxWidth)
                if let menuCats { centred(menuButton(menuCats), size: size) }
            }
        } else if let menuCats {
            // Two lines: broken where TextKit breaks them, so the button
            // sits just after the end of the last line as drawn (11/14: the
            // first capture put it after the first line's full width, and
            // SwiftUI's own breaks differ from a measurement).
            let lines = nameLines(size: size, maxWidth: maxWidth)
            ZStack(alignment: Alignment(horizontal: .leading, vertical: .lastTextBaseline)) {
                nameText(lines.text, fit: fit, maxWidth: maxWidth)
                centred(menuButton(menuCats), size: size)
                    .alignmentGuide(.leading) { _ in -(lines.lastWidth + gap) }
            }
        } else {
            // Fewer than five cats: the name alone (11/14).
            nameText(cat.name, fit: fit, maxWidth: maxWidth)
        }
    }

    /// The circle's centre about 0.36 of the size above the baseline: the
    /// middle of kana, kanji and capitals alike.
    private func centred<Content: View>(_ content: Content, size: CGFloat) -> some View {
        content.alignmentGuide(.lastTextBaseline) { dimensions in
            dimensions[VerticalAlignment.center] + size * CGFloat(CatHomeHeroLayout.glyphCentre)
        }
    }

    /// The name with a line break where it wraps in `maxWidth` (a little
    /// narrower, so the drawn text never wraps again), and how wide its last
    /// line is: the full width when more than two lines are cut short.
    private func nameLines(size: CGFloat, maxWidth: CGFloat) -> (text: String, lastWidth: CGFloat) {
        let lines = lineFragments(size: size, maxWidth: maxWidth)
        guard lines.count >= 2 else { return (cat.name, min(ceil(lines.first?.width ?? maxWidth), maxWidth)) }
        let name = cat.name as NSString
        let first = name.substring(with: lines[0].range).trimmingCharacters(in: .whitespaces)
        let rest = name.substring(from: NSMaxRange(lines[0].range)).trimmingCharacters(in: .whitespaces)
        let last = lines.count == 2 ? min(ceil(lines[1].width), maxWidth) : maxWidth
        return (first + "\n" + rest, last)
    }

    /// The name's lines as TextKit breaks it in `maxWidth` (a little narrower).
    private func lineFragments(size: CGFloat, maxWidth: CGFloat) -> [(range: NSRange, width: CGFloat)] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        let storage = NSTextStorage(string: cat.name, attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: .heavy), .paragraphStyle: paragraph])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(maxWidth - 4, 1), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var lines: [(range: NSRange, width: CGFloat)] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, used, _, glyphs, _ in
            lines.append((layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), used.width))
        }
        return lines
    }

    @ViewBuilder
    private func nameText(_ name: String, fit: CatHomeHeroLayout.NameFit, maxWidth: CGFloat) -> some View {
        let text = Text(name)
            .font(.system(size: CGFloat(fit.size), weight: .heavy))
            .foregroundStyle(.white)
            // The photo above reads the name; the button reads it as its value.
            .accessibilityHidden(true)
        if fit.lines == 1 {
            text.lineLimit(1).fixedSize()
        } else {
            text.lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: maxWidth, alignment: .leading)
        }
    }

    /// The cat menu (every cat, a check on this one; 11/14: no
    /// 「この子を追加」, the last page adds a cat).
    private func menuButton(_ cats: [CatHomeMenuCat]) -> some View {
        let circle = min(menuCircle, 40)
        let target = max(circle, 44)
        return Menu {
            ForEach(cats) { item in
                Button { choose(item.id) } label: {
                    if item.id == cat.id { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                }
                .accessibilityIdentifier("tools-cat-menu-\(item.id)")
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: (circle * 0.42).rounded(), weight: .bold))
                .foregroundStyle(.white)
                .frame(width: circle, height: circle)
                .background(CatHomeGlass.dark, in: Circle())
                .environment(\.colorScheme, .dark)
                .frame(width: target, height: target)
                .contentShape(Circle())
                .contentShape(.contextMenuPreview, Circle().inset(by: (target - circle) / 2))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("猫を切り替える")
        .accessibilityValue(cat.name)
        .accessibilityIdentifier("tools-cat-menu")
    }

    /// The frame's shape, rounded so the cached image is found again.
    private var aspectRatio: CGFloat {
        guard metrics.heroHeight > 0 else { return 1 }
        return (metrics.width / metrics.heroHeight * 100).rounded() / 100
    }

    /// As many pixels as the screen shows across, never the original.
    private var pixelSize: CGSize {
        let width = min((metrics.width * displayScale).rounded(), 1_290)
        return CGSize(width: width, height: (width / max(aspectRatio, 0.1)).rounded())
    }

    /// The crop centres on the top third of the cat (Vision's rect, origin
    /// bottom-left), where the face usually is; without a cat box, on the
    /// upper middle of the photo.
    static func faceBiased(_ box: CGRect?) -> CGRect {
        guard let box, box.width > 0, box.height > 0 else {
            return CGRect(x: 0.3, y: 0.55, width: 0.4, height: 0.3)
        }
        return CGRect(x: box.minX, y: box.maxY - box.height / 3, width: box.width, height: box.height / 3)
    }
}

/// Which page this is, on the photo: one dot per page, at most seven; with
/// more cats the seven around this page show and the ends shrink, as the
/// system page control does (CatHomeHeroLayout.dots). The last page adds a
/// cat: its dot is a small 「＋」 with the same size and opacity rules.
///
/// 11/22: each dot is a button to its page (the 「＋」 to the add page), so
/// with fewer than five cats a cat is chosen without swiping. The dots stay
/// small; each one is pressed in a `hitWidth` × 44 area that reaches past
/// the 6pt row (the row keeps its height, so the name does not move).
private struct CatHomePageDots: View {
    let count: Int
    let current: Int
    /// The cats' names in page order (the add page has none).
    var names: [String] = []
    var go: (Int) -> Void = { _ in }

    static let hitWidth: CGFloat = 22
    static let hitHeight: CGFloat = 44

    var body: some View {
        let firstSide = 6 * CGFloat(CatHomeHeroLayout.dots(count: count, current: current).first?.scale ?? 1)
        HStack(spacing: 0) {
            ForEach(CatHomeHeroLayout.dots(count: count, current: current), id: \.index) { dot in
                Button { go(dot.index) } label: {
                    mark(dot)
                        .frame(width: Self.hitWidth, height: Self.hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(dot.index))
                .accessibilityAddTraits(dot.index == current ? .isSelected : [])
                .accessibilityIdentifier(dot.index == count - 1 ? "cat-home-dot-add" : "cat-home-dot-\(dot.index)")
            }
        }
        // The first dot stays at the name's leading edge, and the row keeps
        // its 6pt height in the layout.
        .padding(.leading, -(Self.hitWidth - firstSide) / 2)
        .padding(.vertical, -(Self.hitHeight - 6) / 2)
        .frame(height: 6)
    }

    @ViewBuilder
    private func mark(_ dot: CatHomeHeroLayout.Dot) -> some View {
        let side = 6 * CGFloat(dot.scale)
        let tone = Color.white.opacity(dot.index == current ? 1 : 0.45)
        if dot.index == count - 1 {
            Image(systemName: "plus")
                .font(.system(size: (side * 1.4).rounded(), weight: .heavy))
                .foregroundStyle(tone)
                .frame(width: side, height: side)
        } else {
            Circle()
                .fill(tone)
                .frame(width: side, height: side)
        }
    }

    private func label(_ index: Int) -> String {
        if index == count - 1 { return NSLocalizedString("この子を追加", comment: "") }
        guard names.indices.contains(index), !names[index].isEmpty else { return NSLocalizedString("この子", comment: "") }
        return names[index]
    }
}

/// The tools under the photo: five round buttons with a short name, or, at
/// the accessibility text sizes, rows with the full name and the state.
private struct CatHomeToolBar: View {
    /// nil: no cat yet (only the household tools are given).
    let cat: CatHomeCat?
    let toolsShown: [CatHomeTool]
    let width: CGFloat
    let vetUnfinished: Bool
    let searching: Bool
    /// 写真を見せる for the profile's identifier (nil: no cat, or no profile).
    let showcase: (String?) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 0) {
                ForEach(Array(toolsShown.enumerated()), id: \.offset) { index, tool in
                    if index > 0 { Divider().padding(.leading, 16) }
                    entry(tool) { CatHomeToolRow(tool: tool, state: state(tool)) }
                }
            }
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            // Five columns across the page; on iPhone SE the circles are a little smaller.
            let column = (width - 32) / 5
            let circle = min(66, max(column - 8, 44))
            HStack(spacing: 0) {
                ForEach(toolsShown, id: \.self) { tool in
                    entry(tool) { CatHomeToolButton(tool: tool, state: state(tool), circle: circle) }
                        .frame(width: column)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// 「書きかけ」 in orange, 「探しています」 in red; the others say nothing.
    private func state(_ tool: CatHomeTool) -> (text: String, color: Color)? {
        if tool == .vet && vetUnfinished { return (text: NSLocalizedString("書きかけ", comment: ""), color: Color.orange) }
        if tool == .lost && searching { return (text: NSLocalizedString("探しています", comment: ""), color: Color.red) }
        return nil
    }

    /// Opens exactly what the tiles opened, with the same identifiers.
    @ViewBuilder
    private func entry<Content: View>(_ tool: CatHomeTool, @ViewBuilder label: () -> Content) -> some View {
        let content = label()
        switch tool {
        case .showcase:
            Button { showcase(cat?.profile?.identifier) } label: { content }
                .buttonStyle(CatHomePressStyle())
                .accessibilityIdentifier(tool.identifier)
        case .evacuation:
            NavigationLink(value: CatHomeRoute(tool: tool, catID: nil)) { content }
                .buttonStyle(CatHomePressStyle())
                .accessibilityIdentifier(tool.identifier)
        case .vet, .care, .lost:
            if let cat {
                NavigationLink(value: CatHomeRoute(tool: tool, catID: cat.id)) { content }
                    .buttonStyle(CatHomePressStyle())
                    .accessibilityIdentifier(tool.identifier)
            }
        }
    }
}

/// A tool pushed from a page, by value: the open tool stays when its page
/// goes (a cat deleted from inside the tool), as it did from the old tiles.
struct CatHomeRoute: Hashable {
    let tool: CatHomeTool
    /// The page's cat; nil for 避難に備える (the same for the whole home).
    let catID: String?
}

/// 「むぎを探しています」: the 迷子 state in words between the buttons and
/// the card; opens the same 迷子のとき for this cat.
private struct CatHomeSearchingLine: View {
    let cat: CatHomeCat

    var body: some View {
        NavigationLink(value: CatHomeRoute(tool: .lost, catID: cat.id)) {
            HStack(spacing: 10) {
                Image(systemName: CatHomeTool.lost.systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.red)
                    .accessibilityHidden(true)
                Text(String(format: NSLocalizedString("%@を探しています", comment: ""), "\(cat.name)"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ToolChevron()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(CatHomePressStyle())
        .accessibilityLabel(String(format: NSLocalizedString("%@を探しています", comment: ""), "\(cat.name)"))
        .accessibilityIdentifier("cat-home-searching")
    }
}

/// A round button: a line icon in a circle and a short name; its state is
/// only in what VoiceOver reads.
private struct CatHomeToolButton: View {
    let tool: CatHomeTool
    let state: (text: String, color: Color)?
    let circle: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: tool.systemImage)
                .font(.system(size: (circle * 0.4).rounded(), weight: .regular))
                .foregroundStyle(.primary)
                .frame(width: circle, height: circle)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .overlay(Circle().strokeBorder(Color(.separator), lineWidth: 1 / max(displayScale, 1)))
                // No dot (11/14): 迷子 is said in words under the buttons
                // (CatHomeSearchingLine) and 「書きかけ」 on the 病院 row of
                // 「これからのこと」, one place for a state; VoiceOver still
                // hears it on the button.
            Text(tool.shortTitle)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.map { "\(tool.title)、\($0.text)" } ?? tool.title)
        // Voice Control: the word on the button (「病院」) as well as its name.
        .accessibilityInputLabels([Text(tool.shortTitle), Text(tool.title)])
    }
}

/// The accessibility-size form of a tool: icon, full name, the state under it.
private struct CatHomeToolRow: View {
    let tool: CatHomeTool
    let state: (text: String, color: Color)?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(tool.title).foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: tool.systemImage).foregroundStyle(Color.primary)
                }
                if let state {
                    Text(state.text).foregroundStyle(state.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ToolChevron()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.map { "\(tool.title)、\($0.text)" } ?? tool.title)
    }
}

/// 11/15: the page of a cat without a photo: のわ, pale, where the photo
/// would be. One picture for every such page.
private struct CatHomeNoPhotoArt: View {
    let metrics: CatHomeMetrics

    var body: some View {
        // Between the settings button and the name.
        let top = metrics.topInset + 44
        let room = max(metrics.heroHeight - top - 120, 56)
        let side = min(room, 132)
        Image("Nowa-sit-up")
            .resizable()
            .scaledToFit()
            .frame(width: side * 0.7, height: side * 0.7)
            .frame(width: side, height: side)
            .background(Color(red: 0.96, green: 0.94, blue: 0.90), in: Circle())
            .opacity(0.55)
            .padding(.top, top + max((room - side) / 2, 0))
            .frame(width: metrics.width, height: metrics.heroHeight, alignment: .top)
            .clipped()
            .accessibilityHidden(true)
    }
}

/// 11/15: the button under the photo of a family cat this iPhone has no
/// cat for: it links to a cat here, or registers one with its name. 11/19
/// (UI/UX 整理): named for what it does, 「このiPhoneの子とつなぐ」, or
/// 「この子を追加」 when this iPhone has no cat it could be. 11/26: that one
/// says where the cat is added, 「このiPhoneにも登録」 (on the family cat's
/// own page 「この子を追加」 read as unclear, above all with no cat here).
private struct CatHomeChoosePhotoButton: View {
    let name: String
    var linksHere = true
    let action: () -> Void

    private var title: String { linksHere ? NSLocalizedString("このiPhoneの子とつなぐ", comment: "") : NSLocalizedString("このiPhoneにも登録", comment: "") }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: linksHere ? "link" : "plus")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .accessibilityLabel(name.isEmpty ? title : name + "、" + title)
        .accessibilityIdentifier("cat-home-choose-photo")
    }
}

/// 11/15: the question's family cat, and whether 「べつの子」 goes on to
/// register a cat (asked from the page's 「写真を選ぶ」).
struct CatHomeLinkQuestion: Identifiable {
    let cat: FamilyNotebookCatLink.Unlinked
    let registersOther: Bool
    var id: UUID { cat.id }
}

/// No cat yet: のわ in a soft field, one sentence, one button; under it the
/// two tools for the whole home. 11/14: the same page, without the tools and
/// with its own sentence, is the last page after the cats (adding a cat).
private struct CatHomeNoCatPage: View {
    let metrics: CatHomeMetrics
    let tools: CatHomeTools
    /// 設定 (no cat menu without a cat), scrolling with the page.
    let openSettings: () -> Void
    var sentence = NSLocalizedString("名前と写真を入れると、この子のページができます。", comment: "")
    /// 避難に備える and 写真を見せる; only with no cat.
    var householdTools = true
    /// The add page after the cats: VoiceOver's 「前の子」 back to the last cat.
    var previous: (() -> Void)? = nil
    let add: () -> Void

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 22) {
                VStack(spacing: 14) {
                    Image("Nowa-sit-up")
                        .resizable()
                        .scaledToFit()
                        .frame(height: max(min(metrics.heroHeight * 0.38, 150), 80))
                        .padding(22)
                        // のわ is black: a pale round keeps the shape in dark mode.
                        .background(Color(red: 0.96, green: 0.94, blue: 0.90), in: Circle())
                        .accessibilityHidden(true)
                    Text(sentence)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityActions { backAction }
                    Button(action: add) {
                        Text("この子を追加").frame(minWidth: 180)
                    }
                    .nekoPrimaryButton()
                    .accessibilityActions { backAction }
                    .accessibilityIdentifier("cat-home-add")
                }
                .padding(.horizontal, 24)
                .padding(.top, metrics.topInset + 44)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, minHeight: metrics.heroHeight)
                .background(Color(.secondarySystemGroupedBackground))
                if householdTools {
                    CatHomeToolBar(cat: nil, toolsShown: CatHomeTool.household, width: metrics.width,
                                   vetUnfinished: false, searching: false, showcase: tools.showcase)
                        .padding(.horizontal, 16)
                }
                WebRecordButton()
            }
            .padding(.bottom, 24)
            .overlay(alignment: .top) { CatHomeSettingsBar(open: openSettings).padding(.top, metrics.topInset) }
        }
        .scrollIndicators(.hidden)
        // 11/14: a page that fits the screen does not move up and down at
        // all, so a slightly slanted swipe between cats stays sideways; a
        // taller page (iPhone SE, large text, 迷子) still scrolls.
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder private var backAction: some View {
        if let previous { Button(CatHomePageAccess.previous, action: previous) }
    }
}

private struct CatHomePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}
