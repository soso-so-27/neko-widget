import XCTest
@testable import NekoWidget

/// 12/30: on the iPhone that made a みんなに公開するまど, the maker's own
/// photos are not arrivals and the maker is not one of its receivers.
final class PublicWindowOwnershipTests: XCTestCase {
    private let mine = "w-0123456789abcdef"
    private let theirs = "w-fedcba9876543210"
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "public-window-ownership-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testOnlyTheMakersOwnWindowStopsCountingArrivals() {
        let owned: Set<String> = [mine]
        XCTAssertFalse(PublicWindowOwnership.countsArrivals(mine, owned: owned))
        // A window received from somebody else, and build-owned windows, as before.
        XCTAssertTrue(PublicWindowOwnership.countsArrivals(theirs, owned: owned))
        XCTAssertTrue(PublicWindowOwnership.countsArrivals("official-cats", owned: owned))
        XCTAssertTrue(PublicWindowOwnership.countsArrivals("official-cats", owned: ["official-cats"]))
        XCTAssertTrue(PublicWindowOwnership.countsArrivals(mine, owned: []))
    }

    func testReceiversShownLeavesOutThisIPhoneWhileItIsCounted() {
        XCTAssertEqual(PublicWindowOwnership.receiversShown(1, thisIPhoneIsCounted: true), 0)
        XCTAssertEqual(PublicWindowOwnership.receiversShown(4, thisIPhoneIsCounted: true), 3)
        XCTAssertEqual(PublicWindowOwnership.receiversShown(3, thisIPhoneIsCounted: false), 3)
        XCTAssertEqual(PublicWindowOwnership.receiversShown(0, thisIPhoneIsCounted: true), 0)
    }

    func testAMakerCountedBeforeIsFoundAndStaysCountedUntilTheLeaveIsSent() {
        defaults.set([mine, theirs], forKey: "publicWindow.joined.v1")
        XCTAssertEqual(PublicWindowAttendance.ownJoined(owned: [mine], defaults: defaults), [mine])
        XCTAssertEqual(PublicWindowAttendance.ownJoined(owned: [], defaults: defaults), [])
        XCTAssertTrue(PublicWindowAttendance.isCounted(mine, defaults: defaults))

        defaults.set([theirs], forKey: "publicWindow.joined.v1")
        defaults.set([mine], forKey: "publicWindow.leaving.v1")
        XCTAssertTrue(PublicWindowAttendance.isCounted(mine, defaults: defaults))

        defaults.set([String](), forKey: "publicWindow.leaving.v1")
        XCTAssertFalse(PublicWindowAttendance.isCounted(mine, defaults: defaults))
        XCTAssertTrue(PublicWindowAttendance.isCounted(theirs, defaults: defaults))
    }

    func testAReportedWindowIsRememberedUntilItIsReceivedAgain() {
        XCTAssertFalse(PublicWindowAttendance.isReported(theirs, defaults: defaults))
        PublicWindowAttendance.setReported(theirs, true, defaults: defaults)
        PublicWindowAttendance.setReported(theirs, true, defaults: defaults)
        XCTAssertTrue(PublicWindowAttendance.isReported(theirs, defaults: defaults))
        XCTAssertFalse(PublicWindowAttendance.isReported(mine, defaults: defaults))
        XCTAssertEqual(defaults.stringArray(forKey: "publicWindow.reported.v1"), [theirs])
        // Only windows people made can be reported.
        PublicWindowAttendance.setReported("official-cats", true, defaults: defaults)
        XCTAssertFalse(PublicWindowAttendance.isReported("official-cats", defaults: defaults))
        PublicWindowAttendance.setReported(theirs, false, defaults: defaults)
        XCTAssertFalse(PublicWindowAttendance.isReported(theirs, defaults: defaults))
    }

    func testOnlyAKeyOfAWindowAPersonMadeCanBeLetGo() {
        // Closing is for windows people made; nothing is looked up for any other id.
        XCTAssertThrowsError(try PublicWindowOwnerStore.remove("official-cats"))
        XCTAssertThrowsError(try PublicWindowOwnerStore.remove("w-short"))
    }

    func testTheMakersIPhoneDoesNotJoinItsOwnWindow() async {
        // Answered before anything is sent or marked.
        let outcome = await PublicWindowAttendance.join(mine, defaults: defaults, owned: [mine])
        XCTAssertEqual(outcome, .joined)
        XCTAssertFalse(PublicWindowAttendance.isCounted(mine, defaults: defaults))
        XCTAssertNil(defaults.dictionary(forKey: "publicWindow.tokens.v1"))
    }
}
