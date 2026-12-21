#!/usr/bin/env python3
"""Ensure split jobs conserve checks and cannot reuse partial/legacy evidence."""

import contextlib
import copy
import io
import datetime as dt
import importlib.util
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch

import ios_ci_scope as scope

CI = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("planner", CI / "plan-ios-ci.py")
planner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(planner)


def workflow_jobs():
    workflow = (CI.parents[1] / ".github/workflows/ios-build.yml").read_text(encoding="utf-8")
    return dict(re.findall(r"^  ([\w-]+):\n(.*?)(?=^  [\w-]+:\n|\Z)",
                           workflow.split("\njobs:\n", 1)[1], re.M | re.S))


class LaneTests(unittest.TestCase):
    def test_restore_pages_exact_six_sources_and_five_existing_ui_cases(self):
        self.assertEqual(len(scope.RESTORE_PAGES_PATHS), 6)
        changes = {path: ("before", "after") for path in scope.RESTORE_PAGES_PATHS}
        digests = {path: list(map(scope.source_digest, values)) for path, values in changes.items()}
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
            "func " + name.rsplit("/", 1)[1] + "() {}" for name in scope.RESTORE_PAGES_TESTS) + "\n}"
        with patch.object(scope, "RESTORE_PAGES_DIGESTS", digests), \
                patch.object(scope, "managed_validation_source", return_value=tests):
            self.assertEqual(scope.select_scope(changes), scope.RESTORE_PAGES_SCOPE)
            for path in changes:
                self.assertEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), scope.FULL_SCOPE)
                for index in (0, 1):
                    pair = list(changes[path]); pair[index] += "unknown"
                    self.assertEqual(scope.select_scope(changes | {path: tuple(pair)}), scope.FULL_SCOPE)
            for path in ("unknown.swift", *planner.RESTORE_PAGES_CONTROLS,
                         ".github/workflows/preservation-service.yml", scope.MEMORY_TEST_PATH):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
            for method in scope.RESTORE_PAGES_TESTS:
                name = "func " + method.rsplit("/", 1)[1] + "() {}"
                for replacement in ("", "// " + name, name + "\n" + name):
                    with patch.object(scope, "managed_validation_source", return_value=tests.replace(name, replacement)):
                        self.assertEqual(scope.select_scope(changes), scope.FULL_SCOPE)

    def test_restore_pages_keeps_full_build_photos_both_os_runtime_and_five_ui(self):
        selected = scope.RESTORE_PAGES_SCOPE
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.RESTORE_PAGES_TESTS)
        self.assertEqual(len(set(scope.RESTORE_PAGES_TESTS)), 5)
        self.assertEqual(scope.lane_tests(selected, "runtime"), scope.lane_tests(scope.FULL_SCOPE, "runtime"))
        self.assertEqual(planner.required_jobs_from_scope(selected), (
            planner.BUILD, planner.BOOTSTRAP_SMOKE, scope.lane_job(selected, "runtime"), scope.lane_job(selected, "app-ui")))
        self.assertEqual(scope.smoke_tests(selected), scope.smoke_tests(scope.SAVE_SETTINGS_LIST_RACE_SCOPE))
        for lane in scope.LANES[2:]:
            with self.assertRaises(ValueError): scope.lane_tests(selected, lane)
        paths = sorted(scope.RESTORE_PAGES_PATHS)
        self.assertTrue(scope.accepts_paths(selected, paths + ["handoffs/restore-pages.md"]))
        for bad in ([], paths[:-1], paths + paths[:1], paths + ["unknown.swift"]):
            self.assertFalse(scope.accepts_paths(selected, bad))

    def test_photo_library_root_return_lifecycle_contracts(self):
        result = subprocess.run(
            [sys.executable, "-X", "utf8", str(CI / "test-photo-library-reading-controls.py")],
            cwd=CI.parents[1], capture_output=True, text=True, encoding="utf-8", timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_month_jump_return_keeps_exact_photo_and_bounded_wait(self):
        source = (CI.parent / "NekoWidgetUITests/PhotoPermissionUITests.swift").read_text(encoding="utf-8")
        expected = '    @MainActor\n    func testMonthJumpReachesPhotoBeyondInitialGridBatch() {\n        let app = XCUIApplication()\n        app.launchArguments = ["--app-store-screenshot-fixture", "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]\n        app.launchEnvironment["NEKO_UX_RECOVERY_CASE"] = "paging"\n        app.launchEnvironment["NEKO_PHOTO_UI_PREFERENCES_SUITE"] = "PhotoMonthJumpUITest.\\(UUID().uuidString)"\n        app.launch()\n        openPhotosTab(in: app)\n        let jump = app.buttons["photo-library-month-jump"]\n        XCTAssertTrue(jump.waitForExistence(timeout: 10))\n        reveal(jump, in: app)\n        jump.tap()\n        let september = app.buttons["2025年9月"]\n        XCTAssertTrue(september.waitForExistence(timeout: 5))\n        september.tap()\n        let firstSeptemberPhotoIdentifier = "photo-hub-photo-app-store-screenshot-fixture-page-31"\n        let firstSeptemberPhoto = app.buttons[firstSeptemberPhotoIdentifier].firstMatch\n        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(\n            predicate: NSPredicate(format: "hittable == true"), object: firstSeptemberPhoto\n        )], timeout: 10), .completed)\n        XCTAssertEqual(app.buttons.matching(identifier: firstSeptemberPhotoIdentifier).count, 1)\n        firstSeptemberPhoto.tap()\n        // 11/22: the viewer no longer shows 「31 / 50」 (VoiceOver hears it in\n        // the date\'s hint). Each fixture page is one day apart, so the date\n        // in the title says the browser opened page 31 itself.\n        let openedDate = app.descendants(matching: .any)["photo-browser-date"].firstMatch\n        let pageThirtyOneDate = Date(timeIntervalSince1970: 1_754_006_400 + 31 * 86_400)\n            .formatted(.dateTime.year().month().day().locale(Locale(identifier: "ja_JP")))\n        let openedPageThirtyOne = { XCTNSPredicateExpectation(\n            predicate: NSPredicate(format: "value == %@", pageThirtyOneDate), object: openedDate) }\n        XCTAssertEqual(XCTWaiter.wait(for: [openedPageThirtyOne()], timeout: 10), .completed,\n                       "The month jump must open page 31 (\\(pageThirtyOneDate)).")\n        app.navigationBars["写真"].buttons.element(boundBy: 0).tap()\n        // Returning restores the exact row asynchronously.\n        // Wait on that same photo, without scrolling or choosing a substitute.\n        print("[PhotoMonthJumpReturn] Back completed; waiting for original page-31 without scrolling")\n        let returnedToMonthRow = XCTNSPredicateExpectation(\n            predicate: NSPredicate(format: "hittable == true"), object: firstSeptemberPhoto)\n        let returned = XCTWaiter.wait(for: [returnedToMonthRow], timeout: 5)\n        let returnedMatches = app.buttons.matching(identifier: firstSeptemberPhotoIdentifier).count\n        if returned != .completed || returnedMatches != 1 {\n            capture("photo-grid-month-jump-return-failed")\n            let diagnostic = XCTAttachment(string: app.debugDescription)\n            diagnostic.name = "photo-grid-month-jump-return-hierarchy"\n            diagnostic.lifetime = .keepAlways\n            add(diagnostic)\n        }\n        print("[PhotoMonthJumpReturn] waiter=\\(returned) matches=\\(returnedMatches)")\n        XCTAssertEqual(returned, .completed, "Returning restores the same September row")\n        XCTAssertEqual(returnedMatches, 1)\n        XCTAssertTrue(firstSeptemberPhoto.isHittable)\n        capture("photo-grid-month-jump-beyond-first-batch")\n        firstSeptemberPhoto.tap()\n        XCTAssertEqual(XCTWaiter.wait(for: [openedPageThirtyOne()], timeout: 10), .completed,\n                       "Reopening from the restored row must open page 31 again.")\n        app.terminate()\n    }'

        def verifies(value):
            active = scope.swift_declaration_source(value)
            if active is None:
                return False
            owners = list(re.finditer(r"(?ms)^final class SoloMemoriesUITests: XCTestCase \{\n.*?^\}", active))
            if len(owners) != 1:
                return False
            start, end = owners[0].span()
            owner, masked = value[start:end], active[start:end]
            methods = list(re.finditer(
                r"(?ms)^    @MainActor\n    func testMonthJumpReachesPhotoBeyondInitialGridBatch\(\) \{\n.*?^    \}", masked))
            if len(methods) != 1:
                return False
            first, last = methods[0].span()
            return owner[first:last] == expected and masked[first:last] == scope.swift_declaration_source(expected)

        self.assertTrue(verifies(source))
        replacements = (
            ("photo-hub-photo-app-store-screenshot-fixture-page-31", "photo-hub-photo-app-store-screenshot-fixture-page-1"),
            ('predicate: NSPredicate(format: "hittable == true"), object: firstSeptemberPhoto)',
             'predicate: NSPredicate(format: "exists == true"), object: firstSeptemberPhoto)'),
            ('object: firstSeptemberPhoto)', 'object: jump)'),
            ('XCTWaiter.wait(for: [returnedToMonthRow], timeout: 5)', 'XCTWaiter.wait(for: [returnedToMonthRow], timeout: 60)'),
            ('XCTWaiter.wait(for: [returnedToMonthRow], timeout: 5)', 'XCTWaiter.Result.completed'),
            ('XCTAssertEqual(returned, .completed, "Returning restores the same September row")', 'XCTAssertTrue(true)'),
            ('XCTAssertEqual(returnedMatches, 1)', 'XCTAssertTrue(true)'),
            ('XCTAssertTrue(firstSeptemberPhoto.isHittable)', 'XCTAssertTrue(firstSeptemberPhoto.exists)'),
            ('capture("photo-grid-month-jump-return-failed")', 'print("failure")'),
            ('XCTAttachment(string: app.debugDescription)', 'XCTAttachment(string: "unavailable")'),
        )
        for old, new in replacements:
            with self.subTest(old=old):
                self.assertIn(old, expected)
                self.assertFalse(verifies(source.replace(expected, expected.replace(old, new), 1)))
        reopen = '        firstSeptemberPhoto.tap()\n        XCTAssertEqual(XCTWaiter.wait(for: [openedPageThirtyOne()], timeout: 10), .completed,\n                       "Reopening from the restored row must open page 31 again.")\n        app.terminate()'
        self.assertEqual(expected.count(reopen), 1)
        for index, changed in enumerate((
            expected.replace(reopen, '        app.terminate()', 1),
            expected.replace(reopen, reopen.replace('[openedPageThirtyOne()]', '[]'), 1),
            expected.replace('        let returnedToMonthRow', '        app.swipeUp()\n        let returnedToMonthRow', 1),
            "/*\n" + expected + "\n*/",
            "#if false\n" + expected + "\n#endif",
            expected + "\n" + expected,
        )):
            with self.subTest(case=index):
                self.assertFalse(verifies(source.replace(expected, changed, 1)))

    def test_favorites_accessibility_contract_keeps_normal_and_recovery_values(self):
        job = workflow_jobs()["build-without-signing"]
        programs = re.findall(
            r"(?ms)^          # Favorites accessibility normal/recovery contract\n"
            r"          python3 - <<'PY'\n(.*?)^          PY$", job)
        self.assertEqual(len(programs), 1)
        program = compile(textwrap.dedent(programs[0]), "<favorites-accessibility-contract>", "exec")
        source = (CI.parent / "NekoWidget/Views/LikedPhotosView.swift").read_text(encoding="utf-8")
        galleries = re.findall(r"(?ms)^struct SavedMemoriesGalleryView: View \{\n.*?^\}", source)
        self.assertEqual(len(galleries), 1)
        gallery = galleries[0]

        def accepts(value):
            with patch.object(Path, "read_text", return_value=value), \
                    patch.object(sys, "path", list(sys.path)), contextlib.redirect_stdout(io.StringIO()):
                try:
                    exec(program, {})
                except SystemExit:
                    return False
            return True

        self.assertTrue(accepts(source))
        helper = re.search(r"(?ms)^    private var galleryAccessibilityValue: String \{\n.*?^    \}", gallery).group(0)
        replacements = (
            ('.accessibilityValue(galleryAccessibilityValue)', '.accessibilityValue("wrong")'),
            ('.accessibilityIdentifier("saved-memories-gallery")', '.accessibilityIdentifier("wrong-gallery")'),
            ('guard hasPhotoAccess else', 'guard true else'),
            ('if savedStateReadFailed', 'if false'),
            ('if unavailableSavedPhotoCount > 0', 'if unavailableSavedPhotoCount > 999'),
            ('写真へのアクセスが必要です', '写真はありません'),
            (r'"\(unavailableSavedPhotoCount.formatted())"', r'"\(visiblePhotos.count.formatted())"'),
            ('一部を読み込めませんでした', '保存済みです'),
            (r'表示できない写真%@枚', 'すべて表示できます'),
            (r'NSLocalizedString("お気に入り、%@枚", comment: "")', 'return "お気に入り"'),
        )
        for old, new in replacements:
            with self.subTest(old=old):
                owner = gallery if old.startswith(".accessibility") else helper
                self.assertEqual(owner.count(old), 1)
                replacement = owner.replace(old, new, 1)
                changed = replacement if owner == gallery else gallery.replace(helper, replacement, 1)
                self.assertFalse(accepts(source.replace(gallery, changed, 1)))

        binding = '.accessibilityIdentifier("saved-memories-gallery")\n        .accessibilityValue(galleryAccessibilityValue)'
        for index, changed in enumerate((
            gallery.replace(helper, "/*\n" + helper + "\n*/", 1),
            gallery.replace(binding, "/*\n" + binding + "\n*/", 1),
            gallery.replace(helper, helper + "\n" + helper, 1),
            gallery.replace(helper, "#if DEBUG\n" + helper + "\n#endif", 1),
            gallery.replace(".accessibilityValue(galleryAccessibilityValue)",
                            r'.accessibilityValue("お気に入り、\(visiblePhotos.count.formatted())枚")', 1),
        )):
            with self.subTest(case=index):
                self.assertFalse(accepts(source.replace(gallery, changed, 1)))

        unused = '\n    private var unusedAccessibilityProbe: some View {\n        EmptyView()\n        ' + binding + '\n    }\n'
        moved = gallery.replace(binding, '.accessibilityIdentifier("saved-memories-gallery")\n        .accessibilityValue("wrong")', 1)
        moved = moved.replace(helper, helper + unused, 1)
        for index, value in enumerate((
            source.replace(gallery, "/*\n" + gallery + "\n*/", 1),
            source.replace(gallery, "#if false\n" + gallery + "\n#endif", 1),
            source.replace(gallery, "#if DEBUG\n" + gallery + "\n#endif", 1),
            source.replace(gallery, moved, 1),
            source + "\n" + gallery,
        )):
            with self.subTest(context=index):
                self.assertFalse(accepts(value))

    def test_save_settings_list_race_requires_exact_sources_and_closed_regular_diff(self):
        selected = scope.SAVE_SETTINGS_LIST_RACE_SCOPE
        self.assertEqual(len(scope.SAVE_SETTINGS_LIST_RACE_PATHS), 4)
        methods = "\n".join("    func " + test.rsplit("/", 1)[1] + "() {}"
                            for test in scope.SAVE_SETTINGS_LIST_RACE_TESTS)
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + methods + "\n}"
        changes = {path: ("before", tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.SAVE_SETTINGS_LIST_RACE_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, transform=lambda rows: rows, extra_changes=None):
            inputs = changes | (extra_changes or {})
            records = []
            for path in sorted(inputs):
                modes, status = (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'c' * 40} {'d' * 40} {status}\0{path}\0")
            def git(*args):
                if args[0] == "diff": return "".join(transform(records))
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return inputs[path][0 if revision == base else 1]
                return head
            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(inputs), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "SAVE_SETTINGS_LIST_RACE_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra_changes={"handoffs/save-settings.md": ("old", "new")}), selected)
            for transform in (lambda rows: rows[:-1], lambda rows: rows + [rows[0]],
                              lambda rows: rows[:-1] + [rows[0]],
                              lambda rows: rows + [f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0"]):
                self.assertEqual(raw_scope(transform=transform), scope.FULL_SCOPE)
            for path in changes:
                self.assertEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), scope.FULL_SCOPE)
                for index in (0, 1):
                    altered = dict(changes); pair = list(altered[path]); pair[index] += "unreviewed"
                    altered[path] = tuple(pair)
                    self.assertEqual(scope.select_scope(altered), scope.FULL_SCOPE)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 100644", "A"),
                                      (":100644 100644", "R100"), (":100644 100644", "C100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
            for path in ("unknown.swift", "NekoWidget/NekoWidget/Services/ToolPreservation.swift",
                         "NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift",
                         "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift",
                         "NekoWidget/Shared/Storage/AtomicJSON.swift",
                         "NekoWidget/PreservationService/src/storage.ts",
                         "NekoWidget/NekoWidget.xcodeproj/project.pbxproj",
                         ".github/workflows/ios-build.yml", "NekoWidget/ci/ios_ci_scope.py",
                         "NekoWidget/ci/test-ci-lanes.py"):
                mixed = {path: ("old", "new")}
                self.assertEqual(scope.select_scope(changes | mixed), scope.FULL_SCOPE)
                self.assertEqual(raw_scope(extra_changes=mixed), scope.FULL_SCOPE)

    def test_save_settings_list_race_requires_each_owning_ui_method_once(self):
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
            "    func " + name.rsplit("/", 1)[1] + "() {}"
            for name in scope.SAVE_SETTINGS_LIST_RACE_TESTS) + "\n}"
        changes = {path: ("before", tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.SAVE_SETTINGS_LIST_RACE_PATHS}
        for method in scope.SAVE_SETTINGS_LIST_RACE_TESTS:
            declaration = "    func " + method.rsplit("/", 1)[1] + "() {}"
            for replacement in ("", "    //" + declaration, declaration + "\n" + declaration):
                altered = changes | {scope.MEMORY_TEST_PATH: ("before", tests.replace(declaration, replacement))}
                # Even a reviewed digest pair cannot advertise a missing/duplicate case.
                digests = {path: list(map(scope.source_digest, pair)) for path, pair in altered.items()}
                with patch.object(scope, "SAVE_SETTINGS_LIST_RACE_DIGESTS", digests):
                    self.assertEqual(scope.select_scope(altered), scope.FULL_SCOPE)

    def test_save_settings_list_race_keeps_four_release_jobs_and_three_ui_cases(self):
        selected = scope.SAVE_SETTINGS_LIST_RACE_SCOPE
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), tuple(
            "NekoWidgetUITests/SoloMemoriesUITests/" + name for name in (
                "testAutomaticRestoreProtectsUnsavedMemoDraft",
                "testManagedPreservationMembershipLinkConsentAndRetry",
                "testManagedPreservationAccountDeletionRetainsReceiptAndCompletes")))
        self.assertEqual(scope.smoke_tests(selected), (
            "NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
            "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        required = (planner.BUILD, planner.BOOTSTRAP_SMOKE,
                    f"Sharing checks [runtime; scope {selected}]",
                    f"Sharing checks [app-ui; scope {selected}]")
        self.assertEqual(planner.required_jobs_from_scope(selected), required)
        sha = "a" * 40
        jobs = [dict(name=name, status="completed", conclusion="success", head_sha=sha) for name in required]
        self.assertTrue(planner.covers_jobs(jobs, required, sha))
        for index in range(len(jobs)):
            self.assertFalse(planner.covers_jobs(jobs[:index] + jobs[index + 1:], required, sha))
            self.assertFalse(planner.covers_jobs(jobs + [jobs[index]], required, sha))
            for key, value in (("conclusion", "failure"), ("conclusion", "skipped"), ("head_sha", "b" * 40)):
                altered = copy.deepcopy(jobs); altered[index][key] = value
                self.assertFalse(planner.covers_jobs(altered, required, sha))
        paths = sorted(scope.SAVE_SETTINGS_LIST_RACE_PATHS)
        self.assertTrue(scope.accepts_paths(selected, paths + ["handoffs/save-settings.md"]))
        for invalid in ([], paths[:-1], paths + [paths[0]], paths + ["NekoWidget/ci/ios_ci_scope.py"]):
            self.assertFalse(scope.accepts_paths(selected, invalid))
        for gallery in scope.LANES[2:]:
            with self.assertRaises(ValueError): scope.lane_tests(selected, gallery)

    def test_journal_identity_requires_exact_batch_and_preserves_release_checks(self):
        selected = scope.JOURNAL_IDENTITY_SCOPE
        self.assertEqual(len(scope.JOURNAL_IDENTITY_PATHS), 3)
        self.assertEqual(len(set(scope.JOURNAL_IDENTITY_TESTS)), 2)
        methods = "\n".join("    func " + test.rsplit("/", 1)[1] + "() {}"
                            for test in scope.JOURNAL_IDENTITY_TESTS)
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + methods + "\n}"
        changes = {path: ("before", tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.JOURNAL_IDENTITY_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, extra=False):
            records = []
            for path in sorted(changes):
                modes, status = (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'c' * 40} {'d' * 40} {status}\0{path}\0")
            if extra:
                records.append(f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0")
            def git(*args):
                if args[0] == "diff": return "".join(records)
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return changes[path][0 if revision == base else 1]
                return head
            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(changes), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "JOURNAL_IDENTITY_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra=True), scope.FULL_SCOPE)
            for path in changes:
                self.assertNotEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), selected)
                for index in (0, 1):
                    altered = dict(changes); pair = list(altered[path]); pair[index] += "unreviewed"
                    altered[path] = tuple(pair)
                    self.assertNotEqual(scope.select_scope(altered), selected)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 100644", "A"),
                                      (":100644 100644", "R100"), (":100644 100644", "C100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
            for path in ("NekoWidget/NekoWidget/Services/ManagedPreservationClient.swift",
                         "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift",
                         "NekoWidget/Shared/Storage/AtomicJSON.swift",
                         "NekoWidget/NekoWidget.xcodeproj/project.pbxproj",
                         ".github/workflows/ios-build.yml", "NekoWidget/ci/ios_ci_scope.py"):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
            for method in scope.JOURNAL_IDENTITY_TESTS:
                absent = dict(changes)
                absent[scope.MEMORY_TEST_PATH] = ("before", tests.replace(
                    "    func " + method.rsplit("/", 1)[1], "    // func " + method.rsplit("/", 1)[1]))
                with patch.object(scope, "JOURNAL_IDENTITY_DIGESTS", {
                        path: list(map(scope.source_digest, pair)) for path, pair in absent.items()}):
                    self.assertNotEqual(scope.select_scope(absent), selected)
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.JOURNAL_IDENTITY_TESTS)
        self.assertEqual(planner.required_jobs_from_scope(selected),
                         (planner.BUILD, planner.BOOTSTRAP_SMOKE) + scope.sharing_jobs(selected))
        self.assertTrue(scope.accepts_paths(selected, list(changes) + ["handoffs/record.md"]))
        self.assertFalse(scope.accepts_paths(selected, list(changes) + [next(iter(changes))]))
        for gallery in scope.LANES[2:]:
            with self.assertRaises(ValueError): scope.lane_tests(selected, gallery)

    def test_tool_candidate_refresh_is_frozen_to_ten_sources_and_three_owning_cases(self):
        selected = scope.TOOL_CANDIDATE_REFRESH_SCOPE
        self.assertEqual(len(scope.TOOL_CANDIDATE_REFRESH_PATHS), 10)
        self.assertEqual(len(set(scope.TOOL_CANDIDATE_REFRESH_TESTS)), 3)
        methods = "\n".join("    func " + test.rsplit("/", 1)[1] + "() {}"
                            for test in scope.TOOL_CANDIDATE_REFRESH_TESTS)
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + methods + "\n}"
        changes = {path: ("before", tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.TOOL_CANDIDATE_REFRESH_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, extra=False):
            records = []
            for path in sorted(changes):
                modes, status = (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'c' * 40} {'d' * 40} {status}\0{path}\0")
            if extra:
                records.append(f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0")

            def git(*args):
                if args[0] == "diff":
                    return "".join(records)
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return changes[path][0 if revision == base else 1]
                return head

            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(changes), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "TOOL_CANDIDATE_REFRESH_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra=True), scope.FULL_SCOPE)
            for path in changes:
                self.assertNotEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), selected)
                for index in (0, 1):
                    altered = dict(changes); pair = list(altered[path]); pair[index] += "unreviewed"
                    altered[path] = tuple(pair)
                    self.assertNotEqual(scope.select_scope(altered), selected)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 100644", "A"),
                                      (":100644 100644", "R100"), (":100644 100644", "C100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
            for path in ("NekoWidget/Shared/Storage/AtomicJSON.swift",
                         "NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift",
                         "NekoWidget/NekoWidget.xcodeproj/project.pbxproj",
                         ".github/workflows/ios-build.yml", "NekoWidget/ci/ios_ci_scope.py"):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
            for method in scope.TOOL_CANDIDATE_REFRESH_TESTS:
                without_case = dict(changes)
                without_case[scope.MEMORY_TEST_PATH] = ("before", tests.replace(
                    "    func " + method.rsplit("/", 1)[1], "    // func " + method.rsplit("/", 1)[1]))
                with patch.object(scope, "TOOL_CANDIDATE_REFRESH_DIGESTS", {
                        path: list(map(scope.source_digest, pair)) for path, pair in without_case.items()}):
                    self.assertNotEqual(scope.select_scope(without_case), selected)

        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.TOOL_CANDIDATE_REFRESH_TESTS)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        for gallery in scope.LANES[2:]:
            with self.assertRaises(ValueError):
                scope.lane_tests(selected, gallery)
        required = planner.required_jobs_from_scope(selected)
        self.assertEqual(required, (planner.BUILD, planner.BOOTSTRAP_SMOKE) + scope.sharing_jobs(selected))
        self.assertTrue(scope.accepts_paths(selected, list(changes) + ["handoffs/record.md"]))
        self.assertFalse(scope.accepts_paths(selected, list(changes) + ["NekoWidget/Shared/Storage/AtomicJSON.swift"]))
        jobs = [dict(name=name, head_sha=head, status="completed", conclusion="success") for name in required]
        self.assertTrue(planner.covers_jobs(jobs, required, head))
        self.assertFalse(planner.covers_jobs(jobs, planner.FULL, head))
        for index in range(len(jobs)):
            self.assertFalse(planner.covers_jobs(jobs[:index] + jobs[index + 1:], required, head))
            for result in ("failure", "skipped", "cancelled", None):
                incomplete = copy.deepcopy(jobs); incomplete[index]["conclusion"] = result
                self.assertFalse(planner.covers_jobs(incomplete, required, head))

    def test_membership_copy_requires_exact_sources_raw_modes_and_reading_case(self):
        selected = scope.MEMBERSHIP_COPY_SCOPE
        method = scope.MEMBERSHIP_COPY_TESTS[0].rsplit("/", 1)[1]
        tests = f"final class SoloMemoriesUITests: XCTestCase {{\n    func {method}() {{}}\n}}"
        changes = {path: ("before", tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.MEMBERSHIP_COPY_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, extra=False):
            records = []
            for path in sorted(changes):
                modes, status = (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'c' * 40} {'d' * 40} {status}\0{path}\0")
            if extra:
                records.append(f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0")

            def git(*args):
                if args[0] == "diff":
                    return "".join(records)
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return changes[path][0 if revision == base else 1]
                return head

            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(changes), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "MEMBERSHIP_COPY_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra=True), scope.FULL_SCOPE)
            for path in changes:
                self.assertNotEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), selected)
                for index in (0, 1):
                    altered = dict(changes)
                    pair = list(altered[path]); pair[index] += "unreviewed"
                    altered[path] = tuple(pair)
                    self.assertNotEqual(scope.select_scope(altered), selected)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 100644", "A"),
                                      (":100644 100644", "R100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
            for path in ("NekoWidget/Shared/MembershipAccessPolicy.swift",
                         "NekoWidget/NekoWidget/Services/MembershipOfferModel.swift",
                         "NekoWidget/NekoWidget/Info.plist", ".github/workflows/ios-build.yml"):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
            without_case = dict(changes)
            without_case[scope.MEMORY_TEST_PATH] = ("before", tests.replace(method, "testUnrelated"))
            with patch.object(scope, "MEMBERSHIP_COPY_DIGESTS", {
                    path: list(map(scope.source_digest, pair)) for path, pair in without_case.items()}):
                self.assertNotEqual(scope.select_scope(without_case), selected)

        self.assertEqual(len(scope.MEMBERSHIP_COPY_PATHS), 2)
        self.assertEqual(len(scope.MEMBERSHIP_COPY_TESTS), 1)
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.MEMBERSHIP_COPY_TESTS)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        required = planner.required_jobs_from_scope(selected)
        self.assertEqual(required, (planner.BUILD, planner.BOOTSTRAP_SMOKE) + scope.sharing_jobs(selected))
        self.assertTrue(scope.accepts_paths(selected, list(changes) + ["handoffs/record.md"]))
        self.assertFalse(scope.accepts_paths(selected, list(changes) + ["NekoWidget/Shared/MembershipAccessPolicy.swift"]))
        jobs = [dict(name=name, head_sha=head, status="completed", conclusion="success") for name in required]
        self.assertTrue(planner.covers_jobs(jobs, required, head))
        for index in range(len(jobs)):
            missing = jobs[:index] + jobs[index + 1:]
            self.assertFalse(planner.covers_jobs(missing, required, head))
            skipped = copy.deepcopy(jobs); skipped[index]["conclusion"] = "skipped"
            self.assertFalse(planner.covers_jobs(skipped, required, head))

    def test_preservation_usage_requires_exact_sources_and_owning_evidence(self):
        selected = scope.PRESERVATION_USAGE_SCOPE
        method = scope.PRESERVATION_USAGE_TESTS[0].rsplit("/", 1)[1]
        tests = f"final class SoloMemoriesUITests: XCTestCase {{\n    func {method}() {{}}\n}}"
        changes = {path: ("before", tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.PRESERVATION_USAGE_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, extra=False, duplicate=False):
            records = []
            for path in sorted(changes):
                modes, status = (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'c' * 40} {'d' * 40} {status}\0{path}\0")
            if duplicate:
                records.append(records[0])
            if extra:
                records.append(f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0")

            def git(*args):
                if args[0] == "diff":
                    return "".join(records)
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return changes[path][0 if revision == base else 1]
                return head

            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(changes), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "PRESERVATION_USAGE_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra=True), scope.FULL_SCOPE)
            self.assertEqual(raw_scope(duplicate=True), scope.FULL_SCOPE)
            for path in changes:
                self.assertNotEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), selected)
                for index in (0, 1):
                    altered = dict(changes)
                    pair = list(altered[path]); pair[index] += "unreviewed"
                    altered[path] = tuple(pair)
                    self.assertNotEqual(scope.select_scope(altered), selected)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 100644", "A"),
                                      (":100644 100644", "R100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
            for path in ("NekoWidget/Shared/MembershipAccessPolicy.swift",
                         "NekoWidget/PreservationService/src/storage.ts",
                         "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift",
                         "NekoWidget/NekoWidget/Services/ManagedPreservationCoordinator.swift",
                         "NekoWidget/NekoWidget/Info.plist", ".github/workflows/ios-build.yml"):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
            without_case = dict(changes)
            without_case[scope.MEMORY_TEST_PATH] = ("before", tests.replace(method, "testUnrelated"))
            with patch.object(scope, "PRESERVATION_USAGE_DIGESTS", {
                    path: list(map(scope.source_digest, pair)) for path, pair in without_case.items()}):
                self.assertNotEqual(scope.select_scope(without_case), selected)

        self.assertEqual(len(scope.PRESERVATION_USAGE_PATHS), 4)
        self.assertEqual(len(scope.PRESERVATION_USAGE_TESTS), 1)
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.PRESERVATION_USAGE_TESTS)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        required = planner.required_jobs_from_scope(selected)
        self.assertEqual(required, (planner.BUILD, planner.BOOTSTRAP_SMOKE) + scope.sharing_jobs(selected))
        self.assertTrue(scope.accepts_paths(selected, list(changes) + ["handoffs/record.md"]))
        self.assertFalse(scope.accepts_paths(selected, list(changes) + ["NekoWidget/Shared/MembershipAccessPolicy.swift"]))
        jobs = [dict(name=name, head_sha=head, status="completed", conclusion="success") for name in required]
        self.assertTrue(planner.covers_jobs(jobs, required, head))
        for index in range(len(jobs)):
            missing = jobs[:index] + jobs[index + 1:]
            self.assertFalse(planner.covers_jobs(missing, required, head))
            for result in ("failure", "skipped", "cancelled", None):
                incomplete = copy.deepcopy(jobs); incomplete[index]["conclusion"] = result
                self.assertFalse(planner.covers_jobs(incomplete, required, head))
        self.assertFalse(planner.covers_jobs(jobs, required, base))
        self.assertFalse(planner.covers_jobs(jobs, planner.FULL, head))
        diagnostic = [dict(name="Run one app UI diagnostic", head_sha=head,
                           status="completed", conclusion="success")]
        self.assertFalse(planner.covers_jobs(diagnostic, required, head))
        for gallery in scope.LANES[2:]:
            with self.assertRaises(ValueError):
                scope.lane_tests(selected, gallery)

    def test_care_handoff_frozen_sources_modes_and_evidence(self):
        selected = scope.CARE_HANDOFF_SCOPE
        methods = "\n".join("    func " + test.rsplit("/", 1)[1] + "() {}"
                            for test in scope.CARE_HANDOFF_TESTS)
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + methods + "\n}"
        changes = {path: ("" if path in scope.CARE_HANDOFF_NEW_PATHS else "before",
                          tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.CARE_HANDOFF_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, extra=False):
            records = []
            for path in sorted(changes):
                added = path in scope.CARE_HANDOFF_NEW_PATHS
                modes, status = (":000000 100644", "A") if added else (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'0' * 40 if added else 'c' * 40} {'d' * 40} {status}\0{path}\0")
            if extra:
                records.append(f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0")

            def git(*args):
                if args[0] == "diff":
                    return "".join(records)
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return changes[path][0 if revision == base else 1]
                return head

            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(changes), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "CARE_HANDOFF_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra=True), scope.FULL_SCOPE)
            for path in changes:
                self.assertEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), scope.FULL_SCOPE)
                for index in (0, 1):
                    modified = dict(changes)
                    pair = list(modified[path]); pair[index] += "unreviewed"
                    modified[path] = tuple(pair)
                    self.assertEqual(scope.select_scope(modified), scope.FULL_SCOPE)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 120000", "A"),
                                      (":100644 100644", "R100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
                incorrect = (":100644 100644", "M") if path in scope.CARE_HANDOFF_NEW_PATHS else (":000000 100644", "A")
                self.assertEqual(raw_scope((path, *incorrect)), scope.FULL_SCOPE)
            for path in ("NekoWidget/NekoWidgetWidget/NekoWidgetView.swift",
                         "NekoWidget/ci/ios_ci_scope.py", ".github/workflows/ios-build.yml",
                         "NekoWidget/Shared/Models/WidgetManifest.swift"):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
        self.assertEqual(len(scope.CARE_HANDOFF_PATHS), 9)
        self.assertEqual(len(scope.CARE_HANDOFF_NEW_PATHS), 5)
        self.assertEqual(len(set(scope.CARE_HANDOFF_TESTS)), 3)
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.CARE_HANDOFF_TESTS)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        required = planner.required_jobs_from_scope(selected)
        self.assertEqual(required, (planner.BUILD, planner.BOOTSTRAP_SMOKE) + scope.sharing_jobs(selected))
        self.assertTrue(scope.accepts_paths(selected, changes))
        self.assertNotIn(scope.GALLERY_TEST, scope.native_tests(selected))
        jobs = [dict(name=name, head_sha=head, status="completed", conclusion="success") for name in required]
        self.assertTrue(planner.covers_jobs(jobs, required, head))
        for index in range(len(jobs)):
            self.assertFalse(planner.covers_jobs(jobs[:index] + jobs[index + 1:], required, head))
            for outcome in ("skipped", "failure", "cancelled"):
                failed = copy.deepcopy(jobs); failed[index]["conclusion"] = outcome
                self.assertFalse(planner.covers_jobs(failed, required, head))

    def test_evacuation_frozen_sources_modes_and_evidence(self):
        selected = scope.EVACUATION_SCOPE
        methods = "\n".join("    func " + test.rsplit("/", 1)[1] + "() {}"
                            for test in scope.EVACUATION_TESTS)
        tests = "final class SoloMemoriesUITests: XCTestCase {\n" + methods + "\n}"
        changes = {path: ("" if path in scope.EVACUATION_NEW_PATHS else "before",
                          tests if path == scope.MEMORY_TEST_PATH else "after")
                   for path in scope.EVACUATION_PATHS}
        digests = {path: list(map(scope.source_digest, pair)) for path, pair in changes.items()}
        base, head = "a" * 40, "b" * 40

        def raw_scope(override=None, extra=False):
            records = []
            for path in sorted(changes):
                added = path in scope.EVACUATION_NEW_PATHS
                modes, status = (":000000 100644", "A") if added else (":100644 100644", "M")
                if override and override[0] == path:
                    modes, status = override[1:]
                records.append(f"{modes} {'0' * 40 if added else 'c' * 40} {'d' * 40} {status}\0{path}\0")
            if extra:
                records.append(f":100644 100644 {'c' * 40} {'d' * 40} M\0unreported.swift\0")

            def git(*args):
                if args[0] == "diff":
                    return "".join(records)
                if args[0] == "show":
                    revision, path = args[1].split(":", 1)
                    return changes[path][0 if revision == base else 1]
                return head

            with patch.object(planner, "comparison_base", return_value=base), patch.object(planner, "git", side_effect=git):
                return planner.runtime_scope(sorted(changes), {}, {"GITHUB_SHA": head})

        with patch.object(scope, "EVACUATION_DIGESTS", digests):
            self.assertEqual(scope.select_scope(changes), selected)
            self.assertEqual(raw_scope(), selected)
            self.assertEqual(raw_scope(extra=True), scope.FULL_SCOPE)
            for path in changes:
                self.assertEqual(scope.select_scope({p: v for p, v in changes.items() if p != path}), scope.FULL_SCOPE)
                for index in (0, 1):
                    modified = dict(changes)
                    pair = list(modified[path]); pair[index] += "unreviewed"
                    modified[path] = tuple(pair)
                    self.assertEqual(scope.select_scope(modified), scope.FULL_SCOPE)
                for modes, status in ((":100644 000000", "D"), (":100644 100755", "M"),
                                      (":100644 120000", "T"), (":000000 120000", "A"),
                                      (":100644 100644", "R100")):
                    self.assertEqual(raw_scope((path, modes, status)), scope.FULL_SCOPE)
                incorrect = (":100644 100644", "M") if path in scope.EVACUATION_NEW_PATHS else (":000000 100644", "A")
                self.assertEqual(raw_scope((path, *incorrect)), scope.FULL_SCOPE)
            for path in ("NekoWidget/NekoWidgetWidget/NekoWidgetView.swift",
                         "NekoWidget/ci/ios_ci_scope.py", ".github/workflows/ios-build.yml",
                         "NekoWidget/Shared/Models/WidgetManifest.swift"):
                self.assertEqual(scope.select_scope(changes | {path: ("old", "new")}), scope.FULL_SCOPE)
        self.assertEqual(len(scope.EVACUATION_PATHS), 9)
        self.assertEqual(len(scope.EVACUATION_NEW_PATHS), 5)
        self.assertEqual(len(set(scope.EVACUATION_TESTS)), 3)
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.EVACUATION_TESTS)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        required = planner.required_jobs_from_scope(selected)
        self.assertEqual(required, (planner.BUILD, planner.BOOTSTRAP_SMOKE) + scope.sharing_jobs(selected))
        self.assertTrue(scope.accepts_paths(selected, changes))
        self.assertNotIn(scope.GALLERY_TEST, scope.native_tests(selected))
        jobs = [dict(name=name, head_sha=head, status="completed", conclusion="success") for name in required]
        self.assertTrue(planner.covers_jobs(jobs, required, head))
        for index in range(len(jobs)):
            self.assertFalse(planner.covers_jobs(jobs[:index] + jobs[index + 1:], required, head))
            for outcome in ("skipped", "failure", "cancelled"):
                failed = copy.deepcopy(jobs); failed[index]["conclusion"] = outcome
                self.assertFalse(planner.covers_jobs(failed, required, head))

    def test_lost_cat_ux_scope_keeps_store_boundaries_and_three_ui_checks(self):
        store_path = scope.LOST_CAT_STORE_PATH
        view_path = scope.LOST_CAT_PHOTO_PATH
        # Fixed legacy input: newer production conditional declarations must
        # remain outside this narrow scope, rather than breaking its fixture.
        # Source: e2fe4cd432a9027a9955229044b634c29ff96ce5, unchanged store blob.
        before = (CI / "fixtures/lost-cat-ux-legacy-store.swift").read_text(
            encoding="utf-8")
        method = ("    func removePhoto(_ role: CatPreparednessStore.PhotoRole,\n"
                  "                     draft: LostCatDraft, for key: String) throws -> LostCatDraft {\n"
                  "        var updated = draft\n"
                  "        if role == .face { updated.faceFileName = nil }\n"
                  "        else { updated.bodyFileName = nil }\n"
                  "        try save(updated, for: key)\n"
                  "        return updated\n"
                  "    }\n\n")
        after = before.replace("    func image(_ name:", method + "    func image(_ name:", 1)
        after = after.replace("猫を探しています。", "この猫を探しています。", 1)
        self.assertTrue(scope.lost_cat_store_changes(before, after))
        tests = (CI.parents[0] / "NekoWidgetUITests/PhotoPermissionUITests.swift").read_text(
            encoding="utf-8")
        changes = {view_path: ("struct Before {}", "struct After {}"),
                   store_path: (before, after)}
        selected = scope.LOST_CAT_UX_SCOPE
        self.assertEqual(scope.select_scope(changes, memory_test_source=tests), selected)
        self.assertTrue(scope.accepts_paths(selected, changes))
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.LOST_CAT_PHOTO_TESTS)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        self.assertEqual(planner.required_jobs_from_scope(selected),
                         (planner.BUILD, planner.BOOTSTRAP_SMOKE,
                          scope.lane_job(selected, "runtime"),
                          scope.lane_job(selected, "app-ui")))
        for unsafe in (after.replace("safe.name = String(record.name.prefix(60))", "safe.name = record.name"),
                       after.replace("static let schemaVersion = 1", "static let schemaVersion = 2"),
                       after.replace("try save(updated, for: key)", "try delete(for: key)", 1),
                       after + "\nstruct ExtraStore {}\n"):
            self.assertFalse(scope.lost_cat_store_changes(before, unsafe))
            self.assertNotEqual(scope.select_scope({view_path: changes[view_path],
                store_path: (before, unsafe)}, memory_test_source=tests), selected)
        self.assertNotEqual(scope.select_scope({**changes,
            "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift": ("old", "new")},
            memory_test_source=tests), selected)

    def test_reviewed_lost_cat_photo_change_uses_only_owning_ui_checks(self):
        path = scope.LOST_CAT_PHOTO_PATH
        before_tests = """import XCTest
final class SoloMemoriesUITests: XCTestCase {
    @MainActor
    func testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF() {
        XCTAssertTrue(true)
    }
    @MainActor
    func testLostCatDraftOffersThisCatsPhotosBeforeEntireLibrary() {
        XCTAssertTrue(true)
    }
    @MainActor
    func testOtherAlbumRoute() {
        XCTAssertTrue(true)
    }
}
final class UnrelatedUITests: XCTestCase {
    func testOther() {}
}
"""
        after_tests = before_tests.replace(
            "    @MainActor\n    func testOtherAlbumRoute()",
            "    @MainActor\n    func testLostCatPhotoTapSelectsOnlyTheTappedCandidate() {\n"
            "        XCTAssertTrue(true)\n    }\n"
            "    @MainActor\n    func testOtherAlbumRoute()",
        )
        before_view = '#if DEBUG\nlet fixture = 1\n#endif\n'
        after_view = '#if DEBUG\nlet fixture = 2\n#endif\n'
        selected = scope.LOST_CAT_PHOTO_SCOPE
        self.assertEqual(selected, "lost-cat-photo-ui-v2")
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
        self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.LOST_CAT_PHOTO_TESTS)
        self.assertEqual(len(set(scope.LOST_CAT_PHOTO_TESTS)), 3)
        self.assertEqual(scope.smoke_tests(selected),
                         ("NekoWidgetUITests/PhotoPermissionUITests/testGrantFullPhotoLibraryAccess",
                          "NekoWidgetUITests/PhotoPermissionUITests/testMainlineAcceptanceScreensWithAuthorizedLibrary"))
        self.assertEqual(planner.required_jobs_from_scope(selected),
                         (planner.BUILD, planner.BOOTSTRAP_SMOKE,
                          scope.lane_job(selected, "runtime"),
                          scope.lane_job(selected, "app-ui")))
        self.assertTrue(scope.accepts_paths(selected, [path]))
        self.assertTrue(scope.accepts_paths(selected, [path, scope.MEMORY_TEST_PATH]))
        self.assertFalse(scope.accepts_paths(selected, [path,
            "NekoWidget/NekoWidget/Services/CatPreparednessStore.swift"]))
        changes = {path: (before_view, after_view),
                   scope.MEMORY_TEST_PATH: (before_tests, after_tests)}
        self.assertEqual(scope.select_scope(changes), selected)
        edited_owned_test = after_tests.replace(
            "func testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF() {\n"
            "        XCTAssertTrue(true)",
            "func testUnpreparedLostCatDraftPreviewsAndCreatesImageAndPDF() {\n"
            "        XCTAssertTrue(false)")
        self.assertEqual(scope.select_scope({path: (before_view, after_view),
            scope.MEMORY_TEST_PATH: (before_tests, edited_owned_test)}), selected)
        self.assertEqual(scope.select_scope({path: (before_view, after_view)},
                         memory_test_source=after_tests), selected)
        self.assertEqual(scope.select_scope({path: (before_view, after_view)},
                         memory_test_source=before_tests), scope.APP_VIEW_SCOPE)
        for changed_tests in (
            after_tests.replace("func testOtherAlbumRoute() {\n        XCTAssertTrue(true)",
                                "func testOtherAlbumRoute() {\n        XCTAssertTrue(false)"),
            after_tests.replace("import XCTest", "import XCTest\nimport Photos"),
            after_tests.replace("func testOther() {}", "func testOther() { XCTAssertTrue(true) }"),
            after_tests.replace("func testOtherAlbumRoute()", "func newHelper() {}\n"
                                "    @MainActor\n    func testOtherAlbumRoute()"),
        ):
            with self.subTest(changed_tests=changed_tests[-75:]):
                self.assertEqual(scope.select_scope({path: (before_view, after_view),
                    scope.MEMORY_TEST_PATH: (before_tests, changed_tests)}), scope.APP_VIEW_SCOPE)
        self.assertEqual(scope.select_scope({**changes,
            "NekoWidget/NekoWidgetWidget/NekoWidgetView.swift": ("old", "new")}),
            scope.FULL_SCOPE)
        self.assertNotEqual(scope.select_scope({**changes,
            "NekoWidget/NekoWidget/Services/CatPreparednessStore.swift": ("old", "new")}),
            selected)

    def test_app_view_scope_sources_belong_only_to_app_or_ui_test_target(self):
        project = (CI.parents[0] / "NekoWidget.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        phases = dict(re.findall(
            r"([A-F0-9]{24}) /\* Sources \*/ = \{\s*isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);",
            project, re.S,
        ))
        app_sources = phases["A00000000000000000000021"]
        ui_test_sources = phases["A00000000000000000000028"]
        for name in ("MainTabView.swift", "PhotoMemoryNoteLibraryView.swift"):
            marker = f"/* {name} in Sources */"
            self.assertIn(marker, app_sources)
            self.assertEqual(sum(marker in sources for sources in phases.values()), 1)
        marker = "/* PhotoPermissionUITests.swift in Sources */"
        self.assertIn(marker, ui_test_sources)
        self.assertEqual(sum(marker in sources for sources in phases.values()), 1)

    def test_app_view_changes_keep_full_app_checks_without_widget_gallery(self):
        main = "NekoWidget/NekoWidget/Views/MainTabView.swift"
        notes = "NekoWidget/NekoWidget/Views/PhotoMemoryNoteLibraryView.swift"
        ui_test = scope.MEMORY_TEST_PATH
        changed = {path: ("old", "new") for path in (main, notes, ui_test)}
        selected = scope.APP_VIEW_SCOPE
        self.assertEqual(scope.select_scope(changed), selected)
        self.assertEqual(scope.lanes(selected), ("runtime", "app-ui-solo-1", "app-ui-solo-2", "app-ui-other"))
        self.assertEqual(scope.native_tests(selected),
                         tuple(test for test in scope.native_tests(scope.FULL_SCOPE)
                               if test != scope.GALLERY_TEST))
        self.assertEqual(scope.smoke_tests(selected), scope.smoke_tests(scope.FULL_SCOPE))
        self.assertEqual(scope.matrix_lanes(selected), ("runtime",))
        self.assertEqual(planner.required_jobs_from_scope(selected), (
            planner.BUILD, planner.SMOKE,
            scope.lane_job(selected, "runtime"),
            scope.lane_job(selected, "app-ui-solo-1"),
            scope.lane_job(selected, "app-ui-solo-2"),
            scope.lane_job(selected, "app-ui-other"),
        ))
        release_note = "NekoWidget/ci/release-candidates/2026-09-25-showcase-ia.md"
        self.assertEqual(scope.select_scope({ui_test: ("old", "new")}), selected)
        self.assertEqual(scope.select_scope({ui_test: ("old", "new"), release_note: ("", "reviewed")}), selected)
        self.assertEqual(planner.required_jobs([ui_test, release_note], selected),
                         planner.required_jobs_from_scope(selected))
        for unsafe in (
            {ui_test: ("old", "new"), "NekoWidget/ci/release-candidates/selector.py": ("", "code")},
            {ui_test: ("old", "new"), "NekoWidget/ci/release-candidates/nested/review.md": ("", "note")},
            {ui_test: ("old", "new"), "NekoWidget/NekoWidget/Services/PhotoMemoryNoteStore.swift": ("old", "new")},
            dict(changed, **{"NekoWidget/NekoWidgetWidget/NekoWidgetTimelineProvider.swift": ("old", "new")}),
            dict(changed, **{"NekoWidget/Shared/AppGroup/SharedContainer.swift": ("old", "new")}),
        ):
            self.assertEqual(scope.select_scope(unsafe), scope.FULL_SCOPE)
            self.assertEqual(planner.required_jobs(list(unsafe), selected), planner.FULL)

    def test_full_partition_preserves_all_app_suites_and_three_gallery_conditions(self):
        self.assertEqual(scope.lanes(scope.FULL_SCOPE),
                         ("runtime", "app-ui-solo-1", "app-ui-solo-2", "app-ui-other", "gallery-normal", "gallery-variants"))
        self.assertEqual(scope.lane_tests(scope.FULL_SCOPE, "runtime"), ())
        solo1 = scope.lane_tests(scope.FULL_SCOPE, "app-ui-solo-1")
        solo2 = scope.lane_tests(scope.FULL_SCOPE, "app-ui-solo-2")
        source = (CI.parent / "NekoWidgetUITests" / "PhotoPermissionUITests.swift").read_text(encoding="utf-8")
        methods = scope.solo_test_methods(source)
        added = set(methods) & scope.SOLO_ADDITIONAL_TEST_METHODS.keys()
        foreground = "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion"
        if foreground in methods:
            added |= {foreground}
        first_count = (24 + int("testAutomaticRestoreProtectsUnsavedMemoDraft" in methods)
                       + int(scope.SOLO_PARTITIONED_RECORDS_METHOD in methods)
                       + int("testAutomaticSaveEfficiencyAndCleanupPriority" in methods)
                       + int("testFamilyNotebookUnshareRequiresConfirmation" in methods)
                       + int("testMembershipRestoreFailureStaysVisible" in methods))
        self.assertEqual((len(solo1), len(solo2)), (first_count, len(methods) - first_count))
        self.assertFalse(set(solo1) & set(solo2))
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/testFamilyNotebookUnshareRequiresConfirmation", solo1)
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/testMembershipRestoreFailureStaysVisible", solo1)
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/testRestorationDoesNotRequireProductCatalog", solo2)
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/testAutomaticSaveEfficiencyAndCleanupPriority", solo1)
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/testAutomaticSaveSettingsDoNotInvalidateSession", solo2)
        self.assertFalse(any(test.endswith("/" + method) for method in scope.SOLO_RETIRED_METHODS for test in solo1 + solo2))
        solo = solo1 + solo2
        other = scope.lane_tests(scope.FULL_SCOPE, "app-ui-other")
        self.assertTrue(solo and other)
        self.assertFalse(set(solo) & set(other))
        app = solo + other
        self.assertEqual(set(other), set(scope.native_tests(scope.FULL_SCOPE)) -
                         {scope.GALLERY_TEST, "NekoWidgetUITests/SoloMemoriesUITests"})
        self.assertEqual({test.rsplit("/", 1)[1] for test in solo}, set(scope.SOLO_TEST_METHODS) | added)
        self.assertEqual(len(app), len(set(app)))
        self.assertEqual(scope.lane_tests(scope.FULL_SCOPE, "gallery-normal"), (scope.GALLERY_TEST,))
        self.assertEqual(scope.lane_tests(scope.FULL_SCOPE, "gallery-variants")[1:], (scope.GALLERY_TEST,))
        self.assertIn("WhiteBackground", scope.lane_tests(scope.FULL_SCOPE, "gallery-variants")[0])
        self.assertIn("NO_CAPTION", scope.GALLERY_CONDITIONS["no-caption"])
        self.assertIn("LONG_CAPTION", scope.GALLERY_CONDITIONS["long-white-large"])
        self.assertIn("LARGE_TEXT", scope.GALLERY_CONDITIONS["long-white-large"])

    def test_current_solo_slots_keep_every_surviving_test_and_require_all_four_additions(self):
        source = (CI.parent / "NekoWidgetUITests/PhotoPermissionUITests.swift").read_text(encoding="utf-8")
        groups = [{test.rsplit("/", 1)[-1] for test in scope.lane_tests(scope.FULL_SCOPE, lane)}
                  for lane in ("app-ui-solo-1", "app-ui-solo-2")]
        self.assertEqual(tuple(map(len, groups)), (29, 30))
        self.assertIn("testAutomaticPartialSaveAcrossRemoteRevision", groups[1])
        self.assertNotIn("testAutomaticPartialSaveAcrossRemoteRevision", groups[0])
        self.assertEqual(len(scope.SOLO_REMOVED_METHODS), 6)
        self.assertTrue(scope.SOLO_REMOVED_METHODS.issubset(scope.SOLO_ORIGINAL_METHODS))
        for slot, name in enumerate(scope.SOLO_ORIGINAL_METHODS):
            if name in scope.SOLO_REMOVED_METHODS:
                self.assertNotIn(name, groups[0] | groups[1])
            else:
                self.assertIn(name, groups[slot % 2])
        self.assertEqual(len(scope.SOLO_NEW_METHODS), 4)
        for name, shard in scope.SOLO_NEW_METHODS.items():
            self.assertIn(name, groups[shard])
            self.assertEqual(source.count("func " + name + "("), 1)
            with self.assertRaises(ValueError):
                scope.solo_test_methods(source.replace("func " + name + "(", "func helper("))
        for name in scope.SOLO_REMOVED_METHODS:
            with self.assertRaises(ValueError):
                scope.solo_test_methods(source.replace("final class SoloMemoriesUITests: XCTestCase {",
                    "final class SoloMemoriesUITests: XCTestCase {\n    func " + name + "() {}", 1))

    def test_solo_explicit_inventory_rejects_added_removed_or_duplicate_methods(self):
        source = (CI.parent / "NekoWidgetUITests" / "PhotoPermissionUITests.swift").read_text(encoding="utf-8")
        complete = tuple(sorted(scope.SOLO_TEST_METHODS + tuple(scope.SOLO_ADDITIONAL_TEST_METHODS)))
        foreground = "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion"
        if foreground in scope.solo_test_methods(source):
            complete = tuple(sorted(complete + (foreground,)))
        before_partitioned = tuple(name for name in complete if name != scope.SOLO_PARTITIONED_RECORDS_METHOD)
        before_automatic = tuple(name for name in before_partitioned if name not in scope.SOLO_AUTOMATIC_RESTORE_METHODS)
        self.assertIn(scope.solo_test_methods(source), (scope.SOLO_TEST_METHODS, before_automatic, before_partitioned, complete))
        for added_method in scope.SOLO_SAVE_PROBE_METHODS + scope.SOLO_FAMILY_MEMBERSHIP_METHODS:
            with self.assertRaises(ValueError):
                scope.solo_test_methods(source.replace("func " + added_method + "(", "func removedProbe("))
        name = scope.SOLO_TEST_METHODS[0]
        for changed in (source + "\nextension SoloMemoriesUITests { func testExtensionAdded() {} }\n",
                        source.replace("final class SoloMemoriesUITests: XCTestCase {",
                                       "final class SoloMemoriesUITests: XCTestCase {\n        func testIndentedNewMethod() {}"),
                        source.replace("final class SoloMemoriesUITests: XCTestCase {",
                                       "final class SoloMemoriesUITests: XCTestCase {\n\tfunc testTabbedNewMethod() {}"),
                        source.replace("final class SoloMemoriesUITests: XCTestCase {",
                                       "final class SoloMemoriesUITests: XCTestCase {\n    func testUnexpectedNewMethod() {}"),
                        source.replace("func " + name + "(", "public func " + name + "("),
                        source.replace("func " + name + "(", "func testUnexpectedNewMethod("),
                        source.replace("func " + name + "(", "func helperRemovedTest("),
                        source.replace("final class SoloMemoriesUITests: XCTestCase {",
                                       "final class SoloMemoriesUITests: XCTestCase {\n    func " + name + "() {}")):
            with self.assertRaises(ValueError):
                scope.solo_test_methods(changed)

    def test_tool_backup_addition_is_explicit_and_keeps_all_prior_shard_assignments(self):
        source = (CI.parent / "NekoWidgetUITests" / "PhotoPermissionUITests.swift").read_text(encoding="utf-8")
        method = "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity"
        foreground = "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion"
        automatic = set(scope.SOLO_AUTOMATIC_RESTORE_METHODS + scope.SOLO_SAVE_PROBE_METHODS + scope.SOLO_FAMILY_MEMBERSHIP_METHODS) | {scope.SOLO_PARTITIONED_RECORDS_METHOD}
        self.assertEqual({name: shard for name, shard in scope.SOLO_ADDITIONAL_TEST_METHODS.items()
                          if name not in automatic}, {method: 1})
        present_automatic = tuple(name for name in scope.SOLO_ADDITIONAL_TEST_METHODS
                                  if name in automatic and name in scope.solo_test_methods(source))
        original = [tuple(test for test in scope.lane_tests(scope.FULL_SCOPE, lane)
                          if test.rsplit("/", 1)[1] not in (method, foreground) + present_automatic)
                    for lane in ("app-ui-solo-1", "app-ui-solo-2")]
        added = source if method in scope.solo_test_methods(source) else source.replace(
            "final class SoloMemoriesUITests: XCTestCase {",
            "final class SoloMemoriesUITests: XCTestCase {\n    func " + method + "() {}", 1)
        has_foreground = foreground in scope.solo_test_methods(source)
        extra = (foreground,) if has_foreground else ()
        expected = tuple(sorted(scope.SOLO_TEST_METHODS + (method,) + extra + present_automatic))
        self.assertEqual(scope.solo_test_methods(added), expected)
        with patch.object(scope.Path, "read_text", return_value=added):
            shards = [scope.lane_tests(scope.FULL_SCOPE, lane)
                      for lane in ("app-ui-solo-1", "app-ui-solo-2")]
        for shard in (0, 1):
            additions = tuple(name for name, lane in scope.SOLO_ADDITIONAL_TEST_METHODS.items()
                              if lane == shard and name in expected)
            if shard == 1: additions += extra
            self.assertEqual(shards[shard], original[shard] + tuple(
                "NekoWidgetUITests/SoloMemoriesUITests/" + name for name in additions))
        self.assertEqual(len(set(shards[0] + shards[1])), 49 + len(extra) + len(present_automatic))
        self.assertEqual({test.rsplit("/", 1)[1] for test in shards[0] + shards[1]}, set(expected))

    def test_foreground_deletion_addition_is_exhaustive_and_only_appends_solo2(self):
        foreground = "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion"
        historical_additions = {"testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity": 1}
        prior = scope.SOLO_TEST_METHODS + tuple(historical_additions)
        source = "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
            "    func " + name + "() {}" for name in prior) + "\n}\n"
        added = source.replace("final class SoloMemoriesUITests: XCTestCase {",
            "final class SoloMemoriesUITests: XCTestCase {\n    func " + foreground + "() {}", 1)
        with patch.object(scope, "SOLO_ADDITIONAL_TEST_METHODS", historical_additions):
            with patch.object(scope.Path, "read_text", return_value=source):
                before = [scope.lane_tests(scope.FULL_SCOPE, lane) for lane in ("app-ui-solo-1", "app-ui-solo-2")]
            with patch.object(scope.Path, "read_text", return_value=added):
                after = [scope.lane_tests(scope.FULL_SCOPE, lane) for lane in ("app-ui-solo-1", "app-ui-solo-2")]
            self.assertEqual(after[0], before[0])
            self.assertEqual(after[1], before[1] + ("NekoWidgetUITests/SoloMemoriesUITests/" + foreground,))
            self.assertFalse(set(after[0]) & set(after[1]))
            self.assertEqual({test.rsplit("/", 1)[1] for test in after[0] + after[1]}, set(scope.solo_test_methods(added)))
        self.assertEqual(len(scope.lane_tests(scope.TOOL_STORAGE_SCOPE, "app-ui")), 9)
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/" + foreground, scope.native_tests(scope.TOOL_STORAGE_SCOPE))

    def test_tool_backup_transition_only_accepts_frozen_legacy_and_complete_new_inventory(self):
        source = (CI.parent / "NekoWidgetUITests" / "PhotoPermissionUITests.swift").read_text(encoding="utf-8")
        method = "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity"
        legacy = "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
            "    func " + name + "() {}" for name in scope.SOLO_TEST_METHODS) + "\n}\n"
        with patch.object(scope, "SOLO_PRE_TOOL_BACKUP_SOURCE_DIGEST", scope.source_digest(legacy)):
            self.assertEqual(scope.solo_test_methods(legacy), scope.SOLO_TEST_METHODS)
            with self.assertRaises(ValueError): scope.solo_test_methods(legacy + "// changed legacy\n")
        added = source if method in scope.solo_test_methods(source) else source.replace(
            "final class SoloMemoriesUITests: XCTestCase {",
            "final class SoloMemoriesUITests: XCTestCase {\n    func " + method + "() {}", 1)
        for invalid in (added.replace("func " + scope.SOLO_TEST_METHODS[0] + "(", "func removedOldTest("),
                        added.replace("final class SoloMemoriesUITests: XCTestCase {",
                                      "final class SoloMemoriesUITests: XCTestCase {\n    func " + method + "() {}", 1),
                        added.replace("final class SoloMemoriesUITests: XCTestCase {",
                                      "final class SoloMemoriesUITests: XCTestCase {\n    func testUnregisteredAdditionalMethod() {}", 1)):
            with self.assertRaises(ValueError): scope.solo_test_methods(invalid)
        with patch.object(scope, "SOLO_ADDITIONAL_TEST_METHODS", {method: 2}):
            with self.assertRaises(ValueError): scope.solo_test_methods(added)

    def test_automatic_restore_probes_require_both_and_preserve_prior_assignments(self):
        draft = "testAutomaticRestoreProtectsUnsavedMemoDraft"
        showcase = "testAutomaticRestoredShowcaseWithoutPhotoAccess"
        self.assertEqual({name: scope.SOLO_ADDITIONAL_TEST_METHODS[name] for name in (draft, showcase)},
                         {draft: 0, showcase: 1})
        prior = scope.SOLO_TEST_METHODS + (
            "testToolBackupRestoresPrivateCopiesWithoutPhotoLibraryIdentity",
            "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion")
        legacy = "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
            "    func " + name + "() {}" for name in prior) + "\n}\n"
        def adding(*names):
            return legacy.replace("final class SoloMemoriesUITests: XCTestCase {",
                "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
                    "    func " + name + "() {}" for name in names), 1)
        complete = adding(draft, showcase)
        historical_additions = {name: shard for name, shard in scope.SOLO_ADDITIONAL_TEST_METHODS.items()
                                if name != scope.SOLO_PARTITIONED_RECORDS_METHOD and name not in scope.SOLO_SAVE_PROBE_METHODS + scope.SOLO_FAMILY_MEMBERSHIP_METHODS}
        with patch.object(scope, "SOLO_PRE_AUTOMATIC_RESTORE_SOURCE_DIGEST", scope.source_digest(legacy)), \
                patch.object(scope, "SOLO_ADDITIONAL_TEST_METHODS", historical_additions):
            self.assertEqual(scope.solo_test_methods(legacy), tuple(sorted(prior)))
            self.assertEqual(scope.solo_test_methods(complete), tuple(sorted(prior + (draft, showcase))))
            for invalid in (legacy + "// changed\n", adding(draft), adding(showcase), adding(draft, draft, showcase),
                            complete.replace("func testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion(",
                                             "func removedForegroundProbe(")):
                with self.assertRaises(ValueError): scope.solo_test_methods(invalid)
            with patch.object(scope.Path, "read_text", return_value=legacy):
                before = [scope.lane_tests(scope.FULL_SCOPE, lane) for lane in ("app-ui-solo-1", "app-ui-solo-2")]
            with patch.object(scope.Path, "read_text", return_value=complete):
                after = [scope.lane_tests(scope.FULL_SCOPE, lane) for lane in ("app-ui-solo-1", "app-ui-solo-2")]
        self.assertEqual(after[0], before[0] + ("NekoWidgetUITests/SoloMemoriesUITests/" + draft,))
        # The existing foreground probe remains last in solo-2.
        self.assertEqual(tuple(test for test in after[1] if not test.endswith("/" + showcase)), before[1])
        self.assertIn("NekoWidgetUITests/SoloMemoriesUITests/" + showcase, after[1])
        self.assertFalse(set(after[0]) & set(after[1]))
        self.assertEqual(len(set(after[0] + after[1])), len(prior) + 2)

    def test_partitioned_records_probe_requires_explicit_transition_and_only_appends_solo1(self):
        method = scope.SOLO_PARTITIONED_RECORDS_METHOD
        self.assertEqual(scope.SOLO_ADDITIONAL_TEST_METHODS[method], 0)
        historical_additions = {name: shard for name, shard in scope.SOLO_ADDITIONAL_TEST_METHODS.items()
                                if name not in scope.SOLO_SAVE_PROBE_METHODS + scope.SOLO_FAMILY_MEMBERSHIP_METHODS}
        prior = scope.SOLO_TEST_METHODS + tuple(
            name for name in historical_additions if name != method) + (
                "testToolBackupShowsForegroundGuidanceAndResumesInterruptedDeletion",)
        legacy = "final class SoloMemoriesUITests: XCTestCase {\n" + "\n".join(
            "    func " + name + "() {}" for name in prior) + "\n}\n"
        complete = legacy.replace("final class SoloMemoriesUITests: XCTestCase {",
            "final class SoloMemoriesUITests: XCTestCase {\n    func " + method + "() {}", 1)
        with patch.object(scope, "SOLO_PRE_PARTITIONED_RECORDS_SOURCE_DIGEST", scope.source_digest(legacy)), \
                patch.object(scope, "SOLO_ADDITIONAL_TEST_METHODS", historical_additions):
            self.assertEqual(scope.solo_test_methods(legacy), tuple(sorted(prior)))
            self.assertEqual(scope.solo_test_methods(complete), tuple(sorted(prior + (method,))))
            for invalid in (legacy + "// changed\n",
                            complete.replace("func " + method + "(", "func removedPartitionedProbe("),
                            complete.replace("func " + prior[0] + "(", "func removedExistingProbe("),
                            complete.replace("final class SoloMemoriesUITests: XCTestCase {",
                                "final class SoloMemoriesUITests: XCTestCase {\n    func " + method + "() {}", 1),
                            complete.replace("final class SoloMemoriesUITests: XCTestCase {",
                                "final class SoloMemoriesUITests: XCTestCase {\n    func testUnregisteredProbe() {}", 1)):
                with self.assertRaises(ValueError):
                    scope.solo_test_methods(invalid)
            with patch.object(scope.Path, "read_text", return_value=legacy):
                before = [scope.lane_tests(scope.FULL_SCOPE, lane) for lane in ("app-ui-solo-1", "app-ui-solo-2")]
            with patch.object(scope.Path, "read_text", return_value=complete):
                after = [scope.lane_tests(scope.FULL_SCOPE, lane) for lane in ("app-ui-solo-1", "app-ui-solo-2")]
        self.assertEqual(after[0], before[0] + ("NekoWidgetUITests/SoloMemoriesUITests/" + method,))
        self.assertEqual(after[1], before[1])
        self.assertFalse(set(after[0]) & set(after[1]))
        self.assertEqual(len(set(after[0] + after[1])), len(prior) + 1)

    def test_mapped_scope_keeps_runtime_and_its_existing_ui_suites(self):
        for selected in (scope.PHOTO_SCOPE, scope.OFFICIAL_SCOPE, scope.COMBINED_SCOPE,
                         scope.REVIEWED_MANAGED_PRESERVATION_SCOPE):
            self.assertEqual(scope.lanes(selected), ("runtime", "app-ui"))
            self.assertEqual(scope.lane_tests(selected, "app-ui"), scope.native_tests(selected))
            with self.assertRaises(ValueError):
                scope.lane_tests(selected, "gallery-normal")
        for selected, lane in (("unknown", "runtime"), (scope.FULL_SCOPE, "unknown")):
            with self.assertRaises(ValueError):
                scope.lane_tests(selected, lane)
        selected = scope.REVIEWED_MANAGED_PRESERVATION_SCOPE
        self.assertEqual(selected, 'reviewed-managed-preservation-app-v6')
        self.assertEqual(scope.matrix_lanes(selected), ('runtime',))
        self.assertEqual(scope.lane_tests(selected, 'app-ui'), (
            'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationDisabledHidesEntries',
            'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationLostCopyResultShowsConfirmationAndStoredState',
            'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationMembershipLinkConsentAndRetry',
            'NekoWidgetUITests/SoloMemoriesUITests/testManagedPreservationAccountDeletionRetainsReceiptAndCompletes',
            'NekoWidgetUITests/SoloMemoriesUITests/testMembershipOfferExplainsExpiryWithoutChangingThePlan',
        ))
        self.assertEqual(planner.required_jobs_from_scope(selected), (
            planner.BUILD, planner.BOOTSTRAP_SMOKE,
            'Sharing checks [runtime; scope reviewed-managed-preservation-app-v6]',
            'Sharing checks [app-ui; scope reviewed-managed-preservation-app-v6]',
        ))
        with self.assertRaises(ValueError):
            planner.required_jobs_from_scope('reviewed-managed-preservation-app-v1')

    def test_each_missing_failed_skipped_duplicate_or_wrong_sha_lane_prevents_reuse(self):
        sha = "a" * 40
        jobs = [dict(name=name, status="completed", conclusion="success", head_sha=sha)
                for name in planner.FULL]
        self.assertTrue(planner.covers_jobs(jobs, planner.FULL, sha))
        for index in range(len(jobs)):
            self.assertFalse(planner.covers_jobs(jobs[:index] + jobs[index + 1:], planner.FULL, sha))
            self.assertFalse(planner.covers_jobs(jobs + [jobs[index]], planner.FULL, sha))
            for key, value in (("conclusion", "failure"), ("conclusion", "skipped"),
                               ("conclusion", "cancelled"), ("head_sha", "b" * 40)):
                altered = copy.deepcopy(jobs)
                altered[index][key] = value
                self.assertFalse(planner.covers_jobs(altered, planner.FULL, sha))
        legacy = jobs[:2] + [dict(jobs[2], name=scope.sharing_job(scope.FULL_SCOPE))]
        self.assertFalse(planner.covers_jobs(legacy, planner.FULL, sha))

    def test_lane_metadata_reports_only_executed_os_and_exact_test_selection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for lane in scope.lanes(scope.FULL_SCOPE):
                result = subprocess.run([sys.executable, str(CI / "ios_ci_scope.py"),
                    "--scope", scope.FULL_SCOPE, "--lane", lane, "--metadata", str(root / "meta.json"),
                    "--tests", str(root / "tests.txt")], env=dict(os.environ, GITHUB_SHA="a" * 40),
                    capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                meta = json.loads((root / "meta.json").read_text())
                self.assertEqual(meta["lane"], lane)
                self.assertEqual(meta["commit"], "a" * 40)
                self.assertEqual(meta["sharingRuntime"], ["ios-18-5", "ios-26-2"] if lane == "runtime" else ["ios-26-2"])
                self.assertEqual(meta["nativeTests"], list(scope.lane_tests(scope.FULL_SCOPE, lane)))
                self.assertEqual((root / "tests.txt").read_text().splitlines(),
                                 ["-only-testing:" + test for test in meta["nativeTests"]])

    def test_workflow_isolates_products_and_preserves_independent_failures(self):
        jobs = workflow_jobs()
        matrix = jobs["sharing-runtime-matrix"]
        app_ui = jobs["sharing-app-ui"]
        self.assertIn("fail-fast: false", matrix)
        self.assertIn("fail-fast: false", app_ui)
        self.assertIn("max-parallel: 3", app_ui)
        self.assertIn("lane: ${{ fromJSON(needs.plan.outputs.app_ui_lanes) }}", app_ui)
        self.assertIn("lane: ${{ fromJSON(needs.plan.outputs.matrix_lanes) }}", matrix)
        self.assertIn("NEKO_IOS_RUNTIME_LANE: ${{ matrix.lane }}", matrix)
        self.assertIn("${{ matrix.lane }}-${{ needs.plan.outputs.runtime_scope }}-${{ github.sha }}-${{ github.run_id }}-${{ github.run_attempt }}", matrix)
        for identifier in ("sharing-app-ui", "sharing-runtime-matrix", "sharing-runtime-deferred", "sharing-gallery-early"):
            body = jobs[identifier]
            self.assertNotIn("download-artifact", body)
            self.assertNotIn("continue-on-error", body)
            expected_timeout = 90 if identifier == "sharing-app-ui" else 60
            self.assertIn(f"timeout-minutes: {expected_timeout}", body)
            # Scheduling must not change checkout isolation, commands, flags,
            # artifact provenance or whether a failure is propagated.
            steps = body.split("    steps:\n", 1)[1]
            if identifier == "sharing-app-ui":
                self.assertEqual(steps.count("        timeout-minutes: 80\n"), 1)
                steps = steps.replace("        timeout-minutes: 80\n", "")
            self.assertEqual(steps.strip(), matrix.split("    steps:\n", 1)[1].strip())

    def test_actual_workflow_keeps_app_ui_in_first_five_without_losing_evidence(self):
        jobs = workflow_jobs()
        normal_jobs = {
            "quick-check": ("Build and unit tests", "run-quick-ios-checks.sh public-build", 25),
            "owner-products": ("Build and inspect owner-only products", "run-quick-ios-checks.sh owner", 25),
            "safety-check": ("Privacy, saved data, and sharing checks", "run-cheap-safety-checks.sh", 20),
        }
        self.assertEqual(set(jobs), set(normal_jobs) | {
            "ordinary-scope", "quick-launch", "launch-attempt-1", "launch-attempt-2", "launch-attempt-3",
            "plan", "build-without-signing", "simulator-smoke-test", "sharing-app-ui",
            "sharing-runtime-matrix", "sharing-runtime-deferred", "sharing-gallery-early",
        })
        normal_condition = "github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name != github.repository"
        self.assertIn("    if: " + normal_condition + "\n", jobs["ordinary-scope"])
        self.assertIn("    runs-on: ubuntu-24.04\n", jobs["ordinary-scope"])
        for identifier, (name, runner, timeout) in normal_jobs.items():
            body = jobs[identifier]
            self.assertIn("    name: " + name + "\n", body)
            self.assertIn("    if: needs.ordinary-scope.outputs.mac == 'true'\n", body)
            self.assertIn("    needs: ordinary-scope\n", body)
            self.assertIn("    runs-on: macos-15\n", body)
            self.assertIn("      DEVELOPER_DIR: /Applications/Xcode_26.3.app/Contents/Developer\n", body)
            self.assertIn("    timeout-minutes: " + str(timeout) + "\n", body)
            self.assertIn("bash NekoWidget/ci/" + runner + "\n", body)
            self.assertNotIn("continue-on-error", body)
        self.assertIn("    needs: [quick-check, quick-launch, safety-check, owner-products]\n", jobs["plan"])
        self.assertIn("    if: always() && github.event_name == 'workflow_dispatch' && inputs.extended_checks\n", jobs["plan"])
        attempt = (CI.parents[1] / ".github/workflows/quick-launch-attempt.yml").read_text(encoding="utf-8")
        self.assertIn("runs-on: macos-15", attempt)
        self.assertIn("name: quick-launch-app", attempt)
        self.assertIn("bash NekoWidget/ci/run-quick-launch.sh", attempt)
        self.assertNotIn("continue-on-error", attempt)
        self.assertIn("name: Fresh runner launch", jobs["quick-launch"])
        self.assertIn("check-fresh-launch-result.py", jobs["quick-launch"])
        for number in (1, 2, 3):
            body = jobs[f"launch-attempt-{number}"]
            self.assertIn("uses: ./.github/workflows/quick-launch-attempt.yml", body)
            if number > 1:
                previous = f"launch-attempt-{number-1}"
                self.assertIn(f"needs.{previous}.result == 'success'", body)
                self.assertIn(f"contains(fromJSON('[\"install_timeout\",\"launch_timeout\"]'), needs.{previous}.outputs.result)", body)
            if number == 2:
                self.assertIn("needs: launch-attempt-1\n", body)
            if number == 3:
                self.assertIn("needs: [launch-attempt-1, launch-attempt-2]\n", body)
                self.assertIn("needs.launch-attempt-1.outputs.result == 'install_timeout'", body)
        # Normal and extended Mac jobs are separate phases, including failures.
        normal_running = len(normal_jobs) + 1  # At most one sequential launch Mac
        for selected in scope.SCOPES:
            with self.subTest(scope=selected):
                remaining = scope.matrix_lanes(selected)
                ui_lanes = scope.app_ui_lanes(selected)
                has_app_ui = bool(ui_lanes)
                deferred = "app-ui-solo-1" in ui_lanes
                partition = ui_lanes + remaining
                self.assertCountEqual(partition, scope.lanes(selected))
                self.assertEqual(len(partition), len(set(partition)))
                outputs = {"lanes": scope.lanes(selected), "matrix_lanes": remaining,
                           "app_ui_lanes": ui_lanes}
                parallelism = 3 if selected == scope.WIDGET_STYLE_SCOPE else 2
                initial_running = 0
                deferred_running = 0
                early_running = 0
                names = []
                for identifier, body in jobs.items():
                    if identifier in normal_jobs or "    runs-on: macos-15\n" not in body:
                        continue
                    if identifier == "sharing-runtime-matrix":
                        self.assertIn("!contains(needs.plan.outputs.app_ui_lanes, 'app-ui-solo-1')", body)
                        self.assertIn("    needs: plan\n", body)
                        if deferred:
                            continue
                    if identifier == "sharing-runtime-deferred":
                        self.assertIn("&& contains(needs.plan.outputs.app_ui_lanes, 'app-ui-solo-1')", body)
                        if not deferred:
                            continue
                    if identifier == "sharing-gallery-early":
                        self.assertIn("needs.plan.outputs.runtime_scope == 'full-v1'", body)
                        if selected != scope.FULL_SCOPE:
                            continue
                    if selected == scope.ICON_SCOPE and identifier != "build-without-signing":
                        continue
                    if selected == scope.OWNER_CLOUD_SCOPE and identifier == "simulator-smoke-test":
                        self.assertIn("needs.plan.outputs.smoke == 'true'", body)
                        continue
                    if identifier == "sharing-app-ui" and not has_app_ui:
                        self.assertIn("if: always() && needs.plan.result == 'success' && needs.plan.outputs.app_ui == 'true'", body)
                        continue
                    matrix = re.search(r"lane: \$\{\{ fromJSON\(needs.plan.outputs.(\w+)\) \}\}", body)
                    expansion = outputs[matrix[1]] if matrix else (None,)
                    if identifier == "sharing-gallery-early":
                        self.assertIn("lane: [gallery-variants, gallery-normal]", body)
                        self.assertIn("max-parallel: 1", body)
                        expansion = ("gallery-variants", "gallery-normal")
                    if identifier == "sharing-runtime-deferred":
                        self.assertIn("fromJSON(needs.plan.outputs.runtime_scope == 'full-v1' && '[\"runtime\"]' || needs.plan.outputs.matrix_lanes)", body)
                        expansion = ("runtime",) if selected == scope.FULL_SCOPE else remaining
                    limit = 1 if identifier == "sharing-gallery-early" else parallelism if identifier.startswith("sharing-runtime-") else 3 if identifier == "sharing-app-ui" else len(expansion)
                    if matrix:
                        if identifier.startswith("sharing-runtime-"):
                            self.assertIn("max-parallel: ${{ fromJSON(needs.plan.outputs.matrix_parallelism) }}", body)
                    if identifier == "sharing-gallery-early":
                        early_running += min(len(expansion), limit)
                        self.assertIn("    needs: [plan, simulator-smoke-test]\n", body)
                        self.assertNotIn("needs.build-without-signing", body)
                        condition = re.search(r"^    if: (.+)$", body, re.M)[1]
                        self.assertEqual(condition, "always() && needs.plan.result == 'success' && needs.plan.outputs.sharing == 'true' && needs.plan.outputs.runtime_scope == 'full-v1'")
                        self.assertNotIn("needs.simulator-smoke-test.result", body)
                    elif identifier == "sharing-runtime-deferred":
                        deferred_running += min(len(expansion), limit)
                        self.assertIn("    needs: [plan, build-without-signing, simulator-smoke-test]\n", body)
                        self.assertIn("if: always() && needs.plan.result == 'success' && needs.plan.outputs.sharing == 'true'", body)
                        # No success predicate on either sibling: all terminal
                        # outcomes release the slots and still collect evidence.
                        self.assertNotIn("needs.build-without-signing.result", body)
                        self.assertNotIn("needs.simulator-smoke-test.result", body)
                    else:
                        initial_running += min(len(expansion), limit)
                        self.assertIn("    needs: plan\n", body)
                    self.assertNotIn("continue-on-error", body)
                    name = re.search(r"^    name: (.+)$", body, re.M)[1]
                    for lane in expansion:
                        expanded_name = name.replace("${{ needs.plan.outputs.runtime_scope }}", selected)
                        expanded_name = expanded_name.replace("${{ needs.plan.outputs.build_name }}",
                            planner.ICON_BUILD if selected == scope.ICON_SCOPE else planner.BUILD)
                        expanded_name = expanded_name.replace("${{ needs.plan.outputs.smoke_name }}", planner.smoke_job(selected))
                        if lane:
                            expanded_name = expanded_name.replace("${{ matrix.lane }}", lane)
                        names.append(expanded_name)
                self.assertCountEqual(names, planner.required_jobs_from_scope(selected))
                self.assertEqual(len(names), len(set(names)))
                if has_app_ui:
                    self.assertIn("    name: Sharing checks [${{ matrix.lane }}; scope ${{ needs.plan.outputs.runtime_scope }}]", jobs["sharing-app-ui"])
                ui_running = min(3, len(ui_lanes))
                maximum_running = max(initial_running, ui_running + (1 if early_running else 0) + early_running, ui_running + deferred_running + early_running)
                self.assertLessEqual(maximum_running, 5)
                if selected in (scope.FULL_SCOPE, scope.APP_VIEW_SCOPE, scope.APP_DATA_SCOPE):
                    self.assertEqual(initial_running, 5)
                if selected == scope.FULL_SCOPE:
                    self.assertEqual(ui_running + deferred_running + early_running, 5)
                    self.assertEqual(deferred_running, 1)
                    self.assertEqual(early_running, 1)
                if selected == scope.OWNER_CLOUD_SCOPE:
                    self.assertEqual(maximum_running, 2)
                if selected == scope.ICON_SCOPE:
                    self.assertEqual(maximum_running, 1)
                if not deferred and selected != scope.ICON_SCOPE:
                    self.assertEqual(deferred_running, 0,
                                     "Small scopes must not wait for build/smoke before runtime checks")
                if selected in (scope.TOOL_CAT_AUTOFILL_SCOPE, scope.TOOL_CANDIDATE_REFRESH_SCOPE, scope.VET_SAVED_CAT_SCOPE, scope.MEMBERSHIP_COPY_SCOPE, scope.PRESERVATION_USAGE_SCOPE, scope.MEMBERSHIP_TOOLS_SCOPE) or selected in (scope.PHOTO_SCOPE, scope.OFFICIAL_SCOPE, scope.COMBINED_SCOPE, scope.REVIEWED_APP_SCOPE, scope.LOST_CAT_PHOTO_SCOPE, scope.LOST_CAT_UX_SCOPE, scope.EVACUATION_SCOPE, scope.CARE_HANDOFF_SCOPE, scope.TOOLS_HUB_SCOPE, scope.WINDOW_HUB_SCOPE, scope.ARCHIVE_PICKER_SCOPE, scope.REVIEWED_MEMORY_SCOPE, scope.REVIEWED_MEMORY_FAMILY_SCOPE, scope.REVIEWED_CAT_NOTE_SCOPE, scope.REVIEWED_PHOTO_ACTIONS_SCOPE, scope.REVIEWED_FAMILY_EXPORT_SCOPE, scope.FAMILY_WINDOW_UI_SCOPE, scope.REVIEWED_MEMBERSHIP_OFFER_SCOPE, scope.REVIEWED_DELIVERY_MEMBERSHIP_SCOPE, scope.REVIEWED_WINDOW_SUPPORT_SCOPE, scope.REVIEWED_RECORD_PORTABILITY_SCOPE, scope.REVIEWED_MANAGED_PRESERVATION_SCOPE):
                    self.assertEqual(remaining, ("runtime",))
                self.assertLessEqual(max(maximum_running, normal_running), 5,
                                     "normal jobs must finish before the extended phase")
        with self.assertRaises(ValueError):
            scope.matrix_lanes("unknown")

    def test_extended_plan_waits_for_normal_results_without_hiding_evidence(self):
        jobs = workflow_jobs()
        plan = jobs["plan"]
        self.assertIn("    needs: [quick-check, quick-launch, safety-check, owner-products]\n", plan)
        condition = re.search(r"^    if: (.+)$", plan, re.M)[1]
        self.assertEqual(condition, "always() && github.event_name == 'workflow_dispatch' && inputs.extended_checks")
        terminal = ("success", "failure", "cancelled", "skipped")
        states = terminal + ("queued", "in_progress")
        for event, extended in (("push", False), ("pull_request", False),
                                ("workflow_dispatch", False), ("workflow_dispatch", True)):
            expression = condition.replace("always()", "True").replace("&&", "and")
            expression = expression.replace("github.event_name", repr(event)).replace("inputs.extended_checks", repr(extended))
            enabled = 0
            for quick, launch, safety, owner in itertools.product(states, repeat=4):
                ready = quick in terminal and launch in terminal and safety in terminal and owner in terminal
                runs = ready and eval(expression, {"__builtins__": {}}, {})
                self.assertEqual(runs, ready and event == "workflow_dispatch" and extended)
                enabled += runs
            self.assertEqual(enabled, 256 if event == "workflow_dispatch" and extended else 0)
        # Explicit status checks prevent a failed normal ancestor from making
        # independent extended evidence disappear. A failed plan still blocks it.
        for identifier, output in (("build-without-signing", "build"),
                                   ("simulator-smoke-test", "smoke"),
                                   ("sharing-app-ui", "app_ui"),
                                   ("sharing-runtime-matrix", "sharing")):
            body = jobs[identifier]
            condition = re.search(r"^    if: (.+)$", body, re.M)[1]
            expected = "always() && needs.plan.result == 'success' && needs.plan.outputs." + output + " == 'true'"
            if identifier == "sharing-runtime-matrix":
                expected += " && !contains(needs.plan.outputs.app_ui_lanes, 'app-ui-solo-1')"
            self.assertEqual(condition, expected)
            self.assertIn("    needs: plan\n", body)
            for result, flag, deferred in itertools.product(terminal, ("true", "false"), (False, True)):
                expression = condition.replace("always()", "True").replace("&&", "and").replace("!contains", "not contains")
                expression = expression.replace("needs.plan.result", repr(result)).replace("needs.plan.outputs." + output, repr(flag))
                expression = expression.replace("needs.plan.outputs.app_ui_lanes", repr(["app-ui-solo-1"] if deferred else []))
                runs = eval(expression, {"__builtins__": {}}, {"contains": lambda values, value: value in values})
                self.assertEqual(runs, result == "success" and flag == "true" and
                                 (identifier != "sharing-runtime-matrix" or not deferred))

    def test_full_gallery_released_smoke_slot_never_overbooks(self):
        # Exhaust all reachable terminal subsets, including the normal phase.
        # Each terminal result releases capacity; failure never becomes success.
        normal = {"quick-check", "safety-check", "owner-products"}
        initial = {"build", "smoke", "solo1", "solo2", "other"}
        dependencies = {name: set() for name in normal}
        dependencies["plan"] = normal
        dependencies.update({name: {"plan"} for name in initial})
        dependencies.update(runtime={"plan", "build", "smoke"},
                            gallery1={"plan", "smoke"}, gallery2={"plan", "smoke"})

        def reachable_running(dependencies):
            jobs = tuple(dependencies)
            observed = set()
            for bits in range(1 << len(jobs)):
                completed = {name for index, name in enumerate(jobs) if bits & (1 << index)}
                if any(not dependencies[name] <= completed for name in completed):
                    continue
                ready = {name for name in jobs if name not in completed
                         and dependencies[name] <= completed}
                galleries = ready & {"gallery1", "gallery2"}
                observed.add(len(ready - galleries - {"plan"}) + min(1, len(galleries)))
            return observed

        observed = reachable_running(dependencies)
        self.assertEqual(max(observed), 5)
        self.assertIn(3, observed)
        for missing in ({"quick-check"}, {"safety-check"}, {"owner-products"}, normal):
            with self.subTest(missing=missing):
                changed = dependencies | {"plan": normal - missing}
                self.assertGreater(max(reachable_running(changed)), 5)
        self.assertNotIn("build", dependencies["gallery1"])
        self.assertEqual(dependencies["runtime"], {"plan", "build", "smoke"})

    def test_partial_rerun_keeps_passed_siblings_and_uses_only_latest_result(self):
        run = dict(id=42, head_sha="a" * 40, run_attempt=2)
        first = [dict(id=index + 1, run_id=42, run_attempt=1, name=name,
                      status="completed", conclusion="success", head_sha=run["head_sha"])
                 for index, name in enumerate(planner.FULL)]
        first[-1]["conclusion"] = "failure"
        retry = dict(first[-1], id=20, run_attempt=2, conclusion="success")
        def select(records):
            return planner.executed_jobs(run, "owner/repo", lambda path: {
                "jobs": records, "total_count": len(records)})
        self.assertTrue(planner.covers_jobs(select(first + [retry]), planner.FULL, run["head_sha"]))
        for value in ("failure", "skipped", "cancelled"):
            self.assertFalse(planner.covers_jobs(select(first + [dict(retry, conclusion=value)]),
                                                planner.FULL, run["head_sha"]))
        for records in (first + [retry, dict(retry, id=21)], first + [dict(retry, head_sha="b" * 40)],
                        first + [dict(retry, run_id=43)], first + [dict(retry, run_attempt=3)]):
            with self.assertRaises(ValueError):
                select(records)
        with self.assertRaises(ValueError):
            planner.executed_jobs(run, "owner/repo", lambda path: {"jobs": first, "total_count": 101})

    def test_rerun_cannot_refresh_stale_sibling_evidence(self):
        now = dt.datetime(2026, 9, 13, 6, tzinfo=dt.timezone.utc)
        jobs = [dict(name=name, head_sha="a" * 40, status="completed", conclusion="success",
                     completed_at="2026-09-13T05:00:00Z") for name in planner.FULL]
        self.assertTrue(planner.covers_jobs(jobs, planner.FULL, "a" * 40, now))
        for stale in ("2026-09-11T05:00:00Z", "2026-09-14T05:00:00Z", "invalid", None):
            changed = copy.deepcopy(jobs)
            changed[0]["completed_at"] = stale
            self.assertFalse(planner.covers_jobs(changed, planner.FULL, "a" * 40, now))


if __name__ == "__main__":
    unittest.main()
