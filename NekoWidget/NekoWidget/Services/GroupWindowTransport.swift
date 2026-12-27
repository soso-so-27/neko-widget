import CryptoKit
import Foundation
#if os(iOS)
import UIKit
#endif

struct GroupHTTPReply: Sendable {
    let status: Int; let data: Data
    /// 11/20: the reply's HTTP `Date`, only to notice a wrong iPhone clock.
    var serverDate: Date? = nil
}

/// Only these values can cross the boundary into the local diagnostic file.
struct GroupDeliveryFailure: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable { case reserve, photoPUT, captionPUT, commit }
    enum Reason: Codable, Equatable, Sendable {
        case url(Int), http(Int), html, invalidResponse, unavailable

        var description: String {
            switch self {
            case .url(let code): return "URL \(code)"
            case .http(let status): return "HTTP \(status)"
            case .html: return "html"
            case .invalidResponse: return "invalid-response"
            case .unavailable: return "unavailable"
            }
        }
    }
    let stage: Stage
    let reason: Reason

    // Keep detailed transport errors within a delivery stage. Every other
    // caller, including the UI, continues to receive its existing domain error.
    @TaskLocal static var collecting = false
    struct Classified: Error {
        let reason: Reason
        let underlying: Error
    }

    static func classify(_ error: Error, as reason: Reason) -> Error {
        collecting ? Classified(reason: reason, underlying: error) : error
    }

    static func isConnectionFailure(_ code: Int) -> Bool {
        [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
         .cannotFindHost, .dnsLookupFailed].contains { $0.rawValue == code }
    }

    static func perform<T>(_ stage: Stage, record: (Self) -> Void = persist,
                           _ operation: () async throws -> T) async throws -> T {
        var mayRetry = stage == .photoPUT || stage == .captionPUT
        while true {
            try Task.checkCancellation()
            do {
                return try await $collecting.withValue(true, operation: operation)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let reason: Reason
                let underlying: Error
                if let detail = error as? Classified {
                    reason = detail.reason
                    underlying = detail.underlying
                } else if let url = error as? URLError {
                    if url.code == .cancelled { throw CancellationError() }
                    reason = .url(url.code.rawValue)
                    underlying = isConnectionFailure(url.code.rawValue) ? GroupClientError.offline : GroupClientError.unavailable
                } else {
                    reason = error is DecodingError || error as? GroupClientError == .invalidResponse
                        ? .invalidResponse : .unavailable
                    underlying = error
                }
                record(Self(stage: stage, reason: reason))
                guard mayRetry, case .url(let code) = reason,
                      isConnectionFailure(code) else { throw underlying }
                mayRetry = false
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private static func persist(_ entry: Self) {
#if os(iOS)
        GroupDeliveryFailureLog.append(entry)
#endif
    }
}

/// 11/20: the relay refuses a request whose signed time is more than 300 s
/// from its own (group-auth.ts). It says so (`stale_request`, reason
/// `clock_skew`) for a correctly signed request of an active device; an
/// older relay does not, and then a refused reply's HTTP `Date` that far off
/// is the sign. Either way the person is told to fix the iPhone's clock
/// rather than to reopen the window. The signing time is NEVER moved to the
/// relay's clock: neither the reply's `Date` nor its `serverNow` is signed.
enum GroupClockSkew {
    static let limit: TimeInterval = 300
    static let message = NSLocalizedString("iPhoneの「日付と時刻」を自動設定にしてから、もう一度お試しください。", comment: "")
    private final class Noticed: @unchecked Sendable {
        let lock = NSLock()
        var at: Date?
    }
    private static let noticed = Noticed()

    /// Within the last 10 minutes, a refusal came with a clock this far off.
    static var isLikely: Bool {
        noticed.lock.lock(); defer { noticed.lock.unlock() }
        return noticed.at.map { Date().timeIntervalSince($0) < 600 } ?? false
    }

    /// The relay's own `clock_skew` answer.
    static func noteRelayReported(now: Date = Date()) {
        noticed.lock.lock(); defer { noticed.lock.unlock() }
        noticed.at = now
    }

    static func note(_ reply: GroupHTTPReply, now: Date = Date()) {
        guard let serverDate = reply.serverDate else { return }
        let skewed = abs(serverDate.timeIntervalSince(now)) > limit
        noticed.lock.lock(); defer { noticed.lock.unlock() }
        if skewed, reply.status == 401 { noticed.at = now }
        else if !skewed { noticed.at = nil }
    }

    /// RFC 9110 IMF-fixdate, as Cloudflare sends it.
    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value.trimmingCharacters(in: .whitespaces))
    }
}
protocol GroupHTTPTransport: Sendable {
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply
}

// Existing host billing identity only. Never bootstrap, buy, recover or copy a
// billing key into group storage. Each request rechecks the current credential.
protocol GroupBillingSigner: Sendable {
    func accountID(endpoint: URL) throws -> String
    func headers(endpoint: URL, accountID: String, body: Data) throws -> [String: String]
}

struct GroupHostBillingSigner: GroupBillingSigner {
    static let path = "/v3/group-windows/billing-connection"
#if os(iOS) && !NEKO_SHARE_EXTENSION
    private func credential(endpoint: URL) throws -> BillingCredential {
        let config = BillingClientConfiguration.current
        let sharing = SharingAPIConfiguration.current
        guard sharing.isGroupRuntimeAvailable, config.isConfigured,
              endpoint == sharing.baseURL,
              config.baseURL?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ==
                endpoint.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
              let saved = try BillingKeychainStore.load() else { throw GroupClientError.authenticationRequired }
        let value = try saved.validated()
        guard value.phase == .registered,
              let marker = try BillingInstallationMarkerStore.loadExisting(),
              value.installationMarker == marker.uuidString.lowercased()
        else { throw GroupClientError.authenticationRequired }
        return value
    }
#endif
    func accountID(endpoint: URL) throws -> String {
#if os(iOS) && !NEKO_SHARE_EXTENSION
        guard let account = try credential(endpoint: endpoint).billingAccountID else { throw GroupClientError.authenticationRequired }
        return account
#else
        throw GroupClientError.authenticationRequired
#endif
    }
    func headers(endpoint: URL, accountID: String, body: Data) throws -> [String: String] {
#if os(iOS) && !NEKO_SHARE_EXTENSION
        let value = try credential(endpoint: endpoint)
        guard value.billingAccountID == accountID, let key = value.billingKeyID else { throw GroupClientError.authenticationRequired }
        let timestamp = Int(Date().timeIntervalSince1970), nonce = BillingProtocolCodec.randomNonce()
        let transcript = try BillingProtocolCodec.signedRequestTranscript(billingAccountID: accountID, billingKeyID: key,
            timestamp: timestamp, nonce: nonce, method: "POST", pathname: Self.path, bodySHA256: BillingProtocolCodec.sha256(body))
        return ["Neko-Billing-Protocol-Version": "1", "Neko-Billing-Account-ID": accountID, "Neko-Billing-Key-ID": key,
                "Neko-Billing-Timestamp": String(timestamp), "Neko-Billing-Nonce": nonce,
                "Neko-Billing-Signature": try BillingProtocolCodec.sign(transcript, credential: value)]
#else
        throw GroupClientError.authenticationRequired
#endif
    }
}

/// 11/15 (1115q, 1115s): the relay allows 120 calls a minute per address
/// (two iPhones on one Wi-Fi share it). Every call of the まど and the family
/// notebook goes through here and is automatic unless the person's own tap
/// marks it (`SharingPersonAction.run`): a call added later without a mark is
/// counted and held back, never let through. Automatic calls: 30 in any 60 s,
/// none for at least a minute after a 429. All calls of this iPhone, taps
/// included: 59 in any 60 s, so two iPhones stay under the relay's 120.
struct SharingCallWindow: Sendable {
    let limit: Int
    let seconds: TimeInterval
    private(set) var times: [Date] = []

    init(limit: Int, seconds: TimeInterval = 60) { self.limit = limit; self.seconds = seconds }

    func count(at now: Date) -> Int { times.filter { now.timeIntervalSince($0) < seconds }.count }

    /// Takes one call when the last `seconds` hold fewer than `limit`.
    mutating func admit(at now: Date) -> Bool {
        times.removeAll { now.timeIntervalSince($0) >= seconds }
        guard times.count < limit else { return false }
        times.append(now)
        return true
    }

    /// Counts a call that was made anyway (a tap), so automatic ones wait.
    mutating func record(at now: Date) {
        times.removeAll { now.timeIntervalSince($0) >= seconds }
        times.append(now)
    }
}

final class SharingAutoCallBudget: @unchecked Sendable {
    static let shared = SharingAutoCallBudget()
    /// Automatic calls of one iPhone in any 60 s.
    static let perMinute = 30
    /// All calls of one iPhone in any 60 s, taps included: two iPhones on
    /// one address stay under the relay's 120.
    static let devicePerMinute = 59
    /// No Retry-After: at least this long after a 429.
    static let rateLimitedPause: TimeInterval = 60
    /// Set only by the person's own action (a tap, pull to refresh, opening
    /// a link). Everything else, a call nobody marked included, is automatic.
    @TaskLocal static var isPersonAction = false

    private let lock = NSLock()
    private var automatic: SharingCallWindow
    private var all: SharingCallWindow
    private var pausedUntil: Date?

    init(limit: Int = SharingAutoCallBudget.perMinute, deviceLimit: Int = SharingAutoCallBudget.devicePerMinute) {
        automatic = SharingCallWindow(limit: limit)
        all = SharingCallWindow(limit: deviceLimit)
    }

    /// Takes one call or refuses it. A refused call was never sent: the
    /// caller sees the same error as the relay's own 「少しおいて」 answer.
    func admit(personAction: Bool, at now: Date = Date()) throws {
        lock.lock(); defer { lock.unlock() }
        if personAction {
            guard all.admit(at: now) else { throw GroupClientError.unavailable }
            return
        }
        if let pausedUntil, now < pausedUntil { throw GroupClientError.unavailable }
        guard automatic.count(at: now) < automatic.limit, all.count(at: now) < all.limit else {
            throw GroupClientError.unavailable
        }
        _ = automatic.admit(at: now); _ = all.admit(at: now)
    }

    func noteRateLimited(retryAfter: TimeInterval?, at now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let until = now.addingTimeInterval(max(Self.rateLimitedPause, retryAfter ?? 0))
        pausedUntil = max(pausedUntil ?? until, until)
    }

    /// When the automatic passes may call again (nil: now).
    func pausedUntil(at now: Date = Date()) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard let pausedUntil, now < pausedUntil else { return nil }
        return pausedUntil
    }

    func automaticCalls(at now: Date = Date()) -> Int {
        lock.lock(); defer { lock.unlock() }
        return automatic.count(at: now)
    }

    func allCalls(at now: Date = Date()) -> Int {
        lock.lock(); defer { lock.unlock() }
        return all.count(at: now)
    }

    /// The gate every transport puts in front of a request.
    static func admit(_ budget: SharingAutoCallBudget = .shared, at now: Date = Date()) throws {
        try budget.admit(personAction: isPersonAction, at: now)
    }

    /// The one way a request reaches the network (GroupURLSessionTransport):
    /// admitted or refused before anything is sent, and a 429 noted after.
    static func gated(_ budget: SharingAutoCallBudget = .shared, at now: @escaping () -> Date = { Date() },
                      _ network: (_ replied: (_ status: Int, _ retryAfter: String?) -> Void) async throws -> GroupHTTPReply)
        async throws -> GroupHTTPReply {
        try admit(budget, at: now())
        // 1115v: the pause counts from when the reply came, not from the send.
        return try await network { status, retryAfter in
            noteReply(status: status, retryAfter: retryAfter, budget, at: now())
        }
    }

    /// What a 429 reply sets, whoever made the call.
    static func noteReply(status: Int, retryAfter: String?, _ budget: SharingAutoCallBudget = .shared, at now: Date = Date()) {
        guard status == 429 else { return }
        budget.noteRateLimited(retryAfter: retryAfter.flatMap { retryAfterSeconds($0, now: now) }, at: now)
    }

    /// Retry-After as seconds or as an HTTP date (RFC 9110).
    static func retryAfterSeconds(_ value: String, now: Date = Date()) -> TimeInterval? {
        let text = value.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(text) { return seconds }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text).map { $0.timeIntervalSince(now) }
    }
}

/// 1115s: a check that comes with coming to the front (the まど list, the
/// admission and notification registration, the trust-anchor receipts) does
/// not run again within 20 s of the last one.
enum SharingForegroundGap {
    static let seconds: TimeInterval = 20
    static func allows(since last: Date?, now: Date = Date()) -> Bool {
        last.map { now.timeIntervalSince($0) >= seconds } ?? true
    }
}

/// The person's own action: its calls are not held to the automatic budget
/// (only to the iPhone's 59 a minute). Tasks started inside inherit it; a
/// detached task or a send saved for later does not, and is automatic.
enum SharingPersonAction {
    /// 11/25: the person's action keeps running for the short time iOS
    /// gives an app that leaves the screen (another app, the home screen,
    /// the lock), so 「届ける」 and the like finish instead of being cut
    /// when the person switches apps right after pressing.
    static func run<T>(_ work: () async throws -> T) async rethrows -> T {
        let lease = await SendLeaveLease.begin()
        do {
            let value = try await SharingAutoCallBudget.$isPersonAction.withValue(true, operation: work)
            await lease.end()
            return value
        } catch {
            await lease.end()
            throw error
        }
    }

    /// 1115v: a long-lived loop or listener started from a tap (a task
    /// inherits the mark) is automatic all the same: its later calls are not
    /// the person's.
    static func automatic<T>(_ work: () async throws -> T) async rethrows -> T {
        try await SharingAutoCallBudget.$isPersonAction.withValue(false, operation: work)
    }
}

/// 11/25: how many times this app has left the screen. A send that saw
/// the count change was cut by iOS putting the app to sleep, not by the
/// network: it is sent again (the same operation, so never twice) instead
/// of saying 「インターネットにつながらず」.
final class AppLeaveCounter: @unchecked Sendable {
    static let shared = AppLeaveCounter()
    private let lock = NSLock()
    private var count = 0
    private var observer: NSObjectProtocol?

    /// Taken when a send starts; compare with `left(since:)` after it.
    func mark() -> Int {
        lock.lock(); defer { lock.unlock() }
#if os(iOS) && !NEKO_SHARE_EXTENSION
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
            ) { [weak self] _ in self?.noteLeft() }
        }
#endif
        return count
    }

    func left(since mark: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return count != mark
    }

    func noteLeft() {
        lock.lock(); count += 1; lock.unlock()
    }
}

/// 11/25: a send the person started, cut while the app was away.
enum SendAfterLeaving {
    /// The connection errors iOS gives a request it stopped when the app
    /// went to sleep. Only these are sent again by themselves; a refusal of
    /// the relay never is.
    static func isCutByLeaving(_ error: Error, leftDuringSend: Bool) -> Bool {
        guard leftDuringSend else { return false }
        if error is CancellationError || error is URLError { return true }
        switch error as? GroupClientError {
        case .some(.offline), .some(.unavailable): return true
        default: return false
        }
    }

    /// Sent again by itself once, after the app is back on the screen. A
    /// second cut (or a real outage) is said, with 「もう一度届ける」.
    static func resendsByItself(_ error: Error, leftDuringSend: Bool, alreadyResent: Bool) -> Bool {
        !alreadyResent && isCutByLeaving(error, leftDuringSend: leftDuringSend)
    }

    /// Keep the sealed operation in its sending state until the foreground retry finishes.
    @MainActor static func sendStaged<Operation, T>(_ operation: Operation, since mark: Int, counter: AppLeaveCounter = .shared,
        waitForActive: () async -> Void = { await untilActive() },
        attempt: (Operation) async throws -> T) async throws -> T {
        do { return try await attempt(operation) }
        catch {
            let cut: Error = (error as? GroupDeliveryConfirmationPending)?.connectionInterrupted == true
                ? GroupClientError.offline : error
            guard resendsByItself(cut, leftDuringSend: counter.left(since: mark), alreadyResent: false) else { throw error }
            await waitForActive()
            try Task.checkCancellation()
            return try await attempt(operation)
        }
    }

    /// Waits until the app is on the screen again (at once when it is).
    @MainActor static func untilActive() async {
#if os(iOS) && !NEKO_SHARE_EXTENSION
        while UIApplication.shared.applicationState != .active {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
#endif
    }
}

/// 11/25: holds the time iOS gives a leaving app while the person's action
/// runs. Ended when the action ends, or by iOS when that time runs out.
final class SendLeaveLease: @unchecked Sendable {
#if os(iOS) && !NEKO_SHARE_EXTENSION
    @MainActor private var identifier: UIBackgroundTaskIdentifier = .invalid

    static func begin() async -> SendLeaveLease {
        let lease = SendLeaveLease()
        await MainActor.run {
            // UIKit calls the expiration on the main thread.
            lease.identifier = UIApplication.shared.beginBackgroundTask(withName: "Finish the person's send") {
                MainActor.assumeIsolated { lease.endNow() }
            }
        }
        return lease
    }

    @MainActor private func endNow() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }

    func end() async { await MainActor.run { endNow() } }
#elseif os(iOS)
    // The share extension has no UIApplication: it asks the process instead.
    private let done = DispatchSemaphore(value: 0)

    static func begin() async -> SendLeaveLease {
        let lease = SendLeaveLease()
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Finish the person's send") { expired in
            if expired { lease.done.signal() } else { lease.done.wait() }
        }
        return lease
    }

    func end() async { done.signal() }
#else
    static func begin() async -> SendLeaveLease { SendLeaveLease() }
    func end() async {}
#endif
}

private final class GroupNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
final class GroupURLSessionTransport: GroupHTTPTransport, Sendable {
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 90
        session = URLSession(configuration: config, delegate: GroupNoRedirect(), delegateQueue: nil)
    }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> GroupHTTPReply {
        try ClientUpgradeRequirement.shared.checkAllowed()
        // 11/15 (1115q, 1115s): every call passes the gate first; unmarked ones
        // are automatic. The checks drive this same gate with the network replaced.
        return try await SharingAutoCallBudget.gated { replied in
            try await network(request, maximumBytes: maximumBytes, replied: replied)
        }
    }

    private func network(_ request: URLRequest, maximumBytes: Int,
                         replied: (_ status: Int, _ retryAfter: String?) -> Void) async throws -> GroupHTTPReply {
        var request = request
        request.setValue(ClientUpgradeRequirement.buildHeader, forHTTPHeaderField: "X-Neko-App-Build")
#if os(iOS) && INTERNAL_PRESENTATION && !NEKO_SHARE_EXTENSION
        OwnerTwoDeviceTrialConfiguration.current?.authorize(&request)
#endif
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, response.url == request.url,
                  response.expectedContentLength <= Int64(maximumBytes) else { throw GroupClientError.invalidResponse }
            // A captive Wi-Fi portal answers any request with its own HTML
            // page and a success status. That is no connection, not bad data.
            if (200...299).contains(http.statusCode), http.mimeType?.lowercased() == "text/html" {
                throw GroupDeliveryFailure.classify(GroupClientError.offline, as: .html)
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maximumBytes else { throw GroupClientError.invalidResponse }
                data.append(byte)
            }
            if let raw = http.value(forHTTPHeaderField: "X-Window-Reset-At"), let end = Int(raw),
               end > 0, (1.0...90000.0).contains(Double(end) - Date().timeIntervalSince1970) {
                if [409, 429].contains(http.statusCode) {
                    UserDefaults.standard.set(end, forKey: "sharedQuotaResetAt")
                }
                if let device = request.value(forHTTPHeaderField: "Neko-Device-Id"),
                   let left = http.value(forHTTPHeaderField: "X-Window-Photos-Left"), let count = Int(left) {
                    GroupPhotoAllowance.shared.receive(device: device, count: count, reset: Date(timeIntervalSince1970: Double(end)))
                }
            }
            replied(http.statusCode, http.value(forHTTPHeaderField: "Retry-After"))
            do { try ClientUpgradeRequirement.shared.checkResponse(status: http.statusCode, data: data) }
            catch { throw GroupDeliveryFailure.classify(error, as: .http(http.statusCode)) }
            let reply = GroupHTTPReply(status: http.statusCode, data: data,
                                       serverDate: GroupClockSkew.date(http.value(forHTTPHeaderField: "Date")))
            GroupClockSkew.note(reply)
            return reply
        } catch let error as URLError {
            // A request the app itself cancelled (a screen closed) is not an outage.
            if error.code == .cancelled { throw CancellationError() }
            let mapped: GroupClientError = GroupDeliveryFailure.isConnectionFailure(error.code.rawValue) ? .offline : .unavailable
            throw GroupDeliveryFailure.classify(mapped, as: .url(error.code.rawValue))
        }
    }
}

enum GroupHTTPRequest {
    // The same value drives subscription renewal and the HTTP header.
    // Older clients and the Japanese app omit the English hint.
    static var notificationLanguage: String? {
        Bundle.main.localizations.contains("en") && Bundle.main.preferredLocalizations.first == "en" ? "en" : nil
    }

    static func make(endpoint: URL, path: String, body: Data?, identity: GroupDeviceIdentity?, now: Date = Date(), nonce: Data? = nil,
                     method: String? = nil, reportLanguage: String? = nil) throws -> URLRequest {
        guard let base = URLComponents(url: endpoint, resolvingAgainstBaseURL: false), base.scheme == "https", base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              ["", "/"].contains(base.path),
              (path.hasPrefix("/v3/group-") || path == "/v3/family-notebooks" || path.hasPrefix("/v3/family-notebooks/")),
              path.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 47, 95].contains($0) }),
              let url = URL(string: path, relativeTo: endpoint)?.absoluteURL, url.host == base.host
        else { throw GroupClientError.invalidResponse }
        var request = URLRequest(url: url)
        let verb = method ?? (body == nil ? "GET" : "POST")
        guard ["GET", "POST", "PUT"].contains(verb), verb != "GET" || body == nil else { throw GroupClientError.invalidResponse }
        // Language is deliberately outside the legacy, strictly validated body.
        if verb == "POST" {
            if path.hasSuffix("/push-subscription") || path.hasSuffix("/join-push-subscription") {
                request.setValue(notificationLanguage, forHTTPHeaderField: "X-Neko-Language")
            } else if (path.hasSuffix("/reports/reserve") || path.hasSuffix("/representative-photos/reports")),
                      reportLanguage == "en" {
                request.setValue("en", forHTTPHeaderField: "X-Neko-Language")
            }
        }
        // Family Notebook uses the relay's daily limits. Do not send the
        // device zone or a saved preference on new writes or retries.
        request.httpMethod = verb
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let identity {
            let nonceBytes = nonce ?? SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
            guard nonceBytes.count == 16 else { throw GroupClientError.invalidResponse }
            let deviceID = try identity.deviceID, timestamp = String(Int(now.timeIntervalSince1970)), encodedNonce = GroupWire.base64(nonceBytes)
            let message = try GroupCanonical.fields(["NW3.REQUEST", "3", deviceID, timestamp, encodedNonce, request.httpMethod!, path].map(GroupCanonical.text)
                + [GroupCanonical.hash(body ?? Data())])
            let signature = try identity.signingKey.signature(for: message)
            for (key, value) in ["Neko-Protocol-Version": "3", "Neko-Device-Id": deviceID, "Neko-Timestamp": timestamp,
                                 "Neko-Nonce": encodedNonce, "Neko-Signature": GroupWire.base64(signature)] {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        return request
    }
    private struct ErrorBody: Decodable {
        struct Detail: Decodable { let code: String; let currentRevision: Int?; var reason: String? = nil }
        let error: Detail
    }
    static func check(_ reply: GroupHTTPReply) throws -> Data {
        do { return try checkedBody(reply) }
        catch { throw GroupDeliveryFailure.classify(error, as: .http(reply.status)) }
    }

    private static func checkedBody(_ reply: GroupHTTPReply) throws -> Data {
        guard (200...299).contains(reply.status) else {
            guard let error = try? GroupWire.decode(ErrorBody.self, reply.data).error else { throw GroupClientError.unavailable }
            // 11/20: the relay names a correctly signed request from this
            // device that arrived outside its 5 minutes (group-auth.ts).
            if error.code == "stale_request", error.reason == "clock_skew" { GroupClockSkew.noteRelayReported() }
            switch error.code {
            case "invalid_authentication", "invalid_proof", "replay", "stale_request", "invalid_billing_authentication", "stale_billing_request", "replayed_billing_request": throw GroupClientError.authenticationRequired
            case "not_found", "not_member", "epoch_not_authorized": throw GroupClientError.notMember
            case "already_member": throw GroupInvitationError.alreadyMember
            case "window_closed": throw GroupInvitationError.windowClosed
            case "owner_required": throw GroupClientError.ownerRequired
            case "owner_plus_required": throw GroupSubscriptionError.ownerPlusRequired
            case "window_paused": throw GroupSubscriptionError.windowPaused
            case "first_photo_needs_member": throw GroupSubscriptionError.firstPhotoNeedsMember
            case "stale_revision": throw GroupClientError.staleRevision(current: error.currentRevision ?? 0)
            case "stale_epoch": throw GroupClientError.staleEpoch
            case "stale_name_revision": throw GroupWindowManagementError.staleNameRevision
            case "group_management_disabled": throw GroupWindowManagementError.unavailable
            case "rotation_pending": throw GroupClientError.rotationPending
            case "member_limit": throw GroupClientError.memberLimit
            case "device_limit": throw GroupClientError.deviceLimit
            case "total_window_limit": throw GroupClientError.totalWindowLimit
            case "owned_window_limit": throw GroupClientError.ownedWindowLimit
            case "invitation_expired", "challenge_expired": throw GroupClientError.invitationExpired
            case "invitation_revoked": throw GroupClientError.invitationRevoked
            case "invitation_paused": throw GroupClientError.invitationPaused
            case "request_not_pending": throw GroupClientError.requestNotPending
            case "cannot_remove_owner", "cannot_remove_last_owner_device": throw GroupClientError.cannotRemoveOwner
            case "owner_cannot_leave": throw GroupClientError.ownerCannotLeave
            case "idempotency_conflict": throw GroupClientError.idempotencyConflict
            // SharingService group-api.ts: group_photo_daily_limit and
            // group_heart_daily_limit both answer 409 daily_limit.
            case "daily_limit": throw GroupClientError.dailyLimit
            // 11/20: a reservation that ran out, and a photo no longer held for this iPhone.
            case "reservation_expired": throw GroupClientError.reservationExpired
            case "delivery_expired": throw GroupClientError.deliveryExpired
            default: throw GroupClientError.unavailable
            }
        }
        return reply.data
    }
}

/// 11/20 (#1102): the relay's answer that the device which signed a request
/// was taken off by another iPhone of the same person (機種変更 「外す」): HTTP
/// 401 `invalid_authentication` with `reason: device_revoked`. Only that exact
/// answer counts, from the configured sharing endpoint, to a request signed by
/// the pair it is about. A plain 401 (every older relay), another code or
/// status, a timeout or a 5xx is never this and changes nothing here.
enum GroupDeviceRevocation {
    /// One person and one device: the pair that signed the request.
    struct Pair: Codable, Hashable, Sendable {
        let personID: String
        let deviceID: String
    }

    /// The reply says so: 401, `invalid_authentication`, `device_revoked`.
    static func says(_ reply: GroupHTTPReply) -> Bool {
        guard reply.status == 401,
              let object = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return false }
        return error["code"] as? String == "invalid_authentication" && error["reason"] as? String == "device_revoked"
    }

    /// The pair the reply is about: `identity`, when it signed `request`
    /// (its Neko-Device-Id) and the request went to `endpoint`. nil otherwise.
    static func pair(_ reply: GroupHTTPReply, request: URLRequest, identity: GroupDeviceIdentity?, endpoint: URL) -> Pair? {
        guard says(reply), let identity, let deviceID = try? identity.deviceID,
              request.value(forHTTPHeaderField: "Neko-Device-Id") == deviceID,
              let url = request.url, url.scheme == endpoint.scheme, url.host == endpoint.host, url.port == endpoint.port
        else { return nil }
        return Pair(personID: identity.personID, deviceID: deviceID)
    }

    /// In this iPhone's device-only Keychain (the store of the usual
    /// identity), so deleting the app and installing it again keeps it.
    static let accountPrefix = "device-revoked:"
    static func account(_ deviceID: String) -> String { accountPrefix + deviceID }

    /// Written first, before anything stops or leaves the screen.
    static func mark(_ pair: Pair, in store: any GroupSecretStore) throws {
        try store.write(GroupWire.encode(pair), account: account(pair.deviceID), createOnly: false)
    }

    /// This exact pair was marked. A mark that cannot be decoded counts.
    static func isMarked(_ pair: Pair, in store: any GroupSecretStore) throws -> Bool {
        guard let bytes = try store.read(account(pair.deviceID)) else { return false }
        guard let saved = try? GroupWire.decode(Pair.self, bytes) else { return true }
        return saved == pair
    }

    static func isMarked(_ identity: GroupDeviceIdentity, in store: any GroupSecretStore) throws -> Bool {
        try isMarked(Pair(personID: identity.personID, deviceID: identity.deviceID), in: store)
    }
}
