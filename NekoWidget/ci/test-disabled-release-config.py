#!/usr/bin/env python3
"""Static fail-closed checks for the local-only disabled release mode."""

from __future__ import annotations

import plistlib
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = ROOT.parent
DISABLED_CONFIG = ROOT / "Config.Disabled.xcconfig"
BASE_CONFIG = ROOT / "Config.xcconfig"
PROJECT = ROOT / "NekoWidget.xcodeproj" / "project.pbxproj"
WORKFLOW = REPOSITORY / ".github" / "workflows" / "testflight.yml"
IOS_BUILD = REPOSITORY / ".github" / "workflows" / "ios-build.yml"
SIMULATOR_SMOKE = ROOT / "ci" / "run-simulator-smoke.sh"
APP_PRIVACY_XCCONFIG = "https:/$()/soso-so-27.github.io/neko-widget/app/privacy/"
APP_SUPPORT_XCCONFIG = "https:/$()/soso-so-27.github.io/neko-widget/app/support/"
APP_PRIVACY_URL = "https://soso-so-27.github.io/neko-widget/app/privacy/"
APP_SUPPORT_URL = "https://soso-so-27.github.io/neko-widget/app/support/"
LOCAL_PHOTO_DESCRIPTION_TERMS = ("猫", "iPhoneの中", "アルバム", "ウィジェット")
LOCAL_PHOTO_DESCRIPTION_FORBIDDEN_TERMS = (
    "共有",
    "招待",
    "相手",
    "受信",
    "履歴",
    "送信",
    "届け",
    "サーバー",
)


def assignments(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith(("//", "#")):
            continue
        match = re.fullmatch(r"([A-Z0-9_]+)\s*=\s*(.*)", line)
        if match:
            values[match.group(1)] = match.group(2).strip()
    return values


class DisabledReleaseConfigTests(unittest.TestCase):
    def test_disabled_overlay_is_explicitly_all_off_and_empty(self) -> None:
        source = DISABLED_CONFIG.read_text(encoding="utf-8")
        self.assertIn('#include "Config.xcconfig"', source)
        values = assignments(DISABLED_CONFIG)
        self.assertEqual(
            (
                values["SHARING_RELEASE_MODE"],
                values["SHARING_FEATURE_ENABLED"],
                values["SHARING_MEDIA_ENABLED"],
                values["SHARING_SHARE_EXTENSION_HANDOFF_ENABLED"],
                values["SHARING_SHARE_EXTENSION_SEND_ENABLED"],
                values["SHARING_REVIEW_PREVIEW_ENABLED"],
            ),
            ("disabled", "NO", "NO", "NO", "NO", "NO"),
        )
        for key in (
            "SHARING_API_BASE_URL",
            "SHARING_MODERATION_KEY_ID",
            "SHARING_MODERATION_PUBLIC_KEY",
            "SHARING_PRIVACY_URL",
            "SHARING_SUPPORT_URL",
            "SHARING_COMMUNITY_STANDARDS_URL",
        ):
            with self.subTest(key=key):
                self.assertEqual(values[key], "")
        self.assertEqual(values["APP_PRIVACY_URL"], APP_PRIVACY_XCCONFIG)
        self.assertEqual(values["APP_SUPPORT_URL"], APP_SUPPORT_XCCONFIG)
        base_values = assignments(BASE_CONFIG)
        self.assertEqual(base_values["PERSONAL_ARCHIVE_ENABLED"], "NO")
        self.assertEqual(values.get("PERSONAL_ARCHIVE_ENABLED", base_values["PERSONAL_ARCHIVE_ENABLED"]), "NO")
        self.assertEqual(base_values["APP_PRIVACY_URL"], "")
        self.assertEqual(base_values["APP_SUPPORT_URL"], "")
        self.assertNotIn("workers.dev", source)

        description = values["PHOTO_LIBRARY_USAGE_DESCRIPTION"]
        for term in LOCAL_PHOTO_DESCRIPTION_TERMS:
            self.assertIn(term, description)
        # 11/8: one sentence that says what is accessed and why.
        self.assertEqual(description.count("。"), 1)
        self.assertTrue(description.endswith("。"))
        # 11/12: plain words, true today. No 「うちの子」 album (left the app
        # 10/31), no Plus movie, and not 「端末内」「写真ライブラリ」.
        self.assertEqual(description, "猫の写真をiPhoneの中で見つけて、アルバムとホーム画面のウィジェットに出すために使います。")
        for term in ("写真ライブラリ", "端末内", "うちの子", "ムービー", "Plus"):
            self.assertNotIn(term, description)
        for term in LOCAL_PHOTO_DESCRIPTION_FORBIDDEN_TERMS:
            self.assertNotIn(term, description)
        self.assertEqual(
            values["SHARE_EXTENSION_INFOPLIST_FILE"],
            "NekoWidgetShareExtension/Info.Disabled.plist",
        )

    def test_every_shipped_release_target_uses_the_disabled_overlay(self) -> None:
        project = PROJECT.read_text(encoding="utf-8")
        disabled_reference = (
            "baseConfigurationReference = F00000000000000000000002 "
            "/* Config.Disabled.xcconfig */;"
        )
        for identifier in (
            "A00000000000000000000051",  # project
            "A00000000000000000000053",  # app
            "A00000000000000000000055",  # Widget
            "A00000000000000000000059",  # Share Extension
        ):
            with self.subTest(identifier=identifier):
                block = project.split(f"{identifier} /* Release */", 1)[1].split(
                    "\n\t\t};", 1
                )[0]
                self.assertIn(disabled_reference, block)
        self.assertEqual(project.count(disabled_reference), 4)
        host_debug = project.split("A00000000000000000000052 /* Debug */", 1)[1].split(
            "\n\t\t};", 1
        )[0]
        self.assertIn("PERSONAL_ARCHIVE_ENABLED = YES;", host_debug)
        self.assertEqual(project.count("PERSONAL_ARCHIVE_ENABLED = YES;"), 1)
        app_info = plistlib.loads((ROOT / "NekoWidget/Info.plist").read_bytes())
        self.assertEqual(app_info["PersonalArchiveEnabled"], "$(PERSONAL_ARCHIVE_ENABLED)")
        self.assertIn(
            'INFOPLIST_FILE = "$(SHARE_EXTENSION_INFOPLIST_FILE)";',
            project,
        )

    def test_workflow_defaults_to_disabled_and_removes_share_activation(self) -> None:
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("default: disabled", workflow)
        self.assertIn("- disabled", workflow)
        disabled = workflow.split("disabled)", 1)[1].split(";;", 1)[0]
        for fragment in (
            'release_origin=""',
            'release_app_privacy_url="https://soso-so-27.github.io/neko-widget/app/privacy/"',
            'release_app_support_url="https://soso-so-27.github.io/neko-widget/app/support/"',
            'release_feature="NO"',
            'release_media="NO"',
            'release_handoff="NO"',
            'release_direct_send="NO"',
            'release_review_preview="NO"',
            'release_share_info_plist="NekoWidgetShareExtension/Info.Disabled.plist"',
        ):
            with self.subTest(fragment=fragment):
                self.assertIn(fragment, disabled)
        media = workflow.split("media-staging)", 1)[1].split(";;", 1)[0]
        self.assertIn(
            'release_photo_usage_description="$media_photo_usage_description"',
            media,
        )
        self.assertIn('release_app_privacy_url="$release_privacy_url"', media)
        self.assertIn('release_app_support_url="$release_support_url"', media)
        self.assertIn(
            'PHOTO_LIBRARY_USAGE_DESCRIPTION="$RELEASE_PHOTO_LIBRARY_USAGE_DESCRIPTION"',
            workflow,
        )
        self.assertIn(
            'SHARE_EXTENSION_INFOPLIST_FILE="$RELEASE_SHARE_EXTENSION_INFOPLIST_FILE"',
            workflow,
        )
        self.assertIn("--expected-photo-library-usage-description", workflow)
        self.assertIn('APP_PRIVACY_URL="$RELEASE_APP_PRIVACY_URL"', workflow)
        self.assertIn('APP_SUPPORT_URL="$RELEASE_APP_SUPPORT_URL"', workflow)
        self.assertIn("--expected-app-privacy-url", workflow)
        self.assertIn("--expected-app-support-url", workflow)
        self.assertIn('--widget-info-plist "$widget_path/Info.plist"', workflow)

        simulator_smoke = SIMULATOR_SMOKE.read_text(encoding="utf-8")
        self.assertIn("--expected-app-privacy-url", simulator_smoke)
        self.assertIn(f"'{APP_PRIVACY_URL}'", simulator_smoke)
        self.assertIn("--expected-app-support-url", simulator_smoke)
        self.assertIn(f"'{APP_SUPPORT_URL}'", simulator_smoke)

    def test_disabled_uses_the_noncollecting_privacy_manifest(self) -> None:
        with (ROOT / "NekoWidget" / "PrivacyInfo.xcprivacy").open("rb") as handle:
            manifest = plistlib.load(handle)
        self.assertIs(manifest["NSPrivacyTracking"], False)
        self.assertEqual(manifest["NSPrivacyTrackingDomains"], [])
        self.assertEqual(manifest["NSPrivacyCollectedDataTypes"], [])

    def test_all_processed_bundles_carry_the_release_boundary(self) -> None:
        for relative in (
            "NekoWidget/Info.plist",
            "NekoWidgetWidget/Info.plist",
            "NekoWidgetShareExtension/Info.plist",
            "NekoWidgetShareExtension/Info.Disabled.plist",
        ):
            with self.subTest(relative=relative):
                source = (ROOT / relative).read_text(encoding="utf-8")
                self.assertIn("<key>SharingReleaseMode</key>", source)
                self.assertIn("<string>$(SHARING_RELEASE_MODE)</string>", source)

    def test_disabled_permission_copy_and_share_activation_are_truthful(self) -> None:
        app_info = (ROOT / "NekoWidget/Info.plist").read_text(encoding="utf-8")
        self.assertIn("$(PHOTO_LIBRARY_USAGE_DESCRIPTION)", app_info)
        self.assertIn("<key>AppPrivacyURL</key>", app_info)
        self.assertIn("$(APP_PRIVACY_URL)", app_info)
        self.assertIn("<key>AppSupportURL</key>", app_info)
        self.assertIn("$(APP_SUPPORT_URL)", app_info)
        self.assertNotIn("写真共有が有効なBuild", app_info)

        base_values = assignments(BASE_CONFIG)
        disabled_values = assignments(DISABLED_CONFIG)
        self.assertEqual(
            disabled_values["PHOTO_LIBRARY_USAGE_DESCRIPTION"],
            base_values["PHOTO_LIBRARY_USAGE_DESCRIPTION"],
        )

        with (ROOT / "NekoWidgetShareExtension/Info.plist").open("rb") as handle:
            enabled_share = plistlib.load(handle)
        with (ROOT / "NekoWidgetShareExtension/Info.Disabled.plist").open(
            "rb"
        ) as handle:
            disabled_share = plistlib.load(handle)
        enabled_rule = enabled_share["NSExtension"]["NSExtensionAttributes"][
            "NSExtensionActivationRule"
        ]
        disabled_rule = disabled_share["NSExtension"]["NSExtensionAttributes"][
            "NSExtensionActivationRule"
        ]
        self.assertEqual(
            enabled_rule["NSExtensionActivationSupportsImageWithMaxCount"], 1
        )
        self.assertEqual(disabled_rule, "extensionItems.@count == 0")
        enabled_without_extension = dict(enabled_share)
        disabled_without_extension = dict(disabled_share)
        enabled_without_extension.pop("NSExtension")
        disabled_without_extension.pop("NSExtension")
        self.assertEqual(enabled_without_extension, disabled_without_extension)

    def test_disabled_settings_exposes_general_policy_links(self) -> None:
        settings = (ROOT / "NekoWidget/Views/SettingsView.swift").read_text(
            encoding="utf-8"
        )
        configuration = (
            ROOT / "Shared/Sharing/SharingAPIConfiguration.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("struct AppPublicLinksConfiguration", configuration)
        self.assertIn('info["AppPrivacyURL"]', configuration)
        self.assertIn('info["AppSupportURL"]', configuration)
        self.assertIn("AppPublicLinksConfiguration.current.privacyURL", settings)
        self.assertIn("AppPublicLinksConfiguration.current.supportURL", settings)
        self.assertIn('"settings-privacy-policy"', settings)
        self.assertIn('"settings-support-page"', settings)

    def test_settings_guide_terms_and_notification_rows(self) -> None:
        # 11/11: 使い方 (first in ねこのまどについて), 利用規約 after the privacy
        # policy, and 通知 last in 写真とウィジェット. 11/24: 使い方 opens a page
        # with ウィジェットの置き方 first; the three documents are one row,
        # 「規約とポリシー」, each two taps from 設定.
        settings = (ROOT / "NekoWidget/Views/SettingsView.swift").read_text(encoding="utf-8")
        configuration = (ROOT / "Shared/Sharing/SharingAPIConfiguration.swift").read_text(encoding="utf-8")
        body = settings.split("    var body: some View {\n        Form {", 1)[1].split('.navigationTitle("設定")', 1)[0]
        order = ["AppAppearanceRow()", "notificationSettingsRow", 'Text("写真とウィジェット")',
                 "guideLinkRow", '"settings-support-page"', '"settings-policies"', 'Text("ねこのまどについて")']
        positions = [body.index(item) for item in order]
        self.assertEqual(positions, sorted(positions))
        for moved in ('"settings-widget-placement-guide"', '"settings-privacy-policy"', '"settings-terms-of-use"',
                      '"コミュニティ基準"', "termsOfUseLinkRow"):
            self.assertNotIn(moved, body)
        row = settings.split("private var guideLinkRow: some View {", 1)[1].split("\n    }\n", 1)[0]
        self.assertIn("NavigationLink { SettingsGuidePage() } label: {", row)
        self.assertIn('Label("使い方", systemImage: "book")', row)
        self.assertIn('.accessibilityIdentifier("settings-guide")', row)
        guide = settings.split("struct SettingsGuidePage: View {", 1)[1].split("\n}\n", 1)[0]
        self.assertLess(guide.index('"settings-widget-placement-guide"'), guide.index("guideURL"))
        self.assertIn("WidgetPlacementGuidePage()", guide)
        self.assertIn("if let url = AppPublicLinksConfiguration.current.guideURL {", guide)
        self.assertIn('.accessibilityIdentifier("settings-guide-page")', guide)
        self.assertIn('.navigationTitle("使い方")', guide)
        policies = settings.split("struct SettingsPoliciesPage: View {", 1)[1].split("\n}\n", 1)[0]
        order = ['"settings-privacy-policy"', '"settings-terms-of-use"', '"settings-community-standards"']
        positions = [policies.index(item) for item in order]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("if let url = AppPublicLinksConfiguration.termsOfUseURL {", policies)
        self.assertIn('ExternalLinkRow("利用規約", systemImage: "doc.plaintext")', policies)
        self.assertIn('ExternalLinkRow("プライバシーポリシー", systemImage: "doc.text")', policies)
        self.assertIn('ExternalLinkRow("コミュニティ基準", systemImage: "checkmark.shield")', policies)
        self.assertIn("SharingAPIConfiguration.current.isReviewVisible ? SharingAPIConfiguration.current.communityStandardsURL : nil",
                      policies)
        self.assertIn('.navigationTitle("規約とポリシー")', policies)
        self.assertIn("if SettingsPoliciesPage.hasAny {\n                    NavigationLink { SettingsPoliciesPage() } label: {", body)
        # 11/11: 外観 (自動・ライト・ダーク), set on the windows so sheets follow;
        # only the real root takes it, never a fixture.
        self.assertLess(body.index("AppAppearanceRow()"), body.index("                notificationSettingsRow"))
        for part in ('static let key = "app.appearance.v1"', 'case .system: NSLocalizedString("自動", comment: "")', 'case .light: NSLocalizedString("ライト", comment: "")',
                     'case .dark: NSLocalizedString("ダーク", comment: "")', "window.overrideUserInterfaceStyle = style",
                     'Label("外観", systemImage: "circle.lefthalf.filled")',
                     '.accessibilityIdentifier("settings-appearance")'):
            self.assertIn(part, settings)
        app = (ROOT / "NekoWidget/App/NekoWidgetApp.swift").read_text(encoding="utf-8")
        self.assertEqual(app.count("AppRecordProductionRoot().appAppearance()"), 2)
        self.assertEqual(app.count("AppRecordProductionRoot()"), 2)
        notifications = settings.split("private var notificationSettingsRow: some View {", 1)[1].split("\n    }\n", 1)[0]
        self.assertIn('ExternalLinkRow("通知", systemImage: "bell")', notifications)
        self.assertNotIn("SettingsActionRow", notifications)
        self.assertNotIn(".buttonStyle(", notifications)
        self.assertIn("UIApplication.openNotificationSettingsURLString", notifications)
        self.assertIn('.accessibilityIdentifier("settings-notifications")', notifications)
        # The guide is derived from the support page (…/support/ → …/guide/);
        # the EULA lives in one place for 設定 and the Plus screen.
        self.assertIn('guard value.hasSuffix("/support/") else { return nil }', configuration)
        self.assertIn('String(value.dropLast("support/".count)) + "guide/"', configuration)
        self.assertEqual(configuration.count("itunes/dev/stdeula/"), 1)
        self.assertIn('static let termsOfUseURL: URL? = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")',
                      configuration)

    def test_disabled_runtime_closes_nonstandard_entry_points(self) -> None:
        app_model = (ROOT / "NekoWidget/ViewModels/AppViewModel.swift").read_text(
            encoding="utf-8"
        )
        family_case = app_model.split("case .familyWindow:", 1)[1].split("guard let readyRoute", 1)[0]
        # Link problems use their own message (11/6), still an error and not an open.
        self.assertIn("ErrorMessage =", family_case)
        self.assertIn("return", family_case)
        self.assertNotIn("activatePrivateWindow", family_case)
        self.assertNotIn("isFamilyWindowPresented = true", family_case)

        main_tab = (ROOT / "NekoWidget/Views/MainTabView.swift").read_text(
            encoding="utf-8"
        )
        tab_body = main_tab.split("var body: some View", 1)[1].split(
            "private var settingsSheet", 1
        )[0]
        self.assertIn("if SharingAPIConfiguration.current.isReviewVisible", tab_body)
        self.assertLess(
            tab_body.index("if SharingAPIConfiguration.current.isReviewVisible"),
            tab_body.index("WindowListView("),
        )
        self.assertNotIn("private var activeWindowDestination", main_tab)
        self.assertNotIn("FamilyWindowView(", main_tab)
        self.assertNotIn("PairingView(", main_tab)
        self.assertFalse((ROOT / "NekoWidget/Views/FamilyWindowView.swift").exists())
        self.assertFalse((ROOT / "NekoWidget/Views/PairingView.swift").exists())

        share = (
            ROOT / "NekoWidgetShareExtension/ShareViewController.swift"
        ).read_text(encoding="utf-8")
        self.assertLess(
            share.index("guard !SharingAPIConfiguration.current.isDisabledRelease"),
            share.index("let loading ="),
        )
        self.assertLess(
            share.index("guard !SharingAPIConfiguration.current.isDisabledRelease"),
            share.index("let providers ="),
        )


    def test_stale_family_widget_and_polling_fail_closed(self) -> None:
        timeline = (
            ROOT / "NekoWidgetWidget/NekoWidgetTimelineProvider.swift"
        ).read_text(encoding="utf-8")
        self.assertEqual(timeline.count("guard WidgetPhotoSource.familyWindowSourceIsEnabled"), 2)
        first_guard = timeline.index("guard WidgetPhotoSource.familyWindowSourceIsEnabled")
        self.assertLess(first_guard, timeline.index("return familySnapshot"))
        second_guard = timeline.index(
            "guard WidgetPhotoSource.familyWindowSourceIsEnabled", first_guard + 1
        )
        self.assertLess(second_guard, timeline.index("return familyTimeline"))

        root_view = (ROOT / "NekoWidget/App/AppRootView.swift").read_text(
            encoding="utf-8"
        )
        self.assertNotIn("pollMomentSharingWhileActive", root_view)
        self.assertIn("await GroupAdmissionService.shared.refresh()", root_view)

    def test_foreground_sync_purges_an_upgraded_disabled_installation(self) -> None:
        configuration = (
            ROOT / "Shared/Sharing/SharingAPIConfiguration.swift"
        ).read_text(encoding="utf-8")
        purge_property = configuration.split(
            "var requiresLocalSharingPurge: Bool", 1
        )[1].split("var isDisabledRelease", 1)[0]
        self.assertIn("isDisabledRelease", purge_property)
        self.assertNotIn("!isAvailable", purge_property)

        guard_source = (
            ROOT / "NekoWidget/Services/PairingInstallationGuard.swift"
        ).read_text(encoding="utf-8")
        disabled_reset = guard_source.split(
            "static func resetLocalSharingForDisabledConfiguration()", 1
        )[1].split("private static func bootstrapWhileLocked", 1)[0]
        self.assertIn("SharingLifecycleGate.withExclusive", disabled_reset)
        self.assertIn("performCleanupWhileLocked", disabled_reset)

        cleanup = guard_source.split(
            "private static func performCleanupWhileLocked", 1
        )[1].split("private static func markerURL", 1)[0]
        cleanup_order = [
            cleanup.index("markCleanupRequired()"),
            cleanup.index("bumpEpochWhileLocked()"),
            cleanup.index("deleteAllSharingCredentials()"),
            cleanup.index("purgeSharedCache(removeAllWindows: removeAllWindows)"),
            cleanup.index("saveWhileLifecycleLocked(reset)"),
            cleanup.index("clearCleanupRequired()"),
        ]
        self.assertEqual(cleanup_order, sorted(cleanup_order))

        cache_purge = guard_source.split(
            "private static func purgeSharedCache(removeAllWindows: Bool = false)", 1
        )[1]
        self.assertIn("SharedContainer.sharingCacheDirectoryURL", cache_purge)
        self.assertNotIn("SharedContainer.containerURL", cache_purge)

        app_model = (ROOT / "NekoWidget/ViewModels/AppViewModel.swift").read_text(
            encoding="utf-8"
        )
        start = app_model.split("func start() async", 1)[1].split(
            "func requestAccess() async", 1
        )[0]
        foreground = app_model.split("func syncOnActive() async", 1)[1].split(
            "func handleURL", 1
        )[0]
        self.assertIn("maintainRetainedSharingStorage()", start)
        self.assertIn("maintainRetainedSharingStorage()", foreground)

        runtime = (
            ROOT / "NekoWidget/Services/SharingRuntimeSelfTest.swift"
        ).read_text(encoding="utf-8")
        disabled_upgrade = runtime.split(
            "private static func testDisabledUpgradePurge()", 1
        )[1].split("private static func testMomentReportOnlyTerminalGate", 1)[0]
        self.assertIn('releaseMode: "pairing-only"', disabled_upgrade)
        self.assertIn('releaseMode: "review-preview"', disabled_upgrade)
        self.assertIn('baseURL: URL(string: "https://unexpected.invalid")!', disabled_upgrade)
        self.assertIn('releaseMode: "disabled"', disabled_upgrade)
        self.assertIn("PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()", disabled_upgrade)
        maintenance = app_model.split("private func maintainRetainedSharingStorage()", 1)[1].split("func handleURL", 1)[0]
        self.assertIn("UIApplication.shared.isProtectedDataAvailable", maintenance)
        self.assertIn("SharingAPIConfiguration.current.requiresLocalSharingPurge", maintenance)
        self.assertIn("resetLocalSharingForDisabledConfigurationAsync()", maintenance)

    def test_ios_ci_runs_the_disabled_boundary_test(self) -> None:
        ios_build = IOS_BUILD.read_text(encoding="utf-8")
        self.assertIn("python3 ci/test-disabled-release-config.py", ios_build)
        self.assertIn("python3 ci/test-disabled-release-build-settings.py", ios_build)
        self.assertIn("validate-disabled-release-build-settings.py", ios_build)
        self.assertIn("-configuration Release", ios_build)
        smoke = (ROOT / "ci/run-simulator-smoke.sh").read_text(encoding="utf-8")
        self.assertGreaterEqual(
            smoke.count('-xcconfig "$PROJECT_DIRECTORY/Config.Disabled.xcconfig"'),
            2,
        )
        self.assertIn("TEST_RUNNER_NEKO_EXPECT_DISABLED_RELEASE=1 xcodebuild", smoke)
        self.assertNotRegex(
            smoke,
            r"(?m)^NEKO_EXPECT_DISABLED_RELEASE=1 xcodebuild",
        )
        self.assertNotIn("launchctl setenv NEKO_EXPECT_DISABLED_RELEASE", smoke)
        ui_test = (ROOT / "NekoWidgetUITests/PhotoPermissionUITests.swift").read_text(
            encoding="utf-8"
        )
        for identifier in (
            "window-family-window-review",
            "window-latest-family-photo",
            "settings-sharing-review",
        ):
            self.assertIn(identifier, ui_test)


if __name__ == "__main__":
    unittest.main()
