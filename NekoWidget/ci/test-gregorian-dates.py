#!/usr/bin/env python3
"""西暦 dates (11/10): an iPhone set to 和暦 or 仏暦 still saves and counts 2026.

Stored days, ages and year works use Calendar.nekoGregorian
(Shared/Models/NekoCalendar.swift). Calendar.current is only for relative
checks (today, same day).
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


def source(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def lines_with(text: str, needle: str) -> list[str]:
    return [line.strip() for line in text.splitlines() if needle in line]


class GregorianDatesTests(unittest.TestCase):
    def test_one_shared_calendar(self) -> None:
        helper = source("Shared/Models/NekoCalendar.swift")
        self.assertIn("static var nekoGregorian: Calendar", helper)
        self.assertIn("Calendar(identifier: .gregorian)", helper)
        self.assertIn('Locale(identifier: "ja_JP")', helper)
        self.assertIn("calendar: .nekoGregorian", helper)
        project = source("NekoWidget.xcodeproj/project.pbxproj")
        self.assertIn("A26111100000000000000002 /* NekoCalendar.swift in Sources */,", project)
        self.assertIn("A26111100000000000000004 /* ReviewPromptPolicy.swift in Sources */,", project)

    def test_stored_days_never_follow_the_device_calendar(self) -> None:
        core = source("NekoWidget/Services/CatCareCore.swift")
        self.assertNotIn("Calendar.current", core)
        self.assertNotRegex(core, r"Calendar\s*=\s*\.current")
        self.assertNotIn(".autoupdatingCurrent", core)
        self.assertIn("init?(date: Date, calendar: Calendar = .nekoGregorian)", core)
        self.assertIn("Calendar.nekoGregorian(in: calendar).dateComponents", core)
        settings = source("Shared/Models/AppSettings.swift")
        life = settings[settings.index("struct CatLifeDate"):settings.index("struct CatLifeReference")]
        # The iPhone's calendar only reads a year saved in it before 11/10,
        # and (11/20) turns such a year into 西暦 while it can tell the day.
        self.assertEqual(re.findall(r"Calendar\s*=\s*\.current\b.*", life), [
            "Calendar = .current) -> Date? {", "Calendar = .current) -> CatLifeDate? {"])
        self.assertIn("isDeviceCalendarYear(year", life)
        self.assertIn("init?(date: Date, calendar: Calendar = .nekoGregorian)", life)
        self.assertIn("func date(in inputCalendar: Calendar = .nekoGregorian", life)

    def test_fixed_places_use_the_shared_calendar(self) -> None:
        care = source("NekoWidget/Views/CatCareView.swift")
        self.assertNotIn("Calendar.current", care)
        self.assertIn("recorded.date()", care)
        self.assertIn("day.date() ?? Date()", care)
        album = source("NekoWidget/Views/AlbumPrototypeView.swift")
        # 11/21: the notification trigger is 西暦 too, with its calendar set.
        self.assertEqual(lines_with(album, "Calendar.current"), [])
        self.assertIn("parts.calendar = calendar", album)
        for needle in ("static func yearArrivalDate", "static func arrivedYears", "static func photos(inYear",
                       "private var arrivalDay: String"):
            body = album[album.index(needle):]
            body = body[:body.index("\n    }\n")]
            self.assertIn("Calendar.nekoGregorian", body, needle)
        home = source("NekoWidget/Views/HomeView.swift")
        self.assertIn("Calendar.nekoGregorian.dateComponents([.year, .month], from: date)", home)
        notes = source("NekoWidget/Views/PhotoMemoryNoteLibraryView.swift")
        self.assertNotIn("Calendar.current.component(.year", notes)
        liked = source("NekoWidget/Views/LikedPhotosView.swift")
        self.assertNotIn("Calendar.current.dateComponents([.year", liked)
        offer = source("NekoWidget/Services/MembershipOfferModel.swift")
        self.assertNotIn("now: .now, calendar: .current", offer)

    def test_exports_print_gregorian_days(self) -> None:
        for path in ("NekoWidget/Services/CareHandoffExporter.swift", "NekoWidget/Services/EvacuationExporter.swift",
                     "NekoWidget/Services/EvacuationStore.swift", "NekoWidget/Views/VeterinaryVisitView.swift"):
            text = source(path)
            self.assertNotRegex(text, r"\.formatted\(date: \.numeric", path)
            self.assertIn(".nekoExportText(", text, path)

    def test_review_prompt_reaches_free_users_conservatively(self) -> None:
        policy = source("NekoWidget/Services/ReviewPromptPolicy.swift")
        self.assertIn("static let requiredDays = 3", policy)
        self.assertIn('"review.requestedAfterMonthlyBook.v1"', policy)
        self.assertIn('"review.requestedAfterMonthlyBook.v1"', source("NekoWidget/Views/AlbumPrototypeView.swift"))
        tab = source("NekoWidget/Views/MainTabView.swift")
        ask = tab[tab.index("private func askForReviewAfterPhotoIfDue"):]
        ask = ask[:ask.index("\n    }\n")]
        self.assertIn("ReviewPromptPolicy.mayAskAfterPhoto(", ask)
        self.assertNotIn("anyWidgetPlaced", ask)  # 12/29: with or without a Widget
        # 12/29: the first photo of each day has the chance, not of each launch.
        self.assertIn("let firstToday = Self.reviewPhotoCheckedDay != today", ask)
        self.assertNotIn("reviewPhotoOpenedThisSession", tab)
        self.assertIn("requestReview()", ask)
        self.assertEqual(len(re.findall(r"requestReview\(\)", tab)), 1)
        self.assertIn("mayAskForReview: false", tab)  # never from the first-run photo
        app = source("NekoWidget/App/NekoWidgetApp.swift")
        self.assertIn("ReviewPromptPolicy.noteActive()", app)
        self.assertIn("ci/verify-usage-report.swift", source("ci/run-cheap-safety-checks.sh"))
        self.assertIn("NekoWidget/Services/ReviewPromptPolicy.swift", source("ci/run-cheap-safety-checks.sh"))

    def test_a_day_the_cloudy_window_was_cleared_counts_and_settings_has_a_rating_row(self) -> None:
        # 12/25: the tag is tapped in the Widget, which does not open the app,
        # so those days never reached the 3 the review prompt waits for.
        policy = source("NekoWidget/Services/ReviewPromptPolicy.swift")
        self.assertIn("static func usedDays(_ days: [String], clearedAt times: [Date],", policy)
        self.assertIn("days + times.map { dayKey($0, calendar: calendar) }", policy)
        tab = source("NekoWidget/Views/MainTabView.swift")
        ask = tab[tab.index("private func askForReviewAfterPhotoIfDue"):]
        ask = ask[:ask.index("\n    }\n")]
        read = ask[ask.index("if Version1.isOn, firstToday,"):ask.index("guard Version1.isOn,")]
        # Read off the main thread, once a day, and only while it can matter.
        self.assertIn("Set(usedDays).count < ReviewPromptPolicy.requiredDays", read)
        self.assertIn("!defaults.bool(forKey: ReviewPromptPolicy.askedAfterPhotoKey)", read)
        self.assertIn("!defaults.bool(forKey: ReviewPromptPolicy.askedAfterMonthlyBookKey)", read)
        self.assertIn("await Task.detached(priority: .utility) {\n"
                      "                CloudyWindowStore.shared.clearedTimes()\n"
                      "            }.value", read)
        self.assertIn("usedDays = ReviewPromptPolicy.usedDays(usedDays, clearedAt: cleared)", read)
        self.assertNotIn("defaults.set(", read)  # nothing is written for it
        self.assertIn("usedDays: usedDays,", ask)
        # 設定: Apple's own review form, only where the store page is offered.
        listing = source("Shared/Sharing/ClientUpgradeRequirement.swift")
        self.assertIn('return URL(string: page.absoluteString + "?action=write-review")', listing)
        settings = source("NekoWidget/Views/SettingsView.swift")
        row = settings[settings.index("if let url = AppStoreListing.reviewURL {"):]
        row = row[:row.index("} header: {")]
        self.assertIn('ExternalLinkRow("App Storeで評価する", systemImage: "star")', row)
        self.assertIn('.accessibilityIdentifier("settings-rate-app")', row)
        self.assertLess(settings.index('"settings-recommend-app"'), settings.index('"settings-rate-app"'))
        self.assertEqual(len(re.findall(r"requestReview\(\)", tab)), 1)
        catalog = source("Shared/Localization/Localizable.xcstrings")
        self.assertIn('"value": "Rate on the App Store"', catalog)


if __name__ == "__main__":
    unittest.main()
