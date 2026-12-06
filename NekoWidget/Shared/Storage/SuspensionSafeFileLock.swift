import Darwin
import Foundation

/// The calling thread owns the descriptor and completes its synchronous commit.
/// An expiration callback must never unlock another thread's in-flight write.
enum SuspensionSafeFileLock {
    private static let activityKey = "jp.nekowidget.file-lock-activity"

    static func withExclusive<Value>(
        _ descriptor: Int32, failure: (Int32) -> Swift.Error,
        _ operation: () throws -> Value
    ) throws -> Value {
#if os(iOS)
        let thread = Thread.current.threadDictionary
        if let active = thread[activityKey] as? Activity {
            return try active.withLock(descriptor, failure: failure, operation)
        }
        let activity = Activity()
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Finish a shared file operation") {
            activity.handleGrant(expired: $0)
        }
        defer { activity.finish() }
        guard activity.waitForGrant() else { throw failure(ECANCELED) }
        thread[activityKey] = activity
        defer { thread.removeObject(forKey: activityKey) }
        return try activity.withLock(descriptor, failure: failure, operation)
#else
        guard flock(descriptor, LOCK_EX) == 0 else { throw failure(errno) }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try operation()
#endif
    }

    final class Activity: @unchecked Sendable {
        private let condition = NSCondition()
        private var granted = false
        private var expired = false
        private var finished = false

        func handleGrant(expired: Bool) {
            condition.lock()
            defer { condition.unlock() }
            if expired {
                self.expired = true
            } else {
                granted = true
            }
            condition.broadcast()
            // The original grant and any later expiry both cover the final
            // unlock. Initial denial and late delivery require no work.
            while granted && !finished { condition.wait() }
        }

        func waitForGrant() -> Bool {
            condition.lock()
            defer { condition.unlock() }
            let deadline = Date(timeIntervalSinceNow: 1)
            while !granted && !expired && !finished {
                if !condition.wait(until: deadline) { return false }
            }
            return granted && !expired && !finished
        }

        func finish() {
            condition.lock()
            finished = true
            condition.broadcast()
            condition.unlock()
        }

        func withLock<Value>(_ descriptor: Int32, failure: (Int32) -> Swift.Error,
                             _ operation: () throws -> Value) throws -> Value {
            try acquire(descriptor, failure: failure)
            defer { _ = flock(descriptor, LOCK_UN) }
            return try operation()
        }

        private func acquire(_ descriptor: Int32, failure: (Int32) -> Swift.Error) throws {
            condition.lock()
            defer { condition.unlock() }
            while granted && !expired && !finished {
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return }
                let code = errno
                if code == EINTR { continue }
                guard code == EWOULDBLOCK else { throw failure(code) }
                // Expiry wakes a contended waiter, including a nested lock.
                _ = condition.wait(until: Date(timeIntervalSinceNow: 0.01))
            }
            throw failure(ECANCELED)
        }
    }
}
