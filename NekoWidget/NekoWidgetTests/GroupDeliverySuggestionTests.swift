#if MADO_SHARE_CAPTURE && targetEnvironment(simulator)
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
                throw XCTSkip("Simulator rejected SiriKit donation: \(error)")
            }
            XCTAssertNotNil(defaults.string(forKey: key))
            if leaves { GroupDeliverySuggestions.left(id) }
            else {
                window.deliveryStatus = .paused
                GroupDeliverySuggestions.reconcile([window], unreadable: [])
            }
            for _ in 0..<50 where defaults.object(forKey: key) != nil {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertNil(defaults.object(forKey: key), "SiriKit did not acknowledge deletion")
            print("SIRIKIT delete \(leaves ? "left" : "paused") acknowledged=\(defaults.object(forKey: key) == nil)")
        }
    }
}
#endif
