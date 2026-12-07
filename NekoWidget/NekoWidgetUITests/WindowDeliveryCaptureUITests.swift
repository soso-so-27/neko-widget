import XCTest

#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)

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
        let native = app.tabBars.buttons[label].firstMatch
        let button = native.waitForExistence(timeout: 5) ? native : app.buttons[identifier].firstMatch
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

    private let base = ["--app-store-screenshot-fixture", "--review-public-presentation",
                        "--group-window-screens-fixture", "--mado-delivery-capture"]

    func test31WindowDelivery() throws { try measureApp(count: 1) }
    func testAppTwoWindows() throws { try measureApp(count: 2) }

    private func measureApp(count: Int) throws {
        let app = launch(base + ["--capture-prior-delivery"] + (count == 2 ? ["--two-windows"] : []))
        // The last tab is remembered. Establish the same starting point before counting.
        XCTAssertTrue(tapTab(app, "main-tab-photos", "写真"))
        XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
        var taps = ["まどタブ"]
        if count == 2 {
            let room = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "猫友のまど")).firstMatch
            XCTAssertTrue(room.waitForExistence(timeout: 15), app.debugDescription)
            shot("delivery_two", app)
            room.tap(); taps.append("猫友のまど")
        }
        let plus = app.buttons["group-window-send-photo"]
        XCTAssertTrue(plus.waitForExistence(timeout: 15))
        plus.tap(); taps.append("あなたの＋")
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-recent-")).firstMatch
        guard recent.waitForExistence(timeout: 15) else {
            let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screen.name = "review-debug__delivery_one__end"
            screen.lifetime = .keepAlways
            add(screen)
            XCTFail("Missing recent photo: " + app.debugDescription); return
        }
        if count == 1 {
            shot("delivery_one", app)
            XCTAssertTrue(app.navigationBars["届ける写真を選ぶ"].exists)
            XCTAssertTrue(app.buttons["ほかの写真"].isHittable)
            let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-recent-"))
            XCTAssertEqual(candidates.allElementsBoundByIndex.map(\.identifier),
                           [7, 8, 9].map { "group-window-recent-app-store-screenshot-fixture-\($0)" })
        }
        recent.tap(); taps.append("写真")
        let send = app.buttons["group-library-delivery-send"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: send)
        guard XCTWaiter.wait(for: [ready], timeout: 15) == .completed else { XCTFail("Missing confirmation: " + app.debugDescription); return }
        if count == 1 { shot("delivery_confirm", app) }
        send.tap(); taps.append("届ける")
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "届けました")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), app.debugDescription)
        if count == 1 { shot("delivery_done", app) }
        print("TAPS app rooms=\(count) count=\(taps.count) \(taps.joined(separator: " → "))")
    }

    func test39WindowCamera() {
        func open(_ extra: [String], scene: String = "family") -> XCUIApplication {
            let app = launch(base + ["--capture-prior-delivery", "--today-scene=" + scene] + extra)
            XCTAssertTrue(tapTab(app, "main-tab-photos", "写真"))
            XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
            XCTAssertTrue(app.buttons["group-window-send-photo"].waitForExistence(timeout: 15), app.debugDescription)
            return app
        }

        let empty = open(["--window-camera-fixture"], scene: "waiting")
        XCTAssertTrue(empty.staticTexts["まだ写真はありません"].waitForExistence(timeout: 15))
        XCTAssertTrue(empty.buttons["group-window-camera"].isHittable)
        XCTAssertTrue(empty.buttons["group-window-send-photo"].isHittable)
        shot("camera_entry_empty", empty)
        empty.terminate()

        let plain = open([])
        XCTAssertFalse(plain.buttons["group-window-camera"].exists)
        XCTAssertTrue(plain.buttons["group-today-photo-fixture-mother"].waitForExistence(timeout: 15))
        let singlePhoto = plain.buttons["group-window-send-photo"]
        XCTAssertTrue(singlePhoto.isHittable)
        let singleFrame = singlePhoto.frame
        shot("camera_entry_photos_only", plain)
        plain.terminate()

        let app = open(["--window-camera-fixture"])
        let camera = app.buttons["group-window-camera"]
        XCTAssertTrue(camera.isHittable)
        let photo = app.buttons["group-window-send-photo"]
        XCTAssertTrue(photo.isHittable)
        XCTAssertTrue(app.buttons["group-today-photo-fixture-mother"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["group-today-photo-fixture-owner"].exists)
        let card = app.buttons["group-photo-tile-photo"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertEqual(camera.frame.minX, card.frame.minX, accuracy: 1)
        XCTAssertEqual(photo.frame.maxX, card.frame.maxX, accuracy: 1)
        XCTAssertEqual(camera.frame.midY, photo.frame.midY, accuracy: 1)
        XCTAssertEqual(camera.frame.width, photo.frame.width, accuracy: 1)
        XCTAssertEqual(singleFrame.minX, camera.frame.minX, accuracy: 1)
        XCTAssertEqual(singleFrame.width, camera.frame.width, accuracy: 1)
        let standardHeight = camera.frame.height
        XCTAssertEqual(standardHeight, 48, accuracy: 1)
        shot("camera_entry", app)
        camera.tap()
        app.buttons["fixture-take-photo"].tap()
        let send = app.buttons["group-window-send-confirm"]
        XCTAssertTrue(send.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["group-window-send-caption"].firstMatch.exists)
        shot("camera_confirm", app)
        send.tap()
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "届けました")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["group-today-photo-fixture-owner"].waitForExistence(timeout: 15))
        app.terminate()

        let denied = open(["--window-camera-fixture", "--window-camera-denied"])
        denied.buttons["group-window-camera"].tap()
        let alert = denied.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["設定を開く"].isHittable)
        XCTAssertTrue(alert.staticTexts["カメラを使うには、設定でカメラを許可してください。"].exists)
        shot("camera_denied", denied)
        alert.buttons["キャンセル"].tap()
        denied.buttons["group-window-send-photo"].tap()
        let choice = denied.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@", "group-window-cat-photo-", "group-window-recent-"
        )).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 15), denied.debugDescription)
        choice.tap()
        let librarySend = denied.buttons["group-library-delivery-send"]
        XCTAssertTrue(librarySend.waitForExistence(timeout: 15), denied.debugDescription)
        librarySend.tap()
        let libraryDone = denied.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "届けました")).firstMatch
        XCTAssertTrue(libraryDone.waitForExistence(timeout: 15), denied.debugDescription)
        denied.terminate()

        let large = open(["--window-camera-fixture", "--ux-large-text", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let largeCamera = large.buttons["group-window-camera"]
        let largePhoto = large.buttons["group-window-send-photo"]
        XCTAssertTrue(largeCamera.isHittable && largePhoto.isHittable)
        XCTAssertGreaterThan(largeCamera.frame.height, standardHeight)
        XCTAssertEqual(largeCamera.frame.width, largePhoto.frame.width, accuracy: 1)
        XCTAssertFalse(largeCamera.frame.intersects(largePhoto.frame))
        XCTAssertTrue(large.frame.contains(largeCamera.frame) && large.frame.contains(largePhoto.frame))
        shot("camera_entry_ax5", large)
    }


    private func studyCard(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", name + "、", "人")).firstMatch
    }

    private func studyList(_ variant: String, _ count: Int, large: Bool = false, keep: Bool = false) -> XCUIApplication {
        var args = base + ["--list-study=" + variant, "--capture-prior-delivery", "--window-camera-fixture"]
        if count == 3 { args.append("--three-rooms") }
        if count == 6 { args.append("--six-rooms") }
        if large { args += ["--ux-large-text", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if keep { args.append("--keep-detail-entry") }
        let app = launch(args)
        XCTAssertTrue(tapTab(app, "main-tab-photos", "写真"))
        XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
        if variant == "now", count == 1 {
            let detail = app.navigationBars["実家のまど"]
            XCTAssertTrue(detail.waitForExistence(timeout: 15))
            detail.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(studyCard("実家のまど", app).waitForExistence(timeout: 15), app.debugDescription)
        return app
    }

    func test40WindowList() {
        let names = ["実家のまど", "猫友のまど", "わが家のまど", "姉のまど", "祖父母のまど", "友だちのまど"]
        for count in [1, 3, 6] {
            for variant in ["now", "A", "B"] {
                for large in [false, true] {
                    let app = studyList(variant, count, large: large)
                    let first = studyCard(names[0], app), last = studyCard(names[count - 1], app)
                    let name = "\(variant)_\(count)" + (large ? "_ax5" : "")
                    shot(name, app)
                    print("TAPS LAYOUT \(name) width=\(first.frame.width) card=\(first.frame.height) span=\(last.frame.maxY - first.frame.minY)")
                    if count == 6 && !large {
                        for _ in 0..<6 where !last.isHittable { app.swipeUp() }
                        XCTAssertTrue(last.isHittable)
                        shot("\(variant)_6_scroll", app)
                    }
                    app.terminate()
                }
            }
        }
        for keep in [false, true] {
            let app = studyList("A", 3, keep: keep)
            studyCard(names[0], app).tap()
            XCTAssertTrue(app.navigationBars[names[0]].waitForExistence(timeout: 12))
            if keep { XCTAssertTrue(app.buttons["group-window-camera"].waitForExistence(timeout: 10)) }
            else { XCTAssertFalse(app.buttons["group-window-camera"].exists) }
            shot(keep ? "A_detail_keep" : "A_detail_remove", app)
            app.terminate()
        }
    }

    func test41WindowListActions() {
        // On this fresh simulator create rooms only in ascending order. All
        // 1-room and 3-room comparisons then have identical former-room history.
        for count in [1, 3] {
            for variant in ["A", "B"] {
                for large in [false, true] {
                    let app = studyList(variant, count, large: large)
                    XCTAssertFalse(app.staticTexts["前のまど"].exists)
                    shot("\(variant)_\(count)" + (large ? "_ax5" : ""), app)
                    app.terminate()
                }
            }
        }
        exerciseStudyActions()
    }

    private func exerciseStudyActions() {
        for variant in ["A", "B"] {
            for count in [1, 3] {
                let app = studyList(variant, count)
                for camera in [false, true] {
                    if variant == "A" {
                        let room = count == 3 ? "猫友のまど" : "実家のまど"
                        let button = app.buttons.matching(NSPredicate(format: "label == %@", room + "、" + (camera ? "カメラ" : "写真"))).firstMatch
                        for _ in 0..<3 where !button.isHittable { app.swipeUp() }
                        XCTAssertTrue(button.isHittable, app.debugDescription)
                        button.tap()
                    } else {
                        app.navigationBars.buttons["届ける"].firstMatch.tap()
                        if count == 3 && !camera { shot("B_menu", app) }
                        app.buttons[camera ? "カメラ" : "写真"].firstMatch.tap()
                    }
                    app.buttons[camera ? "study-shutter" : "study-photo-1"].tap()
                    let send = app.buttons["study-send"]
                    XCTAssertTrue(send.waitForExistence(timeout: 8))
                    if variant == "B" && count == 3 {
                        let first = app.buttons["study-destination-fixture-window"]
                        let second = app.buttons["study-destination-study-room-2"]
                        XCTAssertTrue(first.exists && second.exists)
                        XCTAssertTrue(first.isSelected, app.debugDescription)
                        shot(camera ? "B_previous" : "B_destinations", app)
                        if !camera {
                            second.tap()
                            XCTAssertTrue(first.isSelected && second.isSelected)
                            shot("B_multiple", app)
                        }
                    } else {
                        XCTAssertFalse(app.buttons["study-destination-fixture-window"].exists)
                    }
                    send.tap()
                    XCTAssertTrue(app.descendants(matching: .any)["study-done"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
                    app.buttons["閉じる"].firstMatch.tap()
                }
                app.terminate()
            }
        }
    }

    func test32TodayWindow() {
        for scene in ["waiting", "family", "many", "paused"] {
            let app = launch(base + ["--capture-prior-delivery", "--today-scene=" + scene])
            XCTAssertTrue(tapTab(app, "main-tab-photos", "写真"))
            XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
            XCTAssertTrue(app.navigationBars["実家のまど"].waitForExistence(timeout: 15))
            let plus = app.buttons["group-window-send-photo"]
            let mother = app.buttons["group-today-photo-fixture-mother"]
            switch scene {
            case "waiting":
                XCTAssertTrue(plus.waitForExistence(timeout: 15))
                XCTAssertTrue(app.staticTexts["まだ写真はありません"].waitForExistence(timeout: 15))
                XCTAssertFalse(mother.exists)
                shot("01_waiting", app)
            case "family":
                XCTAssertTrue(mother.waitForExistence(timeout: 15))
                XCTAssertEqual(mother.label, "お母さん、きょう届けました")
                shot("02_mother", app)
                plus.tap()
                let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-recent-"))
                XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 15))
                XCTAssertEqual(candidates.allElementsBoundByIndex.map(\.identifier),
                               [7, 8, 9].map { "group-window-recent-app-store-screenshot-fixture-\($0)" })
                XCTAssertTrue(app.buttons["ほかの写真"].isHittable)
                shot("06_picker", app)
                candidates.firstMatch.tap()
                let send = app.buttons["group-library-delivery-send"]
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: send)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
                send.tap()
                let own = app.buttons["group-today-photo-fixture-owner"]
                XCTAssertTrue(own.waitForExistence(timeout: 20))
                XCTAssertEqual(own.label, "あなた、きょう届けました")
                XCTAssertTrue(plus.waitForExistence(timeout: 5))
                shot("03_self", app)
                plus.tap()
                XCTAssertTrue(app.navigationBars["届ける写真を選ぶ"].waitForExistence(timeout: 5))
                app.buttons["キャンセル"].tap()
                mother.tap()
                let tile = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                            "group-photo-tile-photo", "お母さん")).firstMatch
                XCTAssertTrue(tile.isHittable)
            case "many":
                XCTAssertTrue(mother.waitForExistence(timeout: 15))
                let last = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "さくら、きょうはまだ")).firstMatch
                XCTAssertFalse(last.isHittable)
                shot("04_eight", app)
                // Drag within the member row, leaving the photo feed at the top.
                let y = mother.frame.midY / app.frame.height
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: y)).press(forDuration: 0.15,
                    thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: y)))
                XCTAssertTrue(last.isHittable)
            default:
                XCTAssertTrue(app.staticTexts["このまどは止まっています"].waitForExistence(timeout: 15))
                XCTAssertTrue(mother.waitForExistence(timeout: 15))
                XCTAssertFalse(plus.exists)
                shot("05_paused", app)
            }
            app.terminate()
        }
    }

    func testAppWithoutRecentPhotos() {
        let app = launch(base + ["--no-recent-cat"])
        _ = tapTab(app, "main-tab-photos", "写真")
        XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
        guard app.buttons["group-window-send-photo"].waitForExistence(timeout: 15) else {
            XCTFail("Missing fallback: " + app.debugDescription); return
        }
        XCTAssertTrue(app.buttons["group-window-open-members"].exists)
        shot("delivery_no_recents", app)
    }

    func testPhotosShareOneWindow() throws { try measurePhotosShare(count: 1) }
    func testPhotosShareTwoWindows() throws { try measurePhotosShare(count: 2) }

    func testHostedShareOneWindow() { checkHostedShare(count: 1) }
    func testHostedShareTwoWindows() { checkHostedShare(count: 2) }

    private func checkHostedShare(count: Int) {
        let app = launch(base + ["--capture-share-composer"] + (count == 2 ? ["--two-windows"] : []))
        let destination = app.buttons["group-share-destination"]
        XCTAssertTrue(destination.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(destination.label.contains(count == 1 ? "実家のまど" : "猫友のまど"))
        let send = app.buttons["group-share-send"]
        let name = count == 1 ? "share_one" : "share_previous"
        shot(name, app)
        if !send.isHittable {
            app.swipeUp()
            shot(name + "_bottom", app)
        }
        XCTAssertTrue(send.isEnabled && send.isHittable, app.debugDescription)
        // Check the number of eligible destinations only after photographing the untouched initial screen.
        app.buttons["戻る"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-share-window-"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, count)
    }

    private func measurePhotosShare(count: Int) throws {
        // The host seeds the synthetic prior delivery and calls the real SiriKit API.
        // Measuring Photos does not depend on first completing another UI test.
        let app = launch(base + ["--capture-prior-delivery"] + (count == 2 ? ["--two-windows"] : []))
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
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
        let welcome = photos.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS[c] %@", "新機能", "What's New")).firstMatch
        if welcome.waitForExistence(timeout: 4) {
            let action = photos.buttons.matching(NSPredicate(format: "label IN %@", ["続ける", "開始", "使ってみる", "完了", "Continue", "Get Started"])).firstMatch
            if action.exists && action.isHittable { action.tap() }
            else {
                let top = photos.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
                top.press(forDuration: 0.1, thenDragTo: photos.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.94)))
                if welcome.exists && welcome.isHittable {
                    photos.swipeUp()
                    if action.exists && action.isHittable { action.tap() }
                }
            }
        }
        let share = photos.buttons.matching(NSPredicate(format: "identifier == 'Share' OR label == '共有' OR label == 'Share'")).firstMatch
        if !share.exists {
            for title in ["ライブラリ", "Library"] {
                let tab = photos.buttons[title].firstMatch
                if tab.exists && tab.isHittable { tab.tap(); break }
            }
            let images = photos.images.matching(identifier: "PXGGridLayout-Info")
            guard images.firstMatch.waitForExistence(timeout: 12), let latest = images.allElementsBoundByIndex.last else {
                XCTFail("No Photos grid images: " + photos.debugDescription); return
            }
            latest.tap()
        }
        guard share.waitForExistence(timeout: 10) else { XCTFail("No Photos Share action: " + photos.debugDescription); return }
        share.tap()
        let activities = photos.descendants(matching: .any)
        let roomName = count == 1 ? "実家のまど" : "猫友のまど"
        let suggestion = photos.buttons.matching(NSPredicate(format: "label CONTAINS %@", roomName)).firstMatch
        let appName = NSPredicate(format: "label == %@ OR label == %@ OR label == %@", "ねこのまど", "NekoWidget", "Neko Mado")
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
        let more = activities.matching(NSPredicate(format: "label == 'その他' OR label == 'More' OR label == 'その他のアプリ'")).firstMatch
        let knownApp = activities.matching(NSPredicate(format: "label IN %@", ["AirDrop", "メッセージ", "メール", "Messages", "Mail"])).firstMatch
        for _ in 0..<4 {
            if direct.exists && direct.isHittable { break }
            if more.exists && more.isHittable { more.tap(); taps.append("その他"); break }
            guard knownApp.exists, !knownApp.frame.isEmpty else { break }
            let y = knownApp.frame.midY / photos.frame.height
            let start = photos.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: y))
            start.press(forDuration: 0.1, thenDragTo: photos.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: y)))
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

final class GroupSharePreviewUITests: XCTestCase {
    /// The relay fixture returns no photos. The magenta JPEG exists only in
    /// the local handoff, so a successful network fetch cannot satisfy this test.
    @MainActor func testShareSheetPhotoBeforeFetch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP", "--app-store-screenshot-fixture",
                               "--review-public-presentation", "--group-window-screens-fixture", "--share-preview-fixture"]
        app.launch()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 2) {
            let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "許可しない"])).firstMatch
            if deny.exists { deny.tap() }
        }
        let nativeTab = app.tabBars.buttons["まど"]
        let tab = nativeTab.exists ? nativeTab : app.buttons["main-tab-windows"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "実家のまど")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))

        func showsSharedJPEG(_ element: XCUIElement) -> Bool {
            // The circle's accessibility frame also contains the surrounding
            // background and the corner +. Sample its interior in screen pixels.
            let screenshot = XCUIScreen.main.screenshot()
            guard let screen = screenshot.image.cgImage else { return false }
            let frame = element.frame
            let scale = CGFloat(screen.width) / app.frame.width
            let sample = CGRect(x: (frame.midX - app.frame.minX) * scale - 2,
                                y: (frame.midY - app.frame.minY) * scale - 2, width: 5, height: 5).integral
            guard let image = screen.cropping(to: sample) else { return false }
            let space = CGColorSpaceCreateDeviceRGB()
            var rgba = [UInt8](repeating: 0, count: 4)
            return rgba.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let matched = bytes[0] > 150 && bytes[1] < 100 && bytes[2] > 150
                if !matched {
                    let evidence = XCTAttachment(screenshot: screenshot)
                    evidence.name = "Unexpected preview color at \(sample)"
                    evidence.lifetime = .keepAlways
                    add(evidence)
                }
                return matched
            }
        }
        XCTAssertTrue(showsSharedJPEG(card), "The window cover must show the sender's local JPEG")
        card.tap()
        let circle = app.buttons["group-today-photo-fixture-owner"]
        XCTAssertTrue(circle.waitForExistence(timeout: 4))
        XCTAssertTrue(showsSharedJPEG(circle))
        let top = app.images["group-share-preview-photo"].firstMatch
        XCTAssertTrue(top.exists && showsSharedJPEG(top))
        XCTAssertEqual(circle.label, "あなた、届けています…")
    }
}

final class GroupPhotoEntryUITests: XCTestCase {
    @MainActor func testChooseFromListBeforePausedReply() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP", "--app-store-screenshot-fixture",
                               "--review-public-presentation", "--group-window-screens-fixture", "--share-preview-fixture",
                               "--delay-paused-window-reply", "--group-window-delivery=paused"]
        app.launch()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 2) {
            let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "許可しない"])).firstMatch
            if deny.exists { deny.tap() }
        }
        let tab = app.tabBars.buttons["まど"]
        (tab.exists ? tab : app.buttons["main-tab-windows"]).tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "実家のまど")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let plus = app.buttons["group-window-send-photo"]
        XCTAssertTrue(plus.waitForExistence(timeout: 4))
        plus.tap()
        let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@",
                                                      "group-window-cat-photo-", "group-window-recent-")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 4))
        photo.tap()
        let checking = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "写真を確かめています…")).firstMatch
        XCTAssertTrue(checking.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["group-library-delivery-send"].exists)
        // A send call would fail the fixture immediately. The paused reply must
        // dismiss the selection and hide both versions of the circle's +.
        let paused = app.staticTexts["このまどは止まっています"]
        XCTAssertTrue(paused.waitForExistence(timeout: 25))
        XCTAssertFalse(plus.exists)
        XCTAssertFalse(app.buttons["group-library-delivery-send"].exists)
    }
}
