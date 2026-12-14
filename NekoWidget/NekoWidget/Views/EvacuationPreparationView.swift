import SwiftUI
import PhotosUI
import UIKit

struct EvacuationPreparationView: View {
    var profiles: [CatProfilePresentation]
    var unregisteredPhotos: [PhotoPresentation]
    @ObservedObject var store: EvacuationStore = .shared
    @ObservedObject var reuseStore: CareHandoffStore = .shared
    /// 見分ける写真 are chosen in 「この子のこと」 (11/9): 「写真なし」 follows it.
    @ObservedObject private var catCare = CatCareStore.shared
    @AppStorage("evacuation-review-reminder-dismissed") private var reminderDismissedAt: Double = 0
    @State private var confirmBook = false
    @State private var book: EvacuationExporter.Export?
    @State private var retainedBookDirectory: URL?
    @State private var bookError: String?
    /// True while the one PDF is being made (11/6).
    @State private var makingBook = false
    @State private var countedOpen = false
    /// 「見直しを始める」 opens the checklist with every check cleared.
    @State private var openPacking = false
    /// A cat's 「見せる」 row opens the show screen directly.
    @State private var showing: EvacuationPreviewItem?
    @State private var showError: String?
    /// 「見直しの時期に知らせる」 (round 2): off until the owner turns it on.
    @AppStorage(EvacuationNotice.settingKey) private var noticeSetting = 0
    @State private var noticesBlocked = false

    var body: some View {
        Group {
            if let error = store.loadError {
                ContentUnavailableView {
                    Label("避難の備えを開けませんでした", systemImage: "exclamationmark.folder")
                } description: { Text(error) } actions: { Button("もう一度読み込む") { store.reload() } }
            } else {
                List {
                    // Round 2 (11/9): the day itself, first, from what is on this iPhone.
                    // 11/22: also the one checklist (「持ち出すもの」 was a second,
                    // almost the same list); its state is at the side: 「3 / 12」
                    // or the nearest 期限, red once past.
                    Section {
                        NavigationLink { EvacuationNowView(profiles: profiles, store: store) } label: {
                            LabeledContent {
                                EvacuationChecklistState(state: packingState)
                            } label: {
                                Label("いま避難する", systemImage: "figure.walk.departure")
                                    .font(.headline).foregroundStyle(Color.red)
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("evacuation-now-open")
                    }
                    Section { OutputPreferencesLink() }
                if showsReviewReminder {
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("半年ごとの見直し").font(.headline)
                                Text("持ち物と行き先を見直す時期です。")
                                    .font(.subheadline)
                            }
                            Button("見直しを始める") { startReview() }
                                .accessibilityIdentifier("evacuation-review-start")
                            Button("閉じる") {
                                reminderDismissedAt = Date().timeIntervalSince1970
                                store.followNotices()
                            }
                        }
                        .accessibilityIdentifier("evacuation-review-reminder")
                    }
                    // 11/12 (round 2): the same rows as every other tool (an icon,
                    // the name, what is there now at the side, a chevron), in
                    // place of numbered two-line steps that looked grayed out.
                    // 11/22: no sentence of what the page makes (the title says
                    // it); 「猫の情報」 is 「この子のこと」, the name every tool uses.
                    Section {
                        NavigationLink {
                            EvacuationCatsView(profiles: profiles, otherPhotos: allPhotos, store: store, reuseStore: reuseStore)
                        } label: {
                            ToolValueRow(title: NSLocalizedString("この子のこと", comment: ""), systemImage: "cat", value: catsState,
                                         filled: !livingCats.isEmpty)
                        }
                        .accessibilityIdentifier("evacuation-cats-open")
                        NavigationLink { EvacuationDestinationsView(profiles: profiles, store: store) } label: {
                            ToolValueRow(title: NSLocalizedString("行き先と連絡先", comment: ""), systemImage: "mappin.and.ellipse", value: destinationsState,
                                         filled: !store.plan.destinations.isEmpty)
                        }
                        .accessibilityIdentifier("evacuation-destinations-open")
                    }
                    if !livingCats.isEmpty {
                        // 11/8: the show screen in one tap, for each cat.
                        Section {
                            ForEach(livingCats) { cat in
                                Button(String(format: NSLocalizedString("%@を見せる", comment: ""), "\(name(of: cat))")) { show(cat) }
                                .disabled(store.saveError != nil)
                                .accessibilityIdentifier("evacuation-show-\(cat.id.uuidString)")
                            }
                            if let showError { Text(showError).foregroundStyle(.red) }
                        } header: { Text("見せる") }
                    }
                    // Quiet and off at first; the only place, with the first 期限,
                    // that asks for notifications (round 2).
                    Section {
                        Toggle("見直しの時期に知らせる", isOn: Binding(get: { noticeSetting == 1 }, set: { on in
                            noticeSetting = on ? 1 : 2
                            if on { Task { noticesBlocked = !(await store.turnOnNotices()) } }
                            else { noticesBlocked = false; store.turnOffNotices() }
                        }))
                        .accessibilityIdentifier("evacuation-notices-toggle")
                        if noticesBlocked {
                            Text("通知が許可されていません。iPhoneの設定で許可できます。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        ToolImportantInformation(text: NSLocalizedString("災害のときは、まず自分と家族の安全を守ってください。", comment: ""))
                            .quietRow()
                    }
                }
                .toolPageSpacing()
                // The tool's one button sits in the bottom bar, as on the other tools.
                .toolBottomBar {
                    ToolMakeBar(top: {
                        EvacuationSaveNotice(store: store, inBar: true)
                        if let bookError { Text(bookError).font(.footnote).foregroundStyle(.red) }
                    }) {
                        bookButton
                            .disabled(store.saveError != nil || makingBook)
                            .accessibilityIdentifier("evacuation-book-open")
                    }
                }
            }
        }
        .navigationTitle("避難に備える").navigationBarTitleDisplayMode(.inline)
        .announcesWhenShown(bookError ?? showError)
        // 11/22: the review opens the one checklist, on 「いま避難する」.
        .navigationDestination(isPresented: $openPacking) { EvacuationNowView(profiles: profiles, store: store) }
        .navigationDestination(item: $showing) { EvacuationDisplayView(record: $0.record) }
        .task {
            // Usage (11/7): once per opening, not again after a pushed screen.
            if !countedOpen { countedOpen = true; UsageCounter.shared.count(.toolEvacuation) }
            CatCareStore.shared.importFromTools()
            CatCareStore.shared.importBirthdays(profiles)
            store.retryPhotoCleanup()
            if noticeSetting == 1 { noticesBlocked = !(await EvacuationNotice.allowed()) }
        }
        .confirmationDialog("避難メモをPDFで作ります", isPresented: $confirmBook, titleVisibility: .visible) {
            Button("PDFを作る") { Task { await makeBook() } }
        } message: {
            Text("病歴・薬・連絡先・ワクチン・マイクロチップ番号・飼い主と一緒の写真も載ります。")
        }
        .sheet(item: $book, onDismiss: {
            // The item is already cleared here; remove the copy this screen made.
            if let retainedBookDirectory { EvacuationExporter.remove(retainedBookDirectory) }
            retainedBookDirectory = nil
        }) { EvacuationActivitySheet(items: $0.files) }
    }

    private func makeBook() async {
        // The PDF is drawn on the main thread, which stops the screen; give
        // 「作っています…」 a moment to show first, so the press is not silent (11/6).
        makingBook = true
        defer { makingBook = false }
        try? await Task.sleep(for: .milliseconds(100))
        do {
            let made = try NekoOutput.report { try EvacuationExporter.createBook(store.bookRecords()) }
            retainedBookDirectory = made.directory; book = made
            bookError = nil
        } catch {
            bookError = (error as? EvacuationStorageError)?.errorDescription
                ?? NSLocalizedString("PDFを作れませんでした。空き容量や記録の長さを確かめてください。", comment: "")
        }
    }

    /// Each half year, counted from when the plan was first made (11/8), and
    /// again half a year after it was closed or the review was started.
    private var showsReviewReminder: Bool {
        store.plan.reviewIsDue(dismissedAt: Date(timeIntervalSince1970: reminderDismissedAt))
    }

    /// Clears every check, so each item is made ready again, and opens the list.
    private func startReview() {
        // Closed first, so the review notice moves with this save.
        reminderDismissedAt = Date().timeIntervalSince1970
        store.update { $0.clearChecks() }
        openPacking = true
    }

    private func show(_ cat: EvacuationCat) {
        do {
            // 11/8 (31): the same memo as the cat's 「避難メモを見せる」.
            showing = EvacuationPreviewItem(record: try NekoOutput.report { try store.shareRecord(catID: cat.id, disclosure: store.disclosure(for: cat.id)) })
            showError = nil
        } catch {
            showError = (error as? EvacuationStorageError)?.errorDescription ?? NSLocalizedString("表示できませんでした。もう一度お試しください。", comment: "")
        }
    }

    private func name(of cat: EvacuationCat) -> String {
        profiles.first(where: { $0.identifier == cat.profileID })?.displayName ?? cat.displayName
    }

    /// The checklist's state, at the side of 「いま避難する」 (11/22; it was
    /// 「持ち出すもの」's value, 11/12, round 2): how many are ready, 「3 / 12」;
    /// the nearest 期限 first (red once past) when one is near (round 2,
    /// 「フードの期限まであと12日」); 「なし」 with no item on the list.
    private var packingState: (value: String, filled: Bool, problem: Bool) {
        let departed = CatFarewell.departedIdentifiers()
        let needed = store.plan.activeSupplies(departed: departed)
        if needed.isEmpty { return (ToolEmptyValue.none, false, false) }
        if let expiry = store.plan.expiryState(departed: departed) { return (expiry, true, expiry.contains(NSLocalizedString("期限切れ", comment: ""))) }
        let ready = needed.filter { store.plan.carriedIDs.contains($0.id) }.count
        return ("\(ready) / \(needed.count)", true, false)
    }

    /// 11/21: a cat whose 旅立った日 is recorded is not offered to show.
    private var livingCats: [EvacuationCat] {
        store.plan.livingCats(departed: CatFarewell.departedIdentifiers())
    }

    /// 「この子のこと」's value: 「未記入」 (not shown), a cat with no photo to tell it apart, or the names.
    private var catsState: String {
        let cats = livingCats
        if cats.isEmpty { return ToolEmptyValue.unwritten }
        let noPhoto = cats.filter { $0.identificationPhoto(store: store) == nil }.map { name(of: $0) }
        if !noPhoto.isEmpty { return NSLocalizedString("写真なし：", comment: "") + noPhoto.joined(separator: "、") }
        return cats.map { name(of: $0) }.joined(separator: "、")
    }

    /// 「行き先と連絡先」's value: 「未記入」 or how many places are written.
    private var destinationsState: String {
        let count = store.plan.destinations.count
        return count == 0 ? ToolEmptyValue.unwritten : String(format: NSLocalizedString("%@件", comment: ""), "\(count)")
    }

    /// 11/12 (round 2): filled like every tool's bottom button whenever it can
    /// be pressed (it was gray with blue words, which read as 「cannot be
    /// pressed」, the way a disabled button looks); gray only while it cannot.
    private var bookButton: some View {
        // 11/22: named for what it makes, as 「お世話メモを作る」 is (it was
        // 「印刷用のPDFを作る」).
        Button { confirmBook = true } label: {
            Group {
                if makingBook {
                    WorkingLabel(title: NSLocalizedString("避難メモを作る", comment: ""), workingTitle: NSLocalizedString("作っています…", comment: ""), working: true)
                } else {
                    Label("避難メモを作る", systemImage: "doc.text")
                }
            }
                .frame(maxWidth: .infinity)
        }
    }

    private var allPhotos: [CatProfilePhotoPresentation] {
        var seen = Set<String>()
        let unregistered = unregisteredPhotos.map {
            CatProfilePhotoPresentation(localIdentifier: $0.localIdentifier, creationDate: $0.creationDate,
                                         catBoundingBox: $0.catBoundingBox)
        }
        return (profiles.flatMap { $0.confirmedPhotos + $0.manualCandidatePhotos } + unregistered)
            .filter { seen.insert($0.localIdentifier).inserted }
    }
}

private extension EvacuationCat {
    /// A photo that tells this cat apart (11/9): the face or body photo of
    /// 「この子のこと」, else this tool's older one (its face, the usual one,
    /// its body). The photo with the owner does not count.
    @MainActor func identifyingPhoto(_ role: CatCarePhotoRole, store: EvacuationStore) -> URL? {
        let care = CatCareSummary.record(toolCatID: toolCatID ?? id, profileIdentifier: profileID)
        return CatCareSummary.identifyingPhotoURL(care, role, legacy: store.imageURL(legacyIdentifyingPhoto(role)))
    }

    @MainActor func identificationPhoto(store: EvacuationStore) -> URL? {
        identifyingPhoto(.face, store: store) ?? identifyingPhoto(.body, store: store)
    }
}

/// The checklist's state at the side of 「いま避難する」 (11/22): 「3 / 12」 or
/// the nearest 期限, red once past; nothing while the list is empty.
private struct EvacuationChecklistState: View {
    let state: (value: String, filled: Bool, problem: Bool)
    var body: some View {
        if !ToolEmptyValue.isEmptyMarker(state.value, filled: state.filled, problem: state.problem) {
            Text(state.value)
                .foregroundStyle(state.problem ? Color.red : Color.secondary)
                .lineLimit(1)
        }
    }
}

private struct EvacuationSaveNotice: View {
    @ObservedObject var store: EvacuationStore
    /// Inside ToolMakeBar, which has its own padding and background.
    var inBar = false
    var body: some View {
        if let error = store.saveError {
            framed(VStack(spacing: 8) {
                Text(error).font(.footnote).foregroundStyle(.red)
                Button("もう一度保存する") { store.retrySave() }
            })
                .accessibilityIdentifier("evacuation-save-error")
        }
        // 11/8: a photo copy left behind is removed again in the background
        // (EvacuationStore.retryPhotoCleanup), not shown as a task here.
    }

    @ViewBuilder private func framed<Content: View>(_ content: Content) -> some View {
        if inBar { content } else { content.padding().frame(maxWidth: .infinity).background(.regularMaterial) }
    }
}

/// 「期限まであと〇日」 within 30 days, 「期限切れ」 after (round 2).
private struct EvacuationExpiryLine: View {
    let item: EvacuationSupply
    var body: some View {
        if let text = item.expiryText(now: Date()) {
            Text(text).font(.subheadline.weight(.semibold))
                .foregroundStyle(text == NSLocalizedString("期限切れ", comment: "") ? Color.red : Color.orange)
        }
    }
}

/// 「いま避難する」 (round 2, 11/9): the day itself on one screen, from what is
/// kept on this iPhone only, so it works without a connection: what to take,
/// each cat's memo to show, and where to go, with a call and the map.
/// 11/22: also the one checklist of the tool. 「持ち出すもの」 was a second
/// list of the same items with its own checks; it is now this one, with
/// everything it had: the saved checks, 期限, 「最後に見直した日」, editing
/// the list and starting the checks over. The half-year review opens here.
private struct EvacuationNowView: View {
    let profiles: [CatProfilePresentation]
    @ObservedObject var store: EvacuationStore
    @State private var showing: EvacuationPreviewItem?
    @State private var showError: String?
    @State private var resetRequested = false
    /// 11/21: without the items kept for a departed cat, and without the cat.
    private var needed: [EvacuationSupply] { store.plan.activeSupplies(departed: CatFarewell.departedIdentifiers()) }
    private var livingCats: [EvacuationCat] { store.plan.livingCats(departed: CatFarewell.departedIdentifiers()) }
    private var carriedCount: Int { needed.filter { store.plan.carriedIDs.contains($0.id) }.count }

    var body: some View {
        List {
            Section {
                if needed.isEmpty { Text("持ち物はまだありません。").foregroundStyle(.secondary) }
                ForEach(needed) { item in
                    Button {
                        store.update { $0.toggleCarried(item.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: store.plan.carriedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title.isEmpty ? NSLocalizedString("名前のない持ち物", comment: "") : item.displayTitle).foregroundStyle(.primary)
                                if let cat = store.plan.cats.first(where: { $0.id == item.catID }) {
                                    Text(name(of: cat)).font(.caption).foregroundStyle(.secondary)
                                }
                                // The place and the amount, only what is written.
                                let detail = [item.location, item.displayQuantity].filter { !$0.isEmpty }.joined(separator: NSLocalizedString("・", comment: ""))
                                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                                EvacuationExpiryLine(item: item)
                            }
                        }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(store.plan.carriedIDs.contains(item.id) ? NSLocalizedString("そろっている", comment: "") : NSLocalizedString("まだ", comment: ""))
                    .accessibilityIdentifier("evacuation-now-supply-\(item.id.uuidString)")
                }
            } header: {
                Text(String(format: NSLocalizedString("持ち出すもの  %@ / %@", comment: ""), "\(carriedCount)", "\(needed.count)"))
                    .accessibilityIdentifier("evacuation-now-count")
            } footer: {
                // 11/8: the one date of this tool (the half-year review counts from it).
                if let date = store.plan.lastReadyDate {
                    Text(String(format: NSLocalizedString("最後に見直した日：%@", comment: ""), "\(date.formatted(date: .numeric, time: .omitted))"))
                        .accessibilityIdentifier("evacuation-last-reviewed")
                }
            }
            Section {
                NavigationLink(NSLocalizedString("リストと置き場所を編集", comment: "")) { EvacuationSuppliesEditor(store: store) }
                    .accessibilityIdentifier("evacuation-supplies-edit")
                Button("チェックをやり直す") { resetRequested = true }
                    .disabled(store.plan.carriedIDs.isEmpty)
                    .accessibilityIdentifier("evacuation-checks-reset")
            }
            if !livingCats.isEmpty {
                Section {
                    ForEach(livingCats) { cat in
                        Button(String(format: NSLocalizedString("%@を見せる", comment: ""), "\(name(of: cat))")) { show(cat) }
                            .disabled(store.saveError != nil)
                            .accessibilityIdentifier("evacuation-now-show-\(cat.id.uuidString)")
                    }
                    if let showError { Text(showError).foregroundStyle(.red) }
                } header: { Text("見せる") }
            }
            Section {
                if store.plan.destinations.isEmpty { Text("行き先はまだありません。").foregroundStyle(.secondary) }
                ForEach(store.plan.destinations) { place in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(place.name.isEmpty ? NSLocalizedString("行き先の候補", comment: "") : place.name).font(.headline)
                        if let kind = place.kind { Text(kind.title).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    if let url = place.telephoneURL {
                        Link(destination: url) { Label(place.telephone, systemImage: "phone") }
                            .accessibilityIdentifier("evacuation-now-call-\(place.id.uuidString)")
                    }
                    if let url = place.mapURL {
                        Link(destination: url) { Label(place.address ?? "", systemImage: "map") }
                            .accessibilityIdentifier("evacuation-now-map-\(place.id.uuidString)")
                    }
                }
            } header: { Text("行き先") }
            Section {
                ToolImportantInformation(text: NSLocalizedString("まず自分と家族の安全を守ってください。", comment: ""))
                    .quietRow()
            }
        }
        .toolPageSpacing()
        .navigationTitle("いま避難する").navigationBarTitleDisplayMode(.inline)
        .toolChrome()
        .announcesWhenShown(showError)
        .navigationDestination(item: $showing) { EvacuationDisplayView(record: $0.record) }
        .confirmationDialog("チェックをすべて外しますか？", isPresented: $resetRequested, titleVisibility: .visible) {
            Button("すべて外す", role: .destructive) {
                store.update { $0.clearChecks() }
            }
        } message: { Text("持ち物と置き場所は消えません。") }
        .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
        // Medicines follow 「この子のこと」 and amounts the number of cats (11/8).
        .task { store.followCatsAndMedicines() }
    }

    private func show(_ cat: EvacuationCat) {
        do {
            // The same memo as the hub's 「〇〇を見せる」.
            showing = EvacuationPreviewItem(record: try NekoOutput.report { try store.shareRecord(catID: cat.id, disclosure: store.disclosure(for: cat.id)) })
            showError = nil
        } catch {
            showError = (error as? EvacuationStorageError)?.errorDescription ?? NSLocalizedString("表示できませんでした。もう一度お試しください。", comment: "")
        }
    }

    private func name(of cat: EvacuationCat) -> String {
        profiles.first(where: { $0.identifier == cat.profileID })?.displayName ?? cat.displayName
    }
}

/// 環境省「人とペットの災害対策ガイドライン」: the one outside page (11/8).
private struct EvacuationGuidelineLink: View {
    var body: some View {
        if NekoDisplayLocale.inJapan {
        Link(destination: URL(string: "https://www.env.go.jp/nature/dobutsu/aigo/2_data/pamph/h3002.html")!) {
            ExternalLinkRow(NSLocalizedString("環境省「人とペットの災害対策ガイドライン」（通信が必要）", comment: ""), systemImage: "safari")
        }
        .accessibilityIdentifier("evacuation-guideline-link")
        } else if NekoDisplayLocale.inUS {
            Link("ペットと災害に備える（米国）", destination: URL(string: "https://www.ready.gov/pets")!)
        }
    }
}

private struct EvacuationSuppliesEditor: View {
    @ObservedObject var store: EvacuationStore
    /// A new item opens at once, ready for its name.
    @State private var newItemID: UUID?
    var body: some View {
        List {
            Section {
                ForEach(shownSupplies) { item in
                    NavigationLink { EvacuationSupplyEditor(id: item.id, store: store) } label: {
                        VStack(alignment: .leading) {
                            Text(item.title.isEmpty ? NSLocalizedString("名前のない持ち物", comment: "") : item.displayTitle)
                            Text(item.isNeeded ? (item.location.isEmpty ? NSLocalizedString("置き場所を追加", comment: "") : item.location) : NSLocalizedString("チェックリストに入れていない", comment: ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                let suppliesFull = store.plan.supplies.count >= EvacuationPlan.maximumSupplies
                Button("持ち物を追加", systemImage: "plus") {
                    let item = EvacuationSupply(title: "")
                    if store.update({ $0.supplies.append(item) }) { newItemID = item.id }
                }.disabled(suppliesFull)
                    .accessibilityIdentifier("evacuation-add-supply")
                Button("おすすめの持ち物を足す", systemImage: "plus") { addRecommended() }
                    .disabled(suppliesFull)
                    .accessibilityIdentifier("evacuation-add-recommended")
                if suppliesFull { LimitNote(AppLimitCopy.items("持ち物", EvacuationPlan.maximumSupplies)) }
            }
            Section("備蓄の目安") {
                Text("フード・水は最低5日分、できれば7日分が目安です。")
                    .font(.subheadline)
                EvacuationGuidelineLink()
            }
        }.navigationTitle("リストを編集").navigationBarTitleDisplayMode(.inline)
            .toolChrome()
            .navigationDestination(item: $newItemID) { EvacuationSupplyEditor(id: $0, store: store, isNew: true) }
            .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
    }

    /// 11/21: the items kept for a departed cat stay in the plan, not here.
    private var shownSupplies: [EvacuationSupply] {
        let gone = store.plan.departedCatIDs(departed: CatFarewell.departedIdentifiers())
        return store.plan.supplies.filter { !($0.catID.map(gone.contains) ?? false) }
    }

    /// Adds what is missing; nothing already on the list is changed. A cat with
    /// medicine in 「この子のこと」 gets its own medicine item.
    private func addRecommended() {
        let medicines = store.medicineNames()
        let departed = CatFarewell.departedIdentifiers()
        store.update { plan in
            plan.addRecommendedSupplies(departed: departed)
            plan.followMedicines(medicines, departed: departed)
        }
    }
}

private struct EvacuationSupplyEditor: View {
    let id: UUID
    @ObservedObject var store: EvacuationStore
    /// Just added from 「持ち物を追加」: the name field is ready to type in.
    var isNew = false
    @Environment(\.dismiss) private var dismiss
    @State private var deleteRequested = false
    @FocusState private var nameFocused: Bool
    @AppStorage(EvacuationNotice.settingKey) private var noticeSetting = 0
    private var item: EvacuationSupply? { store.plan.supplies.first { $0.id == id } }
    /// 11/21: 「誰の持ち物」 offers the living cats (and the item's own cat, so
    /// the choice it has is never lost).
    private var ownerChoices: [EvacuationCat] {
        let departed = CatFarewell.departedIdentifiers()
        return store.plan.cats.filter { !$0.isDeparted(departed) || $0.id == item?.catID }
    }
    /// A new 期限 does not undo the item's check: it is when the stock runs
    /// out, not a change to what is packed. The first one turns the notices on.
    private func setExpiry(_ date: Date?) {
        let saved = store.update { plan in
            guard let index = plan.supplies.firstIndex(where: { $0.id == id }) else { return }
            plan.supplies[index].setExpiry(date)
        }
        if saved, date != nil { Task { await store.firstExpirySet() } }
    }
    private func value<T>(_ key: WritableKeyPath<EvacuationSupply, T>, fallback: T) -> Binding<T> {
        Binding(get: { item?[keyPath: key] ?? fallback }, set: { new in
            store.update { plan in
                guard let index = plan.supplies.firstIndex(where: { $0.id == id }) else { return }
                if (key as AnyKeyPath) == \EvacuationSupply.title {
                    plan.supplies[index].generatedTitle = nil
                    if plan.supplies[index].medicineNames != nil { plan.supplies[index].medicineNames = [] }
                }
                if (key as AnyKeyPath) == \EvacuationSupply.quantity { plan.supplies[index].generatedQuantity = nil }
                plan.supplies[index][keyPath: key] = new
                plan.carriedIDs.remove(id)
            }
        })
    }
    var body: some View {
        Form {
            if item != nil {
                Section {
                    TextField("持ち物", text: value(\.title, fallback: ""))
                        .focused($nameFocused)
                        .accessibilityIdentifier("evacuation-item-name")
                    TextField("量・個数（任意）", text: value(\.quantity, fallback: ""))
                    TextField("置き場所（例：玄関の防災バッグ）", text: value(\.location, fallback: ""))
                    Picker("誰の持ち物", selection: value(\.catID, fallback: Optional<UUID>.none)) {
                        Text("家で共通").tag(Optional<UUID>.none)
                        ForEach(ownerChoices) { Text($0.displayName).tag(Optional($0.id)) }
                    }
                    Toggle("チェックリストに入れる", isOn: value(\.isNeeded, fallback: true))
                } footer: { Text("直した持ち物は、チェックが外れます。") }
                // Round 2: food, water, medicine and 療法食 have a 期限 (optional).
                if let item, item.canHaveExpiry {
                    Section {
                        Toggle("期限（任意）", isOn: Binding(get: { item.expiresAt != nil }, set: { on in
                            setExpiry(on ? Calendar.current.date(byAdding: .month, value: 6,
                                                                 to: Calendar.current.startOfDay(for: Date())) : nil)
                        }))
                        .accessibilityIdentifier("evacuation-item-expiry")
                        if let date = item.expiryDate() {
                            DatePicker("期限", selection: Binding(get: { date }, set: { setExpiry($0) }),
                                       displayedComponents: .date)
                                .accessibilityIdentifier("evacuation-item-expiry-date")
                        }
                    } footer: {
                        if noticeSetting != 2 { Text("期限の14日前に知らせます。") }
                    }
                }
                Section { Button("この持ち物を削除", role: .destructive) { deleteRequested = true } }
            }
        }.navigationTitle("持ち物と置き場所").navigationBarTitleDisplayMode(.inline)
            .toolChrome()
            .confirmationDialog("この持ち物を削除しますか？", isPresented: $deleteRequested, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    if store.update({ $0.supplies.removeAll { $0.id == id }; $0.carriedIDs.remove(id) }) { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
            .task {
                guard isNew else { return }
                // After the push finishes, or the keyboard does not come up.
                try? await Task.sleep(for: .milliseconds(450))
                nameFocused = true
            }
            .onDisappear {
                // A new item left with nothing written is not kept.
                guard isNew, let item, [item.title, item.quantity, item.location]
                    .allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return }
                store.update { $0.supplies.removeAll { $0.id == id }; $0.carriedIDs.remove(id) }
            }
    }
}

private struct EvacuationCatsView: View {
    let profiles: [CatProfilePresentation]
    let otherPhotos: [CatProfilePhotoPresentation]
    @ObservedObject var store: EvacuationStore
    @ObservedObject var reuseStore: CareHandoffStore
    @AppStorage("evacuation.lastCat.v1") private var lastCatID = ""
    @AppStorage(CatFarewell.key) private var farewellJSON = ""
    @State private var openedID: UUID?
    @State private var couldNotOpen = false

    /// The cats in the row: profiles, this tool's cats without a profile, and
    /// cats written in 預けるとき that can be copied here.
    private var stripCats: [ToolStripCat] {
        let guests = store.plan.cats.filter { cat in !profiles.contains { $0.identifier == cat.profileID } }
        return profiles.map { ToolStripCat(id: $0.identifier, name: $0.displayName, profile: $0,
                                           accessibilityIdentifier: "tool-profile-\($0.identifier)") }
            + guests.map { ToolStripCat(id: $0.id.uuidString, name: $0.displayName, profile: nil,
                                        accessibilityIdentifier: "evacuation-cat-\($0.id.uuidString)") }
            + availableSavedCats.map { ToolStripCat(id: "saved-" + $0.id.uuidString, name: $0.displayName, profile: nil,
                                                    accessibilityIdentifier: "evacuation-saved-\($0.id.uuidString)") }
    }

    private var selectedStripID: String? {
        guard let openedID, let cat = store.plan.cats.first(where: { $0.id == openedID }) else { return nil }
        if let profileID = cat.profileID, profiles.contains(where: { $0.identifier == profileID }) { return profileID }
        return cat.id.uuidString
    }

    var body: some View {
        Group {
            if stripCats.isEmpty {
                // No cat yet: add one here.
                List { ToolCatPicker(profiles: profiles, select: { select(profileID: $0.identifier, name: $0.displayName) }) {} }
                    .navigationTitle("この子のこと").navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
            } else if let id = openedID, store.plan.cats.contains(where: { $0.id == id }) {
                // The chosen cat's page, with the row of cats above it to switch in place.
                destination(id)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        ToolCatStrip(cats: stripCats, selectedID: selectedStripID) { select($0) }
                    }
            } else {
                List {
                    if couldNotOpen && store.isFullOfCats {
                        LimitNote(AppLimitCopy.catsInTool)
                    } else if couldNotOpen {
                        Text("記録を作れませんでした。上の猫をもう一度押してください。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        // No cat open, e.g. right after its record was deleted (11/7).
                        Section {
                            Text("避難用の記録はありません。").foregroundStyle(.secondary)
                            if openableCats.count > 1 {
                                // 11/8: say how, when there is no single cat to offer.
                                Text("上の猫を選ぶと作れます。").foregroundStyle(.secondary)
                            }
                            ForEach(openableCats.count == 1 ? openableCats : []) { cat in
                                Button(String(format: NSLocalizedString("%@の記録を作る", comment: ""), "\(cat.name)")) { select(cat) }
                                    .accessibilityIdentifier("evacuation-create-\(cat.id)")
                            }
                        }
                    }
                }
                .navigationTitle("この子のこと").navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top, spacing: 0) {
                    ToolCatStrip(cats: stripCats, selectedID: nil) { select($0) }
                }
                .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
            }
        }
        .toolChrome()
        .task {
            guard openedID == nil else { return }
            openFirst()
        }
        // The first cat, added from 「猫を追加」, opens at once (11/7).
        .onChange(of: profiles.map(\.identifier)) { old, _ in
            guard old.isEmpty, openedID == nil,
                  let added = openableCats.first(where: { $0.profile != nil }) else { return }
            select(added)
        }
    }

    /// Value of lastCatID after a record is deleted: reopening then opens only a
    /// record that is still there, never makes the deleted one again (11/7).
    private static let afterDelete = "deleted"

    /// The cats this page may open by itself: not one whose farewell day is recorded.
    private var openableCats: [ToolStripCat] {
        stripCats.filter { !$0.isDeparted(farewellJSON) }
    }

    /// Opens the last cat, or the first. Right after a delete, only a cat
    /// whose record already exists, so nothing is made without a tap.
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

    /// Opens the cat in place: its page, made now if this is the first time.
    private func select(_ cat: ToolStripCat) {
        couldNotOpen = false
        if let profile = cat.profile {
            select(profileID: profile.identifier, name: profile.displayName)
            return
        }
        if cat.id.hasPrefix("saved-"), let sourceID = UUID(uuidString: String(cat.id.dropFirst(6))) {
            if let id = store.addCat(using: reuseStore, sourceCatID: sourceID) { openedID = id } else { couldNotOpen = true }
        } else if let id = UUID(uuidString: cat.id) {
            openedID = id
        }
        lastCatID = cat.id
    }
    private func select(profileID: String, name: String) {
        couldNotOpen = false
        let matches = store.plan.cats.filter { $0.profileID == profileID }
        if let cat = matches.max(by: { $0.updatedAt < $1.updatedAt }) {
            if cat.name != name { store.editCat(cat.id) { $0.name = name } }
            openedID = cat.id
        } else if let id = store.addCat(profileID: profileID, name: name, using: reuseStore) {
            openedID = id
        } else {
            couldNotOpen = true
        }
        lastCatID = profileID
    }
    private var availableSavedCats: [CareCat] {
        guard reuseStore.loadError == nil, reuseStore.saveError == nil else { return [] }
        return reuseStore.plan.cats.filter { source in
            !store.plan.cats.contains { target in
                (source.profileID != nil && target.profileID == source.profileID)
                    || (target.toolCatID ?? target.id) == (source.toolCatID ?? source.id)
            } && !profiles.contains { $0.identifier == source.profileID }
        }
    }
    private func destination(_ id: UUID) -> some View {
        EvacuationCatView(id: id, profiles: profiles, otherPhotos: otherPhotos, store: store, reuseStore: reuseStore,
                          onDeleted: {
                              // Stay here: the next cat, or none (11/7: it left the page).
                              lastCatID = Self.afterDelete
                              openedID = nil
                              openFirst()
                          })
    }
}

private struct EvacuationCatView: View {
    let id: UUID
    let profiles: [CatProfilePresentation]
    let otherPhotos: [CatProfilePhotoPresentation]
    @ObservedObject var store: EvacuationStore
    @ObservedObject var reuseStore: CareHandoffStore
    /// Set when the page is shown in place: it stays after a delete.
    var onDeleted: (() -> Void)? = nil
    /// Redraws when 「この子のこと」 changes, for example after 「この子のことを直す」.
    @ObservedObject private var catCare = CatCareStore.shared
    /// What this cat's memo shows, kept on the store so the hub's
    /// 「〇〇を見せる」 opens the same memo (11/8, 31).
    private var disclosure: Binding<EvacuationDisclosure> {
        Binding(get: { store.disclosure(for: id) }, set: { store.disclosures[id] = $0 })
    }
    @State private var preview: EvacuationPreviewItem?
    @State private var error: String?
    @State private var deleteRequested = false
    @Environment(\.dismiss) private var dismiss
    private var cat: EvacuationCat? { store.plan.cats.first { $0.id == id } }

    private func catCareRecord(_ cat: EvacuationCat) -> CatCareRecord? {
        CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
    }

    var body: some View {
        List {
            if let cat {
                // The two steps, numbered, with a check once done (11/8 型).
                let states = ToolStepState.states([cat.identificationPhoto(store: store) != nil, true])
                let subject: CatCareSubject = profiles.first(where: { $0.identifier == cat.profileID }).map(CatCareSubject.profile)
                    ?? .toolCat(id: cat.toolCatID ?? cat.id, name: cat.name)
                let isGuest = !profiles.contains { $0.identifier == cat.profileID }
                Section {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(profiles.first(where: { $0.identifier == cat.profileID })?.displayName ?? cat.displayName).font(.title2.bold())
                        // 11/22: nothing under the name while no feature is written.
                        if let features = CatCareSummary.features(catCareRecord(cat), legacy: cat.features) {
                            Text(features).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    // 11/9: chosen in 「この子のこと」 only; shown here.
                    ToolIdentifyingPhotos(faceFile: cat.identifyingPhoto(.face, store: store),
                                          bodyFile: cat.identifyingPhoto(.body, store: store),
                                          subject: subject, profiles: profiles,
                                          identifier: "evacuation-identifying-photos")
                    // The photo with the owner is for 避難 only, so it is chosen here.
                    NavigationLink {
                        EvacuationCatEditor(id: id,
                            ownPhotos: profiles.first(where: { $0.identifier == cat.profileID })?.confirmedPhotos ?? [],
                            otherPhotos: otherPhotos, store: store, reuseStore: reuseStore, profiles: profiles)
                    } label: {
                        // 11/22: 「あり」 once chosen; nothing at the side before.
                        LabeledContent(isGuest ? NSLocalizedString("名前と飼い主と一緒の写真", comment: "") : NSLocalizedString("飼い主と一緒の写真", comment: "")) {
                            if cat.photos["withOwner"] != nil { Text("あり") }
                        }
                        .modifier(ToolEmptyValueSpoken(word: cat.photos["withOwner"] == nil ? ToolEmptyValue.none : nil))
                    }
                        .accessibilityIdentifier("evacuation-cat-edit")
                } header: { ToolStepHeader(number: 1, title: NSLocalizedString("見分ける写真", comment: ""), state: states[0]) }
                Section {
                    Toggle("いつものごはん", isOn: disclosure.food)
                    Toggle("接し方・苦手なこと", isOn: disclosure.handling)
                    Toggle("病歴・薬・アレルギー", isOn: disclosure.medical).accessibilityIdentifier("evacuation-disclose-medical")
                    Toggle("飼い主の連絡先", isOn: disclosure.contact).accessibilityIdentifier("evacuation-disclose-contact")
                    if cat.photos["withOwner"] != nil { Toggle("飼い主と一緒の写真", isOn: disclosure.withOwnerPhoto) }
                    Toggle("ワクチン・マイクロチップ番号", isOn: disclosure.catCare)
                        .accessibilityIdentifier("evacuation-disclose-cat-care")
                } header: { ToolStepHeader(number: 2, title: NSLocalizedString("見せる内容", comment: ""), state: states[1]) }
                // Read from 「この子のこと」, folded right after the steps.
                ToolCatCareSection(
                    title: NSLocalizedString("この子のこと", comment: ""),
                    lines: CatCareSummary.evacuationShareFields(catCareRecord(cat), legacy: cat,
                        household: catCare.state?.household, planContact: store.plan.contact,
                        disclosure: EvacuationDisclosure(food: true, handling: true, medical: true, contact: true,
                                                         withOwnerPhoto: false, catCare: true)),
                    subject: profiles.first(where: { $0.identifier == cat.profileID }).map(CatCareSubject.profile)
                        ?? .toolCat(id: cat.toolCatID ?? cat.id, name: cat.name),
                    identifier: "evacuation-cat-care-fields", editIdentifier: "evacuation-open-cat-care",
                    profiles: profiles, folded: true)
                // Not steps (11/8 型): the note, then delete alone, last. The memo
                // carries the plan's one 「最後に見直した日」 (11/8), not a date per cat.
                Section {
                    ToolImportantInformation(text: NSLocalizedString("病歴・連絡先・ワクチンの証明・マイクロチップ番号は、必要な相手にだけ見せてください。", comment: ""))
                        .quietRow()
                }
                Section {
                    OutputPreferencesLink()
                    Button("この子の避難用の記録を削除", role: .destructive) { deleteRequested = true }
                }
            }
        }.navigationTitle("この子のこと").navigationBarTitleDisplayMode(.inline)
        .toolPageSpacing()
            .announcesWhenShown(error)
            .toolBottomBar {
                // The error sits by the button that caused it.
                ToolMakeBar(top: {
                    EvacuationSaveNotice(store: store, inBar: true)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }) {
                    Button {
                        do { preview = EvacuationPreviewItem(record: try NekoOutput.report { try store.shareRecord(catID: id, disclosure: disclosure.wrappedValue) }); error = nil }
                        catch {
                            self.error = (error as? EvacuationStorageError)?.errorDescription
                                ?? NSLocalizedString("表示できませんでした。もう一度お試しください。", comment: "")
                        }
                    } label: {
                        Label("避難メモを見せる", systemImage: "rectangle.portrait.on.rectangle.portrait").frame(maxWidth: .infinity)
                    }
                    .disabled(store.saveError != nil || cat == nil)
                    .accessibilityIdentifier("evacuation-preview-open")
                }
            }
            .navigationDestination(item: $preview) { EvacuationDisplayView(record: $0.record) }
            .confirmationDialog("この子の避難用の記録を削除しますか？", isPresented: $deleteRequested, titleVisibility: .visible) {
                Button("避難用の記録を削除", role: .destructive) {
                    if store.update({ $0.removeCat(id, departed: CatFarewell.departedIdentifiers()) }) {
                        if let onDeleted { onDeleted() } else { dismiss() }
                    }
                }
            } message: { Text("この子用の持ち物も一緒に削除します。") }
    }
}

private struct EvacuationCatEditor: View {
    let id: UUID
    let ownPhotos: [CatProfilePhotoPresentation]
    let otherPhotos: [CatProfilePhotoPresentation]
    @ObservedObject var store: EvacuationStore
    @ObservedObject var reuseStore: CareHandoffStore
    var profiles: [CatProfilePresentation] = []
    @State private var photoRole: EvacuationCat.PhotoRole?
    @State private var refreshedCandidates = false
    @State private var candidateRefreshError = false
    private var cat: EvacuationCat? { store.plan.cats.first { $0.id == id } }
    private func text(_ key: WritableKeyPath<EvacuationCat, String>) -> Binding<String> {
        Binding(get: { cat?[keyPath: key] ?? "" }, set: { new in store.editCat(id) { $0[keyPath: key] = new } })
    }
    var body: some View {
        Form {
            if let cat {
                Section("写真と名前") {
                    if let profile = profiles.first(where: { $0.identifier == cat.profileID }) {
                        // The dates are in この子のこと on the cat's page (11/7).
                        LabeledContent("名前", value: profile.displayName)
                    } else {
                        TextField("名前（任意）", text: text(\.name)).accessibilityIdentifier("evacuation-cat-name")
                            .foregroundStyle(Color.primary)
                    }
                    // 11/9: the face and body photos are chosen in 「この子のこと」;
                    // only the photo with the owner, for 避難 alone, is chosen here.
                    // The older ones stay in the record, unread once taken in there.
                    ToolPhotoGrid {
                        ForEach([EvacuationCat.PhotoRole.withOwner]) { role in
                            ToolPhotoSlot(role.title, image: nil, file: store.imageURL(cat.photos[role.rawValue]),
                                          identifier: "evacuation-photo-\(role.rawValue)",
                                          actionsIdentifier: "evacuation-photo-actions-\(role.rawValue)",
                                          choose: { photoRole = role }) {
                                Button("写真を選び直す", systemImage: "photo") { photoRole = role }
                                Button(String(format: NSLocalizedString("%@を外す", comment: ""), "\(role.title)"), systemImage: "minus.circle", role: .destructive) {
                                    store.editCat(id) { $0.photos.removeValue(forKey: role.rawValue) }
                                }
                            }
                        }
                    }
                }
                if candidateRefreshError {
                    Section {
                        Text("前に入れた内容を読み込めませんでした。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }.navigationTitle("飼い主と一緒の写真").navigationBarTitleDisplayMode(.inline)
            .toolChrome()
            .task {
                guard !refreshedCandidates else { return }
                refreshedCandidates = true
                do { try store.refreshCandidates(id, using: reuseStore) }
                catch { candidateRefreshError = true }
            }
            .sheet(item: $photoRole) { role in
                NavigationStack {
                    EvacuationPhotoPicker(catID: id, role: role, ownPhotos: ownPhotos, otherPhotos: otherPhotos, store: store)
                }
            }
            .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
    }
}

private struct EvacuationPhotoPicker: View {
    let catID: UUID
    let role: EvacuationCat.PhotoRole
    let ownPhotos: [CatProfilePhotoPresentation]
    let otherPhotos: [CatProfilePhotoPresentation]
    @ObservedObject var store: EvacuationStore
    @State private var item: PhotosPickerItem?
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $item, matching: .images) { Label("写真アプリから選ぶ", systemImage: "photo.badge.plus") }
                    .disabled(busy)
            } footer: { Text("飼い主と猫が一緒に写っている写真を選んでください。") }
            // 11/8: every offered photo, newest first; a photo whose cat is not
            // assigned yet is not hidden under 「ほかの猫の写真」.
            ToolRecentPhotoSection(photos: ownPhotos + otherPhotos, own: Set(ownPhotos.map(\.localIdentifier)),
                                   disabled: busy, identifierPrefix: "evacuation-candidate-") { use($0) }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(role.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("キャンセル") { dismiss() }.disabled(busy) }
        .interactiveDismissDisabled(busy)
        .overlay { if busy { ProgressView("写真を保存中…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .onChange(of: item) { _, value in
            guard let value, !busy else { return }
            busy = true; error = nil
            Task {
                do {
                    guard let data = try await value.loadTransferable(type: Data.self) else { throw EvacuationStorageError.photoUnavailable }
                    try store.replacePhoto(data, catID: catID, role: role)
                    busy = false; dismiss()
                } catch { self.error = NSLocalizedString("写真を保存できませんでした。通信や空き容量を確かめて、もう一度選んでください。", comment: ""); busy = false; item = nil }
            }
        }
    }
    private func use(_ photo: CatProfilePhotoPresentation) {
        busy = true; error = nil
        Task {
            do {
                let data = try await PhotoLibraryJPEGExporter().export(localIdentifier: photo.localIdentifier)
                try store.replacePhoto(data.jpeg, catID: catID, role: role)
                busy = false; dismiss()
            } catch { self.error = NSLocalizedString("この写真は使えませんでした。「写真アプリから選ぶ」から選び直せます。", comment: ""); busy = false }
        }
    }
}

private struct EvacuationPreviewItem: Identifiable, Hashable {
    let id = UUID()
    let record: EvacuationShareRecord
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct EvacuationDisplayView: View {
    let record: EvacuationShareRecord
    @State private var export: EvacuationExporter.Export?
    @State private var retainedDirectory: URL?
    @State private var wantsPrint: Bool?
    @State private var confirmShare = false
    @State private var error: String?
    @State private var busy = false

    /// The day the memo is shown, as the file's 「作った日」.
    @State private var made = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 11/12: the memo sheet shared with 診察メモ and お世話メモ. The face
                // is among the photos below, shown large, so the header has none.
                ToolMemoSheet(kind: NSLocalizedString("避難メモ", comment: ""), name: record.name, date: made) {
                    sheetBody
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.padding(16)
        }
        .background(NekoPalette.groupedGround)
        .navigationTitle("できあがり").navigationBarTitleDisplayMode(.inline)
        .toolChrome()
        // 11/11: the input pages' bar (full-width, large); each button keeps its own style.
        .toolBarFadeRoom()
        .safeAreaInset(edge: .bottom) {
            ToolMakeBar {
                ViewThatFits {
                    HStack(spacing: 12) { exportButtons }
                    VStack(spacing: 8) { exportButtons }
                }
            }
        }
        // A container keeps the buttons' own identifiers; on a plain view the
        // screen's identifier replaced 「PDFで渡す」 and 「画像で渡す」 (as c8880b79).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("evacuation-share-preview")
        .disabled(busy)
        .confirmationDialog("この内容で作りますか？", isPresented: $confirmShare, titleVisibility: .visible) {
            Button(wantsPrint == true ? NSLocalizedString("PDFを作って渡す", comment: "") : NSLocalizedString("画像を作って渡す", comment: "")) { Task { await createExport() } }
        } message: {
            Text(record.includesPrivateInformation
                 ? NSLocalizedString("選んだ病歴や連絡先が載るので、渡す相手を確かめてください。", comment: "")
                 : NSLocalizedString("渡したあとに書き直しても、相手の手元の内容は変わりません。", comment: ""))
        }
        .sheet(item: $export, onDismiss: {
            if let retainedDirectory { EvacuationExporter.remove(retainedDirectory) }
            retainedDirectory = nil
        }) { EvacuationActivitySheet(items: $0.files) }
    }
    private var singlePhoto: Bool { record.photos.count == 1 }
    /// The photos to tell the cat apart, filled two to a row; nothing when there are none.
    @ViewBuilder private var sheetBody: some View {
        if !record.photos.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: singlePhoto ? 1 : 2),
                      alignment: .leading, spacing: 10) {
                ForEach(Array(record.photos.enumerated()), id: \.offset) { _, photo in
                    ToolMemoPhoto(image: photo, label: NSLocalizedString("載せる写真", comment: ""), aspect: singlePhoto ? 4.0 / 3.0 : 1)
                }
            }
        }
        ForEach(Array(record.fields.enumerated()), id: \.offset) { _, field in
            ToolMemoField(label: field.0, value: field.1)
        }
        ForEach(Array(record.attachments.enumerated()), id: \.offset) { _, attachment in
            VStack(alignment: .leading, spacing: 4) {
                Text(attachment.0).toolMemoLabel()
                Image(uiImage: attachment.1).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel(attachment.0)
            }
        }
        if let reviewed = record.reviewedAt {
            Text(NSLocalizedString("最後に見直した日：", comment: "") + reviewed.formatted(date: .numeric, time: .omitted))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var exportButtons: some View {
        Button { wantsPrint = true; confirmShare = true } label: {
            Group {
                if busy && wantsPrint == true {
                    WorkingLabel(title: NSLocalizedString("PDFで渡す", comment: ""), workingTitle: NSLocalizedString("作っています…", comment: ""), working: true)
                } else {
                    Label("PDFで渡す", systemImage: "doc.richtext")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).accessibilityIdentifier("evacuation-share-pdf")
        Button { wantsPrint = false; confirmShare = true } label: {
            Group {
                if busy && wantsPrint == false {
                    WorkingLabel(title: NSLocalizedString("画像で渡す", comment: ""), workingTitle: NSLocalizedString("作っています…", comment: ""), working: true)
                } else {
                    Label("画像で渡す", systemImage: "photo")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered).accessibilityIdentifier("evacuation-share-images")
    }

    private func createExport() async {
        // Set and cleared in one call before, so it never showed. The file is
        // drawn on the main thread; give 「作っています…」 a moment first (11/6).
        busy = true
        defer { busy = false }
        try? await Task.sleep(for: .milliseconds(100))
        do {
            // 11/8: one PDF. Its print copy (「PDFで渡す」, 11/22: was 「印刷用のPDF」) is drawn as the hub's,
            // with what this memo shows; images stay for showing on a screen.
            let made = try NekoOutput.report { try (wantsPrint == true
                ? EvacuationExporter.createBook([record])
                : EvacuationExporter.create(record, printCopy: false)) }
            retainedDirectory = made.directory; export = made; error = nil
        } catch { self.error = NSLocalizedString("作れませんでした。空き容量や記録の長さを確かめてください。", comment: "") }
    }
}

private struct EvacuationActivitySheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct EvacuationDestinationsView: View {
    var profiles: [CatProfilePresentation] = []
    @ObservedObject var store: EvacuationStore
    /// Redraws when 「この子のこと」 changes the contacts.
    @ObservedObject private var catCare = CatCareStore.shared

    /// Contacts are shared by every cat; any cat's 「この子のこと」 edits them.
    private var contactSubject: CatCareSubject? {
        // 11/21: a living cat's page first; a departed cat's only when it is the one there is.
        guard let cat = store.plan.livingCats(departed: CatFarewell.departedIdentifiers()).first
                ?? store.plan.cats.first else { return nil }
        if let profile = profiles.first(where: { $0.identifier == cat.profileID }) { return .profile(profile) }
        return .toolCat(id: cat.toolCatID ?? cat.id, name: cat.name)
    }

    var body: some View {
        List {
            ForEach(store.plan.destinations) { place in
                Section {
                    NavigationLink { EvacuationDestinationEditor(id: place.id, store: store) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(place.name.isEmpty ? NSLocalizedString("行き先の候補", comment: "") : place.name).font(.headline)
                            if let kind = place.kind { Text(kind.title).font(.subheadline).foregroundStyle(.secondary) }
                            if !place.conditions.isEmpty { Text(place.conditions).font(.subheadline) }
                        }
                    }
                    // 11/8: call or open Maps from the list.
                    if let url = place.telephoneURL {
                        Link(destination: url) { Label(place.telephone, systemImage: "phone") }
                            .accessibilityIdentifier("evacuation-destination-call-\(place.id.uuidString)")
                    }
                    if let url = place.mapURL {
                        Link(destination: url) { Label(place.address ?? "", systemImage: "map") }
                            .accessibilityIdentifier("evacuation-destination-map-\(place.id.uuidString)")
                    }
                }
            }
            Section {
                Button("行き先の候補を追加", systemImage: "plus") {
                    store.update { $0.destinations.append(EvacuationDestination()) }
                }.disabled(store.plan.destinations.count >= EvacuationPlan.maximumDestinations)
                if store.plan.destinations.count >= EvacuationPlan.maximumDestinations {
                    LimitNote(AppLimitCopy.items("行き先の候補", EvacuationPlan.maximumDestinations))
                }
            } footer: { Text("猫を受け入れてもらえるか、前もって自治体や施設に確かめてください。") }
            // 11/8: shown here as on paper; written only in 「この子のこと」.
            ToolCatCareSection(title: NSLocalizedString("連絡先と病院", comment: ""), lines: store.contactLines(includeEmpty: true),
                               subject: contactSubject, identifier: "evacuation-contact-lines",
                               editIdentifier: "evacuation-open-contacts", profiles: profiles,
                               showsLifeDates: false)
            Section("家族の集合場所と連絡方法") {
                TextField("家族で決めた場所や連絡方法", text: Binding(get: {
                    CatCareStore.shared.state?.household.meetingPlace == nil
                        ? store.plan.familyMeetingMemo : CatCareStore.shared.householdText(\.meetingPlace)
                }, set: { new in
                    // 11/7: written only here (「この子のこと」 no longer has it); kept in
                    // the shared household so every tool reads the same value.
                    CatCareStore.shared.setHouseholdText(new, \.meetingPlace)
                    store.update { $0.familyMeetingMemo = new }
                }), axis: .vertical)
            }
            Section { EvacuationGuidelineLink() }
        }.navigationTitle("行き先と連絡先").navigationBarTitleDisplayMode(.inline)
            .toolChrome()
            .safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
    }
}

private struct EvacuationDestinationEditor: View {
    let id: UUID
    @ObservedObject var store: EvacuationStore
    @State private var deleteRequested = false
    @Environment(\.dismiss) private var dismiss
    private var place: EvacuationDestination? { store.plan.destinations.first { $0.id == id } }
    private func change(_ edit: (inout EvacuationDestination) -> Void) {
        store.update { plan in
            if let index = plan.destinations.firstIndex(where: { $0.id == id }) { edit(&plan.destinations[index]) }
        }
    }
    private func text(_ key: WritableKeyPath<EvacuationDestination, String>) -> Binding<String> {
        Binding(get: { place?[keyPath: key] ?? "" }, set: { new in change { $0.setText(key, new) } })
    }
    var body: some View {
        Form {
            if let place {
                Section {
                    TextField("施設名", text: text(\.name))
                    Picker("種類", selection: Binding(get: { place.kind }, set: { new in change { $0.kind = new } })) {
                        Text("選んでいない").tag(Optional<EvacuationDestination.Kind>.none)
                        ForEach(EvacuationDestination.Kind.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("evacuation-destination-kind")
                    TextField("住所（任意）", text: Binding(get: { place.address ?? "" }, set: { new in
                        change { $0.address = new.isEmpty ? nil : new }
                    }), axis: .vertical)
                        .textContentType(.fullStreetAddress)
                    TextField("電話番号（任意）", text: PhoneNumberInput.binding(text(\.telephone)))
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    TextField("確かめた受け入れの条件", text: text(\.conditions), axis: .vertical)
                    TextField("どこで確かめたか（任意）", text: text(\.source), axis: .vertical)
                // 11/8: no date per place; the tool has one 「最後に見直した日」.
                } header: { Text("行き先の候補") }
                footer: { Text("避難するときの空きは、そのときに施設に確かめてください。") }
                Section { Button("この候補を削除", role: .destructive) { deleteRequested = true } }
            }
        }.navigationTitle("候補を編集").navigationBarTitleDisplayMode(.inline)
            .toolChrome()
            .confirmationDialog("この候補を削除しますか？", isPresented: $deleteRequested, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    if store.update({ $0.destinations.removeAll { $0.id == id } }) { dismiss() }
                }
            }.safeAreaInset(edge: .bottom) { EvacuationSaveNotice(store: store) }
    }
}
