import Photos
import XCTest
@testable import NekoWidget

final class LocalizationFoundationTests: XCTestCase {
    func testJapaneseTrialAndStorefrontPriceRetainTheirOriginalText() {
        XCTAssertEqual(Bundle.main.preferredLocalizations.first, "ja")
        let day = Calendar.nekoGregorian.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let offer = MembershipOfferPresentation.monthly(displayPrice: "¥980", trialPeriod: "14日間",
                                                        isPreview: true, trialEnd: day)
        XCTAssertEqual(offer.priceText, "月額¥980")
        XCTAssertEqual(offer.billingLine, "その後 月額¥980（自動更新）")
        XCTAssertEqual(offer.purchaseTitle, "14日間無料で試す")
        XCTAssertEqual(offer.renewalText, "12月15日まで無料。以降は1か月ごとに自動更新されます。無料期間が終わる24時間前までに解約すれば、料金はかかりません。")
        XCTAssertEqual(day.nekoExportText(), "2026年12月15日")
    }

    func testWeightEntryAndRoundTrip() {
        XCTAssertEqual(ReportUnits.inputGrams("10", unit: "lb"), 4536)
        XCTAssertEqual(ReportUnits.inputGrams("４,２", unit: "kg"), 4200)
        XCTAssertNil(ReportUnits.inputGrams("-4", unit: "kg"))
        XCTAssertNil(ReportUnits.inputGrams("2kg", unit: "lb"))
        for grams in [1, 20, 4200, 4235, 4536, 30000, 100000] {
            for unit in ["kg", "lb"] {
                XCTAssertEqual(ReportUnits.inputGrams(ReportUnits.inputText(grams, unit: unit), unit: unit), grams)
            }
        }
    }

    func testWrittenNotesAreNotDroppedByPrefix() {
        for key in ["未確認", "未記入"] {
            let field = NSLocalizedString(key, comment: "")
            XCTAssertEqual(CatCareSummary.shown([("test", field)]).first?.1, field)
            XCTAssertEqual(CatCareSummary.shown([("test", field + " trigger")]).first?.1, field + " trigger")
        }
    }

    func testReportMeasurementsPreserveMetricValuesWhenSwitchingUnits() {
        XCTAssertEqual(ReportUnits.weightValue(grams: 4536, unit: "lb"), 10, accuracy: 0.001)
        XCTAssertEqual(ReportUnits.weightValue(grams: 4536, unit: "kg"), 4.536)
        XCTAssertEqual(ReportUnits.displayTemperature(38.5, unit: "°F"), 101.3, accuracy: 0.0001)
        XCTAssertEqual(ReportUnits.celsius(101.3, unit: "°F"), 38.5, accuracy: 0.0001)
        XCTAssertEqual(ReportUnits.displayTemperature(38.5, unit: "°C"), 38.5)
    }

    func testCatDaysFollowRegionOnly() {
        let regions: [Locale.Region?] = [Locale.Region("JP"), Locale.Region("US"), Locale.Region("GB"), nil]
        for region in regions {
            XCTAssertEqual(NekoDisplayLocale.includesJapaneseCatDay(region: region), region?.identifier == "JP")
            XCTAssertEqual(NekoDisplayLocale.includesUSCatDay(region: region), region?.identifier == "US")
        }
    }

    func testUSExportUsesTheDeviceDayAndNamesTheMonth() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-09T06:30:00Z"))
        let california = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let japan = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertEqual(instant.nekoExportText(english: true, timeZone: california, usFormat: true), "Mar 8, 2026")
        XCTAssertEqual(instant.nekoExportText(english: true, timeZone: japan, usFormat: true), "Mar 9, 2026")
        XCTAssertEqual(instant.nekoExportText(english: true, timeZone: california, usFormat: false), "08 Mar 2026")
        XCTAssertEqual(instant.nekoExportText(english: true, timeZone: japan, usFormat: false), "09 Mar 2026")
        XCTAssertEqual(instant.nekoExportText(english: false, timeZone: california, usFormat: false), "2026年3月8日")
    }

    func testMemoCreationDateAndRecordedDaysUseTheSameOrder() throws {
        let day = try XCTUnwrap(CatCareDay(year: 2026, month: 3, day: 8))
        let created = try XCTUnwrap(day.date())
        for language in ["en", "ja"] {
            NekoOutput.$language.withValue(language) {
                let english = NekoDisplayLocale.inUS ? "Mar 8, 2026" : "08 Mar 2026"
                let expected = language == "en" ? english : "2026年3月8日"
                XCTAssertEqual(ToolMemoDate.text(created), expected)
                XCTAssertEqual(DayText.japanese("2026-03-08"), expected)
                XCTAssertEqual(CatCareFormat.day(day), expected)
            }
        }
    }

    func testOutputScopeRestoresUnitsAndPreservesFreeText() {
        let original = ReportUnits.weight
        NekoOutput.$language.withValue("en") {
            NekoOutput.$weight.withValue("lb") {
                XCTAssertEqual(ReportUnits.weight, "lb")
                XCTAssertEqual(NekoOutput.label("体重", comment: ""), "Weight")
                XCTAssertEqual(CatCareSummary.shown([("Note", "未記入")]).first?.1, "未記入")
                XCTAssertEqual(ReportUnits.inputGrams(ReportUnits.inputText(4200, unit: "lb"), unit: "lb"), 4200)
            }
        }
        XCTAssertEqual(ReportUnits.weight, original)
    }

    func testKnownCaptureZoneWinsOverTravel() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-02-21T16:00:00Z"))
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let photo = PhotoPresentation(localIdentifier: "known-zone", creationDate: instant, captureTimeZone: tokyo)
        let builder = CuratedAlbumBuilder(timeZone: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")),
                                          includesJapaneseCatDay: true, includesUSCatDays: false)
        XCTAssertTrue(builder.sections(from: [photo], lifeReference: nil).flatMap(\.albums).contains { $0.id == .catDay })
    }

    func testRegionalCatDayAlbumsUseThePhotoDayInTheDeviceZone() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let days = ["2026-02-22T18:00:00Z", "2026-08-09T06:30:00Z", "2026-10-30T06:30:00Z"]
        let photos = try days.map { stamp in
            PhotoPresentation(localIdentifier: stamp, creationDate: try XCTUnwrap(ISO8601DateFormatter().date(from: stamp)))
        }
        func albums(japanese: Bool) -> [CuratedAlbumPresentation] {
            let builder = CuratedAlbumBuilder(timeZone: zone, includesJapaneseCatDay: japanese, includesUSCatDays: !japanese)
            return AlbumShelfLayoutPolicy.dateAlbums(in: builder.sections(from: photos, lifeReference: nil))
        }
        XCTAssertEqual(albums(japanese: true).map(\.id), [.catDay, .internationalCatDay])
        XCTAssertEqual(albums(japanese: true).first?.photos.map(\.id), [days[0]])
        let us = albums(japanese: false)
        XCTAssertEqual(us.count, 2)
        XCTAssertEqual(us.first { $0.id == .internationalCatDay }?.photos.map(\.id), [days[1]])
        XCTAssertEqual(us.first { $0.id == .nationalCatDay }?.photos.map(\.id), [days[2]])
    }

    func testBothLocalizationsShipInAppAndExtensions() throws {
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let extensions = try FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "appex" }
        XCTAssertGreaterThanOrEqual(extensions.count, 2)
        for bundle in [Bundle.main] + (try extensions.map { try XCTUnwrap(Bundle(url: $0)) }) {
            for (lang, expected) in [("ja", "猫を探す"), ("en", "Find cat photos")] {
                let url = try XCTUnwrap(bundle.url(forResource: lang, withExtension: "lproj"))
                let table = try XCTUnwrap(Bundle(url: url))
                XCTAssertEqual(table.localizedString(forKey: "猫を探す", value: "missing", table: nil), expected)
            }
        }
    }
}

/// 11/24: when 設定 and 自動保存 show a row, apart from the views.
/// Synthetic values only: no network, no purchase, no photos.
@MainActor
final class SettingsRulesTests: XCTestCase {
    func testUsageOptInMigrationWithdrawalAndLocalIsolation() throws {
        let suite = "test.usage." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let url = folder.appendingPathComponent("days.json")
        let unrelated = folder.appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: unrelated)
        defaults.set("keep", forKey: "unrelated")
        let pending = "usageReporting.pendingWindowPhotoSources"
        let operation = UUID()

        for old in [nil, true, false] as [Bool?] {
            defaults.set(old, forKey: "usageReporting.enabled")
            defaults.set(["old": ["camera"]], forKey: pending)
            var legacy = UsageLedger()
            legacy.record(.appOpened, day: "2026-12-01")
            try JSONEncoder().encode(legacy).write(to: url)
            let counter = UsageCounter(defaults: defaults, storageURL: url)
            XCTAssertFalse(counter.isEnabled)
            counter.countFirstTime(.catsFound)
            counter.rememberWindowPhoto(.camera, operation: operation)
            XCTAssertNil(defaults.object(forKey: "usageReporting.first.cats_found"))
            XCTAssertNil(defaults.object(forKey: pending))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }

        let first = UsageCounter(defaults: defaults, storageURL: url)
        first.setEnabled(true)
        XCTAssertTrue(first.isEnabled)
        let saved = try Data(contentsOf: url)
        XCTAssertTrue(try JSONDecoder().decode(UsageConsentRecord.self, from: saved).ledger.isEmpty)
        first.countFirstTime(.catsFound)
        first.rememberWindowPhoto(.camera, operation: operation)
        let nextLaunch = UsageCounter(defaults: defaults, storageURL: url)
        XCTAssertTrue(nextLaunch.isEnabled)
        XCTAssertEqual(nextLaunch.windowPhotoSource(operation: operation), .camera)
        nextLaunch.setEnabled(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(defaults.object(forKey: pending))
        XCTAssertNil(defaults.object(forKey: "usageReporting.first.cats_found"))
        // Even if the previous file resurfaces, it cannot authorize sending.
        try saved.write(to: url)
        XCTAssertFalse(UsageCounter(defaults: defaults, storageURL: url).isEnabled)
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
        XCTAssertEqual(defaults.string(forKey: "unrelated"), "keep")
        let unavailable = UsageCounter(defaults: defaults, storageURL: nil)
        unavailable.setEnabled(true)
        XCTAssertFalse(unavailable.isEnabled)
    }

    /// 12/27 (owner): a new install starts on; an install from before is
    /// off until its person answers once; the answer is not asked again.
    func testUsageSharingStartsOnForNewInstallAndEarlierInstallChoosesOnce() throws {
        func store(_ name: String) throws -> (UserDefaults, URL, () -> Void) {
            let suite = "test.usage.choice." + name + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return (defaults, folder.appendingPathComponent("days.json"), {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: folder)
            })
        }

        // A new install: on from the first opening, kept at the next one,
        // and off for good once switched off in Settings.
        let (fresh, freshURL, removeFresh) = try store("new")
        defer { removeFresh() }
        let first = UsageCounter(defaults: fresh, storageURL: freshURL)
        XCTAssertFalse(first.isEnabled)
        first.settleInitialChoice(isNewInstall: true)
        XCTAssertTrue(first.isEnabled)
        XCTAssertFalse(first.awaitsChoice)
        let second = UsageCounter(defaults: fresh, storageURL: freshURL)
        second.settleInitialChoice(isNewInstall: false)
        XCTAssertTrue(second.isEnabled)
        second.setEnabled(false)
        XCTAssertFalse(second.awaitsChoice)
        let third = UsageCounter(defaults: fresh, storageURL: freshURL)
        third.settleInitialChoice(isNewInstall: true)
        XCTAssertFalse(third.isEnabled)
        XCTAssertFalse(third.awaitsChoice)

        // An install from before: nothing is collected until an answer.
        let (earlier, earlierURL, removeEarlier) = try store("earlier")
        defer { removeEarlier() }
        let updated = UsageCounter(defaults: earlier, storageURL: earlierURL)
        updated.settleInitialChoice(isNewInstall: false)
        XCTAssertFalse(updated.isEnabled)
        XCTAssertTrue(updated.awaitsChoice)
        updated.countFirstTime(.catsFound)
        XCTAssertNil(earlier.object(forKey: "usageReporting.first.cats_found"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: earlierURL.path))
        // Unanswered: asked again at the next opening.
        let reopened = UsageCounter(defaults: earlier, storageURL: earlierURL)
        reopened.settleInitialChoice(isNewInstall: false)
        XCTAssertTrue(reopened.awaitsChoice)
        reopened.setEnabled(false)
        XCTAssertFalse(reopened.awaitsChoice)
        let declined = UsageCounter(defaults: earlier, storageURL: earlierURL)
        declined.settleInitialChoice(isNewInstall: false)
        XCTAssertFalse(declined.isEnabled)
        XCTAssertFalse(declined.awaitsChoice)

        // Someone who had switched it on before stays on and is not asked.
        let (chosen, chosenURL, removeChosen) = try store("chosen")
        defer { removeChosen() }
        UsageCounter(defaults: chosen, storageURL: chosenURL).setEnabled(true)
        chosen.removeObject(forKey: "usageReporting.choice.v1")
        let kept = UsageCounter(defaults: chosen, storageURL: chosenURL)
        kept.settleInitialChoice(isNewInstall: false)
        XCTAssertTrue(kept.isEnabled)
        XCTAssertFalse(kept.awaitsChoice)
        XCTAssertEqual(chosen.string(forKey: "usageReporting.choice.v1"), "on")

        // A save that cannot be made leaves a new install off and unsettled.
        let (broken, _, removeBroken) = try store("broken")
        defer { removeBroken() }
        let unavailable = UsageCounter(defaults: broken, storageURL: nil)
        unavailable.settleInitialChoice(isNewInstall: true)
        XCTAssertFalse(unavailable.isEnabled)
        XCTAssertTrue(unavailable.awaitsChoice)
    }

    func testRecipientLanguageStaysInTheIntendedRequests() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://example.invalid"))
        let data = Data("{}".utf8)
        func header(_ path: String, _ captured: String?, method: String = "POST") throws -> String? {
            let request = try GroupHTTPRequest.make(endpoint: endpoint, path: path,
                body: method == "GET" ? nil : data, identity: nil, method: method, reportLanguage: captured)
            XCTAssertEqual(request.httpBody, method == "GET" ? nil : data)
            return request.value(forHTTPHeaderField: "X-Neko-Language")
        }
        for path in ["/v3/group-windows/w/reports/reserve", "/v3/family-notebooks/f/representative-photos/reports"] {
            XCTAssertEqual(try header(path, "en"), "en")
            XCTAssertNil(try header(path, "ja"))
            XCTAssertNil(try header(path, nil))
            XCTAssertNil(try header(path, "en", method: "GET"))
        }
        for path in ["/v3/group-windows/w/push-subscription", "/v3/group-windows/w/join-push-subscription",
                     "/v3/family-notebooks/f/push-subscription"] {
            XCTAssertEqual(try header(path, "en"), GroupHTTPRequest.notificationLanguage)
            XCTAssertNil(try header(path + "/remove", "en"))
        }
        XCTAssertNil(try header("/v3/family-notebooks/f/crypto/operations", "en"))
        XCTAssertNil(try header("/v3/group-windows/w/reports/r/commit", "en"))
    }

    func testReportDraftKeepsItsLanguageAcrossRelaunchAndReadsOlderDrafts() throws {
        let record = GroupReportRecord(id: UUID().uuidString, windowID: "w", photoID: "p", senderName: "Sample",
                                       reason: .other, progress: .retryable, reply: .none, sentAt: Date(), repliedAt: nil)
        var draft = GroupReportDraft(endpoint: "https://example.invalid", personID: "a", deviceID: "d",
            reporterParticipantID: "r", record: record, reserveBody: Data([1]), commitBody: Data([2]),
            evidenceSHA256: "sample", evidenceSize: 32, ciphertext: nil, receipt: nil)
        let legacy = try JSONEncoder().encode(draft)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("reportLanguage"))
        XCTAssertNil(try JSONDecoder().decode(GroupReportDraft.self, from: legacy).reportLanguage)
        draft.reportLanguage = "en"
        let restored = try JSONDecoder().decode(GroupReportDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(restored.reportLanguage, "en")
        XCTAssertEqual(restored.reserveBody, draft.reserveBody)
        XCTAssertEqual(restored.commitBody, draft.commitBody)
    }

    func testBackupLanguageChangesRequireAnExplicitSupportedChoiceAndContact() throws {
        func contact(_ lang: String?, hasEmail: Bool = true) -> ManagedPreservationNoticeContact {
            .init(language: lang, version: 1, email: hasEmail ? "owner@example.invalid" : nil, source: hasEmail ? "apple" : nil)
        }
        let legacy = try contact(nil).validated()
        XCTAssertNotNil(legacy.email)
        XCTAssertFalse(legacy.canChangeLanguage(to: "en"))
        XCTAssertFalse(contact("en", hasEmail: false).canChangeLanguage(to: "ja"))
        XCTAssertFalse(contact("other").canChangeLanguage(to: "en"))
        XCTAssertFalse(contact("ja").canChangeLanguage(to: "ja"))
        XCTAssertFalse(contact("en").canChangeLanguage(to: "other"))
        XCTAssertTrue(contact("en").canChangeLanguage(to: "ja"))
        XCTAssertTrue(contact("ja").canChangeLanguage(to: "en"))
    }

    private func future() -> Int64 { Int64(Date().addingTimeInterval(86_400).timeIntervalSince1970 * 1000) }

    // D1: 「Plusを始めると、保存が始まります。」 never next to saving the server allows.
    func testWaitsForPlusOnlyWhileSavingCannotHappen() {
        let unlinked = ManagedPreservationMembership(linked: false, status: .unknown)
        XCTAssertTrue(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: false, membership: unlinked,
                                                          hasPlusHere: false, entitlementChecking: false))
        let pilot = ManagedPreservationMembership(linked: false, status: .unknown, access: .pilot, pilotEndsAt: future())
        XCTAssertTrue(pilot.canSave)
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: false, membership: pilot,
                                                           hasPlusHere: false, entitlementChecking: false))
        // Not yet read, still checking, Plus here, ended, or not saving: never.
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: false, membership: nil,
                                                           hasPlusHere: false, entitlementChecking: false))
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: false, membership: unlinked,
                                                           hasPlusHere: false, entitlementChecking: true))
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: false, membership: unlinked,
                                                           hasPlusHere: true, entitlementChecking: false))
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: true, membership: unlinked,
                                                           hasPlusHere: false, entitlementChecking: false))
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: false, plusEnded: false, membership: unlinked,
                                                           hasPlusHere: false, entitlementChecking: false))
        let linked = ManagedPreservationMembership(linked: true, status: .active)
        XCTAssertFalse(AppRecordSettingsRules.waitsForPlus(enabled: true, plusEnded: false, membership: linked,
                                                           hasPlusHere: false, entitlementChecking: false))
    }

    // B1: the way without Plus, only without Plus and while not saving here;
    // 11/24: and only after the Plus screen was closed without buying.
    func testProfileTransferOnlyWithoutPlusAndWhileOff() {
        XCTAssertTrue(AppRecordSettingsRules.offersProfileTransfer(hasPlusHere: false, enabled: false, plusDeclined: true))
        XCTAssertFalse(AppRecordSettingsRules.offersProfileTransfer(hasPlusHere: false, enabled: false, plusDeclined: false))
        XCTAssertFalse(AppRecordSettingsRules.offersProfileTransfer(hasPlusHere: true, enabled: false, plusDeclined: true))
        XCTAssertFalse(AppRecordSettingsRules.offersProfileTransfer(hasPlusHere: false, enabled: true, plusDeclined: true))
        XCTAssertFalse(AppRecordSettingsRules.offersProfileTransfer(hasPlusHere: true, enabled: true, plusDeclined: true))
    }

    // 11/24: after the Apple sign-in the screen goes on by itself.
    func testStartGoesOnBySignInAlone() {
        let unlinked = ManagedPreservationMembership(linked: false, status: .unknown)
        let linked = ManagedPreservationMembership(linked: true, status: .active)
        let ended = ManagedPreservationMembership(linked: true, status: .expired)
        func step(_ membership: ManagedPreservationMembership?, enabled: Bool = false, plus: Bool = false,
                  checking: Bool = false, offers: Bool = true, offered: Bool = false) -> AppRecordSettingsRules.StartStep {
            AppRecordSettingsRules.startStep(membership: membership, enabled: enabled, hasPlusHere: plus,
                                             plusChecking: checking, offersPlus: offers, plusOffered: offered)
        }
        XCTAssertEqual(step(nil), .wait)
        // Plus here: linked, then saving starts.
        XCTAssertEqual(step(unlinked, plus: true), .link)
        XCTAssertEqual(step(linked, plus: true), .enable)
        // Saved before: what was saved comes back, also after Plus ended.
        XCTAssertEqual(step(linked), .enable)
        XCTAssertEqual(step(ended), .enable)
        XCTAssertEqual(step(ended, enabled: true), .stop)
        // No Plus: the Plus screen opens once, never while Plus is still being checked.
        XCTAssertEqual(step(unlinked), .offerPlus)
        XCTAssertEqual(step(unlinked, checking: true), .wait)
        XCTAssertEqual(step(unlinked, offered: true), .stop)
        XCTAssertEqual(step(unlinked, offers: false), .stop)
    }

    // 11/24: off — one state, one sentence, one button; never P01 or 連携.
    func testOffStateIsOneStateOneLineOneButton() {
        typealias Rules = AppRecordSettingsRules
        let signIn = Rules.offState(signedIn: false, working: false, linkStop: nil, needsPlus: false)
        XCTAssertEqual(signIn, .init(title: "自動保存はオフです", line: "この子のこととメモを自動で保存して、新しいiPhoneに戻せます。",
                                     action: .signIn))
        XCTAssertEqual(Rules.offState(signedIn: true, working: true, linkStop: nil, needsPlus: false),
                       .init(title: "保存を始めています…", line: nil, action: .none))
        XCTAssertEqual(Rules.offState(signedIn: true, working: false, linkStop: nil, needsPlus: true),
                       .init(title: "自動保存はオフです", line: "保存にはPlusが必要です。", action: .plus))
        XCTAssertEqual(Rules.offState(signedIn: true, working: false, linkStop: nil, needsPlus: false).action, .start)
        // A link that stopped outranks working: the contact page is the one button.
        XCTAssertEqual(Rules.offState(signedIn: true, working: true, linkStop: .usedElsewhere, needsPlus: false),
                       .init(title: "このPlusはほかの保存で使われています", line: "購入し直さずに、お問い合わせください。",
                             action: .contact))
        XCTAssertEqual(Rules.offState(signedIn: true, working: false, linkStop: .plusUnconfirmed, needsPlus: false),
                       .init(title: "Plusを確かめられません", line: "購入し直さずに、お問い合わせください。", action: .contact))
        XCTAssertEqual(Rules.linkStop(.membershipLinkConflict), .usedElsewhere)
        XCTAssertEqual(Rules.linkStop(.billingIdentityUnavailable), .plusUnconfirmed)
        XCTAssertNil(Rules.linkStop(.membershipLinkExpired))
        XCTAssertNil(Rules.linkStop(nil))
        for error: ManagedPreservationError in [.membershipLinkConsent, .membershipLinkConflict, .membershipLinkExpired,
                                                .billingIdentityUnavailable, .billingIdentityChanged] {
            XCTAssertFalse(error.errorDescription!.contains("連携"))
            XCTAssertFalse(error.errorDescription!.contains("設定の「お問い合わせ」"))
        }
        XCTAssertFalse(AppRecordBindingError.destination.errorDescription!.contains("P01"))
    }

    // B3: 「ブロックした人」 only once someone is blocked or hidden.
    func testBlockedRowOnlyWithSomeoneHidden() {
        typealias Window = GroupWindowLocalPhotoStore.KnownWindow
        XCTAssertFalse(GroupHiddenMembersView.hasHiddenMembers([]))
        XCTAssertFalse(GroupHiddenMembersView.hasHiddenMembers([Window(id: "a", name: "まど"),
                                                                Window(id: "b", name: "まど", hiddenMembers: [])]))
        XCTAssertTrue(GroupHiddenMembersView.hasHiddenMembers([
            Window(id: "a", name: "まど"),
            Window(id: "b", name: "まど", hiddenMembers: [.init(id: "p", name: "みけ", blocked: true)]),
        ]))
    }

    // B2: the Plus note in 「アカウントとデータを消す」 never to someone without Plus.
    func testPlusNoteOnlyWhenPlusIsOrMayBeActive() {
        XCTAssertFalse(PlusCancelNote.isShown(.inactive))
        XCTAssertFalse(PlusCancelNote.isShown(.disabled))
        XCTAssertTrue(PlusCancelNote.isShown(.checking))
        XCTAssertTrue(PlusCancelNote.isShown(.indeterminate(lastServerConfirmed: nil)))
    }

    // 11/24: 「オン・今日 8:02」 on the 自動保存 row; just 「オン」 without a known time.
    func testAutoSaveRowShowsWhenItLastSaved() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
        }
        let now = date(2026, 11, 24, 12, 0)
        XCTAssertEqual(AutoSaveRowWords.on(lastSaved: nil, now: now, calendar: calendar), "オン")
        XCTAssertEqual(AutoSaveRowWords.on(lastSaved: date(2026, 11, 24, 8, 2), now: now, calendar: calendar), "オン・今日 " + date(2026, 11, 24, 8, 2).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)))
        XCTAssertEqual(AutoSaveRowWords.on(lastSaved: date(2026, 11, 23, 21, 10), now: now, calendar: calendar), "オン・昨日 " + date(2026, 11, 23, 21, 10).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)))
        XCTAssertEqual(AutoSaveRowWords.on(lastSaved: date(2026, 11, 20, 9, 0), now: now, calendar: calendar), "オン・11月20日")
        XCTAssertEqual(AutoSaveRowWords.on(lastSaved: date(2025, 12, 31, 9, 0), now: now, calendar: calendar), "オン・2025年12月31日")
        // A clock set back never shows a time in the future.
        XCTAssertEqual(AutoSaveRowWords.on(lastSaved: date(2026, 11, 25, 9, 0), now: now, calendar: calendar), "オン")
    }

    // A1: one wording for what 自動保存 keeps.
    func testSavedContentsWording() {
        XCTAssertEqual(AutoSaveWording.contents, "この子のこととメモ")
    }
}

// A second tap may arrive while PhotoKit still owns the permission sheet.
@MainActor
final class PhotoAccessRequestTests: XCTestCase {
    func testOverlappingTapsCannotStartAnotherRequest() async {
        let gate = PhotoAccessRequestGate()
        var calls = 0
        let result = await gate.request(status: .notDetermined) {
            calls += 1
            let duplicate = await gate.request(status: .notDetermined) {
                calls += 1
                return .authorized
            }
            XCTAssertNil(duplicate)
            return .limited
        }
        XCTAssertEqual(result, .limited)
        XCTAssertEqual(calls, 1)
        for status in [PHAuthorizationStatus.limited, .authorized, .denied, .restricted] {
            let ignored = await gate.request(status: status) { XCTFail("Asked again"); return .denied }
            XCTAssertNil(ignored)
        }
    }

    func testAnUnansweredRequestCanBeRetriedAfterTheSheetCloses() async {
        let gate = PhotoAccessRequestGate()
        let unresolved = await gate.request(status: .notDetermined) { .notDetermined }
        XCTAssertEqual(unresolved, .notDetermined)
        let decision = await gate.request(status: .notDetermined) { .denied }
        XCTAssertEqual(decision, .denied)
    }

    func testRecoveryMatchesTheActualPhotoAccessDecision() {
        XCTAssertEqual(PhotoAccessGuidance(.notDetermined).message, OnboardingPresentationCopy.purposeBody)
        XCTAssertEqual(PhotoAccessGuidance(.notDetermined).action, OnboardingPresentationCopy.permissionAction)
        XCTAssertEqual(PhotoAccessGuidance(.denied).action, NSLocalizedString("設定を開く", comment: ""))
        XCTAssertNil(PhotoAccessGuidance(.restricted).action)
        XCTAssertNotEqual(PhotoAccessGuidance(.restricted).message, PhotoAccessGuidance(.denied).message)
    }
}
