import XCTest

/// Design-review captures of every main screen, on synthetic fixtures only
/// (code-drawn cats, sample names, no account and no Photos import).
///
/// `.github/workflows/review-screenshots.yml` runs this class once per set:
/// `REVIEW_SET` (passed as `TEST_RUNNER_REVIEW_SET`) is `light`, `dark` or
/// `se`. A screen that cannot be reached is recorded as a miss and the walk
/// goes on; `ci/collect-review-screenshots.py` turns the attachments named
/// `review-shot__<name>__end` and `review-missing__<name>__end` into
/// `<set>/<name>.png` and `index.txt`. The expected names are listed there.
final class ReviewScreenshotUITests: XCTestCase {
    /// Layout-critical screens also captured on the small iPhone SE.
    static let seScreens: Set<String> = [
        "07c_album_scrolled", "09b_album_print", "09b2_album_month_cover", "09c_album_month_print", "09d_album_pair",
        "vaccine_proof_full", "vaccine_proof_menu", "detached_vaccine_full", "detached_vaccine_menu",
        "detached_vet_full", "detached_vet_menu",
        "purchase_expired",
        "10_cat_home", "10b_cat_home_second_cat", "10c_cat_home_no_cat", "10d_cat_home_no_photo",
        "lost_save_error",
        "11_cat_care_top", "12_vet_bottom", "14_lost_bottom", "16_care_bottom",
        "plus_features",
        "entry_photo", "entry_plain", "entry_photo_ax5", "entry_plain_ax5", "entry_create_member", "entry_create_free", "entry_plus", "entry_plus_ax5",
        "entry_photo_dark", "entry_plain_dark", "entry_photo_ax5_dark", "entry_plain_ax5_dark",
        "23_plus_offer_top", "23_plus_offer_bottom", "24_settings_top", "28_onboarding_1",
        "28b_widget_sample_selected", "28d_book_trial", "28e_book_standard",
        "28f_settings_replay", "28g_replay_book",
        // この子 under stress: every capture on iPhone SE too.
        "40_home_name_1", "40_home_name_2", "40_home_name_4", "40_home_name_6",
        "40_home_name_9", "40_home_name_14", "40_home_name_30", "41_home_menu_open",
        "41b_home_add_page", "42_home_cats_1", "42_home_cats_3", "42_home_cats_8",
        "43_home_photo_bright", "43_home_photo_dark", "43_home_photo_face_low", "43_home_photo_portrait_small",
        "44_home_rows_none", "44_home_rows_all", "44_home_rows_long_values", "44_home_searching",
        "44_home_departed", "45_home_text_xl", "45_home_text_ax3", "46_home_mid_swipe",
    ]
    private static let mike = "11111111-1111-4111-8111-111111111111"
    private static let sora = "22222222-2222-4222-8222-222222222222"

    private var reviewSet: String {
        ProcessInfo.processInfo.environment["REVIEW_SET"] ?? "light"
    }

    override func setUpWithError() throws {
        // A screen that is not reached is a recorded miss, never a stop.
        continueAfterFailure = true
        executionTimeAllowance = 900
    }

    @MainActor
    func test40VaccinePhotoRemoval() {
        continueAfterFailure = false
        let args = ["--app-records-ui-fixture", "--family-proof-restore-ui-fixture"]
        let app = launch(args, declinesPhotos: false)
        let detached = app.buttons["cat-care-restored-vaccine-proof"]
        XCTAssertTrue(detached.waitForExistence(timeout: 15))
        openToolPhoto(detached, app)
        shot("detached_vaccine_full", app) { nil }
        openToolPhotoMenu(app)
        shot("detached_vaccine_menu", app) { nil }
        chooseRemovalFromMenu(app)
        let warning = app.staticTexts["This can’t be undone."]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            let outside = app.otherElements["PopoverDismissRegion"]
            XCTAssertTrue(outside.waitForExistence(timeout: 5))
            outside.tap()
        }
        XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
        XCTAssertTrue(detached.isHittable)

        // Reconnect the same proof and open it in the actual vaccination editor.
        app.buttons["fixture-reinvite-proof"].tap()
        let record = app.staticTexts["Document photo attached"].firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        record.tap()
        let proof = app.buttons["Document photo added"]
        XCTAssertTrue(proof.waitForExistence(timeout: 10))
        openToolPhoto(proof, app)
        shot("vaccine_proof_full", app) { nil }
        openToolPhotoMenu(app)
        shot("vaccine_proof_menu", app) { nil }
        chooseRemovalFromMenu(app)
        confirmPhotoRemoval(app)
        XCTAssertTrue(proof.waitForNonExistence(timeout: 5))
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Vaccines"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["試験のワクチン"].exists)
        XCTAssertFalse(record.exists)

        app.terminate()
        let fresh = launch(args, declinesPhotos: false)
        let restored = fresh.buttons["cat-care-restored-vaccine-proof"]
        XCTAssertTrue(restored.waitForExistence(timeout: 15))
        restored.press(forDuration: 1)
        fresh.buttons["Remove photo"].tap()
        XCTAssertTrue(fresh.staticTexts["This can’t be undone."].waitForExistence(timeout: 5))
        confirmPhotoRemoval(fresh)
        XCTAssertTrue(restored.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func test41VetPhotoRemoval() {
        continueAfterFailure = false
        let app = launch(["--photo-window-ui-fixture", "--memory-library-fixture", "--memory-library-empty",
                          "--vet-detached-photo-fixture"], declinesPhotos: false)
        let vet = app.buttons["memory-library-fixture-open-vet"]
        XCTAssertTrue(vet.waitForExistence(timeout: 15))
        vet.tap()
        let past = app.buttons["vet-row-past"]
        XCTAssertTrue(reveal(past, app))
        past.tap()
        let history = app.navigationBars["Past vet notes"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        // The fixture has one detached attachment and no past visits.
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vet-detached-photo-")).element
        openToolPhoto(row, app)
        shot("detached_vet_full", app) { nil }
        openToolPhotoMenu(app)
        shot("detached_vet_menu", app) { nil }
        chooseRemovalFromMenu(app)
        XCTAssertTrue(app.staticTexts["This can’t be undone."].waitForExistence(timeout: 5))
        confirmPhotoRemoval(app)
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "取り外した写真が診察履歴に残っています")

        // Reopening the tool reads the same store into a new view.
        if history.exists { history.buttons.element(boundBy: 0).tap() }
        let close = app.navigationBars["Vet visit"].buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(vet.waitForExistence(timeout: 5))
        vet.tap()
        let newMemo = app.buttons["vet-finish"]
        XCTAssertTrue(app.buttons["vet-show"].waitForExistence(timeout: 10))
        XCTAssertTrue(reveal(newMemo, app))
        XCTAssertFalse(past.exists, "開き直すと、外した写真だけの履歴が再び表示されました")
    }

    @MainActor
    private func openToolPhoto(_ row: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(reveal(row, app))
        row.tap()
        let image = app.descendants(matching: .any)["tool-record-photo-full"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        let menu = app.buttons["tool-record-photo-menu"]
        XCTAssertTrue(menu.isHittable)
        XCTAssertGreaterThan(menu.frame.midX, app.frame.midX)
        XCTAssertLessThan(menu.frame.midY, app.frame.midY)
    }

    @MainActor
    private func openToolPhotoMenu(_ app: XCUIApplication) {
        app.buttons["tool-record-photo-menu"].tap()
        XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func chooseRemovalFromMenu(_ app: XCUIApplication) {
        app.buttons["Remove photo"].tap()
        XCTAssertTrue(app.buttons["tool-record-photo-menu"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func confirmPhotoRemoval(_ app: XCUIApplication) {
        let confirm = app.buttons.matching(identifier: "tool-photo-confirm-removal").firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"),
                                              object: confirm)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, "写真を外す確認を押せませんでした")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), "写真を外す確認が閉じませんでした")
    }

    @MainActor
    func test33RecordedExpiredPurchase() {
        let app = launch(["--membership-offer-ui-fixture", "--membership-recorded-expired", "--seasonal-movie-hidden"])
        let open = app.buttons["membership-preview-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()
        let action = app.buttons["membership-offer-purchase"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        XCTAssertEqual(action.label, "Restore purchases")
        XCTAssertTrue(action.isEnabled)
        XCTAssertEqual(app.staticTexts["membership-offer-message"].label, "No active purchase found.")
        shot("purchase_expired", app) { nil }
    }

    @MainActor
    func testUSMissingSettings() {
        for large in [false, true] {
            let family = launch(fixture + ["--app-store-screenshot-cat-care", "--family-report-replies-fixture", "--localized-family-entry"] + textSize(large), tools: true)
            let notebook = family.navigationBars["Family Notebook"]
            variantShot("66_family_notebook_top", large, family) {
                if let reason = openSettings(family) { return reason }
                let row = family.buttons["settings-family-notebook"]
                guard reveal(row, family, maximumSwipes: 16) else { return "notebook row missing" }
                row.tap()
                guard notebook.waitForExistence(timeout: 12) else { return "notebook did not open" }
                settle(2)
                if family.alerts.firstMatch.exists, family.alerts.firstMatch.buttons["Close"].exists {
                    family.alerts.firstMatch.buttons["Close"].tap()
                    settle(1)
                }
                return nil
            }
            variantShot("66b_family_notebook_bottom", large, family) {
                guard notebook.exists else { return "notebook missing" }
                scrollToEnd(family, maximumSwipes: 10)
                return nil
            }
            variantShot("66c_family_report_replies", large, family) {
                let row = family.buttons["family-notebook-report-replies"].firstMatch
                guard reveal(row, family, maximumSwipes: 14) else { return "report row missing" }
                row.tap()
                guard family.navigationBars["Report updates"].waitForExistence(timeout: 10) else { return "reports missing" }
                settle(1)
                return nil
            }
            family.terminate()
        }
        // With AX5 the last button is not materialized until scrolled into view.
        let account = launch(["--managed-preservation-membership-ui-fixture", "--preservation-account-deletion-ui-fixture"] + textSize(true))
        shot("73_autosave_account_deletion_ax5", account) {
            guard account.navigationBars["Delete Auto Backup account"].waitForExistence(timeout: 20) else { return "no page" }
            return nil
        }
        shot("73_autosave_account_deletion_button_ax5", account) {
            reveal(account.buttons["preservation-account-delete"], account, maximumSwipes: 8) ? nil : "cannot reveal button"
        }
        account.terminate()
    }

    @MainActor
    func testUSExcludedLarge() {
        let large = true
        let app = launch(fixture + ["--group-window-screens-fixture"] + textSize(large), tools: true)
        shot("60_settings_top_ax5", app) { openSettings(app) }
        let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo settings")).firstMatch
        let photosTitle = app.navigationBars["Photo settings"]
        shot("62_settings_photos_ax5", app) {
            guard reveal(photos, app, maximumSwipes: 16) else { return "「写真の表示と整理」 row not found" }
            photos.tap()
            guard photosTitle.waitForExistence(timeout: 10) else { return "photo settings did not open" }
            settle(1)
            return nil
        }
        func photoSubpage(_ identifier: String) -> String? {
            guard photosTitle.exists else { return "photo settings not shown" }
            let row = app.buttons[identifier].firstMatch
            guard reveal(row, app, maximumSwipes: 10) else { return identifier + " row not found" }
            row.tap()
            guard photosTitle.waitForNonExistence(timeout: 10) else { return identifier + " page did not open" }
            settle(1.5)
            return nil
        }
        shot("62d_settings_excluded_photos_ax5", app) { photoSubpage("settings-excluded-photos") }
        app.terminate()
    }

    @MainActor
    func testUSCareBoth() {
        for english in [true, false] {
            let app = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true, english: english)
            defer { app.terminate() }
            XCTAssertTrue(tapTab(app, "main-tab-tools", english ? "Your cat" : "この子"))
            let care = app.buttons["tools-care-open"]
            guard care.waitForExistence(timeout: 15), reveal(care, app) else { return XCTFail("Care unavailable") }
            care.tap()
            guard app.buttons["care-preview-open"].waitForExistence(timeout: 12) else { return XCTFail("Care form unavailable") }
            settle(1)
            if english { shot("16_care_top", app) { nil } }
            else { shot("16_care_top_ja", app) { nil } }
            let title = english ? "Care notes" : "預けるとき"
            XCTAssertTrue(app.navigationBars[title].exists)
            let settings = english ? "Document settings" : "資料の設定"
            let gear = app.buttons[settings].firstMatch
            guard gear.waitForExistence(timeout: 5), gear.isHittable else { return XCTFail("Settings inaccessible") }
            gear.tap()
            XCTAssertTrue(app.navigationBars[settings].waitForExistence(timeout: 8))
            if english { shot("16_settings", app) { nil } }
            else { shot("16_settings_ja", app) { nil } }
        }
    }

    @MainActor
    func testUSCaption() {
        let app = launch(fixture + ["--group-window-screens-fixture", "--app-store-screenshot-nowa",
                                "--group-window-screens-send-sheet"])
        let caption = app.descendants(matching: .any)["group-window-send-caption"].firstMatch
        let send = app.buttons["group-library-delivery-send"]
        shot("96d_send_caption_keyboard_up", app, after: 0.3) {
            guard tapTab(app, "main-tab-windows", "Window") else { return "windows tab not found" }
            let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Family window")).firstMatch
            if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) { back(app) }
            guard room.waitForExistence(timeout: 20) else { return "「実家のまど」 card not found" }
            room.tap()
            guard send.waitForExistence(timeout: 20), caption.waitForExistence(timeout: 5) else { return "send sheet did not open" }
            settle(1.5)
            caption.tap()
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("96e_send_caption_typed", app, after: 0) {
            guard caption.exists else { return "send sheet not shown" }
            caption.typeText("Sleeping belly up")
            return nil
        }
        app.terminate()
    }

    @MainActor
    func testUSBlockedPeople() {
        // In the disposable local fixture, the Settings row only appears after a mock block.
        for large in [false, true] {
            let app = launch(fixture + ["--group-window-screens-fixture", "--group-window-hearts-fixture", "--group-window-caption-fixture"] + textSize(large))
            variantShot("65_settings_blocked_people", large, app) {
                guard openFixtureWindow(app) else { return "sample window missing" }
                let first = app.descendants(matching: .any).matching(identifier: "group-photo-tile-photo").firstMatch
                guard first.waitForExistence(timeout: 15) else { return "sample tile missing" }
                settle(1.5)
                first.tap()
                let menu = app.buttons["Photo actions"].firstMatch
                guard menu.waitForExistence(timeout: 10) else { return "no menu" }
                menu.tap()
                let block = app.buttons["group-photo-block"].firstMatch
                guard block.waitForExistence(timeout: 5) else { return "no block" }
                block.tap()
                let confirm = app.buttons["Block"].firstMatch
                guard confirm.waitForExistence(timeout: 8) else { return "no confirmation" }
                self.variantShot("65a_block_dialog", large, app) { nil }
                if large && !confirm.isHittable {
                    guard reveal(confirm, app) else { return "cannot reach Block" }
                    self.variantShot("65b_block_dialog_end", large, app) { nil }
                }
                confirm.tap()
                settle(2)
                for _ in 0..<3 {
                    if app.alerts.firstMatch.exists {
                        let alert = app.alerts.firstMatch
                        if alert.buttons["Close"].exists { alert.buttons["Close"].tap() }
                        else if alert.buttons["Cancel"].exists { alert.buttons["Cancel"].tap() }
                        else { break }
                    } else if app.buttons["Close"].firstMatch.exists, app.buttons["Close"].firstMatch.isHittable {
                        app.buttons["Close"].firstMatch.tap()
                    } else { break }
                    settle(0.9)
                }
                if app.buttons["group-window-open-members"].exists, !app.tabBars.buttons["Your cat"].firstMatch.isHittable {
                    back(app)
                }
                if let reason = openSettings(app) { return reason }
                let row = app.buttons["settings-group-hidden-members"]
                if let reason = pushFromSettings(app, row, "Blocked people") { return reason }
                return app.navigationBars["Blocked people"].exists ? nil : "blocked list missing"
            }
            app.terminate()
        }
    }

    @MainActor
    func test34LostDraftSaveFailure() {
        let app = launch(["--lost-cat-draft-ui-fixture", "--lost-cat-fail-next-save"])
        let guide = app.buttons["lost-cat-row-guide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 15))
        guide.tap()
        let office = app.buttons["lost-cat-office-animalCenter"]
        XCTAssertTrue(office.waitForExistence(timeout: 6) || reveal(office, app))
        shot("lost_guide_us", app) { nil }
        XCTAssertTrue(reveal(office, app))
        office.tap()
        app.buttons["Close"].tap()
        let retry = app.buttons["Try saving again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.isHittable)
        XCTAssertTrue(app.staticTexts["Couldn’t save"].isHittable)
        XCTAssertFalse(app.buttons["Create flyer"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Try saving again")).count, 1)
        shot("lost_save_error", app) { nil }
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        for _ in 0..<3 { app.swipeDown() }
        guide.tap()
        XCTAssertTrue(reveal(office, app))
        XCTAssertTrue((office.value as? String)?.contains("Contacted") == true)
        shot("lost_guide_us_after_retry", app) { nil }
    }

    @MainActor
    func test35PlusFeatureRows() {
        let app = launch(["--membership-offer-ui-fixture", "--seasonal-movie-hidden"])
        let open = app.buttons["membership-preview-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()
        let rows = app.descendants(matching: .any)["membership-offer-values"].firstMatch
        XCTAssertTrue(rows.waitForExistence(timeout: 15))
        // Move just enough to frame all four rows between the navigation and purchase bars.
        if reviewSet == "se" {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46))
            start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -90)),
                        withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        shot("plus_features", app) { nil }
        assertFeatureTextAligned(rows)
    }

    /// Sample the rendered list at one pixel per point. Find each tinted icon
    /// and the first dark glyph beside it, including rows with wrapped text.
    @MainActor
    private func assertFeatureTextAligned(_ rows: XCUIElement) {
        let shot = rows.screenshot().image
        guard let image = shot.cgImage else { return XCTFail("Missing feature list image") }
        let width = Int(rows.frame.width.rounded()), height = Int(rows.frame.height.rounded())
        guard width > 80, height > 0 else { return XCTFail("Empty feature list") }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        XCTAssertTrue(drawn)
        var bands: [ClosedRange<Int>] = []
        for y in 0..<height {
            let icon = (0..<27).contains { x in
                let i = (y * width + x) * 4
                return Int(pixels[i+2]) - Int(pixels[i]) > 85
            }
            guard icon else { continue }
            if let last = bands.last, y - last.upperBound <= 5 {
                bands[bands.count - 1] = last.lowerBound...y
            } else { bands.append(y...y) }
        }
        let starts = bands.compactMap { band in
            (27..<80).first { x in
                band.contains { y in
                    let i = (y * width + x) * 4
                    let red = pixels[i], green = pixels[i + 1], blue = pixels[i + 2]
                    if reviewSet == "dark" { return min(red, min(green, blue)) > 150 }
                    return max(red, max(green, blue)) < 130
                }
            }
        }
        // One featured card uses album artwork, the other three rows use
        // tinted symbols. Check all four benefits, then align the symbol rows.
        let copy = rows.label + " " + (rows.value as? String ?? "")
        for benefit in ["Monthly and yearly collections", "Share photos in a family window",
                        "Keep a Family Notebook together", "for your next iPhone"] {
            XCTAssertTrue(copy.contains(benefit), "Missing benefit: " + benefit + " in " + copy)
        }
        XCTAssertEqual(starts.count, 3, "Feature text starts in points: \(starts)")
        if let left = starts.min(), let right = starts.max() {
            XCTAssertLessThanOrEqual(right - left, 3, "Feature text starts in points: \(starts)")
        }
    }

    @MainActor
    func testUSCompactDarkEntry() {
        continueAfterFailure = false
        let base = windowEntryArguments
        let photoID = "window-entry-photo"
        let entryID = "group-window-empty-create"
        for smallDark in [true] {
            for large in [false, true] {
                for hasPhoto in [true, false] {
                    var args = base + (large ? ["--ux-large-text"] : [])
                    if smallDark { args.append("--tools-hub-dark") }
                    if !hasPhoto { args.append("--window-entry-no-photos") }
                    let app = launch(args, environment: ["NEKO_UX_RECOVERY_CASE": "cats"])
                    XCTAssertTrue(tapTab(app, "main-tab-windows", "Window"))
                    let photo = app.descendants(matching: .any)[photoID].firstMatch
                    let entry = app.buttons[entryID].firstMatch
                    XCTAssertTrue(entry.waitForExistence(timeout: 20), app.debugDescription)
                    XCTAssertEqual(photo.exists, hasPhoto)
                    let name = (hasPhoto ? "entry_photo" : "entry_plain") + (large ? "_ax5" : "") + (smallDark ? "_dark" : "")
                    shot(name, app) { nil }
                    XCTAssertTrue(reveal(entry, app))
                    app.terminate()
                }
            }
        }
    }

    @MainActor
    func testUSCompactFamilyEditing() {
        let app = launch(fixture + ["--app-store-screenshot-cat-care", "--family-report-replies-fixture", "--localized-family-entry"], tools: true)
        let field = app.descendants(matching: .any)["cat-care-temperament"].firstMatch
        let page = app.navigationBars["What helps and what to avoid"]
        shot("97a_notebook_item_keyboard_up", app, after: 0.3) {
            guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            guard chooseHomeCat(app, Self.mike) else { return "cat page on この子 not found" }
            let card = app.descendants(matching: .any)["tools-cat-" + Self.mike].firstMatch
            guard reveal(card, app) else { return "「この子のこと」 card not found" }
            card.tap()
            let row = app.descendants(matching: .any)["cat-care-temperament-row"].firstMatch
            guard reveal(row, app, maximumSwipes: 14) else { return "「接し方」 row not found" }
            row.tap()
            guard page.waitForExistence(timeout: 10), field.waitForExistence(timeout: 5) else { return "text page did not open" }
            settle(0.8)
            if !app.keyboards.firstMatch.exists { field.tap() }
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("97b_notebook_item_typed", app, after: 0) {
            guard field.exists else { return "text page not shown" }
            if app.buttons["Continue"].firstMatch.exists, app.buttons["Continue"].firstMatch.isHittable {
                app.buttons["Continue"].firstMatch.tap()
                settle(0.8)
            }
            field.typeText(" She likes her blue blanket.")
            return nil
        }
        shot("97c_notebook_item_just_back", app, after: 0) {
            guard page.exists else { return "text page not shown" }
            page.buttons.element(boundBy: 0).tap()
            return nil
        }
        shot("97d_notebook_item_back_1s", app, after: 0) { settle(1); return nil }
        app.terminate()
    }


    @MainActor
    func testUSCompactExpandedButton() {
        let args = windowEntryArguments + ["--ux-large-text", "--window-entry-no-photos"]
        let app = launch(args, environment: ["NEKO_UX_RECOVERY_CASE": "cats"])
        XCTAssertTrue(tapTab(app, "main-tab-windows", "Window"))
        let entry = app.buttons["group-window-empty-create"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 18))
        shot("entry_plain_ax5", app) { nil }
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.57))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        center.press(forDuration: 0.12, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.6)
        settle(1)
        shot("entry_plain_scrolled_ax5", app) { nil }
        XCTAssertTrue(reveal(entry, app))
        app.terminate()
    }

    @MainActor
    func testUSCompactShortName() {
        let app = launchStress(80, names: ["むぎ", "ソラ"])
        let nameField = app.alerts.textFields.firstMatch
        shot("short_name_before", app, after: 0.3) {
            if let reason = reachStressHome(app) { return reason }
            let about = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tools-cat-")).firstMatch
            guard about.waitForExistence(timeout: 10), reveal(about, app) else { return "この子のこと not found" }
            about.tap()
            let rename = app.buttons["cat-profile-rename"].firstMatch
            guard rename.waitForExistence(timeout: 15) else { return "name button not found" }
            rename.tap()
            guard nameField.waitForExistence(timeout: 8) else { return "name dialog did not open" }
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }

        shot("short_name_entered", app) {
            guard nameField.exists else { return "missing field" }
            nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "Sam")
            return nil
        }
        shot("short_name_after", app, after: 2.0) {
            let save = app.alerts.buttons["Save"].firstMatch
            guard save.exists else { return "missing save button" }
            save.tap()
            return nil
        }
        app.terminate()
    }

    @MainActor
    func test36WindowEntry() {
        continueAfterFailure = false
        let base = windowEntryArguments
        let photoID = "window-entry-photo"
        let entryID = "group-window-empty-create"
        for smallDark in (reviewSet == "se" ? [false, true] : [false]) {
            for large in [false, true] {
                for hasPhoto in [true, false] {
                    var args = base + (large ? ["--ux-large-text"] : [])
                    if smallDark { args.append("--tools-hub-dark") }
                    if !hasPhoto { args.append("--window-entry-no-photos") }
                    let app = launch(args, environment: ["NEKO_UX_RECOVERY_CASE": "cats"])
                    XCTAssertTrue(tapTab(app, "main-tab-windows", "Window"))
                    let photo = app.descendants(matching: .any)[photoID].firstMatch
                    let entry = app.buttons[entryID].firstMatch
                    XCTAssertTrue(entry.waitForExistence(timeout: 20), app.debugDescription)
                    XCTAssertEqual(photo.exists, hasPhoto)
                    let name = (hasPhoto ? "entry_photo" : "entry_plain") + (large ? "_ax5" : "") + (smallDark ? "_dark" : "")
                    shot(name, app) { nil }
                    XCTAssertTrue(reveal(entry, app))
                    app.terminate()
                }
            }
        }
    }

    private var windowEntryArguments: [String] {
        fixture + ["--group-window-screens-fixture", "--empty-window-fixture", "--app-store-screenshot-nowa", "--seasonal-movie-hidden"]
    }

    @MainActor
    func test37WindowCreation() {
        continueAfterFailure = false
        enum Path { case later, copy, cancelThenCopyUS, backButton, backGesture }
        for path in [Path.later, .copy, .cancelThenCopyUS, .backButton, .backGesture] {
            let member = path != .later
            let english = true
            let app = launch(windowEntryArguments + (member ? ["--window-entry-member"] : []), english: english)
            XCTAssertTrue(tapTab(app, "main-tab-windows", "Window"))
            let entry = app.buttons["group-window-empty-create"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 20), app.debugDescription)
            XCTAssertEqual(entry.label, member ? "Create a window" : "Create a window with Plus")
            XCTAssertTrue(reveal(entry, app))
            entry.tap()
            let submit = app.buttons["group-window-create-confirm"]
            XCTAssertTrue(submit.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(submit.label, "Create")
            XCTAssertFalse(submit.isEnabled)
            if path == .copy || path == .later {
                shot(member ? "entry_create_member" : "entry_create_free", app) { nil }
            }
            let name = app.textFields["group-window-create-name"]
            let owner = app.textFields["group-window-create-owner-name"]
            XCTAssertTrue(reveal(name, app))
            name.tap()
            name.typeText("Mado\n")
            if owner.value as? String == owner.placeholderValue {
                XCTAssertFalse(submit.isEnabled)
                XCTAssertTrue(reveal(owner, app))
                owner.tap()
                owner.typeText("Sora\n")
            }
            XCTAssertTrue(reveal(submit, app))
            XCTAssertTrue(submit.isEnabled)
            submit.tap()
            if !member {
                let heading = app.staticTexts["membership-offer-heading"]
                XCTAssertTrue(heading.waitForExistence(timeout: 10))
                XCTAssertEqual(heading.label, "Send photos to your family’s Home Screen")
                let subtitle = app.staticTexts["membership-offer-reason"]
                XCTAssertEqual(subtitle.label, "Only the creator needs Plus.")
                shot("entry_plus", app) { nil }
                let purchase = app.buttons["membership-offer-purchase"]
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: purchase)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
                purchase.tap()
            }
            let later = app.buttons["group-window-first-invite-later"]
            XCTAssertTrue(later.waitForExistence(timeout: 15), app.debugDescription)
            let permission = app.staticTexts["fixture-window-permission-request"]
            XCTAssertFalse(permission.exists)
            switch path {
            case .copy, .cancelThenCopyUS:
                if path == .copy { shot("locale_en_invite", app) { nil } }
                let invite = app.buttons["group-window-first-invite-send"]
                XCTAssertTrue(reveal(invite, app))
                XCTAssertEqual(invite.label, "Invite")
                invite.tap()
                if path == .cancelThenCopyUS {
                    shot("locale_en_invite_actions", app) { nil }
                    let sheet = app.otherElements["ShareSheet.RemoteContainerView"].firstMatch
                    let close = sheet.buttons["header.closeButton"].firstMatch
                    XCTAssertTrue(close.waitForExistence(timeout: 10))
                    close.tap()
                    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
                    let ready = XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"),
                        object: invite)
                    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
                    XCTAssertTrue(later.exists)
                    XCTAssertFalse(permission.exists)
                    XCTAssertFalse(app.buttons["group-window-open-members"].exists)
                    invite.tap()
                }
                let copyAction = NSPredicate(format: "identifier == %@ OR label == %@ OR label == %@",
                    "com.apple.UIKit.activity.CopyToPasteboard", "コピー", "Copy")
                let inApp = app.descendants(matching: .any).matching(copyAction).firstMatch
                let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
                let copy = inApp.waitForExistence(timeout: 8) ? inApp : springboard.descendants(matching: .any).matching(copyAction).firstMatch
                guard copy.waitForExistence(timeout: 4) else {
                    let missing = "entry_share_action"
                    shot(missing, app) { app.debugDescription }
                    return XCTFail("System copy activity was unavailable")
                }
                XCTAssertFalse(permission.exists)
                copy.tap()
                XCTAssertTrue(copy.waitForNonExistence(timeout: 10))
                XCTAssertTrue(later.waitForNonExistence(timeout: 10), "Still inviting after Copy: \(path)")
            case .later:
                XCTAssertTrue(tapTab(app, "main-tab-photos", "Photos"))
                XCTAssertFalse(permission.exists)
                XCTAssertTrue(tapTab(app, "main-tab-windows", "Window"))
                XCTAssertTrue(later.waitForExistence(timeout: 10))
                XCTAssertFalse(permission.exists)
                XCTAssertTrue(reveal(later, app))
                later.tap()
            case .backButton:
                back(app)
            case .backGesture:
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.004, dy: 0.5))
                edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
            }
            XCTAssertTrue(permission.waitForExistence(timeout: 10), "\(path)\n\(app.debugDescription)")
            XCTAssertEqual(permission.label, "1", "\(path)")
            XCTAssertFalse(later.exists, "\(path)")
            if path == .copy || path == .cancelThenCopyUS || path == .later {
                XCTAssertTrue(app.buttons["group-window-open-members"].waitForExistence(timeout: 10), app.debugDescription)
                back(app)
            }
            XCTAssertTrue(app.descendants(matching: .any)["group-window-list"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(permission.label, "1", "\(path) returned to the list")
            app.terminate()
        }
    }

    @MainActor
    func test38WindowPlusLargestText() {
        continueAfterFailure = false
        let app = launch(["--membership-offer-ui-fixture", "--seasonal-movie-hidden"] + textSize(true))
        let open = app.buttons["membership-preview-open-create-window"]
        XCTAssertTrue(reveal(open, app))
        open.tap()
        let heading = app.staticTexts["membership-offer-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertEqual(heading.label, "Send photos to your family’s Home Screen")
        let subtitle = app.staticTexts["membership-offer-reason"]
        XCTAssertEqual(subtitle.label, "Only the creator needs Plus.")
        // At accessibility sizes the purchase bar scrolls with the content.
        XCTAssertFalse(app.descendants(matching: .any)["membership-offer-purchase-bar"].firstMatch.exists)
        XCTAssertGreaterThan(heading.frame.height, 120)
        // Frame both sentences by scrolling past the photo, without changing the layout.
        let navBottom = app.navigationBars.firstMatch.frame.maxY
        let distance = max(0, heading.frame.minY - navBottom - 14)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        shot("entry_plus_ax5", app) { nil }
        XCTAssertGreaterThanOrEqual(heading.frame.minY, navBottom - 2)
        XCTAssertLessThanOrEqual(subtitle.frame.maxY, app.frame.maxY)
    }

    @MainActor
    func testLocalizedJourney() {
        let systemLanguage = ProcessInfo.processInfo.environment["REVIEW_JOURNEY_LANGUAGE"]
        let languages = systemLanguage == "en" ? [true] : systemLanguage == "ja" ? [false] : [true, false]
        for english in languages {
            let prefix = english ? "locale_en_" : "locale_ja_"
            func capture(_ name: String, _ app: XCUIApplication, _ anchor: XCUIElement) {
                shot(prefix + name, app) {
                    anchor.waitForExistence(timeout: 15) ? nil : "Screen anchor missing: \(name)"
                }
            }
            let intro = launch([], environment: ["NEKO_RESET_ONBOARDING_FOR_UI_TESTS": "1"], english: english)
            capture("onboarding", intro, intro.buttons["onboarding-purpose-start"])
            intro.terminate()

            let scan = launch(["--app-store-screenshot-fixture", "--seasonal-movie-hidden"],
                              environment: ["NEKO_MAINLINE_ACCEPTANCE_CASE": "three"], english: english)
            let guide = scan.buttons["initial-scan-widget-guide"]
            if guide.waitForExistence(timeout: 20) {
                let photo = scan.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "initial-scan-photo-")).firstMatch
                if photo.waitForExistence(timeout: 8), photo.isHittable { photo.tap() }
            }
            capture("sample", scan, scan.buttons["initial-sample-book"])
            if guide.isHittable { guide.tap() }
            capture("widget", scan, scan.buttons["widget-placement-skip"])
            scan.terminate()

            let app = launch(fixture + ["--group-window-screens-fixture", "--app-store-screenshot-nowa"], english: english)
            _ = tapTab(app, "main-tab-photos", english ? "Photos" : "写真")
            tapIfPresent(app.buttons["photos-section-all"])
            let grid = app.descendants(matching: .any)["photo-hub-detected-grid"]
            _ = grid.waitForExistence(timeout: 20)
            _ = waitForFixturePhotos(app, [1, 2, 3])
            capture("photos", app, grid)
            _ = tapTab(app, "main-tab-windows", english ? "Window" : "まど")
            // A tab visit opens the sole active window directly. Return to
            // the list to capture the cards, including the official window.
            if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) { back(app) }
            let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", english ? "Family window" : "実家のまど")).firstMatch
            capture("window", app, room)
            app.terminate()

            let books = launch(fixture + ["--app-store-screenshot-album", "--store-october-album", "--seasonal-movie-hidden"], english: english)
            _ = tapTab(books, "main-tab-memories", english ? "Albums" : "アルバム")
            let current = books.buttons["album-prototype-latest"].firstMatch
            capture("shelf", books, current)
            let photosTab = books.tabBars.buttons[english ? "Photos" : "写真"]
            XCTAssertTrue(photosTab.waitForExistence(timeout: 5) && photosTab.isHittable)
            photosTab.tap()
            XCTAssertTrue(books.descendants(matching: .any)["photo-hub-detected-grid"].firstMatch.waitForExistence(timeout: 15))
            XCTAssertTrue(tapTab(books, "main-tab-memories", english ? "Albums" : "アルバム"))
            XCTAssertTrue(current.waitForExistence(timeout: 15))
            books.terminate()

            let settings = launch(fixture + ["--family-report-replies-fixture", "--localized-family-entry"], tools: true, english: english)
            _ = tapTab(settings, "main-tab-tools", english ? "Your cat" : "この子")
            let gear = settings.buttons["tools-settings-button"]
            capture("cat", settings, gear)
            if reveal(gear, settings) { gear.tap() }
            capture("settings", settings, settings.navigationBars[english ? "Settings" : "設定"])
            let family = settings.buttons["settings-family-notebook"]
            if reveal(family, settings, maximumSwipes: 14) { family.tap() }
            capture("notebook", settings, settings.navigationBars[english ? "Family Notebook" : "家族の手帳"])
            settings.terminate()

            let plus = launch(["--membership-offer-ui-fixture", "--seasonal-movie-hidden"], english: english)
            let open = plus.buttons["membership-preview-open"]
            if reveal(open, plus) { open.tap() }
            capture("plus", plus, plus.staticTexts["membership-offer-heading"])
            if english {
                XCTAssertEqual(plus.staticTexts["membership-offer-heading"].label, "Keep more")
                let benefits = plus.descendants(matching: .any)["membership-offer-values"].firstMatch.label
                XCTAssertTrue(benefits.contains("Monthly and yearly collections"))
                XCTAssertFalse(benefits.localizedCaseInsensitiveContains("movie"))
                let price = plus.staticTexts["membership-offer-price"]
                let renewal = plus.staticTexts["membership-offer-renewal"]
                XCTAssertTrue(price.isHittable)
                XCTAssertTrue(renewal.isHittable)
                XCTAssertTrue(price.label.contains("$4.99"))
                XCTAssertNotNil(renewal.label.range(of: #"Trial ends [A-Z][a-z]{2} [0-9]{1,2}"#, options: .regularExpression))
                XCTAssertTrue(renewal.label.contains("Renews automatically"))
                XCTAssertTrue(renewal.label.contains("Subscriptions"))
            }
            plus.terminate()
        }
    }

    @MainActor
    func testUSContextualUnits() {
        for (english, region) in [(true, "US"), (true, "JP"), (false, "US"), (false, "JP")] {
            let suffix = (english ? "en_" : "ja_") + region.lowercased()
            if english == (region == "US") {
                let app = launch(fixture + ["--family-report-replies-fixture", "--localized-family-entry"], tools: true, english: english, region: region)
                shot("locale_settings_\(suffix)", app) {
                    guard tapTab(app, "main-tab-tools", english ? "Your cat" : "この子") else { return "Cat tab missing" }
                    let gear = app.buttons["tools-settings-button"]
                    guard reveal(gear, app) else { return "Settings missing" }
                    gear.tap()
                    guard app.navigationBars[english ? "Settings" : "設定"].waitForExistence(timeout: 12),
                          app.buttons["settings-family-notebook"].waitForExistence(timeout: 10)
                    else { return "Settings content missing" }
                    let hierarchy = app.debugDescription
                    XCTAssertFalse(hierarchy.contains("settings-display-units"))
                    XCTAssertFalse(hierarchy.contains(english ? "Display and units" : "表示と単位"))
                    XCTAssertFalse(hierarchy.contains(english ? "App language" : "アプリの言語"))
                    return nil
                }
                app.terminate()
            }

            let vet = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true, english: english, region: region)
            shot("locale_document_\(suffix)", vet) {
                guard tapTab(vet, "main-tab-tools", english ? "Your cat" : "この子") else { return "Cat tab missing" }
                let tool = vet.buttons["tools-vet-open"].firstMatch
                guard tool.waitForExistence(timeout: 15), tool.isHittable else { return "Vet button missing" }
                tool.tap()
                let show = vet.buttons["vet-show"]
                guard show.waitForExistence(timeout: 15), show.isEnabled else { return "Vet preview unavailable" }
                show.tap()
                let preferences = vet.buttons["vet-document-settings"].firstMatch
                guard preferences.waitForExistence(timeout: 15) else { return "Document settings missing" }
                preferences.tap()
                guard vet.navigationBars[english ? "Document settings" : "資料の設定"].waitForExistence(timeout: 15)
                else { return "Document language mismatch" }
                let hierarchy = vet.debugDescription
                for unit in (region == "US" ? ["lb", "°F"] : ["kg", "°C"]) {
                    let expected = english ? "Auto (\(unit))" : "自動（\(unit)）"
                    XCTAssertTrue(hierarchy.contains(expected), "Expected \(expected) in \(suffix)")
                }
                return nil
            }
            vet.terminate()
        }
    }

    @MainActor
    func testUSStoreAlbum() {
        let album = launch(fixture + ["--app-store-screenshot-album", "--store-october-album", "--seasonal-movie-hidden"], english: true)
        shot("locale_en_album", album) {
            let cover = album.buttons["album-prototype-latest"]
            guard tapTab(album, "main-tab-memories", "Albums"),
                  cover.waitForExistence(timeout: 15),
                  waitForAnyFixturePhoto(album, Array(19...24)) else { return "Album cover missing" }
            guard cover.label.contains("10/2026") else { return "Unexpected cover: " + cover.label }
            // The SE tab bar covers the narrow month tiles at the initial offset.
            if reviewSet == "se" {
                let start = album.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
                let end = album.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            return nil
        }
        album.terminate()
    }

    @MainActor
    func testUSDetails() {
        let window = launch(fixture + ["--group-window-screens-fixture", "--group-window-hearts-fixture"], english: true)
        shot("locale_en_received", window) {
            guard openFixtureWindow(window, name: "Family window", tabLabel: "Window") else { return "Window did not open" }
            let photo = window.descendants(matching: .any).matching(identifier: "group-photo-tile-photo").firstMatch
            guard photo.waitForExistence(timeout: 15), reveal(photo, window) else { return "Received photo missing" }
            guard window.buttons["group-window-open-members"].exists else { return "Received photo feed missing" }
            return nil
        }
        window.terminate()
        let family = launch(fixture + ["--app-store-screenshot-cat-care", "--family-report-replies-fixture", "--localized-family-entry"], tools: true, english: true)
        shot("locale_en_family_entry", family) {
            guard tapTab(family, "main-tab-tools", "Your cat") else { return "Your cat missing" }
            guard chooseHomeCat(family, Self.mike) else { return "Cat profile missing" }
            let card = family.descendants(matching: .any)["tools-cat-" + Self.mike].firstMatch
            guard reveal(card, family) else { return "Cat care entry missing" }
            card.tap()
            let row = family.descendants(matching: .any)["cat-care-temperament-row"].firstMatch
            guard reveal(row, family, maximumSwipes: 14) else { return "Family entry missing" }
            row.tap()
            let field = family.descendants(matching: .any)["cat-care-temperament"].firstMatch
            guard field.waitForExistence(timeout: 10),
                  (field.value as? String)?.contains("Milo likes short cuddles") == true else { return "Written family entry missing" }
            return nil
        }
        family.terminate()
        let vet = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true, english: true)
        shot("locale_en_vet", vet) {
            guard tapTab(vet, "main-tab-tools", "Your cat") else { return "Your cat missing" }
            let tool = vet.buttons["tools-vet-open"].firstMatch
            guard tool.waitForExistence(timeout: 15), tool.isHittable else { return "Vet button missing" }
            tool.tap()
            guard vet.buttons["vet-step-noticed"].waitForExistence(timeout: 15) else { return "Vet notes missing" }
            return nil
        }
        vet.terminate()
        let flyer = launch(["--lost-cat-draft-ui-fixture"], environment: [
            "NEKO_LOST_CAT_DRAFT_FIXTURE_KEY": "guest-fixture-review-us-flyer", "NEKO_LOST_CAT_PREPARED_PHOTOS": "1",
            "NEKO_ENGLISH_FLYER_REVIEW": "1"], english: true)
        shot("locale_en_flyer", flyer) {
            let create = flyer.buttons["lost-cat-create-flyer"]
            guard create.waitForExistence(timeout: 15), reveal(create, flyer), create.isEnabled else { return "Flyer draft incomplete" }
            create.tap()
            guard flyer.navigationBars["Preview"].waitForExistence(timeout: 15) else { return "Flyer preview missing" }
            let paper = flyer.segmentedControls.buttons["Flyer"].firstMatch
            guard paper.waitForExistence(timeout: 10) else { return "Flyer segment missing" }
            if !paper.isSelected { paper.tap() }
            let share = flyer.buttons["lost-cat-share-pdf"]
            guard share.waitForExistence(timeout: 10), share.isEnabled else { return "PDF action unavailable" }
            XCTAssertTrue(paper.isSelected)
            XCTAssertTrue(flyer.debugDescription.contains("US Letter"))
            return nil
        }
        flyer.terminate()
        let member = launch(["--membership-offer-ui-fixture", "--membership-settings-section", "--membership-settings-member", "--membership-settings-trial"],
                            environment: ["NEKO_REVIEW_DISPLAY_PRICE": "$4.99"], english: true)
        shot("locale_en_trial", member) {
            member.descendants(matching: .any)["settings-membership-active"].firstMatch.waitForExistence(timeout: 15) ? nil : "Trial header missing"
        }
        member.terminate()
        let save = launch(["--app-records-ui-fixture", "--autosave-state-p01"], english: true)
        shot("locale_en_backup", save) {
            let open = save.buttons["review-backup-entry"]
            guard open.waitForExistence(timeout: 15) else { return "Backup entry missing" }
            open.tap()
            return save.staticTexts["app-record-save-status"].waitForExistence(timeout: 15) ? nil : "Backup status missing"
        }
        save.terminate()
    }

    @MainActor
    func testUSFirstRun() {
        let app = launch(["--us-first-run-preview", "--isolated-app-records"], environment: ["NEKO_RESET_ONBOARDING_FOR_UI_TESTS": "1"], english: true)
        func tap(_ id: String) -> Bool {
            let button = app.buttons[id].firstMatch
            // A row below the SE viewport can be absent from a lazy Settings list until it scrolls.
            _ = button.waitForExistence(timeout: 2)
            guard reveal(button, app, maximumSwipes: 15) else {
                XCTFail("Could not reach " + id); return false
            }
            button.tap()
            return true
        }
        guard tap("onboarding-purpose-start"), tap("onboarding-photo-permission-skip") else { return }
        XCTAssertTrue(tapTab(app, "main-tab-photos", "Photos"))
        XCTAssertTrue(tapTab(app, "main-tab-tools", "Your cat"))
        guard tap("tools-settings-button") else { return }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        guard tap("settings-guide"), tap("settings-widget-placement-guide") else { return }
        XCTAssertTrue(app.descendants(matching: .any)["widget-placement-steps"].firstMatch.waitForExistence(timeout: 10))
        back(app); back(app); back(app)
        XCTAssertTrue(tapTab(app, "main-tab-windows", "Window"))
        XCTAssertTrue(tapTab(app, "main-tab-tools", "Your cat"))
        guard tap("tools-settings-button") else { return }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        // No family, pending invitation or recovery on this fresh account.
        XCTAssertFalse(app.buttons["settings-family-notebook"].exists)
        guard tap("settings-membership-offer") else { return }
        XCTAssertTrue(app.staticTexts["membership-offer-heading"].waitForExistence(timeout: 12))
        let close = app.buttons["membership-offer-close"].firstMatch
        if close.exists { close.tap() } else { app.swipeDown() }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        app.terminate()

        // Separately verify entry, dismissal and return for an existing family.
        let joined = launch(fixture + ["--family-report-replies-fixture", "--localized-family-entry"], tools: true, english: true)
        defer { joined.terminate() }
        XCTAssertTrue(tapTab(joined, "main-tab-tools", "Your cat"))
        let gear = joined.buttons["tools-settings-button"]
        guard reveal(gear, joined) else { return XCTFail("Missing settings after joining") }
        gear.tap()
        let notebook = joined.buttons["settings-family-notebook"]
        guard reveal(notebook, joined, maximumSwipes: 14) else { return XCTFail("Missing joined Family Notebook") }
        notebook.tap()
        let closeNotebook = joined.navigationBars["Family Notebook"].buttons["Close"].firstMatch
        guard closeNotebook.waitForExistence(timeout: 10) else { return XCTFail("Missing Family Notebook close button") }
        closeNotebook.tap()
        XCTAssertTrue(joined.navigationBars["Settings"].waitForExistence(timeout: 10))
    }

    // MARK: - 写真

    @MainActor
    func test01Photos() {
        let app = launch(fixture + ["--group-window-screens-fixture"])
        let grid = app.descendants(matching: .any)["photo-hub-detected-grid"]
        shot("01_photos_top", app) {
            guard tapTab(app, "main-tab-photos", "Photos") else { return "photos tab not found" }
            tapIfPresent(app.buttons["photos-section-all"])
            guard grid.waitForExistence(timeout: 20) else { return "photo grid did not appear" }
            guard waitForFixturePhotos(app, [1, 2, 3]) else { return "fixture photos did not appear" }
            let shelf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "photos-theme-")).firstMatch
            guard shelf.waitForExistence(timeout: 20) else { return "photo theme shelf did not appear" }
            return nil
        }
        shot("01_photos_scrolled", app) {
            guard grid.exists else { return "photo grid not shown" }
            app.swipeUp(); app.swipeUp()
            return nil
        }
        for _ in 0..<3 { app.swipeDown() }
        let first = app.buttons["photo-hub-photo-app-store-screenshot-fixture-1"]
        let memo = app.buttons["photo-memory-note-open"]
        shot("02_photo_detail", app) {
            guard reveal(first, app) else { return "first fixture photo not hittable" }
            first.tap()
            guard memo.waitForExistence(timeout: 15) else { return "photo screen did not open" }
            return nil
        }
        shot("03_memo_editor", app) {
            guard memo.exists, memo.isHittable else { return "memo button not on the photo screen" }
            memo.tap()
            guard app.textViews["photo-memory-note-text"].waitForExistence(timeout: 10)
                    || app.navigationBars["Memo"].waitForExistence(timeout: 5) else { return "memo editor did not open" }
            return nil
        }
        app.terminate()
    }

    // MARK: - まど

    @MainActor
    func test02Windows() {
        let app = launch(fixture + ["--group-window-screens-fixture", "--app-store-screenshot-nowa"])
        let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Family window")).firstMatch
        shot("04_windows_list", app) {
            guard tapTab(app, "main-tab-windows", "Window") else { return "windows tab not found" }
            if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) { back(app) }
            guard room.waitForExistence(timeout: 20) else { return "「実家のまど」 card not found" }
            settle(2)
            return nil
        }
        shot("05_window_feed_top", app) {
            guard room.exists else { return "windows list not shown" }
            room.tap()
            guard app.buttons["group-window-open-members"].waitForExistence(timeout: 15) else {
                return "window feed did not open"
            }
            _ = app.images.firstMatch.waitForExistence(timeout: 10)
            settle(2)
            return nil
        }
        shot("05_window_feed_bottom", app) {
            guard app.buttons["group-window-open-members"].exists else { return "window feed not shown" }
            scrollToEnd(app)
            return nil
        }
        // Sending from the window: its photo chooser. (The confirmation step
        // after it reads a real Photos asset, which synthetic photos are not.)
        shot("06_window_send", app) {
            let send = app.buttons["group-window-send-photo"].firstMatch
            for _ in 0..<10 {
                if send.isHittable { break }
                app.swipeDown()
            }
            guard send.waitForExistence(timeout: 10), send.isHittable else { return "「写真を届ける」 not on the feed" }
            send.tap()
            declinePhotosPrompt(timeout: 5)
            let chooser = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ OR identifier == %@",
                "group-window-cat-photo-", "group-window-send-photo-library")).firstMatch
            guard chooser.waitForExistence(timeout: 15) else { return "photo chooser did not open" }
            _ = waitForAnyFixturePhoto(app, Array(1...8))
            settle(1.5)
            return nil
        }
        app.terminate()
    }

    // MARK: - アルバム

    @MainActor
    func testLocalizedBookExport() {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        for (english, region) in [(true, "US"), (true, "JP"), (false, "US")] {
            let app = launch(fixture + ["--app-store-screenshot-album", "-debug.albumPrototype.yearNow.v1", "YES",
                                        "-debug.albumPrototype.opened.v1", "Y\(year)"],
                             environment: ["NEKO_UX_RECOVERY_CASE": "album-shelf"], english: english, region: region)
            defer { app.terminate() }
            guard tapTab(app, "main-tab-memories", english ? "Albums" : "アルバム") else { return XCTFail("Missing albums") }
            let annual = anyIdentifier(app, ["album-prototype-year", "album-latest-year"])
            guard annual.waitForExistence(timeout: 18) else { return XCTFail("Annual book unavailable") }
            if !annual.isHittable { app.swipeUp() }
            annual.tap()
            guard anyIdentifier(app, ["year-book"]).waitForExistence(timeout: 15) else { return XCTFail("Missing reader") }
            settle(1.3)
            if english && region == "US" {
                let edit = app.buttons["Edit photos on this page"].firstMatch
                if !edit.exists || !edit.isHittable { app.swipeLeft(); settle(1.2) }
                guard edit.waitForExistence(timeout: 6), edit.isHittable else { return XCTFail("Missing edit action") }
                edit.tap()
                let cancel = app.navigationBars.buttons["Cancel"].firstMatch
                guard cancel.waitForExistence(timeout: 8) else { return XCTFail("Editor missing") }
                shot("locale_en_year_editor", app) { nil }
                cancel.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
            }
            let export = app.buttons[english ? "Export this book" : "この本を書き出す"].firstMatch
            guard export.waitForExistence(timeout: 6), export.isHittable else { return XCTFail("Missing export action") }
            export.tap()
            let pdf = app.buttons["book-export-pdf"].firstMatch
            guard pdf.waitForExistence(timeout: 8) else { return XCTFail("No PDF option") }
            XCTAssertEqual(pdf.label, english ? "Create a PDF" : "一冊をPDFにする")
            let survey = anyIdentifier(app, ["book-paper-interest"])
            if region == "JP" {
                guard survey.waitForExistence(timeout: 5) else { return XCTFail("Missing Japan survey") }
                if !survey.isHittable { app.swipeUp() }
                survey.tap()
                XCTAssertTrue(app.buttons["paper-answer-lowerPrice"].firstMatch.waitForExistence(timeout: 6))
                shot("locale_en_jp_paper", app) { nil }
            } else {
                XCTAssertFalse(survey.waitForExistence(timeout: 2))
                if english {
                    shot("locale_en_us_export", app) { nil }
                    pdf.tap()
                    guard app.buttons["book-share-pdf"].firstMatch.waitForExistence(timeout: 50) else {
                        return XCTFail("Could not render PDF")
                    }
                    shot("locale_en_pdf_preview", app) { nil }
                } else {
                    shot("locale_ja_us_export", app) { nil }
                }
            }
        }
    }

    @MainActor
    func test03Albums() {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        let app = launch(fixture + ["--app-store-screenshot-album", "-debug.albumPrototype.opened.v1", "Y\(year)"],
                         environment: ["NEKO_UX_RECOVERY_CASE": "album-shelf"], region: "JP")
        let latest = anyIdentifier(app, ["album-prototype-latest", "album-prototype-year"])
        shot("07_album_shelf_plus", app) {
            guard tapTab(app, "main-tab-memories", "Albums") else { return "Albums tab not found" }
            guard app.navigationBars["Albums"].waitForExistence(timeout: 20) else { return "Albums did not appear" }
            guard latest.waitForExistence(timeout: 15) else { return "newest work not on the shelf" }
            _ = waitForAnyFixturePhoto(app, Array(19...24))
            return nil
        }
        // A shelf screenshot can succeed even when the user has no way out.
        let tabs = app.tabBars.buttons
        let photos = tabs["Photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 5) && photos.isHittable)
        photos.tap()
        XCTAssertTrue(app.descendants(matching: .any)["photo-hub-detected-grid"].firstMatch.waitForExistence(timeout: 15))
        tabs["Albums"].tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 15))
        let progress = anyIdentifier(app, ["album-month-progress"])
        shot("07b_album_closed_month", app) {
            let next = anyIdentifier(app, ["album-prototype-this-month"])
            guard next.waitForExistence(timeout: 8) else { return "no closed book on shelf" }
            if !next.isHittable { app.swipeUp() }
            next.tap()
            guard progress.waitForExistence(timeout: 8) else { return "closed book did not open" }
            guard !app.buttons["album-another-photo-idea"].exists, !progress.label.contains("more photos to go") else {
                return "closed book asked for more photos"
            }
            return nil
        }
        if progress.exists { closeTop(app) }
        shot("09_album_work_open", app) {
            guard latest.exists else { return "newest work not on the shelf" }
            latest.tap()
            guard anyIdentifier(app, ["monthly-story", "monthly-book", "year-story", "year-book"])
                    .waitForExistence(timeout: 15) else { return "work did not open" }
            _ = waitForAnyFixturePhoto(app, Array(19...24))
            settle(1.5)
            return nil
        }
        shot("09b_album_print", app) {
            guard anyIdentifier(app, ["monthly-book", "year-book"]).exists else { return "no book to turn" }
            app.swipeLeft()
            settle(1.2)
            return nil
        }
        // The full-screen container can supply its own identifier to the
        // children. Use their spoken names, just as closeTop does.
        let edit = app.buttons["Edit photos on this page"].firstMatch
        func checkPaperIdea(annual: Bool) {
            let export = app.buttons["Export this book"].firstMatch
            guard export.waitForExistence(timeout: 6), export.isHittable else {
                return XCTFail("Missing export button")
            }
            export.tap()
            let pdf = app.buttons["book-export-pdf"].firstMatch
            guard pdf.waitForExistence(timeout: 6) else { return XCTFail("Missing PDF option") }
            XCTAssertTrue(app.buttons["book-export-picture"].firstMatch.exists)
            let paper = anyIdentifier(app, ["book-paper-interest"])
            if annual {
                shot("09y_paper_entry", app) { nil }
                guard paper.waitForExistence(timeout: 4) else { return XCTFail("No annual proposal") }
                if !paper.isHittable { app.swipeUp() }
                paper.tap()
                let choice = app.buttons["paper-answer-lowerPrice"].firstMatch
                let submit = app.buttons["paper-submit"].firstMatch
                let clear = app.buttons["paper-clear-answer"].firstMatch
                let received = anyIdentifier(app, ["paper-received"])
                guard choice.waitForExistence(timeout: 5) else { return XCTFail("No paper choices") }
                XCTAssertFalse(app.buttons["paper-share-answer"].firstMatch.exists)
                XCTAssertTrue(submit.exists && !submit.isEnabled)
                shot("09z_paper_offer", app) { nil }
                if !choice.isHittable { app.swipeUp() }
                choice.tap()
                if !clear.isHittable { app.swipeUp() }
                XCTAssertTrue(submit.isEnabled)
                XCTAssertFalse(received.exists)
                // Check draft restoration. This debug fixture never contacts the Worker.
                app.navigationBars.buttons.firstMatch.tap()
                guard paper.waitForExistence(timeout: 5) else { return XCTFail("Did not return to export") }
                paper.tap()
                guard choice.waitForExistence(timeout: 5) else { return XCTFail("Did not reopen idea") }
                XCTAssertTrue(choice.isSelected)
                if !clear.isHittable { app.swipeUp() }
                guard clear.waitForExistence(timeout: 5) else { return XCTFail("No saved answer") }
                clear.tap()
                XCTAssertFalse(submit.isEnabled)
                if !choice.isHittable { app.swipeDown() }
                choice.tap()
                if !submit.isHittable { app.swipeUp() }
                submit.tap()
                XCTAssertTrue(received.waitForExistence(timeout: 5))
                XCTAssertFalse(submit.exists)
                shot("09z_paper_saved", app) { nil }
                app.navigationBars.buttons.firstMatch.tap()
                guard paper.waitForExistence(timeout: 5) else { return XCTFail("Missing survey entry") }
                paper.tap()
                XCTAssertTrue(received.waitForExistence(timeout: 5))
                XCTAssertFalse(choice.exists)
                app.navigationBars.buttons.firstMatch.tap()
            } else {
                XCTAssertFalse(paper.exists)
            }
            let close = app.navigationBars.buttons["Close"].firstMatch
            guard close.waitForExistence(timeout: 5) else { return XCTFail("No close button") }
            close.tap()
            XCTAssertTrue(pdf.waitForNonExistence(timeout: 5))
        }
        let save = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "book-save-prints", "Done")).firstMatch
        let other = app.buttons.matching(identifier: "book-other-print").firstMatch
        if anyIdentifier(app, ["year-book"]).exists {
            checkPaperIdea(annual: true)
            guard edit.waitForExistence(timeout: 6), edit.isHittable else {
                return XCTFail("Year edit missing. \(app.buttons.allElementsBoundByIndex.map(\.label))")
            }
            edit.tap()
            guard save.waitForExistence(timeout: 8) else { return XCTFail("Missing year editor") }
            shot("09h_album_year_editor", app) { nil }
            if other.exists && other.isHittable {
                other.tap()
                let position = app.buttons["book-month-position"].firstMatch
                let canMove = position.exists && position.isHittable
                if canMove {
                    position.tap()
                    let second = app.buttons["Position 2"].firstMatch
                    guard second.waitForExistence(timeout: 6) else { return XCTFail("No month destinations") }
                    second.tap()
                    settle(0.6)
                }
                XCTAssertTrue(save.isEnabled)
                save.tap()
                XCTAssertTrue(save.waitForNonExistence(timeout: 6))
                shot("09i_album_year_edited", app) { nil }
                if canMove {
                    edit.tap()
                    XCTAssertTrue(position.waitForExistence(timeout: 8))
                    XCTAssertEqual(position.value as? String, "Position 2")
                    app.navigationBars.buttons["Cancel"].firstMatch.tap()
                    XCTAssertTrue(save.waitForNonExistence(timeout: 6))
                }
            } else {
                app.navigationBars.buttons["Cancel"].firstMatch.tap()
                XCTAssertTrue(save.waitForNonExistence(timeout: 6))
            }
        }
        closeTop(app)
        XCTAssertTrue(photos.waitForExistence(timeout: 5) && photos.isHittable, "Cannot leave the shelf after closing the book")
        // Six delivered months in this fixture. The oldest must be reachable
        // by scrolling the shelf alone, including across a year boundary.
        let calendar = Calendar(identifier: .gregorian)
        let oldest = calendar.date(byAdding: .month, value: -6, to: Date())!
        let target = String(format: "shelf-%04d-%02d", calendar.component(.year, from: oldest),
                            calendar.component(.month, from: oldest))
        let olderBook = app.buttons[target]
        shot("07c_album_scrolled", app) {
            let shelf = app.scrollViews["album-month-shelf"]
            guard shelf.waitForExistence(timeout: 8) else { return "monthly shelf missing" }
            if !shelf.isHittable { app.swipeUp() }
            for _ in 0..<3 {
                if olderBook.isHittable { break }
                shelf.swipeLeft()
                settle(0.7)
            }
            return olderBook.isHittable ? nil : "could not reach the sixth delivered book"
        }
        XCTAssertTrue(photos.isHittable, "Cannot leave the shelf after horizontal scrolling")
        shot("09b2_album_month_cover", app) {
            guard olderBook.isHittable else { return "older book missing" }
            olderBook.tap()
            guard anyIdentifier(app, ["monthly-book"]).waitForExistence(timeout: 12) else { return "no monthly reader" }
            settle(1.2)
            return nil
        }
        shot("09c_album_month_print", app) {
            guard anyIdentifier(app, ["monthly-book"]).exists else { return "monthly reader missing" }
            app.swipeLeft()
            settle(1.2)
            return nil
        }
        shot("09d_album_pair", app) {
            guard anyIdentifier(app, ["monthly-book"]).exists else { return "monthly reader missing" }
            for _ in 0..<2 { app.swipeLeft(); settle(1.2) }
            return nil
        }
        guard edit.waitForExistence(timeout: 5), edit.isHittable else {
            return XCTFail("Month edit missing. \(app.buttons.allElementsBoundByIndex.map(\.label))")
        }
        edit.tap()
        guard save.waitForExistence(timeout: 8) else { return XCTFail("Missing month editor") }
        shot("09e_album_editor", app) { nil }
        guard other.waitForExistence(timeout: 5) else {
            return XCTFail("Missing photo choices. \(app.buttons.allElementsBoundByIndex.map(\.label))")
        }
        other.tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 6))
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        shot("09f_album_edited", app) { nil }
        checkPaperIdea(annual: false)
        closeTop(app)
        guard olderBook.waitForExistence(timeout: 8), olderBook.isHittable else { return XCTFail("Lost the book on the shelf") }
        olderBook.tap()
        guard anyIdentifier(app, ["monthly-book"]).waitForExistence(timeout: 12) else { return XCTFail("Reader did not reopen") }
        settle(1.2)
        for _ in 0..<3 { app.swipeLeft(); settle(1.2) }
        shot("09g_album_reopened", app) { nil }
        edit.tap()
        let reset = app.buttons["Restore automatic picks for this month"].firstMatch
        guard reset.waitForExistence(timeout: 5), reveal(reset, app) else { return XCTFail("The saved edit was lost") }
        reset.tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 6))
        shot("09j_album_reset", app) { nil }
        app.terminate()

        // Non-member: the membership-access fixture pushes the same screens
        // with an inactive membership.
        let member = launch(["--membership-access-ui-fixture", "--photo-window-ui-fixture",
                             "--app-store-screenshot-album", "-debug.albumPrototype.opened.v1", "Y\(year)"],
                            environment: ["NEKO_UX_RECOVERY_CASE": "album-shelf"], region: "JP")
        let memberLatest = anyIdentifier(member, ["album-prototype-latest", "album-prototype-year"])
        shot("08_album_nonmember", member) {
            let tools = member.buttons["membership-tools"]
            guard tools.waitForExistence(timeout: 15) else { return "membership fixture did not start" }
            tools.tap()
            guard tapTab(member, "main-tab-memories", "Albums") else { return "Albums tab not found" }
            guard memberLatest.waitForExistence(timeout: 15) else { return "newest work not on the shelf" }
            _ = waitForAnyFixturePhoto(member, Array(19...24))
            return nil
        }
        // Extra: what a non-member meets when opening the work.
        shot("08b_album_nonmember_work_gate", member) {
            guard memberLatest.exists else { return "newest work not on the shelf" }
            memberLatest.tap()
            // A parent SwiftUI accessibility identifier can replace the button's
            // identifier. Both labels below only occur with the inside page up.
            let firstPage = member.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@ OR label BEGINSWITH %@", "Back to the cover", "First page,")
            ).firstMatch
            guard firstPage.waitForExistence(timeout: 20) else {
                return "did not reach the first sample page"
            }
            settle(2)
            return nil
        }
        member.terminate()
    }

    // MARK: - この子: the page, この子のこと・病院

    @MainActor
    func test04ToolsCatCareAndVet() {
        // 11/14: the first cat's 「これからのこと」 has all four rows filled
        // (birthday, a vaccination due soon, a vet memo with its next visit,
        // a weight); the second cat has nothing written, so its card is
        // 「この子のこと」 alone (11/14: no 未設定・未記入・なし on the page).
        let app = launch(fixture + ["--app-store-screenshot-cat-care", "--cat-home-care-fixture"], tools: true)
        shot("10_cat_home", app) {
            guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            guard chooseHomeCat(app, Self.mike) else { return "cat page on この子 not found" }
            guard app.buttons["tools-care-open"].waitForExistence(timeout: 15) else { return "tool buttons did not appear" }
            guard app.descendants(matching: .any)["cat-home-care-vet"].firstMatch.waitForExistence(timeout: 10) else {
                return "「これからのこと」 did not appear"
            }
            settle(2)
            return nil
        }
        shot("10b_cat_home_second_cat", app) {
            guard chooseHomeCat(app, Self.sora) else { return "second cat page not reached" }
            guard app.descendants(matching: .any)["tools-cat-" + Self.sora].firstMatch.waitForExistence(timeout: 10) else {
                return "second cat's page did not appear"
            }
            settle(2)
            return nil
        }
        let catCard = app.descendants(matching: .any)["tools-cat-" + Self.mike].firstMatch
        let catPage = anyIdentifier(app, ["cat-profile-rename", "cat-care-part-basics"])
        // 11/22: 家族の手帳 is the last row of the cat's card on この子 (it was
        // a button in the bar of 「この子のこと」).
        shot("27_family_notebook", app) {
            _ = chooseHomeCat(app, Self.mike)
            let family = app.descendants(matching: .any)["cat-home-care-family-notebook"].firstMatch
            guard family.waitForExistence(timeout: 10), reveal(family, app) else { return "family notebook entry not shown" }
            family.tap()
            guard app.navigationBars["Family Notebook"].waitForExistence(timeout: 10) else { return "family notebook did not open" }
            settle(1)
            return nil
        }
        if app.navigationBars["Family Notebook"].exists { closeTop(app) }
        shot("11_cat_care_top", app) {
            _ = chooseHomeCat(app, Self.mike)
            guard catCard.waitForExistence(timeout: 10), reveal(catCard, app) else { return "「この子のこと」 card not found" }
            catCard.tap()
            guard catPage.waitForExistence(timeout: 15) else { return "「この子のこと」 did not open" }
            settle(1)
            return nil
        }
        shot("11_cat_care_bottom", app) {
            guard catPage.exists else { return "「この子のこと」 not shown" }
            // 11/12 (round 2): deleting moved to 「…」; 家の情報 is the last part.
            scrollToEnd(app, until: app.descendants(matching: .any)["cat-care-vet-status"].firstMatch, maximumSwipes: 16)
            return nil
        }
        shot("11b_cat_care_text_page", app) {
            let row = app.descendants(matching: .any)["cat-care-temperament-row"].firstMatch
            guard reveal(row, app, maximumSwipes: 14) else { return "「接し方」 row not found" }
            row.tap()
            guard app.navigationBars["What helps and what to avoid"].waitForExistence(timeout: 10) else { return "text page did not open" }
            settle(1.5)
            return nil
        }
        app.terminate()

        let vet = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true)
        let noticed = vet.buttons["vet-step-noticed"]
        shot("12_vet_top", vet) {
            guard openTool(vet, "tools-vet-open") else { return "病院 button not found" }
            guard noticed.waitForExistence(timeout: 15) else { return "病院 did not open" }
            settle(1)
            return nil
        }
        shot("12_vet_bottom", vet) {
            guard noticed.exists else { return "病院 not shown" }
            scrollToEnd(vet, until: vet.descendants(matching: .any)["vet-cat-care-fields-folded"].firstMatch)
            return nil
        }
        for _ in 0..<8 where !noticed.isHittable { vet.swipeDown() }
        let page = vet.navigationBars["What you noticed at home"]
        shot("12b_vet_row_page", vet) {
            guard reveal(noticed, vet) else { return "「家で気付いたこと」 row not hittable" }
            noticed.tap()
            guard page.waitForExistence(timeout: 10) else { return "row page did not open" }
            let field = vet.descendants(matching: .any)["vet-observations"].firstMatch
            if field.waitForExistence(timeout: 5) {
                field.tap()
                field.typeText("Sometimes she leaves a little food.")
                closeKeyboard(vet)
            }
            settle(1)
            return nil
        }
        if page.exists { page.buttons.element(boundBy: 0).tap(); _ = page.waitForNonExistence(timeout: 5) }
        shot("13_vet_read", vet) {
            let show = vet.buttons["vet-show"]
            guard show.waitForExistence(timeout: 10) else { return "「先生に見せる」 not found" }
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: show)
            guard XCTWaiter.wait(for: [enabled], timeout: 15) == .completed else { return "「先生に見せる」 stayed disabled" }
            show.tap()
            guard vet.descendants(matching: .any)["vet-reading"].firstMatch.waitForExistence(timeout: 15)
                    || vet.navigationBars["Vet notes"].waitForExistence(timeout: 5) else { return "reading view did not open" }
            settle(1.5)
            return nil
        }
        vet.terminate()

        // No cat yet: のわ, the sentence, 「この子を追加」 and the two household tools.
        let empty = launch(fixture)
        shot("10c_cat_home_no_cat", empty) {
            guard tapTab(empty, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            guard empty.buttons["cat-home-add"].waitForExistence(timeout: 15) else { return "no-cat page did not appear" }
            settle(1)
            return nil
        }
        empty.terminate()

        // Cats without a key photo: the neutral photo area with the name.
        let plain = launch(fixture + ["--app-store-screenshot-cat-care"],
                           environment: ["NEKO_CAT_HOME_NO_PHOTO": "1"], tools: true)
        shot("10d_cat_home_no_photo", plain) {
            guard tapTab(plain, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            guard chooseHomeCat(plain, Self.mike) else { return "cat page on この子 not found" }
            guard plain.buttons["tools-care-open"].waitForExistence(timeout: 15) else { return "tool buttons did not appear" }
            settle(1)
            return nil
        }
        plain.terminate()
    }

    // MARK: - この子: 迷子・預けるとき

    @MainActor
    func test05ToolsLostAndCare() {
        let app = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true)
        let guide = anyIdentifier(app, ["lost-cat-row-guide", "lost-cat-row-photo"])
        shot("14_lost_top", app) {
            guard openTool(app, "tools-lost-cat-open") else { return "迷子 button not found" }
            guard guide.waitForExistence(timeout: 15) else { return "迷子 did not open" }
            settle(1)
            return nil
        }
        shot("14_lost_bottom", app) {
            guard guide.exists else { return "迷子 not shown" }
            scrollToEnd(app, until: app.buttons["lost-cat-row-advice"])
            return nil
        }
        app.terminate()

        let care = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true)
        let preview = care.buttons["care-preview-open"]
        shot("16_care_top", care) {
            guard openTool(care, "tools-care-open") else { return "預けるとき button not found" }
            guard preview.waitForExistence(timeout: 15) else { return "預けるとき did not open" }
            settle(1)
            return nil
        }
        shot("16_care_bottom", care) {
            guard preview.exists else { return "預けるとき not shown" }
            scrollToEnd(care, until: care.descendants(matching: .any)["care-cat-care-fields-folded"].firstMatch)
            return nil
        }
        shot("17_care_done", care) {
            guard preview.exists else { return "預けるとき not shown" }
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: preview)
            guard XCTWaiter.wait(for: [enabled], timeout: 10) == .completed else { return "「できあがり」 button disabled" }
            preview.tap()
            guard care.navigationBars["Preview"].waitForExistence(timeout: 15) else { return "できあがり did not open" }
            settle(2)
            return nil
        }
        care.terminate()
    }

    // MARK: - この子: 避難・見せる

    @MainActor
    func test06ToolsEvacuationAndShowcase() {
        let app = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true)
        let now = app.buttons["evacuation-now-open"]
        shot("18_evac_top", app) {
            guard openTool(app, "tools-evacuation-open") else { return "避難 button not found" }
            guard now.waitForExistence(timeout: 15) else { return "避難 did not open" }
            settle(1)
            return nil
        }
        shot("18_evac_bottom", app) {
            guard now.exists else { return "避難 not shown" }
            scrollToEnd(app, until: app.descendants(matching: .any)["evacuation-notices-toggle"].firstMatch)
            return nil
        }
        for _ in 0..<8 where !now.isHittable { app.swipeDown() }
        shot("19_evac_now", app) {
            guard reveal(now, app) else { return "「いま避難する」 not hittable" }
            now.tap()
            guard app.navigationBars["Evacuate now"].waitForExistence(timeout: 10) else { return "いま避難する did not open" }
            settle(1)
            return nil
        }
        // 11/22: the one checklist is on 「いま避難する」 (the 「持ち出すもの」
        // page is gone); its lower part, with editing the list, is shot here.
        shot("20_evac_packing", app) {
            guard app.navigationBars["Evacuate now"].exists else { return "いま避難する not shown" }
            let edit = app.buttons["evacuation-supplies-edit"]
            guard reveal(edit, app) else { return "「リストと置き場所を編集」 not hittable" }
            settle(1)
            return nil
        }
        back(app)
        shot("21_evac_memo", app) {
            let cats = app.buttons["evacuation-cats-open"]
            guard reveal(cats, app) else { return "「この子のこと」 not hittable" }
            cats.tap()
            let open = app.buttons["evacuation-preview-open"]
            guard open.waitForExistence(timeout: 15) else { return "この子のこと did not open" }
            guard reveal(open, app), open.isEnabled else { return "「避難メモ」 button not usable" }
            open.tap()
            let memo = app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS %@ OR label CONTAINS %@",
                                                               "Evacuation notes", "Evacuation notes")).firstMatch
            guard memo.waitForExistence(timeout: 15)
                    || app.descendants(matching: .any)["evacuation-share-preview"].firstMatch.waitForExistence(timeout: 5) else {
                return "避難メモ did not open"
            }
            settle(1.5)
            return nil
        }
        app.terminate()

        let showcase = launch(fixture, tools: true)
        shot("22_showcase", showcase) {
            guard openTool(showcase, "tools-showcase-open", cat: nil) else { return "見せる button not found" }
            guard anyIdentifier(showcase, ["showcase-gallery", "showcase-back"]).waitForExistence(timeout: 15) else {
                return "showcase did not open"
            }
            _ = waitForAnyFixturePhoto(showcase, Array(1...8))
            settle(1.5)
            return nil
        }
        showcase.terminate()
    }

    // MARK: - 迷子のチラシ (prepared draft with synthetic photos)

    @MainActor
    func test07LostFlyer() {
        let app = launch(["--lost-cat-draft-ui-fixture"], environment: [
            "NEKO_LOST_CAT_DRAFT_FIXTURE_KEY": "guest-fixture-review-screenshots",
            "NEKO_LOST_CAT_PREPARED_PHOTOS": "1",
        ])
        let photoRow = app.buttons["lost-cat-row-photo"]
        shot("14b_lost_photo_page", app) {
            guard photoRow.waitForExistence(timeout: 20) else { return "lost-cat draft did not open" }
            photoRow.tap()
            guard app.navigationBars["Photos"].waitForExistence(timeout: 10) else { return "photo page did not open" }
            settle(1.5)
            return nil
        }
        if app.navigationBars["Photos"].exists { back(app) }
        shot("15_lost_preview", app) {
            let make = app.buttons["Create flyer"]
            guard make.waitForExistence(timeout: 10) else { return "「チラシを作る」 not found" }
            _ = reveal(make, app)
            guard make.isEnabled else { return "「チラシを作る」 disabled (draft incomplete)" }
            make.tap()
            guard app.navigationBars["Preview"].waitForExistence(timeout: 20) else { return "できあがり did not open" }
            settle(2.5)
            return nil
        }
        app.terminate()
    }

    // MARK: - Plus

    @MainActor
    func test08PlusOffer() {
        func openOffer(_ arguments: [String], entry: String) -> XCUIApplication {
            let app = launch(["--membership-offer-ui-fixture", "--seasonal-movie-hidden"] + arguments)
            let open = app.buttons[entry]
            if open.waitForExistence(timeout: 15), reveal(open, app) { open.tap() }
            return app
        }
        var app = openOffer([], entry: "membership-preview-open")
        let heading = app.staticTexts["membership-offer-heading"]
        shot("23_plus_offer_top", app) {
            guard heading.waitForExistence(timeout: 15)
                    || app.buttons["membership-offer-purchase"].waitForExistence(timeout: 5) else {
                return "Plus offer did not open"
            }
            settle(1.5)
            return nil
        }
        shot("23_plus_offer_bottom", app) {
            guard app.buttons["membership-offer-purchase"].exists || heading.exists else { return "Plus offer not shown" }
            scrollToEnd(app, until: app.descendants(matching: .any)["membership-offer-privacy"].firstMatch)
            return nil
        }
        app.terminate()

        app = openOffer([], entry: "membership-preview-open-monthly-summary")
        shot("23b_plus_offer_from_work", app) {
            guard app.buttons["membership-offer-purchase"].waitForExistence(timeout: 15) else {
                return "Plus offer (from a work) did not open"
            }
            settle(1.5)
            return nil
        }
        app.terminate()

        app = openOffer([], entry: "membership-preview-open-onboarding")
        shot("23c_plus_offer_onboarding", app) {
            guard app.buttons["membership-offer-purchase"].waitForExistence(timeout: 15) else {
                return "Plus offer (first run) did not open"
            }
            settle(1.5)
            guard app.buttons["membership-offer-stays-free"].isHittable,
                  app.buttons["membership-offer-stays-free"].label == "Not now",
                  app.staticTexts["membership-offer-price"].isHittable,
                  app.staticTexts["membership-offer-renewal"].isHittable else { return "free exit or billing not in view" }
            return nil
        }
        let free = app.buttons["membership-offer-stays-free"]
        if free.isHittable {
            free.tap()
            let result = app.staticTexts["membership-preview-result"]
            XCTAssertTrue(result.waitForExistence(timeout: 5) && result.label.contains("Canceled."))
        }
        app.terminate()

        app = openOffer(["--membership-offer-no-trial"], entry: "membership-preview-open-monthly-summary")
        shot("23d_plus_book_no_trial", app) {
            let button = app.buttons["membership-offer-purchase"]
            guard button.waitForExistence(timeout: 15) else { return "book offer did not open" }
            settle(1)
            guard button.label == "Start Plus",
                  app.staticTexts["membership-offer-heading"].label == "Read the whole book",
                  app.staticTexts["membership-offer-price"].label == "$4.99 per month until you cancel" else {
                return "ineligible offer must not promise a trial"
            }
            return nil
        }
        app.terminate()

        app = openOffer(["--membership-offer-load-fails-once"], entry: "membership-preview-open")
        shot("91_error_plus_product_unavailable", app) {
            guard app.buttons["membership-offer-reload"].waitForExistence(timeout: 15) else {
                return "price-unavailable state did not appear"
            }
            settle(1)
            return nil
        }
        app.terminate()
    }

    // MARK: - 設定

    @MainActor
    func test09Settings() {
        let app = launch(fixture, tools: true)
        let title = app.navigationBars["Settings"]
        shot("24_settings_top", app) {
            guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            let button = app.buttons["tools-settings-button"]
            guard button.waitForExistence(timeout: 15) else { return "settings button not found" }
            button.tap()
            guard title.waitForExistence(timeout: 10) else { return "settings did not open" }
            settle(1)
            return nil
        }
        shot("24_settings_bottom", app) {
            guard title.exists else { return "settings not shown" }
            scrollToEnd(app, until: anyIdentifier(app, ["settings-app-version", "settings-account-deletion"]), maximumSwipes: 14)
            return nil
        }
        shot("25_settings_photos", app) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo settings")).firstMatch
            guard reveal(row, app, maximumSwipes: 14) else { return "「写真の表示と整理」 row not found" }
            row.tap()
            guard app.navigationBars["Photo settings"].waitForExistence(timeout: 10) else { return "photo settings did not open" }
            settle(1)
            return nil
        }
        if app.navigationBars["Photo settings"].exists { back(app) }
        let guide = app.buttons["settings-widget-placement-guide"]
        let guidePage = app.buttons["settings-guide"]
        let steps = app.descendants(matching: .any)["widget-placement-steps"].firstMatch
        shot("29_widget_guide_1", app) {
            // 11/24: 設定 → 使い方 → ウィジェットの置き方.
            guard reveal(guidePage, app, maximumSwipes: 14) else { return "使い方 row not found" }
            guidePage.tap()
            guard guide.waitForExistence(timeout: 10) else { return "widget guide row not found" }
            guide.tap()
            guard steps.waitForExistence(timeout: 15) else { return "widget guide did not open" }
            settle(1.5)
            return nil
        }
        for page in 2...5 {
            shot("29_widget_guide_\(page)", app) {
                guard steps.exists else { return "widget guide not shown" }
                if steps.exists { steps.swipeLeft() } else { app.swipeLeft() }
                settle(1.5)
                return nil
            }
        }
        app.terminate()

        let records = launch(["--app-records-ui-fixture"])
        shot("26_autosave", records) {
            let open = records.buttons["review-backup-entry"]
            guard open.waitForExistence(timeout: 15) else { return "app-records fixture did not start" }
            open.tap()
            guard anyIdentifier(records, ["app-record-enable", "app-record-save-status"]).waitForExistence(timeout: 15) else {
                return "保存・復元 did not open"
            }
            settle(1)
            return nil
        }
        records.terminate()
    }

    // MARK: - 初回起動

    @MainActor
    func test12Onboarding() {
        // Exercise a fresh opt-out before presenting or interrupting a system
        // sheet. A button behind an alert is not a usable Photos destination.
        func skipToPhotos(_ app: XCUIApplication) -> String? {
            let skip = app.buttons["onboarding-purpose-skip"]
            guard skip.waitForExistence(timeout: 20), skip.isHittable else { return "welcome skip unavailable" }
            skip.tap()
            let entry = app.buttons["home-photo-permission"]
            guard entry.waitForExistence(timeout: 15),
                  !app.buttons["onboarding-photo-permission-allow"].exists,
                  !app.buttons["initial-scan-widget-guide"].exists else { return "skip did not lead to Photos" }
            settle(1.6)
            guard !app.alerts.firstMatch.exists, entry.isHittable, entry.isEnabled else {
                return "Photos blocked after skipping"
            }
            return nil
        }
        XCUIApplication().resetAuthorizationStatus(for: .photos)
        let fresh = launch([], environment: ["NEKO_RESET_ONBOARDING_FOR_UI_TESTS": "1"])
        shot("28c_onboarding_later", fresh) {
            let problem = skipToPhotos(fresh)
            if let problem { XCTFail("fresh launch: \(problem)") }
            return problem
        }
        fresh.terminate()

        // Pages one and two are the real first launch (no fixture root).
        // Earlier tests may have declined Photos; page two needs it undecided.
        XCUIApplication().resetAuthorizationStatus(for: .photos)
        let app = launch([], environment: ["NEKO_RESET_ONBOARDING_FOR_UI_TESTS": "1"])
        let start = app.buttons["onboarding-purpose-start"]
        shot("28_onboarding_1", app) {
            guard start.waitForExistence(timeout: 25) else { return "first onboarding page did not appear" }
            settle(1)
            return nil
        }
        // Extra: the real page two, where iOS asks for Photos at once.
        shot("28_onboarding_2b_photos_prompt", app) {
            guard start.exists else { return "first onboarding page not shown" }
            start.tap()
            let allow = app.buttons["onboarding-photo-permission-allow"]
            guard allow.waitForExistence(timeout: 15) else { return "Photos permission page did not appear" }
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: allow)
            _ = XCTWaiter.wait(for: [ready], timeout: 15)
            settle(1)
            return nil
        }
        app.terminate()

        // The scan pages use the onboarding fixture with synthetic results.
        func scan(_ scenario: String) -> XCUIApplication {
            // Match the App Store candidate’s Plus rows, including for the selected photo.
            launch(["--app-store-screenshot-fixture", "--seasonal-movie-hidden"],
                   environment: ["NEKO_MAINLINE_ACCEPTANCE_CASE": scenario])
        }
        let permission = scan("skip")
        shot("28_onboarding_2", permission) {
            guard anyIdentifier(permission, ["onboarding-photo-permission-skip", "onboarding-photo-permission-allow"])
                    .waitForExistence(timeout: 20) else { return "Photos permission page did not appear" }
            settle(1)
            guard !permission.staticTexts["mainline-action-request"].exists else {
                return "resuming an undecided permission page triggered a request"
            }
            return nil
        }
        permission.terminate()

        let found = scan("three")
        shot("28_onboarding_3_scan_found", found) {
            guard found.buttons["initial-scan-continue"].waitForExistence(timeout: 20) else { return "scan page did not appear" }
            _ = found.staticTexts["mainline-loaded-4"].waitForExistence(timeout: 15)
            settle(1)
            return nil
        }
        shot("28b_widget_sample_selected", found) {
            let grid = found.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "initial-scan-photo-"))
            guard grid.firstMatch.isHittable, !found.buttons["initial-sample-back"].exists else {
                return "expected an unselected photo grid"
            }
            grid.element(boundBy: 1).tap()
            let chosen = found.buttons.matching(identifier: "initial-widget-sample-photo").element(boundBy: 1)
            guard chosen.waitForExistence(timeout: 5), chosen.isSelected else {
                return "one tap on the grid did not select that photo in the sample"
            }
            settle(1)
            guard found.buttons["initial-sample-back"].isHittable, found.buttons["initial-sample-open"].isHittable,
                  found.buttons["initial-scan-widget-guide"].isHittable, found.buttons["initial-sample-book"].isHittable else {
                return "a sample action became unreachable"
            }
            return nil
        }
        func openSample(_ app: XCUIApplication, trial: Bool) -> String? {
            let sample = app.buttons["initial-sample-book"]
            guard sample.waitForExistence(timeout: 6), sample.isHittable else { return "missing album action" }
            sample.tap()
            let purchase = app.buttons["membership-offer-purchase"]
            let price = app.staticTexts["membership-offer-price"]
            let exit = app.buttons["membership-offer-stays-free"]
            guard price.waitForExistence(timeout: 10), exit.isHittable, exit.isEnabled, purchase.isHittable else {
                return "price, primary action or free exit out of reach"
            }
            let page = app.descendants(matching: .any)["initial-book-sample"].firstMatch
            settle(1)
            XCTAssertEqual(exit.label, "Not now")
            let rows = app.descendants(matching: .any)["membership-offer-values"].firstMatch
            XCTAssertTrue(rows.label.contains("yearly collections"))
            XCTAssertFalse(rows.label.contains("Seasonal movie"))
            guard page.exists, page.label.contains(trial ? "Aug 4" : "Dec 18"), price.label.contains("$4.99"),
                  price.label.contains("until you cancel") else { return "missing personal sample or renewal terms" }
            if trial {
                guard purchase.label.contains("free for 14 days") else { return "eligible trial missing" }
            } else {
                guard !purchase.label.contains("free"), !price.label.contains("Then") else {
                    return "ineligible offer advertised a free trial"
                }
            }
            return nil
        }
        shot("28d_book_trial", found) { openSample(found, trial: true) }
        let free = found.buttons["membership-offer-stays-free"]
        if free.isHittable {
            free.tap()
            XCTAssertTrue(found.buttons["widget-placement-skip"].waitForExistence(timeout: 10))
            XCTAssertFalse(found.buttons["membership-offer-purchase"].exists)
        } else {
            XCTFail("missing free route to the widget guide")
        }
        found.terminate()

        let standard = scan("one")
        shot("28e_book_standard", standard) {
            let tile = standard.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "initial-scan-photo-")).firstMatch
            guard tile.waitForExistence(timeout: 15), !standard.buttons["initial-sample-book"].exists else {
                return "album offer shown without a choice"
            }
            tile.tap()
            return openSample(standard, trial: false)
        }
        standard.terminate()

        let zero = scan("zero")
        shot("28_onboarding_4_scan_zero", zero) {
            guard anyIdentifier(zero, ["onboarding-scan-zero-body", "initial-scan-continue"]).waitForExistence(timeout: 20) else {
                return "zero-cat scan page did not appear"
            }
            settle(1)
            return nil
        }
        zero.terminate()

        let one = scan("one")
        shot("28_onboarding_5_widget_guide", one) {
            let guide = one.buttons["initial-scan-widget-guide"]
            guard guide.waitForExistence(timeout: 20) else { return "widget guide entry not on the scan page" }
            guide.tap()
            guard one.buttons["widget-placement-skip"].waitForExistence(timeout: 15) else { return "widget guide did not open" }
            XCTAssertFalse(one.buttons["membership-offer-purchase"].exists)
            settle(1.5)
            return nil
        }
        one.terminate()

        XCUIApplication().resetAuthorizationStatus(for: .photos)
        let later = launch([], environment: ["NEKO_RESET_ONBOARDING_FOR_UI_TESTS": "1"])
        if let problem = skipToPhotos(later) { XCTFail("after interrupted request: \(problem)") }
        later.terminate()
        checkOnboardingReplay()
    }

    @MainActor
    private func checkOnboardingReplay() {
        let app = launch(fixture + ["--seasonal-movie-hidden"], tools: true)
        if let reason = openSettings(app) { XCTFail(reason); return }
        let guide = app.buttons["settings-guide"]
        guard reveal(guide, app, maximumSwipes: 14) else { XCTFail("missing 使い方"); return }
        guide.tap()
        let replay = app.buttons["settings-onboarding-replay"]
        guard replay.waitForExistence(timeout: 10) else { XCTFail("missing replay"); return }
        shot("28f_settings_replay", app) { nil }
        replay.tap()
        let start = app.buttons["onboarding-purpose-start"]
        guard start.waitForExistence(timeout: 10) else { XCTFail("missing first page"); return }
        start.tap()
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "initial-scan-photo-")).firstMatch
        guard tile.waitForExistence(timeout: 10), tile.isHittable else { XCTFail("missing available photo"); return }
        tile.tap()
        let book = app.buttons["initial-sample-book"]
        guard book.waitForExistence(timeout: 10) else { XCTFail("missing preview"); return }
        book.tap()
        let exit = app.buttons["membership-offer-stays-free"]
        guard exit.waitForExistence(timeout: 10) else { XCTFail("missing exit"); return }
        XCTAssertTrue(app.staticTexts["onboarding-read-only"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["initial-book-sample"].firstMatch.exists)
        XCTAssertFalse(app.buttons["membership-offer-purchase"].exists)
        XCTAssertFalse(app.buttons["membership-offer-restore"].exists)
        shot("28g_replay_book", app) { nil }
        exit.tap()
        let skip = app.buttons["widget-placement-skip"]
        guard skip.waitForExistence(timeout: 10) else { XCTFail("missing widget guide"); return }
        skip.tap()
        guard replay.waitForExistence(timeout: 10) else { XCTFail("did not return to settings"); return }
        replay.tap()
        let close = app.buttons["onboarding-purpose-skip"]
        guard close.waitForExistence(timeout: 10) else { XCTFail("did not reset replay"); return }
        close.tap()
        XCTAssertTrue(replay.waitForExistence(timeout: 10))
    }

    // MARK: - Where things go wrong

    @MainActor
    func test13ValidationError() {
        let app = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true)
        let noticed = app.buttons["vet-step-noticed"]
        let page = app.navigationBars["What you noticed at home"]
        shot("90_error_vet_field_page", app) {
            guard openTool(app, "tools-vet-open") else { return "病院 button not found" }
            guard noticed.waitForExistence(timeout: 15), reveal(noticed, app) else { return "病院 did not open" }
            noticed.tap()
            guard page.waitForExistence(timeout: 10) else { return "row page did not open" }
            let field = app.descendants(matching: .any)["vet-observations"].firstMatch
            guard field.waitForExistence(timeout: 5) else { return "field not found" }
            field.tap()
            // 502 characters: over the 500-character limit of this field.
            field.typeText(String(repeating: "ねこ", count: 251))
            closeKeyboard(app)
            settle(1.5)
            return nil
        }
        shot("90_error_vet_row", app) {
            guard page.exists else { return "row page not shown" }
            page.buttons.element(boundBy: 0).tap()
            guard noticed.waitForExistence(timeout: 10) else { return "did not return to 病院" }
            settle(1.5)
            return nil
        }
        app.terminate()
    }

    // MARK: - この子 under stress (11/14)

    /// The この子 page in many situations for the designer: names of 1 to
    /// 30 characters, the cat menu open, one, three and eight cats, bright,
    /// dark, face-low and low-resolution photos, no rows, every row, long
    /// values, 迷子, a departed cat, larger text and a page mid-swipe. Each
    /// launch is its own scenario (its own cat IDs, AppStoreScreenshotFixture
    /// .CatHomeStress), so nothing one capture writes shows in another.
    @MainActor
    func test14CatHomeStress() {
        var app = launchStress(1, names: ["ミ", "ソラ"])
        shot("40_home_name_1", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(2, names: ["むぎ", "ソラ"])
        shot("40_home_name_2", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(3, names: ["ちゃちゃ", "ソラ"])
        shot("40_home_name_4", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(4, names: ["ぽんずちゃん", "ソラ"])
        shot("40_home_name_6", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(5, names: ["アレキサンダー大王", "ソラ"])
        shot("40_home_name_9", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(6, names: ["うちのかわいいかわいいこねこ", "ソラ"])
        shot("40_home_name_14", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(7, names: ["Sir Whiskers McFluffington III", "ソラ"])
        shot("40_home_name_30", app) { reachStressHome(app) }
        app.terminate()

        // Three cats: the page (no cat menu below five cats).
        app = launchStress(10, names: ["むぎ", "ソラ", "ちゃちゃ"])
        shot("42_home_cats_3", app) { reachStressHome(app) }
        app.terminate()
        // Five cats: the cat menu (the cats only) open over the page.
        app = launchStress(13, names: ["むぎ", "ソラ", "ちゃちゃ", "こむぎ", "あめ"])
        shot("41_home_menu_open", app) {
            if let reason = reachStressHome(app) { return reason }
            return openStressMenu(app)
        }
        app.terminate()
        // One cat: its dot and the 「＋」 of the add page; then the add page.
        app = launchStress(11, names: ["むぎ"])
        shot("42_home_cats_1", app) { reachStressHome(app) }
        shot("41b_home_add_page", app) { showStressAddPage(app) }
        app.terminate()
        // Eight cats: at most seven dots, the far end shrinking.
        app = launchStress(12, names: ["むぎ", "ソラ", "ちゃちゃ", "ミ", "こむぎ", "あめ", "きなこ", "のり"])
        shot("42_home_cats_8", app) { reachStressHome(app) }
        app.terminate()

        app = launchStress(20, names: ["むぎ", "ソラ"], ["--cat-home-stress-photo", "bright"])
        shot("43_home_photo_bright", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(21, names: ["むぎ", "ソラ"], ["--cat-home-stress-photo", "dark"])
        shot("43_home_photo_dark", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(22, names: ["むぎ", "ソラ"], ["--cat-home-stress-photo", "facelow"])
        shot("43_home_photo_face_low", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(23, names: ["むぎ", "ソラ"], ["--cat-home-stress-photo", "small"])
        shot("43_home_photo_portrait_small", app) { reachStressHome(app) }
        app.terminate()

        app = launchStress(30, names: ["むぎ", "ソラ"], ["--cat-home-stress-rows", "none"])
        shot("44_home_rows_none", app) { reachStressHome(app) }
        app.terminate()
        app = launchStress(31, names: ["むぎ", "ソラ"], ["--cat-home-stress-rows", "all"])
        shot("44_home_rows_all", app) { reachStressHome(app, waitingFor: "cat-home-care-vet") }
        app.terminate()
        app = launchStress(32, names: ["むぎ", "ソラ"], ["--cat-home-stress-rows", "long"])
        shot("44_home_rows_long_values", app) { reachStressHome(app, waitingFor: "cat-home-care-vet") }
        app.terminate()
        app = launchStress(33, names: ["アレキサンダー大王", "ソラ"], ["--cat-home-stress-searching"])
        shot("44_home_searching", app) { reachStressHome(app, waitingFor: "cat-home-searching") }
        app.terminate()
        app = launchStress(34, names: ["むぎ", "ソラ"], ["--cat-home-stress-departed"])
        shot("44_home_departed", app) {
            if let reason = reachStressHome(app) { return reason }
            // A departed cat is not offered in the tools.
            guard !app.buttons["tools-care-open"].exists else { return "departed state not shown (tool buttons still there)" }
            return nil
        }
        app.terminate()

        app = launchStress(40, names: ["ぽんずちゃん", "ソラ"], ["--cat-home-stress-rows", "all", "--cat-home-stress-text", "xl"])
        shot("45_home_text_xl", app) { reachStressHome(app, waitingFor: "cat-home-care-vet") }
        app.terminate()
        app = launchStress(41, names: ["ぽんずちゃん", "ソラ"], ["--cat-home-stress-rows", "all", "--cat-home-stress-text", "ax3"])
        shot("45_home_text_ax3", app) { reachStressHome(app) }
        app.terminate()

        // XCUITest cannot capture while a drag is held (the press-and-drag
        // call returns only after the finger lifts), so the fixture parks
        // the pager 42% of the way to the second cat, where a finger would
        // hold it; the pages draw as they do mid-drag.
        app = launchStress(50, names: ["むぎ", "ソラ"], ["--cat-home-stress-mid-swipe"])
        shot("46_home_mid_swipe", app) {
            if let reason = reachStressHome(app) { return reason }
            settle(4)
            return nil
        }
        app.terminate()
    }

    // MARK: - 機種変更の画面（11/15、見本の状態だけ。発行が OFF の間は通常の版に出ない）

    @MainActor
    func test17RecoveryScreens() {
        var app = launchRecovery(nil)
        shot("92_recovery_gallery", app) { waitFor(app.buttons["group-recovery-entry"], "gallery") }
        app.terminate()

        stateScreenshot("92b_recovery_checking", "checking", "group-recovery-screen")
        stateScreenshot("92c_recovery_unavailable", "unavailable", "group-recovery-primary")
        stateScreenshot("92d_recovery_found", "notStarted", "group-recovery-primary")
        stateScreenshot("92e_recovery_waiting", "waiting", "group-recovery-screen")

        app = stateScreenshot("92f_recovery_no_provider", "noKeyProvider", "group-recovery-primary", keepsOpen: true)
        shot("92g_recovery_fresh_name", app) {
            app.buttons["group-recovery-primary"].tap()
            return waitFor(app.textFields["group-recovery-fresh-name"], "name step")
        }
        app.terminate()

        stateScreenshot("92h_recovery_needs_original", "needsOriginal", "group-recovery-screen")

        app = stateScreenshot("92i_recovery_device_limit", "deviceLimit", "group-recovery-device-sample-device-1", keepsOpen: true)
        shot("92j_recovery_device_remove", app) {
            app.buttons["group-recovery-device-sample-device-1"].tap()
            return waitFor(app.buttons["Remove"], "remove confirmation")
        }
        app.terminate()

        stateScreenshot("92k_recovery_revoked", "revoked", "group-recovery-screen")

        app = stateScreenshot("92l_recovery_choose", "chooseRoot", "group-recovery-root-sample-root-a", keepsOpen: true)
        shot("92m_recovery_choose_confirm", app) {
            app.buttons["group-recovery-root-sample-root-a"].tap()
            return waitFor(app.buttons["Use this one"], "choose confirmation")
        }
        app.terminate()

        stateScreenshot("92n_recovery_windows", "windows", "group-recovery-window-sample-window-1")
        // 新しい iPhone が鍵を受け取っている途中（合成の P5 の状態。割合や枚数は出さない）
        stateScreenshot("92o_recovery_keys_waiting", "keys-waiting", "group-recovery-screen")

        // いちばん大きい文字
        stateScreenshot("93_recovery_found_ax5", "notStarted", "group-recovery-primary", largest: true)
        stateScreenshot("93b_recovery_waiting_ax5", "waiting", "group-recovery-screen", largest: true)
        stateScreenshot("93c_recovery_no_provider_ax5", "noKeyProvider", "group-recovery-primary", largest: true)
        stateScreenshot("93d_recovery_needs_original_ax5", "needsOriginal", "group-recovery-screen", largest: true)
        stateScreenshot("93e_recovery_device_limit_ax5", "deviceLimit", "group-recovery-device-sample-device-1", largest: true)
        stateScreenshot("93f_recovery_choose_ax5", "chooseRoot", "group-recovery-root-sample-root-a", largest: true)
    }

    /// One sample state on its own launch. `mark` is an element that shows it is drawn.
    @MainActor @discardableResult
    private func stateScreenshot(_ name: String, _ sample: String, _ mark: String,
                              largest: Bool = false, keepsOpen: Bool = false) -> XCUIApplication {
        let app = launchRecovery(sample, largest: largest)
        shot(name, app) { waitFor(app.descendants(matching: .any)[mark].firstMatch, sample) }
        if !keepsOpen { app.terminate() }
        return app
    }

    @MainActor
    private func launchRecovery(_ sample: String?, largest: Bool = false) -> XCUIApplication {
        var arguments = ["--group-recovery-ui-fixture"]
        if let sample { arguments += ["--group-recovery-case", sample] }
        if largest { arguments += ["--group-recovery-text", "ax5"] }
        return launch(arguments)
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, _ what: String) -> String? {
        guard element.waitForExistence(timeout: 15) else { return what + " not shown" }
        settle(1)
        return nil
    }

    // MARK: - この子 and the family notebook (11/15)

    /// A family member's この子: the question for a family cat with the same
    /// name as a cat here, a family cat with no photo, and 「この子を追加」
    /// starting with the family's cats. Sample names only.
    @MainActor
    func test15FamilyNotebookLink() {
        var app = launchStress(60, names: ["ソラ", "コテツ"], ["--cat-home-stress-family", "ソラ"])
        shot("47_home_family_link_question", app) {
            if let reason = reachStressHome(app) { return reason }
            guard app.descendants(matching: .any)["family-link-question"].firstMatch.waitForExistence(timeout: 10) else {
                return "link question did not appear"
            }
            settle(1.5)
            return nil
        }
        app.terminate()
        app = launchStress(61, names: ["-"], ["--cat-home-stress-family", "ミケ"])
        shot("47b_home_family_cat_no_photo", app) {
            reachStressHome(app, waitingFor: "cat-home-choose-photo")
        }
        shot("47c_home_add_from_family", app) {
            if let reason = showStressAddPage(app) { return reason }
            app.buttons["cat-home-add"].tap()
            guard app.buttons["Add another cat"].waitForExistence(timeout: 8) else { return "family choice did not open" }
            settle(1)
            return nil
        }
        app.terminate()
    }

    /// 11/15: 並べ替え with the family's cats and this iPhone's own, the one
    /// sentence before linking replaces this iPhone's writing, and a cat whose
    /// 旅立った日 the family shared. Sample names only.
    @MainActor
    func test16FamilyOrderAndFarewell() {
        var app = launchStress(71, names: ["ソラ", "コテツ"], ["--cat-home-stress-family", "ソラ", "--cat-home-stress-link-differs"])
        shot("48b_family_link_confirm", app) {
            if let reason = reachStressHome(app) { return reason }
            let same = app.buttons["family-link-same"].firstMatch
            guard same.waitForExistence(timeout: 10) else { return "link question did not appear" }
            same.tap()
            guard app.buttons["Link"].waitForExistence(timeout: 8) else { return "confirmation did not appear" }
            settle(1)
            return nil
        }
        app.terminate()
        app = launchStress(72, names: ["-"], ["--cat-home-stress-family", "ミケ", "--cat-home-stress-family-farewell"])
        shot("48c_home_family_farewell", app) {
            if let reason = reachStressHome(app) { return reason }
            guard !app.buttons["tools-care-open"].exists else { return "family farewell not shown (tool buttons still there)" }
            // 11/26: nothing to add on a departed cat's page.
            guard !app.buttons["cat-home-choose-photo"].exists else { return "このiPhoneにも登録 shown for a departed cat" }
            return nil
        }
        app.terminate()
    }

    /// 11/16: 「並べ替え」 reached the way the app reaches it: the この子 tab,
    /// a cat's 「この子のこと」, its 「…」, then 「並べ替え」 (never a shortcut).
    @MainActor
    func test18CatOrderEntry() {
        let app = launchStress(73, names: ["ソラ", "コテツ"], ["--cat-home-stress-family", "ミケ"])
        shot("48a_cat_menu_reorder", app) {
            if let reason = reachStressHome(app) { return reason }
            // The family cat is not one of these: answered once, as a person would.
            let other = app.buttons["family-link-other"].firstMatch
            if other.waitForExistence(timeout: 6) { other.tap(); settle(1.5) }
            let about = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tools-cat-")).firstMatch
            guard about.waitForExistence(timeout: 10), reveal(about, app) else { return "この子のこと not found" }
            about.tap()
            let more = app.buttons["cat-care-more-menu"].firstMatch
            guard more.waitForExistence(timeout: 10) else { return "「…」 not found" }
            more.tap()
            guard app.buttons["cat-care-reorder"].waitForExistence(timeout: 6) else { return "並べ替え not in 「…」" }
            settle(1)
            return nil
        }
        shot("48_cat_order_mixed", app) {
            let reorder = app.buttons["cat-care-reorder"].firstMatch
            guard reorder.exists else { return "並べ替え not in 「…」" }
            reorder.tap()
            guard app.descendants(matching: .any)["cat-order"].firstMatch.waitForExistence(timeout: 10) else {
                return "order screen did not appear"
            }
            settle(1.5)
            return nil
        }
        app.terminate()
    }

    /// 11/17: the family's representative photo, reached the way the app
    /// reaches it: the この子 tab (the family cat's page shows the photo
    /// another family member delivered, in place of のわ), its 「この子のこと」,
    /// its 「…」. A synthetic photo and relay (`--cat-home-stress-family-photo`);
    /// sample names only. 11/19: the photo is the notebook creator's, sent by
    /// itself, so no screen delivers it or says how it is going.
    @MainActor
    func test19FamilyRepresentativePhoto() {
        var app = launchStress(74, names: ["-"], ["--cat-home-stress-family", "ミケ", "--cat-home-stress-family-photo"])
        shot("48d_home_family_photo", app) {
            if let reason = reachStressHome(app, waitingFor: "cat-home-choose-photo") { return reason }
            // The page reads the family's photo once it shows.
            settle(2)
            return nil
        }
        shot("48e_family_photo_menu", app) {
            if let reason = openFamilyPhotoMenu(app) { return reason }
            guard app.buttons["family-photo-report"].waitForExistence(timeout: 8) else { return "この写真を通報 not in 「…」" }
            guard app.buttons["family-photo-hide"].exists else { return "表示しない not in 「…」" }
            settle(1)
            return nil
        }
        shot("48f_family_photo_report", app) {
            let report = app.buttons["family-photo-report"].firstMatch
            guard report.exists else { return "この写真を通報 not in 「…」" }
            report.tap()
            let reason = app.buttons["family-photo-report-reason-other"].firstMatch
            guard reason.waitForExistence(timeout: 8) else { return "report sheet did not open" }
            reason.tap()
            app.buttons["family-photo-report-send"].firstMatch.tap()
            // Received (a number), or, in a build without the pinned team
            // key, 「いまは通報を受け付けられません。」: never a send to another key.
            let number = app.descendants(matching: .any)["family-photo-report-number"].firstMatch
            let unavailable = app.staticTexts["Reports are temporarily unavailable."].firstMatch
            guard number.waitForExistence(timeout: 15) || unavailable.exists else {
                return "report was not received"
            }
            settle(1)
            return nil
        }
        app.terminate()
        app = launchStress(75, names: ["-"], ["--cat-home-stress-family", "ミケ", "--cat-home-stress-family-photo"])
        shot("48g_family_photo_hide", app) {
            if let reason = reachStressHome(app, waitingFor: "cat-home-choose-photo") { return reason }
            settle(2)
            if let reason = openFamilyPhotoMenu(app) { return reason }
            let hide = app.buttons["family-photo-hide"].firstMatch
            guard hide.waitForExistence(timeout: 8) else { return "表示しない not in 「…」" }
            hide.tap()
            guard app.buttons["family-photo-hide-confirm"].waitForExistence(timeout: 6) else { return "hide question did not appear" }
            settle(1)
            return nil
        }
        shot("48h_family_photo_unhide", app) {
            let confirm = app.buttons["family-photo-hide-confirm"].firstMatch
            guard confirm.exists else { return "hide question did not appear" }
            confirm.tap()
            settle(1.5)
            let more = app.buttons["cat-care-more-menu"].firstMatch
            guard more.waitForExistence(timeout: 10) else { return "「…」 not found after hiding" }
            more.tap()
            guard app.buttons["family-photo-unhide"].waitForExistence(timeout: 8) else { return "表示する not in 「…」" }
            settle(1)
            return nil
        }
        app.terminate()
    }

    /// 11/18: 設定 → 家族の手帳 → 「通報への返答」, reached the way the app
    /// reaches it, on a family of this iPhone alone and three sample answers
    /// (`--family-report-replies-fixture`; synthetic receipt numbers only).
    @MainActor
    func test20FamilyReportReplies() {
        let app = launch(fixture + ["--family-report-replies-fixture", "--localized-family-entry"], tools: true)
        shot("92p_family_report_replies", app) {
            guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            let settings = app.buttons["tools-settings-button"]
            guard settings.waitForExistence(timeout: 15) else { return "settings button not found" }
            settings.tap()
            guard app.navigationBars["Settings"].waitForExistence(timeout: 10) else { return "settings did not open" }
            let family = app.buttons["settings-family-notebook"]
            guard reveal(family, app, maximumSwipes: 14) else { return "家族の手帳 row not found" }
            family.tap()
            guard app.navigationBars["Family Notebook"].waitForExistence(timeout: 10) else { return "family notebook did not open" }
            let row = app.buttons["family-notebook-report-replies"].firstMatch
            guard reveal(row, app, maximumSwipes: 14) else { return "通報への返答 row not found" }
            row.tap()
            guard app.navigationBars["Report updates"].waitForExistence(timeout: 10) else { return "通報への返答 did not open" }
            let sample = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "FP-0000-0003")).firstMatch
            guard sample.waitForExistence(timeout: 10) else {
                return "sample answers did not appear"
            }
            settle(1)
            return nil
        }
        app.terminate()
    }

    // MARK: - まどの中（11/24: ハート・ひとこと・メンバー）

    /// One まど on the screen fixture with three people and each kind of ♡
    /// (`--group-window-hearts-fixture`): none, from others only, this
    /// person's own, and on this person's photos from one and two people;
    /// ひとこと of several lengths. Then 「メンバー」 with someone about to
    /// join, a face's menu, and (on a second launch) right after someone
    /// joined (`--group-window-admitted-fixture`).
    @MainActor
    func test22MadoScreens() {
        let base = fixture + ["--group-window-screens-fixture", "--group-window-hearts-fixture",
                              "--group-window-caption-fixture"]
        var app = launch(base)
        let tiles = app.descendants(matching: .any).matching(identifier: "group-photo-tile-photo")
        shot("50_mado_feed_hearts_top", app) {
            guard openFixtureWindow(app) else { return "「実家のまど」 did not open" }
            guard tiles.firstMatch.waitForExistence(timeout: 15) else { return "no photo tiles" }
            _ = waitForAnyFixturePhoto(app, [1, 2])
            settle(1.5)
            return nil
        }
        shot("50b_mado_feed_hearts_scrolled", app) {
            guard tiles.firstMatch.exists else { return "feed not shown" }
            app.swipeUp(velocity: .slow)
            settle(1.2)
            return nil
        }
        shot("50c_mado_feed_hearts_end", app) {
            guard tiles.firstMatch.exists else { return "feed not shown" }
            scrollToEnd(app)
            return nil
        }
        for _ in 0..<6 { app.swipeDown() }
        settle(0.8)
        // The opened photo, swiped through: 1 (one other), 2 (this person's),
        // 3 (own, two people), then 6 (own, one person).
        let close = app.buttons["Close"].firstMatch
        shot("51_mado_photo_hearts_one", app) {
            let first = tiles.firstMatch
            guard first.waitForExistence(timeout: 10), first.isHittable else { return "first tile not hittable" }
            first.tap()
            guard close.waitForExistence(timeout: 10) else { return "photo did not open" }
            settle(1.5)
            return nil
        }
        func nextPhoto(_ swipes: Int) -> String? {
            guard close.exists else { return "photo screen not shown" }
            for _ in 0..<swipes { app.swipeLeft(); settle(0.8) }
            settle(1)
            return nil
        }
        // 11/26 (App Review 1.2): another's photo offers 通報 and ブロック in 「…」,
        // and 通報 opens its sheet. Nothing is sent.
        shot("51e_mado_photo_menu_other", app) {
            let menu = app.buttons["Photo actions"].firstMatch
            guard menu.waitForExistence(timeout: 8) else { return "「…」 not found" }
            menu.tap()
            guard app.buttons["group-photo-report"].waitForExistence(timeout: 5) else { return "この写真を通報 not in 「…」" }
            guard app.buttons["group-photo-block"].exists else { return "ブロック not in 「…」" }
            settle(1)
            return nil
        }
        shot("51f_mado_photo_report", app) {
            let report = app.buttons["group-photo-report"].firstMatch
            guard report.exists else { return "この写真を通報 not in 「…」" }
            report.tap()
            guard app.navigationBars["Report this photo"].waitForExistence(timeout: 10)
                    || app.alerts.firstMatch.waitForExistence(timeout: 3) else { return "report sheet did not open" }
            settle(1.5)
            return nil
        }
        for label in ["Cancel", "Close"] where app.navigationBars["Report this photo"].exists {
            let button = app.navigationBars["Report this photo"].buttons[label].firstMatch
            if button.exists { button.tap(); settle(1) }
        }
        if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.firstMatch.tap(); settle(1) }
        shot("51b_mado_photo_hearts_mine", app) { nextPhoto(1) }
        shot("51c_mado_photo_hearts_own_two", app) { nextPhoto(1) }
        shot("51d_mado_photo_hearts_own_one", app) { nextPhoto(3) }
        if close.exists { close.tap(); settle(1) }
        let members = app.buttons["group-window-open-members"]
        shot("52_mado_members_pending", app) {
            guard members.waitForExistence(timeout: 10) else { return "メンバー button not found" }
            members.tap()
            let pending = app.descendants(matching: .any)["group-window-request"].firstMatch
            guard pending.waitForExistence(timeout: 15) else { return "pending face not shown" }
            settle(1.5)
            return nil
        }
        shot("52b_mado_member_menu", app) {
            let face = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == %@ AND label BEGINSWITH %@", "group-window-member", "Mom")).firstMatch
            guard face.waitForExistence(timeout: 10) else { return "お母さん's face not found" }
            face.tap()
            guard app.buttons["group-window-remove-member"].waitForExistence(timeout: 5)
                    || app.buttons["Remove"].waitForExistence(timeout: 3) else { return "face menu did not open" }
            settle(0.8)
            return nil
        }
        shot("52c_mado_members_bottom", app) {
            // Closes the face's menu with a tap on the title, away from any row.
            if app.buttons["group-window-remove-member"].exists {
                app.navigationBars["Members"].staticTexts["Members"].firstMatch.tap()
            }
            settle(0.8)
            guard app.navigationBars["Members"].exists else { return "members screen not shown" }
            scrollToEnd(app)
            return nil
        }
        app.terminate()

        app = launch(base + ["--group-window-admitted-fixture"])
        shot("53_mado_members_admitted", app) {
            guard openFixtureWindow(app) else { return "「実家のまど」 did not open" }
            let open = app.buttons["group-window-open-members"]
            guard open.waitForExistence(timeout: 15) else { return "メンバー button not found" }
            open.tap()
            let banner = app.descendants(matching: .any)["group-window-admitted"].firstMatch
            guard banner.waitForExistence(timeout: 15) else { return "「参加しました」 not shown" }
            settle(1.5)
            return nil
        }
        app.terminate()
    }

    @MainActor
    private func openFixtureWindow(_ app: XCUIApplication, name: String = "Family window", tabLabel: String = "Window") -> Bool {
        let tab = app.tabBars.buttons[tabLabel].firstMatch
        if tab.waitForExistence(timeout: 2), tab.isHittable {
            tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else if !tapTab(app, "main-tab-windows", tabLabel) {
            return false
        }
        if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) {
            return app.navigationBars[name].waitForExistence(timeout: 5)
        }
        let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        guard room.waitForExistence(timeout: 20) else { return false }
        room.tap()
        return app.buttons["group-window-open-members"].waitForExistence(timeout: 15)
    }

    // MARK: - 設定とその下の画面（11/24: 標準の文字といちばん大きい文字）

    /// 設定 and every screen below it that the capture build can reach, each
    /// at the standard text size and at the largest accessibility size
    /// (`<name>` and `<name>_ax5`). Plus is shown free and as a member, and
    /// 自動保存 before saving and saved, on the existing DEBUG fixtures only
    /// (synthetic account, sample names, no service). Rows that leave the app
    /// (通知, 使い方 and the other links) are not followed.
    @MainActor
    func test21SettingsTree() {
        for large in [false, true] {
            settingsMainWalk(large)
            settingsFamilyNotebookWalk(large)
            settingsPlusWalk(large)
            settingsAutoSaveWalk(large)
        }
    }

    @MainActor
    private func settingsMainWalk(_ large: Bool) {
        let app = launch(fixture + ["--group-window-screens-fixture"] + textSize(large), tools: true)
        let title = app.navigationBars["Settings"]
        variantShot("60_settings_top", large, app) { openSettings(app) }
        func nextPage() -> String? {
            guard title.exists else { return "settings not shown" }
            app.swipeUp()
            settle(1.2)
            return nil
        }
        variantShot("60_settings_page2", large, app) { nextPage() }
        variantShot("60_settings_page3", large, app) { nextPage() }
        variantShot("60_settings_bottom", large, app) {
            guard title.exists else { return "settings not shown" }
            scrollToEnd(app, until: anyIdentifier(app, ["settings-app-version", "settings-account-deletion"]), maximumSwipes: 16)
            return nil
        }
        for _ in 0..<16 { app.swipeDown() }

        let save = anyIdentifier(app, ["settings-cat-profile-transfer", "settings-managed-preservation"])
        variantShot("61_settings_save_row_page", large, app) {
            pushFromSettings(app, save, "保存の行（プロフィールの引き継ぎ／自動保存）")
        }
        if !title.exists { back(app) }

        let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo settings")).firstMatch
        let photosTitle = app.navigationBars["Photo settings"]
        variantShot("62_settings_photos", large, app) {
            guard reveal(photos, app, maximumSwipes: 16) else { return "「写真の表示と整理」 row not found" }
            photos.tap()
            guard photosTitle.waitForExistence(timeout: 10) else { return "photo settings did not open" }
            settle(1)
            return nil
        }
        variantShot("62b_settings_photos_bottom", large, app) {
            guard photosTitle.exists else { return "photo settings not shown" }
            scrollToEnd(app, maximumSwipes: 8)
            return nil
        }
        func photoSubpage(_ identifier: String) -> String? {
            guard photosTitle.exists else { return "photo settings not shown" }
            let row = app.buttons[identifier].firstMatch
            guard reveal(row, app, maximumSwipes: 10) else { return identifier + " row not found" }
            row.tap()
            guard photosTitle.waitForNonExistence(timeout: 10) else { return identifier + " page did not open" }
            settle(1.5)
            return nil
        }
        variantShot("62c_settings_photo_source", large, app) { photoSubpage("settings-photo-source") }
        if !photosTitle.exists { back(app) }
        variantShot("62d_settings_excluded_photos", large, app) { photoSubpage("settings-excluded-photos") }
        if !photosTitle.exists { back(app) }
        if photosTitle.exists { back(app) }

        let guide = app.buttons["settings-widget-placement-guide"]
        let guidePage = app.buttons["settings-guide"]
        variantShot("64_settings_widget_guide", large, app) {
            guard title.exists else { return "settings not shown" }
            // 11/24: 設定 → 使い方 → ウィジェットの置き方.
            guard reveal(guidePage, app, maximumSwipes: 16) else { return "使い方 row not found" }
            guidePage.tap()
            guard guide.waitForExistence(timeout: 10) else { return "widget guide row not found" }
            guide.tap()
            guard app.descendants(matching: .any)["widget-placement-steps"].firstMatch.waitForExistence(timeout: 15) else {
                return "widget guide did not open"
            }
            settle(1.5)
            return nil
        }
        let close = app.buttons["widget-placement-close"]
        if close.exists, close.isHittable { close.tap(); settle(1) }
        if !title.exists { back(app) }

        let blocked = app.buttons["settings-group-hidden-members"]
        variantShot("65_settings_blocked_people", large, app) {
            pushFromSettings(app, blocked, "「ブロックした人」")
        }
        if !title.exists { back(app) }

        // Last on this launch: the 外観 menu stays open in the capture.
        let appearance = app.buttons["settings-appearance"].firstMatch
        variantShot("63_settings_appearance_menu", large, app) {
            guard title.exists else { return "settings not shown" }
            guard reveal(appearance, app, maximumSwipes: 16) else { return "外観 row not found" }
            appearance.tap()
            settle(1.5)
            return nil
        }
        app.terminate()
    }

    @MainActor
    private func settingsFamilyNotebookWalk(_ large: Bool) {
        let app = launch(fixture + ["--family-report-replies-fixture", "--localized-family-entry"] + textSize(large), tools: true)
        let notebook = app.navigationBars["Family Notebook"]
        variantShot("66_family_notebook_top", large, app) {
            if let reason = openSettings(app) { return reason }
            let family = app.buttons["settings-family-notebook"]
            guard reveal(family, app, maximumSwipes: 16) else { return "家族の手帳 row not found" }
            family.tap()
            guard notebook.waitForExistence(timeout: 10) else { return "family notebook did not open" }
            settle(1.5)
            return nil
        }
        variantShot("66b_family_notebook_bottom", large, app) {
            guard notebook.exists else { return "family notebook not shown" }
            scrollToEnd(app, maximumSwipes: 10)
            return nil
        }
        variantShot("66c_family_report_replies", large, app) {
            guard notebook.exists else { return "family notebook not shown" }
            let row = app.buttons["family-notebook-report-replies"].firstMatch
            guard reveal(row, app, maximumSwipes: 14) else { return "通報への返答 row not found" }
            row.tap()
            guard app.navigationBars["Report updates"].waitForExistence(timeout: 10) else { return "通報への返答 did not open" }
            settle(1)
            return nil
        }
        app.terminate()
    }

    @MainActor
    private func settingsPlusWalk(_ large: Bool) {
        let offer = openOfferFixture([], large)
        let heading = offer.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "membership-offer-")).firstMatch
        variantShot("67_plus_free_top", large, offer) {
            guard heading.waitForExistence(timeout: 15) else { return "Plus screen (free) did not open" }
            settle(1.5)
            return nil
        }
        variantShot("67b_plus_free_bottom", large, offer) {
            guard heading.exists else { return "Plus screen (free) not shown" }
            scrollToEnd(offer, until: offer.descendants(matching: .any)["membership-offer-privacy"].firstMatch, maximumSwipes: 14)
            return nil
        }
        offer.terminate()

        let member = openOfferFixture(["--membership-state-active"], large)
        let memberHeading = member.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "membership-offer-")).firstMatch
        variantShot("68_plus_member_top", large, member) {
            guard memberHeading.waitForExistence(timeout: 15) else { return "Plus screen (member) did not open" }
            settle(1.5)
            return nil
        }
        variantShot("68b_plus_member_bottom", large, member) {
            guard memberHeading.exists else { return "Plus screen (member) not shown" }
            scrollToEnd(member, maximumSwipes: 14)
            return nil
        }
        member.terminate()
    }

    @MainActor
    private func openOfferFixture(_ arguments: [String], _ large: Bool) -> XCUIApplication {
        let app = launch(["--membership-offer-ui-fixture"] + arguments + textSize(large))
        let open = app.buttons["membership-preview-open"]
        if open.waitForExistence(timeout: 15), reveal(open, app) { open.tap() }
        return app
    }

    @MainActor
    private func settingsAutoSaveWalk(_ large: Bool) {
        let records = launch(["--app-records-ui-fixture"] + textSize(large))
        let status = records.staticTexts["app-record-save-status"]
        variantShot("70_autosave_off", large, records) {
            let open = records.buttons["review-backup-entry"]
            guard open.waitForExistence(timeout: 20) else { return "app-records fixture did not start" }
            open.tap()
            guard anyIdentifier(records, ["app-record-enable", "app-record-save-status"]).waitForExistence(timeout: 15) else {
                return "自動保存 did not open"
            }
            settle(1.5)
            return nil
        }
        variantShot("70b_autosave_off_bottom", large, records) {
            guard status.exists || records.buttons["app-record-enable"].exists else { return "自動保存 not shown" }
            scrollToEnd(records, maximumSwipes: 6)
            return nil
        }
        variantShot("71_autosave_saved", large, records) {
            let start = records.buttons["app-record-enable"]
            guard reveal(start, records, maximumSwipes: 8) else { return "「保存を始める」 not found" }
            start.tap()
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Backed up"), object: status)
            guard XCTWaiter.wait(for: [saved], timeout: 45) == .completed else { return "did not reach 保存済み" }
            for _ in 0..<6 { records.swipeDown() }
            settle(1.5)
            return nil
        }
        variantShot("71b_autosave_saved_bottom", large, records) {
            guard status.exists || records.buttons["app-record-pause"].exists else { return "自動保存 not shown" }
            scrollToEnd(records, until: records.buttons["app-record-pause"], maximumSwipes: 8)
            return nil
        }
        let screenTitle = records.navigationBars.firstMatch.identifier
        variantShot("71c_autosave_account", large, records) {
            let account = records.buttons["app-record-account"]
            guard reveal(account, records, maximumSwipes: 8) else { return "自動保存のアカウント row not found" }
            account.tap()
            settle(3)
            guard records.navigationBars.firstMatch.identifier != screenTitle else { return "account page did not open" }
            return nil
        }
        back(records)
        variantShot("71d_autosave_pause_confirm", large, records) {
            let pause = records.buttons["app-record-pause"]
            guard reveal(pause, records, maximumSwipes: 8) else { return "「このiPhoneで自動保存をやめる」 not found" }
            pause.tap()
            guard records.buttons["Stop Auto Backup"].waitForExistence(timeout: 8) else { return "pause question did not appear" }
            settle(1)
            return nil
        }
        records.terminate()

        // Saved before, and this iPhone's session has run out.
        let expired = launch(["--app-records-ui-fixture", "--app-records-observation-ui", "--app-records-expired-session"]
                             + textSize(large))
        variantShot("72_autosave_session_expired", large, expired) {
            let open = expired.buttons["review-backup-entry"]
            guard open.waitForExistence(timeout: 30) else { return "app-records fixture did not start" }
            open.tap()
            guard expired.staticTexts["app-record-save-status"].waitForExistence(timeout: 15) else {
                return "自動保存 did not open"
            }
            settle(2)
            return nil
        }
        expired.terminate()

        // 設定 → アカウントとデータを消す → 自動保存のアカウント (the deletion page itself).
        let deletion = launch(["--managed-preservation-membership-ui-fixture", "--preservation-account-deletion-ui-fixture"]
                              + textSize(large))
        variantShot("73_autosave_account_deletion", large, deletion) {
            guard deletion.buttons["preservation-account-delete"].waitForExistence(timeout: 20) else {
                return "deletion page did not appear"
            }
            settle(1)
            return nil
        }
        variantShot("73b_autosave_account_deletion_confirm", large, deletion) {
            let delete = deletion.buttons["preservation-account-delete"]
            guard reveal(delete, deletion, maximumSwipes: 8) else { return "削除 button not hittable" }
            delete.tap()
            guard deletion.buttons["preservation-account-delete-confirm"].waitForExistence(timeout: 8) else {
                return "deletion question did not appear"
            }
            settle(1)
            return nil
        }
        deletion.terminate()
    }

    /// 11/24: 自動保存 until saving starts — before signing in (with and
    /// without Plus, and with settings for another destination, P01), the
    /// Plus link answered 409, and Plus bought from the screen; then 設定's
    /// Plus section and the Plus screen when the purchase cannot be confirmed.
    @MainActor
    func test23AutoSaveFlow() {
        func openAutoSave(_ state: String) -> (XCUIApplication, String?) {
            let app = launch(["--app-records-ui-fixture", "--autosave-state-" + state])
            let open = app.buttons["review-backup-entry"]
            guard open.waitForExistence(timeout: 30) else { return (app, "app-records fixture did not start") }
            open.tap()
            guard app.staticTexts["app-record-save-status"].waitForExistence(timeout: 15) else {
                return (app, "自動保存 did not open")
            }
            settle(3)
            return (app, nil)
        }
        let (p01, p01Reason) = openAutoSave("p01")
        shot("80_autosave_p01", p01) { p01Reason }
        p01.terminate()
        let (noPlus, noPlusReason) = openAutoSave("signed-out-no-plus")
        shot("81_autosave_signed_out_no_plus", noPlus) { noPlusReason }
        noPlus.terminate()
        let (withPlus, withPlusReason) = openAutoSave("signed-out-plus")
        shot("82_autosave_signed_out_plus", withPlus) { withPlusReason }
        withPlus.terminate()

        let (conflict, conflictReason) = openAutoSave("link-conflict")
        shot("83_autosave_link_conflict", conflict) {
            if let conflictReason { return conflictReason }
            let start = conflict.buttons["app-record-enable"]
            guard reveal(start, conflict, maximumSwipes: 6) else { return "「保存を始める」 not found" }
            start.tap()
            settle(6)
            return nil
        }
        conflict.terminate()

        let (bought, boughtReason) = openAutoSave("linked-after-purchase")
        shot("84_autosave_needs_plus", bought) { boughtReason }
        shot("84b_autosave_after_purchase", bought) {
            if let boughtReason { return boughtReason }
            let plus = bought.buttons["plus-offer-entry-preservation"]
            guard reveal(plus, bought, maximumSwipes: 6) else { return "「Plusを始める」 not found" }
            plus.tap()
            let purchase = bought.buttons["membership-offer-purchase"]
            guard purchase.waitForExistence(timeout: 15) else { return "Plus sheet did not open" }
            settle(1.5)
            guard reveal(purchase, bought, maximumSwipes: 8) else { return "purchase button not hittable" }
            purchase.tap()
            guard purchase.waitForNonExistence(timeout: 15) else { return "Plus sheet did not close" }
            let status = bought.staticTexts["app-record-save-status"]
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Backed up"), object: status)
            if XCTWaiter.wait(for: [saved], timeout: 30) != .completed { note("after purchase: did not reach 保存済み by itself") }
            settle(1.5)
            return nil
        }
        bought.terminate()

        let settings = launch(["--membership-offer-ui-fixture", "--membership-settings-section"])
        shot("85_settings_plus_unknown", settings) {
            guard settings.buttons["settings-membership-restore"].waitForExistence(timeout: 15) else {
                return "設定's Plus section did not appear"
            }
            settle(2)
            return nil
        }
        settings.terminate()

        let unknown = openOfferFixture(["--membership-state-unknown"], false)
        shot("86_plus_offer_unknown", unknown) { offerScreenShown(unknown) }
        unknown.terminate()
        let transaction = openOfferFixture(["--membership-state-store-transaction"], false)
        shot("87_plus_offer_store_transaction", transaction) { offerScreenShown(transaction) }
        transaction.terminate()
    }

    /// 11/25: 設定's Plus section in each state, as ordinary rows of one
    /// grouped section (no floating separators, no pill outside a row).
    @MainActor
    func test24SettingsPlusSection() {
        func open(_ arguments: [String], _ row: String) -> (XCUIApplication, String?) {
            let app = launch(["--membership-offer-ui-fixture", "--membership-settings-section"] + arguments)
            guard app.buttons[row].waitForExistence(timeout: 15) else { return (app, "\(row) did not appear") }
            settle(2)
            return (app, nil)
        }
        let (unknown, unknownReason) = open([], "settings-membership-restore")
        shot("88a_settings_plus_unknown", unknown) { unknownReason }
        unknown.terminate()
        let (member, memberReason) = open(["--membership-settings-member"], "settings-membership-manage")
        shot("88b_settings_plus_member", member) { memberReason }
        member.terminate()
        let (fresh, freshReason) = open(["--membership-settings-not-member"], "settings-membership-offer")
        shot("88c_settings_plus_not_member", fresh) { freshReason }
        fresh.terminate()
        let (checking, checkingReason) = open(["--membership-settings-checking"], "settings-membership-restore")
        shot("88d_settings_plus_checking", checking) { checkingReason }
        checking.terminate()
    }

    /// 11/25: the App Store's in-app purchase review screenshot: the Plus
    /// sheet from 設定 as a release build shows it (no seasonal movie row),
    /// with the sample ¥980 and 14-day trial (no charge, no account).
    @MainActor
    func test25PlusPurchaseReview() {
        let app = launch(["--membership-offer-ui-fixture", "--seasonal-movie-hidden"])
        shot("89_iap_review", app) {
            let open = app.buttons["membership-preview-open"]
            guard open.waitForExistence(timeout: 15) else { return "Plus preview did not start" }
            open.tap()
            guard app.buttons["membership-offer-purchase"].waitForExistence(timeout: 15) else {
                return "Plus sheet did not open"
            }
            settle(2)
            return nil
        }
        app.terminate()
    }

    /// 11/25 (build 412): the まど send confirmation while 「届けています…」.
    /// The ひとこと and every way out hold still until the send ends.
    @MainActor
    func test26WindowSendWhileSending() {
        let app = launch(fixture + ["--group-window-screens-fixture", "--app-store-screenshot-nowa",
                                    "--group-window-screens-sending-sheet"])
        let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Family window")).firstMatch
        shot("90_window_send_sending", app) {
            guard tapTab(app, "main-tab-windows", "Window") else { return "windows tab not found" }
            if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) { back(app) }
            guard room.waitForExistence(timeout: 20) else { return "「実家のまど」 card not found" }
            room.tap()
            let send = app.buttons["group-library-delivery-send"]
            guard send.waitForExistence(timeout: 20) else { return "sending sheet did not open" }
            settle(1.5)
            let caption = app.descendants(matching: .any)["group-window-send-caption"].firstMatch
            guard caption.exists, !caption.isEnabled else { return "ひとこと still editable while sending" }
            let cancel = app.navigationBars.buttons["Cancel"].firstMatch
            guard cancel.exists, !cancel.isEnabled else { return "キャンセル still enabled while sending" }
            return nil
        }
        app.terminate()
    }

    // MARK: - 操作の途中（11/26: 入力中・読み込み中・送った直後）

    /// Moments between an action and its result: the keyboard up, while and
    /// right after typing, and right after 保存 / 届ける (captured with no
    /// settling, about 0.1–0.3 s after the tap returns, then about 1 s later).
    /// Synthetic fixtures only; what is saved stays on the Simulator.
    @MainActor
    func test27InBetweenWriting() {
        // 写真のメモ
        var app = launch(fixture + ["--group-window-screens-fixture"])
        let memo = app.textViews["photo-memory-note-text"]
        shot("95a_memo_keyboard_up", app, after: 0.3) {
            guard tapTab(app, "main-tab-photos", "Photos") else { return "photos tab not found" }
            tapIfPresent(app.buttons["photos-section-all"])
            guard app.descendants(matching: .any)["photo-hub-detected-grid"].waitForExistence(timeout: 20) else {
                return "photo grid did not appear"
            }
            _ = waitForFixturePhotos(app, [1])
            let first = app.buttons["photo-hub-photo-app-store-screenshot-fixture-1"]
            guard reveal(first, app) else { return "first fixture photo not hittable" }
            first.tap()
            let open = app.buttons["photo-memory-note-open"]
            guard open.waitForExistence(timeout: 15), open.isHittable else { return "memo button not on the photo screen" }
            open.tap()
            guard memo.waitForExistence(timeout: 10) else { return "memo editor did not open" }
            settle(1)
            memo.tap()
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("95b_memo_typing", app, after: 0) {
            guard memo.exists else { return "memo editor not shown" }
            memo.typeText("By the window today")
            return nil
        }
        shot("95c_memo_long_text", app, after: 0.3) {
            guard memo.exists else { return "memo editor not shown" }
            memo.typeText("She followed a sparrow with her eyes while warming up in the sun. Her tail moved gently. "
                          + "At dusk she settled near the kitchen, turning her ears toward me whenever she heard a bowl. "
                          + "At night she curled up on a blanket and slept until morning.")
            return nil
        }
        shot("95d_memo_just_saved", app, after: 0) {
            let save = app.buttons["photo-memory-note-save"]
            guard save.exists, save.isEnabled else { return "保存 not enabled" }
            save.tap()
            return nil
        }
        shot("95e_memo_saved_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // この子: 名前を変える
        app = launchStress(80, names: ["むぎ", "ソラ"])
        let nameField = app.alerts.textFields.firstMatch
        shot("95f_name_keyboard_up", app, after: 0.3) {
            if let reason = reachStressHome(app) { return reason }
            let about = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tools-cat-")).firstMatch
            guard about.waitForExistence(timeout: 10), reveal(about, app) else { return "この子のこと not found" }
            about.tap()
            let rename = app.buttons["cat-profile-rename"].firstMatch
            guard rename.waitForExistence(timeout: 15) else { return "name button not found" }
            rename.tap()
            guard nameField.waitForExistence(timeout: 8) else { return "name dialog did not open" }
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("95g_name_typed", app, after: 0) {
            guard nameField.exists else { return "name dialog not shown" }
            nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "こむぎ")
            return nil
        }
        shot("95h_name_long", app, after: 0) {
            guard nameField.exists else { return "name dialog not shown" }
            nameField.typeText(" loves a quiet room at bedtime")
            return nil
        }
        shot("95i_name_just_saved", app, after: 0) {
            let save = app.alerts.buttons["Save"].firstMatch
            guard save.exists else { return "保存 not in the dialog" }
            save.tap()
            return nil
        }
        shot("95j_name_saved_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // この子: 追加する
        app = launchStress(81, names: ["むぎ"])
        let newName = app.textFields["cat-profile-name"]
        shot("95k_add_cat_keyboard_up", app, after: 0.3) {
            if let reason = reachStressHome(app) { return reason }
            if let reason = showStressAddPage(app) { return reason }
            app.buttons["cat-home-add"].tap()
            let later = app.buttons["Add photos later"].firstMatch
            if !newName.waitForExistence(timeout: 4), later.waitForExistence(timeout: 6) { later.tap() }
            guard newName.waitForExistence(timeout: 10) else { return "この子を追加 did not open" }
            settle(0.8)
            newName.tap()
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("95l_add_cat_typed", app, after: 0) {
            guard newName.exists else { return "この子を追加 not shown" }
            newName.typeText("ちゃちゃ")
            return nil
        }
        shot("95m_add_cat_just_added", app, after: 0) {
            let create = app.buttons["cat-profile-create"].firstMatch
            guard create.exists, create.isEnabled else { return "追加 not enabled" }
            create.tap()
            return nil
        }
        shot("95n_add_cat_added_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // ツール: 病院の「家で気付いたこと」
        app = launch(fixture + ["--app-store-screenshot-cat-care"], tools: true)
        let field = app.descendants(matching: .any)["vet-observations"].firstMatch
        let page = app.navigationBars["What you noticed at home"]
        shot("95o_vet_keyboard_up", app, after: 0.3) {
            guard openTool(app, "tools-vet-open") else { return "病院 button not found" }
            let noticed = app.buttons["vet-step-noticed"]
            guard noticed.waitForExistence(timeout: 15), reveal(noticed, app) else { return "病院 did not open" }
            noticed.tap()
            guard page.waitForExistence(timeout: 10), field.waitForExistence(timeout: 5) else { return "row page did not open" }
            settle(0.8)
            field.tap()
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("95p_vet_typed", app, after: 0) {
            guard field.exists else { return "row page not shown" }
            field.typeText("Sometimes she leaves food in the bowl. She drinks plenty of water.")
            return nil
        }
        shot("95q_vet_just_back", app, after: 0) {
            guard page.exists else { return "row page not shown" }
            page.buttons.element(boundBy: 0).tap()
            return nil
        }
        shot("95r_vet_back_1s", app, after: 0) { settle(1); return nil }
        app.terminate()
    }

    @MainActor
    func test28InBetweenMado() {
        // Opening: the list and the feed before photos arrive.
        var app = launch(fixture + ["--group-window-screens-fixture", "--app-store-screenshot-nowa"])
        let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Family window")).firstMatch
        shot("96a_mado_list_just_opened", app, after: 0) {
            guard tapTab(app, "main-tab-windows", "Window") else { return "windows tab not found" }
            return nil
        }
        shot("96b_mado_feed_just_opened", app, after: 0) {
            if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) { back(app) }
            guard room.waitForExistence(timeout: 20) else { return "「実家のまど」 card not found" }
            room.tap()
            return nil
        }
        shot("96c_mado_feed_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // 届ける: ひとこと, then right after 「届ける」 (to the fixture client only).
        app = launch(fixture + ["--group-window-screens-fixture", "--app-store-screenshot-nowa",
                                "--group-window-screens-send-sheet"])
        let caption = app.descendants(matching: .any)["group-window-send-caption"].firstMatch
        let send = app.buttons["group-library-delivery-send"]
        shot("96d_send_caption_keyboard_up", app, after: 0.3) {
            guard tapTab(app, "main-tab-windows", "Window") else { return "windows tab not found" }
            let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Family window")).firstMatch
            if app.buttons["group-window-open-members"].waitForExistence(timeout: 12) { back(app) }
            guard room.waitForExistence(timeout: 20) else { return "「実家のまど」 card not found" }
            room.tap()
            guard send.waitForExistence(timeout: 20), caption.waitForExistence(timeout: 5) else { return "send sheet did not open" }
            settle(1.5)
            caption.tap()
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("96e_send_caption_typed", app, after: 0) {
            guard caption.exists else { return "send sheet not shown" }
            caption.typeText("Sleeping belly up")
            return nil
        }
        shot("96f_send_just_tapped", app, after: 0) {
            guard send.exists else { return "send sheet not shown" }
            send.tap()
            return nil
        }
        shot("96g_send_1s", app, after: 0) { settle(1); return nil }
        shot("96h_send_3s", app, after: 0) { settle(2); return nil }
        app.terminate()

        // 通報: a reason chosen, then right after 「送る」.
        app = launch(fixture + ["--group-window-screens-fixture", "--group-window-hearts-fixture",
                                "--group-window-caption-fixture"])
        shot("96i_report_reason_chosen", app) {
            guard openFixtureWindow(app) else { return "「実家のまど」 did not open" }
            let tile = app.descendants(matching: .any).matching(identifier: "group-photo-tile-photo").firstMatch
            guard tile.waitForExistence(timeout: 15), tile.isHittable else { return "first tile not hittable" }
            tile.tap()
            let menu = app.buttons["Photo actions"].firstMatch
            guard menu.waitForExistence(timeout: 10) else { return "「…」 not found" }
            menu.tap()
            let report = app.buttons["group-photo-report"].firstMatch
            guard report.waitForExistence(timeout: 5) else { return "この写真を通報 not in 「…」" }
            report.tap()
            guard app.navigationBars["Report this photo"].waitForExistence(timeout: 10) else { return "report sheet did not open" }
            let reason = app.buttons["Inappropriate content"].firstMatch
            guard reason.waitForExistence(timeout: 5) else { return "reason row not found" }
            reason.tap()
            return nil
        }
        shot("96j_report_just_sent", app, after: 0) {
            let send = app.buttons["group-report-send"].firstMatch
            guard send.exists, send.isEnabled else { return "送る not enabled" }
            send.tap()
            return nil
        }
        shot("96k_report_sent_1s", app, after: 0) { settle(1); return nil }
        app.terminate()
    }

    @MainActor
    func test29InBetweenFamily() {
        // 家族の手帳: writing one item of 「この子のこと」 in a family.
        var app = launch(fixture + ["--app-store-screenshot-cat-care", "--family-report-replies-fixture"], tools: true)
        let field = app.descendants(matching: .any)["cat-care-temperament"].firstMatch
        let page = app.navigationBars["What helps and what to avoid"]
        shot("97a_notebook_item_keyboard_up", app, after: 0.3) {
            guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
            guard chooseHomeCat(app, Self.mike) else { return "cat page on この子 not found" }
            let card = app.descendants(matching: .any)["tools-cat-" + Self.mike].firstMatch
            guard card.waitForExistence(timeout: 10), reveal(card, app) else { return "「この子のこと」 card not found" }
            card.tap()
            let row = app.descendants(matching: .any)["cat-care-temperament-row"].firstMatch
            guard row.waitForExistence(timeout: 15), reveal(row, app, maximumSwipes: 14) else { return "「接し方」 row not found" }
            row.tap()
            guard page.waitForExistence(timeout: 10), field.waitForExistence(timeout: 5) else { return "text page did not open" }
            settle(0.8)
            field.tap()
            guard app.keyboards.firstMatch.waitForExistence(timeout: 6) else { return "keyboard did not come up" }
            return nil
        }
        shot("97b_notebook_item_typed", app, after: 0) {
            guard field.exists else { return "text page not shown" }
            field.typeText(" hides in the closet when visitors arrive")
            return nil
        }
        shot("97c_notebook_item_just_back", app, after: 0) {
            guard page.exists else { return "text page not shown" }
            page.buttons.element(boundBy: 0).tap()
            return nil
        }
        shot("97d_notebook_item_back_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // 家族の代表写真の通報: a reason chosen, then right after 「送る」.
        app = launchStress(76, names: ["-"], ["--cat-home-stress-family", "ミケ", "--cat-home-stress-family-photo"])
        shot("97e_family_report_reason_chosen", app) {
            if let reason = reachStressHome(app, waitingFor: "cat-home-choose-photo") { return reason }
            settle(1.5)
            if let reason = openFamilyPhotoMenu(app) { return reason }
            let report = app.buttons["family-photo-report"].firstMatch
            guard report.waitForExistence(timeout: 8) else { return "この写真を通報 not in 「…」" }
            report.tap()
            let reason = app.buttons["family-photo-report-reason-other"].firstMatch
            guard reason.waitForExistence(timeout: 8) else { return "report sheet did not open" }
            reason.tap()
            return nil
        }
        shot("97f_family_report_just_sent", app, after: 0) {
            let send = app.buttons["family-photo-report-send"].firstMatch
            guard send.exists, send.isEnabled else { return "送る not enabled" }
            send.tap()
            return nil
        }
        shot("97g_family_report_sent_1s", app, after: 0) { settle(1); return nil }
        app.terminate()
    }

    @MainActor
    func test30InBetweenWaiting() {
        // Plus: right after the purchase button (the no-charge fixture store).
        var app = openOfferFixture([], false)
        let purchase = app.buttons["membership-offer-purchase"]
        shot("98a_plus_just_tapped", app, after: 0) {
            guard purchase.waitForExistence(timeout: 15) else { return "Plus sheet did not open" }
            settle(1.5)
            guard reveal(purchase, app), purchase.isEnabled else { return "purchase button not usable" }
            purchase.tap()
            return nil
        }
        shot("98b_plus_1s", app, after: 0) { settle(1); return nil }
        app.terminate()
        app = openOfferFixture(["--membership-purchase-waiting"], false)
        let waiting = app.buttons["membership-offer-purchase"]
        shot("98c_plus_waiting_1s", app, after: 0) {
            guard waiting.waitForExistence(timeout: 15) else { return "Plus sheet did not open" }
            settle(1.5)
            guard reveal(waiting, app), waiting.isEnabled else { return "purchase button not usable" }
            waiting.tap()
            settle(1)
            return nil
        }
        app.terminate()

        // 自動保存: right after 「保存を始める」 until 保存済み.
        app = launch(["--app-records-ui-fixture"])
        shot("98d_autosave_just_started", app, after: 0) {
            let open = app.buttons["review-backup-entry"]
            guard open.waitForExistence(timeout: 20) else { return "app-records fixture did not start" }
            open.tap()
            let start = app.buttons["app-record-enable"]
            guard start.waitForExistence(timeout: 15), reveal(start, app, maximumSwipes: 8) else { return "「保存を始める」 not found" }
            settle(1)
            start.tap()
            return nil
        }
        shot("98e_autosave_1s", app, after: 0) { settle(1); return nil }
        shot("98f_autosave_3s", app, after: 0) { settle(2); return nil }
        app.terminate()

        // 外観: right after choosing the other appearance.
        app = launch(fixture + ["--group-window-screens-fixture"], tools: true)
        shot("98g_appearance_just_changed", app, after: 0) {
            if let reason = openSettings(app) { return reason }
            let appearance = app.buttons["settings-appearance"].firstMatch
            guard reveal(appearance, app, maximumSwipes: 16) else { return "外観 row not found" }
            appearance.tap()
            let other = app.buttons[reviewSet == "dark" ? "Light" : "Dark"].firstMatch
            guard other.waitForExistence(timeout: 6) else { return "appearance choices did not open" }
            other.tap()
            return nil
        }
        shot("98h_appearance_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // 起動直後: the first frames, before the photos are read.
        app = launch(fixture + ["--group-window-screens-fixture"], declinesPhotos: false)
        shot("98i_launch_first_frame", app, after: 0) { nil }
        shot("98j_launch_1s", app, after: 0) { settle(1); return nil }
        app.terminate()

        // 初回: the scan page while the photos are being looked through.
        app = launch(["--app-store-screenshot-fixture"], environment: ["NEKO_MAINLINE_ACCEPTANCE_CASE": "three"],
                     declinesPhotos: false)
        shot("98k_scan_first_frame", app, after: 0) { nil }
        shot("98l_scan_1s", app, after: 0) { settle(1); return nil }
        shot("98m_scan_3s", app, after: 0) { settle(2); return nil }
        app.terminate()
    }

    /// The Plus screen is up (its heading), settled for the capture.
    @MainActor
    private func offerScreenShown(_ app: XCUIApplication) -> String? {
        guard app.staticTexts["membership-offer-heading"].waitForExistence(timeout: 15) else { return "Plus screen did not open" }
        settle(2)
        return nil
    }

    /// From a fresh launch: the この子 tab, then its gear.
    @MainActor
    private func openSettings(_ app: XCUIApplication) -> String? {
        guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
        let gear = app.buttons["tools-settings-button"]
        guard gear.waitForExistence(timeout: 15) else { return "settings button not found" }
        for _ in 0..<8 where !gear.isHittable { app.swipeDown() }
        gear.tap()
        guard app.navigationBars["Settings"].waitForExistence(timeout: 10) else { return "settings did not open" }
        settle(1)
        return nil
    }

    /// One row of 設定 opened; nil once its page replaced 設定.
    @MainActor
    private func pushFromSettings(_ app: XCUIApplication, _ row: XCUIElement, _ what: String) -> String? {
        let title = app.navigationBars["Settings"]
        guard title.exists else { return "settings not shown" }
        guard reveal(row, app, maximumSwipes: 16) else { return what + " row not found" }
        row.tap()
        guard title.waitForNonExistence(timeout: 10) else { return what + " page did not open" }
        settle(1.5)
        return nil
    }

    /// The largest accessibility size: the fixture root's own switch (it
    /// sets the size itself) and the system setting for the other fixtures.
    private func textSize(_ large: Bool) -> [String] {
        large ? ["--ux-large-text", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []
    }

    /// `name` at the standard size, `name_ax5` at the largest.
    @MainActor
    private func variantShot(_ name: String, _ large: Bool, _ app: XCUIApplication, _ reach: () -> String?) {
        shot(large ? name + "_ax5" : name, app, reach)
    }

    /// 「この子のこと」 of the family cat on screen, then its 「…」 open.
    @MainActor
    private func openFamilyPhotoMenu(_ app: XCUIApplication) -> String? {
        let about = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tools-family-cat-")).firstMatch
        guard about.waitForExistence(timeout: 10), reveal(about, app) else { return "この子のこと not found" }
        about.tap()
        let more = app.buttons["cat-care-more-menu"].firstMatch
        guard more.waitForExistence(timeout: 15) else { return "「…」 not found" }
        more.tap()
        return nil
    }

    /// One stress scenario (AppStoreScreenshotFixture.CatHomeStress).
    @MainActor
    private func launchStress(_ scenario: Int, names: [String], _ extra: [String] = []) -> XCUIApplication {
        launch(fixture + ["--cat-home-stress", "--cat-home-stress-scenario", String(scenario),
                          "--cat-home-stress-names", names.joined(separator: "|")] + extra, tools: true)
    }

    /// The この子 tab with the first cat's page; nil when it is on screen.
    @MainActor
    private func reachStressHome(_ app: XCUIApplication, waitingFor identifier: String? = nil) -> String? {
        guard tapTab(app, "main-tab-tools", "Your cat") else { return "この子 tab not found" }
        guard app.descendants(matching: .any)["cat-home-hero"].firstMatch.waitForExistence(timeout: 15) else {
            return "cat page not found"
        }
        if let identifier,
           !app.descendants(matching: .any)[identifier].firstMatch.waitForExistence(timeout: 12) {
            return "\(identifier) did not appear"
        }
        settle(2)
        return nil
    }

    /// The cat menu open over the page (every cat; five cats or more).
    @MainActor
    private func openStressMenu(_ app: XCUIApplication) -> String? {
        let menu = app.buttons["tools-cat-menu"]
        guard menu.waitForExistence(timeout: 10), menu.isHittable else { return "cat menu button not hittable" }
        menu.tap()
        let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tools-cat-menu-")).firstMatch
        guard item.waitForExistence(timeout: 6) else { return "cat menu did not open" }
        settle(1)
        return nil
    }

    /// The page after the last cat, where a cat is added (11/14).
    @MainActor
    private func showStressAddPage(_ app: XCUIApplication) -> String? {
        let add = app.buttons["cat-home-add"]
        for _ in 0..<13 where !(add.exists && add.isHittable) {
            app.swipeLeft()
            _ = add.waitForExistence(timeout: 2)
        }
        guard add.exists, add.isHittable else { return "add page not reached" }
        settle(1.5)
        return nil
    }

    // MARK: - Helpers

    private var fixture: [String] {
        ["--app-store-screenshot-fixture", "--review-public-presentation"]
    }

    /// Launches with the set's appearance; retries once when the launch does
    /// not reach the foreground (a known Simulator flake on hosted runners).
    @MainActor
    private func launch(_ arguments: [String], environment: [String: String] = [:],
                        tools: Bool = false, declinesPhotos: Bool = true, english: Bool = true, region: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        let appearance = reviewSet == "dark" ? "dark" : "light"
        let locale = (english ? "en_" : "ja_") + (region ?? (english ? "US" : "JP"))
        app.launchArguments = ["-AppleLanguages", english ? "(en)" : "(ja)", "-AppleLocale", locale,
                               "-app.appearance.v1", appearance] + arguments
        if appearance == "dark", arguments.contains("--app-store-screenshot-fixture") {
            app.launchArguments.append("--tools-hub-dark")
        }
        var environment = environment
        if tools { environment["NEKO_UX_RECOVERY_CASE"] = "tool-profiles" }
        if english {
            app.launchArguments.append("--english-review-capture")
            environment["NEKO_REVIEW_DISPLAY_PRICE"] = "$4.99"
        }
        app.launchEnvironment = environment
        for attempt in 0..<2 {
            app.launch()
            if app.wait(for: .runningForeground, timeout: 45) { break }
            note("launch attempt \(attempt + 1) did not reach the foreground")
            app.terminate()
        }
        if declinesPhotos { declinePhotosPrompt() }
        return app
    }

    /// One screen: `reach` brings it up (nil) or says why it could not.
    /// `after`: the pause before the capture (short for in-between moments).
    @MainActor
    private func shot(_ name: String, _ app: XCUIApplication, after pause: TimeInterval = 0.6,
                      _ reach: () -> String?) {
        if let reason = reach() {
            guard wants(name) else { return }
            let attachment = XCTAttachment(string: reason + "\n\n" + app.debugDescription)
            attachment.name = "review-missing__\(name)__end"
            attachment.lifetime = .keepAlways
            add(attachment)
            let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screen.name = "review-debug__\(name)__end"
            screen.lifetime = .keepAlways
            add(screen)
            return
        }
        guard wants(name) else { return }
        if pause > 0 { RunLoop.current.run(until: Date().addingTimeInterval(pause)) }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "review-shot__\(name)__end"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func wants(_ name: String) -> Bool {
        true // Review the whole selected English flow on the compact phone too.
    }

    private func note(_ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "review-note"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    private func declinePhotosPrompt(timeout: TimeInterval = 2) {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        guard alert.waitForExistence(timeout: timeout) else { return }
        let deny = alert.buttons.matching(NSPredicate(format: "label IN %@",
                                                      ["Don’t Allow", "Don't Allow", "許可しない"])).firstMatch
        if deny.exists { deny.tap() }
    }

    @MainActor
    private func tapTab(_ app: XCUIApplication, _ identifier: String, _ label: String) -> Bool {
        let labelled = app.tabBars.buttons[label].firstMatch
        if labelled.waitForExistence(timeout: 3) { labelled.tap(); return true }
        let identified = app.buttons[identifier].firstMatch
        if identified.waitForExistence(timeout: 15) { identified.tap(); return true }
        return false
    }

    /// From a fresh launch: the この子 tab, ミケ's page (the tools open for
    /// the page's cat), then one tool's button.
    @MainActor
    private func openTool(_ app: XCUIApplication, _ tile: String, cat: String? = ReviewScreenshotUITests.mike) -> Bool {
        guard tapTab(app, "main-tab-tools", "Your cat") else { return false }
        if let cat { _ = chooseHomeCat(app, cat) }
        let button = app.buttons[tile]
        guard button.waitForExistence(timeout: 15), reveal(button, app) else { return false }
        button.tap()
        return true
    }

    /// 11/14: a cat's page on この子 is reached by swiping (the round cat
    /// menu shows only from five cats). The cat's 「この子のこと」 row is found
    /// only on the page on screen. Swipes toward the add page first, then
    /// back; at most 13 pages each way.
    @MainActor
    private func chooseHomeCat(_ app: XCUIApplication, _ identifier: String) -> Bool {
        guard swipeToHomeCat(app, identifier) else { return false }
        settle(0.8)
        return true
    }

    @MainActor
    private func swipeToHomeCat(_ app: XCUIApplication, _ identifier: String) -> Bool {
        let row = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", ["tools-cat-" + identifier, "tools-family-cat-" + identifier])).firstMatch
        _ = app.descendants(matching: .any)["cat-home-hero"].firstMatch.waitForExistence(timeout: 10)
        if row.waitForExistence(timeout: 2) { return true }
        let add = app.buttons["cat-home-add"]
        for _ in 0..<13 where !add.exists {
            app.swipeLeft()
            if row.waitForExistence(timeout: 2) { return true }
        }
        for _ in 0..<13 {
            app.swipeRight()
            if row.waitForExistence(timeout: 2) { return true }
        }
        return false
    }

    @MainActor
    private func anyIdentifier(_ app: XCUIApplication, _ identifiers: [String]) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", identifiers)).firstMatch
    }

    @MainActor
    private func tapIfPresent(_ element: XCUIElement) {
        if element.waitForExistence(timeout: 5), element.isHittable { element.tap() }
    }

    /// Swipes up, then down, until the element can be tapped.
    @MainActor
    private func reveal(_ element: XCUIElement, _ app: XCUIApplication, maximumSwipes: Int = 8) -> Bool {
        if element.exists, element.isHittable { return true }
        for _ in 0..<maximumSwipes {
            app.swipeUp(velocity: .slow)
            if element.exists, element.isHittable { return true }
        }
        for _ in 0..<(maximumSwipes * 2) {
            app.swipeDown(velocity: .slow)
            if element.exists, element.isHittable { return true }
        }
        return false
    }

    /// Scrolls to the end: until `until` is on screen, then twice more so
    /// the list rests at its very end (where the fixed bars meet the last rows).
    @MainActor
    private func scrollToEnd(_ app: XCUIApplication, until element: XCUIElement? = nil, maximumSwipes: Int = 10) {
        for _ in 0..<maximumSwipes {
            if let element, element.exists, element.isHittable { break }
            app.swipeUp()
        }
        app.swipeUp(); app.swipeUp()
        settle(1.2)
    }

    @MainActor
    private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.waitForExistence(timeout: 5) { button.tap() }
        settle(0.8)
    }

    @MainActor
    private func closeTop(_ app: XCUIApplication) {
        for label in ["Close", "Done", "Cancel"] {
            let button = app.buttons[label].firstMatch
            if button.exists, button.isHittable { button.tap(); settle(0.8); return }
        }
        app.swipeDown(velocity: .fast)
        settle(0.8)
    }

    @MainActor
    private func closeKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        let close = app.buttons["Dismiss keyboard"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() }
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
    }

    @MainActor
    private func waitForFixturePhotos(_ app: XCUIApplication, _ numbers: [Int]) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        repeat {
            if numbers.allSatisfy({ fixturePhotoLoaded(app, $0) }) { settle(0.3); return true }
            settle(0.2)
        } while Date() < deadline
        return false
    }

    @MainActor
    private func waitForAnyFixturePhoto(_ app: XCUIApplication, _ numbers: [Int]) -> Bool {
        let deadline = Date().addingTimeInterval(15)
        repeat {
            if numbers.contains(where: { fixturePhotoLoaded(app, $0) }) { settle(0.3); return true }
            settle(0.2)
        } while Date() < deadline
        return false
    }

    @MainActor
    private func fixturePhotoLoaded(_ app: XCUIApplication, _ number: Int) -> Bool {
        app.descendants(matching: .any)
            .matching(identifier: "app-store-screenshot-fixture-photo-loaded-app-store-screenshot-fixture-\(number)")
            .count >= 1
    }
}
