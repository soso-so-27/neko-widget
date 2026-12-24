"""12/25: the age range Apple shares where a law has an app check it.

Source-level guards only. Which ranges cover the app is run in
ci/verify-age-assurance.swift; the real answers need a signed build on an
iPhone (Apple's sandbox), which no check here stands in for.
"""
from pathlib import Path
import json
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
KEY = "com.apple.developer.declared-age-range"


def source(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


class AgeAssuranceTests(unittest.TestCase):
    def setUp(self) -> None:
        self.service = source("NekoWidget/Services/AgeAssurance.swift")

    def test_only_the_app_may_ask(self) -> None:
        def read(path: str) -> dict:
            return plistlib.loads((ROOT / path).read_bytes())
        self.assertIs(read("NekoWidget/NekoWidget.entitlements")[KEY], True)
        for extension in ("NekoWidgetWidget/NekoWidgetWidget.entitlements",
                          "NekoWidgetShareExtension/NekoWidgetShareExtension.entitlements"):
            self.assertNotIn(KEY, read(extension))
        self.assertIn(f'entitlements.get("{KEY}") is True', source("ci/production_candidate.py"))
        workflow = (ROOT.parent / ".github/workflows/testflight.yml").read_text(encoding="utf-8")
        self.assertIn("requires_age_range=True", workflow)

    def test_nothing_is_asked_where_no_law_requires_it(self) -> None:
        request = self.service[self.service.index("private func request() async -> Outcome"):
                               self.service.index("/// The screen in front")]
        self.assertIn("guard #available(iOS 26.2, *) else { return .notRequired }", request)
        eligible = "guard try await AgeRangeService.shared.isEligibleForAgeFeatures else { return .notRequired }"
        self.assertLess(request.index(eligible), request.index("requestAgeRange("))
        self.assertEqual(self.service.count("requestAgeRange("), 1)
        # A failure (no Apple Account, no network) never covers the app.
        self.assertIn("} catch {\n            return .failed\n        }", request)

    def test_the_range_stays_in_memory(self) -> None:
        # The one stored value is the date of an answer that left the app open.
        writes = re.findall(r"defaults\.set\(([^,]+),", self.service)
        self.assertEqual(writes, ["Date()"])
        self.assertEqual(self.service.count("defaults.removeObject(forKey: AgeAssurancePolicy.clearedAtKey)"), 1)
        for word in ("URLSession", "URLRequest", "http", "Keychain", "FileManager", "NSUbiquitous", "UsageReport"):
            self.assertNotIn(word, self.service)
        # Declining, or any range that reaches 13, leaves the app open.
        self.assertIn("guard case let .range(lowerBound, upperBound) = answer, let upperBound else { return .open }",
                      self.service)

    def test_the_cover_deletes_nothing_and_can_be_checked_again(self) -> None:
        for word in ("removeItem", "delete(", "reset", "signOut"):
            self.assertNotIn(word, self.service)
        self.assertIn('.accessibilityIdentifier("age-notice-check-again")', self.service)
        self.assertIn("await AgeAssurancePresenter.shared.ask()", self.service)
        self.assertIn("window.windowLevel = .alert + 2", self.service)

    def test_real_launches_start_it_and_test_launches_do_not(self) -> None:
        app = source("NekoWidget/App/NekoWidgetApp.swift")
        self.assertIn("if repairsRecords { AgeAssurancePresenter.shared.start() }", app)
        self.assertEqual(app.count("AgeAssurancePresenter.shared.start()"), 1)
        self.assertIn('CommandLine.arguments.contains("--age-notice-ui-fixture")', app)

    def test_both_languages_and_the_policy_check_are_wired(self) -> None:
        catalog = json.loads(source("Shared/Localization/Localizable.xcstrings"))["strings"]
        for key in ("ねこのまどは13歳以上の方向けです",
                    "このiPhoneのApple Accountの年齢の区分が13歳未満のため、お使いいただけません。",
                    "年齢の区分が変わったときは、下のボタンでもう一度確認できます。",
                    "もう一度確認する"):
            self.assertIn(f'"{key}"', self.service)
            english = catalog[key]["localizations"]["en"]["stringUnit"]["value"]
            self.assertTrue(english and not re.search(r"[ぁ-ヿ㐀-鿿]", english))
        self.assertIn("13", catalog["ねこのまどは13歳以上の方向けです"]["localizations"]["en"]["stringUnit"]["value"])
        checks = source("ci/run-cheap-safety-checks.sh")
        self.assertIn("ci/verify-age-assurance.swift", checks)
        self.assertIn("python3 ci/test-age-assurance.py", checks)
        self.assertIn('"age_notice"', source("ci/collect-review-screenshots.py"))


if __name__ == "__main__":
    unittest.main()
