import Darwin
import Foundation

/// The calling thread owns the descriptor and completes its synchronous commit.
/// An expiration callback must never unlock another thread's in-flight write.
enum SuspensionSafeFileLock {
    protocol ActivityError: Swift.Error {}
    struct GrantUnavailable: ActivityError {}
    struct Expired: ActivityError {}

    private static let activityKey = "jp.nekowidget.file-lock-activity"
#if DEBUG && os(iOS)
    @TaskLocal static var testingGrant: (@Sendable (Activity) -> Void)?
    @TaskLocal static var testingBeforeExpirationCheck: (@Sendable (Activity) -> Void)?
#endif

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
        requestGrant(for: activity)
        defer { activity.finish() }
        try activity.waitForGrant()
        thread[activityKey] = activity
        defer { thread.removeObject(forKey: activityKey) }
        return try activity.withLock(descriptor, failure: failure, operation)
#else
        guard flock(descriptor, LOCK_EX) == 0 else { throw failure(errno) }
#if FILE_LOCK_MEASUREMENT
        let acquired = DispatchTime.now().uptimeNanoseconds
        defer { print("FLOCK held ms=\(Double(DispatchTime.now().uptimeNanoseconds - acquired) / 1_000_000)") }
#endif
        defer { _ = flock(descriptor, LOCK_UN) }
        return try operation()
#endif
    }

#if os(iOS)
    private static func requestGrant(for activity: Activity) {
#if DEBUG
        if let testingGrant { testingGrant(activity); return }
#endif
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Finish a shared file operation") {
            activity.handleGrant(expired: $0)
        }
    }
#endif

    /// Between cancellable steps only. A commit that has published its durable
    /// result must complete its bookkeeping before returning.
    static func checkExpiration() throws {
#if os(iOS)
        guard let active = Thread.current.threadDictionary[activityKey] as? Activity else { return }
#if DEBUG
        testingBeforeExpirationCheck?(active)
#endif
        if active.isExpired { throw Expired() }
#endif
    }

    final class Activity: @unchecked Sendable {
        private let condition = NSCondition()
        private var granted = false
        private var expired = false
        private var finished = false

        var isExpired: Bool {
            condition.lock()
            defer { condition.unlock() }
            return expired
        }

        func handleGrant(expired: Bool) {
            condition.lock()
            defer { condition.unlock() }
            if expired {
                self.expired = true
            } else if !self.expired && !finished {
                granted = true
            }
            condition.broadcast()
            // The original grant and any later expiry both cover the final
            // unlock. Initial denial and late delivery require no work.
            while granted && !finished { condition.wait() }
        }

#if DEBUG && os(iOS)
        func expireForTesting() {
            condition.lock()
            expired = true
            condition.broadcast()
            condition.unlock()
        }
#endif

        func waitForGrant() throws {
            condition.lock()
            defer { condition.unlock() }
            let deadline = Date(timeIntervalSinceNow: 1)
            while !granted && !expired && !finished {
                if !condition.wait(until: deadline) { break }
            }
            guard granted else { throw GrantUnavailable() }
            if expired || finished { throw Expired() }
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
            if granted { throw Expired() }
            throw GrantUnavailable()
        }
    }
}
