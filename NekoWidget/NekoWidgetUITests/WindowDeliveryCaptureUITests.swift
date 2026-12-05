#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
import XCTest

@MainActor
final class WindowDeliveryCaptureUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"] + arguments
        app.launch()
        return app
    }

    private func tapTab(_ app: XCUIApplication, _ identifier: String, _ label: String) -> Bool {
        let named = app.buttons[identifier].firstMatch
        let button = named.exists ? named : app.tabBars.buttons[label].firstMatch
        guard button.waitForExistence(timeout: 12) else { return false }
        button.tap()
        return true
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "review-shot__\(name)__end"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Real tab, PhotoKit asset, system share sheet and extension. Only the relay is synthetic.
    @MainActor
    func test31WindowDelivery() throws {
        let base = ["--app-store-screenshot-fixture", "--review-public-presentation", "--group-window-screens-fixture", "--mado-delivery-capture"]
        for count in [1, 2] {
            let app = launch(base + (count == 2 ? ["--two-windows"] : []))
            // The last tab is remembered. Establish the same starting point before counting.
            _ = tapTab(app, "main-tab-photos", "写真")
            XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
            var taps = ["まどタブ"]
            if count == 2 {
                let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "猫友のまど")).firstMatch
                XCTAssertTrue(room.waitForExistence(timeout: 15))
                shot("delivery_two", app)
                room.tap(); taps.append("猫友のまど")
            }
            let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-recent-")).firstMatch
            guard recent.waitForExistence(timeout: 15) else { XCTFail("Missing recent photo: " + app.debugDescription); return }
            if count == 1 { shot("delivery_one", app) }
            recent.tap(); taps.append("写真")
            let send = app.buttons["group-library-delivery-send"]
            guard send.waitForExistence(timeout: 15), send.isEnabled else { XCTFail("Missing confirmation: " + app.debugDescription); return }
            if count == 1 { shot("delivery_confirm", app) }
            send.tap(); taps.append("届ける")
            XCTAssertTrue(app.staticTexts["届けました"].waitForExistence(timeout: 12))
            print("TAPS app rooms=\(count) count=\(taps.count) \(taps.joined(separator: " → "))")
            let back = app.navigationBars.buttons.element(boundBy: 0)
            back.tap()
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "実家のまど")).firstMatch.waitForExistence(timeout: 10))
            app.terminate()
            if count == 1 {
                let empty = launch(base + ["--no-recent-cat"])
                _ = tapTab(empty, "main-tab-photos", "写真")
                XCTAssertTrue(tapTab(empty, "main-tab-windows", "まど"))
                XCTAssertTrue(empty.buttons["group-window-send-photo"].waitForExistence(timeout: 15))
                XCTAssertTrue(empty.buttons["group-window-open-members"].waitForExistence(timeout: 15))
                shot("delivery_no_recents", empty)
                empty.terminate()
            }
        }
    }

    func testPhotosShareOneWindow() throws { try measurePhotosShare(count: 1) }
    func testPhotosShareTwoWindows() throws { try measurePhotosShare(count: 2) }

    private func measurePhotosShare(count: Int) throws {
        let base = ["--app-store-screenshot-fixture", "--review-public-presentation", "--group-window-screens-fixture", "--mado-delivery-capture"]
        let app = launch(base + (count == 2 ? ["--two-windows"] : []))
        _ = tapTab(app, "main-tab-photos", "写真")
        XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
        if count == 2 {
            let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "猫友のまど")).firstMatch
            XCTAssertTrue(room.waitForExistence(timeout: 12))
            room.tap()
        }
        // Establish a genuine previous delivery before opening Photos.
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-recent-")).firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 15))
        recent.tap()
        let send = app.buttons["group-library-delivery-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 15))
        send.tap()
        XCTAssertTrue(app.staticTexts["届けました"].waitForExistence(timeout: 12))
        try exercisePhotosShare(count: count)
    }

    @MainActor private func exercisePhotosShare(count: Int) throws {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        addTeardownBlock {
            let result = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            result.name = "Photos simulator at end of test"
            result.lifetime = .deleteOnSuccess
            self.add(result)
        }
        photos.launch()
        // Photos first-run prompts and choosing the source photo precede the measured route.
        for title in ["続ける", "開始", "Continue", "Get Started"] {
            let button = photos.buttons[title].firstMatch
            if button.exists && button.isHittable { button.tap() }
        }
        let share = photos.buttons.matching(NSPredicate(format: "identifier == 'Share' OR label == '共有' OR label == 'Share'")).firstMatch
        if !share.exists {
            for title in ["ライブラリ", "Library"] {
                let tab = photos.buttons[title].firstMatch
                if tab.exists && tab.isHittable { tab.tap(); break }
            }
            let cell = photos.collectionViews.cells.firstMatch
            guard cell.waitForExistence(timeout: 12) else { XCTFail("No Photos cell: " + photos.debugDescription); return }
            cell.tap()
        }
        guard share.waitForExistence(timeout: 10) else { XCTFail("No Photos Share action: " + photos.debugDescription); return }
        share.tap()
        let activities = photos.descendants(matching: .any)
        let roomName = count == 1 ? "実家のまど" : "猫友のまど"
        let suggestion = photos.buttons.matching(NSPredicate(format: "label CONTAINS %@", roomName)).firstMatch
        let appName = NSPredicate(format: "label == %@ OR label == %@", "ねこのまど", "NekoWidget")
        let direct = activities.matching(appName).firstMatch
        _ = photos.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "コピー", "Copy")).firstMatch.waitForExistence(timeout: 4)
        if count == 1 { shot("delivery_system", photos) }
        if suggestion.exists && suggestion.isHittable {
            suggestion.tap()
            guard photos.buttons["group-share-send"].waitForExistence(timeout: 10) else { XCTFail("Suggestion did not resolve"); return }
            XCTAssertTrue(photos.buttons["group-share-destination"].label.contains(roomName))
            photos.buttons["group-share-send"].tap()
            print("TAPS suggestion rooms=\(count) count=3")
            XCTAssertTrue(share.waitForExistence(timeout: 10))
            share.tap()
        } else {
            print("SUGGESTION absent rooms=\(count)")
        }
        var taps = ["共有"]
        if !(direct.exists && direct.isHittable) {
            let more = photos.buttons.matching(NSPredicate(format: "label == 'その他' OR label == 'More'")).firstMatch
            if !more.exists || !more.isHittable {
                // The activities row scrolls independently from the actions below.
                let row = photos.collectionViews.matching(NSPredicate(format: "identifier CONTAINS[c] 'activit'")).firstMatch
                if row.exists { row.swipeLeft() }
            }
            if more.exists && more.isHittable { more.tap(); taps.append("その他") }
        }
        guard direct.waitForExistence(timeout: 8), direct.isHittable else {
            XCTFail("Share extension not reachable: " + photos.debugDescription); return
        }
        direct.tap(); taps.append("ねこのまど")
        let send = photos.buttons["group-share-send"]
        guard send.waitForExistence(timeout: 10) else { XCTFail("Share composer did not open: " + photos.debugDescription); return }
        XCTAssertTrue(photos.buttons["group-share-destination"].label.contains(roomName))
        if count == 1 { shot("delivery_share", photos) }
        send.tap(); taps.append("届ける")
        print("TAPS share-app rooms=\(count) count=\(taps.count) \(taps.joined(separator: " → "))")
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        photos.terminate()
    }

}
#endif
