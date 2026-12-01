import SwiftUI

/// Integration boundary for the optional multi-cat experience. Every
/// membership is explicit and user-confirmed; this build does not perform
/// automatic individual-cat identification.
struct CatProfilesViewActions {
    var exportProfileDates: () throws -> Data
    var previewProfileImport: (Data) throws -> CatProfileImportPreview
    var importProfileDates: (CatProfileImportPreview) async -> Result<Bool, Error>
    var createProfile: (CatProfileDraftPresentation) async -> String?
    var updateName: (
        _ profileIdentifier: String,
        _ name: String
    ) async -> Bool
    var updateLifeDates: (
        _ profileIdentifier: String,
        _ dates: CatProfileLifeDatesPresentation
    ) async -> Bool
    var setKeyPhoto: (_ profileIdentifier: String, _ photoIdentifier: String) async -> Bool
    /// Links or unlinks one read-only, user-created Photos album. The result is
    /// false when PhotoKit or persistence rejects the selection.
    var setProfilePhotoAlbum: (
        _ profileIdentifier: String,
        _ albumIdentifier: String?
    ) async -> Bool
    var refreshPhotoAlbums: () async -> Void
    var confirmProfileMembership: (
        _ profileIdentifier: String,
        _ photoIdentifiers: [String]
    ) async -> Bool
    /// Marks only this profile as excluded. It must not alter another
    /// profile's membership or the household-wide exclusion state.
    var removeProfileMembership: (
        _ profileIdentifier: String,
        _ photoIdentifiers: [String]
    ) async -> Bool
    /// Replaces profile membership per photo. The per-photo map preserves
    /// mixed assignments when a batch selection contains different cats.
    var replacePhotoAssignments: (
        _ profileIdentifiersByPhotoIdentifier: [String: Set<String>]
    ) async -> Bool
    var excludeFromHousehold: (_ photoIdentifiers: [String]) async -> Void
    var restoreLegacyExclusions: (_ photoIdentifiers: [String]) async -> Void
    var deleteProfile: (_ profileIdentifier: String) async -> Bool
    /// The message the last failed action left (e.g. why an album cannot be
    /// linked), so a sheet can say it instead of failing silently.
    var currentErrorMessage: () -> String? = { nil }
    /// 11/15 並べ替え: this iPhone's own cats (not in the family notebook).
    var reorderProfiles: (_ profileIdentifiers: [String]) async -> Bool = { _ in false }

    static let noOp = CatProfilesViewActions(
        exportProfileDates: { throw CatProfileTransferError.notReady },
        previewProfileImport: { _ in throw CatProfileTransferError.notReady },
        importProfileDates: { _ in .failure(CatProfileTransferError.notReady) },
        createProfile: { _ in nil },
        updateName: { _, _ in false },
        updateLifeDates: { _, _ in false },
        setKeyPhoto: { _, _ in false },
        setProfilePhotoAlbum: { _, _ in false },
        refreshPhotoAlbums: {},
        confirmProfileMembership: { _, _ in false },
        removeProfileMembership: { _, _ in false },
        replacePhotoAssignments: { _ in false },
        excludeFromHousehold: { _ in },
        restoreLegacyExclusions: { _ in },
        deleteProfile: { _ in false }
    )
}

struct CatProfilesView: View {
    let presentation: CatProfilesPresentation
    let actions: CatProfilesViewActions
    var opensProfileSettings = false

    private enum OrganizationDestination: String, Identifiable {
        case unassigned
        var id: String { rawValue }
    }

    @State private var addsCat = false
    @State private var openedProfileIdentifier: String?
    @State private var organizationDestination: OrganizationDestination?
    @State private var showsAbout = false

    var body: some View {
        Form {
            if presentation.profiles.isEmpty {
                optionalSetupSection
            }
            if !presentation.profiles.isEmpty {
                profilesSection
            }
        }
        .navigationTitle(opensProfileSettings ? NSLocalizedString("猫のプロフィール", comment: "") : NSLocalizedString("猫ごとの写真", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { addsCat = true } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("猫を追加")
                .accessibilityIdentifier("cat-profile-add")

                organizationMenu
            }
        }
        .navigationDestination(item: $organizationDestination) { destination in
            switch destination {
            case .unassigned:
                UnassignedCatPhotosView(
                    photos: presentation.unassignedPhotos,
                    profiles: presentation.profiles,
                    actions: actions
                )
            }
        }
        .sheet(isPresented: $showsAbout) {
            NavigationStack {
                Form {
                    Section {
                        Text("写真を選んで、写っている猫にまとめられます。")
                    } footer: {
                        // 11/13: with one cat every cat photo is its own, so
                        // telling cats apart does not come up.
                        if presentation.profiles.count != 1 {
                            Text(CatIndividualRecognitionCopy.unavailable)
                        }
                    }
                }
                .navigationTitle("猫ごとの写真について")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("閉じる", systemImage: "xmark") { showsAbout = false }
                            .labelStyle(.iconOnly)
                    }
                }
            }
        }
        .addingCatProfile(isStarted: $addsCat, presentation: presentation, actions: actions) {
            openedProfileIdentifier = $0
        }
        .navigationDestination(item: $openedProfileIdentifier) { identifier in
            if let profile = presentation.profiles.first(where: { $0.identifier == identifier }) {
                profileDetail(profile)
            }
        }
        .onChange(of: presentation.profiles.map(\.identifier)) { _, identifiers in
            if let openedProfileIdentifier, !identifiers.contains(openedProfileIdentifier) {
                self.openedProfileIdentifier = nil
            }
        }
    }

    private var optionalSetupSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("猫ごとに写真を見返す")
                        .font(.headline)
                    Text("写真を1枚選んで、写っている猫に名前を付けます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "pawprint.fill")
                    .foregroundStyle(.tint)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var profilesSection: some View {
        Section {
            ForEach(presentation.profiles) { profile in
                Button {
                    openedProfileIdentifier = profile.identifier
                } label: {
                    HStack {
                        CatProfileRow(profile: profile)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cat-profile-open")
                .accessibilityHint(opensProfileSettings
                    ? NSLocalizedString("この子のプロフィールを開きます", comment: "")
                    : NSLocalizedString("この子の写真を開きます", comment: ""))
            }

        }
    }

    private var organizationMenu: some View {
        Menu {
            // 11/7: from 設定, sorting photos is the 写真 tab's 「未分類」, not a second list here.
            if !opensProfileSettings && !presentation.profiles.isEmpty && !presentation.unassignedPhotos.isEmpty {
                Button {
                    organizationDestination = .unassigned
                } label: {
                    Label("未分類の写真", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("cat-profiles-unassigned")
            }
            Button {
                showsAbout = true
            } label: {
                Label("猫ごとの写真について", systemImage: "info.circle")
            }
            .accessibilityIdentifier("cat-profiles-about")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("猫ごとの写真のメニュー")
        .accessibilityIdentifier("cat-profiles-more")
    }

    @ViewBuilder
    private func profileDetail(_ profile: CatProfilePresentation) -> some View {
        if opensProfileSettings {
            CatProfileDetailView(
                profile: profile,
                allProfiles: presentation.profiles,
                manualCandidatePhotos: profile.manualCandidatePhotos,
                photoAlbumOptions: presentation.photoAlbumOptions,
                actions: actions
            )
        } else {
            CatProfileConfirmedPhotosView(
                profile: profile,
                allProfiles: presentation.profiles,
                actions: actions,
                profileSettingsAlbumOptions: presentation.photoAlbumOptions
            )
        }
    }

}

#if DEBUG
/// In-memory UI fixture using the existing generated screenshot images.
/// No PhotoKit library, files, accounts, or production membership are changed.
@MainActor
struct CatProfilePhotoFlowFixture: View {
    @State private var names: [String] = []
    @State private var memberships: [String: Set<String>] = [:]
    @State private var rejectsNextAdd = true

    private let showsListFixture = CommandLine.arguments.contains("--cat-profile-list-fixture")

    init() {
        if CommandLine.arguments.contains("--cat-profile-list-fixture") {
            let sampleNames = ["ミケ", "ソラ"]
            _names = State(initialValue: sampleNames)
            _memberships = State(initialValue: Dictionary(uniqueKeysWithValues:
                zip(AppStoreScreenshotFixture.photos.prefix(2), sampleNames).map {
                    ($0.0.localIdentifier, Set([$0.1]))
                }
            ))
        }
    }

    private var photos: [CatProfilePhotoPresentation] {
        AppStoreScreenshotFixture.photos.prefix(3).map {
            CatProfilePhotoPresentation(
                localIdentifier: $0.localIdentifier,
                creationDate: $0.creationDate,
                catBoundingBox: $0.catBoundingBox,
                assignedProfileIdentifiers: memberships[$0.localIdentifier] ?? []
            )
        }
    }

    private var presentation: CatProfilesPresentation {
        CatProfilesPresentation(
            profiles: names.map { name in
                let confirmed = photos.filter { $0.assignedProfileIdentifiers.contains(name) }
                return CatProfilePresentation(
                    identifier: name, name: name,
                    coverPhoto: confirmed.first,
                    confirmedPhotos: confirmed,
                    manualCandidatePhotos: photos.filter { !$0.assignedProfileIdentifiers.contains(name) }
                )
            },
            unassignedPhotos: photos.filter { $0.assignedProfileIdentifiers.isEmpty },
            legacyExcludedPhotos: showsListFixture ? [
                LegacyExcludedCatPhotoPresentation(localIdentifier: AppStoreScreenshotFixture.photos[3].localIdentifier)
            ] : []
        )
    }

    private var actions: CatProfilesViewActions {
        var value = CatProfilesViewActions.noOp
        value.createProfile = { draft in
            guard !names.contains(draft.name) else { return nil }
            names.append(draft.name)
            if let identifier = draft.referencePhotoIdentifier {
                memberships[identifier, default: []].insert(draft.name)
            }
            return draft.name
        }
        value.confirmProfileMembership = { name, identifiers in
            if rejectsNextAdd {
                rejectsNextAdd = false
                return false
            }
            for identifier in identifiers { memberships[identifier, default: []].insert(name) }
            return true
        }
        value.replacePhotoAssignments = { assignments in
            for (identifier, names) in assignments { memberships[identifier] = names }
            return true
        }
        value.deleteProfile = { name in
            names.removeAll { $0 == name }
            for identifier in Array(memberships.keys) { memberships[identifier]?.remove(name) }
            return true
        }
        return value
    }

    var body: some View {
        NavigationStack {
            CatProfilesView(presentation: presentation, actions: actions)
        }
    }
}
#endif


/// 11/15 並べ替え: the cats in two groups when a home has both: the family
/// notebook's cats (one order for the whole family) and this iPhone's other
/// cats (its own order). A cat moves within its group only; the groups show
/// as two sections. Written once, with 完了, never per move.
struct CatOrderView: View {
    struct Row: Identifiable, Equatable {
        let id: String
        let name: String
        let photo: CatProfilePhotoPresentation?
        /// The family cat, or nil for a cat of this iPhone only.
        let familyCat: UUID?
    }

    let profiles: [CatProfilePresentation]
    let actions: CatProfilesViewActions
    @ObservedObject private var familyNotebook = FamilyNotebookPrototype.shared
    @ObservedObject private var care = CatCareStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var family: [Row] = []
    @State private var own: [Row] = []
    @State private var loaded = false
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        List {
            if !family.isEmpty {
                Section {
                    rows($family)
                } header: {
                    if !own.isEmpty { Text("家族の手帳") }
                }
            }
            if !own.isEmpty {
                Section {
                    rows($own)
                } header: {
                    if !family.isEmpty { Text("このiPhoneだけ") }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        // 11/25: rows stay put while the order is saved (a move then was lost).
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationTitle("並べ替え")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else {
                    Button("完了") { save() }
                        .accessibilityIdentifier("cat-order-done")
                }
            }
        }
        .alert("並べ替えられませんでした", isPresented: $failed) { Button("閉じる", role: .cancel) {} }
            message: { Text("少し待ってから、もう一度お試しください。") }
        .onAppear { if !loaded { load(); loaded = true } }
        .accessibilityIdentifier("cat-order")
    }

    private func rows(_ list: Binding<[Row]>) -> some View {
        ForEach(list.wrappedValue) { row in
            let index = list.wrappedValue.firstIndex(of: row) ?? 0
            HStack(spacing: 12) {
                CatProfileThumbnail(photo: row.photo)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                Text(row.name)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            // VoiceOver moves a cat without dragging.
            .accessibilityActions {
                if index > 0 { Button("上へ") { list.wrappedValue.swapAt(index, index - 1) } }
                if index < list.wrappedValue.count - 1 { Button("下へ") { list.wrappedValue.swapAt(index, index + 1) } }
            }
        }
        .onMove { list.wrappedValue.move(fromOffsets: $0, toOffset: $1) }
    }

    /// The family's cats in the family's order (a cat linked here shows with
    /// its photo), then this iPhone's other cats in their order.
    private func load() {
        let shared = familyNotebook.activeFamilyCats
        let order = familyNotebook.familyOrder.isEmpty ? shared.map(\.id) : familyNotebook.familyOrder
        var linked = Set<String>()
        family = order.compactMap { id -> Row? in
            guard let cat = shared.first(where: { $0.id == id }) else { return nil }
            let profileID = care.state?.cats.first(where: { $0.catID == cat.toolID && $0.deletedAt == nil })?.profileID
            let profile = profiles.first { $0.identifier == profileID?.uuidString }
            if let profile { linked.insert(profile.identifier) }
            let name = profile?.displayName ?? (cat.name.isEmpty ? NSLocalizedString("名前未設定の猫", comment: "") : cat.name)
            return Row(id: id.uuidString, name: name, photo: profile?.coverPhoto, familyCat: id)
        }
        own = profiles.filter { !linked.contains($0.identifier) }.map {
            Row(id: $0.identifier, name: $0.displayName, photo: $0.coverPhoto, familyCat: nil)
        }
    }

    private func save() {
        let familyOrder = family.compactMap(\.familyCat)
        let ownOrder = own.map(\.id)
        saving = true
        Task {
            var ok = true
            if familyOrder != familyNotebook.familyOrder, !familyOrder.isEmpty, !familyNotebook.familyOrder.isEmpty {
                do { try familyNotebook.reorderFamilyCats(familyOrder) } catch { ok = false }
            }
            let before = profiles.map(\.identifier).filter { ownOrder.contains($0) }
            if ok, ownOrder != before { ok = await actions.reorderProfiles(ownOrder) }
            saving = false
            if ok { dismiss() } else { failed = true }
        }
    }
}

private struct CatProfileRow: View {
    let profile: CatProfilePresentation

    var body: some View {
        HStack(spacing: 12) {
            CatProfileThumbnail(photo: profile.coverPhoto)
                .frame(width: 58, height: 58)

            VStack(alignment: .leading, spacing: 4) {
                Text(profile.displayName)
                    .font(.headline)
                Text(String(format: NSLocalizedString("%@枚", comment: ""), "\(profile.confirmedPhotoCount.formatted())"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Matching entrances to a cat's photos or albums; these navigate, not filter.
struct CatProfileNavigationLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let profile: CatProfilePresentation

    var body: some View {
        HStack(spacing: 8) {
            CatProfileThumbnail(photo: profile.coverPhoto)
                .frame(width: 28, height: 28)
                .clipShape(Circle())
            Text(profile.displayName)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }
}

struct CatProfileNavigationStrip<Links: View, More: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder var links: () -> Links
    @ViewBuilder var more: () -> More

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    links()
                    more()
                }
            } else {
                HStack(spacing: 8) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) { links() }
                    }
                    .scrollIndicators(.hidden)
                    more()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
    }
}

struct CatProfileThumbnail: View {
    let photo: CatProfilePhotoPresentation?

    var body: some View {
        Group {
            if let photo {
                PhotoAssetImageView(
                    localIdentifier: photo.localIdentifier,
                    catBoundingBox: photo.catBoundingBox,
                    targetPixelSize: CGSize(width: 240, height: 240),
                    targetAspectRatio: 1
                )
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "cat.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .aspectRatio(1, contentMode: .fill)
        .clipShape(RoundedRectangle(cornerRadius: 13))
    }
}

/// Optional scope control for album and photo surfaces. `everyone` is always
/// first and remains the default, so adding profiles never turns browsing into
/// a required setup step.
struct CatProfileScopePicker: View {
    let profiles: [CatProfilePresentation]
    @Binding var selection: CatProfileScopePresentation

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                scopeButton(
                    scope: .everyone,
                    title: NSLocalizedString("すべての猫", comment: ""),
                    photo: nil,
                    systemImage: "square.stack.3d.up.fill"
                )
                ForEach(profiles) { profile in
                    scopeButton(
                        scope: .profile(profile.identifier),
                        title: profile.displayName,
                        photo: profile.coverPhoto,
                        systemImage: nil
                    )
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 3)
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .onAppear(perform: normalizeSelection)
        .onChange(of: profiles.map(\.identifier)) { _, _ in
            normalizeSelection()
        }
    }

    private func scopeButton(
        scope: CatProfileScopePresentation,
        title: String,
        photo: CatProfilePhotoPresentation?,
        systemImage: String?
    ) -> some View {
        let isSelected = selection == scope
        return Button {
            selection = scope
        } label: {
            HStack(spacing: 7) {
                if let photo {
                    CatProfileThumbnail(photo: photo)
                        .frame(width: 30, height: 30)
                        .clipShape(Circle())
                } else if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .lineLimit(1)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                isSelected ? Color.accentColor : Color(.secondarySystemBackground),
                in: Capsule()
            )
            .overlay {
                if !isSelected {
                    Capsule().stroke(Color.secondary.opacity(0.20))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func normalizeSelection() {
        guard case let .profile(identifier) = selection,
              !profiles.contains(where: { $0.identifier == identifier }) else {
            return
        }
        selection = .everyone
    }
}

/// Adding a cat: a photo first when there are some, then the name. The new
/// cat's identifier is handed back once the sheets have closed, to open it.
/// Shared by the cat list and the 「＋」 on the ツール tab (11/7: that 「＋」
/// opened the list, where 「＋」 had to be pressed again).
private struct CatProfileCreationFlow: ViewModifier {
    @Binding var isStarted: Bool
    let presentation: CatProfilesPresentation
    let actions: CatProfilesViewActions
    /// 11/15: a family cat's name, when this registers that cat here.
    var initialName: String? = nil
    let created: (String) -> Void

    private struct CreationRequest: Identifiable {
        let id = UUID()
        let photoIdentifier: String?
    }

    @State private var creationRequest: CreationRequest?
    @State private var showsCreationPhotoPicker = false
    @State private var creationPhotoIdentifier: String?
    @State private var continuesProfileCreation = false
    @State private var createdProfileIdentifier: String?
    /// 11/14: at 10 living cats, one sentence and no form.
    @State private var showsLimit = false
    @AppStorage(CatFarewell.key) private var farewellJSON = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: isStarted) { _, started in
                guard started else { return }
                isStarted = false
                guard CatProfileLimit.canAdd(presentation.profiles.map(\.identifier),
                                             departed: ToolCatDeparture.departed(farewellJSON)) else {
                    showsLimit = true
                    return
                }
                creationPhotoIdentifier = nil
                continuesProfileCreation = false
                if presentation.profileCreationPhotos.isEmpty {
                    creationRequest = CreationRequest(photoIdentifier: nil)
                } else {
                    showsCreationPhotoPicker = true
                }
            }
            .sheet(isPresented: $showsCreationPhotoPicker, onDismiss: {
                if continuesProfileCreation {
                    continuesProfileCreation = false
                    creationRequest = CreationRequest(photoIdentifier: creationPhotoIdentifier)
                }
            }) {
                NavigationStack {
                    CatProfilePhotoPicker(
                        photos: presentation.profileCreationPhotos,
                        selectedIdentifier: nil,
                        choose: { identifier in
                            creationPhotoIdentifier = identifier
                            continuesProfileCreation = true
                            return true
                        }
                    )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("写真はあとで") {
                                continuesProfileCreation = true
                                showsCreationPhotoPicker = false
                            }
                        }
                    }
                }
            }
            .sheet(item: $creationRequest, onDismiss: {
                if let createdProfileIdentifier { created(createdProfileIdentifier) }
                createdProfileIdentifier = nil
            }) { request in
                AddCatProfileView(
                    referenceCandidates: presentation.profileCreationPhotos,
                    initialLifeReference: presentation.legacyLifeReference,
                    initialPhotoIdentifier: request.photoIdentifier,
                    initialName: initialName,
                    createProfile: actions.createProfile,
                    onCreated: { createdProfileIdentifier = $0 }
                )
                .id(request.id)
            }
            .alert(AppLimitCopy.catProfiles, isPresented: $showsLimit) {
                Button("閉じる", role: .cancel) {}
            }
    }
}

extension View {
    func addingCatProfile(isStarted: Binding<Bool>, presentation: CatProfilesPresentation,
                          actions: CatProfilesViewActions, initialName: String? = nil,
                          created: @escaping (String) -> Void) -> some View {
        modifier(CatProfileCreationFlow(isStarted: isStarted, presentation: presentation,
                                        actions: actions, initialName: initialName, created: created))
    }
}

private struct AddCatProfileView: View {
    let referenceCandidates: [CatProfilePhotoPresentation]
    let createProfile: (CatProfileDraftPresentation) async -> String?
    let onCreated: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    private let initialDraft: CatProfileDraftPresentation
    @State private var draft: CatProfileDraftPresentation
    @State private var isSaving = false
    @State private var showsPhotoPicker = false
    @State private var saveFailed = false

    init(
        referenceCandidates: [CatProfilePhotoPresentation],
        initialLifeReference: CatProfileLifeReferencePresentation?,
        initialPhotoIdentifier: String? = nil,
        initialName: String? = nil,
        createProfile: @escaping (CatProfileDraftPresentation) async -> String?,
        onCreated: @escaping (String) -> Void
    ) {
        self.referenceCandidates = referenceCandidates
        self.createProfile = createProfile
        self.onCreated = onCreated
        let initial = CatProfileDraftPresentation(name: initialName ?? "", lifeReference: initialLifeReference,
            referencePhotoIdentifier: initialPhotoIdentifier)
        initialDraft = initial
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("猫の名前", text: VisibleTextInput.catName($draft.name))
                        .accessibilityIdentifier("cat-profile-name")
                    if !referenceCandidates.isEmpty {
                        Button {
                            showsPhotoPicker = true
                        } label: {
                            HStack(spacing: 12) {
                                CatProfileThumbnail(photo: selectedPhoto)
                                    .frame(width: 58, height: 58)
                                Text(selectedPhoto == nil ? NSLocalizedString("この子の写真を選ぶ", comment: "") : NSLocalizedString("別の写真を選ぶ", comment: ""))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .accessibilityIdentifier("cat-profile-key-photo")
                    }
                }

                if let reference = draft.lifeReference {
                    Section {
                        LabeledContent(reference.kind.title) {
                            Text(reference.date, format: .dateTime.year().month().day())
                        }
                        Button("この日付は使わない") { draft.lifeReference = nil }
                    } footer: {
                        Text("前に入れた日付です。")
                    }
                }

                if saveFailed {
                    Section {
                        Text("追加できませんでした。もう一度お試しください。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle("この子を追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? NSLocalizedString("追加中…", comment: "") : NSLocalizedString("追加", comment: "")) {
                        isSaving = true
                        saveFailed = false
                        Task {
                            var cleaned = draft
                            cleaned.name = CatNameText.saving(draft.name) ?? ""
                            let identifier = await createProfile(cleaned)
                            isSaving = false
                            if let identifier {
                                onCreated(identifier)
                                dismiss()
                            } else {
                                saveFailed = true
                            }
                        }
                    }
                    .disabled(isSaving || CatNameText.saving(draft.name) == nil)
                    .accessibilityIdentifier("cat-profile-create")
                }
            }
            .sheet(isPresented: $showsPhotoPicker) {
                NavigationStack {
                    CatProfilePhotoPicker(
                        photos: referenceCandidates,
                        selectedIdentifier: draft.referencePhotoIdentifier,
                        choose: { identifier in
                            draft.referencePhotoIdentifier = identifier
                            return true
                        }
                    )
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .appRecordEditing(retainWhileHidden: draft != initialDraft || isSaving || showsPhotoPicker)
    }

    private var selectedPhoto: CatProfilePhotoPresentation? {
        referenceCandidates.first { $0.localIdentifier == draft.referencePhotoIdentifier }
    }
}

private struct ToolProfileActionsKey: EnvironmentKey {
    static let defaultValue = CatProfilesViewActions.noOp
}
private struct ToolProfilesPresentationKey: EnvironmentKey {
    static let defaultValue: CatProfilesPresentation? = nil
}
extension EnvironmentValues {
    var toolProfileActions: CatProfilesViewActions {
        get { self[ToolProfileActionsKey.self] }
        set { self[ToolProfileActionsKey.self] = newValue }
    }
    /// The cats, so 「猫を追加」 in a tool opens the same add screen as
    /// ツールの「＋」 (11/7). Nil where it is not given: the name-only alert.
    var toolProfilesPresentation: CatProfilesPresentation? {
        get { self[ToolProfilesPresentationKey.self] }
        set { self[ToolProfilesPresentationKey.self] = newValue }
    }
}

/// Every tool reads the same ordered profile list. Creation is an explicit user action.
struct ToolCatPicker<Legacy: View>: View {
    let profiles: [CatProfilePresentation]
    let select: (CatProfilePresentation) -> Void
    /// One sentence on what the tool is for, shown under the cats (11/8).
    var purpose: String? = nil
    @ViewBuilder var legacy: () -> Legacy
    @Environment(\.toolProfileActions) private var actions
    @Environment(\.toolProfilesPresentation) private var presentation
    @State private var addsCat = false
    @State private var addsCatWithPhoto = false
    @State private var name = ""
    @State private var failed = false
    @State private var busy = false
    @State private var showsLimit = false
    @AppStorage(CatFarewell.key) private var farewellJSON = ""
    var body: some View {
        Group {
            // 「猫」: the app shows no screen called 猫のプロフィール in ツール (11/7).
            Section {
                // A cat whose day was recorded (here or by the family) is
                // not offered for a new plan.
                ForEach(profiles.filter { !ToolCatDeparture.isDeparted(id: $0.identifier, in: farewellJSON) }) { profile in
                    // A row that opens the cat's page: black text and a chevron, like a link.
                    Button { select(profile) } label: {
                        HStack {
                            Label(profile.displayName, systemImage: "cat")
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("tool-profile-\(profile.identifier)")
                }
                Button("猫を追加", systemImage: "plus") {
                    // The same add screen as ツールの「＋」 when the cats are known.
                    if presentation != nil { addsCatWithPhoto = true }
                    else if !CatProfileLimit.canAdd(profiles.map(\.identifier),
                                                    departed: ToolCatDeparture.departed(farewellJSON)) {
                        showsLimit = true // 11/14: no name field at 10 cats
                    } else { name = ""; addsCat = true }
                }
                    .accessibilityIdentifier("tool-profile-add").disabled(busy)
                    .modifier(ToolAddCatFlow(isStarted: $addsCatWithPhoto, presentation: presentation, actions: actions))
            } header: { Text("猫") }
              footer: {
                if let purpose { Text(purpose).accessibilityIdentifier("tool-profile-purpose") }
            }
            legacy()
        }
        .alert("猫を追加", isPresented: $addsCat) {
            TextField("名前", text: VisibleTextInput.catName($name))
            Button("追加") {
                busy = true
                Task {
                    let value = CatNameText.saving(name) ?? ""
                    let id = await actions.createProfile(CatProfileDraftPresentation(name: value))
                    busy = false
                    if let id {
                        select(CatProfilePresentation(identifier: id, name: value, coverPhoto: nil,
                            confirmedPhotos: [], lifeReference: nil))
                    } else { failed = true }
                }
            }.disabled(CatNameText.saving(name) == nil)
            Button("キャンセル", role: .cancel) {}
        }
        .alert(AppLimitCopy.catProfiles, isPresented: $showsLimit) {
            Button("閉じる", role: .cancel) {}
        }
        .alert("この子を追加できませんでした", isPresented: $failed) {
            Button("閉じる", role: .cancel) {}
        } message: { Text("もう一度お試しください。") }
    }
}

/// ツールの「＋」's add screen inside a tool. The tool opens the new cat
/// itself: its list of cats changes (11/7).
private struct ToolAddCatFlow: ViewModifier {
    @Binding var isStarted: Bool
    let presentation: CatProfilesPresentation?
    let actions: CatProfilesViewActions
    @ViewBuilder func body(content: Content) -> some View {
        if let presentation {
            content.addingCatProfile(isStarted: $isStarted, presentation: presentation, actions: actions) { _ in }
        } else {
            content
        }
    }
}

/// A cat in the row at the top of a もしも tool.
struct ToolStripCat: Identifiable, Equatable {
    let id: String
    let name: String
    /// nil for a cat without a profile (one written only in a tool).
    let profile: CatProfilePresentation?
    /// Kept from the old lists, so the same identifier still finds the cat.
    let accessibilityIdentifier: String

    /// A cat whose farewell day is recorded. A tool never opens it by itself,
    /// since opening makes a new record; the row and lists leave it out too (11/7).
    /// 11/21: a cat without a profile and a day the family shared count too.
    func isDeparted(_ farewellJSON: String) -> Bool {
        ToolCatDeparture.isDeparted(id: profile?.identifier ?? id, in: farewellJSON)
    }
}

/// 11/21: the departed cats as the model counts them
/// (CatFarewell.departedIdentifiers: this iPhone's days and the family's),
/// with this iPhone's days read from the view's own @AppStorage copy so the
/// view redraws when one is recorded. Keys are a profile's identifier or
/// "tool-<id>" for a cat without a profile (CatHomeCat.farewellKey).
enum ToolCatDeparture {
    static func departed(_ farewellJSON: String) -> Set<String> {
        Set(CatFarewell.days(farewellJSON).keys).union(CatFarewell.familyDays.keys)
    }

    static func isDeparted(id: String, in farewellJSON: String) -> Bool {
        let keys = Set(departed(farewellJSON).map { $0.uppercased() })
        let key = id.uppercased()
        return keys.contains(key) || (UUID(uuidString: id) != nil && keys.contains("TOOL-" + key))
    }
}

/// The row of cats at the top of a もしも tool: round photo and name, the
/// chosen one ringed. Tapping switches the page in place. With one cat
/// there is nothing to choose, so the row stays away.
struct ToolCatStrip: View {
    let cats: [ToolStripCat]
    let selectedID: String?
    let select: (ToolStripCat) -> Void
    @AppStorage(CatFarewell.key) private var farewellJSON = ""

    /// A cat whose day was recorded leaves the row, unless its page is the
    /// one open. Its plans stay; only the row stops offering it.
    private var shown: [ToolStripCat] {
        cats.filter { cat in cat.id == selectedID || !cat.isDeparted(farewellJSON) }
    }

    var body: some View {
        let cats = shown
        if cats.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cats) { cat in
                        Button { select(cat) } label: { chip(cat) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(cat.name)
                            .accessibilityAddTraits(cat.id == selectedID ? .isSelected : [])
                            .accessibilityIdentifier(cat.accessibilityIdentifier)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(Color(.systemGroupedBackground))
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityIdentifier("tool-cat-strip")
        }
    }

    private func chip(_ cat: ToolStripCat) -> some View {
        let chosen = cat.id == selectedID
        return VStack(spacing: 4) {
            Group {
                if let profile = cat.profile {
                    CatProfileThumbnail(photo: profile.coverPhoto)
                } else {
                    Image(systemName: "cat")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.tertiarySystemFill))
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(Circle())
            .padding(3)
            Text(cat.name)
                .font(.caption.weight(chosen ? .bold : .regular))
                .foregroundStyle(chosen ? .primary : .secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 4)
        .frame(width: 72)
        // 11/7: the chosen cat sits on a filled card, not a blue ring; the
        // blue ring on the ツール tab means how much この子のこと is filled in.
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(chosen ? Color.primary.opacity(0.1) : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

@MainActor
enum ToolCatProfileLinker {
    static func care(_ id: UUID, profileID: String, care: CareHandoffStore, evacuation: EvacuationStore) -> Bool {
        guard let cat = care.plan.cats.first(where: { $0.id == id }),
              care.loadError == nil, care.saveError == nil, evacuation.loadError == nil, evacuation.saveError == nil else { return false }
        let matches = evacuation.plan.cats.filter { ($0.toolCatID ?? $0.id) == (cat.toolCatID ?? cat.id) }
        guard matches.count <= 1, matches.allSatisfy({ $0.profileID == nil || $0.profileID == cat.profileID || $0.profileID == profileID }) else { return false }
        if let counterpart = matches.first, !evacuation.linkProfile(profileID, to: counterpart.id) { return false }
        return care.linkProfile(profileID, to: id)
    }
    static func evacuation(_ id: UUID, profileID: String, care: CareHandoffStore, evacuation: EvacuationStore) -> Bool {
        guard let cat = evacuation.plan.cats.first(where: { $0.id == id }),
              care.loadError == nil, care.saveError == nil, evacuation.loadError == nil, evacuation.saveError == nil else { return false }
        let matches = care.plan.cats.filter { ($0.toolCatID ?? $0.id) == (cat.toolCatID ?? cat.id) }
        guard matches.count <= 1, matches.allSatisfy({ $0.profileID == nil || $0.profileID == cat.profileID || $0.profileID == profileID }) else { return false }
        if let counterpart = matches.first, !care.linkProfile(profileID, to: counterpart.id) { return false }
        return evacuation.linkProfile(profileID, to: id)
    }
}
