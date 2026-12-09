import BackgroundTasks
import Combine
import FacebookCore
import Foundation
import UIKit
import UserNotifications
import WidgetKit

/// Keep the registered background-task identifier for installed versions.
/// Refresh only current group admissions; iOS controls when this can run.
enum GroupBackgroundRefreshPolicy {
    static let taskIdentifier = "jp.nekowidget.app.background-moment-refresh"
    static let earliestBeginDelay: TimeInterval = 15 * 60
}

/// A privacy-minimized navigation hint shared by remote and local sharing
/// notifications. Older notifications contain only the bounded kind. Newer
/// remote notifications may add an independently versioned opaque target; no
/// user-facing window name, participant identity, media, or local path crosses
/// this boundary. Unknown or malformed envelopes are ignored instead of
/// guessing a destination.
enum MomentNotificationRouteKind: String, Equatable, Sendable {
    case newMoment = "new_moment"
    case heart
}

struct MomentNotificationRouteTarget: Equatable, Sendable {
    let spaceID: String
    let momentID: String
}

struct MomentNotificationRoute: Equatable, Sendable {
    let kind: MomentNotificationRouteKind
    let target: MomentNotificationRouteTarget?
}

enum MomentNotificationRoutePayload {
    static let envelopeKey = "neko"
    static let targetEnvelopeKey = "nekoTarget"
    // The legacy envelope is an installed-client compatibility boundary. The
    // separately versioned target may evolve without ever changing `neko` v1.
    static let legacySchemaVersion = 1
    static let targetedSchemaVersion = 2
    static let targetSchemaVersion = 1

    static func userInfo(
        for kind: MomentNotificationRouteKind
    ) -> [AnyHashable: Any] {
        [
            envelopeKey: [
                "v": legacySchemaVersion,
                "kind": kind.rawValue
            ]
        ]
    }

    static func routeKind(
        from userInfo: [AnyHashable: Any]
    ) -> MomentNotificationRouteKind? {
        route(from: userInfo)?.kind
    }

    static func route(
        from userInfo: [AnyHashable: Any]
    ) -> MomentNotificationRoute? {
        guard let envelope = userInfo[envelopeKey] as? [String: Any],
              Set(envelope.keys) == Set(["v", "kind"]),
              let version = envelope["v"] as? Int,
              version == legacySchemaVersion || version == targetedSchemaVersion,
              let rawKind = envelope["kind"] as? String,
              let kind = MomentNotificationRouteKind(rawValue: rawKind)
        else { return nil }

        guard let rawTarget = userInfo[targetEnvelopeKey] else {
            // Only the active-window legacy subscription may omit a target.
            // Additive multi-window subscriptions always use v2 so an older
            // client fails closed instead of synchronizing whichever window
            // happens to be selected.
            return version == legacySchemaVersion
                ? MomentNotificationRoute(kind: kind, target: nil)
                : nil
        }
        guard let targetEnvelope = rawTarget as? [String: Any],
              Set(targetEnvelope.keys) == Set(["v", "spaceId", "momentId"]),
              let targetVersion = targetEnvelope["v"] as? Int,
              targetVersion == targetSchemaVersion,
              let spaceID = targetEnvelope["spaceId"] as? String,
              let momentID = targetEnvelope["momentId"] as? String,
              PairingValidation.isOpaqueIdentifier(spaceID),
              PairingValidation.isOpaqueIdentifier(momentID)
        else { return nil }
        return MomentNotificationRoute(
            kind: kind,
            target: MomentNotificationRouteTarget(
                spaceID: spaceID,
                momentID: momentID
            )
        )
    }
}

struct MomentNotificationTap: Equatable, Identifiable, Sendable {
    let id: UUID
    let route: MomentNotificationRoute
}

/// Keeps the latest validated tap in memory until SwiftUI has installed its
/// root view. Posting NotificationCenter-only events here would lose a cold
/// launch tap that arrives before AppRootView subscribes.
/// 11/19: a tap on a family notebook notification, waiting for the root
/// view to open the notebook.
@MainActor
final class FamilyNotebookOpenInbox: ObservableObject {
    static let shared = FamilyNotebookOpenInbox()
    @Published var opensNotebook = false
}

@MainActor
final class MomentNotificationTapMailbox: ObservableObject {
    struct Feedback: Equatable, Identifiable {
        let id: UUID
        let message: String
    }

    static let shared = MomentNotificationTapMailbox()

    @Published private(set) var pendingTap: MomentNotificationTap?
    @Published private(set) var pendingWidgetFeedback: Feedback?

    private init() {}

    func enqueue(_ route: MomentNotificationRoute) {
        pendingTap = MomentNotificationTap(id: UUID(), route: route)
    }

    func consume(id: UUID) {
        guard pendingTap?.id == id else { return }
        pendingTap = nil
    }

    // Widget intents also run before the root view can observe a cold launch.
    // Keep their latest feedback in this same in-memory mailbox; it neither
    // replaces a pending photo route nor writes another persistent store.
    func enqueueWidgetFeedback(_ message: String) {
        pendingWidgetFeedback = Feedback(id: UUID(), message: message)
    }

    func consumeWidgetFeedback(id: UUID) {
        guard pendingWidgetFeedback?.id == id else { return }
        pendingWidgetFeedback = nil
    }
}

@MainActor
final class NekoWidgetAppDelegate: NSObject, UIApplicationDelegate,
    UNUserNotificationCenterDelegate {
    private var activeRefresh: Task<Void, Never>?
    private var registrationReconciliation: Task<Void, Never>?
    private var tokenRegistration: Task<Void, Never>?
    private var tokenRegistrationEpoch: UInt64 = 0

#if DEBUG
    private static var suppressesNormalServicesForDebugLaunch: Bool {
        CommandLine.arguments.contains("--sharing-runtime-self-test")
            || CommandLine.arguments.contains("--cat-profile-photo-flow-fixture")
            || CommandLine.arguments.contains("--photo-window-ui-fixture")
            || CommandLine.arguments.contains("--moment-shared-album-ui-fixture")
            || CommandLine.arguments.contains("--moderation-resolution-ui-fixture")
            || CommandLine.arguments.contains(
                AppStoreScreenshotFixture.launchArgument
            )
            || BillingInternalDiagnosticsLaunch.isActive
    }
#endif

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [
            UIApplication.LaunchOptionsKey: Any
        ]? = nil
    ) -> Bool {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return true }
#endif
        if let appID = Bundle.main.object(forInfoDictionaryKey: "FacebookAppID") as? String,
           !appID.isEmpty {
            // Core 19.0.1 can enable these collectors from cached server settings.
            // Disable them before the SDK installs observers for UI or app events.
            let features = _FeatureManager.shared
            features.disableFeature(.AAM)
            features.disableFeature(.codelessEvents)
            features.disableFeature(.suggestedEvents)
            features.disableFeature(.instrument)
            features.disableFeature(.appEventsCloudbridge)
            Settings.shared.isAdvertiserTrackingEnabled = false
            Settings.shared.isEventDataUsageLimited = true
            // Launch options can contain a private invitation URL or push payload.
            ApplicationDelegate.shared.application(application, didFinishLaunchingWithOptions: nil)
        }
        UNUserNotificationCenter.current().delegate = self
        PersonalWidgetBackgroundRefresh.register()
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: GroupBackgroundRefreshPolicy.taskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                self?.run(refreshTask)
            }
        }
        if SharingAPIConfiguration.current.isMediaAvailable {
            scheduleNextRefresh()
        }
        reconcileRemoteNotificationRegistration()
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return }
#endif
        // Notification permission and the APNs token can change outside the
        // app. Reconcile on every foreground activation; the signed PUT is
        // idempotent and extends the server-side bounded subscription lease.
        reconcileRemoteNotificationRegistration()
        // 11/20: opening the app brings back a group window's home-screen
        // image whose file is gone (local only, no network).
        Task { @MainActor in await GroupWidgetCache.repairMissingImages() }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return }
#endif
        PersonalWidgetBackgroundRefresh.schedule()
        guard SharingAPIConfiguration.current.isMediaAvailable else { return }
        scheduleNextRefresh()
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return }
#endif
        // Do not cancel an in-flight callback here. If its network request has
        // already reached the service, cancellation could prevent the group
        // coordinator from observing the newest token. Its epoch check makes
        // callbacks converge instead.
        tokenRegistrationEpoch &+= 1
        let callbackEpoch = tokenRegistrationEpoch
        tokenRegistration = Task {
            await GroupAdmissionService.shared.register(deviceToken: deviceToken, epoch: callbackEpoch)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return }
#endif
        // The framework error can contain device/environment details. Keep the
        // log generic; a future activation retries registration automatically.
        SharedLog.app.warning(
            "moment-push",
            "Remote notification registration was deferred"
        )
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else {
            completionHandler(.noData)
            return
        }
#endif
        if let route = GroupNotificationRoute.parse(userInfo) {
            Task {
                let accepted = await GroupAdmissionService.shared.receive(route, open: false)
                completionHandler(accepted ? .newData : .noData)
            }
            return
        }
        // 11/19 (機種変更 水準2): a device joined the family notebook; one pass
        // re-wraps the keys for it. Other kinds stay ignored below.
        if FamilyDeviceRegisteredPush.matches(userInfo) {
            FamilyDevicePushDiagnostics.received()
            Task { @MainActor in
                let read = await FamilyNotebookAutoCheck.shared.deviceRegisteredPush()
                completionHandler(read ? .newData : .noData)
            }
            return
        }
        // Legacy and malformed envelopes cannot wake the retired relay.
        completionHandler(.noData)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return [] }
#endif
        // APNs and the existing local fallback both contain only generic text.
        // Keep them visible in the foreground without adding sound or a badge.
        return [.banner]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
#if DEBUG
        guard !Self.suppressesNormalServicesForDebugLaunch else { return }
#endif
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let route = GroupNotificationRoute.parse(response.notification.request.content.userInfo) {
            _ = await GroupAdmissionService.shared.receive(route, open: true)
            return
        }
        // 11/19 (UI/UX 整理): 「家族の手帳に、参加を待っている人がいます。」 and
        // 「家族の手帳に参加できました。」 open the notebook.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           FamilyNotebookNotificationRoute.matches(response.notification.request.content.userInfo) {
            FamilyNotebookOpenInbox.shared.opensNotebook = true
            return
        }
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           response.notification.request.content.userInfo[AlbumArrivalNotice.userInfoKey] != nil {
            // 11/22 (⑦): a tapped notice counts as opened.
            AlbumArrivalNotice.noteOpened()
            AlbumArrivalOpenInbox.shared.showsAlbum = true
            return
        }
        // Legacy two-person notification taps no longer select a window.
    }

    private func run(_ backgroundTask: BGAppRefreshTask) {
        guard SharingAPIConfiguration.current.isMediaAvailable else {
            backgroundTask.setTaskCompleted(success: true)
            return
        }
        // Submit the next request before doing network work. If iOS terminates
        // this attempt, a later best-effort opportunity remains scheduled.
        scheduleNextRefresh()
        // Serialize scheduled refresh attempts. GroupAdmissionService also
        // coalesces foreground and authenticated notification refreshes.
        let precedingRefresh = activeRefresh
        let operation = Task { @MainActor in
            await precedingRefresh?.value
            guard !Task.isCancelled else {
                backgroundTask.setTaskCompleted(success: false)
                return
            }
            let protectedDataAvailable = UIApplication.shared.isProtectedDataAvailable
            if protectedDataAvailable {
                await PlusPurchaseStore.productionShared.refreshWidgetAuthorityInBackground()
                await GroupAdmissionService.shared.refresh()
                await GroupAdmissionService.shared.refreshWidgetPhotos()
            }
            backgroundTask.setTaskCompleted(success: protectedDataAvailable && !Task.isCancelled)
        }
        activeRefresh = operation
        backgroundTask.expirationHandler = {
            operation.cancel()
        }
    }

    private func scheduleNextRefresh() {
        let request = BGAppRefreshTaskRequest(
            identifier: GroupBackgroundRefreshPolicy.taskIdentifier
        )
        request.earliestBeginDate = Date().addingTimeInterval(
            GroupBackgroundRefreshPolicy.earliestBeginDelay
        )
        do {
            try BGTaskScheduler.shared.submit(request)
            SharedLog.app.debug(
                "moment-background-refresh",
                "Background refresh requested"
            )
        } catch {
            // Do not log the framework error description. It can contain
            // environment details and is not actionable to the person using
            // the app. Foreground synchronization remains available.
            SharedLog.app.warning(
                "moment-background-refresh",
                "Background refresh request was deferred"
            )
        }
    }

    private func reconcileRemoteNotificationRegistration() {
        registrationReconciliation?.cancel()
        registrationReconciliation = Task {
            await GroupAdmissionService.shared.refresh()
        }
    }
}

/// Single foreground/background coordinator. Admission remains recoverable without notifications.
@MainActor
final class GroupAdmissionService: ObservableObject {
    static let shared = GroupAdmissionService()
    @Published private(set) var results: [GroupAdmissionResult] = []
    private var token: Data?
    private var tokenEpoch: UInt64 = 0
    private var running = false
    private var rerun = false
    private var permissionRequested = false
    private var refreshingWidgets = Set<String>()
    /// 1115s: coming to the front, the notification registration and a
    /// notification all ask for this; within 20 s of the last one it does not
    /// run again (all of it is automatic, within this iPhone's call budget).
    private var lastRefreshAt: Date?

    func register(deviceToken: Data, epoch: UInt64) async {
        guard epoch >= tokenEpoch else { return }
        tokenEpoch = epoch; token = deviceToken
        await refresh(force: true)
    }
    /// `force`: a new device token or the person's own join must be told
    /// even right after another check.
    func refresh(requestPermission: Bool = false, force: Bool = false) async {
        guard requestPermission || force || SharingForegroundGap.allows(since: lastRefreshAt) else { return }
        lastRefreshAt = Date()
        permissionRequested = permissionRequested || requestPermission
        rerun = true
        guard !running else { return }
        running = true; defer { running = false }
        repeat {
            rerun = false
            guard !Task.isCancelled, let client = GroupWindowClientProvider.production else { return }
            // 11/19: the family notebook registers its own push (a device of
            // the family registered); it needs no まど on this iPhone.
            let notebook = FamilyNotebookSharing.shared.service as? ProductionFamilyNotebookSharingService
            let windows = (try? await client.hasLocalGroupState()) == true
            guard windows || notebook?.pushFamilies.isEmpty == false else { return }
            var settings = await UNUserNotificationCenter.current().notificationSettings()
            if permissionRequested, settings.authorizationStatus == .notDetermined {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge])
                settings = await UNUserNotificationCenter.current().notificationSettings()
            }
            permissionRequested = false
            let allowed = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
            if allowed && token == nil { UIApplication.shared.registerForRemoteNotifications() }
#if DEBUG
            let environment = "development"
#else
            let environment = "production"
#endif
            if windows {
                if let refreshed = try? await client.reconcileAdmissions(), !refreshed.isEmpty { results = refreshed }
                if allowed, let token { try? await client.updatePushSubscriptions(deviceToken: token, environment: environment) }
                else if !allowed { try? await client.updatePushSubscriptions(deviceToken: nil, environment: environment) }
            }
            // The same rule for the notebook's own registration.
            if allowed, let token { await notebook?.updatePushSubscription(token: token, environment: environment) }
            else if !allowed { await notebook?.updatePushSubscription(token: nil, environment: environment) }
        } while rerun && !Task.isCancelled
    }
    /// Use the same verified receive/moderation/cache path as an open window.
    /// A push is only a hint; fresh membership and signed photo checks still run.
    func refreshWidgetPhotos(windowID: String? = nil) async {
        guard UIApplication.shared.isProtectedDataAvailable, !Task.isCancelled,
              let client = GroupWindowClientProvider.production,
              (try? await client.hasLocalGroupState()) == true else { return }
        let ids: [String]
        if let windowID { ids = [windowID] }
        else {
            guard let windows = try? await client.windows() else { return }
            // 11/20: the same list the まど tab keeps, so a Widget of a window
            // that went says so even before the tab is opened. 11/21m: a window
            // the relay still lists but this read could not verify (a passing
            // failure) is kept, as the まど tab keeps it: only a window the
            // relay no longer lists has ended.
            let unreadable = await client.unreadableWindowIDs()
            if GroupWidgetCache.keepOnly(windowIDs: Set(windows.map(\.id)).union(unreadable)) {
                WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
            }
            ids = windows.filter { $0.state != .closed }.map(\.id)
        }
        for id in ids {
            guard !Task.isCancelled else { return }
            guard refreshingWidgets.insert(id).inserted else { continue }
            let model = GroupWindowScreenModel(client: client, windowID: id)
            await model.sync(background: true)
            refreshingWidgets.remove(id)
        }
    }

    func receive(_ route: GroupNotificationRoute, open: Bool) async -> Bool {
        guard let client = GroupWindowClientProvider.production,
              (try? await client.acceptsNotification(windowID: route.windowID, requestID: route.requestID, kind: route.kind)) == true else {
            // 11/20: a tap is never silent. Without an accepted notification
            // (offline, a window left) the まど list, whose states explain
            // themselves; no window is opened from an unchecked route.
            if open { GroupWindowOpenInbox.shared.openList() }
            return false
        }
        await refresh()
        await refreshWidgetPhotos(windowID: route.windowID)
        // Explicit tap may navigate only AFTER authenticated membership, roster and key loading.
        // 1115s: the tap is the person's own; this one read of the window is theirs.
        if open {
            if (try? await SharingPersonAction.run({ try await client.window(id: route.windowID) })) != nil {
                GroupWindowOpenInbox.shared.open(windowID: route.windowID)
            } else {
                GroupWindowOpenInbox.shared.openList()
            }
        }
        return true
    }
}
