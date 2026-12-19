import SwiftUI
import PhotosUI
import UIKit

struct CareHandoffView: View {
    var profiles: [CatProfilePresentation]
    var unregisteredPhotos: [PhotoPresentation]
    @ObservedObject var store: CareHandoffStore = .shared
    @ObservedObject var reuseStore: EvacuationStore = .shared
    /// Opened from a cat's page on the 「この子」 tab: that cat's memo, with
    /// no cat menu in the bar (お願いする猫 still adds others to the memo).
    /// Nil (restored tools, links, tests): the last cat, as before.
    var fixedCatKey: String? = nil
    @AppStorage("careHandoff.lastCat.v1") private var lastCatID = ""
    @AppStorage(CatFarewell.key) private var farewellJSON = ""
    @State private var selectedCatID: UUID?
    @State private var couldNotOpen = false
    @State private var countedOpen = false
    @Environment(\.membershipActions) private var actionAccess

    /// The cats in the row: profiles, this tool's cats without a profile, and
    /// cats written in 避難に備える that can be copied here.
    private var stripCats: [ToolStripCat] {
        let guests = store.plan.cats.filter { cat in !profiles.contains { $0.identifier == cat.profileID } }
        return profiles.map { ToolStripCat(id: $0.identifier, name: $0.displayName, profile: $0,
                                           accessibilityIdentifier: "tool-profile-\($0.identifier)") }
            + guests.map { ToolStripCat(id: $0.id.uuidString, name: $0.displayName, profile: nil,
                                        accessibilityIdentifier: "care-cat-\($0.id.uuidString)") }
            + availableSavedCats.map { ToolStripCat(id: "saved-" + $0.id.uuidString, name: $0.displayName, profile: nil,
                                                    accessibilityIdentifier: "care-saved-\($0.id.uuidString)") }
    }

    /// The page's cat as this tool lists it: a profile, a memo of a cat
    /// without one (same household cat), or one written in 避難に備える.
    private var fixedStripCat: ToolStripCat? {
        guard let key = fixedCatKey?.uppercased() else { return nil }
        if let cat = stripCats.first(where: { $0.id.uppercased() == key }) { return cat }
        func identity(_ profileID: String?, _ tool: UUID?, _ id: UUID) -> String {
            (profileID ?? (tool ?? id).uuidString).uppercased()
        }
        if let memo = store.plan.cats.first(where: { identity($0.profileID, $0.toolCatID, $0.id) == key }),
           let cat = stripCats.first(where: { $0.id == memo.id.uuidString }) { return cat }
        if let saved = availableSavedCats.first(where: { identity($0.profileID, $0.toolCatID, $0.id) == key }) {
            return stripCats.first { $0.id == "saved-" + saved.id.uuidString }
        }
        return nil
    }

    private var selectedStripID: String? {
        guard let selectedCatID, let cat = store.plan.cats.first(where: { $0.id == selectedCatID }) else { return nil }
        if let profileID = cat.profileID, profiles.contains(where: { $0.identifier == profileID }) { return profileID }
        return cat.id.uuidString
    }

    var body: some View {
        Group {
            if let error = store.loadError {
                ContentUnavailableView {
                    Label("お世話メモを開けません", systemImage: "exclamationmark.folder")
                } description: { Text(error) } actions: { Button("もう一度読み込む") { store.reload() } }
            } else if stripCats.isEmpty {
                // No cat yet: add one here.
                List {
                    ToolCatPicker(profiles: profiles, select: { select(profileID: $0.identifier, name: $0.displayName) }, purpose: NSLocalizedString("猫を追加すると、預ける人に渡すメモを作れます。", comment: "")) {}
                    CareHandoffDetachedPhotos(store: store)
                }
                    .safeAreaInset(edge: .bottom) { CareSaveNotice(store: store) }
            } else if let id = selectedCatID, store.plan.cats.contains(where: { $0.id == id }) {
                // The chosen cat's memo; the cat menu in the bar switches it in
                // place (11/12: no row of faces on this tool). A new cat is a new
                // page, so what was chosen for one memo never carries over.
                editor(id).id(id)
            } else {
                List {
                    if couldNotOpen && store.isFullOfCats {
                        LimitNote(AppLimitCopy.catsInTool)
                    } else if couldNotOpen {
                        Text("お世話メモを作れませんでした。上の猫をもう一度押してください。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        // No memo open, e.g. right after one was deleted (11/7).
                        Section {
                            Text("お世話メモはありません。").foregroundStyle(.secondary)
                            ForEach(openableCats.count == 1 ? openableCats : []) { cat in
                                Button(String(format: NSLocalizedString("%@のお世話メモを作る", comment: ""), "\(cat.name)")) { select(cat) }
                                    .accessibilityIdentifier("care-create-\(cat.id)")
                            }
                        }
                    }
                    CareHandoffDetachedPhotos(store: store)
                }
                .safeAreaInset(edge: .bottom) { CareSaveNotice(store: store) }
            }
        }
        .navigationTitle("預けるとき").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { catMenu }
        }
        .familyNotebookToolSync()
        .task {
            // Usage (11/7): once per opening, not again after a pushed screen.
            if !countedOpen { countedOpen = true; UsageCounter.shared.count(.toolCareHandoff) }
            store.retryPhotoCleanup()
            guard selectedCatID == nil, store.loadError == nil else { return }
            if let fixed = fixedStripCat { select(fixed) } else { openFirst() }
        }
        // The first cat, added from 「猫を追加」, opens at once (11/7).
        .onChange(of: profiles.map(\.identifier)) { old, _ in
            guard old.isEmpty, selectedCatID == nil, store.loadError == nil,
                  let added = openableCats.first(where: { $0.profile != nil }) else { return }
            select(added)
        }
    }

    /// 11/12: the cat switcher is the small menu in the bar every row-list
    /// tool uses, here too while no memo is open. It stays away with one cat.
    @ViewBuilder private var catMenu: some View {
        // Opened for one cat from its page: the cat is chosen there.
        if store.loadError == nil, !stripCats.isEmpty, fixedStripCat == nil {
            ToolCatMenu(cats: stripCats, selectedID: selectedStripID, title: menuName,
                        identifier: "care-cat-menu") { select($0) }
        }
    }

    private var menuName: String {
        stripCats.first { $0.id == selectedStripID }?.name ?? NSLocalizedString("猫を選ぶ", comment: "")
    }

    /// True when the bar has no cat menu (one cat to choose from), so the
    /// page names the cat itself, as 病院で見せる does.
    private var menuHidden: Bool {
        if fixedStripCat != nil { return true }
        let selected = selectedStripID
        return stripCats.filter { $0.id == selected || !$0.isDeparted(farewellJSON) }.count < 2
    }

    /// Value of lastCatID after a memo is deleted: reopening then opens only a
    /// memo that is still there, never makes the deleted one again (11/7).
    private static let afterDelete = "deleted"

    /// The cats a tool may open by itself: not one whose farewell day is recorded.
    private var openableCats: [ToolStripCat] {
        stripCats.filter { !$0.isDeparted(farewellJSON) }
    }

    /// Opens the last cat, or the first. Right after a delete, only a cat
    /// whose memo already exists, so nothing is made without a tap.
    private func openFirst() {
        let cats = openableCats
        if lastCatID == Self.afterDelete {
            let existing = cats.first { cat in
                if let profile = cat.profile { return store.plan.cats.contains { $0.profileID == profile.identifier } }
                return !cat.id.hasPrefix("saved-")
            }
            if let existing { select(existing) }
            return
        }
        guard let first = cats.first(where: { $0.id == lastCatID }) ?? cats.first else { return }
        select(first)
    }

    /// Opens the cat in place: its memo, made now if this is the first time.
    private func select(_ cat: ToolStripCat) {
        couldNotOpen = false
        if let profile = cat.profile {
            select(profileID: profile.identifier, name: profile.displayName)
            return
        }
        if cat.id.hasPrefix("saved-"), let sourceID = UUID(uuidString: String(cat.id.dropFirst(6))) {
            addCat(sourceCatID: sourceID)
        } else if let id = UUID(uuidString: cat.id) {
            selectedCatID = id
        }
        lastCatID = cat.id
    }
    private func select(profileID: String, name: String) {
        couldNotOpen = false
        let matches = store.plan.cats.filter { $0.profileID == profileID }
        if let cat = matches.max(by: { $0.updatedAt < $1.updatedAt }) {
            if cat.name != name { store.editCat(cat.id) { $0.name = name } }
            selectedCatID = cat.id
        } else {
            addCat(profileID: profileID, name: name)
        }
        lastCatID = profileID
    }
    private func addCat(profileID: String? = nil, name: String = "", sourceCatID: UUID? = nil) {
        // 預けるときは無料のツール（ADR-027）。nil は重複や保存エラーで、
        // そのときは store の案内がそのまま表示される。
        if let id = store.addCat(profileID: profileID, name: name, using: reuseStore,
            sourceCatID: sourceCatID, access: actionAccess) {
            selectedCatID = id
        } else {
            couldNotOpen = true
        }
    }
    private var availableSavedCats: [EvacuationCat] {
        guard reuseStore.loadError == nil, reuseStore.saveError == nil else { return [] }
        return reuseStore.plan.cats.filter { source in
            !store.plan.cats.contains { target in
                (source.profileID != nil && target.profileID == source.profileID)
                    || (target.toolCatID ?? target.id) == (source.toolCatID ?? source.id)
            } && !profiles.contains { $0.identifier == source.profileID }
        }
    }
    private func editor(_ id: UUID) -> some View {
        let profileID = store.plan.cats.first(where: { $0.id == id })?.profileID
        let own = profiles.first(where: { $0.identifier == profileID })?.confirmedPhotos ?? []
        var seen = Set<String>()
        let other = (profiles.flatMap { $0.confirmedPhotos + $0.manualCandidatePhotos }
            + unregisteredPhotos.map { CatProfilePhotoPresentation(localIdentifier: $0.localIdentifier,
                creationDate: $0.creationDate, catBoundingBox: $0.catBoundingBox) })
            .filter { seen.insert($0.localIdentifier).inserted }
        return CareCatEditor(id: id, ownPhotos: own, otherPhotos: other, store: store, reuseStore: reuseStore,
                             profiles: profiles,
                             showsName: ToolCatNameHeader.showsName(catCount: profiles.count, menuInBar: !menuHidden),
                             onDeleted: {
                                 // Stay here: the next memo, or none (11/7: it left the tool).
                                 lastCatID = Self.afterDelete
                                 selectedCatID = nil
                                 openFirst()
                             })
    }
}

private struct CareSaveNotice: View {
    @ObservedObject var store: CareHandoffStore
    var body: some View {
        if let error = store.saveError {
            VStack(spacing: 8) {
                Text(error).font(.footnote).foregroundStyle(.red)
                Button("もう一度保存する") { store.retrySave() }
            }.padding().frame(maxWidth: .infinity).background(.regularMaterial)
                .accessibilityIdentifier("care-save-error")
        }
        // 11/8: a photo copy left behind is removed again in the background
        // (CareHandoffStore.retryPhotoCleanup), not shown as a task here.
    }
}

private struct CareField: View {
    let label: String
    let example: String
    let identifier: String
    @Binding var text: String
    var limit = 4000
    var isPrefilled = false
    /// Off when the step's heading already says the same words (11/8 型).
    var showsLabel = true
    /// The pushed page's field, given the cursor once the page has slid in (11/12).
    var focus: FocusState<Bool>.Binding? = nil
    /// The field's height in lines: a page of one long text starts at three,
    /// so it does not look empty (11/12, round 2).
    var lines: ClosedRange<Int> = 1...8
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsLabel || isPrefilled {
                HStack {
                    if showsLabel { Text(label).font(.subheadline.weight(.medium)) }
                    if isPrefilled { Text("前に入れた内容").font(.caption).foregroundStyle(.secondary) }
                }
            }
            input
        }.padding(.vertical, 4)
    }
    @ViewBuilder private var input: some View {
        let field = TextField(example, text: Binding(get: { text }, set: { text = String($0.prefix(limit)) }), axis: .vertical)
            .lineLimit(lines).frame(minHeight: 36)
            .foregroundStyle(Color.primary)
            .accessibilityLabel(label).accessibilityIdentifier(identifier)
        if let focus { field.focused(focus) } else { field }
    }
}

/// 11/12: one page as a list of rows, as in 設定 (the shape 病院で見せる has):
/// the cat's rows and 「今回のお願い」 as rows that each open their own page,
/// 「この子のこと」, then the notes; the memo is made from here in one step.
/// What was the second page (期間とお願い・家の中のこと・お願いする猫・載せるもの)
/// is part of this page, and its choices live here, for this memo only.
private struct CareCatEditor: View {
    let id: UUID
    let ownPhotos: [CatProfilePhotoPresentation]
    let otherPhotos: [CatProfilePhotoPresentation]
    @ObservedObject var store: CareHandoffStore
    @ObservedObject var reuseStore: EvacuationStore
    var profiles: [CatProfilePresentation] = []
    /// The cat's name at the top: two or more cats, and no cat menu in the
    /// bar to name it (11/22, ToolCatNameHeader.showsName).
    var showsName = false
    /// Set when the memo is the tool's page: it stays after a delete.
    var onDeleted: (() -> Void)? = nil
    /// Redraws when 「この子のこと」 changes, for example after 「この子のことを直す」.
    @ObservedObject private var catCare = CatCareStore.shared
    @Environment(\.membershipActions) private var actionAccess
    @AppStorage(CatFarewell.key) private var farewellJSON = ""
    @State private var deleteRequested = false
    @State private var refreshedCandidates = false
    /// What goes on this memo: kept for this hand-off only, never saved, as
    /// on the page it came from (the plan keeps only the last toggles).
    @State private var disclosure = CareHandoffDisclosure()
    @State private var initialized = false
    @State private var preview: CarePreview?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    private var cat: CareCat? { store.plan.cats.first { $0.id == id } }
    private func text(_ key: WritableKeyPath<CareCat, String>) -> Binding<String> {
        Binding(get: { cat?[keyPath: key] ?? "" }, set: { new in store.editCat(id) { $0[keyPath: key] = new } })
    }
    private func mealText(_ mealID: UUID, _ key: WritableKeyPath<CareMeal, String>) -> Binding<String> {
        Binding(get: { cat?.meals.first(where: { $0.id == mealID })?[keyPath: key] ?? "" }, set: { new in
            store.editCat(id) { cat in
                if let index = cat.meals.firstIndex(where: { $0.id == mealID }) { cat.meals[index][keyPath: key] = new }
            }
        })
    }
    /// Common signs to call about. The owner picks; nothing is judged here.
    static let callWhenChoices = [NSLocalizedString("丸1日ごはんを食べない", comment: ""), NSLocalizedString("何度も吐く", comment: ""), NSLocalizedString("おしっこが出ていない", comment: ""),
                                  NSLocalizedString("隠れて出てこない", comment: ""), NSLocalizedString("ぐったりしている", comment: ""), NSLocalizedString("けがをした", comment: ""), NSLocalizedString("外に出てしまった", comment: "")]

    private func subject(_ cat: CareCat) -> CatCareSubject {
        profiles.first(where: { $0.identifier == cat.profileID }).map(CatCareSubject.profile)
            ?? .toolCat(id: cat.toolCatID ?? cat.id, name: cat.name)
    }

    /// The memo's photo (11/9): the face photo of 「この子のこと」, chosen there
    /// only. Off for this memo after 「このメモには載せない」.
    private func memoPhoto(_ cat: CareCat) -> URL? {
        guard cat.photoRemoved != true else { return nil }
        let care = CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
        return CatCareSummary.identifyingPhotoURL(care, .face, legacy: store.imageURL(cat.photoName))
    }

    /// Everyday care and health, from 「この子のこと」 only: one place for each
    /// cat, so a second copy here can never disagree with it.
    @ViewBuilder private func catCareSection(_ cat: CareCat) -> some View {
        let care = CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
        let health = CatCareSummary.careHandoffHealthLines(care, legacy: cat)
        // 11/8: the cat's own vet is shown here; the household contacts are
        // shown once, in 「載せるもの」.
        let vet = CareHandoffDisclosure.vetFields(plan: store.plan, household: catCare.state?.household, record: care)
        let catSubject = subject(cat)
        // 11/8: no footer; what goes on the memo is chosen in 「載せるもの」.
        ToolCatCareSection(title: NSLocalizedString("この子のこと", comment: ""),
                           lines: CatCareSummary.careHandoffLines(care, legacy: cat) + health + vet, subject: catSubject,
                           identifier: "care-cat-care-fields", editIdentifier: "care-open-cat-care", profiles: profiles,
                           folded: true)
    }

    static func isFilled(_ text: String?) -> Bool {
        !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // The body is split in parts so the type checker stays fast.
    var body: some View {
        lifecycle(page)
    }
    private var page: some View {
        Form { formContent }
            .toolPageSpacing()
            .navigationTitle(NekoDisplayLocale.usesEnglish ? Text("お世話メモ") : Text("預けるとき"))
            .navigationBarTitleDisplayMode(.inline)
            .announcesWhenShown(error)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    OutputPreferencesLink(iconOnly: true)
                }
                ToolbarItem(placement: .topBarTrailing) { moreMenu }
            }
            .toolBottomBar { bottomBar }
    }
    private func lifecycle<Page: View>(_ page: Page) -> some View {
        page
            .task {
                // Once per page: coming back from a row's page reads nothing again.
                if !initialized {
                    CatCareStore.shared.importFromTools()
                    CatCareStore.shared.importBirthdays(profiles)
                    // After the import, so what 「この子のこと」 has decides the toggles.
                    initialize()
                }
                guard !refreshedCandidates else { return }
                refreshedCandidates = true
                await Self.fillFromCatCare(id, store: store, reuseStore: reuseStore, profiles: profiles)
            }
            .confirmationDialog("この子のお世話メモを削除しますか？", isPresented: $deleteRequested, titleVisibility: .visible) {
                Button("お世話メモを削除", role: .destructive) {
                    if store.update({ $0.cats.removeAll { $0.id == id } }) {
                        if let onDeleted { onDeleted() } else { dismiss() }
                    }
                }
            } message: { Text("この子のお世話メモだけを削除します。元に戻せません。") }
            .navigationDestination(item: $preview) { item in
                CareDisplayView(record: item.record) {
                    store.recordMade(health: item.record.includesHealth, contacts: item.record.includesContacts,
                                     household: item.record.householdRequest)
                }
            }
    }
    /// 11/12: delete is not part of writing the memo; it sits in 「…」.
    private var moreMenu: some View {
        ToolMoreMenu(destructiveTitle: NSLocalizedString("このお世話メモを削除", comment: ""), itemIdentifier: "care-delete",
                     menuIdentifier: "care-more-menu") { deleteRequested = true }
            .disabled(cat == nil)
    }
    /// The one way forward: the button has the name of what it makes (11/8 型).
    private var bottomBar: some View {
        ToolMakeBar(missing: initialized && disclosure.catIDs.isEmpty ? [NSLocalizedString("お願いする猫", comment: "")] : [],
                    top: { CareSaveNotice(store: store) }) {
            Button { makeMemo() } label: {
                Label("お世話メモを作る", systemImage: "doc.text").frame(maxWidth: .infinity)
            }
            .disabled(!initialized || disclosure.catIDs.isEmpty || store.saveError != nil)
            .accessibilityIdentifier("care-preview-open")
        }
    }
    private func makeMemo() {
        // Only the cats still here: the page stays open longer than the
        // second page did, and a family change can take a memo away.
        var chosen = disclosure
        chosen.catIDs.formIntersection(store.plan.cats.map(\.id))
        do { preview = CarePreview(record: try NekoOutput.report { try store.shareRecord(chosen) }); error = nil }
        catch { self.error = (error as? CareHandoffError)?.errorDescription ?? NSLocalizedString("表示できませんでした。もう一度お試しください。", comment: "") }
    }

    @ViewBuilder private var formContent: some View {
        if let cat {
            headerSection(cat)
            aboutSection(cat)
            requestSection
            catCareSection(cat)
            errorSection
            footnoteSection(cat)
        }
        CareHandoffDetachedPhotos(store: store)
    }
    /// 11/22: the cat's name only where it tells cats apart; the title says
    /// what the page makes.
    private func headerSection(_ cat: CareCat) -> some View {
        ToolCatNameHeader(name: showsName ? profiles.first(where: { $0.identifier == cat.profileID })?.displayName : nil)
    }
    @ViewBuilder private var errorSection: some View {
        if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) } }
    }
    /// Notes last, as a quiet footnote on the page ground (11/12).
    @ViewBuilder private func footnoteSection(_ cat: CareCat) -> some View {
        if cat.familyDetached == true {
            Section {
                ToolImportantInformation(text: NSLocalizedString("このメモは、家族の手帳には入っていません。", comment: ""))
                    .quietRow()
            }
        }
    }
}

// MARK: Rows (11/12)

extension CareCatEditor {
    /// A row's value: the first written text's first words on one line.
    private static func firstWords(_ texts: [String]) -> String? {
        guard let first = texts.first(where: { isFilled($0) }) else { return nil }
        return String(first.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(60))
    }
    private func textRow(_ title: String, _ systemImage: String, _ texts: [String]) -> ToolValueRow {
        let words = Self.firstWords(texts)
        return ToolValueRow(title: title, systemImage: systemImage, value: words ?? ToolEmptyValue.unwritten,
                            filled: words != nil)
    }

    /// The name (a cat without a profile), the photo, what to say first, when
    /// to call. 11/22: no heading; it read 「この子について」 right above the
    /// row 「この子のこと」, two names for the same cat's things.
    private func aboutSection(_ cat: CareCat) -> some View {
        Section {
            if !profiles.contains(where: { $0.identifier == cat.profileID }) {
                NavigationLink { namePage } label: { textRow(NSLocalizedString("名前", comment: ""), "textformat", [cat.name]) }
                    .accessibilityIdentifier("care-row-name")
            }
            NavigationLink { photoPage } label: { photoLabel(cat) }
                .accessibilityIdentifier("care-row-photo")
            NavigationLink { importantPage } label: {
                textRow(NSLocalizedString("まず伝えたいこと", comment: ""), "exclamationmark.bubble", [cat.important])
            }
            .accessibilityIdentifier("care-row-important")
            NavigationLink { callWhenPage } label: {
                textRow(NSLocalizedString("こんなときは連絡を", comment: ""), "phone", [cat.callWhen ?? ""])
            }
            .accessibilityIdentifier("care-row-call-when")
        }
    }
    /// 「載せる」 with the photo, 「載せない」 after 「このメモには載せない」,
    /// 「なし」 when 「この子のこと」 has no face photo yet.
    private func photoLabel(_ cat: CareCat) -> ToolValueRow {
        let value = cat.photoRemoved == true ? NSLocalizedString("載せない", comment: "") : (memoPhoto(cat) != nil ? NSLocalizedString("載せる", comment: "") : ToolEmptyValue.none)
        return ToolValueRow(title: NSLocalizedString("写真", comment: ""), systemImage: "photo", value: value, filled: value != ToolEmptyValue.none)
    }

    /// 「今回のお願い」: what this trip needs, once for every cat.
    private var requestSection: some View {
        Section {
            NavigationLink { requestPage } label: { requestLabel }
                .accessibilityIdentifier("care-row-request")
            NavigationLink { housePage } label: { houseLabel }
                .accessibilityIdentifier("care-row-house")
            NavigationLink { catsPage } label: { catsLabel }
                .accessibilityIdentifier("care-row-cats")
            NavigationLink { includePage } label: { includeLabel }
                .accessibilityIdentifier("care-row-include")
        } header: {
            Text("今回のお願い")
        }
    }
    private var requestLabel: ToolValueRow {
        let chosen = disclosure.catIDs
        let plan = store.plan
        let groups = plan.requestGroups(chosen: chosen)
        if groups.count > 1 {
            return textRow(NSLocalizedString("期間とお願い", comment: ""), "calendar", groups.map { group in
                let period = plan.requestText(\.period, \.period, chosen: group.ids)
                return [group.label, period].filter { !$0.isEmpty }.joined(separator: "  ")
            })
        }
        return textRow(NSLocalizedString("期間とお願い", comment: ""), "calendar", [plan.requestText(\.period, \.period, chosen: chosen),
                                                  plan.requestText(\.recipient, \.recipient, chosen: chosen),
                                                  plan.requestText(\.request, \.request, chosen: chosen)])
    }
    private var houseLabel: ToolValueRow {
        textRow(NSLocalizedString("家の中のこと", comment: ""), "house", CareHandoffDisclosure.houseFields(plan: store.plan).map(\.1))
    }
    /// 11/12 (round 2): every chosen cat by name, 「ミケ・ソラ」, so the row
    /// reads as the cats this memo is for (several at once), not as a second
    /// way to switch the cat the page shows (the menu in the bar does that).
    private var catsLabel: ToolValueRow {
        let chosen = store.plan.cats.filter { disclosure.catIDs.contains($0.id) }
        let value = chosen.isEmpty ? ToolEmptyValue.none : chosen.map(\.displayName).joined(separator: NSLocalizedString("・", comment: ""))
        return ToolValueRow(title: NSLocalizedString("お願いする猫", comment: ""), systemImage: "cat", value: value, filled: !chosen.isEmpty)
    }
    private var includeLabel: ToolValueRow {
        let value: String
        switch (disclosure.health, disclosure.contacts) {
        case (true, true): value = NSLocalizedString("薬・連絡先を載せる", comment: "")
        case (true, false): value = NSLocalizedString("薬を載せる", comment: "")
        case (false, true): value = NSLocalizedString("連絡先を載せる", comment: "")
        case (false, false): value = NSLocalizedString("載せない", comment: "")
        }
        return ToolValueRow(title: NSLocalizedString("載せるもの", comment: ""), systemImage: "checklist", value: value,
                            filled: disclosure.health || disclosure.contacts)
    }
}

// MARK: Pages each row opens (11/12)
//
// The same bindings, limits and examples as before; each field writes to the
// store as it is typed, so leaving a page has nothing left to save.

extension CareCatEditor {
    private func pushed<Content: View>(_ title: String, focuses: Bool = false,
                                       @ViewBuilder content: @escaping (FocusState<Bool>.Binding) -> Content) -> some View {
        ToolPushedPage(title: title, focusesField: focuses, content: content)
    }

    private var namePage: some View {
        pushed(NSLocalizedString("名前", comment: ""), focuses: true) { focus in
            Section {
                CareField(label: NSLocalizedString("猫の名前", comment: ""), example: NSLocalizedString("例：むぎ", comment: ""), identifier: "care-cat-name", text: text(\.name), limit: 80,
                          isPrefilled: cat?.prefilledFields?.contains("name") == true, focus: focus)
            }
        }
    }

    private var photoPage: some View {
        pushed(NSLocalizedString("写真", comment: "")) { _ in
            if let cat { photoRows(cat) }
        }
    }
    @ViewBuilder private func photoRows(_ cat: CareCat) -> some View {
        Section {
            // 11/9: chosen in 「この子のこと」 only; shown here.
            let photo = memoPhoto(cat)
            ToolIdentifyingPhotos(faceFile: photo, bodyFile: nil, subject: subject(cat), profiles: profiles,
                                  showsBody: false, identifier: "care-photo-open")
            if cat.photoRemoved == true {
                Button("このメモにも写真を載せる") { store.editCat(id) { $0.photoRemoved = nil } }
                    .font(.footnote)
                    .accessibilityIdentifier("care-photo-include")
            } else if photo != nil {
                // Only this memo; the photo stays in 「この子のこと」.
                Button("このメモには載せない") { store.editCat(id) { $0.photoRemoved = true } }
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("care-photo-actions")
            }
        }
    }

    private var importantPage: some View {
        pushed(NSLocalizedString("まず伝えたいこと", comment: ""), focuses: true) { focus in
            Section {
                CareField(label: NSLocalizedString("まず伝えたいこと", comment: ""), example: NSLocalizedString("例：玄関を開ける前に、猫が別の部屋にいるか確認", comment: ""), identifier: "care-important", text: text(\.important),
                          showsLabel: false, focus: focus, lines: 3...8)
            }
        }
    }

    private var callWhenPage: some View {
        pushed(NSLocalizedString("こんなときは連絡を", comment: ""), focuses: true) { focus in
            Section {
                CareField(label: NSLocalizedString("こんなときは連絡を", comment: ""), example: NSLocalizedString("例：丸1日ごはんを食べない、何度も吐く、トイレに行ってもおしっこが出ない", comment: ""),
                          identifier: "care-call-when",
                          text: Binding(get: { self.cat?.callWhen ?? "" }, set: { new in
                              store.editCat(id) { $0.callWhen = new.isEmpty ? nil : new }
                          }), showsLabel: false, focus: focus, lines: 3...8)
                callWhenChips
            }
        }
    }
    private var callWhenChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.callWhenChoices, id: \.self) { choice in
                    let current = cat?.callWhen ?? ""
                    Button(choice) {
                        store.editCat(id) { $0.callWhen = current.isEmpty ? choice : current + "、" + choice }
                    }
                    .buttonStyle(.bordered).font(.footnote)
                    .disabled(current.contains(choice))
                }
            }
        }
        .accessibilityIdentifier("care-call-when-choices")
    }

    private func request(_ key: WritableKeyPath<CareHandoffContext, String>,
                         _ planKey: WritableKeyPath<CareHandoffPlan, String>,
                         group: CareHandoffPlan.RequestGroup) -> Binding<String> {
        let chosen = group.ids
        return Binding(get: { store.plan.requestText(key, planKey, chosen: chosen) },
                       set: { new in store.update { $0.setRequestText(new, key, planKey, chosen: chosen) } })
    }
    private var requestPage: some View {
        pushed(NSLocalizedString("期間とお願い", comment: ""), focuses: true) { focus in
            let groups = store.plan.requestGroups(chosen: disclosure.catIDs)
            if groups.isEmpty { Text("先にお願いする猫を選んでください。") }
            ForEach(groups) { group in
                let suffix = groups.count > 1 ? "-\(group.id.uuidString)" : ""
                Section {
                    CareField(label: NSLocalizedString("お願いする相手", comment: ""), example: NSLocalizedString("例：お母さん", comment: ""), identifier: "care-recipient" + suffix,
                              text: request(\.recipient, \.recipient, group: group), focus: group.id == groups.first?.id ? focus : nil)
                    CareField(label: NSLocalizedString("期間", comment: ""), example: NSLocalizedString("例：10月5日 夜〜10月7日 朝", comment: ""), identifier: "care-period" + suffix,
                              text: request(\.period, \.period, group: group))
                    CareField(label: NSLocalizedString("ほかにお願いしたいこと", comment: ""), example: NSLocalizedString("例：お世話が終わったら写真を1枚送ってください", comment: ""), identifier: "care-request" + suffix,
                              text: request(\.request, \.request, group: group))
                } header: {
                    if groups.count > 1 { Text(verbatim: group.label).textCase(nil) }
                }
            }
        }
    }

    /// Round 2 (11/8): 「家の中のこと」, once for the household.
    private func house(_ key: WritableKeyPath<CareHandoffPlan, String?>) -> Binding<String> {
        Binding(get: { store.plan[keyPath: key] ?? "" },
                set: { new in store.update { $0[keyPath: key] = new.isEmpty ? nil : new } })
    }
    private var housePage: some View {
        pushed(NSLocalizedString("家の中のこと", comment: ""), focuses: true) { focus in
            // Round 2 (11/8): the house, once for every cat. No address or keys.
            Section {
                CareField(label: NSLocalizedString("フードと砂の置き場所", comment: ""), example: NSLocalizedString("例：洗面所の棚の下", comment: ""), identifier: "care-house-food",
                          text: house(\.houseFoodPlace), limit: 1000, focus: focus)
                CareField(label: NSLocalizedString("キャリーの場所", comment: ""), example: NSLocalizedString("例：玄関の物入れ", comment: ""), identifier: "care-house-carrier",
                          text: house(\.houseCarrierPlace), limit: 1000)
                CareField(label: NSLocalizedString("隠れる場所", comment: ""), example: NSLocalizedString("例：ベッドの下、押し入れの奥", comment: ""), identifier: "care-house-hiding",
                          text: house(\.houseHidingPlace), limit: 1000)
                CareField(label: NSLocalizedString("ほかに", comment: ""), example: String(format: NSLocalizedString("例：エアコンは%@のままにしてください", comment: ""), ReportUnits.temperature == "°F" ? "81°F" : "27°C"), identifier: "care-house-other",
                          text: house(\.houseOther), limit: 2000)
            } footer: { ToolImportantInformation(text: NSLocalizedString("住所や鍵の番号は、別の方法で伝えてください。", comment: "")) }
        }
    }

    private var catsPage: some View {
        pushed(NSLocalizedString("お願いする猫", comment: "")) { _ in
            Section {
                ForEach(cats) { cat in catChoice(cat) }
                // A cat with a profile but no memo yet; a tap makes it and chooses it.
                ForEach(profilesWithoutMemo, id: \.identifier) { profile in profileChoice(profile) }
            }
            errorSection
        }
    }
    private func catChoice(_ cat: CareCat) -> some View {
        let selected = disclosure.catIDs.contains(cat.id)
        return Button {
            if selected { disclosure.catIDs.remove(cat.id) } else { disclosure.catIDs.insert(cat.id) }
        } label: {
            HStack {
                Text(cat.displayName).foregroundStyle(.primary)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityValue(selected ? NSLocalizedString("選択済み", comment: "") : NSLocalizedString("未選択", comment: ""))
            .accessibilityIdentifier("care-select-\(cat.id.uuidString)")
    }
    private func profileChoice(_ profile: CatProfilePresentation) -> some View {
        Button { choose(profile) } label: {
            HStack {
                Text(profile.displayName).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "circle").foregroundStyle(Color.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(store.saveError != nil)
            .accessibilityValue("未選択")
            .accessibilityIdentifier("care-add-profile-\(profile.identifier)")
    }

    private var includePage: some View {
        pushed(NSLocalizedString("載せるもの", comment: "")) { _ in
            Section {
                Toggle("薬・持病・アレルギーを載せる", isOn: $disclosure.health).accessibilityIdentifier("care-disclose-health")
                Toggle("連絡先・動物病院を載せる", isOn: $disclosure.contacts).accessibilityIdentifier("care-disclose-contacts")
                // The household contacts, once for every cat; written in 「この子のこと」.
                if disclosure.contacts {
                    ForEach(Array(contacts.enumerated()), id: \.offset) { _, line in
                        LabeledContent(line.0, value: line.1)
                    }
                    .accessibilityIdentifier("care-contacts")
                }
            }
        }
    }
}

// MARK: Which cats and what to include (from the page that made the memo)

extension CareCatEditor {
    /// 11/8: a cat whose farewell day is recorded is not offered.
    private var cats: [CareCat] {
        let days = CatFarewell.days(farewellJSON)
        return store.plan.cats.filter { cat in
            !(cat.profileID.map { days[$0] != nil } ?? false) && days["tool-" + (cat.toolCatID ?? cat.id).uuidString] == nil
        }
    }
    /// Round 2 (11/8): every cat with a profile is offered, not only cats that
    /// already have a memo (347: あめ was missing). Not one whose farewell day is recorded.
    private var profilesWithoutMemo: [CatProfilePresentation] {
        let days = CatFarewell.days(farewellJSON)
        return store.plan.profileIDsWithoutMemo(profiles.map(\.identifier)).compactMap { id in
            days[id] == nil ? profiles.first { $0.identifier == id } : nil
        }
    }
    /// A tap makes the cat's memo from 「この子のこと」, as opening the cat in
    /// the tool does, and chooses it. Nothing is made without a tap.
    private func choose(_ profile: CatProfilePresentation) {
        guard let id = store.addCat(profileID: profile.identifier, name: profile.displayName,
                                    using: reuseStore, access: actionAccess) else {
            // A failed save is shown by CareSaveNotice; say it here only otherwise.
            if store.isFullOfCats { error = AppLimitCopy.catsInTool }
            else if store.saveError == nil { error = String(format: NSLocalizedString("%@のお世話メモを作れませんでした。もう一度押してください。", comment: ""), "\(profile.displayName)") }
            return
        }
        disclosure.catIDs.insert(id); error = nil
        Task {
            CatCareStore.shared.importFromTools()
            CatCareStore.shared.importBirthdays(profiles)
            await CareCatEditor.fillFromCatCare(id, store: store, reuseStore: reuseStore, profiles: profiles)
        }
    }
    private func record(_ cat: CareCat) -> CatCareRecord? {
        CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
    }
    private func vet(_ cat: CareCat) -> [(String, String)] {
        CareHandoffDisclosure.vetFields(plan: store.plan, household: catCare.state?.household, record: record(cat))
    }
    private var contacts: [(String, String)] {
        CareHandoffDisclosure.contactFields(plan: store.plan, household: catCare.state?.household)
    }
    /// Once per page, as the second page did each time it opened.
    private func initialize() {
        guard !initialized else { return }
        initialized = true
        // 11/8: an old trip's period and request start empty.
        store.clearStaleRequest()
        // Every cat to begin with; the owner takes out the ones not going.
        disclosure.catIDs = Set(cats.map(\.id))
        if disclosure.catIDs.isEmpty, store.plan.cats.contains(where: { $0.id == id }) {
            disclosure.catIDs = [id]
        }
        // On when something is written, unless the last memo left it out.
        let chosen = cats.filter { disclosure.catIDs.contains($0.id) }
        let healthWritten = chosen.contains { cat in
            !CareHandoffDisclosure.written(CatCareSummary.careHandoffHealthLines(record(cat), legacy: cat)).isEmpty
        }
        let contactsWritten = !contacts.isEmpty || chosen.contains { !vet($0).isEmpty }
        disclosure.health = healthWritten && (store.plan.includesHealth ?? true)
        disclosure.contacts = contactsWritten && (store.plan.includesContacts ?? true)
    }
}

extension CareCatEditor {
    /// What opening a memo does first, once: the text from 避難に備える, and a
    /// face photo for 「この子のこと」 when it has none. Round 2: also for a cat
    /// chosen in 「お願いする猫」. A failed refresh keeps what is here (11/8).
    @MainActor
    static func fillFromCatCare(_ id: UUID, store: CareHandoffStore, reuseStore: EvacuationStore,
                                profiles: [CatProfilePresentation]) async {
        try? store.refreshCandidates(id, using: reuseStore)
        await useKeyPhotoForCatCare(id, store: store, profiles: profiles)
    }

    /// 11/8: a memo started with the cat's photo when it had none. Since 11/9
    /// the memo shows 「この子のこと」's face photo, so a cat whose face photo
    /// was never set there (and no tool had one) starts with its key photo
    /// there. Not after 「このメモには載せない」, and never over a choice made there.
    @MainActor
    private static func useKeyPhotoForCatCare(_ id: UUID, store: CareHandoffStore,
                                              profiles: [CatProfilePresentation]) async {
        guard let cat = store.plan.cats.first(where: { $0.id == id }), cat.photoRemoved != true, cat.photoName == nil,
              let profile = profiles.first(where: { $0.identifier == cat.profileID }),
              let identifier = profile.keyPhotoIdentifier ?? profile.coverPhoto?.localIdentifier else { return }
        let catCare = CatCareStore.shared
        func unset() -> Bool {
            let record = CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
            return record == nil || record?.facePhoto == nil
        }
        guard unset(), catCare.canSave,
              let jpeg = try? await PhotoLibraryJPEGExporter().export(localIdentifier: identifier).jpeg,
              let clean = CatCareFormat.cleanJPEG(jpeg), unset(),
              let record = catCare.ensureRecord(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID,
                                                name: profile.displayName),
              let ref = catCare.savePhoto(clean, sourceAssetID: identifier, origin: .photos) else { return }
        catCare.update { state in
            guard let index = state.cats.firstIndex(where: { $0.catID == record.catID }),
                  state.cats[index].facePhoto == nil else { return }
            state.cats[index].setIdentifyingPhoto(.face, ref, editedAt: Date(), editedBy: "import:Profile")
        }
    }
}

private struct CareHandoffDetachedPhotos: View {
    @ObservedObject var store: CareHandoffStore

    var body: some View {
        ForEach(store.plan.detachedPhotos ?? []) { photo in
            DetachedToolPhotoRow(title: NSLocalizedString("写真", comment: ""), load: { try store.photoData(photo.photoName) },
                                 remove: { store.removeDetachedPhoto(photo) })
        }
    }
}

private struct CarePreview: Identifiable, Hashable {
    let id = UUID()
    let record: CareHandoffShareRecord
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct CareDisplayView: View {
    let record: CareHandoffShareRecord
    /// Called once a file is made, so the choices are remembered for next time.
    var onMade: () -> Void = {}
    @State private var export: CareHandoffExporter.Export?
    @State private var retainedDirectory: URL?
    @State private var pdf = false
    @State private var error: String?
    /// True while the memo is being made (11/6).
    @State private var exporting = false
    /// One cat: its name and face photo in the sheet's header. Two or more:
    /// every name in the header, each cat's own part below with its photo.
    private var single: CareHandoffShareRecord.Cat? { record.cats.count == 1 ? record.cats.first : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 11/12: what is left out is said above the sheet, not on it.
                if !record.includesHealth { ToolMemoNotice(text: NSLocalizedString("薬・持病・アレルギーは載せていません", comment: "")) }
                if !record.includesContacts { ToolMemoNotice(text: NSLocalizedString("連絡先・動物病院は載せていません", comment: "")) }
                ToolMemoSheet(kind: record.heading, name: record.cats.map(\.name).joined(separator: NSLocalizedString("・", comment: "")),
                              date: record.createdAt, face: single?.photo, faceLabel: NSLocalizedString("渡す猫の写真", comment: "")) {
                    sheetBody
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.padding(16)
        }.background(NekoPalette.groupedGround)
            .navigationTitle("できあがり").navigationBarTitleDisplayMode(.inline)
            .toolChrome()
            // 11/11: the input pages' bar (full-width, large); each button keeps its own style.
            .toolBarFadeRoom()
            .safeAreaInset(edge: .bottom) {
                ToolMakeBar {
                    ViewThatFits {
                        HStack(spacing: 12) { shareButton(NSLocalizedString("PDFで渡す", comment: ""), pdf: true); shareButton(NSLocalizedString("画像で渡す", comment: ""), pdf: false) }
                        VStack(spacing: 8) { shareButton(NSLocalizedString("PDFで渡す", comment: ""), pdf: true); shareButton(NSLocalizedString("画像で渡す", comment: ""), pdf: false) }
                    }
                }
            }
            .sheet(item: $export, onDismiss: {
                if let retainedDirectory { CareHandoffExporter.remove(retainedDirectory) }
                retainedDirectory = nil
            }) { CareActivitySheet(items: $0.files, text: NekoOutput.report { record.plainText }) }
    }
    @ViewBuilder private var sheetBody: some View {
        if !record.commonFields.isEmpty {
            VStack(alignment: .leading, spacing: 16) { fields(record.commonFields) }
        }
        if single != nil {
            VStack(alignment: .leading, spacing: 16) { fields(record.cats[0].fields) }
        } else {
            ForEach(Array(record.cats.enumerated()), id: \.offset) { offset, cat in
                catPart(cat, rule: offset > 0 || !record.commonFields.isEmpty)
            }
        }
    }
    private func catPart(_ cat: CareHandoffShareRecord.Cat, rule: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if rule { Rectangle().fill(ToolMemoPaper.rule).frame(height: 1) }
            HStack(alignment: .center, spacing: 12) {
                Text(cat.name).font(.title2.bold())
                Spacer(minLength: 0)
                if let photo = cat.photo {
                    ToolMemoPhoto(image: photo, label: NSLocalizedString("渡す猫の写真", comment: ""), aspect: 1).frame(width: 60, height: 60)
                }
            }
            fields(cat.fields)
        }
    }
    private func fields(_ values: [(String, String)]) -> some View {
        ForEach(Array(values.enumerated()), id: \.offset) { _, value in
            ToolMemoField(label: value.0, value: value.1)
        }
    }
    /// PDF is the main way out; the image is the second.
    @ViewBuilder private func shareButton(_ title: String, pdf: Bool) -> some View {
        // 11/8: straight to the share sheet, where the person is chosen.
        let button = Button { self.pdf = pdf; Task { await createExport() } } label: {
            Group {
                if exporting && self.pdf == pdf {
                    WorkingLabel(title: title, workingTitle: NSLocalizedString("作っています…", comment: ""), working: true)
                } else {
                    Label(title, systemImage: pdf ? "doc" : "photo")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(exporting)
        if pdf {
            button.buttonStyle(.borderedProminent).accessibilityIdentifier("care-share-pdf")
        } else {
            button.buttonStyle(.bordered).accessibilityIdentifier("care-share-images")
        }
    }
    private func createExport() async {
        // The file is drawn on the main thread, which stops the screen; give
        // 「作っています…」 a moment to show first, so the press is not silent (11/6).
        exporting = true
        defer { exporting = false }
        try? await Task.sleep(for: .milliseconds(100))
        do {
            let made = try NekoOutput.report { try CareHandoffExporter.create(record, pdf: pdf) }
            retainedDirectory = made.directory; export = made; error = nil
            onMade()
        } catch { self.error = NSLocalizedString("作れませんでした。空き容量やメモの長さを確かめてください。", comment: "") }
    }
}

private struct CareActivitySheet: UIViewControllerRepresentable {
    let items: [URL]
    /// Round 2 (11/8): 「文字で送る」. The memo as text, to paste into LINE.
    var text = ""
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: (items as [Any]) + (text.isEmpty ? [] : [CareMemoText(text)]), applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 11/21: the text goes only where text is what is sent (コピー, メッセージ,
/// メール, which keep the file too). Every other place gets the file alone:
/// an app given both kept only one of them, sometimes not the file.
private final class CareMemoText: NSObject, UIActivityItemSource {
    static let textActivities: Set<UIActivity.ActivityType> = [.copyToPasteboard, .message, .mail]
    let text: String
    init(_ text: String) { self.text = text }
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { text }
    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        guard let activityType, Self.textActivities.contains(activityType) else { return nil }
        return text
    }
}

/// The tool's one safety sentence, shown as it is (11/7: it was folded under
/// 「大事なこと」 and went unread).
struct ToolImportantInformation: View {
    let text: String
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
    }
    /// As a Section's only row: a quiet footnote on the page ground, not a
    /// card of its own (11/12).
    func quietRow() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
    }
}
