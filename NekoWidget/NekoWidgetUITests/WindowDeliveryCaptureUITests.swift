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
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-cat-photo-")).firstMatch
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
            XCTAssertTrue(app.buttons["group-window-send-photo-library"].isHittable)
            let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-cat-photo-"))
            XCTAssertEqual(candidates.allElementsBoundByIndex.map(\.identifier),
                           [7, 8, 9, 10].map { "group-window-cat-photo-app-store-screenshot-fixture-\($0)" })
        }
        recent.tap(); taps.append("写真")
        let send = app.buttons["group-library-delivery-send"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: send)
        guard XCTWaiter.wait(for: [ready], timeout: 15) == .completed else { XCTFail("Missing confirmation: " + app.debugDescription); return }
        if count == 1 { shot("delivery_confirm", app) }
        send.tap(); taps.append("届ける")
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), app.debugDescription)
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
        XCTAssertLessThan(photo.frame.maxY, card.frame.minY)
        XCTAssertEqual(photo.frame.maxX, app.frame.maxX - 13, accuracy: 1)
        XCTAssertEqual(photo.frame.midY, app.buttons["group-today-photo-fixture-mother"].frame.midY, accuracy: 1)
        XCTAssertEqual(camera.frame.midY, photo.frame.midY, accuracy: 1)
        XCTAssertEqual(camera.frame.width, photo.frame.width, accuracy: 1)
        XCTAssertEqual(singleFrame.minX, photo.frame.minX, accuracy: 1)
        XCTAssertEqual(singleFrame.width, camera.frame.width, accuracy: 1)
        let standardHeight = camera.frame.height
        XCTAssertEqual(standardHeight, 44, accuracy: 1)
        shot("camera_entry", app)
        camera.tap()
        app.buttons["fixture-take-photo"].tap()
        let send = app.buttons["group-window-send-confirm"]
        XCTAssertTrue(send.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["group-window-send-caption"].firstMatch.exists)
        shot("camera_confirm", app)
        send.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), app.debugDescription)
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
            format: "identifier BEGINSWITH %@", "group-window-cat-photo-"
        )).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 15), denied.debugDescription)
        choice.tap()
        let librarySend = denied.buttons["group-library-delivery-send"]
        XCTAssertTrue(librarySend.waitForExistence(timeout: 15), denied.debugDescription)
        librarySend.tap()
        XCTAssertTrue(librarySend.waitForNonExistence(timeout: 5), denied.debugDescription)
        denied.terminate()

        let large = open(["--window-camera-fixture", "--ux-large-text", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let largeCamera = large.buttons["group-window-camera"]
        let largePhoto = large.buttons["group-window-send-photo"]
        XCTAssertTrue(largeCamera.isHittable && largePhoto.isHittable)
        XCTAssertEqual(largeCamera.frame.height, standardHeight, accuracy: 1)
        XCTAssertEqual(largeCamera.frame.width, largePhoto.frame.width, accuracy: 1)
        XCTAssertFalse(largeCamera.frame.intersects(largePhoto.frame))
        XCTAssertTrue(large.frame.contains(largeCamera.frame) && large.frame.contains(largePhoto.frame))
        shot("camera_entry_ax5", large)
    }


    private func studyCard(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", name + "、", "人")).firstMatch
    }

    private let roomNames = ["実家のまど", "猫友のまど", "わが家のまど", "姉のまど", "祖父母のまど", "友だちのまど"]

    private func cardApp(count: Int, large: Bool = false, scene: String = "cards", extra: [String] = []) -> XCUIApplication {
        var args = base + ["--list-study=" + scene, "--capture-prior-delivery", "--window-camera-fixture"] + extra
        if count == 3 { args.append("--three-rooms") }
        if count == 6 { args.append("--six-rooms") }
        if large { args += ["--ux-large-text", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        let app = launch(args)
        XCTAssertTrue(tapTab(app, "main-tab-photos", "写真"))
        XCTAssertTrue(tapTab(app, "main-tab-windows", "まど"))
        return app
    }

    private func checkButtons(camera: XCUIElement, photo: XCUIElement, cover: CGRect) {
        XCTAssertTrue(camera.waitForExistence(timeout: 12), camera.debugDescription)
        XCTAssertTrue(photo.exists)
        XCTAssertEqual(camera.label, roomNames[0] + "、カメラ")
        XCTAssertEqual(photo.label, roomNames[0] + "、写真")
        XCTAssertEqual(photo.frame.width, 44, accuracy: 0.6)
        XCTAssertEqual(camera.frame.height, 44, accuracy: 0.6)
        XCTAssertEqual(photo.frame.minX - camera.frame.maxX, 9, accuracy: 0.6)
        XCTAssertEqual(cover.maxX - photo.frame.maxX, 13, accuracy: 0.6)
        XCTAssertEqual(cover.maxY - photo.frame.maxY, 13, accuracy: 0.6)
    }

    private func checkDetailActions(_ app: XCUIApplication) {
        let seat = app.descendants(matching: .any)["group-today-seat-fixture-owner"].firstMatch
        let camera = app.buttons["group-window-camera"], photo = app.buttons["group-window-send-photo"]
        XCTAssertTrue(seat.waitForExistence(timeout: 12))
        XCTAssertTrue(camera.waitForExistence(timeout: 12) && photo.exists)
        XCTAssertTrue(camera.isHittable && photo.isHittable)
        for button in [camera, photo] {
            XCTAssertEqual(button.frame.height, 44, accuracy: 0.6)
            XCTAssertEqual(button.frame.width, 44, accuracy: 0.6)
            XCTAssertEqual(button.frame.midY, seat.frame.midY, accuracy: 1)
        }
        XCTAssertEqual(photo.frame.minX - camera.frame.maxX, 9, accuracy: 0.6)
        XCTAssertEqual(app.frame.maxX - photo.frame.maxX, 13, accuracy: 0.6)
    }

    private func revealLastSeat(_ number: Int, in app: XCUIApplication) {
        let strip = app.scrollViews.containing(.any, identifier: "group-today-seat-fixture-owner").firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
        let viewport = strip.frame
        let camera = app.buttons["group-window-camera"].frame
        XCTAssertLessThanOrEqual(viewport.maxX, camera.minX - 7.5)

        let last = app.descendants(matching: .any)["group-today-seat-fixture-member-\(number)"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: viewport.maxX - 6, dy: camera.midY))
        let end = origin.withOffset(CGVector(dx: viewport.minX + 15, dy: camera.midY))
        for _ in 0..<4 {
            if last.isHittable && viewport.contains(last.frame) && last.frame.width >= 47.5 { break }
            start.press(forDuration: 0.12, thenDragTo: end)
        }
        XCTAssertTrue(last.isHittable)
        XCTAssertEqual(last.frame.width, 48, accuracy: 0.6)
        XCTAssertTrue(viewport.contains(last.frame))
    }

    // A partially visible card can be hittable while the particular point to tap
    // is under a bar. Move that point into the list, dragging in either direction.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, offset: CGVector = CGVector(dx: 0.5, dy: 0.5)) -> XCUICoordinate {
        let point = element.coordinate(withNormalizedOffset: offset)
        let viewport = app.frame
        let safe = (viewport.minY + viewport.height * 0.25)...(viewport.minY + viewport.height * 0.77)
        for _ in 0..<10 {
            let y = point.screenPoint.y
            if safe.contains(y) && element.isHittable { return point }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.50))
            let distance = min(viewport.height * 0.32, max(60, abs(y - viewport.midY)))
            let end = start.withOffset(CGVector(dx: 0, dy: y > viewport.midY ? -distance : distance))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTFail("Could not expose \(element.identifier) at \(point.screenPoint) in \(safe)")
        return point
    }

    func test42WindowCardLists() {
        for count in [1, 3, 6] {
            for large in [false, true] {
                let app = cardApp(count: count, large: large)
                let suffix = large ? "_ax5" : ""
                if count == 1 {
                    let detail = app.navigationBars[roomNames[0]]
                    XCTAssertTrue(detail.waitForExistence(timeout: 15))
                    let tile = app.buttons["group-photo-tile-photo"].firstMatch
                    XCTAssertTrue(tile.waitForExistence(timeout: 15), app.debugDescription)
                    checkDetailActions(app)
                    XCTAssertLessThan(app.buttons["group-window-send-photo"].frame.maxY, tile.frame.minY)
                    shot("detail" + suffix, app)
                    detail.buttons.element(boundBy: 0).tap()
                }
                let first = studyCard(roomNames[0], app), last = studyCard(roomNames[count - 1], app)
                XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
                checkButtons(camera: app.buttons["card-camera-fixture-window"], photo: app.buttons["card-photo-fixture-window"], cover: first.frame)
                let name = "list_\(count)" + suffix
                let span = last.frame.maxY - first.frame.minY
                // Every cover keeps a 16:10 box at the actual device width,
                // with ten points between cards, even at the largest text size.
                let cardHeight = first.frame.width * 10 / 16
                XCTAssertEqual(first.frame.height, cardHeight, accuracy: 0.6)
                XCTAssertEqual(last.frame.height, cardHeight, accuracy: 0.6)
                XCTAssertEqual(span, cardHeight * CGFloat(count) + 10 * CGFloat(count - 1), accuracy: 0.6)
                shot(name, app)
                if count == 6 {
                    let bottom = app.buttons["card-photo-study-room-6"]
                    _ = reveal(bottom, in: app)
                    shot("list_6_scroll" + suffix, app)
                }
                app.terminate()
            }
        }
    }

    func test43WindowCardScenes() {
        // Enter the photo-free fixture independently of the card cover study.
        // If the tab shows the list, open this window before inspecting its feed.
        let empty = launch(base + ["--today-scene=waiting", "--window-camera-fixture"])
        XCTAssertTrue(tapTab(empty, "main-tab-photos", "写真"))
        XCTAssertTrue(tapTab(empty, "main-tab-windows", "まど"))
        let title = empty.navigationBars[roomNames[0]]
        if !title.waitForExistence(timeout: 5) {
            let room = studyCard(roomNames[0], empty)
            XCTAssertTrue(room.waitForExistence(timeout: 10), empty.debugDescription)
            reveal(room, in: empty, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
        }
        XCTAssertTrue(title.waitForExistence(timeout: 10), empty.debugDescription)
        checkDetailActions(empty)
        let emptyMessage = empty.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "まだ写真はありません")).firstMatch
        let emptyLoaded = emptyMessage.waitForExistence(timeout: 15)
        shot("detail_empty", empty)
        XCTAssertTrue(emptyLoaded, empty.debugDescription)
        XCTAssertFalse(empty.buttons["group-photo-tile-photo"].firstMatch.exists)
        empty.terminate()

        let mixed = cardApp(count: 3, large: true, scene: "mixed")
        let long = studyCard("春夏秋冬ずっと一緒に暮らす猫たちの家の窓", mixed)
        XCTAssertTrue(long.waitForExistence(timeout: 15), mixed.debugDescription)
        XCTAssertEqual(mixed.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "card-photo-")).count, 2)
        XCTAssertFalse(mixed.buttons["card-camera-study-room-2"].exists)
        XCTAssertTrue(mixed.buttons.matching(NSPredicate(format: "label CONTAINS %@", "止まっています")).firstMatch.exists)
        shot("list_mixed", mixed)
        mixed.terminate()
        let contrast = cardApp(count: 3, scene: "contrast")
        XCTAssertTrue(contrast.buttons["card-photo-study-room-2"].waitForExistence(timeout: 15))
        shot("list_contrast", contrast)
        contrast.terminate()

        let many = cardApp(count: 1, large: true, extra: ["--group-window-scenario=sixPeople"])
        let tile = many.buttons["group-photo-tile-photo"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        checkDetailActions(many)
        let cameraFrame = many.buttons["group-window-camera"].frame
        shot("detail_many", many)
        revealLastSeat(6, in: many)
        let topPhoto = many.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "group-photo-tile-photo", tile.label)).firstMatch
        let firstTileY = topPhoto.frame.minY
        many.swipeUp()
        XCTAssertTrue(!topPhoto.exists || topPhoto.frame.minY != firstTileY)
        XCTAssertEqual(many.buttons["group-window-camera"].frame, cameraFrame)
        XCTAssertTrue(many.buttons["group-window-send-photo"].isHittable)
        many.terminate()

        for (count, scenario) in [(5, "fivePeople"), (6, "sixPeople")] {
            let app = cardApp(count: 1, extra: ["--group-window-scenario=" + scenario])
            checkDetailActions(app)
            revealLastSeat(count, in: app)
            shot("detail_\(count)_seats", app)
            app.terminate()
        }
    }

    func test44WindowCardDelivery() {
        let one = cardApp(count: 1)
        XCTAssertTrue(one.navigationBars[roomNames[0]].waitForExistence(timeout: 15))
        one.buttons["group-window-camera"].tap()
        one.buttons["fixture-take-photo"].tap()
        let cameraSend = one.buttons["group-window-send-confirm"]
        XCTAssertTrue(cameraSend.waitForExistence(timeout: 15), one.debugDescription)
        XCTAssertEqual(one.buttons.matching(identifier: "group-window-send-confirm").count, 1)
        XCTAssertFalse(one.buttons["fixture-take-photo"].exists)
        XCTAssertTrue(cameraSend.isHittable)
        XCTAssertFalse(one.staticTexts["届け先"].exists)
        XCTAssertEqual(one.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "card-destination-")).count, 0)
        shot("confirm_1", one)
        let recipient = one.staticTexts["window-confirmed-recipient"].firstMatch
        XCTAssertTrue(recipient.waitForExistence(timeout: 5), one.debugDescription)
        XCTAssertTrue(recipient.label.contains(roomNames[0]), recipient.debugDescription)
        cameraSend.tap()
        XCTAssertTrue(one.buttons["group-today-photo-fixture-owner"].waitForExistence(timeout: 15), one.debugDescription)
        XCTAssertTrue(cameraSend.waitForNonExistence(timeout: 5), one.debugDescription)
        one.terminate()

        let app = cardApp(count: 3)
        let roomIDs = ["fixture-window", "study-room-2", "study-room-3"]
        for (target, multi) in [(0, false), (1, false), (0, true)] {
            let button = app.buttons["card-photo-" + roomIDs[target]]
            XCTAssertTrue(button.waitForExistence(timeout: 15), app.debugDescription)
            reveal(button, in: app).tap()
            let choice = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-cat-photo-")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 15), app.debugDescription)
            choice.tap()
            let send = app.buttons["group-library-delivery-send"]
            XCTAssertTrue(send.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(send.isHittable)
            for index in roomIDs.indices {
                let row = app.buttons["card-destination-" + roomIDs[index]]
                XCTAssertTrue(row.exists)
                XCTAssertEqual(row.isSelected, index == target)
            }
            if target == 1 { shot("confirm_3", app) }
            if multi {
                let first = app.buttons["card-destination-" + roomIDs[0]]
                first.tap()
                XCTAssertTrue(first.isSelected)
                let second = app.buttons["card-destination-" + roomIDs[1]]
                second.tap()
                XCTAssertTrue(first.isSelected && second.isSelected)
                shot("confirm_multi", app)
            }
            send.tap()
            XCTAssertTrue(send.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.navigationBars["まど"].waitForExistence(timeout: 10))
        }
        let card = studyCard(roomNames[0], app)
        reveal(card, in: app, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
        XCTAssertTrue(app.navigationBars[roomNames[0]].waitForExistence(timeout: 12))
        app.terminate()
    }

    private func captureCardPhoto(_ app: XCUIApplication, button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 15), app.debugDescription)
        button.tap()
        let shutter = app.buttons["fixture-take-photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(shutter.value as? String, String(Int(app.frame.height.rounded())))
        app.swipeDown()
        XCTAssertTrue(shutter.exists && shutter.isHittable)
        shutter.tap()
        XCTAssertTrue(app.buttons["group-window-send-confirm"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "group-window-send-confirm").count, 1)
        XCTAssertFalse(shutter.exists)
    }

    func test44WindowCardStoppedConfirmation() {
        let app = cardApp(count: 1, scene: "pause-confirm")
        captureCardPhoto(app, button: app.buttons["group-window-camera"])
        let reason = app.staticTexts["card-undeliverable"]
        XCTAssertTrue(reason.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(reason.label.contains("このまどは止まっています"))
        XCTAssertTrue(app.images["届ける写真"].exists)
        XCTAssertFalse(app.buttons["group-window-send-confirm"].isEnabled)
        XCTAssertTrue(reason.isHittable)
        shot("confirm_undeliverable", app)
        app.buttons["キャンセル"].tap()
        XCTAssertTrue(app.navigationBars[roomNames[0]].waitForExistence(timeout: 10))
    }

    func test44WindowCardRemainingRecipient() {
        let app = cardApp(count: 3, scene: "pause-multi")
        let button = app.buttons["card-camera-fixture-window"]
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        XCTAssertEqual(button.label, roomNames[0] + "、カメラ")
        XCTAssertEqual(app.buttons["card-photo-study-room-2"].label, roomNames[1] + "、写真")
        captureCardPhoto(app, button: button)
        let original = app.buttons["card-destination-fixture-window"]
        let second = app.buttons["card-destination-study-room-2"]
        XCTAssertTrue(original.isSelected)
        second.tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: original)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 15), .completed)
        XCTAssertTrue(second.isSelected)
        let send = app.buttons["group-window-send-confirm"]
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), app.debugDescription)
        let other = studyCard(roomNames[1], app)
        reveal(other, in: app, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
        captureCardPhoto(app, button: app.buttons["group-window-camera"])
        XCTAssertFalse(original.exists)
        XCTAssertTrue(second.isSelected)
        app.buttons["キャンセル"].tap()
        XCTAssertTrue(app.buttons["group-window-camera"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["group-window-send-confirm"].waitForNonExistence(timeout: 5))
    }

    func test44WindowCardClosedDuringCamera() {
        let app = cardApp(count: 1, scene: "pause-camera")
        app.buttons["group-window-camera"].tap()
        let shutter = app.buttons["fixture-take-photo"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15))
        app.buttons["まどを停止"].tap()
        XCTAssertTrue(app.navigationBars[roomNames[0]].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(shutter.exists)
        XCTAssertFalse(app.buttons["group-window-camera"].exists)
        XCTAssertFalse(app.buttons["group-window-send-confirm"].exists)
    }

    func test44WindowCardSystemPhoto() {
        let app = cardApp(count: 3, scene: "system-photo")
        app.buttons["card-photo-fixture-window"].tap()
        XCTAssertTrue(app.navigationBars["届ける写真を選ぶ"].waitForExistence(timeout: 15))
        let library = app.buttons["group-window-send-photo-library"]
        XCTAssertTrue(library.isHittable)
        library.tap()
        // Photos exposes its thumbnails as information images. The enclosing grid
        // handles taps. The imported cat is the only current-year photo on this simulator.
        let tileID = "PXGGridLayout-Info"
        let tile = app.images.matching(identifier: tileID).element(boundBy: 0)
        let frame: CGRect
        if tile.waitForExistence(timeout: 15), tile.label.hasPrefix("写真, "), !tile.label.contains("年"), !tile.frame.isEmpty {
            frame = tile.frame
        } else {
            // On iOS 26 some picker images appear only in the full remote hierarchy.
            let hierarchy = app.debugDescription
            guard let row = hierarchy.components(separatedBy: "\n").first(where: {
                $0.contains("identifier: '\(tileID)', label: '写真, ") && !$0.contains("年")
            }), let start = row.range(of: "{{"), let end = row.range(of: "}}") else {
                XCTFail("Imported photo missing from the system picker")
                return
            }
            frame = NSCoder.cgRect(for: String(row[start.lowerBound..<end.upperBound]))
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard !frame.isEmpty, app.frame.contains(center) else {
            XCTFail("Imported photo is outside the picker: \(frame)")
            return
        }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: center.x - app.frame.minX, dy: center.y - app.frame.minY)).tap()
        let send = app.buttons["group-library-delivery-send"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), object: send)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "group-library-delivery-send").count, 1)
        XCTAssertTrue(app.images["届ける写真"].exists)
        XCTAssertFalse(app.buttons["fixture-take-photo"].exists)
        app.navigationBars["まどに届ける"].buttons["キャンセル"].tap()
        XCTAssertTrue(app.buttons["card-photo-fixture-window"].waitForExistence(timeout: 10))
        XCTAssertTrue(send.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func test44WindowCardSendingSeats() {
        let app = cardApp(count: 1, scene: "slow-send", extra: ["--group-window-screens-failed-send"])
        let retry = app.buttons["group-window-send-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        let buttons = [app.buttons["group-window-camera"], app.buttons["group-window-send-photo"]]
        let frames = buttons.map(\.frame)
        retry.tap()
        let progress = app.descendants(matching: .any)["group-window-send-progress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 8))
        for (button, frame) in zip(buttons, frames) {
            XCTAssertTrue(button.exists)
            XCTAssertFalse(button.isEnabled)
            XCTAssertEqual(button.frame, frame)
        }
        XCTAssertTrue(progress.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["group-window-screen-message"].firstMatch.exists)
        shot("detail_sending", app)
    }

    func test44WindowCardPartialRetry() {
        let app = cardApp(count: 3, scene: "partial")
        let library = app.buttons["card-photo-fixture-window"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let picked = app.buttons["group-window-cat-photo-app-store-screenshot-fixture-7"]
        XCTAssertTrue(picked.waitForExistence(timeout: 15))
        picked.tap()
        let second = app.buttons["card-destination-study-room-2"]
        XCTAssertTrue(second.waitForExistence(timeout: 15))
        second.tap()
        let send = app.buttons["group-library-delivery-send"]
        send.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5))
        let card = studyCard(roomNames[1], app)
        let showsFailure = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "届けられなかった写真があります"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [showsFailure], timeout: 15), .completed)
        reveal(card, in: app, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
        let retry = app.buttons["group-window-send-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "インターネットにつながらず")).firstMatch.exists)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 8))
        let own = app.buttons["group-today-photo-fixture-owner"]
        let delivered = NSPredicate(format: "label == %@", "あなた、きょう届けました")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: delivered, object: own)], timeout: 15), .completed)
    }

    func testDailyLimitPhotoIsNotKeptToResend() {
        let app = cardApp(count: 3, scene: "daily-limit")
        let card = studyCard(roomNames[0], app)
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        reveal(card, in: app, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
        let library = app.buttons["group-window-send-photo"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let choice = app.buttons["group-window-cat-photo-app-store-screenshot-fixture-7"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.tap()
        let send = app.buttons["group-library-delivery-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()

        let progress = app.staticTexts["届けています…"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let notice = app.descendants(matching: .any).matching(identifier: "group-window-screen-message")
        XCTAssertTrue(notice.firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(notice.count, 1)
        // No server reset timestamp is provided by this offline scenario.
        XCTAssertEqual(notice.firstMatch.label, "写真の送信上限に達しました。")
        XCTAssertFalse(progress.exists)
        XCTAssertFalse(app.images["group-share-preview-photo"].exists)
        XCTAssertFalse(app.buttons["group-window-send-retry"].exists)

        app.navigationBars[roomNames[0]].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertNotEqual(card.value as? String, "届けられなかった写真があります")
        reveal(card, in: app, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        XCTAssertFalse(notice.firstMatch.exists)
        XCTAssertFalse(app.images["group-share-preview-photo"].exists)
        XCTAssertFalse(app.buttons["group-window-send-retry"].exists)
    }

    func testPartialSealKeepsTheSheetAndOffersBothChoices() {
        for retryAll in [false, true] {
            let app = cardApp(count: 3, scene: "partial-seal")
            let library = app.buttons["card-photo-fixture-window"]
            XCTAssertTrue(library.waitForExistence(timeout: 15))
            library.tap()
            let picked = app.buttons["group-window-cat-photo-app-store-screenshot-fixture-7"]
            XCTAssertTrue(picked.waitForExistence(timeout: 15))
            picked.tap()
            let other = app.buttons["card-destination-seal-room-2"]
            XCTAssertTrue(other.waitForExistence(timeout: 10))
            other.tap()
            app.buttons["group-library-delivery-send"].tap()
            let onlySealed = app.buttons["封できたまどだけ届ける"]
            XCTAssertTrue(onlySealed.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["「猫友のまど」はインターネットにつながらず、届けられませんでした。"].exists)
            let retry = app.buttons["もう一度"]
            XCTAssertTrue(retry.exists)
            (retryAll ? retry : onlySealed).tap()
            XCTAssertTrue(onlySealed.waitForNonExistence(timeout: 5))
            let card = studyCard(roomNames[1], app)
            reveal(card, in: app, offset: CGVector(dx: 0.18, dy: 0.44)).tap()
            let own = app.buttons["group-today-photo-fixture-owner"]
            if retryAll {
                let delivered = NSPredicate(format: "label == %@", "あなた、きょう届けました")
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: delivered, object: own)], timeout: 15), .completed)
            } else {
                let emptySeat = app.descendants(matching: .any)["group-today-seat-fixture-owner"]
                XCTAssertTrue(emptySeat.waitForExistence(timeout: 10))
                XCTAssertFalse(own.exists)
            }
            app.terminate()
        }
    }

    func test45InstantWindowActions() {
        let app = cardApp(count: 3, scene: "instant")
        let photo = app.buttons["card-photo-fixture-window"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["card-camera-fixture-window"].isHittable)
        photo.tap()
        XCTAssertEqual(photo.value as? String, "読み込み中")
        shot("instant_list", app)
        let first = app.buttons["group-window-cat-photo-app-store-screenshot-fixture-7"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-cat-photo-"))
        XCTAssertEqual(choices.allElementsBoundByIndex.map(\.identifier),
                       [7, 8, 9, 10].map { "group-window-cat-photo-app-store-screenshot-fixture-\($0)" })
        XCTAssertTrue(app.buttons["group-window-send-photo-library"].isHittable)
        shot("instant_grid", app)
        first.tap()
        let send = app.buttons["group-library-delivery-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 4))
        let card = studyCard(roomNames[0], app)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4)).tap()
        let own = app.buttons["group-today-photo-fixture-owner"]
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        XCTAssertEqual(own.label, "あなた、届けています…")
        XCTAssertTrue(app.images["group-share-preview-photo"].exists)
        let progress = app.staticTexts["届けています…"]
        XCTAssertTrue(progress.exists)
        shot("instant_feed", app)
        XCTAssertTrue(progress.waitForNonExistence(timeout: 20))
        let delivered = NSPredicate(format: "label == %@", "あなた、きょう届けました")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: delivered, object: own)], timeout: 10), .completed)
        XCTAssertFalse(app.staticTexts["届けました"].exists)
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
                let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-cat-photo-"))
                XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 15))
                XCTAssertEqual(candidates.allElementsBoundByIndex.map(\.identifier),
                               [7, 8, 9, 10].map { "group-window-cat-photo-app-store-screenshot-fixture-\($0)" })
                XCTAssertTrue(app.buttons["group-window-send-photo-library"].isHittable)
                shot("06_picker", app)
                candidates.firstMatch.tap()
                let send = app.buttons["group-library-delivery-send"]
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: send)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
                send.tap()
                let own = app.buttons["group-today-photo-fixture-owner"]
                XCTAssertTrue(own.waitForExistence(timeout: 20))
                let delivered = NSPredicate(format: "label == %@", "あなた、きょう届けました")
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: delivered, object: own)], timeout: 15), .completed)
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
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: plus.frame.minX - 14, dy: mother.frame.midY))
                let end = origin.withOffset(CGVector(dx: 16, dy: mother.frame.midY))
                for _ in 0..<3 where !last.isHittable { start.press(forDuration: 0.15, thenDragTo: end) }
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

    func test33ShareDeliveryStates() throws {
        let app = launch(base + ["--capture-share-composer", "--capture-share-retry"])
        let send = app.buttons["group-share-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 15))
        if !send.isHittable { app.swipeUp() }
        send.tap()

        let sending = app.descendants(matching: .any)["group-share-sending"].firstMatch
        XCTAssertTrue(sending.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(sending.label, "届けています")
        XCTAssertFalse(send.exists)
        XCTAssertFalse(app.buttons["キャンセル"].isEnabled)
        shot("share_sending", app)
        sending.press(forDuration: 1)

        let failure = app.staticTexts["group-share-failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(failure.label, "接続できません。電波のあるところで、もう一度お試しください。")
        if !send.isHittable { app.swipeUp() }
        XCTAssertTrue(send.isEnabled && send.isHittable)
        shot("share_failed", app)
        send.tap()

        let success = app.descendants(matching: .any)["group-share-delivered"].firstMatch
        XCTAssertTrue(success.waitForExistence(timeout: 5))
        XCTAssertEqual(success.label, "届けました")
        shot("share_delivered", app)
    }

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
        // The library grid is still in the accessibility tree underneath the
        // first-run sheet. Photos can present it even after the grid is ready.
        let welcome = photos.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
            "新機能", "What's New", "What’s New"
        )).firstMatch
        let share = photos.buttons.matching(NSPredicate(format: "identifier == 'Share' OR label == '共有' OR label == 'Share'")).firstMatch
        // Repeat selection once, only if the welcome sheet covered the grid.
        for _ in 0...1 {
            if welcome.exists {
                let action = photos.buttons.matching(NSPredicate(
                    format: "label IN %@", ["続ける", "開始", "使ってみる", "完了", "Continue", "Get Started"]
                )).firstMatch
                guard action.waitForExistence(timeout: 5), action.isHittable else {
                    XCTFail("Photos welcome action unavailable: " + photos.debugDescription); return
                }
                action.tap()
                guard welcome.waitForNonExistence(timeout: 6) else {
                    XCTFail("Photos welcome still visible: " + photos.debugDescription); return
                }
            }
            if !(share.exists && share.isHittable) {
                for title in ["ライブラリ", "Library"] {
                    let tab = photos.buttons[title].firstMatch
                    if tab.exists && tab.isHittable { tab.tap(); break }
                }
                let images = photos.images.matching(identifier: "PXGGridLayout-Info")
                let gridReady = images.firstMatch.waitForExistence(timeout: 12)
                if welcome.exists { continue }
                guard gridReady, let latest = images.allElementsBoundByIndex.last else {
                    XCTFail("No Photos grid images: " + photos.debugDescription); return
                }
                // iOS 26 exposes an informational image inside the tappable grid.
                let frame = latest.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                guard !frame.isEmpty, photos.frame.contains(center) else {
                    XCTFail("Photos tile outside the visible grid: \(frame)")
                    return
                }
                if welcome.exists { continue }
                photos.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: center.x - photos.frame.minX, dy: center.y - photos.frame.minY)).tap()
            }
            _ = share.waitForExistence(timeout: 10)
            if !welcome.exists { break }
        }
        guard !welcome.exists, share.exists, share.isHittable else {
            XCTFail("No Photos Share action: " + photos.debugDescription); return
        }
        share.tap()
        let activities = photos.descendants(matching: .any)
        let roomName = count == 1 ? "実家のまど" : "猫友のまど"
        let suggestion = photos.buttons.matching(NSPredicate(format: "label CONTAINS %@", roomName)).firstMatch
        let appName = NSPredicate(format: "label IN %@", ["ねこのまど", "Whisker Window"])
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
        let members = app.buttons["group-window-open-members"]
        if !members.waitForExistence(timeout: 3) {
            XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
            card.tap()
        }
        XCTAssertTrue(members.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["実家のまど"].exists)
        let plus = app.buttons["group-window-send-photo"]
        XCTAssertTrue(plus.waitForExistence(timeout: 4))
        plus.tap()
        let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "group-window-cat-photo-")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 4))
        photo.tap()
        let checking = app.descendants(matching: .any)["group-window-checking-photo"].firstMatch
        XCTAssertTrue(checking.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["group-library-delivery-send"].exists)
        // A send call would fail the fixture immediately. The paused reply must
        // dismiss the selection and hide both versions of the circle's +.
        let paused = app.staticTexts["このまどは止まっています"]
        XCTAssertTrue(paused.waitForExistence(timeout: 25))
        XCTAssertFalse(plus.exists)
        XCTAssertFalse(app.buttons["group-library-delivery-send"].exists)
    }

    /// 12/26: before a first window's first photo, the window says who can
    /// deliver now: its creator sees the + and the note, an invited person
    /// the note alone. Both languages; the screens are kept for review.
    @MainActor func testFirstPhotoNoteForOwnerAndMember() throws {
        continueAfterFailure = false
        let cases = [
            ("(ja)", "ja_JP", "firstPhoto", "最初の1枚まで、申し込みなしで届けられます。"),
            ("(ja)", "ja_JP", "firstPhotoMember", "の最初の1枚だけです。"),
            ("(en)", "en_US", "firstPhoto", "Send your first photo without subscribing."),
            ("(en)", "en_US", "firstPhotoMember", "only the first photo from"),
        ]
        for (language, locale, delivery, expected) in cases {
            let app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", language, "-AppleLocale", locale, "--app-store-screenshot-fixture",
                                   "--review-public-presentation", "--group-window-screens-fixture", "--share-preview-fixture",
                                   "--group-window-delivery=" + delivery]
            app.launch()
            let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            if alert.waitForExistence(timeout: 2) {
                let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "許可しない"])).firstMatch
                if deny.exists { deny.tap() }
            }
            // The tab is named in the app's language; the sample window's name is not.
            let named = app.tabBars.buttons[language == "(en)" ? "Window" : "まど"].firstMatch
            let tab = named.waitForExistence(timeout: 8) ? named : app.buttons["main-tab-windows"].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 12), "\(language) \(delivery): no window tab. " + app.debugDescription)
            tab.tap()
            let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "実家のまど")).firstMatch
            let members = app.buttons["group-window-open-members"]
            if !members.waitForExistence(timeout: 3) {
                XCTAssertTrue(card.waitForExistence(timeout: 15), app.debugDescription)
                card.tap()
            }
            XCTAssertTrue(members.waitForExistence(timeout: 10), app.debugDescription)
            let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", expected)).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 15), "\(language) \(delivery): " + app.debugDescription)
            XCTAssertFalse(app.staticTexts["このまどは止まっています"].exists, "\(language) \(delivery): not the stopped card")
            let plus = app.buttons["group-window-send-photo"]
            if delivery == "firstPhoto" {
                XCTAssertTrue(plus.waitForExistence(timeout: 6), "\(language): the creator can deliver the first photo")
            } else {
                XCTAssertFalse(plus.exists, "\(language): an invited person cannot deliver before it")
            }
            let screen = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screen.name = "first-photo-" + delivery + "-" + locale
            screen.lifetime = .keepAlways
            add(screen)
            app.terminate()
        }
    }
}
