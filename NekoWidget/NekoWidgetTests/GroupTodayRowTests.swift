#if targetEnvironment(simulator)
import XCTest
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

    func testWidgetDatesStartAtTheSecondJapaneseMidnight() {
        let sent = midnight.addingTimeInterval(-1)
        XCTAssertFalse(GroupDeliveryDay.showsWidgetDate(sent: sent, now: sent))
        XCTAssertFalse(GroupDeliveryDay.showsWidgetDate(sent: sent, now: midnight.addingTimeInterval(86_399)))
        XCTAssertTrue(GroupDeliveryDay.showsWidgetDate(sent: sent, now: midnight.addingTimeInterval(86_400)))
    }
}
#endif
