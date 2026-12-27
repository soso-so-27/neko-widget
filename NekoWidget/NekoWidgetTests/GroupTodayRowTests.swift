#if targetEnvironment(simulator)
import XCTest
import Combine
import UIKit
@testable import NekoWidget

final class GroupTodayRowTests: XCTestCase {
    // 07:00 in Los Angeles on December 5 is December 6 at 00:00 in Japan.
    private let midnight = ISO8601DateFormatter().date(from: "2026-12-05T07:00:00-08:00")!

    private func room(_ ids: [String]) -> GroupWindow {
        let members = ids.map {
            GroupMember(id: $0, personID: $0, displayName: $0, role: .member, state: .active, devices: [])
        }
        return GroupWindow(id: "window", name: "家族", revision: 1, keyEpoch: 1, myParticipantID: "me",
                           myRole: .member, state: .active, members: members)
    }

    private func photo(_ id: String, _ who: String, _ date: Date) -> GroupWindowLocalPhotoStore.Entry {
        .init(id: id, senderParticipantID: who, senderDisplayName: who, createdAt: date, isHidden: false, isOwn: who == "me")
    }

    func testCardUsesTheWindowAndCurrentMembershipForEligibility() {
        var legacy = room(["me"])
        XCTAssertNil(legacy.deliveryStatus)
        XCTAssertTrue(GroupWindowPhotoSelection.canDeliver(legacy))
        XCTAssertFalse(GroupWindowPhotoSelection.canDeliver(room(["other"])))
        legacy.deliveryStatus = .paused
        XCTAssertFalse(GroupWindowPhotoSelection.canDeliver(legacy))
        legacy.deliveryStatus = .unknown
        XCTAssertFalse(GroupWindowPhotoSelection.canDeliver(legacy))
    }

    /// 12/26: a first window made without Plus. Until its owner's first
    /// photo it invites and shows as an open window; only the owner delivers,
    /// once someone else is in it. After that photo it is a stopped window.
    func testFirstWindowDeliversOnlyItsOwnersFirstPhotoOnceSomeoneJoined() {
        func first(me: String, _ ids: [String], available: Bool? = true) -> GroupWindow {
            let members = ids.enumerated().map { index, id in
                GroupMember(id: id, personID: id, displayName: id, role: index == 0 ? .owner : .member, state: .active, devices: [])
            }
            return GroupWindow(id: "window", name: "家族", revision: 1, keyEpoch: 1, myParticipantID: me,
                               myRole: me == ids[0] ? .owner : .member, state: .active, members: members,
                               deliveryStatus: .paused, deliveryReason: .ownerPlusRequired, ownerParticipantID: ids[0],
                               firstPhotoAvailable: available)
        }
        let alone = first(me: "owner", ["owner"])
        XCTAssertTrue(alone.awaitsFirstPhoto)
        XCTAssertFalse(GroupWindowPresentation.isPaused(alone))
        XCTAssertTrue(GroupWindowPresentation.offersSeatsRow(alone, photoCount: 0))
        XCTAssertFalse(GroupWindowPhotoSelection.canDeliver(alone))
        XCTAssertEqual(GroupWindowPresentation.firstPhotoNote(alone),
                       GroupWindowPresentation.message(for: GroupSubscriptionError.firstPhotoNeedsMember))

        let joined = first(me: "owner", ["owner", "family"])
        XCTAssertFalse(GroupWindowPresentation.isPaused(joined))
        XCTAssertTrue(GroupWindowPhotoSelection.canDeliver(joined))
        XCTAssertEqual(GroupWindowPresentation.firstPhotoNote(joined),
                       NSLocalizedString("最初の1枚まで、申し込みなしで届けられます。", comment: ""))

        let invited = first(me: "family", ["owner", "family"])
        XCTAssertFalse(GroupWindowPresentation.isPaused(invited))
        XCTAssertFalse(GroupWindowPhotoSelection.canDeliver(invited))
        XCTAssertEqual(GroupWindowPresentation.firstPhotoNote(invited),
                       String(format: NSLocalizedString("いま届けられるのは、%@の最初の1枚だけです。", comment: ""),
                              GroupWindowPresentation.pausedOwnerPhrase(invited)))

        // After the first photo the relay no longer says it is available.
        let used = first(me: "owner", ["owner", "family"], available: nil)
        XCTAssertFalse(used.awaitsFirstPhoto)
        XCTAssertTrue(GroupWindowPresentation.isPaused(used))
        XCTAssertFalse(GroupWindowPresentation.offersSeatsRow(used, photoCount: 1))
        XCTAssertFalse(GroupWindowPhotoSelection.canDeliver(used))
    }

    func testCardKeepsTheLastSelectedRecipient() {
        var recipients = WindowCardRecipients(target: "second")
        recipients.toggle("second")
        XCTAssertEqual(recipients.selected, ["second"])
        recipients.toggle("first")
        XCTAssertEqual(recipients.selected, ["second", "first"])
        recipients.toggle("second")
        XCTAssertEqual(recipients.selected, ["first"])
    }

    func testPausedDestinationDropsWithoutRedirectingThePhoto() {
        var recipients = WindowCardRecipients(target: "home")
        recipients.toggle("family")
        recipients.removeUnavailable(in: ["family", "friend"])
        XCTAssertEqual(recipients.selected, ["family"])
        recipients.removeUnavailable(in: ["friend"])
        XCTAssertTrue(recipients.selected.isEmpty)
        recipients.toggle("friend")
        XCTAssertEqual(recipients.selected, ["friend"])
    }

#if DEBUG
    func testWidgetReadsCatalogWithoutCaptionKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = #"{"schemaVersion":1,"entries":[{"windowID":"home","windowName":"家族","photoID":"old","senderDisplayName":"ママ","isPaused":false}]}"#
        try Data(catalog.utf8).write(to: root.appendingPathComponent("catalog.json"))
        try GroupWidgetCache.$testDirectory.withValue(root) {
            let entry = try XCTUnwrap(GroupWidgetCache.entry(windowID: "home"))
            XCTAssertEqual(entry.photoID, "old")
            XCTAssertEqual(entry.senderDisplayName, "ママ")
            XCTAssertNil(entry.caption)
        }
    }

    @MainActor
    func testOnlyChangedCatalogsRequestOneReloadForTheBurst() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var reloads = 0
        let first = expectation(description: "catalog changes coalesced")
        let extra = expectation(description: "no reload for unchanged catalog")
        extra.isInverted = true
        let scheduler = GroupWidgetReloads(delay: .milliseconds(20)) {
            reloads += 1
            if reloads == 1 { first.fulfill() } else { extra.fulfill() }
        }
        try await GroupWidgetCache.$reloadScheduler.withValue(scheduler) {
            try await GroupWidgetCache.$testDirectory.withValue(root) {
                func write(_ name: String) throws {
                    try GroupWidgetCache.update(windowID: "test", windowName: name, photoID: nil, thumbnail: nil,
                                                senderDisplayName: nil, capturedAt: nil, isPaused: false)
                }
                try write("A")
                try write("B")
                try write("B")
                await fulfillment(of: [first], timeout: 2)
                try write("B")
                await fulfillment(of: [extra], timeout: 0.15)
                XCTAssertEqual(reloads, 1)
            }
        }
    }
#endif

    func testMidnightResetsTheRowWhileItIsStillMorningInLosAngeles() {
        let zone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        defer { NSTimeZone.default = zone }
        let window = room(["me"])
        let before = midnight.addingTimeInterval(-1)
        let entries = [photo("last", "me", before), photo("first", "me", midnight)]
        XCTAssertEqual(GroupTodayMember.row(window: window, entries: entries, now: before).first?.photo?.id, "last")
        XCTAssertNil(GroupTodayMember.row(window: window, entries: [entries[0]], now: midnight).first?.photo)
        XCTAssertEqual(GroupTodayMember.row(window: window, entries: entries, now: midnight).first?.photo?.id, "first")
    }

    func testLatestPerSenderAndStableRosterOrder() {
        let window = room(["waitingB", "early", "me", "late", "waitingA"])
        let entries = [photo("old", "late", midnight), photo("self", "me", midnight),
                       photo("latest", "late", midnight.addingTimeInterval(9)), photo("early", "early", midnight),
                       photo("yesterday", "waitingA", midnight.addingTimeInterval(-1))]
        let row = GroupTodayMember.row(window: window, entries: entries, now: midnight.addingTimeInterval(10))
        XCTAssertEqual(row.map(\.id), ["me", "late", "early", "waitingB", "waitingA"])
        XCTAssertEqual(row.compactMap { $0.photo?.id }, ["self", "latest", "early"])
    }

    func testLocalShareBeforeFetchAndAfterReceipt() async throws {
        let now = Date()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let physical = root.appendingPathComponent("shared", isDirectory: true)
        try FileManager.default.createDirectory(at: physical, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("shared-link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: physical)
        // Enumeration may return the resolved path (e.g. /private/var for /var).
        let previews = GroupSharePreviewStore(root: alias)
        let local = GroupWindowLocalPhotoStore(root: root.appendingPathComponent("host"), keychain: { nil })
        let window = room(["me", "other"])
        let prior = photo("previous", "me", now.addingTimeInterval(-1))
        try await local.save(prior, jpeg: Data([1]), windowID: window.id)
        var outgoing = GroupShareDeliveryPreview(operationID: UUID(), windowID: window.id, participantID: "me",
            jpeg: Data([2]), createdAt: now)
        try previews.begin(outgoing)
        XCTAssertTrue(previews.previews(windowID: "another", participantID: "me").isEmpty)
        XCTAssertTrue(previews.previews(windowID: window.id, participantID: "other").isEmpty)
        let pending = try XCTUnwrap(previews.previews(windowID: window.id, participantID: "me", now: now).first)
        let kept = await local.entries(windowID: window.id)
        let rows = pending.entries(alongside: kept)
        XCTAssertEqual(pending.phase, .sending)
        XCTAssertEqual(rows.first, pending.displayEntry)
        XCTAssertEqual(GroupTodayMember.row(window: window, entries: rows, now: now).first?.photo, pending.displayEntry)
        outgoing.photoID = "committed"
        outgoing.phase = .delivered
        previews.update(outgoing)
        try await local.save(photo("committed", "me", now), jpeg: outgoing.jpeg, windowID: window.id)
        let received = await local.entries(windowID: window.id)
        XCTAssertEqual(outgoing.entries(alongside: received), received)
        try await local.remove(photoID: "committed", windowID: window.id)
        let hidden = await local.sharePreview(in: previews, windowID: window.id, participantID: "me")
        XCTAssertNil(hidden)
    }

    func testShareCatchUpUsesOnlyConfirmedReceiptsForThisParticipantAndWindow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let previews = GroupSharePreviewStore(root: root)
        for (window, participant, phase, id) in [
            ("home", "me", GroupShareDeliveryPreview.Phase.delivered, "confirmed"),
            ("home", "me", .sending, "reserved"), ("home", "me", .unconfirmed, "uncertain"),
            ("other", "me", .delivered, "elsewhere"), ("home", "other", .delivered, "theirs")
        ] {
            try previews.begin(.init(operationID: UUID(), windowID: window, participantID: participant,
                                     jpeg: Data([1]), createdAt: .now, phase: phase, photoID: id))
        }
        XCTAssertEqual(Set(previews.windowIDsWithPreviews()), ["home", "other"])
        XCTAssertEqual(previews.deliveredReceipts(windowID: "home")["me"], ["confirmed"])
    }

    func testSendFailureAndCancellationRemovePreviewAndLegacyFailureIsHidden() throws {
        let store = GroupSharePreviewStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { store.clear() }
        var window = room(["me"])
        window.deliveryStatus = .active
        var preview = GroupShareDeliveryPreview(operationID: UUID(), windowID: window.id, participantID: "me",
                                               jpeg: Data([1]), createdAt: .now)
        let folder = store.root.appendingPathComponent(window.id)
        let errors: [Error] = [GroupClientError.offline, CancellationError()]
        for error in errors {
            try preview.begin(in: store, current: window)
            XCTAssertEqual(store.previews(windowID: window.id, participantID: "me"), [preview])
            preview.handleSendError(error, in: store)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
        preview.phase = .failed // Record left by an older extension.
        try store.begin(preview)
        XCTAssertTrue(store.previews(windowID: window.id, participantID: nil).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testLockExpirationDuringSendRemovesReservedPreview() throws {
        let store = GroupSharePreviewStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { store.clear() }
        var window = room(["me"])
        window.deliveryStatus = .active
        let preview = GroupShareDeliveryPreview(operationID: UUID(), windowID: window.id, participantID: "me",
                                               jpeg: Data([1]), createdAt: .now)
        try preview.begin(in: store, current: window)
        var reserved = preview
        reserved.photoID = "reserved"
        store.update(reserved)
        XCTAssertEqual(store.previews(windowID: window.id, participantID: "me"), [reserved])

        preview.handleSendError(SuspensionSafeFileLock.Expired(), in: store)

        let folder = store.root.appendingPathComponent(window.id)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testStoppedWindowNeverCreatesPreview() {
        let store = GroupSharePreviewStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { store.clear() }
        var window = room(["me"])
        let preview = GroupShareDeliveryPreview(operationID: UUID(), windowID: window.id, participantID: "me",
                                               jpeg: Data([1]), createdAt: .now)
        for (state, delivery) in [(GroupConnectionState.active, GroupDeliveryStatus.paused), (.closed, .active)] {
            window.state = state
            window.deliveryStatus = delivery
            XCTAssertThrowsError(try preview.begin(in: store, current: window)) {
                XCTAssertEqual($0 as? GroupSubscriptionError, .windowPaused)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.path))
        }
    }

#if DEBUG
    @MainActor
    func testRevocationImmediatelyInvalidatesTheWidgetCardAndInFlightImage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupWindowLocalPhotoStore(root: root, keychain: { nil })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reports = GroupReportingPrototype(defaults: defaults)
        let safety = GroupSafety(service: reports)
        let covers = WindowCardCovers()
        let jpeg = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }.jpegData(compressionQuality: 1))
        try await GroupWidgetCache.$testDirectory.withValue(root.appendingPathComponent("widget")) {
            for reason in ["hide", "report", "withdraw"] {
                let id = UUID().uuidString
                await store.remember(windowID: id, name: "家族", myParticipantID: "me")
                var kept = photo("safe", "sender", .now)
                kept.caption = "窓辺で\nのんびり。\nまた明日"
                try await store.save(kept, jpeg: jpeg, windowID: id)
                GroupWidgetCache.offerForPlacement(windowID: id, windowName: "家族")
                await GroupWidgetCache.refreshKept(windowID: id, store: store, safety: safety)
                XCTAssertFalse(covers.isEmpty(id))
                await covers.load(windowID: id, store: store, safety: safety)
                let displayed = try XCTUnwrap(covers.photo(in: id))
                let widget = try XCTUnwrap(GroupWidgetCache.entry(windowID: id))
                XCTAssertEqual(widget.caption, kept.caption)
                XCTAssertEqual(widget.widgetCaption, "窓辺で のんびり。 また明日")
                var blank = widget
                blank.caption = "窓辺で\n\nのんびり。"
                XCTAssertEqual(blank.widgetCaption, "窓辺で のんびり。")
                blank.caption = " \n \n"
                XCTAssertNil(blank.widgetCaption)
                let oldURL = try XCTUnwrap(GroupWidgetCache.imageURL(for: widget))
                covers.apply(.unknown, to: id)
                XCTAssertTrue(covers.photo(in: id)?.image === displayed.image)
                switch reason {
                case "hide":
                    await store.hide(memberID: "sender", name: "sender", windowID: id)
                case "report":
                    _ = try await reports.prepareReport(windowID: id, photoID: "safe", senderName: "sender",
                                                        reason: .privacy, consent: .init(acceptedAt: .now))
                    await safety.loadRecords(windowID: id)
                default:
                    GroupWidgetCache.noteListedPhotos(windowID: id, listed: ["safe": Date().addingTimeInterval(86400)])
                    GroupWidgetCache.noteListedPhotos(windowID: id, listed: [:])
                }
                // A decoder finishing after the decision cannot restore either copy.
                covers.apply(.image(displayed), to: id)
                try GroupWidgetCache.update(windowID: id, windowName: "家族", photoID: "safe", thumbnail: jpeg,
                                            senderDisplayName: nil, capturedAt: .now, isPaused: false,
                                            caption: kept.caption, visibilityVersion: displayed.visibilityVersion)
                XCTAssertNil(covers.photo(in: id), reason)
                XCTAssertNil(GroupWidgetCache.entry(windowID: id)?.photoID, reason)
                XCTAssertNil(try XCTUnwrap(GroupWidgetCache.entry(windowID: id)).caption, reason)
                XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path), reason)
                await covers.load(windowID: id, store: store, safety: safety)
                XCTAssertTrue(covers.isEmpty(id))
                await GroupWidgetCache.refreshKept(windowID: id, store: store, safety: safety)
                XCTAssertNil(covers.photo(in: id), reason)
                XCTAssertNil(GroupWidgetCache.entry(windowID: id)?.photoID, reason)
                XCTAssertNil(try XCTUnwrap(GroupWidgetCache.entry(windowID: id)).caption, reason)
            }
        }
    }
#endif

    func testSharePreviewWaitsUntilTheCardHasDecodedTheKeptPhoto() {
        let now = Date()
        let record = GroupShareDeliveryPreview(operationID: UUID(), windowID: "home", participantID: "me",
                                               jpeg: Data(), createdAt: now, phase: .delivered, photoID: "kept")
        var kept = photo("kept", "me", now)
        XCTAssertTrue(record.needsPreview(whileLoading: kept, cardPhoto: nil))
        let previous = WindowCardPhoto(windowID: "home", photoID: "older", date: now.addingTimeInterval(-1),
                                       image: UIImage(), visibilityVersion: 0)
        XCTAssertTrue(record.needsPreview(whileLoading: kept, cardPhoto: previous))
        let decoded = WindowCardPhoto(windowID: "home", photoID: "kept", date: now, image: UIImage(), visibilityVersion: 0)
        XCTAssertFalse(record.needsPreview(whileLoading: kept, cardPhoto: decoded))
        kept.isRemoved = true
        XCTAssertFalse(record.needsPreview(whileLoading: kept, cardPhoto: nil))
    }

    func testUnconfirmedExpiresAtTenMinutesLeavingOnlyTheReceivedPhoto() throws {
        let store = GroupSharePreviewStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { store.clear() }
        let now = Date()
        let unknown = GroupShareDeliveryPreview(operationID: UUID(), windowID: "first", participantID: "me",
                                               jpeg: Data([1]), createdAt: now)
        let reserved = GroupShareDeliveryPreview(operationID: UUID(), windowID: "second", participantID: "me",
                                                jpeg: Data([2]), createdAt: now)
        let delivered = GroupShareDeliveryPreview(operationID: UUID(), windowID: "third", participantID: "me",
                                                 jpeg: Data([3]), createdAt: now, phase: .delivered, photoID: "confirmed")
        try store.begin(unknown)
        try store.begin(reserved)
        try store.begin(delivered)
        reserved.handleSendError(GroupDeliveryConfirmationPending(photoID: "reserved"), in: store)
        let received = [photo("received", "me", now)]
        func firstWindowRows(at date: Date) -> [GroupWindowLocalPhotoStore.Entry] {
            store.previews(windowID: "first", participantID: "me", now: date).first?.entries(alongside: received) ?? received
        }
        let before = now.addingTimeInterval(599)
        XCTAssertEqual(firstWindowRows(at: before), [unknown.displayEntry] + received)
        XCTAssertEqual(store.previews(windowID: "first", participantID: "me", now: before).first?.phase, .unconfirmed)
        XCTAssertEqual(store.previews(windowID: "second", participantID: "me", now: before).first?.photoID, "reserved")
        let deadline = now.addingTimeInterval(600)
        store.prune(now: deadline)
        for id in ["first", "second"] {
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.root.appendingPathComponent(id).path).isEmpty)
        }
        XCTAssertEqual(firstWindowRows(at: deadline), received)
        XCTAssertEqual(store.previews(windowID: "third", participantID: "me", now: now.addingTimeInterval(86_399)), [delivered])
        XCTAssertTrue(store.previews(windowID: "third", participantID: "me", now: now.addingTimeInterval(86_400)).isEmpty)
    }

#if DEBUG
    @MainActor
    func testWidgetUsesKeptPhotoBeforeShowStoredEvenWhenSyncIsCancelled() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupWindowLocalPhotoStore(root: root, keychain: { nil })
        let client = GroupWindowScreenFixture()
        let windows = try await client.windows()
        let id = try XCTUnwrap(windows.first?.id)
        let jpeg = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }.jpegData(compressionQuality: 1))
        try await store.save(photo("kept", "me", .now), jpeg: jpeg, windowID: id)
        try await GroupWidgetCache.$testDirectory.withValue(root.appendingPathComponent("widget")) {
            GroupWidgetCache.offerForPlacement(windowID: id, windowName: "家族")
            let model = GroupWindowScreenModel(client: client, windowID: id, store: store)
            XCTAssertTrue(model.entries.isEmpty)
            await model.updateHomeScreenPhoto()
            XCTAssertEqual(GroupWidgetCache.entry(windowID: id)?.photoID, "kept")
            try GroupWidgetCache.update(windowID: id, windowName: "家族", photoID: nil, thumbnail: nil,
                                        senderDisplayName: nil, capturedAt: nil, isPaused: false)
            let subscription = model.$isSyncing.sink { syncing in
                if syncing { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let cancelled = await Task {
                await model.sync(background: true)
                return Task.isCancelled
            }.value
            subscription.cancel()
            XCTAssertTrue(cancelled)
            XCTAssertEqual(GroupWidgetCache.entry(windowID: id)?.photoID, "kept")
            XCTAssertNotNil(GroupWidgetCache.entry(windowID: id).flatMap(GroupWidgetCache.imageURL(for:)))
        }
    }

    @MainActor
    func testOpenCameraClosesWhenWindowReadReturnsNotMember() async throws {
        // A list snapshot can open the camera before the window read returns.
        var listed = room(["me"])
        listed.deliveryStatus = .active
        let navigation = GroupWindowListNavigation.shared
        let previous = navigation.lastListed
        defer { navigation.rememberListed(previous) }
        navigation.rememberListed([listed])
        let model = GroupWindowScreenModel(client: GroupWindowScreenFixture(), windowID: listed.id)
        let participant = try XCTUnwrap(model.eligibleCameraParticipant)
        XCTAssertTrue(GroupWindowPhotoSelection.isAvailable(room: listed, listed: [listed], participant: participant))
        let loaded = await model.loadWindow()
        XCTAssertFalse(loaded)
        XCTAssertTrue(model.isGone)
        XCTAssertFalse(GroupWindowPhotoSelection.isAvailable(room: listed, listed: [listed], participant: model.eligibleCameraParticipant))

    }

    @MainActor
    func testFirstPhotoWaitsForSelectionAndIsClearedByDelivery() async throws {
        let client = GroupWindowScreenFixture()
        let windows = try await client.windows()
        let id = try XCTUnwrap(windows.first).id
        defer { GroupFirstPhotoMemory.forget(windowID: id) }
        GroupFirstPhotoMemory.choose("waiting-photo", windowID: id)
        XCTAssertNil(GroupWindowPhotoSelection.takeFirstPhotoForOffer(windowID: id, picking: true))
        XCTAssertEqual(GroupFirstPhotoMemory.chosen(windowID: id), "waiting-photo")
        XCTAssertEqual(GroupWindowPhotoSelection.takeFirstPhotoForOffer(windowID: id, picking: false), "waiting-photo")
        XCTAssertNil(GroupWindowPhotoSelection.takeFirstPhotoForOffer(windowID: id, picking: false))

        let model = GroupWindowScreenModel(client: client, windowID: id, moderation: GroupWindowFixtureModeration())
        _ = await model.loadWindow()
        for source in [WindowPhotoSource.camera, .library] {
            GroupFirstPhotoMemory.choose("waiting-photo", windowID: id)
            await model.deliver(.init(jpeg: Data([1]), source: source), memo: "")
            XCTAssertTrue(model.sendCompleted)
            XCTAssertNil(GroupWindowPhotoSelection.takeFirstPhotoForOffer(windowID: id, picking: false))
        }
    }

    @MainActor
    func testForegroundRepairsNilPhotoIDAndReusesItsJPEG() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupWindowLocalPhotoStore(root: root, keychain: { nil })
        let id = UUID().uuidString
        let jpeg = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }.jpegData(compressionQuality: 1))
        try await store.save(photo("kept", "me", .now), jpeg: jpeg, windowID: id)
        try await GroupWidgetCache.$testDirectory.withValue(root.appendingPathComponent("widget")) {
            GroupWidgetCache.offerForPlacement(windowID: id, windowName: "家族")
            XCTAssertNil(GroupWidgetCache.entry(windowID: id)?.photoID)
            await GroupWidgetCache.repairMissingImages(store: store)
            let cached = try XCTUnwrap(GroupWidgetCache.entry(windowID: id))
            XCTAssertEqual(cached.photoID, "kept")
            let url = try XCTUnwrap(GroupWidgetCache.imageURL(for: cached))
            let stamp = Date(timeIntervalSince1970: 123456)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
            await GroupWidgetCache.repairMissingImages(store: store)
            XCTAssertEqual(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, stamp)
        }
    }

    @MainActor
    func testCameraChecksAnUprightCanonicalPhotoBeforeConfirmation() async throws {
        struct Reject: MomentModerating {
            func requireSafeImage(at url: URL) async throws { throw MomentSharingError.sensitiveContent }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40), format: format).image { ctx in
            UIColor.orange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        }
        let portrait = UIImage(cgImage: try XCTUnwrap(source.cgImage), scale: 1, orientation: .right)
        let client = GroupWindowScreenFixture()
        let windows = try await client.windows()
        let window = try XCTUnwrap(windows.first)
        let model = GroupWindowScreenModel(client: client, windowID: window.id, moderation: GroupWindowFixtureModeration())
        let loaded = await model.loadWindow()
        XCTAssertTrue(loaded)
        let prepared = await model.prepare(capture: portrait)
        let photo = try XCTUnwrap(prepared)
        XCTAssertEqual(photo.source, .camera)
        let image = try XCTUnwrap(UIImage(data: photo.jpeg))
        XCTAssertEqual(image.size, CGSize(width: 40, height: 60))
        XCTAssertFalse(model.sendCompleted)
        let blocked = GroupWindowScreenModel(client: client, windowID: window.id, moderation: Reject())
        _ = await blocked.loadWindow()
        let rejected = await blocked.prepare(capture: portrait)
        XCTAssertNil(rejected)
        XCTAssertTrue(blocked.message?.contains("センシティブ") == true)
    }
#endif

    func testWidgetDatesStartAtTheSecondJapaneseMidnight() {
        let sent = midnight.addingTimeInterval(-1)
        XCTAssertFalse(GroupDeliveryDay.showsWidgetDate(sent: sent, now: sent))
        XCTAssertFalse(GroupDeliveryDay.showsWidgetDate(sent: sent, now: midnight.addingTimeInterval(86_399)))
        XCTAssertTrue(GroupDeliveryDay.showsWidgetDate(sent: sent, now: midnight.addingTimeInterval(86_400)))
    }
}
#endif
