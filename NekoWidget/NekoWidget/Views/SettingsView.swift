import SwiftUI
import UIKit

#if DEBUG || INTERNAL_PRESENTATION
private struct DetectionSettingsSaveRequest: Equatable {
    let confidenceThreshold: Double
    let minimumAreaRatio: Double
}

#endif
/// 設定 → 「アカウントとデータを消す」: each thing that can be deleted, with
/// one line and its own screen and confirmation (11/7).
@MainActor
struct AccountDeletionChoicesView: View {
    static var isAvailable: Bool {
        GroupWindowClientProvider.production != nil || ManagedPreservationConfiguration.current.isEnabled
    }

    var body: some View {
        List {
            if let client = GroupWindowClientProvider.production {
                Section {
                    NavigationLink { GroupIdentityDeletionView(client: client) } label: {
                        Label("まどと家族の手帳のデータを消す", systemImage: "person.2.slash")
                    }
                    .accessibilityIdentifier("account-deletion-group-identity")
                } footer: {
                    Text("届けた写真も消します。")
                }
            }
            if ManagedPreservationConfiguration.current.isEnabled {
                Section {
                    NavigationLink { ManagedPreservationView(deletesAccount: true) } label: {
                        Label("自動保存のアカウントを消す", systemImage: "icloud.slash")
                    }
                    .accessibilityIdentifier("account-deletion-preservation")
                } footer: {
                    Text("自動保存で保存したものと、そのアカウントを消します。")
                }
            }
            // 11/8 (29): said once in the deletion flow, here, not on each screen.
            // 11/24 (B2): only to someone who has Plus or whose Plus is not confirmed yet.
            PlusCancelNoteGate {
                Section {
                    Link("サブスクリプションを管理", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                        .accessibilityIdentifier("account-deletion-subscriptions")
                } footer: {
                    Text("Plusは、ここで消しても解約されません。")
                }
            }
        }
        .navigationTitle("アカウントとデータを消す")
        // 11/26: inline; the large title was cut to 「アカウントとデータを…」.
        // The Plus note is one sentence: its row already says where to cancel.
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 設定 → 使い方 (11/24): the widget guide first, then the full guide on the web.
@MainActor
struct SettingsGuidePage: View {
    @State private var showsOnboardingReplay = false

    var body: some View {
        List {
            NavigationLink {
                WidgetPlacementGuidePage()
            } label: {
                Label("ウィジェットの置き方", systemImage: "rectangle.on.rectangle.angled")
            }
            .accessibilityIdentifier("settings-widget-placement-guide")
            Button { showsOnboardingReplay = true } label: {
                Label("初回案内をもう一度見る", systemImage: "arrow.counterclockwise")
            }
            .accessibilityIdentifier("settings-onboarding-replay")
            if let url = AppPublicLinksConfiguration.current.guideURL {
                Link(destination: url) {
                    ExternalLinkRow("ほかの使い方", systemImage: "book")
                }
                .accessibilityIdentifier("settings-guide-page")
            }
        }
        .fullScreenCover(isPresented: $showsOnboardingReplay) {
            OnboardingGuideReplay()
        }
        .navigationTitle("使い方")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct UsageSharingPage: View {
    @State private var enabled = UsageCounter.shared.isEnabled
    @State private var saveFailed = false

    var body: some View {
        List {
            Section {
                Toggle("利用統計を送る", isOn: Binding(
                    get: { enabled },
                    set: { requested in
                        UsageCounter.shared.setEnabled(requested)
                        enabled = UsageCounter.shared.isEnabled
                        saveFailed = requested && !enabled
                    }
                ))
                .accessibilityIdentifier("usage-sharing-switch")
                if saveFailed {
                    Text("設定を保存できなかったため、共有はオフのままです。")
                }
            } footer: {
                Text("アプリの改善のための統計です。オフでもすべての機能を使えます。")
            }
            Section("送る内容") {
                Text("機能ごとの利用回数、Plusや無料体験の利用状況、写真へのアクセス権、ウィジェットや家族の手帳の利用状況、猫やまどのおおよその数、アプリとiOSのバージョンを運営者に送ります。")
                Text("写真、猫の名前、メモの内容は送りません。")
            }
            Section("いつでも停止できます") {
                Text("オフにすると集計と送信を停止し、端末に残っている未送信の統計を削除します。すでに届いた統計は取り消せません。")
            }
        }
        .onAppear { enabled = UsageCounter.shared.isEnabled }
        .navigationTitle("利用統計の共有")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 設定 → 規約とポリシー (11/24): the three documents, two taps from 設定.
@MainActor
struct SettingsPoliciesPage: View {
    static var hasAny: Bool {
        AppPublicLinksConfiguration.current.privacyURL != nil || AppPublicLinksConfiguration.termsOfUseURL != nil
            || communityStandardsURL != nil
    }
    private static var communityStandardsURL: URL? {
        SharingAPIConfiguration.current.isReviewVisible ? SharingAPIConfiguration.current.communityStandardsURL : nil
    }

    var body: some View {
        List {
            if let url = AppPublicLinksConfiguration.current.privacyURL {
                Link(destination: url) {
                    ExternalLinkRow("プライバシーポリシー", systemImage: "doc.text")
                }
                .accessibilityIdentifier("settings-privacy-policy")
            }
            if let url = AppPublicLinksConfiguration.termsOfUseURL {
                Link(destination: url) {
                    ExternalLinkRow("利用規約", systemImage: "doc.plaintext")
                }
                .accessibilityIdentifier("settings-terms-of-use")
            }
            if let url = Self.communityStandardsURL {
                Link(destination: url) {
                    ExternalLinkRow("コミュニティ基準", systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("settings-community-standards")
            }
            Section("言語とタイムゾーンの使い方") {
                Text("のわの写真を切り替えるため、端末のタイムゾーンを送ります。")
                Text("家族の手帳の書き込みと代表写真の上限は、毎日、日本時間の午前0時にリセットされます。")
                    .accessibilityIdentifier("settings-notebook-daily-limits")
                Text("まどと手帳の通知を登録するときにアプリの言語を送ります。通知は日本語で届く場合があります。")
                    .accessibilityIdentifier("settings-language-push")
                Text("通報時の言語を送ります。返答は、今のアプリの言語で表示します。")
                    .accessibilityIdentifier("settings-language-reports")
                Text("「自動保存」に「お知らせメールの言語」があれば、保存期限メールの言語を選べます。言語を選んでも配信は始まりません。")
                    .accessibilityIdentifier("settings-language-email")
                Text("言語やタイムゾーンを変えても、共有相手は変わりません。")
                    .accessibilityIdentifier("settings-language-sharing")
            }
        }
        .navigationTitle("規約とポリシー")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The production settings sheet's presentation shell, also used by isolated UI fixtures.
struct SettingsSheetHost<Content: View>: View {
    let onClose: () -> Void
    private let content: Content

    init(onClose: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.onClose = onClose
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: onClose) {
                            Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("閉じる")
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }
}

/// The 設定 gear, with a mark while auto-save is stopped or failing (11/7: it
/// showed only inside 設定). Reads state already on this iPhone; no request.
@MainActor
struct SettingsGearIcon: View {
    @ObservedObject private var persistence = AppRecordPersistence.shared
    /// 11/24 (F2): written by 自動保存 when it was opened after Plus ended.
    @AppStorage(AppRecordPersistence.planEndSeenKey) private var planEndSeen = false
    private var stopped: Bool {
        guard ManagedPreservationConfiguration.current.isEnabled else { return false }
        // 11/20: settings that cannot be read as they are (P01–P03) leave
        // `enabled` unknown and saving stopped: the same dot, never silence.
        // 11/24 (F2): an ended Plus marks the gear until 自動保存 was opened;
        // the row keeps saying 「止まっています」.
        return persistence.settingsUnusable != nil
            || (persistence.enabled && ((persistence.planEnded && !planEndSeen) || persistence.needsAttention))
    }
    var body: some View {
        Image(systemName: "gearshape")
            .overlay(alignment: .topTrailing) {
                if stopped {
                    // 11/22 (1122n): a mark, not colour alone (the 7pt dot read as decoration).
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .orange)
                        .offset(x: 5, y: -5)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(stopped ? NSLocalizedString("自動保存が止まっています", comment: "") : "")
    }
}

/// 「自動保存」 with whether this iPhone is saving, so the row answers
/// the question before it is opened.
@MainActor
struct AutoSaveSettingsRow: View {
    @ObservedObject private var persistence = AppRecordPersistence.shared
    var body: some View {
        LabeledContent {
            Text(persistence.settingsUnusable != nil ? NSLocalizedString("保存できていません", comment: "")
                : !persistence.enabled ? NSLocalizedString("オフ", comment: "")
                : persistence.planEnded ? NSLocalizedString("止まっています", comment: "")
                : persistence.needsAttention ? NSLocalizedString("保存できていません", comment: "")
                // 11/16: the save server's pause for everyone, not this iPhone's failure.
                : persistence.showsIntakePaused ? AppRecordPersistence.intakePausedRowValue
                // 11/24: with when it last saved, when that is known.
                : AutoSaveRowWords.on(lastSaved: persistence.lastSavedAt, now: .now, calendar: .nekoGregorian))
        } label: {
            Label("自動保存", systemImage: "icloud")
        }
    }
}

/// 11/24: 「オン・今日 8:02」, 「オン・昨日 21:10」, 「オン・11月20日」; just
/// 「オン」 when no save time is known (a value that cannot be had is not shown).
enum AutoSaveRowWords {
    static func on(lastSaved: Date?, now: Date, calendar: Calendar) -> String {
        guard let lastSaved, lastSaved <= now.addingTimeInterval(60) else { return NSLocalizedString("オン", comment: "") }
        let time = lastSaved.formatted(Date.FormatStyle(date: .omitted, time: .shortened,
            locale: .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone))
        if calendar.isDate(lastSaved, inSameDayAs: now) { return String(format: NSLocalizedString("オン・今日 %@", comment: ""), "\(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(lastSaved, inSameDayAs: yesterday) { return String(format: NSLocalizedString("オン・昨日 %@", comment: ""), "\(time)") }
        let year = calendar.component(.year, from: lastSaved)
        if NekoDisplayLocale.usesEnglish {
            let day = NekoDisplayLocale.englishDay(month: calendar.component(.month, from: lastSaved),
                day: calendar.component(.day, from: lastSaved), year: year == calendar.component(.year, from: now) ? nil : year)
            return String(format: NSLocalizedString("オン・%@", comment: ""), day)
        }
        let monthDay = String(format: NSLocalizedString("%@月%@日", comment: ""), "\(calendar.component(.month, from: lastSaved))", "\(calendar.component(.day, from: lastSaved))")
        return year == calendar.component(.year, from: now) ? String(format: NSLocalizedString("オン・%@", comment: ""), "\(monthDay)") : String(format: NSLocalizedString("オン・%@年%@", comment: ""), "\(year)", "\(monthDay)")
    }
}

struct SettingsView: View {
    let settings: SettingsPresentation
    let detectionAccuracySample: DetectionAccuracySamplePresentation
    let highResolutionRecoverySample: DetectionAccuracySamplePresentation
    let hasPhotoAccess: Bool
    let isScanning: Bool
    let albumState: AlbumPresentationState
    let canUpdatePhotoLibraryAlbum: Bool
    let requestPhotoAccess: () -> Void
    let updatePhotoLibraryAlbum: () -> Void
    let savePhotoSettings: (PhotoRangePresentation, Int) async -> Void
    let saveDetectionSettings: (Double, Double) async -> Void
    let saveLifeReference: (CatLifeReference?) async -> Void
    let rescan: () async -> Void
    let excludedCatPhotos: [ExcludedCatPhotoPresentation]
    let photoSourceAlbums: [PhotoSourceAlbumOption]
    let photoSourceStatus: PhotoSourceAlbumStatus
    let isLimitedAccess: Bool
    let chooseMorePhotos: () -> Void
    let restoreCatCandidates: ([String]) async -> Void
    let selectPhotoSourceAlbum: (String?) async -> Void
    let refreshPhotoSourceAlbums: () async -> Void
    let exportJSON: () async -> URL?
    let catProfilesPresentation: CatProfilesPresentation
    let catProfilesActions: CatProfilesViewActions
    let privateWindowDisplayName: String
    let showWidgetPlacementGuide: () -> Void

    @State private var draft: SettingsPresentation
    @State private var isSaving = false
#if DEBUG || INTERNAL_PRESENTATION
    @State private var albumNoticeBlocked = false
#endif
    @State private var isPhotoSettingsSavePending = false
    @State private var settingsSaveTask: Task<Void, Never>?
    @State private var settingsSaveRevision = 0
    @State private var isSavingLifeReference = false
    @State private var isLifeReferenceSavePending = false
    @State private var lifeReferenceSaveTask: Task<Void, Never>?
    @State private var lifeReferenceSaveRevision = 0
#if DEBUG || INTERNAL_PRESENTATION
    @State private var isSavingDetectionSettings = false
#endif
#if DEBUG || INTERNAL_PRESENTATION
    @State private var pendingDetectionSettingsSave: DetectionSettingsSaveRequest?
#endif
    @State private var isRescanning = false
    @State private var showsFamilyNotebook = false
    /// 11/19: 機種変更, only once the relay's gate answered open (GroupRecoveryAvailability).
    @State private var deviceChangeOpen = false
    /// 11/24 (B3): 「ブロックした人」 only once someone is blocked (read from this iPhone).
    @State private var hasHiddenMembers = false
    @State private var hasOmikujiSlips = OmikujiSlipShelf.isShown()
    @ObservedObject private var familyNotebook = FamilyNotebookPrototype.shared
    @ObservedObject private var familySharing = FamilyNotebookSharing.shared
#if DEBUG || INTERNAL_PRESENTATION
    @State private var isExporting = false
    @State private var exportedFile: ExportedFile?
    @State private var showsMembershipPreview = false
    @AppStorage(AlbumPrototype.yearNowKey) private var albumYearNow = false
    @AppStorage(AlbumPrototype.slideshowKey) private var albumSlideshow = false
    @State private var cloudyWindowError: String?

#endif
    /// Only once there is a family to open or leave; making one stays in
    /// この子のこと (11/10: one place to start it).
    /// 11/15: asked to join and waiting to be let in (set by FamilyNotebookSharing).
    @AppStorage(FamilyNotebookAwaitingApproval.key) private var awaitsFamilyApproval = false
    /// 11/19: 機種変更 linked the notebook on this iPhone (FamilyNotebookServiceFactory).
    @State private var notebookRecoveryLinked = false
    private var showsFamilyNotebookRow: Bool { familyNotebook.hasFamily || awaitsFamilyApproval || awaitsRecoveredNotebook }
    private var showsBlockedRow: Bool { GroupWindowClientProvider.ui != nil && hasHiddenMembers }
    /// 11/19: the notebook's key has not reached this iPhone yet, or 機種変更
    /// linked it and its copy has not arrived (the app installed again).
    private var awaitsRecoveredNotebook: Bool {
        familySharing.state == .waitingForKeys || (notebookRecoveryLinked && familySharing.state != .notInFamily)
    }

    private var canOpenMembershipOffer: Bool {
        PlusOfferAvailability.isConfigured || PlusOfferAvailability.isLocalFirstRunTest
    }

    init(
        settings: SettingsPresentation,
        detectionAccuracySample: DetectionAccuracySamplePresentation,
        highResolutionRecoverySample: DetectionAccuracySamplePresentation,
        hasPhotoAccess: Bool,
        isScanning: Bool,
        albumState: AlbumPresentationState,
        canUpdatePhotoLibraryAlbum: Bool,
        requestPhotoAccess: @escaping () -> Void,
        updatePhotoLibraryAlbum: @escaping () -> Void,
        savePhotoSettings: @escaping (PhotoRangePresentation, Int) async -> Void,
        saveDetectionSettings: @escaping (Double, Double) async -> Void,
        saveLifeReference: @escaping (CatLifeReference?) async -> Void,
        rescan: @escaping () async -> Void,
        excludedCatPhotos: [ExcludedCatPhotoPresentation],
        photoSourceAlbums: [PhotoSourceAlbumOption],
        photoSourceStatus: PhotoSourceAlbumStatus,
        isLimitedAccess: Bool,
        chooseMorePhotos: @escaping () -> Void,
        restoreCatCandidates: @escaping ([String]) async -> Void,
        selectPhotoSourceAlbum: @escaping (String?) async -> Void,
        refreshPhotoSourceAlbums: @escaping () async -> Void,
        exportJSON: @escaping () async -> URL?,
        catProfilesPresentation: CatProfilesPresentation,
        catProfilesActions: CatProfilesViewActions,
        privateWindowDisplayName: String,
        showWidgetPlacementGuide: @escaping () -> Void
    ) {
        self.settings = settings
        self.detectionAccuracySample = detectionAccuracySample
        self.highResolutionRecoverySample = highResolutionRecoverySample
        self.hasPhotoAccess = hasPhotoAccess
        self.isScanning = isScanning
        self.albumState = albumState
        self.canUpdatePhotoLibraryAlbum = canUpdatePhotoLibraryAlbum
        self.requestPhotoAccess = requestPhotoAccess
        self.updatePhotoLibraryAlbum = updatePhotoLibraryAlbum
        self.savePhotoSettings = savePhotoSettings
        self.saveDetectionSettings = saveDetectionSettings
        self.saveLifeReference = saveLifeReference
        self.rescan = rescan
        self.excludedCatPhotos = excludedCatPhotos
        self.photoSourceAlbums = photoSourceAlbums
        self.photoSourceStatus = photoSourceStatus
        self.isLimitedAccess = isLimitedAccess
        self.chooseMorePhotos = chooseMorePhotos
        self.restoreCatCandidates = restoreCatCandidates
        self.selectPhotoSourceAlbum = selectPhotoSourceAlbum
        self.refreshPhotoSourceAlbums = refreshPhotoSourceAlbums
        self.exportJSON = exportJSON
        self.catProfilesPresentation = catProfilesPresentation
        self.catProfilesActions = catProfilesActions
        self.privateWindowDisplayName = privateWindowDisplayName
        self.showWidgetPlacementGuide = showWidgetPlacementGuide
        _draft = State(initialValue: settings)
    }

    var body: some View {
        Form {
            // 11/8: Plus first, as an account sits at the top of iOS 設定.
            // 11/24: 自動保存 (a Plus feature) is in the Plus section, not a
            // one-row 保存 section; a build without the Plus offer keeps 保存.
            if canOpenMembershipOffer {
                PlusSettingsSection { saveRow }
            } else {
                Section { saveRow } header: { Text("保存") }
            }

            Section {
                NavigationLink {
                    photoSettingsView
                } label: {
                    LabeledContent {
                        Text(photoSettingsSummary)
                    } label: {
                        Label("写真の表示と整理", systemImage: "photo.on.rectangle.angled")
                    }
                }
                AppAppearanceRow()
                notificationSettingsRow
                // 1/1: the slips received from the web's 猫おみくじ, only once
                // there is one.
                if hasOmikujiSlips {
                    NavigationLink { OmikujiSlipListPage() } label: {
                        Label("猫おみくじ", systemImage: "scroll")
                    }
                    .accessibilityIdentifier("settings-omikuji-slips")
                }
            } header: {
                Text("写真とウィジェット")
            }

            // Cats are added and opened from the ツール tab's row of faces only
            // (11/7: 猫のプロフィール here was a second door). The notebook and
            // the people hidden in まど are the two things shared with others.
            if showsFamilyNotebookRow || showsBlockedRow || deviceChangeOpen {
                Section {
                    if showsFamilyNotebookRow {
                        // The notebook from 設定 too, where leaving it is looked for (11/7).
                        Button { showsFamilyNotebook = true } label: {
                            // Reads like the rows around it, not like a tinted action,
                            // with the same 「›」 as its neighbours (11/7). Plain colors:
                            // `.primary` / `.tertiary` inside a list button resolve
                            // against the tint, and 346 showed both in blue (11/8).
                            HStack {
                                Label { Text("家族の手帳").foregroundStyle(Color.primary) } icon: {
                                    Image(systemName: "person.2.fill")
                                }
                                Spacer(minLength: 8)
                                // 11/19 (UI/UX 整理): the notebook's own words for
                                // the wait it is in, never the approval wait
                                // while the notebook is being received.
                                if !familyNotebook.hasFamily {
                                    Text(awaitsRecoveredNotebook
                                         ? FamilyNotebookWords.receiving : FamilyNotebookWords.awaitingApproval)
                                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                                }
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("settings-family-notebook")
                    }
                    if showsBlockedRow {
                        // 11/8: 「表示しない」 was folded into ブロック; un-blocking stays here.
                        NavigationLink { GroupHiddenMembersView() } label: {
                            Label("ブロックした人", systemImage: "hand.raised")
                        }
                        .accessibilityIdentifier("settings-group-hidden-members")
                    }
                    if deviceChangeOpen {
                        // 11/19: the same screen as the owner's trial; shown
                        // only while the relay's 機種変更 gate is open.
                        NavigationLink { GroupRecoveryLiveScreen(model: .connected()) } label: {
                            Label(GroupRecoveryWords.settingsEntry, systemImage: "iphone.and.arrow.forward")
                        }
                        .accessibilityIdentifier("settings-device-change")
                    }
                } header: {
                    Text("家族とまど")
                }
            }

            // The app's own pages and telling a friend, in one place.
            Section {
                guideLinkRow
                if let url = AppPublicLinksConfiguration.current.supportURL {
                    Link(destination: url) {
                        ExternalLinkRow("お問い合わせ", systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("settings-support-page")
                    if NekoDisplayLocale.usesEnglish {
                        Text("The support page is in Japanese. Please leave out private photos and invitation links.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                NavigationLink { UsageSharingPage() } label: {
                    Label("利用統計の共有", systemImage: "chart.bar")
                }
                .accessibilityIdentifier("settings-usage-sharing")
                // 11/24: the three documents behind one row, each two taps away.
                if SettingsPoliciesPage.hasAny {
                    NavigationLink { SettingsPoliciesPage() } label: {
                        Label("規約とポリシー", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("settings-policies")
                }
                // Telling a friend, from where people look for the app's own
                // things (11/6). Hidden until the App Store page exists.
                // 11/24: always this row; inviting to a まど is the まど's own 「招待する」 only.
                if let url = AppStoreListing.pageURL {
                    ShareLink(item: url, message: Text(AppStoreListing.recommendMessage)) {
                        Label { Text("ねこのまどを紹介する").foregroundStyle(Color.primary) } icon: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .accessibilityIdentifier("settings-recommend-app")
                    .simultaneousGesture(TapGesture().onEnded { UsageCounter.shared.count(.appRecommended) })  // Usage (11/7): ShareLink reports no completion
                }
                // 12/25: the store page's own review form, for someone who
                // wants to rate. Apple's prompt is still asked once, by itself.
                if let url = AppStoreListing.reviewURL {
                    Link(destination: url) {
                        ExternalLinkRow("App Storeで評価する", systemImage: "star")
                    }
                    .accessibilityIdentifier("settings-rate-app")
                }
            } header: {
                Text("ねこのまどについて")
            } footer: {
                // Read-only facts live in the footer, not in a row that looks tappable.
                // 11/14: with the build number, so a question can name it.
                Text(String(format: NSLocalizedString("ねこのまど バージョン %@（%@）", comment: ""), "\(appVersion)", "\(appBuild)"))
                    .accessibilityLabel(String(format: NSLocalizedString("ねこのまど バージョン %@、ビルド %@", comment: ""), "\(appVersion)", "\(appBuild)"))
                    .accessibilityIdentifier("settings-app-version")
            }

            // Deleting, in one row at the bottom (11/7: the まど ID and the
            // auto-save account were two rows in two places). App Review looks
            // for account deletion: one tap from 設定.
            if AccountDeletionChoicesView.isAvailable {
                Section {
                    NavigationLink { AccountDeletionChoicesView() } label: {
                        Label("アカウントとデータを消す", systemImage: "person.crop.circle.badge.xmark")
                    }
                    .accessibilityIdentifier("settings-account-deletion")
                }
            }

#if DEBUG || INTERNAL_PRESENTATION
            // Test builds only. Public builds show none of this (InternalBuildPresentationAvailability).
            if BillingSandboxOwnerEnrollmentAvailability.isAvailable
                || MembershipOfferPreviewAvailability.isAvailable
                || InternalBuildPresentationAvailability.isAvailable {
                Section {
                    if BillingSandboxOwnerEnrollmentAvailability.isAvailable {
                        NavigationLink("本人限定テストの端末確認") {
                            BillingSandboxOwnerEnrollmentView()
                        }.accessibilityIdentifier("settings-billing-owner-enrollment")
                    }
                    if MembershipOfferPreviewAvailability.isAvailable {
                        if !canOpenMembershipOffer {
                            Button {
                                showsMembershipPreview = true
                            } label: {
                                Label("Plusの画面のプレビュー", systemImage: "sparkles")
                            }
                            .accessibilityIdentifier("settings-membership-preview")
                        }

                    }
                    if InternalBuildPresentationAvailability.isAvailable {
                        // To see the clearing again today (test builds only). The
                        // cloudy window itself is chosen in the Widget's editor.
                        Button("くもりのまどを、きょうもう一度くもらせる") {
                            do {
                                try CloudyWindowStore.shared.cloudTodayAgain()
                                cloudyWindowError = nil
                                NotificationCenter.default.post(name: .cloudyWindowConfigurationChanged, object: nil)
                            } catch {
                                cloudyWindowError = "くもらせられませんでした。もう一度お試しください。"
                            }
                        }
                        .accessibilityIdentifier("settings-cloudy-again")
                        if let cloudyWindowError {
                            Text(cloudyWindowError).foregroundStyle(.red)
                        }
                        // The album's test tools (the album itself is always on here: Version1).
                        if Version1.isOn {
                            Toggle("1 年の作品をいま届ける（12/6 を待たない）", isOn: $albumYearNow)
                                .accessibilityIdentifier("settings-album-year-now")
                            Toggle("月と年の作品をスライドショーで見る（前の形）", isOn: $albumSlideshow)
                                .accessibilityIdentifier("settings-album-slideshow")
                            Button("届いた作品を、届いたばかりに戻す") { AlbumPrototype.cloudLatestAgain() }
                                .accessibilityIdentifier("settings-album-cloud-again")
                            // Shows on screen too; a tap on it opens the album tab.
                            Button("「作品がとどきました」の通知を 5 秒後に出す") {
                                Task { albumNoticeBlocked = !(await AlbumArrivalNotice.tryNow()) }
                            }
                            .accessibilityIdentifier("settings-album-notice-try")
                            if albumNoticeBlocked {
                                Text("通知が許可されていないため出せません。iPhone の設定 → ねこのまど → 通知 で許可できます。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        NavigationLink("機種変更の小さな試験") { KeychainSyncProbeView() }
                            .accessibilityIdentifier("settings-keychain-sync-probe")
                        // 機種変更の画面を、見本の状態で見る（発行が OFF の間の入口はここだけ）。
                        NavigationLink("機種変更の画面（見本）") { GroupRecoveryGallery() }
                            .accessibilityIdentifier("settings-group-recovery-gallery")
                        NavigationLink("猫の見分けを測る（テスト用）") { CatIdentityMeasureView() }
                            .accessibilityIdentifier("settings-cat-identity-measure")
#if INTERNAL_PRESENTATION
                        if OwnerTwoDeviceTrialConfiguration.current != nil {
                            NavigationLink("2台試験の端末確認") { OwnerTwoDeviceEnrollmentView() }
                        }
#endif
                        NavigationLink {
                            advancedDiagnosticsView
                        } label: {
                            Label("診断情報", systemImage: "wrench.and.screwdriver")
                        }
                        .accessibilityIdentifier("settings-internal-diagnostics")
                    }
                } header: {
                    Text("テスト用")
                } footer: {
                    Text("テスト用の版にだけ出ます。公開する版には出ません。")
                }
            }
#endif
        }
        .navigationTitle("設定")
        .sheet(isPresented: $showsFamilyNotebook) { FamilyNotebookView() }
        // 11/19: nothing while 機種変更 is closed at the relay or not known.
        .task { deviceChangeOpen = await GroupRecoveryAvailability.isOpen() }
        // Read again each time 設定 shows, so un-blocking the last person removes the row.
        .task {
            hasHiddenMembers = GroupHiddenMembersView.hasHiddenMembers(await GroupWindowLocalPhotoStore.shared.knownWindows())
        }
        // Read again each time 設定 shows: a slip received, or all of them removed.
        .onAppear { hasOmikujiSlips = OmikujiSlipShelf.isShown() }
        .task(id: familySharing.state) { notebookRecoveryLinked = FamilyNotebookServiceFactory.hasRecoveryLink() }
#if DEBUG || INTERNAL_PRESENTATION
        .sheet(isPresented: $showsMembershipPreview) {
            MembershipOfferSheet(model: .preview(), context: .settings) { _ in
                showsMembershipPreview = false
            }
        }
#endif
        .onChange(of: settings) { oldSettings, newSettings in
            // Each settings section saves independently. Merge incoming values
            // field by field so one completed save cannot erase a still-pending
            // edit made in another section.
            let currentDraft = draft
            let preservesRange = (
                currentDraft.range != oldSettings.range
                    || currentDraft.albumLimit != oldSettings.albumLimit
                    || isPhotoSettingsSavePending
            ) && (
                currentDraft.range != newSettings.range
                    || currentDraft.albumLimit != newSettings.albumLimit
            )
            let preservesLifeReference = (
                currentDraft.catLifeReference != oldSettings.catLifeReference
                    || isLifeReferenceSavePending
            ) && currentDraft.catLifeReference != newSettings.catLifeReference
#if DEBUG || INTERNAL_PRESENTATION
            let preservesDetection = (
                !detectionSettingsMatch(currentDraft, oldSettings)
                    || pendingDetectionSettingsSave != nil
            ) && !detectionSettingsMatch(currentDraft, newSettings)
#endif
            var mergedDraft = newSettings

            if preservesRange {
                mergedDraft.range = currentDraft.range
                mergedDraft.albumLimit = currentDraft.albumLimit
            }
            if preservesLifeReference {
                mergedDraft.catLifeReference = currentDraft.catLifeReference
            }
#if DEBUG || INTERNAL_PRESENTATION
            if preservesDetection {
                mergedDraft.confidenceThreshold = currentDraft.confidenceThreshold
                mergedDraft.minimumAreaRatio = currentDraft.minimumAreaRatio
            }
#endif
            draft = mergedDraft
#if DEBUG || INTERNAL_PRESENTATION
            if let request = pendingDetectionSettingsSave,
               detectionSettingsMatch(request, newSettings) {
                pendingDetectionSettingsSave = nil
            }
#endif
        }
        .onChange(of: draft.catLifeReference) { _, newValue in
            scheduleLifeReferenceSave(newValue)
        }
        .onChange(of: draft.range) { _, _ in
            schedulePhotoSettingsSave()
        }
        .onChange(of: draft.albumLimit) { _, _ in
            schedulePhotoSettingsSave()
        }
#if DEBUG || INTERNAL_PRESENTATION
        .sheet(item: $exportedFile, onDismiss: cleanupVerificationExport) { file in
            ActivityView(activityItems: [file.url])
                .presentationDetents([.medium, .large])
        }
        .onDisappear(perform: cleanupVerificationExport)
#endif
    }

    /// 「1.0（374）」: the version and the build, no OS requirement (11/14).
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    /// 11/23: only what differs from the start (all photos, every period);
    /// nothing for someone who changed nothing.
    private var photoSettingsSummary: String {
        guard hasPhotoAccess else { return NSLocalizedString("許可していません", comment: "") }
        var changed: [String] = []
        if isLimitedAccess { changed.append(NSLocalizedString("選んだ写真だけ", comment: "")) }
        if settings.range != .all { changed.append(settings.range.displayTitle) }
        return changed.joined(separator: NSLocalizedString("・", comment: ""))
    }

    // 11/11: 使い方・通知, kept out of `body` (type-check time).
    // 11/24: 使い方 opens a page whose first row is 「ウィジェットの置き方」.
    private var guideLinkRow: some View {
        NavigationLink { SettingsGuidePage() } label: {
            Label("使い方", systemImage: "book")
        }
        .accessibilityIdentifier("settings-guide")
    }

    /// 保存: 自動保存 with its state, or (a build without 自動保存) the profile
    /// file as the only way to move to a new iPhone (11/7).
    @ViewBuilder private var saveRow: some View {
        if ManagedPreservationConfiguration.current.isEnabled {
            NavigationLink {
                AppRecordSettingsView(profileTransfer: (actions: catProfilesActions,
                                                        hasProfiles: !catProfilesPresentation.profiles.isEmpty))
            } label: { AutoSaveSettingsRow() }
                .accessibilityIdentifier("settings-managed-preservation")
        } else {
            NavigationLink {
                CatProfileTransferView(actions: catProfilesActions,
                    hasProfiles: !catProfilesPresentation.profiles.isEmpty)
            } label: {
                Label("プロフィールの引き継ぎ", systemImage: "arrow.triangle.2.circlepath")
            }
            .accessibilityIdentifier("settings-cat-profile-transfer")
        }
    }

    // Leaves the app like the links below, so it reads like them: words in
    // the text color (ExternalLinkRow sets `Color.primary`), only the icon tinted.
    private var notificationSettingsRow: some View {
        Button {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                UIApplication.shared.open(url)
            }
        } label: {
            ExternalLinkRow("通知", systemImage: "bell")
        }
        .accessibilityIdentifier("settings-notifications")
    }

    private var photoSettingsView: some View {
        Form {
            Section {
                if hasPhotoAccess {
                    if isLimitedAccess {
                        SettingsActionRow(NSLocalizedString("写真を追加・変更", comment: ""), systemImage: "photo.badge.plus", action: chooseMorePhotos)
                    } else {
                        // 11/8: the section had a header and no row with full access.
                        SettingsActionRow(NSLocalizedString("iPhoneの設定で変える", comment: ""), systemImage: "gearshape") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .accessibilityIdentifier("settings-photo-access-change")
                    }
                } else {
                    SettingsActionRow(NSLocalizedString("写真へのアクセスを許可", comment: ""), systemImage: "photo", action: requestPhotoAccess)
                        .accessibilityIdentifier("settings-photo-permission")
                }
            } header: {
                Text("写真へのアクセス")
            } footer: {
                // Nothing to add when every photo can be used (11/8).
                if !hasPhotoAccess {
                    Text("写真へのアクセスを許可していません。")
                } else if isLimitedAccess {
                    Text("選んだ写真だけを使っています。")
                }
            }

            Section {

                NavigationLink {
                    PhotoSourceAlbumSelectionView(
                        albums: photoSourceAlbums,
                        status: photoSourceStatus,
                        isScanning: isScanning,
                        selectSourceAlbum: selectPhotoSourceAlbum,
                        isLimitedAccess: isLimitedAccess,
                        chooseMorePhotos: chooseMorePhotos
                    )
                    .task { await refreshPhotoSourceAlbums() }
                } label: {
                    LabeledContent("使う写真", value: sourceSummary)
                }
                .accessibilityIdentifier("settings-photo-source")

                NavigationLink {
                    CatCandidateCurationView(
                        excludedPhotos: excludedCatPhotos,
                        sourceAlbums: photoSourceAlbums,
                        sourceStatus: photoSourceStatus,
                        isLimitedAccess: isLimitedAccess,
                        isScanning: isScanning,
                        chooseMorePhotos: chooseMorePhotos,
                        restoreCatCandidates: restoreCatCandidates,
                        selectSourceAlbum: selectPhotoSourceAlbum,
                        refreshSourceAlbums: refreshPhotoSourceAlbums,
                        showsSourceSettings: false
                    )
                } label: {
                    LabeledContent(
                        NSLocalizedString("出さない写真", comment: ""),
                        value: excludedCatPhotos.isEmpty
                            ? NSLocalizedString("なし", comment: "")
                            : NekoDisplayLocale.photoCount(excludedCatPhotos.count.formatted())
                    )
                }
                .accessibilityIdentifier("settings-excluded-photos")

                // Which cat photos the Widget may show; the scan itself covers every photo.
                Picker("ウィジェットに出す写真", selection: $draft.range) {
                    ForEach(PhotoRangePresentation.allCases) { range in
                        Text(range.displayTitle).tag(range)
                    }
                }
            } header: {
                Text("表示と整理")
            }

            Section {
                SettingsActionRow(isRescanning || isScanning ? NSLocalizedString("探しています…", comment: "") : NSLocalizedString("写真を最初から探し直す", comment: ""),
                                  systemImage: "arrow.clockwise") {
                    Task {
                        isRescanning = true
                        await rescan()
                        isRescanning = false
                    }
                }
                .disabled(isRescanning || isScanning || !hasPhotoAccess)
            } header: {
                Text("困ったとき")
            }

        }
        .navigationTitle("写真の表示と整理")
        .navigationBarTitleDisplayMode(.inline)
    }

#if DEBUG || INTERNAL_PRESENTATION
    private var advancedDiagnosticsView: some View {
        Form {
            Section {
                Label("通常は変更する必要はありません", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent(
                        "猫の信頼度",
                        value: draft.confidenceThreshold.formatted(.percent.precision(.fractionLength(0)))
                    )
                    Slider(value: $draft.confidenceThreshold, in: 0.5...0.95, step: 0.01)
                        .disabled(isSavingDetectionSettings)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent(
                        "ウィジェットの最小面積",
                        value: draft.minimumAreaRatio.formatted(.percent.precision(.fractionLength(0)))
                    )
                    Slider(value: $draft.minimumAreaRatio, in: 0.01...0.3, step: 0.01)
                        .disabled(isSavingDetectionSettings)
                }
                .padding(.vertical, 4)

                if hasUnsavedDetectionSettings {
                    Label("未保存の変更があります", systemImage: "circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Button {
                    Task { await persistDetectionSettings() }
                } label: {
                    Label(
                        isSavingDetectionSettings ? "保存中…" : "検出設定を適用",
                        systemImage: "checkmark.circle"
                    )
                }
                .disabled(
                    isSavingDetectionSettings
                        || isSaving
                        || isPhotoSettingsSavePending
                        || isSavingLifeReference
                        || isLifeReferenceSavePending
                        || draft.catLifeReference != settings.catLifeReference
                        || !hasUnsavedDetectionSettings
                )
            } header: {
                Text("検出の調整")
            } footer: {
                Text("初期値は信頼度70%、ウィジェットの最小面積8%です。信頼度を変えたときだけ、最初から探し直す必要があります。")
            }

            Section {
                NavigationLink {
                    DetectionAccuracySampleView(sample: detectionAccuracySample)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ランダム100枚を確認")
                            Text(sampleSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "checklist")
                    }
                }
                .disabled(!canReviewDetectionAccuracySample)

                if highResolutionRecoverySample.snapshotIsFinal,
                   !highResolutionRecoverySample.items.isEmpty {
                    NavigationLink {
                        DetectionAccuracySampleView(
                            sample: highResolutionRecoverySample,
                            navigationTitle: "2048再試行の確認",
                            reviewInstruction: "猫が写っているかを確認してください。結果はこの画面では保存しません。"
                        )
                    } label: {
                        LabeledContent(
                            "2048再試行で増えた写真",
                            value: "上位\(highResolutionRecoverySample.items.count.formatted())枚"
                        )
                    }
                }
            } header: {
                Text("検出結果の確認")
            } footer: {
                Text(detectionAccuracySampleFooter)
            }

            Section {
                Button {
                    Task {
                        isExporting = true
                        cleanupVerificationExport()
                        if let url = await exportJSON() {
                            exportedFile = ExportedFile(url: url)
                        }
                        isExporting = false
                    }
                } label: {
                    Label(isExporting ? "JSONを作成中…" : "検証データをJSONで書き出す", systemImage: "square.and.arrow.up")
                }
                .disabled(isExporting)
            } header: {
                Text("検証データ")
            } footer: {
                Text("サポートへ調査情報を渡す必要があるときだけ使います。")
            }

            Section {
                NavigationLink {
                    LogView()
                } label: {
                    Label("診断ログを見る", systemImage: "stethoscope")
                }
            } header: {
                Text("ログ")
            } footer: {
                Text("アプリとウィジェットのログを統合表示します。写真自体やPhotoKitの識別子全文は記録しません。")
            }
        }
        .navigationTitle("診断情報")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var hasUnsavedDetectionSettings: Bool {
        draft.confidenceThreshold != settings.confidenceThreshold
            || draft.minimumAreaRatio != settings.minimumAreaRatio
    }

    @MainActor
    private func persistDetectionSettings() async {
        guard hasUnsavedDetectionSettings else { return }
        let requestedConfidence = draft.confidenceThreshold
        let requestedMinimumArea = draft.minimumAreaRatio
        let request = DetectionSettingsSaveRequest(
            confidenceThreshold: requestedConfidence,
            minimumAreaRatio: requestedMinimumArea
        )

        pendingDetectionSettingsSave = request
        isSavingDetectionSettings = true
        defer { isSavingDetectionSettings = false }
        await saveDetectionSettings(requestedConfidence, requestedMinimumArea)
        if pendingDetectionSettingsSave == request {
            pendingDetectionSettingsSave = nil
        }
    }

    private var canReviewDetectionAccuracySample: Bool {
        detectionAccuracySample.snapshotIsFinal
            && !detectionAccuracySample.items.isEmpty
    }

#endif
    private var lifeReferenceKind: Binding<CatLifeReferenceKind?> {
        Binding(
            get: { draft.catLifeReference?.kind },
            set: { kind in
                guard let kind else {
                    draft.catLifeReference = nil
                    return
                }
                if let existing = draft.catLifeReference {
                    draft.catLifeReference = CatLifeReference(
                        kind: kind,
                        date: existing.date
                    )
                } else if let today = CatLifeDate(date: .now) {
                    draft.catLifeReference = CatLifeReference(kind: kind, date: today)
                }
            }
        )
    }

    private var lifeReferenceDate: Binding<Date> {
        Binding(
            get: { draft.catLifeReference?.date.date() ?? .now },
            set: { date in
                guard let kind = draft.catLifeReference?.kind,
                      let value = CatLifeDate(date: date) else { return }
                draft.catLifeReference = CatLifeReference(kind: kind, date: value)
            }
        )
    }

    private func lifeReferenceKindTitle(_ kind: CatLifeReferenceKind) -> String {
        switch kind {
        case .birthday: NSLocalizedString("誕生日", comment: "")
        case .adoptionDay: NSLocalizedString("迎えた日", comment: "")
        }
    }

    private func scheduleLifeReferenceSave(_ value: CatLifeReference?) {
        lifeReferenceSaveRevision += 1
        let revision = lifeReferenceSaveRevision
        lifeReferenceSaveTask?.cancel()
        guard value != settings.catLifeReference else {
            isSavingLifeReference = false
            isLifeReferenceSavePending = false
            lifeReferenceSaveTask = nil
            return
        }
        isLifeReferenceSavePending = true
        lifeReferenceSaveTask = Task { @MainActor in
            // Coalesce the DatePicker's rapid intermediate values before any
            // disk write. 150 ms is imperceptible after a calendar selection
            // but makes cancellation guarantee that only the latest day saves.
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            isSavingLifeReference = true
            await saveLifeReference(value)
            guard !Task.isCancelled, revision == lifeReferenceSaveRevision else { return }
            isSavingLifeReference = false
            isLifeReferenceSavePending = false
            lifeReferenceSaveTask = nil
        }
    }

#if DEBUG || INTERNAL_PRESENTATION
    private func detectionSettingsMatch(
        _ lhs: SettingsPresentation,
        _ rhs: SettingsPresentation
    ) -> Bool {
        abs(lhs.confidenceThreshold - rhs.confidenceThreshold) < 0.000_001
            && abs(lhs.minimumAreaRatio - rhs.minimumAreaRatio) < 0.000_001
    }

    private func detectionSettingsMatch(
        _ request: DetectionSettingsSaveRequest,
        _ settings: SettingsPresentation
    ) -> Bool {
        abs(request.confidenceThreshold - settings.confidenceThreshold) < 0.000_001
            && abs(request.minimumAreaRatio - settings.minimumAreaRatio) < 0.000_001
    }

#endif
    private func schedulePhotoSettingsSave() {
        settingsSaveRevision += 1
        let revision = settingsSaveRevision
        let requestedRange = draft.range
        let requestedAlbumLimit = draft.albumLimit
        let hadSaveInFlight = isSaving
        settingsSaveTask?.cancel()
        guard hadSaveInFlight
                || requestedRange != settings.range
                || requestedAlbumLimit != settings.albumLimit else {
            isSaving = false
            isPhotoSettingsSavePending = false
            settingsSaveTask = nil
            return
        }

        isPhotoSettingsSavePending = true
        settingsSaveTask = Task { @MainActor in
            // Coalesce segmented-control and Stepper changes while keeping the
            // page free of a second, easy-to-miss save convention.
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            isSaving = true
            // The app layer merges only these two fields into its latest
            // canonical settings. A concurrent birthday or detector save can
            // therefore never be restored to an older whole-form snapshot.
            await savePhotoSettings(requestedRange, requestedAlbumLimit)
            guard !Task.isCancelled, revision == settingsSaveRevision else { return }
            isSaving = false
            isPhotoSettingsSavePending = false
            settingsSaveTask = nil
        }
    }

#if DEBUG || INTERNAL_PRESENTATION
    private var sampleSummary: String {
        if !detectionAccuracySample.snapshotIsFinal {
            return "全件スキャンの確定後に利用できます"
        }
        return "確定標本 \(detectionAccuracySample.items.count.formatted())枚"
    }

#endif
    private var sourceSummary: String {
        switch photoSourceStatus {
        case .allLibrary:
            NSLocalizedString("すべての写真", comment: "")
        case .selected:
            NSLocalizedString("選んだアルバム", comment: "")
        case .unavailable:
            NSLocalizedString("見つかりません", comment: "")
        }
    }

#if DEBUG || INTERNAL_PRESENTATION
    private var detectionAccuracySampleFooter: String {
        if !detectionAccuracySample.snapshotIsFinal {
            return "速報中や再スキャン待ちの標本は固定されません。全件の確定後に確認してください。"
        }
        if detectionAccuracySample.items.isEmpty {
            return "確定結果に検出写真がないため、確認できる標本はありません。"
        }
        return "検証JSONと同じSHA-256順位です。機械判定値は目視を誘導しないよう隠し、人手ラベルは外部表へ記録します。"
    }

    private func cleanupVerificationExport() {
        TemporaryExportFileLifecycle.removeManagedFile(at: exportedFile?.url)
        exportedFile = nil
    }
#endif
}

#if DEBUG || INTERNAL_PRESENTATION
/// Static product-review surface for ADR-015. It deliberately owns no model,
/// credential store, URLSession, or persistence. Shipping this view does not
/// enable pairing, upload, APNs, or Widget synchronization.
struct SharingReviewPreviewView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("プレビュー・送信されません", systemImage: "eye")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text("ここでは招待、送信、同期、鍵の作成を行いません。「今の一枚」の実際の画面構成と流れを安全に確認できます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))

                familyWindowMock

                reviewSection("\(PrivateWindowDisplayName.fallback)をはじめる", systemImage: "person.2.fill") {
                    Text("信頼できる相手を1人招待し、同じまどを見ます。家族に限らず、公開フィード、検索、フォローもありません。")
                        .font(.subheadline)

                    HStack {
                        Button("まどをつくる") {}
                            .buttonStyle(.borderedProminent)
                            .disabled(true)
                        Button("招待で入る") {}
                            .buttonStyle(.bordered)
                            .disabled(true)
                    }

                    Label("無料では非公開のまど1つ", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                reviewSection("今の一枚を届ける", systemImage: "paperplane.fill") {
                    Text("猫を待たせないため、アプリ内カメラではなく標準カメラと写真アプリから届けます。")
                        .font(.subheadline)

                    flowStep(1, title: "標準カメラで撮る", detail: "または写真アプリで1枚を選ぶ")
                    flowStep(2, title: "共有ボタンを押す", detail: "共有先から「ねこのまど」を選ぶ")
                    flowStep(3, title: "写真と届け先を確認する", detail: "この端末へ短時間だけ一時保存する。まだ送信されない")
                    flowStep(4, title: "「ねこのまど」を開く", detail: "届け先のまどを確認し、安全確認・暗号化をして届ける")

                    Label("無料の送信枠は1日5枚", systemImage: "paperplane.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                reviewSection("今後の追加候補・まだ使えません", systemImage: "photo.stack") {
                    Text("まどを作るときは候補を最大20枚並べ、送る写真を一度確認します。確認せずに過去写真を送りません。")
                        .font(.subheadline)
                    Text("最初の20枚は、1つのまどにつき最初の1回だけです。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Toggle("毎日1枚、思い出を届ける", isOn: .constant(false))
                        .disabled(true)
                    Text("既定はOFF。自分でONにした場合だけ、過去写真から1日1枚を届けます。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Label("届いた一枚をウィジェットへ一時的に優先表示", systemImage: "rectangle.on.rectangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label("自分が届けた写真も一覧で見返す", systemImage: "clock.arrow.2.circlepath")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                reviewSection("届いた写真", systemImage: "sparkles.rectangle.stack") {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.secondary.opacity(0.16))
                            .frame(width: 82, height: 82)
                            .overlay {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.title)
                                    .foregroundStyle(.secondary)
                            }

                        VStack(alignment: .leading, spacing: 5) {
                            Label("いま届いた・\(PrivateWindowDisplayName.fallback)", systemImage: "sparkles")
                                .font(.subheadline.weight(.semibold))
                            Text("新しい一枚をまどの先頭に表示")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    Label("受け取った写真は「届いた写真」で見返す", systemImage: "clock.arrow.circlepath")
                    Text("この段階で表示するのは、招待した相手から受け取った写真だけです。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                reviewSection("安全と保持", systemImage: "lock.shield.fill") {
                    safetyRow(
                        "E2E暗号化",
                        detail: "写真と撮影日時は、参加端末だけが読めます。",
                        systemImage: "lock.shield.fill"
                    )
                    safetyRow(
                        "原本や位置情報は送らない",
                        detail: "長辺2,048pxへ縮小し、位置情報などを除きます。",
                        systemImage: "photo.badge.checkmark"
                    )
                    safetyRow(
                        "短いサーバー保持",
                        detail: "受領後7日、まだ受領されていない写真は30日です。",
                        systemImage: "timer"
                    )

                    Text("このまどはバックアップではありません。すべての参加端末が鍵を失うと、保持期間内でも復元できません。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                reviewSection("困ったとき", systemImage: "exclamationmark.bubble") {
                    if SharingAPIConfiguration.current.isEncryptedReportAvailable {
                        Label("写真を通報", systemImage: "exclamationmark.bubble")
                    } else {
                        Label("サポートへ連絡", systemImage: "envelope")
                    }
                    Label("相手をブロックして表示と取得を停止", systemImage: "person.crop.circle.badge.xmark")
                    Label("共有を解除", systemImage: "person.2.slash")

                    Text(SharingAPIConfiguration.current.isEncryptedReportAvailable
                        ? "通報・ブロック・公開連絡先を使って安全を確認します。"
                        : "アプリ内で通報できない場合は、設定のサポートから連絡してください。写真や招待の秘密は添付しないでください。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(PrivateWindowDisplayName.fallback)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("sharing-review-preview")
    }

    private var familyWindowMock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(PrivateWindowDisplayName.fallback, systemImage: "rectangle.on.rectangle")
                    .font(.headline)
                Spacer()
                Text("2人")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            RoundedRectangle(cornerRadius: 18)
                .fill(.black)
                .aspectRatio(1.3, contentMode: .fit)
                .overlay {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 38))
                        Text("いま届いた・\(PrivateWindowDisplayName.fallback)")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white.opacity(0.82))
                }

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundStyle(Color.accentColor)
                Text("受け取った一枚は、まずこの非公開のまどの先頭に表示します。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func reviewSection<Content: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(Color.accentColor)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func flowStep(_ number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number.formatted())
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func safetyRow(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DetectionAccuracySampleView: View {
    let sample: DetectionAccuracySamplePresentation
    var navigationTitle = "検出精度サンプル"
    var reviewInstruction: String? = nil

    @State private var selectedIndex = 0

    private var selectedItem: DetectionAccuracySampleItemPresentation? {
        guard sample.items.indices.contains(selectedIndex) else { return nil }
        return sample.items[selectedIndex]
    }

    var body: some View {
        Group {
            if let item = selectedItem {
                ScrollView {
                    VStack(spacing: 18) {
                        sampleHeader(item)

                        PhotoAssetImageView(
                            localIdentifier: item.localIdentifier,
                            targetPixelSize: CGSize(width: 1_600, height: 1_600),
                            targetAspectRatio: 1,
                            showsFullImage: true
                        )
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1, contentMode: .fit)
                        .background(Color.black.opacity(0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 18))

                        reviewContext(item)

                        Text(reviewInstruction
                            ?? "写真を見て、人手ラベルは外部表のreviewNo \(item.reviewNumber)へ記録してください。この画面ではラベルを保存しません。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                }
                .safeAreaInset(edge: .bottom) {
                    navigationControls
                }
            } else {
                ContentUnavailableView(
                    "確認できる写真がありません",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("全件スキャンを確定させてから開いてください。")
                )
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: sample.items.count) { _, count in
            selectedIndex = min(selectedIndex, max(0, count - 1))
        }
    }

    private func sampleHeader(
        _ item: DetectionAccuracySampleItemPresentation
    ) -> some View {
        VStack(spacing: 5) {
            Text("\(item.reviewNumber) / \(sample.items.count)")
                .font(.title2.bold())
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func reviewContext(
        _ item: DetectionAccuracySampleItemPresentation
    ) -> some View {
        VStack(spacing: 12) {
            LabeledContent("reviewNo", value: item.reviewNumber.formatted())
            LabeledContent("撮影日時", value: creationDateText(item.creationDate))
        }
        .font(.subheadline)
        .padding(16)
        .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }

    private var navigationControls: some View {
        HStack(spacing: 16) {
            Button {
                selectedIndex -= 1
            } label: {
                Label("前へ", systemImage: "chevron.left")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(selectedIndex == 0)

            Button {
                selectedIndex += 1
            } label: {
                Label("次へ", systemImage: "chevron.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedIndex >= sample.items.count - 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func creationDateText(_ date: Date?) -> String {
        guard let date else { return "不明" }
        return date.formatted(
            .dateTime.year().month().day().hour().minute().second()
        )
    }

}

private struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Row shapes (design rules 10/21)

/// A row that leaves the app: tinted, with an arrow out, so blue means "opens outside".
#endif
struct ExternalLinkRow: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = NSLocalizedString(title, comment: "")
        self.systemImage = systemImage
    }

    var body: some View {
        // Words in the text color and 「↗」 in gray, like the 「›」 rows: only
        // the icon carries the tint (11/8: the link words were the icons' blue).
        // An HStack, so a two-line title keeps 「↗」 at the end (347: it fell under the title).
        HStack(spacing: 8) {
            Label { Text(title).foregroundStyle(Color.primary) } icon: {
                Image(systemName: systemImage)
            }
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

/// An action inside a Form: a row on the same card as its neighbours, in
/// the tint colour and without 「›」, so it reads as an action, not a page.
/// 11/12 (review 22): the gray bordered capsule on the clear row looked
/// switched off.
struct SettingsActionRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}

/// The widget guide as a page inside 設定 (11/7: no 「完了」 and 「あとで」).
/// 11/26: pushed, so the system 「戻る」 is its one way back; no 「閉じる」.
struct WidgetPlacementGuidePage: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WidgetPlacementGuideView(onComplete: { dismiss() }, onSkip: { dismiss() },
                                 closeTitle: NSLocalizedString("閉じる", comment: ""), showsCloseButton: false)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 外観 (11/11): the app follows the iPhone unless the owner picks light or
/// dark here. The home screen widgets always follow the iPhone.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "app.appearance.v1"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: NSLocalizedString("自動", comment: "")
        case .light: NSLocalizedString("ライト", comment: "")
        case .dark: NSLocalizedString("ダーク", comment: "")
        }
    }

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// Set on the windows, so sheets, alerts and the system pickers follow too.
    @MainActor static func apply(_ raw: String) {
        let style = (AppAppearance(rawValue: raw) ?? .system).style
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            for window in scene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

struct AppAppearanceRow: View {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue

    var body: some View {
        Picker(selection: $appearance) {
            ForEach(AppAppearance.allCases) { Text($0.title).tag($0.rawValue) }
        } label: {
            Label("外観", systemImage: "circle.lefthalf.filled")
        }
        .accessibilityIdentifier("settings-appearance")
    }
}

private struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { AppAppearance.apply(appearance) }
            .onChange(of: appearance) { _, new in AppAppearance.apply(new) }
            // A window made later (a new scene) gets it when the app comes forward.
            .onChange(of: scenePhase) { _, phase in if phase == .active { AppAppearance.apply(appearance) } }
    }
}

extension View {
    /// The owner's 外観 choice, for the app's real root only.
    func appAppearance() -> some View { modifier(AppAppearanceModifier()) }
}

#if INTERNAL_PRESENTATION
private struct OwnerTwoDeviceEnrollmentView: View {
    @State private var result = ""
    @State private var checking = false
    @State private var confirmsForget = false

    var body: some View {
        Form {
            Button("この端末を確認") {
                checking = true
                Task {
                    defer { checking = false }
                    do { result = try await GroupRecoveryLiveModel.ownerTrialEnrollment() }
                    catch { result = "端末情報を確認できませんでした。" }
                }
            }
            .disabled(checking)
            // 11/19: B's iPhone, used as A's new iPhone, back to B.
            Button("この端末をBに戻す", role: .destructive) { confirmsForget = true }
                .disabled(checking)
                .confirmationDialog("Aの引き継ぎをこの端末から消します。", isPresented: $confirmsForget, titleVisibility: .visible) {
                    Button("Bに戻す", role: .destructive) {
                        checking = true
                        Task {
                            defer { checking = false }
                            do { result = try await FamilyNotebookOwnerTrialReset.forgetRecovery() }
                            catch { result = "戻せませんでした。" }
                        }
                    }
                }
            if !result.isEmpty {
                Text(result).font(.footnote.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle("2台試験の端末確認")
    }
}
#endif

struct OutputPreferencesLink: View {
    var iconOnly = false

    var body: some View {
        NavigationLink {
            Form {
                OutputPreferences()
                Text("資料の設定は次回も使います。名前や入力した文章は翻訳されません。").font(.footnote)
            }.navigationTitle("資料の設定")
        } label: {
            if iconOnly {
                Image(systemName: "gearshape").accessibilityLabel("資料の設定")
            } else {
                Label("資料の設定", systemImage: "doc.text.gearshape")
            }
        }
    }
}

struct OutputPreferences: View {
    @AppStorage("report.language") private var language = "auto"
    @AppStorage("report.weight") private var weight = "auto"
    @AppStorage("report.temperature") private var temperature = "auto"
    @AppStorage(ReportUnits.weightKey) private var usualWeight: String?
    @AppStorage(ReportUnits.temperatureKey) private var usualTemperature: String?
    var body: some View {
        Picker("資料の見出し", selection: $language) {
            Text("アプリに合わせる").tag("auto")
            Text(verbatim: "日本語").tag("ja")
            Text(verbatim: "English").tag("en")
        }
        Picker("資料の体重", selection: $weight) {
            Text(String(format: NSLocalizedString("自動（%@）", comment: ""), usualWeight ?? ReportUnits.deviceWeight)).tag("auto")
            Text(verbatim: "kg").tag("kg")
            Text(verbatim: "lb").tag("lb")
        }
        Picker("資料の温度", selection: $temperature) {
            Text(String(format: NSLocalizedString("自動（%@）", comment: ""), usualTemperature ?? ReportUnits.deviceTemperature)).tag("auto")
            Text(verbatim: "°C").tag("°C")
            Text(verbatim: "°F").tag("°F")
        }
    }
}

struct InvitationLanguagePicker: View {
    @AppStorage("invite.language") private var invite = "auto"
    var body: some View {
        Picker("招待文の言語", selection: $invite) {
            Text("アプリに合わせる").tag("auto")
            Text(verbatim: "日本語").tag("ja")
            Text(verbatim: "English").tag("en")
        }
    }
}
