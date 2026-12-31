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

    private func jpeg(side: CGFloat = 8) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .jpegData(withCompressionQuality: 0.8) { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: side, height: side))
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

    func testOnlyABoundedJPEGIsAccepted() {
        XCTAssertTrue(OmikujiSlipImage.isAcceptable(jpeg()))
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
        XCTAssertFalse(OmikujiSlipImage.isAcceptable(jpeg(side: CGFloat(OmikujiSlipImage.maximumPixelDimension + 1))))
    }

    func testSameSlipIsKeptOnce() throws {
        let store = temporaryStore()
        let slip = try id(first)
        let picture = jpeg()
        XCTAssertNil(store.latest)
        XCTAssertFalse(store.contains(slip))

        XCTAssertTrue(store.save(slip, jpeg: picture))
        XCTAssertTrue(store.save(slip, jpeg: jpeg(side: 16)))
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

    func testSettingsRowShowsOnlyOnceASlipIsKept() throws {
        let store = temporaryStore()
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: store))
        XCTAssertTrue(store.save(try id(first), jpeg: jpeg()))
        XCTAssertTrue(OmikujiSlipShelf.isShown(enabled: true, store: store))
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: false, store: store))
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: nil))
        XCTAssertTrue(store.removeAll())
        XCTAssertFalse(OmikujiSlipShelf.isShown(enabled: true, store: store))
    }

    func testWidgetPartsStayInsideTheSheetAndHoldThePhotoAndTheFortune() throws {
        // The web's sheet (src.html draw()): the photo card and the fortune.
        let photo = CGRect(x: 63, y: 176, width: 589, height: 684)
        let fortune = CGRect(x: 690, y: 192, width: 318, height: 644)
        let sheet = OmikujiSlipLayout.sheetRect(for: .whole)
        XCTAssertEqual(sheet, CGRect(x: 0, y: 0, width: 1_080, height: 1_620))
        for part in [OmikujiSlipLayout.Part.photoAndFortuneWithHeading, .photoAndFortune] {
            let rect = OmikujiSlipLayout.sheetRect(for: part)
            XCTAssertTrue(sheet.contains(rect))
            XCTAssertTrue(rect.contains(photo))
            XCTAssertTrue(rect.contains(fortune))
            // Above the three sayings (their first stroke is at y 986).
            XCTAssertLessThanOrEqual(rect.maxY, 986)
        }
        // The square part holds the heading (y 108) and the one line (y 906).
        let square = OmikujiSlipLayout.sheetRect(for: .photoAndFortuneWithHeading)
        XCTAssertLessThan(square.minY, 85)
        XCTAssertGreaterThan(square.maxY, 930)
        // The wide part starts under the heading's rule (y 150) and ends above the one line.
        let wide = OmikujiSlipLayout.sheetRect(for: .photoAndFortune)
        XCTAssertGreaterThan(wide.minY, 152)
        XCTAssertLessThan(wide.maxY, 884)
    }

    func testWidgetCropFollowsTheDecodedSizeAndLeavesOtherShapesWhole() throws {
        XCTAssertEqual(OmikujiSlipLayout.crop(for: .photoAndFortune, pixelWidth: 1_080, pixelHeight: 1_620),
                       CGRect(x: 60, y: 168, width: 952, height: 704))
        // The Widget decodes to 1100 on the long side: 733 x 1100.
        let small = try XCTUnwrap(OmikujiSlipLayout.crop(for: .photoAndFortuneWithHeading,
                                                         pixelWidth: 733, pixelHeight: 1_100))
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 733, height: 1_100).contains(small))
        XCTAssertEqual(small.width / small.height, 952.0 / 932.0, accuracy: 0.01)
        XCTAssertNil(OmikujiSlipLayout.crop(for: .whole, pixelWidth: 1_080, pixelHeight: 1_620))
        // Not the 2:3 sheet (a 4:5 picture, a square, nothing): shown whole.
        XCTAssertNil(OmikujiSlipLayout.crop(for: .photoAndFortune, pixelWidth: 1_080, pixelHeight: 1_350))
        XCTAssertNil(OmikujiSlipLayout.crop(for: .photoAndFortune, pixelWidth: 8, pixelHeight: 8))
        XCTAssertNil(OmikujiSlipLayout.crop(for: .photoAndFortune, pixelWidth: 0, pixelHeight: 0))
        // The spot the ground's colour is read from is in the heading's band, clear of its words.
        let spot = try XCTUnwrap(OmikujiSlipLayout.pixelRect(OmikujiSlipLayout.groundSpot,
                                                             pixelWidth: 733, pixelHeight: 1_100))
        XCTAssertGreaterThanOrEqual(spot.width, 1)
        XCTAssertTrue(CGRect(x: 240, y: 70, width: 130, height: 76).contains(OmikujiSlipLayout.groundSpot))
    }

    func testWayInIsOffInThisBuild() {
        // Public and test builds: the slip link opens nothing.
        XCTAssertFalse(OmikujiInlet.isEnabled)
        XCTAssertNil(URL(string: "nekowidget://omikuji?c=" + first).flatMap(WidgetPhotoOpening.init(url:)))
    }
}
