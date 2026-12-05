#if targetEnvironment(simulator)
import XCTest
@testable import NekoWidget

final class GroupDeliverySuggestionTests: XCTestCase {
    @MainActor func testLeftAndPausedConversationsAreDeleted() async throws {
        for leaves in [true, false] {
            let id = UUID().uuidString
            let me = GroupMember(id: "fixture-user", personID: "fixture-person", displayName: "自分",
                                 role: .member, state: .active, devices: [])
            var window = GroupWindow(id: id, name: "削除試験のまど", revision: 1, keyEpoch: 1,
                                     myParticipantID: me.id, myRole: .member, state: .active,
                                     members: [me], deliveryStatus: .active)
            let error: Error? = await withCheckedContinuation { continuation in
                GroupDeliverySuggestions.donate(window) { continuation.resume(returning: $0) }
            }
            let defaults = try XCTUnwrap(UserDefaults(suiteName: SharedContainer.appGroupIdentifier))
            let key = "group-delivery.suggestion." + id
            defer { defaults.removeObject(forKey: key) }
            if let error {
                print("SIRIKIT rejected donation: \(error)")
                throw error
            }
            XCTAssertNotNil(defaults.string(forKey: key))
            if leaves {
                let deleted = expectation(description: "SiriKit completed deletion after leaving")
                GroupDeliverySuggestions.left(id) { error in
                    XCTAssertNil(error)
                    deleted.fulfill()
                }
                await fulfillment(of: [deleted], timeout: 120)
            } else {
                window.deliveryStatus = .paused
                // Reconcile this test window without touching any other simulator conversation.
                let prefix = "group-delivery.suggestion."
                let otherIDs = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) && $0 != key }
                GroupDeliverySuggestions.reconcile([window], unreadable: Set(otherIDs.map { String($0.dropFirst(prefix.count)) }))
                let deleted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    UserDefaults(suiteName: SharedContainer.appGroupIdentifier)?.object(forKey: key) == nil
                }, object: nil)
                await fulfillment(of: [deleted], timeout: 120)
            }
            XCTAssertNil(defaults.object(forKey: key), "SiriKit did not acknowledge deletion")
            print("SIRIKIT delete \(leaves ? "left" : "paused") acknowledged=\(defaults.object(forKey: key) == nil)")
        }
    }
}
#endif
