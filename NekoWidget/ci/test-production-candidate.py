"""Offline adversarial contract tests; macOS CI checks the actual generated products."""
import copy
import datetime
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile
import unittest
from unittest.mock import patch

import production_candidate as candidate
import distribution_profile


class OfficialPolicyURLTests(unittest.TestCase):
    def test_exact_official_urls_and_derived_guide(self):
        values = dict(candidate.OFFICIAL_POLICY_URLS)
        candidate.verify_official_policy_urls(values)
        self.assertEqual(values["APP_SUPPORT_URL"].removesuffix("support/") + "guide/",
                         "https://nekonomado.com/guide/")

    def test_signed_contract_rejects_old_or_wrong_policy_urls_before_building(self):
        for name in candidate.OFFICIAL_POLICY_URLS:
            for value in (candidate.OFFICIAL_POLICY_URLS[name].replace("https://nekonomado.com", "https://soso-so-27.github.io/neko-widget"),
                          candidate.OFFICIAL_POLICY_URLS[name] + "?redirect=1",
                          "https://nekonomado.com/wrong/"):
                contract = candidate.fixture()
                contract["synthetic"] = False
                contract["values"] = {k: v.replace(".candidate.test", ".nekonomado.com")
                                      for k, v in contract["values"].items()}
                contract["values"].update(candidate.OFFICIAL_POLICY_URLS)
                contract["values"][name] = value
                with self.subTest(name=name, value=value), self.assertRaises(ValueError):
                    candidate.settings(contract)


class ProductionCandidateTests(unittest.TestCase):
    def test_bundled_hosts_are_checked_in_binary_and_unicode_without_echoing(self):
        with tempfile.TemporaryDirectory() as root:
            app = Path(root)
            payload = app / "binary"
            host = "https://service.account.workers.dev/v1/usage"
            for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
                payload.write_bytes(b"\x01\x02" + host.encode(encoding))
                with self.assertRaisesRegex(ValueError, r"Public product contains a workers.dev host") as failure:
                    candidate.verify_public_hosts(app)
                self.assertNotIn("account", str(failure.exception))
            payload.write_bytes(b"a" * (4 * 1024 * 1024 - 12) + host.encode())
            with self.assertRaises(ValueError):
                candidate.verify_public_hosts(app)
            payload.write_bytes(b"https://usage.nekonomado.com/v1/usage\x00.workers.dev")
            candidate.verify_public_hosts(app)

    def setUp(self):
        self.contract = candidate.fixture()
        self.settings = candidate.settings(self.contract, synthetic=True)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.app = Path(self.temp.name) / "NekoWidget.app"
        for target, (relative, source, privacy) in candidate.TARGETS.items():
            directory = self.app / relative
            directory.mkdir(parents=True, exist_ok=True)
            info = plistlib.loads((candidate.ROOT / source / "Info.plist").read_bytes())
            for key, value in info.items():
                if isinstance(value, str) and re.fullmatch(r"\$\([A-Z_0-9]+\)", value) and value[2:-1] in self.settings:
                    info[key] = self.settings[value[2:-1]]
            info.update(CFBundleVersion="1", CFBundleShortVersionString="1.0", AppGroupIdentifier="group.synthetic")
            setting = {"NekoWidget": "APP_BUNDLE_IDENTIFIER", "NekoWidgetShareExtension": "SHARE_EXTENSION_BUNDLE_IDENTIFIER", "NekoWidgetWidgetExtension": "WIDGET_BUNDLE_IDENTIFIER"}[target]
            info["CFBundleIdentifier"] = re.search(r"(?m)^" + setting + r"\s*=\s*(\S+)", (candidate.ROOT / "Config.xcconfig").read_text(encoding="utf-8"))[1]
            if "GroupShareKeychainGroup" in info:
                info["GroupShareKeychainGroup"] = "SYNTHETIC1.jp.synthetic.group-share"
            (directory / "Info.plist").write_bytes(plistlib.dumps(info))
            (directory / "PrivacyInfo.xcprivacy").write_bytes((candidate.ROOT / privacy).read_bytes())

    def verify(self):
        return candidate.verify_products(self.app, self.contract, synthetic=True)

    def test_auto_save_copy_disclosure_is_required(self):
        info_path = self.app / "Info.plist"
        info = plistlib.loads(info_path.read_bytes())
        info["NSPhotoLibraryUsageDescription"] = info["NSPhotoLibraryUsageDescription"].replace("記録に足した写真のコピー", "写真")
        info_path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "NSPhotoLibraryUsageDescription"):
            self.verify()

    def test_no_meta_sdk_in_host_or_extensions(self):
        check = candidate.module("check-meta-sdk")
        for api in ("AppEvents", "import FacebookCore", "FBSDKCoreKit", "ATTrackingManager"):
            self.assertRegex(api, check.FORBIDDEN)
        safe = "binary:\n/usr/lib/libSystem.B.dylib\n"
        linked = safe + "@rpath/FBSDKCoreKit.framework/FBSDKCoreKit\n"
        # The offline fixtures have no Mach-O. Exercise the same product checks
        # with synthetic load commands, including an extension-only dependency.
        for product in (self.app, *self.app.rglob("*.appex")):
            path = product / "Info.plist"
            values = plistlib.loads(path.read_bytes())
            values["CFBundleExecutable"] = "Synthetic"
            path.write_bytes(plistlib.dumps(values))
        with patch.object(check.subprocess, "check_output", return_value=safe):
            check.check_product(self.app)
            embedded = self.app / "Frameworks/FBSDKCoreKit.framework"
            embedded.mkdir(parents=True)
            with self.assertRaises(ValueError):
                check.check_product(self.app)
            embedded.rmdir()
        for index in range(3):
            with patch.object(check.subprocess, "check_output", side_effect=[safe] * index + [linked]):
                with self.assertRaisesRegex(ValueError, "Advertising SDK linked"):
                    check.check_product(self.app)
        host = plistlib.loads((self.app / "Info.plist").read_bytes())
        for key in ("FacebookAppID", "FacebookAutoLogAppEventsEnabled", "NSUserTrackingUsageDescription"):
            with self.assertRaises(ValueError):
                check.check_plist({**host, key: True})

    def test_complete_three_product_contract(self):
        self.verify()

    def test_official_channel_url_cannot_be_used_as_base(self):
        self.contract["values"]["OFFICIAL_WINDOW_FEED_URL"] = "https://official.candidate.test/windows/black-cats/catalog.json"
        with self.assertRaisesRegex(ValueError, "app appends"):
            candidate.settings(self.contract, synthetic=True)

    def signature_fixture(self):
        team = "SYNTHETIC1"
        signed, profiles = {}, {}
        for target, (relative, _, _) in candidate.TARGETS.items():
            directory = self.app / relative
            info = plistlib.loads((directory / "Info.plist").read_bytes())
            values = {"application-identifier": f"{team}.{info['CFBundleIdentifier']}",
                      "com.apple.developer.team-identifier": team, "get-task-allow": False,
                      "com.apple.security.application-groups": [info["AppGroupIdentifier"]]}
            if target != "NekoWidgetWidgetExtension":
                values["keychain-access-groups"] = [f"{team}.{info['CFBundleIdentifier']}", info["GroupShareKeychainGroup"]]
                values["com.apple.developer.sensitivecontentanalysis.client"] = ["analysis"]
            if target == "NekoWidget":
                values.update({"com.apple.developer.applesignin": ["Default"], "aps-environment": "production",
                               "com.apple.developer.icloud-container-identifiers": [info["PersonalArchiveContainerIdentifier"]],
                               "com.apple.developer.icloud-services": ["CloudKit"],
                               "com.apple.developer.icloud-container-environment": "Production",
                               "com.apple.developer.associated-domains": ["applinks:nekonomado.com"],
                               "com.apple.developer.declared-age-range": True})
            allowed = copy.deepcopy(values)
            if "keychain-access-groups" in allowed:
                allowed["keychain-access-groups"] = [team + ".*", "com.apple.token"]
            if target == "NekoWidget":
                # Observed Apple profile shapes, with synthetic identities only.
                allowed["com.apple.developer.associated-domains"] = "*"
                allowed["com.apple.developer.icloud-services"] = "*"
                allowed["com.apple.developer.icloud-container-environment"] = ["Production", "Development"]
            signed[str(directory)] = values
            profiles[str(directory / "embedded.mobileprovision")] = {
                "Entitlements": allowed, "TeamIdentifier": [team],
                "ExpirationDate": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None) + datetime.timedelta(days=1)}
        return signed, profiles

    def verify_signature_fixture(self, signed, profiles):
        from types import SimpleNamespace
        def run(args, **kwargs):
            if args[:2] == ["codesign", "--verify"]:
                return SimpleNamespace(stdout=b"")
            source = profiles if args[0] == "security" else signed
            return SimpleNamespace(stdout=plistlib.dumps(source[args[-1]]))
        with patch.dict(os.environ, {"APPLE_TEAM_ID": "SYNTHETIC1"}), patch.object(candidate.subprocess, "run", side_effect=run):
            candidate.verify_signatures(self.app)

    def test_apple_profile_grant_shapes_accept_exact_production_products(self):
        self.verify_signature_fixture(*self.signature_fixture())

    def test_profile_wildcards_do_not_expand_reviewed_product_scope(self):
        for key, value in (("com.apple.developer.associated-domains", ["applinks:other.example"]),
                           ("com.apple.developer.icloud-services", ["CloudKit", "CloudDocuments"]),
                           ("com.apple.developer.icloud-container-environment", "Development")):
            with self.subTest(key=key):
                signed, profiles = self.signature_fixture()
                signed[str(self.app)][key] = value
                with self.assertRaises(ValueError):
                    self.verify_signature_fixture(signed, profiles)

    def test_missing_or_mismatched_profile_grants_still_reject(self):
        for key, value in (("com.apple.developer.associated-domains", None),
                           ("com.apple.developer.associated-domains", ["applinks:other.example"]),
                           ("com.apple.developer.icloud-services", ["CloudDocuments"]),
                           ("com.apple.developer.icloud-container-environment", ["Development"]),
                           ("com.apple.developer.sensitivecontentanalysis.client", "*"),
                           ("com.apple.security.application-groups", "*"),
                           # A profile made before the capability was turned on.
                           ("com.apple.developer.declared-age-range", None),
                           ("com.apple.developer.declared-age-range", False)):
            with self.subTest(key=key, value=value):
                signed, profiles = self.signature_fixture()
                permitted = profiles[str(self.app / "embedded.mobileprovision")]["Entitlements"]
                if value is None:
                    permitted.pop(key)
                else:
                    permitted[key] = value
                with self.assertRaises(ValueError):
                    self.verify_signature_fixture(signed, profiles)

    def test_public_candidate_requires_recipient_before_any_build(self):
        contract = copy.deepcopy(self.contract)
        contract["synthetic"] = False
        for name in candidate.URL_KEYS:
            contract["values"][name] = contract["values"][name].replace(".candidate.test", ".nekonomado.com")
        contract["values"].update(candidate.OFFICIAL_POLICY_URLS)
        # Structural fixture only: no deployed key or endpoint is contacted.
        raw = bytes(range(2, 34))
        contract["values"]["SHARING_MODERATION_PUBLIC_KEY"] = base64.urlsafe_b64encode(raw).decode().rstrip("=")
        contract["recipientSHA256"] = hashlib.sha256(raw).hexdigest()
        self.assertTrue(candidate.settings(contract)["SHARING_MODERATION_PUBLIC_KEY"])
        self.assertEqual(candidate.settings(contract)["APP_STORE_PAGE_PUBLISHED"], "NO")
        self.assertEqual(candidate.settings(contract, app_store_submission=True)["APP_STORE_PAGE_PUBLISHED"], "YES")
        for empty in ("", "   ", None):
            broken = copy.deepcopy(contract)
            broken["values"]["SHARING_MODERATION_PUBLIC_KEY"] = empty
            with self.subTest(empty=empty), patch.object(candidate.subprocess, "run") as run:
                with self.assertRaisesRegex(ValueError, "requires SHARING_MODERATION_PUBLIC_KEY"):
                    candidate.run_build(broken, ["-sdk", "iphoneos", "archive"])
                run.assert_not_called()
        # The supported Simulator fixture remains separate and non-distributable.
        self.assertEqual(candidate.settings(self.contract, synthetic=True)["SHARING_MODERATION_PUBLIC_KEY"], candidate.SYNTHETIC_KEY)

    def test_generated_public_host_cannot_lose_the_recipient_key(self):
        path = self.app / "Info.plist"
        info = plistlib.loads(path.read_bytes())
        info["SharingModerationPublicKey"] = ""
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "SharingModerationPublicKey"):
            self.verify()

    def test_synthetic_never_a_signed_candidate(self):
        with self.assertRaises(ValueError):
            candidate.settings(self.contract)
        contract = copy.deepcopy(self.contract)
        contract["synthetic"] = False
        with self.assertRaises(ValueError):
            candidate.settings(contract)
        with self.assertRaises(ValueError):
            candidate.run_build(self.contract, ["archive", "-sdk", "iphoneos"], synthetic=True)

    def test_settings_probe_cannot_consume_archive_output_paths(self):
        from types import SimpleNamespace
        result = SimpleNamespace(stdout=json.dumps([{"target": "NekoWidget", "buildSettings": {
            **self.settings, "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "NEKO_HOST_APP"}}]))
        with patch.object(candidate.subprocess, "run", return_value=result) as run:
            candidate.run_build(self.contract, ["-sdk", "iphonesimulator", "-archivePath", "candidate.xcarchive",
                                               "-resultBundlePath", "candidate.xcresult", "archive"], synthetic=True)
        probe, archive = [call.args[0] for call in run.call_args_list]
        self.assertNotIn("-archivePath", probe); self.assertNotIn("candidate.xcarchive", probe)
        self.assertNotIn("-resultBundlePath", probe); self.assertNotIn("candidate.xcresult", probe)
        self.assertIn("-archivePath", archive); self.assertIn("-resultBundlePath", archive)
        self.assertFalse(any(item.startswith("SWIFT_ACTIVE_COMPILATION_CONDITIONS=") for item in archive))

    def test_build_for_testing_uses_the_same_settings_boundary(self):
        from types import SimpleNamespace
        result = SimpleNamespace(stdout=json.dumps([{"target": "NekoWidget", "buildSettings": {
            **self.settings, "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "NEKO_HOST_APP"}}]))
        with patch.object(candidate.subprocess, "run", return_value=result) as run:
            candidate.run_build(self.contract, ["-sdk", "iphonesimulator", "build-for-testing"], synthetic=True)
        probe, build = [call.args[0] for call in run.call_args_list]
        self.assertIn("-showBuildSettings", probe)
        self.assertNotIn("build-for-testing", probe)
        self.assertIn("build-for-testing", build)
        result.stdout = result.stdout.replace('NEKO_HOST_APP', 'NEKO_HOST_APP INTERNAL_PRESENTATION')
        with patch.object(candidate.subprocess, "run", return_value=result) as run, self.assertRaises(ValueError):
            candidate.run_build(self.contract, ["-sdk", "iphonesimulator", "build-for-testing"], synthetic=True)
        self.assertEqual(run.call_count, 1)

    def test_testing_coverage_option_is_preserved_only_on_real_build(self):
        from types import SimpleNamespace
        result = SimpleNamespace(stdout=json.dumps([{"target": "NekoWidget", "buildSettings": {
            **self.settings, "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "NEKO_HOST_APP"}}]))
        for value in ("YES", "NO"):
            with self.subTest(coverage=value), patch.object(candidate.subprocess, "run", return_value=result) as run:
                candidate.run_build(self.contract, ["-sdk", "iphonesimulator", "-enableCodeCoverage", value,
                                                   "build-for-testing"], synthetic=True)
            probe, build = [call.args[0] for call in run.call_args_list]
            self.assertNotIn("-enableCodeCoverage", probe)
            self.assertNotIn(value, probe)
            self.assertEqual(build[build.index("-enableCodeCoverage") + 1], value)
            self.assertIn("build-for-testing", build)

    def test_resolved_conditions_reject_debug_and_missing_target_boundary(self):
        from types import SimpleNamespace
        for target, conditions in [("NekoWidget", ""), ("NekoWidget", "DEBUG NEKO_HOST_APP"),
                                   ("NekoWidgetShareExtension", "NEKO_HOST_APP")]:
            rows = [{"target": "NekoWidget", "buildSettings": {**self.settings, "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "NEKO_HOST_APP"}},
                    {"target": target, "buildSettings": {**self.settings, "SWIFT_ACTIVE_COMPILATION_CONDITIONS": conditions}}]
            result = SimpleNamespace(stdout=json.dumps(rows))
            with patch.object(candidate.subprocess, "run", return_value=result) as run, self.assertRaises(ValueError):
                candidate.run_build(self.contract, ["-sdk", "iphonesimulator", "build"], synthetic=True)
            self.assertEqual(run.call_count, 1, "Must fail before compilation")

    def test_internal_defines_rejected_before_build_for_every_product(self):
        from types import SimpleNamespace
        for target in candidate.TARGETS:
            for key, value in [
                ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "INTERNAL_PRESENTATION NEKO_HOST_APP NEKO_SHARE_EXTENSION"),
                ("INTERNAL_PRESENTATION_CONDITION", "INTERNAL_PRESENTATION"),
                ("OTHER_SWIFT_FLAGS", "-DINTERNAL_PRESENTATION"),
                ("OTHER_SWIFT_FLAGS", "-D INTERNAL_PRESENTATION"),
                ("OTHER_SWIFT_FLAGS", '-D "INTERNAL_PRESENTATION"'),
                ("OTHER_SWIFT_FLAGS", "-Xfrontend -D -Xfrontend INTERNAL_PRESENTATION"),
                ("OTHER_SWIFT_FLAGS", "-DDEBUG"),
                ("OTHER_SWIFT_FLAGS", "-DWIDGET_SCREENSHOT_FIXTURE"),
            ]:
                rows = [{"target": name, "buildSettings": {
                    **self.settings,
                    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": {
                        "NekoWidget": "NEKO_HOST_APP", "NekoWidgetShareExtension": "NEKO_SHARE_EXTENSION",
                        "NekoWidgetWidgetExtension": ""}[name]}} for name in candidate.TARGETS]
                next(row for row in rows if row["target"] == target)["buildSettings"][key] = value
                result = SimpleNamespace(stdout=json.dumps(rows))
                with self.subTest(target=target, key=key, value=value):
                    with patch.object(candidate.subprocess, "run", return_value=result) as run, self.assertRaises(ValueError):
                        candidate.run_build(self.contract, ["-sdk", "iphonesimulator", "build"], synthetic=True)
                    self.assertEqual(run.call_count, 1, "Internal code must be rejected before compilation")

    def test_reject_recipient_origin_and_incomplete_inputs(self):
        for key, value in [("SHARING_MODERATION_PUBLIC_KEY", "T5C7__1xlc4XmIDr6zTJqMtdhBjPnMD10O3vFK_bYWg"),
                           ("SHARING_MODERATION_PUBLIC_KEY", "A" * 43),
                           ("SHARING_API_BASE_URL", "https://staging.candidate.test"),
                           ("SHARING_API_BASE_URL", "http://api.candidate.test"),
                           ("SHARING_API_BASE_URL", "https://api.candidate.test/private"),
                           ("APP_PRIVACY_URL", "https://user:secret@policy.candidate.test/privacy/"),
                           ("OFFICIAL_WINDOW_FEED_URL", ""),
                           ("MANAGED_PRESERVATION_MEMBERSHIP_AUDIENCE", "neko-staging")]:
            contract = copy.deepcopy(self.contract); contract["values"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                candidate.settings(contract, synthetic=True)
        contract = copy.deepcopy(self.contract); contract["recipientSHA256"] = "0" * 64
        with self.assertRaises(ValueError): candidate.settings(contract, synthetic=True)
        contract = copy.deepcopy(self.contract); contract["values"].pop("APP_SUPPORT_URL")
        with self.assertRaises(ValueError): candidate.settings(contract, synthetic=True)

    def test_preservation_audience_matches_the_client_and_server_wire_format(self):
        key = "MANAGED_PRESERVATION_MEMBERSHIP_AUDIENCE"
        contract = copy.deepcopy(self.contract)
        contract["values"][key] = "neko.app:production_1"
        self.assertEqual(candidate.settings(contract, synthetic=True)[key], contract["values"][key])
        validator = candidate.module("validate-production-settings")
        for value in ("-neko-prod", "_neko-prod", "neko prod", "neko:Staging", "a" * 7, "a" * 129):
            contract["values"][key] = value
            with self.subTest(value=value), self.assertRaises(ValueError):
                candidate.settings(contract, synthetic=True)
            with self.subTest(value=value), self.assertRaisesRegex(AssertionError, "production audience required"):
                validator.verify({**self.settings, key: value})

    def test_every_target_rejects_internal_tools_and_mismatched_mode(self):
        for relative, _, _ in candidate.TARGETS.values():
            path = self.app / relative / "Info.plist"
            original = path.read_bytes()
            for key, value in [("SharingReleaseMode", "media-staging"), ("OwnerInternalReportsDisabled", "YES"),
                               ("SharingInternalEncryptedReportEnabled", True), ("SharingInternalEncryptedReportScope", "internal"),
                               ("CFBundleVersion", "2"), ("AppGroupIdentifier", "other")]:
                info = plistlib.loads(original); info[key] = value; path.write_bytes(plistlib.dumps(info))
                with self.subTest(target=relative, key=key), self.assertRaises(ValueError): self.verify()
                path.write_bytes(original)

    def test_feature_transport_and_recipient_mutations(self):
        mutations = {"": {"FamilyNotebookProductionEnabled": "NO", "SharingModerationPublicKey": "wrong",
                          "ManagedPreservationOrigin": "https://other.candidate.test", "PlusBillingAPIBaseURL": "https://other.candidate.test",
                          "MembershipAccessEnforced": "NO", "PersonalArchiveReadOnly": "NO", "OfficialWindowFeedURL": "",
                          "SharingShareExtensionSendEnabled": "YES", "GroupReportingProductionEnabled": "NO"},
                     "PlugIns/NekoWidgetShareExtension.appex": {"GroupShareAPIBaseURL": "https://other.candidate.test",
                          "SharingModerationPublicKey": "unexpected", "SharingShareExtensionSendEnabled": "YES", "GroupShareKeychainGroup": "wrong"},
                     "PlugIns/NekoWidgetWidgetExtension.appex": {"MembershipAccessEnforced": "NO", "OfficialWindowFeedURL": "", "GroupShareKeychainGroup": "unexpected"}}
        for relative, values in mutations.items():
            path = self.app / relative / "Info.plist"; original = path.read_bytes()
            for key, value in values.items():
                info = plistlib.loads(original); info[key] = value; path.write_bytes(plistlib.dumps(info))
                with self.subTest(target=relative, key=key), self.assertRaises(ValueError): self.verify()
                path.write_bytes(original)

    def test_privacy_manifests_and_extension_activation(self):
        for relative, _, _ in candidate.TARGETS.values():
            path = self.app / relative / "PrivacyInfo.xcprivacy"; original = path.read_bytes()
            value = plistlib.loads(original); value["NSPrivacyTracking"] = True; path.write_bytes(plistlib.dumps(value))
            with self.assertRaises(ValueError): self.verify()
            path.write_bytes(original)
        path = self.app / "PlugIns/NekoWidgetShareExtension.appex/Info.plist"
        value = plistlib.loads(path.read_bytes()); value["NSExtension"]["NSExtensionAttributes"]["NSExtensionActivationRule"] = "TRUEPREDICATE"
        path.write_bytes(plistlib.dumps(value))
        with self.assertRaises(ValueError): self.verify()

    def test_preservation_contact_disclosures_are_required(self):
        pilot = candidate.module("preservation-pilot-release")
        privacy_path = self.app / "PrivacyInfo.xcprivacy"
        for name in ("NSPrivacyCollectedDataTypePhoneNumber", "NSPrivacyCollectedDataTypePhysicalAddress"):
            with self.subTest(name=name):
                privacy = plistlib.loads(privacy_path.read_bytes())
                entries = privacy["NSPrivacyCollectedDataTypes"]
                entry = next(entry for entry in entries if entry["NSPrivacyCollectedDataType"] == name)
                entries.remove(entry)
                with self.assertRaisesRegex(ValueError, "incomplete"):
                    pilot.verify_collections(privacy, pilot.EXTRA_COLLECTIONS)
                entries.append({**entry, "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAnalytics"]})
                with self.assertRaisesRegex(ValueError, name):
                    pilot.verify_collections(privacy, pilot.EXTRA_COLLECTIONS)

    def test_distribution_is_explicit_and_export_is_not_internal_or_upload(self):
        distribution_profile.validate(candidate.PROFILE, "production", False)
        for profile, mode, internal in [(candidate.PROFILE, "media-staging", False), (candidate.PROFILE, "production", True),
                                       ("owner-internal", "production", False), ("existing-reviewed", "production", False)]:
            with self.assertRaises(ValueError): distribution_profile.validate(profile, mode, internal)
        options = plistlib.loads((candidate.ROOT / "ci/ExportOptions.plist.template").read_bytes())
        candidate.verify_export(options)
        for key, value in [("testFlightInternalTestingOnly", True), ("destination", "upload"), ("method", "debugging"),
                           ("signingStyle", "automatic"), ("manageAppVersionAndBuildNumber", True)]:
            with self.assertRaises(ValueError): candidate.verify_export({**options, key: value})

    def test_public_prepare_rejects_the_internal_family_switch_before_writing(self):
        output = Path(self.temp.name) / "public-contract.json"
        envfile = Path(self.temp.name) / "env"
        env = {"PRODUCTION_CANDIDATE_CONFIG": json.dumps(self.contract), "PRODUCTION_CANDIDATE_APPROVED": "YES",
               "FAMILY_NOTEBOOK_STAGING_REQUESTED": "true", "GITHUB_ENV": str(envfile)}
        with patch.dict(os.environ, env, clear=True), patch("sys.argv", ["candidate", "prepare", "--contract", str(output)]), \
             patch.object(candidate, "settings", return_value=self.settings), self.assertRaisesRegex(ValueError, "internal switches"):
            candidate.main()
        self.assertFalse(output.exists())
        self.assertFalse(envfile.exists())

    def test_owner_export_does_not_change_production_app_configuration(self):
        options = plistlib.loads((candidate.ROOT / "ci/ExportOptions.plist.template").read_bytes())
        with self.assertRaises(ValueError): candidate.verify_export(options, owner_only=True)
        options['testFlightInternalTestingOnly'] = True
        candidate.verify_export(options, owner_only=True)
        with self.assertRaises(ValueError): candidate.verify_export(options)
        self.assertEqual(candidate.settings(self.contract, synthetic=True), self.settings)

    def test_store_link_opt_in_requires_submission_export(self):
        output = Path(self.temp.name) / "submission-contract.json"
        envfile = Path(self.temp.name) / "submission-env"
        env = {"PRODUCTION_CANDIDATE_CONFIG": json.dumps(self.contract),
               "PRODUCTION_CANDIDATE_APPROVED": "YES", "GITHUB_ENV": str(envfile),
               "APP_STORE_SUBMISSION_REQUESTED": "true"}
        arguments = ["candidate", "prepare", "--contract", str(output)]
        for owner, upload in (("true", "false"), ("false", "true")):
            with patch.dict(os.environ, {**env, "PRODUCTION_CANDIDATE_OWNER_ONLY": owner,
                                         "UPLOAD_TO_TESTFLIGHT": upload}, clear=True), \
                 patch("sys.argv", arguments), self.assertRaisesRegex(ValueError, "submission export"):
                candidate.main()
            self.assertFalse(output.exists())
            self.assertFalse(envfile.exists())
        for requested in ("false", "true"):
            with patch.dict(os.environ, {**env, "APP_STORE_SUBMISSION_REQUESTED": requested}, clear=True), \
                 patch("sys.argv", arguments), patch.object(candidate, "settings", return_value=self.settings) as settings:
                candidate.main()
                settings.assert_called_once_with(self.contract, app_store_submission=requested == "true")
            self.assertIn(f"RELEASE_APP_STORE_SUBMISSION={requested}", envfile.read_text(encoding="utf-8").splitlines())

    def test_ordinary_products_reject_published_store_link(self):
        path = self.app / "Info.plist"
        info = plistlib.loads(path.read_bytes())
        self.assertEqual(info.get("AppStorePagePublished"), "NO")
        info["AppStorePagePublished"] = "YES"
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "AppStorePagePublished"):
            self.verify()
        with self.assertRaisesRegex(ValueError, "Synthetic build cannot enable"):
            candidate.settings(self.contract, synthetic=True, app_store_submission=True)

    def test_upload_requires_both_owner_only_selection_and_protected_approval(self):
        output = Path(self.temp.name) / 'contract.json'
        env = {'PRODUCTION_CANDIDATE_CONFIG': json.dumps(self.contract), 'PRODUCTION_CANDIDATE_APPROVED': 'YES',
               'UPLOAD_TO_TESTFLIGHT': 'true', 'GITHUB_ENV': str(Path(self.temp.name) / 'env')}
        for selection, approval in [('false','YES'),('true','NO')]:
            with patch.dict(os.environ, {**env,'PRODUCTION_CANDIDATE_OWNER_ONLY':selection,'PRODUCTION_CANDIDATE_OWNER_UPLOAD_APPROVED':approval}, clear=True), \
                 patch('sys.argv',['candidate','prepare','--contract',str(output)]), \
                 patch.object(candidate,'settings',return_value=self.settings), self.assertRaisesRegex(ValueError,'owner-only approval'):
                candidate.main()
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
