import AppIntents
import SwiftUI
import WidgetKit
import UIKit

/// A short, cancellable grace period for the first-reach aggregate only.
/// Never hold a background assertion when reporting is disabled.
@MainActor
private final class UsageExitTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var task: Task<Void, Never>?

    func start(_ send: @escaping @Sendable () async -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Usage summary") { [weak self] in
            self?.finish()
        }
        task = Task {
            await send()
            finish()
        }
    }

    private func finish() {
        task?.cancel()
        task = nil
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

@main
@MainActor
struct NekoWidgetApp: App {
    @UIApplicationDelegateAdaptor(NekoWidgetAppDelegate.self)
    private var appDelegate

    init() {
#if DEBUG
        LaunchWorkMeter.shared.startIfRequested()
#endif
        // Before any store opens its records: a store opened while the iPhone
        // is locked is opened again after unlock (11/18).
        AppRecordDataset.trackProtectedData()
        // 11/20: also before any store opens a dataset folder. Test launches
        // (any "--" argument) keep their fixtures as they are.
        var repairsRecords = true
#if DEBUG
        repairsRecords = !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
#endif
        if repairsRecords {
            AppRecordDataset.retireSupersededDatasets()
            Task.detached(priority: .background) { AppRecordDataset.removeRetiredDatasets() }
            AppRecordLinkRetry.shared.start()
        }
        ClientUpgradePresenter.shared.start()
        // 12/25: the age range Apple shares where a law has the app check it
        // (nothing is asked elsewhere). Test launches keep their fixtures.
        if repairsRecords { AgeAssurancePresenter.shared.start() }
        // 12/27: the one-time question about usage statistics, for an install
        // from before sharing became the default. Test launches are not asked.
        UsageChoicePresenter.shared.isOn = repairsRecords
        ShowcaseAppShortcuts.updateAppShortcutParameters()
#if DEBUG
        if CommandLine.arguments.contains("--personal-archive-ui-fixture") {
            // This fixture exercises the real AppRoot/MainTab lifecycle after
            // onboarding, rather than substituting a settings-only root.
            UserDefaults.standard.set(
                OnboardingPresentationPersistence.currentCompletedVersion,
                forKey: OnboardingPresentationPersistence.completedVersionKey
            )
            UserDefaults.standard.set(true, forKey: "hasSeenInitialScanResult.v1")
        }
        let shouldRunLaunchCleanup = !BillingInternalDiagnosticsLaunch.isActive
            && !CommandLine.arguments.contains("--cat-profile-photo-flow-fixture")
            && !CommandLine.arguments.contains("--photo-window-ui-fixture")
            && !CommandLine.arguments.contains("--moderation-resolution-ui-fixture")
#else
        let shouldRunLaunchCleanup = true
#endif
        // A share sheet cannot survive a process relaunch. Remove only export
        // files with this app's exact prefixes before any new export is made.
        if shouldRunLaunchCleanup {
            EvacuationExporter.cleanupOnLaunch()
            CareHandoffExporter.cleanupOnLaunch()
            LostCatFlyerRenderer.cleanupOnLaunch()
            TemporaryExportFileLifecycle.removeManagedFiles()
            // 11/21: PDF and ZIP folders left by an export cut short when the
            // app was closed (only old ones, off the main thread).
            Task.detached(priority: .background) {
                StaleExportFolderSweep.removeStaleFolders()
            }
            // 11/22: 1.0 makes no seasonal movie, so it has nothing to clean.
            if SeasonalMovieRelease.isAvailable {
                Task {
                    // A seasonal movie share sheet also cannot survive relaunch.
                    // The service validates the exact managed UUID directory.
                    try? await SeasonalMovieExportService.shared.cleanupStaleExports(
                        olderThan: 0
                    )
                }
            }
        }
#if DEBUG
        if !BillingInternalDiagnosticsLaunch.isActive,
           !CommandLine.arguments.contains("--cat-profile-photo-flow-fixture"),
           !CommandLine.arguments.contains("--photo-window-ui-fixture"),
           !CommandLine.arguments.contains("--moderation-resolution-ui-fixture"),
           ProcessInfo.processInfo.environment["NEKO_RESET_ONBOARDING_FOR_UI_TESTS"] == "1" {
            let defaults = UserDefaults.standard
            defaults.removeObject(
                forKey: OnboardingPresentationPersistence.completedVersionKey
            )
            defaults.removeObject(
                forKey: OnboardingPresentationPersistence.resumePageIndexKey
            )
            defaults.removeObject(forKey: "hasSeenInitialScanResult.v1")
        }
#endif
    }

    var body: some Scene {
        WindowGroup {
#if DEBUG
            if CommandLine.arguments.contains("--client-upgrade-response-fixture") {
                ClientUpgradeResponseFixture()
            } else if CommandLine.arguments.contains("--age-notice-ui-fixture") {
                AgeNoticeView(onCheckAgain: {})
            } else if CommandLine.arguments.contains("--family-unshare-ui-fixture") {
                FamilyNotebookUnshareFixture()
            } else if CommandLine.arguments.contains("--family-proof-restore-ui-fixture"),
                      CommandLine.arguments.contains("--app-records-ui-fixture") {
                CatCareFamilyProofRestoreFixture()
            } else if CommandLine.arguments.contains("--app-records-ui-fixture") {
                AppRecordPersistenceFixtureView()
            } else if CommandLine.arguments.contains("--tool-backup-ui-fixture") {
                ToolBackupFixtureView()
            } else if BillingInternalDiagnosticsLaunch.isActive {
                BillingInternalDiagnosticsRootView()
            } else if CommandLine.arguments.contains("--managed-preservation-membership-ui-fixture") {
                ManagedPreservationMembershipFixture()
            } else if CommandLine.arguments.contains("--membership-offer-ui-fixture") {
                MembershipOfferFixture()
            } else if CommandLine.arguments.contains("--membership-access-ui-fixture") {
                MembershipAccessFixture()
            } else if CommandLine.arguments.contains("--personal-archive-ui-fixture") {
                LibraryRootUIFixture()
            } else if CommandLine.arguments.contains("--evacuation-ui-fixture") {
                EvacuationFixtureView()
            } else if CommandLine.arguments.contains("--care-handoff-ui-fixture") {
                CareHandoffFixtureView()
            } else if CommandLine.arguments.contains("--lost-cat-draft-ui-fixture") {
                LostCatDraftFixtureView()
            } else if CommandLine.arguments.contains("--widget-photo-opening-ui-fixture") {
                WidgetPhotoOpeningFixture()
            } else if CommandLine.arguments.contains("--official-window-ui-fixture") {
                OfficialWindowUIFixture()
            } else if CommandLine.arguments.contains(GroupRecoveryFixtureRoot.launchArgument) {
                GroupRecoveryFixtureRoot()
            } else if CommandLine.arguments.contains("--window-list-ui-fixture") {
                WindowListNavigationFixture()
            } else if LaunchWorkFixture.isOn {
                LaunchWorkFixtureRoot()
            } else if CommandLine.arguments.contains(AppStoreScreenshotFixture.launchArgument) {
#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
                if CommandLine.arguments.contains("--capture-share-composer") {
                    GroupShareComposerCapture()
                } else {
                    AppStoreScreenshotFixtureRootView()
                }
#else
                AppStoreScreenshotFixtureRootView()
#endif
            } else if CommandLine.arguments.contains("--cat-profile-photo-flow-fixture") {
                CatProfilePhotoFlowFixture()
            } else if CommandLine.arguments.contains("--photo-window-ui-fixture") {
                PhotoMemoryNoteFixture()
            } else if CommandLine.arguments.contains("--sharing-runtime-self-test") {
                SharingRuntimeSelfTestRootView()
            } else {
                AppRecordProductionRoot().appAppearance()
            }
#else
            AppRecordProductionRoot().appAppearance()
#endif
        }
    }


}

@MainActor
struct ProductionAppRootView: View {
    static func isFirstOpen(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: ReviewPromptPolicy.usedDaysKey) == nil
            && defaults.integer(forKey: OnboardingPresentationPersistence.completedVersionKey) == 0
            && defaults.integer(forKey: OnboardingPresentationPersistence.resumePageIndexKey) == 0
    }

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = AppViewModel()
    @StateObject private var plusPurchases = PlusPurchaseStore.productionShared
    @State private var membershipNow = Date()

    var body: some View {
        AppRootView(viewModel: viewModel)
            .environment(\.membershipActions, plusPurchases.membershipActions)
            .environment(\.membershipAccess,
                MembershipAccessContext(entitlement: plusPurchases.entitlementState, now: membershipNow,
                    workHistory: plusPurchases.workHistory))
            .task(id: plusPurchases.entitlementState) {
                membershipNow = .now
                let access = MembershipAccessContext(entitlement: plusPurchases.entitlementState)
                try? PersonalWidgetMembershipStore.publish(access.personal)
                // 11/16: Plus confirmed again by the server: saving that
                // stopped for want of Plus goes again by itself (automatic).
                if case .serverConfirmed = plusPurchases.entitlementState,
                   plusPurchases.entitlementState.grantsPlus {
                    AppRecordPersistence.shared.noteServerConfirmedPlus()
                }
                if let expiration = plusPurchases.entitlementState.lastServerConfirmed?.expirationDate,
                   expiration > .now {
                    do { try await Task.sleep(for: .seconds(expiration.timeIntervalSinceNow)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    membershipNow = .now
                    WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .membershipAccessRefreshRequested)) { _ in
                // 1115v: posted only after the person's own step (closing the
                // Plus screen, 購入を復元, 「Plusをもう一度確かめる」); automatic
                // code never posts it. Their read, outside the automatic budget.
                Task {
                    await SharingPersonAction.run { await plusPurchases.refreshAfterForegroundEntry() }
                    membershipNow = .now
                }
            }
            .task {
                await plusPurchases.start()
            }
            // 11/20: a restore from 保存 brings back 「見直しの時期に知らせる」
            // with the 期限; its notices are set again without opening the tool.
            .onReceive(NotificationCenter.default.publisher(for: .appRecordDatasetChanged)) { _ in
                EvacuationStore.followRestoredPlan()
            }
            .task(id: scenePhase) {
                if scenePhase == .active {
                    await GroupSharePreviewChanges.shared.receiveDelivered()
                    await GroupSharePreviewStore.pruneForHost()
                }
            }
            // 11/25: 自動保存's Plus answer is read on launch and foreground (one
            // observing read, at most every 10 minutes), so 設定 has it when it
            // opens. Display only; it grants nothing.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await AppRecordPersistence.shared.refreshLinkedPlus()
            }
            // Usage counts (11/7): earlier days are sent on becoming active,
            // and the file is written only on going to the background.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                // A cloudy window that said 「晴らせませんでした」 is cloudy again,
                // with its tag, once the app is open (11/14, A2).
                if CloudyWindowRevealFailure.clear(in: UserDefaults(suiteName: SharedContainer.appGroupIdentifier)) {
                    WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
                }
                // In memory only: the first Plus offer waits for an opening
                // later than the one that ended the first run (11/10).
                FirstPlusOfferPolicy.activeSince = .now
                // Do this before noteActive writes today's entry. An upgrade
                // with prior activity or an existing onboarding is not new.
                let defaults = UserDefaults.standard
                let firstOpen = Self.isFirstOpen(defaults)
#if !DEBUG && !INTERNAL_PRESENTATION
                AppleInstallAttribution.shared.startIfNeeded(defaults: defaults, firstOpen: firstOpen)
#endif
                // 12/27 (owner): a new install shares usage statistics from
                // the start; an install from before is asked once, after its
                // first run is over.
                UsageCounter.shared.settleInitialChoice(isNewInstall: firstOpen)
                if firstOpen {
                    UsageCounter.shared.countFirstTime(.firstOpen)
                } else if defaults.integer(forKey: OnboardingPresentationPersistence.completedVersionKey) != 0 {
                    UsageChoicePresenter.shared.askIfNeeded()
                }
                // 12/27: whether a copied invitation can be offered (asks only
                // if the clipboard probably holds a link; reads nothing).
                Task { await InvitationClipboard.shared.refresh() }
                // One small write at most once a day, for the review prompt's 3 days.
                ReviewPromptPolicy.noteActive()
                await UsageCounter.shared.appBecameActive(viewModel: viewModel,
                    plus: plusPurchases.entitlementState.permitsPersonalPlus)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background,
                   let send = UsageCounter.shared.appEnteredBackground(viewModel: viewModel,
                       plus: plusPurchases.entitlementState.permitsPersonalPlus) {
                    UsageExitTask().start(send)
                }
                guard newPhase == .active else { return }
                Task {
                    // 1115q: skipped only when this minute's billing calls are
                    // near the relay's limit (a burst of openings).
                    await plusPurchases.refreshOnForegroundEntry()
                    // 11/15: a purchase still waiting for the server is
                    // checked again for the rest of its 10 minutes.
                    plusPurchases.resumeServerConfirmationRechecksIfDue()
                    // Retry the bounded Widget snapshot even when the server
                    // returns the same entitlement after a prior disk error.
                    try? PersonalWidgetMembershipStore.publish(
                        MembershipAccessContext(entitlement: plusPurchases.entitlementState).personal)
                    membershipNow = .now
                }
            }
    }
}

#if DEBUG
/// Keeps deterministic sharing runtime fixtures isolated from production
/// launch and foreground tasks that intentionally purge disabled handoffs.
@MainActor
private struct SharingRuntimeSelfTestRootView: View {
    var body: some View {
        Color.clear
            .task {
                await SharingRuntimeSelfTestRunner.shared.runIfRequested()
            }
    }
}
#endif


/// 12/27 (owner): someone who installed before usage statistics became the
/// default chooses once. Its own window, so it does not depend on whichever
/// sheet or photo is open. Closing the app without answering asks again at
/// the next opening; nothing is collected until an answer.
@MainActor
final class UsageChoicePresenter {
    static let shared = UsageChoicePresenter()
    var isOn = false
    private var window: UIWindow?

    func askIfNeeded() {
        guard isOn, window == nil, UsageCounter.shared.awaitsChoice,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive }) else { return }
        let host = UIViewController()
        host.view.backgroundColor = .clear
        let overlay = UIWindow(windowScene: scene)
        overlay.windowLevel = .alert
        overlay.rootViewController = host
        overlay.makeKeyAndVisible()
        window = overlay
        let alert = UIAlertController(
            title: NSLocalizedString("利用統計を送ってもよいですか？", comment: ""),
            message: NSLocalizedString("アプリの改善のために、機能ごとの利用回数などの統計を送ります。写真、猫の名前、メモの内容は送りません。設定の「利用統計の共有」でいつでも変えられます。", comment: ""),
            preferredStyle: .alert)
        for (title, share) in [(NSLocalizedString("送らない", comment: ""), false),
                               (NSLocalizedString("送る", comment: ""), true)] {
            let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                UsageCounter.shared.setEnabled(share)
                self?.close()
            }
            action.accessibilityIdentifier = share ? "usage-choice-share" : "usage-choice-decline"
            alert.addAction(action)
        }
        alert.preferredAction = alert.actions.last
        // The new window's controller is in the hierarchy by the next turn.
        DispatchQueue.main.async { host.present(alert, animated: true) }
    }

    private func close() {
        window?.isHidden = true
        window?.windowScene?.windows.first { $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
        window = nil
    }
}

/// Independent of navigation/sheet state; ordinary errors keep their current UI.
/// 11/21: shown once per launch and closable. Only server requests stop
/// (ClientUpgradeRequirement.checkAllowed); everything on this iPhone keeps working.
@MainActor
private final class ClientUpgradePresenter {
    static let shared = ClientUpgradePresenter()
    private var observers: [NSObjectProtocol] = []
    private var windows: [UIWindow] = []
    private var isClosed = false

    func start() {
        guard observers.isEmpty else { return }
        for name in [ClientUpgradeRequirement.notification, UIScene.didActivateNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in self.presentIfRequired() }
            })
        }
    }

    private func close() {
        isClosed = true
        for window in windows {
            window.isHidden = true
            window.windowScene?.windows.first { $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
        }
        windows.removeAll()
    }

    private func presentIfRequired() {
        guard ClientUpgradeRequirement.shared.isRequired, !isClosed else { return }
        windows.removeAll { $0.windowScene?.activationState == .unattached }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            where scene.activationState == .foregroundActive {
            guard !windows.contains(where: { $0.windowScene === scene }) else { continue }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.rootViewController = UIHostingController(rootView: ClientUpgradeRequiredView(onClose: { [weak self] in self?.close() }))
            window.makeKeyAndVisible()
            windows.append(window)
        }
    }
}

#if DEBUG
private struct ClientUpgradeResponseFixture: View {
    @State private var sheet = false
    var body: some View {
        Button("設定を開く") { sheet = true }
            .accessibilityIdentifier("upgrade-fixture-settings")
            .sheet(isPresented: $sheet) {
                VStack {
                    Text("通常のエラー")
                    Button("426 を受け取る") {
                        try? ClientUpgradeRequirement.shared.checkResponse(status: 426,
                            data: Data(#"{"error":{"code":"CLIENT_UPGRADE_REQUIRED"}}"#.utf8))
                    }.accessibilityIdentifier("upgrade-fixture-426")
                    Button("503 を受け取る") {
                        try? ClientUpgradeRequirement.shared.checkResponse(status: 503,
                            data: Data(#"{"error":{"code":"CLIENT_UPGRADE_REQUIRED"}}"#.utf8))
                    }.accessibilityIdentifier("upgrade-fixture-503")
                }
            }
    }
}
#endif
