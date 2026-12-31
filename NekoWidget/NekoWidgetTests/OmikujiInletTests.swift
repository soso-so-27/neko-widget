import UIKit
import XCTest
@testable import NekoWidget

/// The way in for a slip from the web's 猫おみくじ (12/30): which links are a
/// slip, the one address a slip is fetched from, and that a slip is kept once.
final class OmikujiInletTests: XCTestCase {
    private let first = "AbCdEfGhIjKlMnOpQrSt-_"
    private let second = "0123456789abcdefghijkl"

    private func id(_ raw: String, file: StaticString = #filePath, line: UInt = #line) throws -> OmikujiSlipID {
        try XCTUnwrap(OmikujiSlipID(raw), file: file, line: line)
    }

    private func link(_ raw: String) -> OmikujiLink? {
        URL(string: raw).flatMap(OmikujiLink.init(url:))
    }

    /// A picture of the web's sheet size (1080 x 1620) unless another is asked for.
    private func jpeg(width: CGFloat = 1_080, height: CGFloat = 1_620, colour: UIColor = .red) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .jpegData(withCompressionQuality: 0.8) { context in
                colour.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
    }

    private func temporaryStore() -> OmikujiSlipStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("omikuji-" + UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return OmikujiSlipStore(directory: directory)
    }

    func testSlipLinkCarriesItsID() throws {
        let firstID = try id(first)
        let secondID = try id(second)
        XCTAssertEqual(link("nekowidget://omikuji?c=" + first), .slip(firstID))
        XCTAssertEqual(link("NEKOWIDGET://OMIKUJI?c=" + second), .slip(secondID))
        // The Widget's tap: no id, the newest kept slip.
        XCTAssertEqual(link("nekowidget://omikuji"), .latest)
        XCTAssertEqual(OmikujiLink(url: OmikujiLink.latestURL), .latest)
    }

    func testMalformedSlipLinksAreNotLinks() {
        for raw in [
            "nekowidget://omikuji?",
            "nekowidget://omikuji?c=",
            "nekowidget://omikuji?c=short",
            "nekowidget://omikuji?c=" + String(repeating: "a", count: 65),
            "nekowidget://omikuji?c=" + first + "&c=" + second,
            "nekowidget://omikuji?c=" + first + "&u=https://example.com/x.jpg",
            "nekowidget://omikuji?id=" + first,
            "nekowidget://omikuji?c=..%2F..%2F..%2F..%2F..%2Fsecret",
            "nekowidget://omikuji?c=%41bCdEfGhIjKlMnOpQrSt-_",
            "nekowidget://omikuji?c=" + first + ".jpg",
            "nekowidget://omikuji?c=https://example.com/aaaaaaaaaaaaaaaa.jpg",
            "nekowidget://omikuji/c/" + first,
            "nekowidget://omikuji?c=" + first + "#x",
            "nekowidget://user@omikuji?c=" + first,
            "nekowidget://omikuji:8443?c=" + first,
            "nekowidget://photo?id=" + first,
            "https://play.nekonomado.com/omikuji/c/" + first
        ] {
            XCTAssertNil(link(raw), raw)
        }
    }

    func testBrokenSlipAddressesAreStillClaimed() throws {
        // A broken slip address ends at the way in, not at another screen.
        XCTAssertTrue(OmikujiLink.claims(try XCTUnwrap(URL(string: "nekowidget://omikuji?c=short"))))
        XCTAssertTrue(OmikujiLink.claims(try XCTUnwrap(URL(string: "nekowidget://omikuji/anything"))))
        XCTAssertFalse(OmikujiLink.claims(try XCTUnwrap(URL(string: "nekowidget://photos"))))
        XCTAssertFalse(OmikujiLink.claims(try XCTUnwrap(URL(string: "https://omikuji/?c=" + first))))
    }

    func testSlipIDAllowsOnlyURLSafeCharactersWithinLength() {
        XCTAssertNotNil(OmikujiSlipID(first))
        XCTAssertNotNil(OmikujiSlipID(String(repeating: "a", count: OmikujiSlipID.minimumLength)))
        XCTAssertNotNil(OmikujiSlipID(String(repeating: "Z", count: OmikujiSlipID.maximumLength)))
        XCTAssertNil(OmikujiSlipID(String(repeating: "a", count: OmikujiSlipID.minimumLength - 1)))
        XCTAssertNil(OmikujiSlipID(String(repeating: "a", count: OmikujiSlipID.maximumLength + 1)))
        for bad in ["aaaaaaaaaaaaaaaa/aaaa", "aaaaaaaaaaaaaaaa.jpg", "aaaaaaaaaaaaaaaa aaaa", "aaaaaaaaaaaaaaaa%2F",
                    "aaaaaaaaaaaaaaaa?x=1", "aaaaaaaaaaaaaaaa\n", "１２３４５６７８９０１２３４５６", "ねこねこねこねこねこねこねこねこ", ""] {
            XCTAssertNil(OmikujiSlipID(bad), bad)
        }
    }

    func testSlipIsFetchedOnlyFromTheFixedAddress() throws {
        let slip = try id(first)
        let url = try XCTUnwrap(OmikujiSlipSource.imageURL(for: slip))
        XCTAssertEqual(url.absoluteString, "https://play.nekonomado.com/omikuji/c/" + first + ".jpg")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, OmikujiSlipSource.host)
        XCTAssertNil(components.port)
        XCTAssertNil(components.user)
        XCTAssertNil(components.query)
        XCTAssertNil(components.fragment)
    }

    func testOnlyTheSheetSizedJPEGIsAccepted() {
        XCTAssertTrue(OmikujiSlipImage.isAcceptable(jpeg()))
        // 1/2: the web's sheet and no other size: not the sheet before 12/30
        // (1080 x 1350), not the sheet on its side, doubled, halved, or a square.
        for (width, height) in [(1_080, 1_350), (1_620, 1_080), (2_160, 3_240), (540, 810), (1_080, 1_080),
                                (1_080, 1_619), (1_081, 1_620), (8, 8)] {
            XCTAssertFalse(OmikujiSlipImage.isAcceptable(jpeg(width: CGFloat(width), height: CGFloat(height))),
                           "\(width) x \(height)")
        }
        XCTAssertFalse(OmikujiSlipImage.isAcceptable(Data()))
        XCTAssertFalse(OmikujiSlipImage.isAcceptable(Data("<html>not a picture</html>".utf8)))
        XCTAssertFalse(OmikujiSlipImage.isAcceptable(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).pngData { _ in }
        XCTAssertFalse(OmikujiSlipImage.isAcceptable(png))
        var oversize = jpeg()
        oversize.append(Data(count: OmikujiSlipImage.maximumByteCount))
        XCTAssertFalse(OmikujiSlipImage.isAcceptable(oversize))
    }

    func testPictureOfAnotherShapeIsNotKeptAndOneKeptBeforeLeaves() throws {
        let store = temporaryStore()
        let old = try id(first), sheet = try id(second)
        XCTAssertFalse(store.save(old, jpeg: jpeg(width: 1_080, height: 1_350)))
        XCTAssertEqual(store.ids(), [])
        // Kept by a build that took any size: it leaves the list with its picture.
        XCTAssertTrue(store.save(old, jpeg: jpeg()))
        XCTAssertTrue(store.save(sheet, jpeg: jpeg()))
        XCTAssertFalse(store.removeOtherShapes())
        try jpeg(width: 1_080, height: 1_350).write(to: store.imageURL(for: old))
        XCTAssertTrue(store.removeOtherShapes())
        XCTAssertEqual(store.ids(), [sheet])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: old).path))
        XCTAssertFalse(store.removeOtherShapes())
    }

    func testUnreadableListIsNotTakenForNoSlip() throws {
        let store = temporaryStore()
        let one = try id(first), two = try id(second)
        XCTAssertEqual(OmikujiInlet.kept(enabled: true, store: store), .nothing)
        XCTAssertEqual(store.readableIDs(), [])
        XCTAssertTrue(store.save(one, jpeg: jpeg()))
        XCTAssertEqual(OmikujiInlet.kept(enabled: true, store: store), .newest(one))
        XCTAssertEqual(OmikujiInlet.kept(enabled: false, store: store), .nothing)
        XCTAssertEqual(OmikujiInlet.kept(enabled: true, store: nil), .nothing)

        // After a restart, before the first unlock: the list is there, its bytes are not.
        let list = store.directory.appendingPathComponent("slips.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: list)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list) }
        try XCTSkipIf(FileManager.default.contents(atPath: list) != nil, "this run can read any file")
        XCTAssertNil(store.readableIDs())
        XCTAssertEqual(store.ids(), [])
        XCTAssertEqual(OmikujiInlet.kept(enabled: true, store: store), .unreadable)
        // The Widget's choice stays 猫おみくじ, not a window that ended.
        XCTAssertEqual(WidgetPhotoSource.omikuji(enabled: true, store: store).name,
                       NSLocalizedString("猫おみくじ", comment: ""))
        XCTAssertEqual(WidgetPhotoSource.omikujiSources(enabled: true, store: store).map(\.id), ["omikuji-slips"])
        // Nothing writes over a list it could not read, and a removal says it failed.
        XCTAssertFalse(store.save(two, jpeg: jpeg()))
        XCTAssertFalse(store.moveToFront(one))
        XCTAssertFalse(store.remove(one))
        XCTAssertFalse(OmikujiSlipRemoval.remove(one, from: store))
        XCTAssertGreaterThan(OmikujiInlet.unreadableRetryInterval, 0)
        XCTAssertLessThanOrEqual(OmikujiInlet.unreadableRetryInterval, 30 * 60)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list)
        XCTAssertEqual(store.readableIDs(), [one])
        XCTAssertEqual(OmikujiInlet.kept(enabled: true, store: store), .newest(one))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.imageURL(for: one).path))
        store.keepReadableWhileLocked()
        XCTAssertEqual(store.ids(), [one])
    }

    func testRemovalTellsWhetherTheSlipIsGone() throws {
        let store = temporaryStore()
        let one = try id(first), two = try id(second)
        XCTAssertFalse(OmikujiSlipRemoval.remove(one, from: nil))
        XCTAssertTrue(store.save(one, jpeg: jpeg()))
        XCTAssertTrue(store.save(two, jpeg: jpeg()))
        XCTAssertTrue(OmikujiSlipRemoval.remove(one, from: store))
        XCTAssertEqual(store.ids(), [two])
        // Already gone: the screen may close.
        XCTAssertTrue(OmikujiSlipRemoval.remove(one, from: store))
        XCTAssertEqual(store.ids(), [two])
    }

    @MainActor
    func testSlipThatCannotBeReceivedIsAFailureAndNothingIsKept() async throws {
        let store = temporaryStore()
        let slip = try id(first)
        let sheet = jpeg(), other = jpeg(width: 1_080, height: 1_350)
        func isFailed(_ receipt: OmikujiSlipReceipt) -> Bool {
            if case .failed = receipt { return true }
            return false
        }
        // No reply, and a picture that is not the sheet: said on the screen, nothing kept.
        let none = await OmikujiSlipReceiver.receive(.slip(slip), enabled: true, store: store, fetch: { _ in nil })
        XCTAssertTrue(isFailed(none))
        let wrong = await OmikujiSlipReceiver.receive(.slip(slip), enabled: true, store: store, fetch: { _ in other })
        XCTAssertTrue(isFailed(wrong))
        XCTAssertEqual(store.ids(), [])
        // 「もう一度」: the same link again, now with the sheet.
        let again = await OmikujiSlipReceiver.receive(.slip(slip), enabled: true, store: store, fetch: { _ in sheet })
        guard case let .slip(received) = again else { return XCTFail("not received") }
        XCTAssertEqual(received.id, slip)
        XCTAssertEqual(store.ids(), [slip])
        // Kept already: not fetched again.
        let kept = await OmikujiSlipReceiver.receive(.slip(slip), enabled: true, store: store, fetch: { _ in
            XCTFail("fetched again")
            return nil
        })
        guard case .slip = kept else { return XCTFail("not shown") }
        // The way in off, or the Widget tapped with nothing kept: closes without a message.
        for (link, enabled, place) in [(OmikujiLink.slip(slip), false, store), (.latest, true, temporaryStore())] {
            let nothing = await OmikujiSlipReceiver.receive(link, enabled: enabled, store: place, fetch: { _ in sheet })
            guard case .nothing = nothing else { return XCTFail("not nothing") }
        }
    }

    func testListItemsAreToldApartByTheirPlace() {
        let third = OmikujiSlipShelf.position(2, of: 30)
        XCTAssertEqual(third, String(format: NSLocalizedString("%@枚中%@枚目", comment: ""), "30", "3"))
        XCTAssertNotEqual(third, OmikujiSlipShelf.position(3, of: 30))
    }

    func testSameSlipIsKeptOnce() throws {
        let store = temporaryStore()
        let slip = try id(first)
        let picture = jpeg()
        XCTAssertNil(store.latest)
        XCTAssertFalse(store.contains(slip))

        XCTAssertTrue(store.save(slip, jpeg: picture))
        XCTAssertTrue(store.save(slip, jpeg: jpeg(colour: .blue)))
        XCTAssertEqual(store.ids(), [slip])
        // The second arrival did not replace the kept picture.
        XCTAssertEqual(try Data(contentsOf: store.imageURL(for: slip)), picture)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".jpg") }, [first + ".jpg"])
    }

    func testNewestReceivedSlipComesFirst() throws {
        let store = temporaryStore()
        let older = try id(first)
        let newer = try id(second)
        XCTAssertTrue(store.save(older, jpeg: jpeg()))
        XCTAssertTrue(store.save(newer, jpeg: jpeg()))
        XCTAssertEqual(store.ids(), [newer, older])
        XCTAssertEqual(store.latest, newer)

        // Received again: the same one slip, shown first again.
        XCTAssertTrue(store.save(older, jpeg: jpeg()))
        XCTAssertEqual(store.ids(), [older, newer])
        XCTAssertTrue(store.moveToFront(newer))
        XCTAssertEqual(store.ids(), [newer, older])
        let unknown = try id("zzzzzzzzzzzzzzzzzzzzzz")
        XCTAssertFalse(store.moveToFront(unknown))
    }

    func testUnacceptablePictureIsNotKept() throws {
        let store = temporaryStore()
        let slip = try id(first)
        XCTAssertFalse(store.save(slip, jpeg: Data("<html></html>".utf8)))
        XCTAssertEqual(store.ids(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: slip).path))
    }

    func testSlipWhosePictureIsGoneIsLeftOut() throws {
        let store = temporaryStore()
        let kept = try id(first)
        let gone = try id(second)
        XCTAssertTrue(store.save(kept, jpeg: jpeg()))
        XCTAssertTrue(store.save(gone, jpeg: jpeg()))
        try FileManager.default.removeItem(at: store.imageURL(for: gone))
        XCTAssertEqual(store.ids(), [kept])
        XCTAssertEqual(store.latest, kept)
    }

    func testOldestSlipsLeavePastTheLimit() throws {
        let store = temporaryStore()
        let picture = jpeg()
        var all: [OmikujiSlipID] = []
        for index in 0...OmikujiSlipStore.maximumCount {
            let slip = try id("slip-" + String(repeating: "0", count: 18 - String(index).count) + String(index))
            all.append(slip)
            XCTAssertTrue(store.save(slip, jpeg: picture))
        }
        XCTAssertEqual(store.ids().count, OmikujiSlipStore.maximumCount)
        XCTAssertEqual(store.latest, all.last)
        XCTAssertFalse(store.contains(all[0]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: all[0]).path))
    }

    func testRemovingAllLeavesNoSlipAndNoFile() throws {
        let store = temporaryStore()
        // Nothing kept yet: nothing to remove, and that is not a failure.
        XCTAssertTrue(store.removeAll())
        let one = try id(first), two = try id(second)
        XCTAssertTrue(store.save(one, jpeg: jpeg()))
        XCTAssertTrue(store.save(two, jpeg: jpeg()))
        XCTAssertTrue(OmikujiSlipRemoval.removeAll(from: store))
        XCTAssertEqual(store.ids(), [])
        XCTAssertNil(store.latest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: one).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: two).path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.directory.appendingPathComponent("slips.json").path))
        // A slip received afterwards is kept as usual.
        XCTAssertTrue(store.save(one, jpeg: jpeg()))
        XCTAssertEqual(store.ids(), [one])
    }

    @MainActor
    func testLookingAtAKeptSlipKeepsTheNewestAsItIs() throws {
        let store = temporaryStore()
        let one = try id(first), two = try id(second)
        XCTAssertTrue(store.save(one, jpeg: jpeg()))
        XCTAssertTrue(store.save(two, jpeg: jpeg()))
        // 設定 → 「猫おみくじ」: opening the older slip does not change the Widget's.
        XCTAssertEqual(OmikujiSlipReceiver.kept(one, in: store)?.id, one)
        XCTAssertEqual(store.ids(), [two, one])
        // 「ホーム画面に置く」 on it: that slip becomes the Widget's.
        XCTAssertTrue(OmikujiSlipReceiver.showOnWidget(one, in: store))
        XCTAssertEqual(store.ids(), [one, two])
        // A slip that is not kept is neither shown nor made the newest.
        XCTAssertTrue(store.removeAll())
        XCTAssertNil(OmikujiSlipReceiver.kept(one, in: store))
        XCTAssertFalse(OmikujiSlipReceiver.showOnWidget(one, in: store))
    }

    func testWindowCardAndWidgetChoiceShowOnlyWhileASlipIsKept() throws {
        let store = temporaryStore()
        let one = try id(first)
        // Nothing kept: no card in the まど tab, no line in 「表示する写真」.
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: store))
        XCTAssertNil(OmikujiInlet.newestSlip(enabled: true, store: store))
        XCTAssertEqual(WidgetPhotoSource.omikujiSources(enabled: true, store: store).map(\.id), [])
        XCTAssertTrue(store.save(one, jpeg: jpeg()))
        XCTAssertTrue(OmikujiSlipShelf.isShown(enabled: true, store: store))
        XCTAssertEqual(OmikujiInlet.newestSlip(enabled: true, store: store), one)
        XCTAssertEqual(WidgetPhotoSource.omikujiSources(enabled: true, store: store).map(\.id), ["omikuji-slips"])
        // The way in off, or no place to keep slips: as if nothing were kept.
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: false, store: store))
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: nil))
        XCTAssertEqual(WidgetPhotoSource.omikujiSources(enabled: false, store: store).map(\.id), [])
        XCTAssertEqual(WidgetPhotoSource.omikujiSources(enabled: true, store: nil).map(\.id), [])
        XCTAssertTrue(store.removeAll())
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: store))
        XCTAssertEqual(WidgetPhotoSource.omikujiSources(enabled: true, store: store).map(\.id), [])
    }

    func testWidgetChoiceKeepsItsIDAndNeverResolvesToNothing() throws {
        // Placed Widgets keep this id; changing it would leave them without a source.
        XCTAssertEqual(OmikujiInlet.widgetSourceID, "omikuji-slips")
        XCTAssertNotEqual(OmikujiInlet.widgetSourceID, WidgetPhotoSource.personalLibraryID)
        XCTAssertFalse(WidgetPhotoSource.isFamilyWindowSourceID(OmikujiInlet.widgetSourceID))
        let store = temporaryStore()
        // With a slip: 猫おみくじ. Without one, or with the way in off: the same
        // shape as a window that ended (the id stays), never this iPhone's photos.
        XCTAssertTrue(store.save(try id(first), jpeg: jpeg()))
        let kept = WidgetPhotoSource.omikuji(enabled: true, store: store)
        XCTAssertEqual(kept.id, "omikuji-slips")
        XCTAssertEqual(kept.name, NSLocalizedString("猫おみくじ", comment: ""))
        for gone in [WidgetPhotoSource.omikuji(enabled: false, store: store),
                     WidgetPhotoSource.omikuji(enabled: true, store: nil),
                     WidgetPhotoSource.omikuji(enabled: true, store: temporaryStore())] {
            XCTAssertEqual(gone.id, "omikuji-slips")
            XCTAssertEqual(gone.name, NSLocalizedString("前のまど", comment: ""))
            XCTAssertEqual(gone.detail, NSLocalizedString("別のまどを選んでください", comment: ""))
        }
        // In this build the way in is off: the id still resolves, to that shape.
        XCTAssertEqual(WidgetPhotoSource.resolvedSource(id: "omikuji-slips")?.id, "omikuji-slips")
        XCTAssertTrue(WidgetPhotoSource.omikujiSources().isEmpty)
    }

    func testOneSlipIsRemovedAndTheOthersKeepTheirOrder() throws {
        let store = temporaryStore()
        let one = try id(first), two = try id(second), three = try id("zzzzzzzzzzzzzzzzzzzzzz")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(store.save(one, jpeg: jpeg(), now: start))
        XCTAssertTrue(store.save(two, jpeg: jpeg(), now: start.addingTimeInterval(60)))
        XCTAssertTrue(store.save(three, jpeg: jpeg(), now: start.addingTimeInterval(120)))
        XCTAssertEqual(store.ids(), [three, two, one])
        // The middle one: gone with its picture; the rest as they were.
        XCTAssertTrue(store.remove(two))
        XCTAssertEqual(store.ids(), [three, one])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: two).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.imageURL(for: one).path))
        // A slip that is not kept: nothing changes.
        XCTAssertFalse(store.remove(two))
        XCTAssertEqual(store.ids(), [three, one])
        // The newest: the next one is the newest now.
        XCTAssertTrue(store.remove(three))
        XCTAssertEqual(store.latest, one)
        // The last: nothing is left, not the list either; the card and the Widget's choice go.
        XCTAssertTrue(OmikujiSlipRemoval.remove(one, from: store))
        XCTAssertEqual(store.ids(), [])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.directory.appendingPathComponent("slips.json").path))
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: store))
        // Received again afterwards: kept as usual.
        XCTAssertTrue(store.save(two, jpeg: jpeg()))
        XCTAssertEqual(store.ids(), [two])
    }

    func testWidgetPiecesAreWhereTheWebDrawsThem() throws {
        // The web's sheet (src.html draw()): 1080 x 1620, Japanese and English alike.
        let sheet = CGRect(x: 0, y: 0, width: OmikujiSlipLayout.sheetWidth, height: OmikujiSlipLayout.sheetHeight)
        XCTAssertEqual(sheet.size, CGSize(width: 1_080, height: 1_620))
        let card = CGRect(x: 63, y: 176, width: 589, height: 684)      // the photo card, turned
        let box = CGRect(x: 688, y: 190, width: 322, height: 648)      // the fortune, to its outer rule
        let strokes = CGRect(x: 90, y: 887, width: 900, height: 38)    // the one line's strokes
        typealias Piece = OmikujiSlipLayout.Piece
        for piece in Piece.allCases {
            XCTAssertTrue(sheet.contains(piece.sheetRect), "\(piece)")
            // What is painted over lies inside the piece.
            for covered in piece.coveredRects { XCTAssertTrue(piece.sheetRect.contains(covered), "\(piece)") }
        }
        // The title (x 380-700, y 85-131) whole; not the year (to x 220) or the
        // number (from x 915) beside it, nor the heading's rule (y 148) or the
        // sheet's rules above (to y 53).
        let title = CGRect(x: 380, y: 85, width: 320, height: 46)
        XCTAssertTrue(Piece.heading.sheetRect.contains(title))
        XCTAssertGreaterThan(Piece.heading.sheetRect.minX, 220)
        XCTAssertLessThan(Piece.heading.sheetRect.maxX, 915)
        XCTAssertGreaterThan(Piece.heading.sheetRect.minY, 53)
        XCTAssertLessThan(Piece.heading.sheetRect.maxY, 148)
        XCTAssertTrue(Piece.photo.sheetRect.contains(card))
        XCTAssertGreaterThan(Piece.photo.sheetRect.minX, 54)           // clear of the sheet's inner rule
        XCTAssertLessThan(Piece.photo.sheetRect.maxX, box.minX)
        XCTAssertLessThanOrEqual(Piece.photo.sheetRect.maxY, strokes.minY)
        XCTAssertEqual(Piece.fortune.sheetRect, box)
        XCTAssertTrue(Piece.line.sheetRect.contains(strokes))
        XCTAssertLessThan(Piece.line.sheetRect.maxY, 956)              // above the rule under it
        // The sayings: from their first stroke (y 986) to above the address line (y 1541).
        XCTAssertLessThanOrEqual(Piece.sayings.sheetRect.minY, 986)
        XCTAssertGreaterThan(Piece.sayings.sheetRect.minY, 960)
        XCTAssertLessThanOrEqual(Piece.sayings.sheetRect.maxY, 1_540)
        XCTAssertLessThanOrEqual(Piece.sayings.sheetRect.minX, 100)    // an English line may be 880 wide
        XCTAssertGreaterThanOrEqual(Piece.sayings.sheetRect.maxX, 980)
        // The painted corners stay clear of a Japanese column (x 158-922).
        for covered in Piece.sayings.coveredRects {
            XCTAssertTrue(covered.maxX <= 158 || covered.minX >= 922)
            XCTAssertGreaterThan(covered.minY, 1_495)                  // under an English sheet's last row
        }
    }

    func testEachWidgetSizeIsFilledWithoutOverlap() throws {
        for size in OmikujiSlipLayout.WidgetSize.allCases {
            let frame = CGRect(origin: .zero, size: size.reference)
            let inset = size.ruleInset.map { frame.insetBy(dx: $0 + 2, dy: $0 + 2) } ?? frame
            let cells = size.cells
            XCTAssertFalse(cells.isEmpty)
            var drawn: [CGRect] = []
            for placement in cells {
                XCTAssertTrue(inset.contains(placement.cell), "\(size) \(placement.piece)")
                // The piece fitted in its cell and centred, as the Widget draws it.
                let source = placement.piece.sheetRect.size
                let scale = min(placement.cell.width / source.width, placement.cell.height / source.height)
                let fitted = CGSize(width: source.width * scale, height: source.height * scale)
                // Marks only, or faded at the edges, never both; a piece that reaches
                // the Widget's edge is neither.
                XCTAssertFalse(placement.piece.keepsMarksOnly && placement.piece.fade > 0)
                // The cell has the piece's own shape: no room left over inside it.
                XCTAssertEqual(fitted.width, placement.cell.width, accuracy: placement.cell.width * 0.03)
                XCTAssertEqual(fitted.height, placement.cell.height, accuracy: placement.cell.height * 0.03)
                drawn.append(CGRect(x: placement.cell.midX - fitted.width / 2, y: placement.cell.midY - fitted.height / 2,
                                    width: fitted.width, height: fitted.height))
                // Words stay readable: the one line (40 px on the sheet) and an
                // English saying's heading (30 px) are 8.5 pt or more.
                // The small Widget's one line is smaller (it was 7.1 pt edge to edge).
                if placement.piece == .line { XCTAssertGreaterThanOrEqual(40 * scale, size == .small ? 6.5 : 8.5) }
                if placement.piece == .sayings { XCTAssertGreaterThanOrEqual(30 * scale, 8.5) }
            }
            for (index, one) in drawn.enumerated() {
                for other in drawn[(index + 1)...] { XCTAssertFalse(one.intersects(other), "\(size)") }
            }
            // On another iPhone's Widget the cells keep their places.
            let smaller = CGSize(width: size.reference.width * 0.9, height: size.reference.height * 0.9)
            for (placement, scaled) in zip(cells, size.cells(in: smaller)) {
                XCTAssertEqual(scaled.piece, placement.piece)
                XCTAssertEqual(scaled.cell.minX, placement.cell.minX * 0.9, accuracy: 0.001)
                XCTAssertEqual(scaled.cell.height, placement.cell.height * 0.9, accuracy: 0.001)
            }
        }
        // Small: the title, the photo beside the fortune, the one line. The
        // photo card (6 px inside its piece) and the fortune's rule stay 5% or
        // more of the width from the sides, the same room at both; the fortune
        // is as large as it was edge to edge (170 / 952 pt a pixel); the one
        // line is whole, inside the same room.
        let small = OmikujiSlipLayout.WidgetSize.small
        XCTAssertEqual(small.cells.map(\.piece), [.heading, .photo, .fortune, .line])
        let width = small.reference.width
        let smallPhoto = small.cells[1].cell, smallFortune = small.cells[2].cell, smallLine = small.cells[3].cell
        let cardLeft = smallPhoto.minX + 6 * smallPhoto.width / OmikujiSlipLayout.Piece.photo.sheetRect.width
        XCTAssertGreaterThanOrEqual(cardLeft, width * 0.05)
        XCTAssertLessThanOrEqual(cardLeft, width * 0.065)
        XCTAssertEqual(width - smallFortune.maxX, cardLeft, accuracy: 0.5)
        XCTAssertEqual(smallFortune.width / OmikujiSlipLayout.Piece.fortune.sheetRect.width, 170.0 / 952.0, accuracy: 0.002)
        XCTAssertGreaterThanOrEqual(smallLine.minX, width * 0.05)
        XCTAssertLessThanOrEqual(smallLine.maxX, width * 0.95)
        XCTAssertEqual(smallPhoto.midY, smallFortune.midY, accuracy: 0.5)
        XCTAssertLessThan(small.cells[0].cell.maxY, smallFortune.minY)
        XCTAssertGreaterThan(smallLine.minY, smallFortune.maxY)
        XCTAssertLessThan(smallLine.maxY, small.reference.height * 0.95)
        // Medium: equal room left of the photo, between, and right of the fortune.
        let medium = OmikujiSlipLayout.WidgetSize.medium
        let photo = try XCTUnwrap(medium.cells.first { $0.piece == .photo }).cell
        let fortune = try XCTUnwrap(medium.cells.first { $0.piece == .fortune }).cell
        XCTAssertEqual(photo.minX, fortune.minX - photo.maxX, accuracy: 1)
        XCTAssertEqual(photo.minX, medium.reference.width - fortune.maxX, accuracy: 1)
        XCTAssertEqual(photo.height, fortune.height)
        // Large: the pair above, the one line, the sayings below.
        let large = OmikujiSlipLayout.WidgetSize.large.cells
        XCTAssertEqual(large.map(\.piece), [.photo, .fortune, .line, .sayings])
        XCTAssertLessThan(large[0].cell.maxY, large[2].cell.minY)
        XCTAssertLessThan(large[2].cell.maxY, large[3].cell.minY)
    }

    func testWidgetCutsFollowTheDecodedSizeAndOtherShapesHaveNoPlace() throws {
        XCTAssertEqual(OmikujiSlipLayout.pixelRect(OmikujiSlipLayout.Piece.fortune.sheetRect,
                                                   pixelWidth: 1_080, pixelHeight: 1_620),
                       CGRect(x: 688, y: 190, width: 322, height: 648))
        let small = try XCTUnwrap(OmikujiSlipLayout.pixelRect(OmikujiSlipLayout.Piece.photo.sheetRect,
                                                              pixelWidth: 733, pixelHeight: 1_100))
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 733, height: 1_100).contains(small))
        XCTAssertEqual(small.width / small.height, 612.0 / 720.0, accuracy: 0.01)
        // Not the 2:3 sheet (a 4:5 picture, a square, nothing): no place on it.
        let photo = OmikujiSlipLayout.Piece.photo.sheetRect
        XCTAssertNil(OmikujiSlipLayout.pixelRect(photo, pixelWidth: 1_080, pixelHeight: 1_350))
        XCTAssertNil(OmikujiSlipLayout.pixelRect(photo, pixelWidth: 8, pixelHeight: 8))
        XCTAssertNil(OmikujiSlipLayout.pixelRect(photo, pixelWidth: 0, pixelHeight: 0))
        // The spots colours are read from: the ground in the heading's band, clear
        // of its words; the sheet's outer rule at the top.
        XCTAssertTrue(CGRect(x: 240, y: 70, width: 130, height: 76).contains(OmikujiSlipLayout.groundSpot))
        XCTAssertTrue(CGRect(x: 100, y: 23, width: 880, height: 7).contains(OmikujiSlipLayout.ruleSpot))
        // The まど tab's card: 16:10, two cells side by side that fill it, each
        // cell the shape of what is cut for it.
        let card = CGRect(origin: .zero, size: OmikujiSlipLayout.windowCardSize)
        XCTAssertEqual(card.width / card.height, 1.6, accuracy: 0.001)
        let photoCell = OmikujiSlipLayout.windowCardPhotoCell, fortuneCell = OmikujiSlipLayout.windowCardFortuneCell
        XCTAssertEqual(photoCell.union(fortuneCell), card)
        XCTAssertEqual(photoCell.maxX, fortuneCell.minX)
        let cardPhoto = OmikujiSlipLayout.windowCardPhoto, cardFortune = OmikujiSlipLayout.windowCardFortune
        XCTAssertEqual(cardPhoto.width / cardPhoto.height, photoCell.width / photoCell.height, accuracy: 0.01)
        XCTAssertEqual(cardFortune.width / cardFortune.height, fortuneCell.width / fortuneCell.height, accuracy: 0.01)
        // The photo: inside the picture on its white card (x 104-610, y 214-724,
        // turned a little), above the name written under it.
        XCTAssertTrue(CGRect(x: 122, y: 232, width: 478, height: 476).contains(cardPhoto))
        // The fortune: its words (y 272-788) with the paper beside its box, clear
        // of the photo card (to x 652) and of the sheet's rules (from x 1026).
        XCTAssertTrue(cardFortune.contains(CGRect(x: 700, y: 262, width: 300, height: 530)))
        XCTAssertGreaterThan(cardFortune.minX, 660)
        XCTAssertLessThan(cardFortune.maxX, 1_026)
    }

    func testRuleColourInkAndFade() {
        // The sheet's outer rule: gold leaf (#f7e3a1, #c9a24a) or red (#bf2a1f).
        XCTAssertTrue(OmikujiSlipLayout.ruleIsGold(red: 0xF7, green: 0xE3))
        XCTAssertTrue(OmikujiSlipLayout.ruleIsGold(red: 0xC9, green: 0xA2))
        XCTAssertFalse(OmikujiSlipLayout.ruleIsGold(red: 0xBF, green: 0x2A))
        // The one line: a stroke is ink, the paper (240), the card's shadow on
        // it (214) and a gold flake (155) are nothing.
        XCTAssertEqual(OmikujiSlipLayout.inkAmount(luminance: 35), 255)
        XCTAssertEqual(OmikujiSlipLayout.inkAmount(luminance: 240), 0)
        XCTAssertEqual(OmikujiSlipLayout.inkAmount(luminance: 214), 0)
        XCTAssertEqual(OmikujiSlipLayout.inkAmount(luminance: 155), 0)
        XCTAssertEqual(OmikujiSlipLayout.inkAmount(luminance: 105), 128)
        // What is drawn on the paper: the grain (within 10 of the ground) is let
        // through, a rule between the sayings (36 away) and a stroke are kept.
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 0), 0)
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 10), 0)
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 11), 0)
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 18), 127)
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 25), 255)
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 36), 255)
        XCTAssertEqual(OmikujiSlipLayout.markAmount(difference: 200), 255)
        XCTAssertTrue(OmikujiSlipLayout.Piece.sayings.keepsMarksOnly)
        XCTAssertEqual(OmikujiSlipLayout.Piece.allCases.filter(\.keepsMarksOnly), [.heading, .sayings])
        // A faded edge: nothing at the edge, whole from `fade` pixels in, the same at both ends.
        XCTAssertEqual(OmikujiSlipLayout.fadeAmount(at: 0, length: 100, fade: 8), 0.0625, accuracy: 0.0001)
        XCTAssertEqual(OmikujiSlipLayout.fadeAmount(at: 99, length: 100, fade: 8), 0.0625, accuracy: 0.0001)
        XCTAssertEqual(OmikujiSlipLayout.fadeAmount(at: 8, length: 100, fade: 8), 1)
        XCTAssertEqual(OmikujiSlipLayout.fadeAmount(at: 50, length: 100, fade: 8), 1)
        XCTAssertEqual(OmikujiSlipLayout.fadeAmount(at: 0, length: 100, fade: 0), 1)
    }

    func testWayInIsOffInThisBuild() {
        // Public and test builds: the slip link opens nothing.
        XCTAssertFalse(OmikujiInlet.isEnabled)
        XCTAssertNil(URL(string: "nekowidget://omikuji?c=" + first).flatMap(WidgetPhotoOpening.init(url:)))
    }
}
