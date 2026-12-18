#if DEBUG
import Darwin
import Foundation
import Security
import UIKit
import UniformTypeIdentifiers
import CryptoKit
import AuthenticationServices

/// Synthetic transport shared by runtime and UI checks; never mounted in Release.
final class PreservationFixtureKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var value: BillingCredential?
    init(_ value: BillingCredential?) { self.value = value }
    func load() -> BillingCredential? { lock.lock(); defer { lock.unlock() }; return value }
    func replace(_ value: BillingCredential?) { lock.lock(); defer { lock.unlock() }; self.value = value }
}

final class PreservationExportClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; offset = seconds }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return Date().addingTimeInterval(offset) }
}

/// Synthetic device-only origins and real P256 verification; no Apple/network traffic.
private actor PreservationDeviceOSFixture {
    var state = ManagedPreservationClient.AppleCredentialState.authorized
    var fails = false
    var hold = false
    private var waiting: CheckedContinuation<Void, Never>?
    func configure(_ state: ManagedPreservationClient.AppleCredentialState = .authorized,
                   fails: Bool = false, hold: Bool = false) { self.state = state; self.fails = fails; self.hold = hold }
    func entered() -> Bool { waiting != nil }
    func release() { hold = false; waiting?.resume(); waiting = nil }
    func read(_ user: String) async throws -> ManagedPreservationClient.AppleCredentialState {
        guard user == "synthetic-apple-user" else { throw ManagedPreservationError.invalidResponse }
        if hold { await withCheckedContinuation { waiting = $0 } }
        if fails { throw ManagedPreservationError.unavailable }
        return state
    }
}

private actor PreservationDeviceSessionFixtureServer {
    enum Outcome: Equatable, Sendable { case success, lostResponse, unavailable, unauthorized, wrongOwner, heldRenewal, heldRead }
    let owner: String; let grant: String; let key: Data; let now: @Sendable () -> Date
    private var challenges: [String: (nonce: String, path: String)] = [:]
    private var held: CheckedContinuation<Void, Never>?
    private var outcome: Outcome = .success
    private(set) var renewals = 0
    private(set) var revocations = 0
    private(set) var restorePages = 0
    private var restoreRecords: [UUID: ManagedPreservationDocument] = [:]
    private let advanceRestoreClock: @Sendable (Int) -> Void
    init(owner: String, grant: String, key: Data, now: @escaping @Sendable () -> Date,
         advanceRestoreClock: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.owner = owner; self.grant = grant; self.key = key; self.now = now
        self.advanceRestoreClock = advanceRestoreClock
    }
    func configureRestore(_ records: [UUID: ManagedPreservationDocument]) { restoreRecords = records }
    func configure(_ value: Outcome) { outcome = value }
    func entered() -> Bool { held != nil }
    func release() { held?.resume(); held = nil; outcome = .success }
    private func opaqueToken() throws -> String {
        var data = Data(count: 32)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw ManagedPreservationError.secureStorage }
        return PreservationDeviceProof.encoded(data)
    }
    private func bytes(_ text: Substring) throws -> Data {
        var value = String(text).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4)
        guard let decoded = Data(base64Encoded: value) else { throw ManagedPreservationError.invalidResponse }
        return decoded
    }
    private func verify(_ proof: String, challenge: String, url: URL) throws {
        let parts = proof.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let expected = challenges.removeValue(forKey: challenge), expected.path == url.path,
              let header = try JSONSerialization.jsonObject(with: bytes(parts[0])) as? [String: Any],
              header["alg"] as? String == "ES256", header["typ"] as? String == "dpop+jwt",
              let jwk = header["jwk"] as? [String: String],
              let claims = try JSONSerialization.jsonObject(with: bytes(parts[1])) as? [String: Any],
              claims["v"] as? Int == 1, claims["jti"] as? String == challenge,
              claims["sub"] as? String == grant, claims["nonce"] as? String == expected.nonce,
              claims["htm"] as? String == "POST", claims["htu"] as? String == url.absoluteString,
              let issued = claims["iat"] as? Int, let expires = claims["exp"] as? Int,
              issued <= Int(now().timeIntervalSince1970) + 30, expires > Int(now().timeIntervalSince1970),
              0 < expires-issued, expires-issued <= 120 else { throw ManagedPreservationError.invalidResponse }
        let publicKey = try PreservationDeviceProof.publicKey(key)
        guard jwk == ["kty": publicKey.kty, "crv": publicKey.crv, "x": publicKey.x, "y": publicKey.y],
              try P256.Signing.PrivateKey(rawRepresentation: key).publicKey.isValidSignature(
                P256.Signing.ECDSASignature(rawRepresentation: bytes(parts[2])),
                for: Data((String(parts[0]) + "." + String(parts[1])).utf8)) else { throw ManagedPreservationError.invalidResponse }
    }
    func respond(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, url.host?.hasSuffix(".device-session-fixture.invalid") == true else {
            throw ManagedPreservationError.invalidResponse
        }
        func response(_ object: [String: Any], status: Int = 200) throws -> (Data, URLResponse) {
            (status == 204 ? Data() : try JSONSerialization.data(withJSONObject: object),
             HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!)
        }
        if request.httpMethod == "GET", url.path == "/v1/export-page" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let text = query.first(where: { $0.name == "ids" })?.value else { throw ToolBackupError.invalid }
            let ids = text.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            let expectedGeneration = query.first(where: { $0.name == "generation" })?.value
            guard !ids.isEmpty, ids.count <= 50, Set(ids).count == ids.count,
                  ids.allSatisfy({ restoreRecords[$0] != nil }),
                  expectedGeneration == nil || expectedGeneration == "1" else {
                throw ToolBackupError.invalid
            }
            // Force a complete one-record page, so the real restore exercises
            // both byte-limited continuation and renewal between its pages.
            let id = ids.sorted { $0.uuidString < $1.uuidString }[0]
            let document = try JSONSerialization.jsonObject(with: ManagedPreservationWire.encoder().encode(restoreRecords[id]!))
            let lines: [[String: Any]] = [
                ["version": 1, "type": "header", "generation": 1, "totalRecords": ids.count],
                ["type": "record", "recordId": id.uuidString.lowercased(), "revision": 1,
                    "document": document, "photoBase64": NSNull(), "photoSHA256": NSNull()],
                ["type": "complete", "generation": 1, "recordCount": 1,
                    "nextCursor": ids.count > 1 ? id.uuidString.lowercased() as Any : NSNull()]]
            var data = Data()
            for line in lines { data.append(try JSONSerialization.data(withJSONObject: line)); data.append(10) }
            restorePages += 1; advanceRestoreClock(restorePages)
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/x-ndjson"])!)
        }
        if request.httpMethod == "GET", url.path == "/v1/membership" {
            if outcome == .heldRead { await withCheckedContinuation { held = $0 } }
            return try response(["error": ["code": "unauthorized"]], status: 401)
        }
        guard request.httpMethod == "POST", let data = request.httpBody,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: String], body["grantId"] == grant else {
            throw ManagedPreservationError.invalidResponse
        }
        if url.path == "/v1/auth/session-challenges" {
            guard let purpose = body["purpose"], ["renew", "revoke"].contains(purpose) else { throw ManagedPreservationError.invalidResponse }
            let id = try opaqueToken(), nonce = try opaqueToken()
            challenges[id] = (nonce, purpose == "renew" ? "/v1/auth/session-renewals" : "/v1/auth/session-revocations")
            return try response(["challengeId": id, "nonce": nonce,
                "expiresAt": ManagedPreservationWire.string(now().addingTimeInterval(120))])
        }
        guard let id = body["challengeId"], let proof = body["deviceProof"] else { throw ManagedPreservationError.invalidResponse }
        try verify(proof, challenge: id, url: url)
        if url.path == "/v1/auth/session-revocations" { revocations += 1; return try response([:], status: 204) }
        guard url.path == "/v1/auth/session-renewals" else { throw ManagedPreservationError.invalidResponse }
        renewals += 1
        let selected = outcome
        if selected == .heldRenewal { await withCheckedContinuation { held = $0 } }
        if selected == .lostResponse { throw URLError(.networkConnectionLost) }
        if selected == .unavailable { return try response(["error": ["code": "auth_unavailable"]], status: 503) }
        if selected == .unauthorized { return try response(["error": ["code": "unauthorized"]], status: 401) }
        try await Task.sleep(for: .milliseconds(20))
        return try response(["token": String(repeating: "r", count: 42) + String(renewals % 10),
            "ownerId": selected == .wrongOwner ? UUID().uuidString.lowercased() : owner,
            "expiresAt": ManagedPreservationWire.string(now().addingTimeInterval(900)),
            "deviceGrant": ["grantId": grant, "idleExpiresAt": ManagedPreservationWire.string(now().addingTimeInterval(30 * 86400))]])
    }
}

private struct PreservationDeviceSessionFixture {
    let configuration: ManagedPreservationConfiguration
    let clock: PreservationExportClock
    let os: PreservationDeviceOSFixture
    let server: PreservationDeviceSessionFixtureServer
    let store: ManagedPreservationSessionStore
    let initial: ManagedPreservationSessionStore.Credential
    static func make() throws -> Self {
        let origin = URL(string: "https://" + UUID().uuidString.lowercased() + ".device-session-fixture.invalid")!
        let clock = PreservationExportClock(), os = PreservationDeviceOSFixture()
        let key = P256.Signing.PrivateKey().rawRepresentation
        let owner = UUID().uuidString.lowercased(), grant = UUID().uuidString.lowercased()
        let prepared = ManagedPreservationSessionStore.Credential(token: String(repeating: "a", count: 43),
            ownerId: owner, expiresAt: clock.now().addingTimeInterval(900),
            deviceGrant: .init(grantId: grant, idleExpiresAt: clock.now().addingTimeInterval(30 * 86400), appleUserID: "synthetic-apple-user"),
            devicePrivateKey: key)
        let store = ManagedPreservationSessionStore(origin: origin.absoluteString)
        guard try store.save(prepared, replacing: nil), let initial = try store.load() else { throw ManagedPreservationError.secureStorage }
        return Self(configuration: .init(isEnabled: true, origin: origin, membershipAudience: "preservation.device-fixture"),
            clock: clock, os: os, server: PreservationDeviceSessionFixtureServer(owner: owner, grant: grant, key: key,
                now: { clock.now() }, advanceRestoreClock: { clock.advance(Double($0) * 700) }),
            store: store, initial: initial)
    }
    func client() -> ManagedPreservationClient {
        ManagedPreservationClient(configuration: configuration,
            requestOverride: { request, _ in try await server.respond(request) },
            sessionNow: { clock.now() }, credentialState: { user in try await os.read(user) })
    }
    func cleanup() {
        if let current = try? store.load() { _ = try? store.clear(ifMatching: current) }
        if let receipt = try? store.deletionReceipt(), receipt.state == .unconfirmed { try? store.clearRejectedDeletion(receipt) }
    }
}

enum PreservationFixtureScenario: Sendable {
    case success, firstFailure, lostResult, wrongOwner, wrongAudience, wrongPath, tamperedBody, expired, changedKey, changedSession, missingKey, wrongInstallation
    case changedKeyAfterLink, changedSessionAfterLink, changedKeyDuringStatus, changedSessionDuringStatus, saveRejected
    case copyResultLost, copyNotCommitted, pilotCopyResultLost
    case malformedUsage, changedSessionDuringUsage, unavailableUsage
    case malformedNoticeContact, changedSessionDuringNoticeContact
    case malformedRetention, changedSessionDuringRetention, unavailableRetention
    case requestRejected, saveTimedOut, unavailableMembership
    case archiveChanged, unauthorizedMembership
    case deletionResultLost, deletionDisabled, deletionUnauthorized, deletionElsewhere, deletionElsewhereLost
}

actor PreservationFixtureServer {
    enum ExportMode: Sendable {
        case single, thousand, aboveThousand, truncated, changedGeneration, duplicate, gone, missing, unsupported
        case throttledOnce, throttledAlways, invalidRetry, finalCheckThrottled
    }
    enum ExportRenewalOutcome { case sameOwner, otherOwner, changedGeneration, unchangedToken }
    private var renewalOutcome: ExportRenewalOutcome = .sameOwner
    private var renewedSession: ManagedPreservationSessionStore.Credential?
    private var inventoryGeneration = 1
    private var toolDeletionFixture = false
    func enableToolDeletionFixture() { toolDeletionFixture = true }
    private var authIssues = 0, authExchanges = 0
    func setRenewalOutcome(_ value: ExportRenewalOutcome) { renewalOutcome = value }
    func authCounts() -> (issues: Int, exchanges: Int) { (authIssues, authExchanges) }
    private var exportMode: ExportMode = .single
    private var onFirstExportPage: (@Sendable () -> Void)?
    private var exportRequests = 0
    private var detailRequests = 0
    private var endpointRequests: [String: Int] = [:]
    private var holdNextMembership = false
    private var heldMembership: CheckedContinuation<Void, Never>?
    private var completedMembershipResponses = 0
    func endpointCounts() -> [String: Int] { endpointRequests }
    func holdNextMembershipResponse() { holdNextMembership = true }
    func membershipResponseIsHeld() -> Bool { heldMembership != nil }
    func membershipResponseCount() -> Int { completedMembershipResponses }
    func releaseMembershipResponse() {
        let waiting = heldMembership; heldMembership = nil; waiting?.resume()
    }
    func setExportMode(_ value: ExportMode, onFirstPage: (@Sendable () -> Void)? = nil) {
        exportMode = value; exportRequests = 0; detailRequests = 0; onFirstExportPage = onFirstPage
    }
    func exportCounts() -> (pages: Int, details: Int) { (exportRequests, detailRequests) }
    static let recordID = UUID(uuidString: "a1223334-5556-4788-9990-aabbccddeeff")!
    let session: ManagedPreservationSessionStore.Credential
    let billing: BillingCredential
    let keys: PreservationFixtureKeys
    let store: ManagedPreservationSessionStore
    let scenario: PreservationFixtureScenario
    var linked = false
    var issues = 0
    var completes = 0
    var reads = 0
    var saves = 0
    var savedDocument: ManagedPreservationDocument?
    var deletionToken: String?
    var deletionChecks = 0
    var challenge: ManagedPreservationLinkChallenge?
    var seenNonces = Set<String>()
    var signedBodies: [Data] = []
    let audience = "preservation.native-fixture"

    init(session: ManagedPreservationSessionStore.Credential, billing: BillingCredential, keys: PreservationFixtureKeys,
         store: ManagedPreservationSessionStore, scenario: PreservationFixtureScenario) {
        self.session = session; self.billing = billing; self.keys = keys; self.store = store; self.scenario = scenario
    }

    func counts() -> (issues: Int, completes: Int, reads: Int, saves: Int) { (issues, completes, reads, saves) }
    private func replaceSession() throws {
        let other = ManagedPreservationSessionStore.Credential(token: String(repeating: "b", count: 43),
            ownerId: UUID().uuidString.lowercased(), expiresAt: Date().addingTimeInterval(600))
        guard try store.save(other, replacing: session) else { throw ManagedPreservationError.staleSession }
    }
    func request(_ request: URLRequest, maximum: Int) async throws -> (Data, URLResponse) {
        guard let url = request.url, url.host?.hasSuffix(".preservation-fixture.invalid") == true else {
            throw ManagedPreservationError.invalidResponse
        }
        endpointRequests[(request.httpMethod ?? "GET") + " " + url.path, default: 0] += 1
        let deletionStatus = request.httpMethod == "GET" && url.path == "/v1/account-deletion/" + session.ownerId
        let authRequest = request.httpMethod == "POST" && ["/v1/auth/challenges", "/v1/auth/sessions"].contains(url.path)
        let expectedToken = deletionStatus ? deletionToken : (renewedSession ?? session).token
        guard authRequest ? request.value(forHTTPHeaderField: "Authorization") == nil
            : expectedToken != nil && request.value(forHTTPHeaderField: "Authorization") == "Bearer " + expectedToken! else {
            throw ManagedPreservationError.invalidResponse
        }
        func reply(_ data: Data, code: Int = 200) throws -> (Data, URLResponse) {
            guard data.count <= maximum, let response = HTTPURLResponse(url: url, statusCode: code,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else { throw ManagedPreservationError.invalidResponse }
            return (data, response)
        }
        func json(_ body: [String: Any], code: Int = 200) throws -> (Data, URLResponse) {
            try reply(JSONSerialization.data(withJSONObject: body), code: code)
        }
        func fail(_ code: String, status: Int) throws -> (Data, URLResponse) { try json(["error": ["code": code]], code: status) }
        func throttle(_ seconds: String = "1") throws -> (Data, URLResponse) {
            (try JSONSerialization.data(withJSONObject: ["error": ["code": "RATE_LIMITED"]]),
                HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json", "Retry-After": seconds])!)
        }
        if authRequest && url.path == "/v1/auth/challenges" {
            authIssues += 1
            return try json(["challengeId": String(repeating: "c", count: 43), "challengeProof": "export-test-proof",
                "nonce": String(repeating: "n", count: 43), "expiresAt": ManagedPreservationWire.string(Date().addingTimeInterval(300))])
        }
        if authRequest && url.path == "/v1/auth/sessions" {
            authExchanges += 1
            let replacement = ManagedPreservationSessionStore.Credential(
                token: renewalOutcome == .unchangedToken ? session.token
                    : BillingProtocolCodec.base64URLEncode(Data((0..<32).map { _ in UInt8.random(in: 0...255) })),
                ownerId: renewalOutcome == .otherOwner ? UUID().uuidString.lowercased() : session.ownerId,
                expiresAt: Date().addingTimeInterval(900), deviceGrant: .init(grantId: UUID().uuidString.lowercased(),
                    idleExpiresAt: Date().addingTimeInterval(30 * 86400), appleUserID: "synthetic-apple-user"))
            renewedSession = replacement
            if renewalOutcome == .changedGeneration { inventoryGeneration += 1 }
            return try reply(ManagedPreservationWire.encoder().encode(replacement))
        }
        if request.httpMethod == "POST", url.path == "/v1/account-deletion" {
            let input = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
            guard input?.keys.sorted() == ["confirmation", "receipt"],
                  input?["confirmation"] == "delete-service-account", let token = input?["receipt"],
                  token.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil else {
                throw ManagedPreservationError.invalidResponse
            }
            deletionToken = token
            if scenario == .deletionDisabled { return try fail("OWNER_DELETION_DISABLED", status: 503) }
            if scenario == .deletionUnauthorized { return try fail("unauthorized", status: 401) }
            if scenario == .deletionElsewhere || scenario == .deletionElsewhereLost { return try fail("OWNER_DELETION_PENDING", status: 409) }
            if scenario == .deletionResultLost { throw URLError(.networkConnectionLost) }
            return try json(["ownerId": session.ownerId, "state": "processing"], code: 202)
        }
        if deletionStatus {
            deletionChecks += 1
            if scenario == .deletionElsewhereLost && deletionChecks == 1 { throw URLError(.networkConnectionLost) }
            if scenario == .deletionElsewhere || scenario == .deletionElsewhereLost { return try fail("OWNER_DELETION_NOT_FOUND", status: 404) }
            return try json(["state": deletionChecks < 2 ? "processing" : "completed"])
        }
        if request.httpMethod == "DELETE", url.path == "/v1/auth/session" { return try reply(Data(), code: 204) }
        if request.httpMethod == "POST", url.path == "/v1/membership/challenges" {
            issues += 1
            let input = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
            guard input == ["billingAccountId": billing.billingAccountID!] else { throw ManagedPreservationError.invalidResponse }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let issued = scenario == .expired ? now - 301_000 : now
            let value = ManagedPreservationLinkChallenge(version: 1, purpose: "preservation-membership-link",
                audience: scenario == .wrongAudience ? "other.environment" : audience,
                challengeId: BillingProtocolCodec.base64URLEncode(Data((0..<32).map { _ in UInt8.random(in: 0...255) })),
                ownerId: scenario == .wrongOwner ? UUID().uuidString.lowercased() : session.ownerId,
                billingAccountId: billing.billingAccountID!, issuedAt: issued, expiresAt: issued + 300_000)
            challenge = value
            // An independent JSON object for the server body. The exact ordering
            // below matches PreservationService.linkTranscript, including ms units.
            let body = "{\"version\":1,\"purpose\":\"preservation-membership-link\",\"audience\":\"\(value.audience)\",\"challengeId\":\"\(value.challengeId)\",\"ownerId\":\"\(value.ownerId)\",\"billingAccountId\":\"\(value.billingAccountId)\",\"issuedAt\":\(value.issuedAt),\"expiresAt\":\(value.expiresAt)}"
            if scenario == .changedKey { keys.replace(nil) }
            if scenario == .changedSession { try replaceSession() }
            return try json(["challenge": JSONSerialization.jsonObject(with: JSONEncoder().encode(value)),
                             "signingPath": scenario == .wrongPath ? "/v1/billing/transactions" : "/v1/preservation/membership-link",
                             "signingBody": scenario == .tamperedBody ? "{}" : body])
        }
        if request.httpMethod == "POST", url.path == "/v1/membership/link" {
            completes += 1
            guard let value = challenge,
                  let input = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any],
                  input["challengeId"] as? String == value.challengeId,
                  let proof = input["proof"] as? [String: String], let nonce = proof["nonce"],
                  let timestamp = proof["timestamp"].flatMap(Int.init),
                  proof["billingKeyId"] == billing.billingKeyID,
                  let signature = proof["signature"].flatMap(BillingProtocolCodec.base64URLDecode),
                  seenNonces.insert(nonce).inserted else { throw ManagedPreservationError.invalidResponse }
            let body = try value.signingBody(owner: session.ownerId, billing: billing.billingAccountID!, audience: audience)
            let transcript = try BillingProtocolCodec.signedRequestTranscript(billingAccountID: billing.billingAccountID!,
                billingKeyID: billing.billingKeyID!, timestamp: timestamp, nonce: nonce, method: "POST",
                pathname: "/v1/preservation/membership-link", bodySHA256: BillingProtocolCodec.sha256(body))
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: billing.signingPrivateKey)
            guard key.publicKey.isValidSignature(signature, for: transcript) else { throw ManagedPreservationError.invalidResponse }
            signedBodies.append(body); challenge = nil
            if scenario == .firstFailure && completes == 1 { return try fail("DEPENDENCY_UNAVAILABLE", status: 503) }
            linked = true
            if scenario == .lostResult && completes == 1 { throw URLError(.networkConnectionLost) }
            if scenario == .changedKeyAfterLink { keys.replace(nil) }
            if scenario == .changedSessionAfterLink { try replaceSession() }
            return try json(["linked": true])
        }
        if request.httpMethod == "GET", url.path == "/v1/membership" {
            if holdNextMembership {
                holdNextMembership = false
                await withCheckedContinuation { heldMembership = $0 }
            }
            completedMembershipResponses += 1
            if scenario == .unauthorizedMembership { return try fail("unauthorized", status: 401) }
            if scenario == .unavailableMembership { throw URLError(.networkConnectionLost) }
            if scenario == .pilotCopyResultLost {
                return try json(["linked": false, "status": "unknown", "access": "pilot",
                                 "pilotEndsAt": Int64(Date().addingTimeInterval(600).timeIntervalSince1970 * 1000)])
            }
            if linked && scenario == .changedKeyDuringStatus { keys.replace(nil) }
            if linked && scenario == .changedSessionDuringStatus { try replaceSession() }
            if scenario == .saveRejected || scenario == .copyResultLost || scenario == .copyNotCommitted
                || scenario == .requestRejected || scenario == .saveTimedOut || scenario == .archiveChanged {
                return try json(["linked": true, "status": "active"])
            }
            return try json(["linked": linked, "status": linked ? "expired" : "unknown"])
        }
        if request.httpMethod == "GET", url.path == "/v1/usage" {
            if scenario == .changedSessionDuringUsage { try replaceSession() }
            if scenario == .unavailableUsage { return try fail("ARCHIVE_ACCOUNTING_UNAVAILABLE", status: 503) }
            return try json(["version": 1, "accounting": "encrypted-records-v1",
                "toolSnapshots": ["maximumIndexVersion": 2, "strictPartDeletion": true],
                "storage": ["usedBytes": 1_048_576, "reservedBytes": 0,
                            "limitBytes": 5_000_000_000,
                            "availableBytes": scenario == .malformedUsage ? 5_000_000_000 : 4_998_951_424,
                            "overLimit": false],
                "records": ["saved": 1, "pending": 0, "maximumRecords": 200, "creationLimitReached": false]])
        }
        if request.httpMethod == "GET", url.path == "/v1/notice-contact" {
            if scenario == .changedSessionDuringNoticeContact { try replaceSession() }
            return try json(["version": 1,
                "email": scenario == .malformedNoticeContact ? "unsafe\r\nBcc:other@example.com" : "owner@example.com",
                "source": "apple"])
        }
        if request.httpMethod == "GET", url.path == "/v1/retention" {
            if scenario == .changedSessionDuringRetention { try replaceSession() }
            if scenario == .unavailableRetention { return try fail("RETENTION_UNAVAILABLE", status: 503) }
            if scenario == .malformedRetention {
                return try json(["version": 1, "status": "active", "dueAt": 1000,
                                 "paused": false, "finalNoticeDeliveredAt": NSNull()])
            }
            if !linked {
                return try json(["version": 1, "status": "unlinked", "dueAt": NSNull(), "paused": false])
            }
            return try json(["version": 1, "status": "expired",
                             "dueAt": Int64(Date().addingTimeInterval(365 * 86_400).timeIntervalSince1970 * 1000),
                             "paused": false, "finalNoticeDeliveredAt": NSNull()])
        }
        let document = ManagedPreservationDocument(text: "はじめて膝で眠った日", capturedAt: nil, writtenAt: nil,
            updatedAt: nil, catNames: [], photoFile: nil)
        let record = ManagedPreservationRecord(recordId: Self.recordID, revision: 1, document: document)
        if request.httpMethod == "GET", url.path == "/v1/export-page" {
            exportRequests += 1
            if exportMode == .unsupported { return try fail("NOT_FOUND", status: 404) }
            if exportMode == .gone { return try fail("NOT_FOUND", status: 410) }
            if exportMode == .missing { return try fail("RECORD_DELETED", status: 404) }
            if exportMode == .throttledAlways || exportMode == .throttledOnce && exportRequests == 1 {
                return try throttle()
            }
            if exportMode == .invalidRetry { return try throttle("61") }
            let total = exportMode == .aboveThousand ? 1001
                : [ExportMode.thousand, .truncated, .changedGeneration, .duplicate].contains(exportMode) ? 1000 : 1
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let after = parameters.first(where: { $0.name == "after" })?.value
            if after != nil && parameters.first(where: { $0.name == "generation" })?.value != String(inventoryGeneration) {
                return try fail("ARCHIVE_CHANGED", status: 409)
            }
            let start = after.flatMap { Int($0.suffix(12), radix: 16) } ?? 0
            guard start < total else { throw ManagedPreservationError.invalidResponse }
            let end = min(total, start + 50)
            func id(_ index: Int) -> String {
                total == 1 ? Self.recordID.uuidString.lowercased()
                    : String(format: "00000000-0000-4000-8000-%012x", index + 1)
            }
            let wireGeneration = exportMode == .changedGeneration && after != nil ? 2 : inventoryGeneration
            var lines: [[String: Any]] = [["version": 1, "type": "header", "generation": wireGeneration, "totalRecords": total]]
            for index in start..<end {
                lines.append(["type": "record", "recordId": id(exportMode == .duplicate ? start : index), "revision": 1,
                    "document": try JSONSerialization.jsonObject(with: ManagedPreservationWire.encoder().encode(document)),
                    "photoBase64": NSNull(), "photoSHA256": NSNull()])
            }
            if exportMode != .truncated {
                lines.append(["type": "complete", "generation": wireGeneration, "recordCount": end - start,
                    "nextCursor": end < total ? id(end - 1) as Any : NSNull()])
            }
            var data = Data()
            for line in lines { data.append(try JSONSerialization.data(withJSONObject: line)); data.append(10) }
            guard data.count <= maximum, let response = HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: nil, headerFields: ["Content-Type": "application/x-ndjson"]) else {
                throw ManagedPreservationError.invalidResponse
            }
            if exportRequests == 1 { onFirstExportPage?() }
            return (data, response)
        }
        if request.httpMethod == "GET", url.path == "/v1/records" {
            reads += 1
            if scenario == .archiveChanged { return try fail("ARCHIVE_CHANGED", status: 409) }
            if exportMode == .finalCheckThrottled && reads == 1 { return try throttle() }
            return try json(["items": [JSONSerialization.jsonObject(with: ManagedPreservationWire.encoder().encode(record))],
                             "nextCursor": NSNull(), "generation": inventoryGeneration])
        }
        if request.httpMethod == "GET", url.path == "/v1/records/" + Self.recordID.uuidString.lowercased() {
            detailRequests += 1
            reads += 1
            if scenario == .copyNotCommitted || scenario == .saveTimedOut { return try fail("RECORD_NOT_FOUND", status: 404) }
            return try json(["recordId": Self.recordID.uuidString.lowercased(), "revision": 1,
                "document": JSONSerialization.jsonObject(with: ManagedPreservationWire.encoder().encode(savedDocument ?? document)),
                "photoBase64": NSNull(), "photoSHA256": NSNull()])
        }
        if request.httpMethod == "PUT" {
            saves += 1
            if scenario == .requestRejected { return try fail("INVALID_REQUEST", status: 400) }
            if scenario == .saveTimedOut { throw URLError(.timedOut) }
            if scenario == .copyResultLost || scenario == .copyNotCommitted || scenario == .pilotCopyResultLost {
                if scenario == .copyResultLost || scenario == .pilotCopyResultLost {
                    guard let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any],
                          let stored = body["document"] else { throw ManagedPreservationError.invalidResponse }
                    savedDocument = try ManagedPreservationWire.decoder().decode(ManagedPreservationDocument.self,
                        from: JSONSerialization.data(withJSONObject: stored))
                }
                throw URLError(.networkConnectionLost)
            }
            return try fail("NEW_SAVE_REQUIRES_MEMBERSHIP", status: 403)
        }
        if toolDeletionFixture, request.httpMethod == "GET", url.path.hasPrefix("/v1/records/") {
            return try fail("RECORD_NOT_FOUND", status: 404)
        }
        throw ManagedPreservationError.invalidResponse // never fall back to network
    }
}

struct PreservationNativeFixture: Sendable {
    let configuration: ManagedPreservationConfiguration
    let client: ManagedPreservationClient
    let server: PreservationFixtureServer
    let store: ManagedPreservationSessionStore
    let session: ManagedPreservationSessionStore.Credential
    static func make(_ scenario: PreservationFixtureScenario = .success, sessionDuration: TimeInterval = 600,
                     exportNow: @escaping @Sendable () -> Date = { Date() }) throws -> Self {
        let origin = URL(string: "https://" + UUID().uuidString.lowercased() + ".preservation-fixture.invalid")!
        let configuration = ManagedPreservationConfiguration(isEnabled: true, origin: origin,
            membershipAudience: "preservation.native-fixture")
        let store = ManagedPreservationSessionStore(origin: origin.absoluteString)
        let prepared = ManagedPreservationSessionStore.Credential(token: String(repeating: "a", count: 43),
            ownerId: UUID().uuidString.lowercased(), expiresAt: Date().addingTimeInterval(sessionDuration))
        guard try store.save(prepared, replacing: nil), let session = try store.load() else {
            throw ManagedPreservationError.secureStorage
        }
        let installation = UUID()
        let billing = try BillingCredential.pending(installationMarker: installation).registering(.init(
            billingAccountID: UUID().uuidString.lowercased(), billingKeyID: BillingProtocolCodec.randomNonce(),
            createdAt: Int(Date().timeIntervalSince1970)))
        let keys = PreservationFixtureKeys(scenario == .missingKey ? nil : billing)
        let server = PreservationFixtureServer(session: session, billing: billing, keys: keys, store: store, scenario: scenario)
        let client = ManagedPreservationClient(configuration: configuration,
            billingIdentity: .init(credential: { keys.load() }, installation: { scenario == .wrongInstallation ? UUID() : installation }),
            requestOverride: { request, maximum in try await server.request(request, maximum: maximum) }, exportNow: exportNow,
            credentialState: { _ in .authorized })
        return Self(configuration: configuration, client: client, server: server, store: store, session: session)
    }
    func cleanup() throws {
        // This exact newly generated fixture origin cannot address a real account.
        if let current = try store.load() { _ = try store.clear(ifMatching: current) }
        if let receipt = try store.deletionReceipt() {
            if receipt.state == .unconfirmed { try store.clearRejectedDeletion(receipt) }
            else if receipt.state == .completed || receipt.state == .requestedElsewhere { try store.dismissCompletedDeletion() }
        }
    }
}








/// DEBUG-only, generated-data runtime gate used by simulator smoke CI. The
/// report deliberately contains only fixed case/assertion identifiers and pass/fail
/// values—never paths, PhotoKit identifiers, keys, invite codes, or bytes.
actor SharingRuntimeSelfTestRunner {
    static let shared = SharingRuntimeSelfTestRunner()

    private static let launchArgument = "--sharing-runtime-self-test"
    private static let widgetPortraitReviewArgument = "--sharing-widget-portrait-review"
    private static let reportFilename = "sharing-runtime-self-test.json"
    private static let progressFilename = "sharing-runtime-self-test-progress.json"
    private static let thumbnailProgressFilename =
        "sharing-thumbnail-runtime-progress.json"
    private var didRun = false

    private struct CaseResult: Codable {
        let id: String
        let status: String
        var failedAssertionID: String? = nil
    }

    /// Only fixed assertion identifiers enter the existing synthetic report.
    /// The original Error is returned unchanged, preserving typed catch paths.
    private final class AssertionCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var first: String?
        func record(_ identifier: StaticString) {
            lock.lock(); defer { lock.unlock() }
            if first == nil { first = String(describing: identifier) }
        }
        func firstFailure() -> String? {
            lock.lock(); defer { lock.unlock() }
            return first
        }
    }
    @TaskLocal private static var assertionCapture: AssertionCapture?
    private static func recordAssertionFailure(_ identifier: StaticString, _ error: Error) -> Error {
        assertionCapture?.record(identifier)
        return error
    }

    private struct Report: Codable {
        let schemaVersion: Int
        let rendererVersion: String
        let status: String
        let cases: [CaseResult]
    }

    /// Fixed-string, DEBUG-only breadcrumb for diagnosing a simulator process
    /// that remains alive without publishing its final report. It deliberately
    /// contains no paths, identifiers, keys, image data, or error text.
    private struct Progress: Codable {
        let schemaVersion: Int
        let caseID: String
        let phase: String
    }

    /// Fixed DEBUG-only checkpoints for the two sent-thumbnail boundary
    /// cases. Values never contain paths, identifiers, image bytes, or error
    /// text; they only make a failed CI assertion attributable to one stage.
    private struct ThumbnailProgress: Codable {
        let schemaVersion: Int
        var phases: [String: String]
    }

    private enum ThumbnailProgressCase: String {
        case sentDeliveryReceipt = "sent-delivery-receipt"
        case outboxBounds = "outbox-bounds"
        case handoffPreview = "handoff-preview"
    }

    private enum ThumbnailProgressPhase: String {
        case started
        case sourceGenerated = "source-generated"
        case thumbnailGenerated = "thumbnail-generated"
        case thumbnailValidated = "thumbnail-validated"
        case legacyStateWritten = "legacy-state-written"
        case migratedStateLoaded = "migrated-state-loaded"
        case migratedFieldsValidated = "migrated-fields-validated"
        case migratedThumbnailReadable = "migrated-thumbnail-readable"
        case migratedLocationValidated = "migrated-location-validated"
        case migratedProtectionValidated = "migrated-protection-validated"
        case migratedJSONValidated = "migrated-json-validated"
        case migratedStateValidated = "migrated-state-validated"
        case deliveryConfirmed = "delivery-confirmed"
        case invalidMigrationRecovered = "invalid-migration-recovered"
        case outboxEnqueued = "outbox-enqueued"
        case outboxCapacityWrongError = "outbox-capacity-wrong-error"
        case outboxCapacityUnexpectedlyAccepted =
            "outbox-capacity-unexpectedly-accepted"
        case outboxCapacityValidated = "outbox-capacity-validated"
        case outboxLoaded = "outbox-loaded"
        case thumbnailReferencesValidated = "thumbnail-references-validated"
        case handoffThumbnailReadable = "handoff-thumbnail-readable"
        case committedThumbnailReadable = "committed-thumbnail-readable"
        case committingStateWritten = "committing-state-written"
        case pendingDiscardExecuted = "pending-discard-executed"
        case pendingDiscarded = "pending-discarded"
        case ambiguityRecovered = "ambiguity-recovered"
        case reportOnlyValidated = "report-only-validated"
        case expiryValidated = "expiry-validated"
        case terminalBoundsValidated = "terminal-bounds-validated"
        case completed
    }

    private struct StoreFixture {
        let lifecycleToken: SharingLifecycleGate.Token
        let installationMarker: String
        let spaceID: String
        let memberID: String
        let peerMemberID: String
        let ownSourceID: String
        let ownGenerationID: String
        let ownAttemptID: String
        let ownMediaID: String
        let lease: DailySharingStateStore.SyncLease
        var state: DailySharingState
        var leaseChecksPassed: Bool
    }

    func runIfRequested() async {
        guard !didRun,
              CommandLine.arguments.contains(Self.launchArgument)
        else { return }
        didRun = true

        var results: [CaseResult] = []
        results.append(await runAsync("managed-preservation-export-boundary") {
            try await Self.testManagedPreservationExportBoundary()
        })
        results.append(await runAsync("managed-preservation-membership-boundary") {
            try await Self.testManagedPreservationMembershipBoundary()
        })
        results.append(await runAsync("managed-preservation-pilot-boundary") {
            try await Self.testManagedPreservationPilotBoundary()
        })
        results.append(run("secure-file-attributes") {
            try Self.testSecureFileAttributes()
        })
        results.append(run("pairing-bootstrap-transient-preservation") {
            try Self.testPairingBootstrapTransientPreservation()
        })
        results.append(run("private-window-catalog-authority-uniqueness") {
            try Self.testPrivateWindowCatalogAuthorityUniqueness()
        })
        results.append(run("private-window-catalog-protected-storage-migration") {
            try Self.testPrivateWindowCatalogProtectedStorageMigration()
        })
        results.append(run("private-window-legacy-conflict-quarantine-policy") {
            try Self.testPrivateWindowLegacyConflictQuarantinePolicy()
        })
        results.append(await runAsync("moment-block-withdrawal-lifecycle") {
            try await Self.testMomentBlockWithdrawalLifecycle()
        })
        results.append(run("moderation-dual-key-configuration") {
            try Self.testModerationDualKeyConfiguration()
        })
        results.append(await runAsync("disabled-upgrade-purge") {
            try await Self.testDisabledUpgradePurge()
        })
        results.append(run("moment-report-only-terminal-gate") {
            try Self.testMomentReportOnlyTerminalGate()
        })
        results.append(run("moment-saved-memory-boundary") {
            try Self.testMomentSavedMemoryBoundary()
        })
        results.append(run("moment-imported-memory-boundary") {
            try Self.testMomentImportedMemoryBoundary()
        })
        results.append(run("moment-sent-delivery-receipt-boundary") {
            try Self.testMomentSentDeliveryReceiptBoundary()
        })
        results.append(await runAsync("moment-paw-reaction-boundary") {
            try Self.testMomentPawReactionBoundary()
        })
        results.append(await runAsync("retained-widget-publication") {
            try await Self.testRetainedWidgetPublication()
        })
        results.append(run("moment-inbound-moderation-retry-policy") {
            try Self.testMomentInboundModerationRetryPolicy()
        })
        results.append(run("moment-outbox-bounds-and-expiry") {
            try Self.testMomentOutboxBoundsAndExpiry()
        })
        results.append(run("moment-build61-schema7-migration") {
            try Self.testBuild61NonEmptySchema7Migration()
        })
        results.append(run("moment-outcome-ledger-migration") {
            try Self.testMomentOutcomeLedgerAndMigration()
        })
        results.append(run("moment-commit-ack-metadata") {
            try Self.testMomentCommitAcknowledgementMetadata()
        })
        results.append(run("moment-report-outbox-bounds-and-recovery") {
            try Self.testMomentReportOutboxBoundsAndRecovery()
        })
        results.append(run("normalizer-orientation-scale-parity") {
            try Self.testNormalizerParity()
        })
        results.append(run("legacy-widget-cache-migration") {
            try Self.testLegacyWidgetCacheMigration()
        })
        results.append(run("canonical-local-only-privacy-budget") {
            try Self.testCanonicalPrivacyAndBudget()
        })
        results.append(run("diagnostic-persistence-privacy") {
            try Self.testDiagnosticPersistencePrivacy()
        })

        var fixture: StoreFixture?
        Self.writeProgress(caseID: "store-fixture", phase: "started")
        do {
            fixture = try Self.makeStoreFixture()
            Self.writeProgress(caseID: "store-fixture", phase: "passed")
        } catch {
            fixture = nil
            Self.writeProgress(caseID: "store-fixture", phase: "failed")
        }

        if var value = fixture {
            results.append(run("daily-store-cas-highwater-anchor") {
                try Self.testStoreCASHighWaterAndAnchor(&value)
            })
            results.append(run("partial-download-resume-tamper") {
                try Self.testPartialDownloadAndTamper(&value)
            })
            results.append(await runAsync("legacy-store-lease-exclusion") {
                try await Self.finishLeaseChecks(&value)
            })
            results.append(await runAsync("peer-revoke-terminal-purge") {
                try await Self.testTerminalPurge(value)
            })
            fixture = value
        } else {
            for id in [
                "daily-store-cas-highwater-anchor",
                "partial-download-resume-tamper",
                "legacy-store-lease-exclusion",
                "peer-revoke-terminal-purge"
            ] {
                results.append(CaseResult(id: id, status: "failed"))
            }
        }

        let passed = results.allSatisfy { $0.status == "passed" }
        let report = Report(
            schemaVersion: 1,
            rendererVersion: WidgetRenderPlanner.rendererVersion,
            status: passed ? "passed" : "failed",
            cases: results.sorted { $0.id < $1.id }
        )
        guard let root = SharedContainer.containerURL else { return }
        let url = root.appendingPathComponent(Self.reportFilename, isDirectory: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            // This DEBUG-only report contains fixed case IDs and pass/fail
            // values only. It must remain observable even when the test is
            // diagnosing the secure writer itself on Simulator.
            let data = try encoder.encode(report)
            try data.write(to: url, options: .atomic)
            Self.writeProgress(caseID: "report", phase: "published")
        } catch {
            Self.writeProgress(caseID: "report", phase: "failed")
            assertionFailure("Sharing runtime self-test report publication failed")
        }
    }

    private func run(_ id: String, _ body: () throws -> Void) -> CaseResult {
        Self.writeProgress(caseID: id, phase: "started")
        do {
            try body()
            Self.writeProgress(caseID: id, phase: "passed")
            return CaseResult(id: id, status: "passed")
        } catch {
            Self.writeProgress(caseID: id, phase: "failed")
            return CaseResult(id: id, status: "failed")
        }
    }

    private func runAsync(
        _ id: String,
        _ body: () async throws -> Void
    ) async -> CaseResult {
        Self.writeProgress(caseID: id, phase: "started")
        let capture = ["disabled-upgrade-purge", "managed-preservation-membership-boundary",
                       "retained-widget-publication"].contains(id) ? AssertionCapture() : nil
        do {
            try await Self.$assertionCapture.withValue(capture) { try await body() }
            Self.writeProgress(caseID: id, phase: "passed")
            return CaseResult(id: id, status: "passed")
        } catch {
            Self.writeProgress(caseID: id, phase: "failed")
            return CaseResult(id: id, status: "failed", failedAssertionID: capture.map {
                $0.firstFailure() ?? "unclassified-operation-error"
            })
        }
    }

    private static func testPairingBootstrapTransientPreservation() throws {
        guard PairingKeychainStore.readStatusDisposition(errSecSuccess) == .success,
              PairingKeychainStore.readStatusDisposition(errSecItemNotFound) == .missing,
              PairingKeychainStore.readStatusDisposition(errSecInteractionNotAllowed)
                == .retryable(.protectedDataUnavailable),
              PairingKeychainStore.readStatusDisposition(errSecNotAvailable)
                == .retryable(.protectedDataUnavailable),
              PairingKeychainStore.readStatusDisposition(errSecParam)
                == .retryable(.keychainUnavailable)
        else { throw PairingError.stateUnavailable }

        for stage in PairingInstallationGuard
            .PrivateWindowMigrationRecoveryStage.allCases {
            let error = PairingInstallationGuard.RetryableBootstrapError(
                reason: .privateWindowMigrationUnavailable,
                migrationRecoveryStage: stage
            )
            guard error.errorDescription?.contains(stage.diagnosticCode) == true
            else { throw PairingError.stateUnavailable }
        }

        let missingCocoaFile = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileReadNoSuchFile.rawValue
        )
        let missingPOSIXFile = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
        let wrappedMissingFile = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileReadUnknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: missingPOSIXFile]
        )
        let unavailableFile = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileReadNoPermission.rawValue
        )
        guard SharingFileReadFailureClassifier.disposition(missingCocoaFile) == .missing,
              SharingFileReadFailureClassifier.disposition(wrappedMissingFile) == .missing,
              SharingFileReadFailureClassifier.disposition(unavailableFile) == .retryable
        else { throw PairingError.stateUnavailable }

        let directProtectionFailure = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileReadNoPermission.rawValue
        )
        guard PairingInstallationGuard.pairingStateLoadFailureDisposition(
            directProtectionFailure
        ) == .retryable(.pairingStateProtectedDataUnavailable) else {
            throw PairingError.stateUnavailable
        }

        let underlyingProtectionFailure = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(EACCES)
        )
        let wrappedProtectionFailure = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileReadUnknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: underlyingProtectionFailure]
        )
        guard PairingInstallationGuard.pairingStateLoadFailureDisposition(
            wrappedProtectionFailure
        ) == .retryable(.pairingStateProtectedDataUnavailable) else {
            throw PairingError.stateUnavailable
        }

        let genericReadFailure = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.Code.fileReadUnknown.rawValue
        )
        guard PairingInstallationGuard.pairingStateLoadFailureDisposition(
            genericReadFailure
        ) == .retryable(.pairingStateReadUnavailable),
              PairingInstallationGuard.pairingStateLoadFailureDisposition(
                PairingError.stateUnavailable
              ) == .retryable(.pairingStateReadUnavailable),
              PairingInstallationGuard.pairingStateLoadFailureDisposition(
                  PairingStateStore.LoadError.invalidState
              ) == .failClosed
        else { throw PairingError.stateUnavailable }

        let malformedState = DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "runtime generated malformed state")
        )
        guard PairingInstallationGuard.pairingStateLoadFailureDisposition(
            malformedState
        ) == .failClosed else {
            throw PairingError.stateUnavailable
        }

        let fileManager = FileManager.default
        let residueRoot = fileManager.temporaryDirectory.appendingPathComponent(
            "pairing-bootstrap-residue-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: residueRoot) }
        let validResidue = residueRoot.appendingPathComponent(
            ".sharing-secure-\(UUID().uuidString)",
            isDirectory: false
        )
        try SharingSecureFile.write(Data(repeating: 0x41, count: 32), to: validResidue)
        guard PairingInstallationGuard
            .runtimeTestRecoveryDirectoryIsSafeForUnpairedInitialization(residueRoot)
        else { throw PairingError.stateUnavailable }

        let unknownCommittedFile = residueRoot.appendingPathComponent(
            "pairing-state.json",
            isDirectory: false
        )
        try SharingSecureFile.write(Data("preserve".utf8), to: unknownCommittedFile)
        guard !PairingInstallationGuard
            .runtimeTestRecoveryDirectoryIsSafeForUnpairedInitialization(residueRoot)
        else { throw PairingError.stateUnavailable }
        try fileManager.removeItem(at: unknownCommittedFile)

        let malformedResidue = residueRoot.appendingPathComponent(
            ".sharing-secure-not-a-uuid",
            isDirectory: false
        )
        try SharingSecureFile.write(Data(), to: malformedResidue)
        guard !PairingInstallationGuard
            .runtimeTestRecoveryDirectoryIsSafeForUnpairedInitialization(residueRoot)
        else { throw PairingError.stateUnavailable }
        try fileManager.removeItem(at: malformedResidue)

        let unprotectedResidue = residueRoot.appendingPathComponent(
            ".sharing-secure-\(UUID().uuidString)",
            isDirectory: false
        )
        try Data("unprotected".utf8).write(to: unprotectedResidue)
        var unprotectedValues = URLResourceValues()
        unprotectedValues.isExcludedFromBackup = false
        var mutableUnprotectedResidue = unprotectedResidue
        try mutableUnprotectedResidue.setResourceValues(unprotectedValues)
        guard !PairingInstallationGuard
            .runtimeTestRecoveryDirectoryIsSafeForUnpairedInitialization(residueRoot)
        else { throw PairingError.stateUnavailable }
        try fileManager.removeItem(at: unprotectedResidue)

        let linkedResidue = residueRoot.appendingPathComponent(
            ".sharing-secure-\(UUID().uuidString)",
            isDirectory: false
        )
        try fileManager.createSymbolicLink(
            at: linkedResidue,
            withDestinationURL: validResidue
        )
        guard !PairingInstallationGuard
            .runtimeTestRecoveryDirectoryIsSafeForUnpairedInitialization(residueRoot)
        else { throw PairingError.stateUnavailable }
        try fileManager.removeItem(at: linkedResidue)

        let oversizedResidue = residueRoot.appendingPathComponent(
            ".sharing-secure-\(UUID().uuidString)",
            isDirectory: false
        )
        try SharingSecureFile.write(
            Data(repeating: 0x42, count: 4 * 1_024 * 1_024 + 1),
            to: oversizedResidue
        )
        guard !PairingInstallationGuard
            .runtimeTestRecoveryDirectoryIsSafeForUnpairedInitialization(residueRoot)
        else { throw PairingError.stateUnavailable }
    }

    private static func testPrivateWindowCatalogAuthorityUniqueness() throws {
        let now = Date()
        let first = PrivateWindowCatalogEntry(
            localWindowID: UUID().uuidString.lowercased(),
            displayName: "一つ目のまど",
            spaceID: "space_catalog_fixture",
            credentialAccount: UUID().uuidString.lowercased(),
            createdAt: now,
            updatedAt: now
        )
        var second = PrivateWindowCatalogEntry(
            localWindowID: UUID().uuidString.lowercased(),
            displayName: "二つ目のまど",
            spaceID: "space_catalog_fixture_second",
            credentialAccount: UUID().uuidString.lowercased(),
            createdAt: now,
            updatedAt: now
        )
        _ = try PrivateWindowCatalogState(
            activeWindowID: first.localWindowID,
            windows: [first, second],
            pendingLegacyMigrationWindowID: nil
        ).validated()

        second.spaceID = first.spaceID
        do {
            _ = try PrivateWindowCatalogState(
                activeWindowID: first.localWindowID,
                windows: [first, second],
                pendingLegacyMigrationWindowID: nil
            ).validated()
            throw MomentSharingError.stateUnavailable
        } catch PrivateWindowCatalogStore.Error.invalidCatalog {
            // Expected: two slots may never claim the same relay room.
        }

        second.spaceID = "space_catalog_fixture_second"
        second.credentialAccount = first.credentialAccount
        do {
            _ = try PrivateWindowCatalogState(
                activeWindowID: first.localWindowID,
                windows: [first, second],
                pendingLegacyMigrationWindowID: nil
            ).validated()
            throw MomentSharingError.stateUnavailable
        } catch PrivateWindowCatalogStore.Error.invalidCatalog {
            // Expected: one Keychain account may never authorize two slots.
        }
    }

    private static func testPrivateWindowCatalogProtectedStorageMigration() throws {
        _ = try PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()
        var pairedFixtureWasReset = false
        defer {
            if !pairedFixtureWasReset {
                _ = try? PairingInstallationGuard
                    .resetLocalSharingForDisabledConfiguration()
            }
        }
        let fixtureBootstrap = try PairingInstallationGuard.bootstrap()
        let unpaired = fixtureBootstrap.state
        guard unpaired.phase == .unpaired else {
            throw PairingError.stateUnavailable
        }

        // Seed a real authenticated room before reproducing the physical
        // Build 62-66 layout. A catalog-only fixture is insufficient here:
        // full bootstrap must also recover PairingState and its exact Keychain
        // credential after the legacy directory is moved.
        let credential = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: true
        )
        let peerCredential = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: false
        )
        let localMember = PairingMemberIdentity(
            memberID: opaque(0xc1),
            participantID: credential.participantIDString,
            agreementPublicKey: try PairingCrypto.agreementPublicKey(
                for: credential
            ).base64URLEncodedString(),
            signingPublicKey: try PairingCrypto.signingPublicKey(
                for: credential
            ).base64URLEncodedString()
        )
        let peerMember = PairingMemberIdentity(
            memberID: opaque(0xc2),
            participantID: peerCredential.participantIDString,
            agreementPublicKey: try PairingCrypto.agreementPublicKey(
                for: peerCredential
            ).base64URLEncodedString(),
            signingPublicKey: try PairingCrypto.signingPublicKey(
                for: peerCredential
            ).base64URLEncodedString()
        )
        let spaceID = opaque(0xc3)
        let invitationID = opaque(0xc4)
        let enrollmentID = opaque(0xc5)
        let transcript = PairingVerificationTranscript(
            spaceID: spaceID,
            invitationID: invitationID,
            enrollmentID: enrollmentID,
            dailyBoundaryMinuteUTC: 240,
            inviter: localMember,
            invitee: peerMember
        )
        let transcriptData = try transcript.canonicalData()
        let transcriptHash = PairingCrypto.sha256(transcriptData)
        var creating = unpaired
        creating.phase = .creatingInvitation
        creating.role = .inviter
        creating.credentialAccount = credential.account
        creating.participantID = credential.participantIDString
        creating.dailyBoundaryMinuteUTC = 240
        creating.pendingClientRequestID = UUID().uuidString.lowercased()
        creating.pendingOperation = "create"
        creating.lastUpdatedAt = .now
        creating = try PairingStateStore.saveInitialCredentialAndState(
            credential: credential,
            state: creating,
            expected: unpaired,
            lifecycleToken: fixtureBootstrap.lifecycleToken
        )
        _ = try PairingStateStore.updateActiveDraftDisplayName(
            "招待時のまど",
            expected: creating,
            lifecycleToken: fixtureBootstrap.lifecycleToken
        )
        var awaitingInvitee = creating
        awaitingInvitee.phase = .awaitingInvitee
        awaitingInvitee.spaceID = spaceID
        awaitingInvitee.memberID = localMember.memberID
        awaitingInvitee.invitationID = invitationID
        awaitingInvitee.invitationExpiresAt = Date().addingTimeInterval(600)
        awaitingInvitee.pendingClientRequestID = nil
        awaitingInvitee.pendingOperation = nil
        awaitingInvitee.lastUpdatedAt = .now
        awaitingInvitee = try PairingStateStore
            .saveCreatedInvitationAndPromoteDraftName(
                awaitingInvitee,
                expected: creating,
                lifecycleToken: fixtureBootstrap.lifecycleToken
            )
        guard PrivateWindowPresentationStore.resolvedDisplayName(
            pairing: awaitingInvitee,
            validating: fixtureBootstrap.lifecycleToken
        ) == "招待時のまど",
              let promotedCatalog = try PrivateWindowCatalogStore.load(),
              promotedCatalog.windows.first(where: {
                  $0.localWindowID == promotedCatalog.activeWindowID
              })?.displayName == "招待時のまど"
        else { throw PairingError.stateUnavailable }

        var paired = awaitingInvitee
        paired.phase = .paired
        paired.enrollmentID = enrollmentID
        paired.peerMemberID = peerMember.memberID
        paired.peerParticipantID = peerMember.participantID
        paired.peerAgreementPublicKey = peerMember.agreementPublicKey
        paired.peerSigningPublicKey = peerMember.signingPublicKey
        paired.transcript = transcriptData.base64URLEncodedString()
        paired.transcriptHash = transcriptHash.base64URLEncodedString()
        paired.verificationPhrase = PairingCrypto.verificationPhrase(
            for: transcriptHash
        )
        paired.dailyBoundaryMinuteUTC = 240
        paired.pendingClientRequestID = nil
        paired.pendingOperation = nil
        paired.mediaSharingConsentVersion = PairingMediaSharingConsent.currentVersion
        paired.mediaSharingConsentAcceptedAt = .now
        paired.lastUpdatedAt = .now
        paired = try PairingStateStore.save(
            paired,
            expected: awaitingInvitee,
            lifecycleToken: fixtureBootstrap.lifecycleToken
        )

        guard let container = SharedContainer.containerURL,
              let protectedCatalog = SharedContainer.privateWindowCatalogURL,
              let legacyCatalog = SharedContainer.legacyPrivateWindowCatalogURL,
              let migrationMarker = SharedContainer
                .privateWindowCatalogStorageMarkerURL,
              let legacySharing = SharedContainer.legacySharingCacheDirectoryURL,
              let controlDirectory = SharedContainer.sharingControlDirectoryURL,
              protectedCatalog.deletingLastPathComponent().standardizedFileURL
                == controlDirectory.standardizedFileURL,
              protectedCatalog.deletingLastPathComponent().standardizedFileURL
                != container.standardizedFileURL,
              legacyCatalog.deletingLastPathComponent().standardizedFileURL
                == container.standardizedFileURL
        else { throw PairingError.stateUnavailable }

        let pairedSentinel = Data("legacy-paired-sharing-preserved".utf8)
        try SharingLifecycleGate.withExclusive {
            guard let activeSharing = SharedContainer.sharingCacheDirectoryURL,
                  FileManager.default.fileExists(atPath: activeSharing.path),
                  !FileManager.default.fileExists(atPath: legacySharing.path)
            else { throw PairingError.stateUnavailable }
            try SharingSecureFile.write(
                pairedSentinel,
                to: activeSharing.appendingPathComponent(
                    ".catalog-storage-paired-fixture",
                    isDirectory: false
                )
            )
            try FileManager.default.moveItem(
                at: activeSharing,
                to: legacySharing
            )
            for artifact in SharedContainer
                .privateWindowCatalogAuthorityArtifactURLs
                where FileManager.default.fileExists(atPath: artifact.path) {
                try FileManager.default.removeItem(at: artifact)
            }
            // With every catalog artifact absent, this exact state write must
            // route to Build 40's legacy `sharing/`, never the managed root.
            try PairingStateStore.saveWhileLifecycleLocked(paired)
        }

        let recovered = try PairingInstallationGuard.bootstrap()
        let repeated = try PairingInstallationGuard.bootstrap()
        guard let recoveredCatalog = try PrivateWindowCatalogStore.load(),
              let recoveredEntry = recoveredCatalog.windows.first(where: {
                  $0.localWindowID == recoveredCatalog.activeWindowID
              }),
              let recoveredSharing = SharedContainer.sharingCacheDirectoryURL,
              recovered.state == paired,
              repeated.state == recovered.state,
              try PairingStateStore.load(
                  localWindowID: recoveredEntry.localWindowID
              ) == recovered.state,
              recoveredEntry.spaceID == paired.spaceID,
              recoveredEntry.credentialAccount == paired.credentialAccount,
              try PairingKeychainStore.load(
                  account: credential.account,
                  installationMarker: paired.installationMarker
              ) == credential,
              try Data(
                  contentsOf: recoveredSharing.appendingPathComponent(
                      ".catalog-storage-paired-fixture",
                      isDirectory: false
                  ),
                  options: .mappedIfSafe
              ) == pairedSentinel,
              !FileManager.default.fileExists(atPath: legacySharing.path),
              !FileManager.default.fileExists(atPath: legacyCatalog.path),
              FileManager.default.fileExists(atPath: protectedCatalog.path),
              FileManager.default.fileExists(atPath: migrationMarker.path)
        else { throw PairingError.stateUnavailable }

        // An additional/recovered iPhone can begin with only the catalog
        // fallback and no local presentation file. Accepting the creator's
        // authenticated name must repair both local projections; a stale
        // fallback must never put the catalog back into that initial state.
        // Keep this projection check in the self-contained migration fixture
        // so it cannot perturb the destructive terminal-revocation fixture.
        let recoveredOwnerName = try PrivateWindowPresentationStore
            .applySynchronizedOwnerName(
                displayName: "マイファミリー",
                ownerRevision: 1,
                pairing: recovered.state,
                validating: recovered.lifecycleToken
            )
        guard recoveredOwnerName.presentation.displayName == "マイファミリー",
              recoveredOwnerName.requiresPresentationRefresh,
              let synchronizedCatalog = try PrivateWindowCatalogStore.load(),
              let synchronizedEntry = synchronizedCatalog.windows.first(where: {
                  $0.localWindowID == synchronizedCatalog.activeWindowID
              }),
              synchronizedEntry.displayName == "マイファミリー",
              synchronizedEntry.spaceID == recovered.state.spaceID,
              synchronizedEntry.credentialAccount == recovered.state.credentialAccount
        else { throw PairingError.stateUnavailable }

        // Reproduce the Build 100 split projection seen on a second iPhone:
        // the authenticated presentation is current, but the window picker
        // catalog still carries its older local label. Reapplying the exact
        // accepted owner value must report the catalog repair to the
        // coordinator so it posts a presentation refresh notification.
        try SharingLifecycleGate.withValidatedToken(recovered.lifecycleToken) {
            try PrivateWindowCatalogStore.updateActiveMetadataWhileLifecycleLocked(
                displayName: "妻のまど",
                spaceID: recovered.state.spaceID,
                credentialAccount: recovered.state.credentialAccount
            )
        }
        let repairedCatalogMirror = try PrivateWindowPresentationStore
            .applySynchronizedOwnerName(
                displayName: "マイファミリー",
                ownerRevision: 1,
                pairing: recovered.state,
                validating: recovered.lifecycleToken
            )
        guard repairedCatalogMirror.presentation.displayName == "マイファミリー",
              !repairedCatalogMirror.presentationDisplayNameChanged,
              repairedCatalogMirror.catalogMetadataChanged,
              repairedCatalogMirror.requiresPresentationRefresh,
              let repairedCatalog = try PrivateWindowCatalogStore.load(),
              repairedCatalog.windows.first(where: {
                  $0.localWindowID == repairedCatalog.activeWindowID
              })?.displayName == "マイファミリー"
        else { throw PairingError.stateUnavailable }

        let staleFallback = try PrivateWindowPresentationStore.applySynchronizedOwnerName(
            displayName: PrivateWindowDisplayName.fallback,
            ownerRevision: 0,
            pairing: recovered.state,
            validating: recovered.lifecycleToken
        )
        guard staleFallback.presentation.displayName == "マイファミリー",
              !staleFallback.requiresPresentationRefresh,
              let catalogAfterStaleFallback = try PrivateWindowCatalogStore.load(),
              catalogAfterStaleFallback.windows.first(where: {
                  $0.localWindowID == catalogAfterStaleFallback.activeWindowID
              })?.displayName == "マイファミリー"
        else { throw PairingError.stateUnavailable }

        // Reproduce the remaining old-iPhone failure: another device-local
        // setup slot already owns the authenticated shared name. Older builds
        // rejected the catalog mirror forever, so the paired row kept showing
        // its stale label even though photo traffic and name GET both worked.
        let synchronizedWindowID = catalogAfterStaleFallback.activeWindowID
        try SharingLifecycleGate.withValidatedToken(recovered.lifecycleToken) {
            try PrivateWindowCatalogStore.updateActiveMetadataWhileLifecycleLocked(
                displayName: "妻のまど",
                spaceID: recovered.state.spaceID,
                credentialAccount: recovered.state.credentialAccount
            )
            let conflictingDraft = try PrivateWindowCatalogStore
                .createAndActivateWhileLifecycleLocked()
            try PrivateWindowCatalogStore.updateActiveMetadataWhileLifecycleLocked(
                displayName: "マイファミリー",
                spaceID: nil,
                credentialAccount: nil
            )
            _ = try PrivateWindowCatalogStore.activateWhileLifecycleLocked(
                localWindowID: synchronizedWindowID
            )
            guard conflictingDraft.localWindowID != synchronizedWindowID else {
                throw PairingError.stateUnavailable
            }
        }
        let repairedDuplicateName = try PrivateWindowPresentationStore
            .applySynchronizedOwnerName(
                displayName: "マイファミリー",
                ownerRevision: 2,
                pairing: recovered.state,
                validating: recovered.lifecycleToken
            )
        guard repairedDuplicateName.catalogMetadataChanged,
              let duplicateRepairedCatalog = try PrivateWindowCatalogStore.load(),
              duplicateRepairedCatalog.activeWindowID == synchronizedWindowID,
              duplicateRepairedCatalog.windows.first(where: {
                  $0.localWindowID == synchronizedWindowID
              })?.displayName == "マイファミリー",
              duplicateRepairedCatalog.windows.contains(where: {
                  $0.localWindowID != synchronizedWindowID
                      && $0.displayName == "マイファミリー 2"
              })
        else { throw PairingError.stateUnavailable }

        _ = try PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()
        let cleanBootstrap = try PairingInstallationGuard.bootstrap()
        guard cleanBootstrap.state.phase == .unpaired else {
            throw PairingError.stateUnavailable
        }
        pairedFixtureWasReset = true

        try SharingLifecycleGate.withExclusive {
            guard let expected = try PrivateWindowCatalogStore.load(),
                  FileManager.default.fileExists(atPath: protectedCatalog.path),
                  !FileManager.default.fileExists(atPath: legacyCatalog.path),
                  !FileManager.default.fileExists(atPath: legacySharing.path)
            else { throw PairingError.stateUnavailable }
            let original = try Data(
                contentsOf: protectedCatalog,
                options: .mappedIfSafe
            )
            let originalMarker = try Data(
                contentsOf: migrationMarker,
                options: .mappedIfSafe
            )
            defer {
                try? FileManager.default.removeItem(at: legacyCatalog)
                try? FileManager.default.removeItem(at: legacySharing)
                try? SharingSecureFile.write(original, to: protectedCatalog)
                try? SharingSecureFile.write(originalMarker, to: migrationMarker)
            }

            // Model a Build 62-66 device where the validated root copy exists and
            // the new protected copy does not. Bootstrap must copy, not move,
            // the exact catalog before retiring the old authority.
            try FileManager.default.removeItem(at: migrationMarker)
            try original.write(to: legacyCatalog, options: .atomic)
            try FileManager.default.removeItem(at: protectedCatalog)
            let migrated = try PrivateWindowCatalogStore
                .bootstrapLegacyMigrationWhileLifecycleLocked()
            guard migrated == expected,
                  try PrivateWindowCatalogStore.load() == expected,
                  FileManager.default.fileExists(atPath: protectedCatalog.path),
                  !FileManager.default.fileExists(atPath: legacyCatalog.path),
                  FileManager.default.fileExists(atPath: migrationMarker.path)
            else { throw PairingError.stateUnavailable }

            // If the canonical file later disappears, the durable marker must
            // make even a byte-valid stale root copy ineligible for recovery.
            try FileManager.default.removeItem(at: protectedCatalog)
            try original.write(to: legacyCatalog, options: .atomic)
            do {
                _ = try PrivateWindowCatalogStore.load()
                throw PairingError.stateUnavailable
            } catch PrivateWindowCatalogStore.Error.invalidCatalog {
                // Expected fail-closed result.
            }
            try SharingSecureFile.write(original, to: protectedCatalog)
            try FileManager.default.removeItem(at: legacyCatalog)
            guard try PrivateWindowCatalogStore.load() == expected else {
                throw PairingError.stateUnavailable
            }
        }
    }

    private static func testPrivateWindowLegacyConflictQuarantinePolicy() throws {
        guard PrivateWindowCatalogStore.runtimeTestLegacyEntriesAreReplaceable([]),
              PrivateWindowCatalogStore.runtimeTestLegacyEntriesAreReplaceable([
                  "family-widget-cache",
                  "family-widget-cache-history.v1.json",
                  "family-widget-manifest.v1.json",
                  "moment-handoff",
                  ".sharing-secure-runtime"
              ]),
              !PrivateWindowCatalogStore.runtimeTestLegacyEntriesAreReplaceable([
                  "moment-sharing-state.v1.json"
              ]),
              !PrivateWindowCatalogStore.runtimeTestLegacyEntriesAreReplaceable([
                  "pairing-state.json"
              ]),
              !PrivateWindowCatalogStore.runtimeTestLegacyEntriesAreReplaceable([
                  "moment-handoff-report-only.v1"
              ])
        else { throw PairingError.stateUnavailable }

        var first = PairingState.unpaired(
            installationMarker: UUID().uuidString.lowercased()
        )
        first.phase = .paired
        first.role = .inviter
        first.credentialAccount = UUID().uuidString.lowercased()
        first.participantID = "participant_fixture"
        first.spaceID = "space_fixture"
        first.memberID = "member_fixture"
        first.localMomentDeviceID = "device_fixture"
        first.peerMemberID = "peer_member_fixture"
        first.peerParticipantID = "peer_participant_fixture"
        var sameIdentity = first
        sameIdentity.storageRevision = 99
        sameIdentity.lastError = "presentation-only mutable value"
        let pairingEncoder = JSONEncoder()
        pairingEncoder.dateEncodingStrategy = .iso8601
        let encodedFirst = try pairingEncoder.encode(first)
        var build61Object = try JSONSerialization.jsonObject(
            with: encodedFirst
        ) as? [String: Any]
        // Build 61 predates the durable additional-device naming fields. The
        // migration projection must decode that exact missing-key shape.
        build61Object?.removeValue(forKey: "localDeviceIsAdditional")
        build61Object?.removeValue(
            forKey: "canonicalParticipantSigningPublicKey"
        )
        guard let build61Object else { throw PairingError.stateUnavailable }
        let build61PairingData = try JSONSerialization.data(
            withJSONObject: build61Object,
            options: [.sortedKeys]
        )
        guard PrivateWindowCatalogStore.runtimeTestLegacyPairingIdentitiesMatch(
            encodedFirst,
            build61PairingData
        ) else { throw PairingError.stateUnavailable }
        guard PrivateWindowCatalogStore.runtimeTestLegacyPairingIdentitiesMatch(
            encodedFirst,
            try pairingEncoder.encode(sameIdentity)
        ) else { throw PairingError.stateUnavailable }

        var differentIdentity = sameIdentity
        differentIdentity.spaceID = "other_space_fixture"
        guard !PrivateWindowCatalogStore.runtimeTestLegacyPairingIdentitiesMatch(
            try pairingEncoder.encode(first),
            try pairingEncoder.encode(differentIdentity)
        ) else { throw PairingError.stateUnavailable }

        var incomplete = sameIdentity
        incomplete.phase = .joining
        guard !PrivateWindowCatalogStore.runtimeTestLegacyPairingIdentitiesMatch(
            try pairingEncoder.encode(first),
            try pairingEncoder.encode(incomplete)
        ) else { throw PairingError.stateUnavailable }

        let fileManager = FileManager.default
        let fixtureRoot = fileManager.temporaryDirectory.appendingPathComponent(
            "private-window-quarantine-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: fixtureRoot) }
        let legacy = fixtureRoot.appendingPathComponent(
            "sharing",
            isDirectory: true
        )
        let destination = fixtureRoot.appendingPathComponent(
            "destination",
            isDirectory: true
        )
        let quarantine = fixtureRoot.appendingPathComponent(
            "quarantine",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: legacy.appendingPathComponent(
                "family-widget-cache",
                isDirectory: true
            ),
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(
            at: destination,
            withIntermediateDirectories: true
        )
        let legacyHandoff = legacy.appendingPathComponent(
            "moment-handoff",
            isDirectory: true
        )
        try SharingSecureFile.write(
            Data("protected-admission-fixture".utf8),
            to: legacyHandoff.appendingPathComponent(
                "admissions.v1.plist",
                isDirectory: false
            )
        )
        let authorityMarker = destination.appendingPathComponent(
            "authority-fixture",
            isDirectory: false
        )
        try Data("destination".utf8).write(to: authorityMarker)
        try PrivateWindowCatalogStore
            .runtimeTestQuarantineLegacySharingIfSafe(
                legacy,
                authoritativeDestination: destination,
                quarantineRoot: quarantine
            )
        let quarantineEntries = try fileManager.contentsOfDirectory(
            at: quarantine,
            includingPropertiesForKeys: nil
        )
        guard !fileManager.fileExists(atPath: legacy.path),
              fileManager.fileExists(atPath: authorityMarker.path),
              quarantineEntries.count == 1,
              fileManager.fileExists(
                  atPath: quarantineEntries[0]
                      .appendingPathComponent(
                          "family-widget-cache",
                          isDirectory: true
                      )
                      .path
              ),
              fileManager.fileExists(
                  atPath: quarantineEntries[0]
                      .appendingPathComponent(
                          "moment-handoff/admissions.v1.plist",
                          isDirectory: false
                      )
                      .path
              )
        else { throw PairingError.stateUnavailable }

        let globalHandoff = fixtureRoot.appendingPathComponent(
            "moment-handoff.v2",
            isDirectory: true
        )
        let reappearedHandoff = fixtureRoot.appendingPathComponent(
            "reappeared-moment-handoff",
            isDirectory: true
        )
        let handoffQuarantine = fixtureRoot.appendingPathComponent(
            "handoff-quarantine",
            isDirectory: true
        )
        let globalAdmission = globalHandoff.appendingPathComponent(
            "admissions.v1.plist",
            isDirectory: false
        )
        let legacyAdmission = reappearedHandoff.appendingPathComponent(
            "admissions.v1.plist",
            isDirectory: false
        )
        try SharingSecureFile.write(
            Data("global-authority-fixture".utf8),
            to: globalAdmission
        )
        try SharingSecureFile.write(
            Data("late-legacy-fixture".utf8),
            to: legacyAdmission
        )
        guard SharedContainer
            .legacyMomentShareHandoffDirectoryIsSafelyQuarantinable(
                globalHandoff
            ),
            SharedContainer
                .legacyMomentShareHandoffDirectoryIsSafelyQuarantinable(
                    reappearedHandoff
                )
        else { throw PairingError.stateUnavailable }
        let handoffWindowID = "00000000-0000-4000-8000-000000000063"
        try MomentShareHandoffStore.runtimeTestQuarantineLegacyHandoffSources(
            [reappearedHandoff],
            quarantineRoot: handoffQuarantine,
            localWindowID: handoffWindowID
        )
        let handoffQuarantineEntries = try fileManager.contentsOfDirectory(
            at: handoffQuarantine,
            includingPropertiesForKeys: nil
        )
        let scopedHandoffEntries = try fileManager.contentsOfDirectory(
            at: handoffQuarantine.appendingPathComponent(
                handoffWindowID,
                isDirectory: true
            ),
            includingPropertiesForKeys: nil
        )
        guard fileManager.fileExists(atPath: globalAdmission.path),
              !fileManager.fileExists(atPath: reappearedHandoff.path),
              handoffQuarantineEntries.count == 1,
              handoffQuarantineEntries[0].lastPathComponent == handoffWindowID,
              scopedHandoffEntries.count == 1,
              fileManager.fileExists(
                  atPath: scopedHandoffEntries[0]
                      .appendingPathComponent(
                          "admissions.v1.plist",
                          isDirectory: false
                      )
                      .path
              )
        else { throw PairingError.stateUnavailable }

        let unsafeLegacy = fixtureRoot.appendingPathComponent(
            "unsafe-sharing",
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: unsafeLegacy,
            withIntermediateDirectories: true
        )
        let unsafeState = unsafeLegacy.appendingPathComponent(
            "moment-sharing-state.v1.json",
            isDirectory: false
        )
        try Data("preserve".utf8).write(to: unsafeState)
        do {
            try PrivateWindowCatalogStore
                .runtimeTestQuarantineLegacySharingIfSafe(
                    unsafeLegacy,
                    authoritativeDestination: destination,
                    quarantineRoot: quarantine
                )
            throw PairingError.stateUnavailable
        } catch PrivateWindowCatalogStore.Error.conflictingLegacyMigration {
            guard fileManager.fileExists(atPath: unsafeState.path),
                  fileManager.fileExists(atPath: authorityMarker.path)
            else { throw PairingError.stateUnavailable }
        }
    }

    private static func testDiagnosticPersistencePrivacy() throws {
        let legacyPayload =
            "https://example.invalid/private/var/mobile/secret?token=SUPERSECRET\nsecond-line"
        var snapshot = LibrarySnapshot.empty
        snapshot.scanState.lastError = legacyPayload
        let url = try JSONExporter().export(snapshot)
        defer { try? FileManager.default.removeItem(at: url) }

        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        for forbidden in [
            "SUPERSECRET",
            "example.invalid",
            "/private/var/",
            "second-line",
        ] where text.contains(forbidden) {
            throw MomentSharingError.stateUnavailable
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scanState = root["scanState"] as? [String: Any],
              scanState["lastError"] as? String
                == DiagnosticLogPrivacy.persistedScanFailureCopy
        else { throw MomentSharingError.stateUnavailable }
    }

    private static func writeProgress(caseID: String, phase: String) {
        guard let root = SharedContainer.containerURL else { return }
        let value = Progress(schemaVersion: 1, caseID: caseID, phase: phase)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return }
        let url = root.appendingPathComponent(progressFilename, isDirectory: false)
        try? data.write(to: url, options: .atomic)
    }

    private static func writeThumbnailProgress(
        caseID: ThumbnailProgressCase,
        phase: ThumbnailProgressPhase
    ) {
        guard let root = SharedContainer.containerURL else { return }
        let url = root.appendingPathComponent(
            thumbnailProgressFilename,
            isDirectory: false
        )
        let decoder = JSONDecoder()
        var value = (try? Data(contentsOf: url))
            .flatMap { try? decoder.decode(ThumbnailProgress.self, from: $0) }
            ?? ThumbnailProgress(schemaVersion: 1, phases: [:])
        value.phases[caseID.rawValue] = phase.rawValue
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func testSecureFileAttributes() throws {
        guard let directory = SharedContainer.sharingControlDirectoryURL else {
            throw DailySharingError.stateUnavailable
        }
        let url = directory.appendingPathComponent(
            ".sharing-runtime-secure",
            isDirectory: false
        )
        defer { try? FileManager.default.removeItem(at: url) }
        try SharingSecureFile.write(Data("runtime".utf8), to: url)
#if targetEnvironment(simulator)
        // Simulator lacks reliable Data Protection read-back; the production
        // helper still proves that backup exclusion was set on this inode.
#endif
        guard SharingSecureFile.hasRequiredProtectionAndBackupExclusion(url) else {
            throw DailySharingError.stateUnavailable
        }
    }


    /// Only an exact, authenticated authorization-wide terminal response may
    /// destroy the room credential. Resource 410s and undecodable future 410s
    /// remain paired so a later synchronization can reconcile them.


    /// Multiple Share Extension destinations must remain scoped to existing
    /// local windows. The active UI window does not silently collapse the
    /// picker, while a legacy unscoped admission is accepted only for a truly
    /// unambiguous single-window catalog.

    /// The Share Extension may only leave a bounded, short-lived canonical
    /// input. A host-issued binding change and an installation reset must
    /// remove it before any room credential or network client is involved.

    /// Real Keychain and window cleanup, including a committed block whose
    /// response never reached the app. No relay or personal-photo access.
    private static func testMomentBlockWithdrawalLifecycle() async throws {
        _ = try PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()
        defer { _ = try? PairingInstallationGuard.resetLocalSharingForDisabledConfiguration() }

        func seedPaired(_ seed: UInt8) throws -> PairingInstallationGuard.BootstrapResult {
            let initial = try PairingInstallationGuard.bootstrap()
            guard initial.state.phase == .unpaired else { throw PairingError.stateUnavailable }
            let credential = PairingCrypto.makeCredential(
                installationMarker: initial.state.installationMarker,
                includesInvitationSecret: false, includesRoomKey: true
            )
            let peer = PairingCrypto.makeCredential(
                installationMarker: initial.state.installationMarker,
                includesInvitationSecret: false, includesRoomKey: false
            )
            let localMember = PairingMemberIdentity(
                memberID: opaque(seed), participantID: credential.participantIDString,
                agreementPublicKey: try PairingCrypto.agreementPublicKey(for: credential).base64URLEncodedString(),
                signingPublicKey: try PairingCrypto.signingPublicKey(for: credential).base64URLEncodedString()
            )
            let peerMember = PairingMemberIdentity(
                memberID: opaque(seed + 1), participantID: peer.participantIDString,
                agreementPublicKey: try PairingCrypto.agreementPublicKey(for: peer).base64URLEncodedString(),
                signingPublicKey: try PairingCrypto.signingPublicKey(for: peer).base64URLEncodedString()
            )
            let transcript = PairingVerificationTranscript(
                spaceID: opaque(seed + 2), invitationID: opaque(seed + 3),
                enrollmentID: opaque(seed + 4), dailyBoundaryMinuteUTC: 240,
                inviter: localMember, invitee: peerMember
            )
            let bytes = try transcript.canonicalData()
            let hash = PairingCrypto.sha256(bytes)
            var creating = initial.state
            creating.phase = .creatingInvitation
            creating.role = .inviter
            creating.credentialAccount = credential.account
            creating.participantID = credential.participantIDString
            creating.pendingClientRequestID = UUID().uuidString.lowercased()
            creating.pendingOperation = "create"
            creating = try PairingStateStore.saveInitialCredentialAndState(
                credential: credential, state: creating,
                expected: initial.state, lifecycleToken: initial.lifecycleToken
            )
            var paired = creating
            paired.phase = .paired
            paired.spaceID = transcript.spaceID
            paired.memberID = localMember.memberID
            paired.invitationID = transcript.invitationID
            paired.enrollmentID = transcript.enrollmentID
            paired.peerMemberID = peerMember.memberID
            paired.peerParticipantID = peerMember.participantID
            paired.peerAgreementPublicKey = peerMember.agreementPublicKey
            paired.peerSigningPublicKey = peerMember.signingPublicKey
            paired.transcript = bytes.base64URLEncodedString()
            paired.transcriptHash = hash.base64URLEncodedString()
            paired.verificationPhrase = PairingCrypto.verificationPhrase(for: hash)
            paired.dailyBoundaryMinuteUTC = 240
            paired.pendingClientRequestID = nil
            paired.pendingOperation = nil
            paired.mediaSharingConsentVersion = PairingMediaSharingConsent.currentVersion
            paired.mediaSharingConsentAcceptedAt = .now
            _ = try PairingStateStore.save(paired, expected: creating, lifecycleToken: initial.lifecycleToken)
            return try PairingInstallationGuard.bootstrap()
        }
        func prepare(_ bootstrap: PairingInstallationGuard.BootstrapResult) throws
            -> MomentBlockWithdrawalStore.Record {
            guard let peer = bootstrap.state.peerParticipantID else { throw PairingError.stateUnavailable }
            return try MomentBlockWithdrawalStore.prepare(
                participantID: peer, pairingState: bootstrap.state,
                windowDisplayName: "確認用のまど", lifecycleToken: bootstrap.lifecycleToken
            )
        }
        func read(_ record: MomentBlockWithdrawalStore.Record) throws -> MomentBlockWithdrawalStore.Record {
            try MomentBlockWithdrawalStore.record(id: record.id, installationMarker: record.installationMarker)
        }

        let first = try seedPaired(0xd0)
        let pending = try prepare(first)
        guard pending.phase == .pending, pending.token?.count == 32,
              try prepare(first) == pending, try read(pending) == pending,
              try pending.authorization().tokenSHA256.count == 64,
              let firstAccount = first.state.credentialAccount,
              let received = SharedContainer.momentSharingReceivedDirectoryURL
        else { throw PairingError.stateUnavailable }
        try FileManager.default.createDirectory(at: received, withIntermediateDirectories: true)
        let sentinel = received.appendingPathComponent("block-cleanup-fixture.jpg")
        try SharingSecureFile.write(Data("received-fixture".utf8), to: sentinel)

        _ = try PairingInstallationGuard.createAndActivatePrivateWindow()
        let second = try seedPaired(0xe0)
        let secondPending = try prepare(second)
        try MomentBlockWithdrawalStore.markBlocked(secondPending)
        let blocked = try read(secondPending)
        let secondUnpaired = try PairingInstallationGuard.resetLocalSharing(
            expectedState: second.state, lifecycleToken: second.lifecycleToken
        )
        guard blocked.phase == .blocked, try read(blocked) == blocked,
              try read(pending) == pending,
              let selected = try PrivateWindowCatalogStore.load()?.activeWindowID
        else { throw PairingError.stateUnavailable }

        // Server withdrawal has been confirmed, but the block's original
        // response was lost. Clean only that inactive old room before erasing
        // its withdrawal token; keep the selected second room intact.
        try await PairingInstallationGuard.completeBlockWithdrawalLocallyAsync(pending)
        let withdrawn = try read(pending)
        guard withdrawn.phase == .withdrawn, withdrawn.token == nil,
              try PairingStateStore.load(localWindowID: pending.localWindowID)?.phase == .unpaired,
              try PairingStateStore.load() == secondUnpaired,
              try PrivateWindowCatalogStore.load()?.activeWindowID == selected,
              !FileManager.default.fileExists(atPath: sentinel.path),
              (try? PairingKeychainStore.load(account: firstAccount, installationMarker: pending.installationMarker)) == nil,
              try read(blocked) == blocked
        else { throw PairingError.stateUnavailable }
        do {
            try MomentBlockWithdrawalStore.markBlocked(pending)
            throw MomentSharingError.invalidPayload
        } catch PairingError.stateUnavailable { /* stale completion cannot revive a block */ }
        try await PairingInstallationGuard.completeBlockWithdrawalLocallyAsync(blocked)
        guard try read(blocked).phase == .withdrawn,
              try read(blocked).token == nil,
              try PairingStateStore.load() == secondUnpaired
        else { throw PairingError.stateUnavailable }

        let restart = try await PairingInstallationGuard.prepareNewWindowForBlockRestartAsync()
        guard restart.state.phase == .unpaired, restart.state.credentialAccount == nil,
              restart.state.spaceID == nil, restart.state.peerParticipantID == nil,
              restart.state.invitationID == nil, restart.state.mediaSharingConsentAcceptedAt == nil,
              try PrivateWindowCatalogStore.load()?.activeWindowID == pending.localWindowID
        else { throw PairingError.stateUnavailable }
        let replacement = try seedPaired(0xf0)
        try await PairingInstallationGuard.completeBlockWithdrawalLocallyAsync(withdrawn)
        guard try PairingStateStore.load() == replacement.state else { throw PairingError.stateUnavailable }
        _ = try prepare(replacement)
        _ = try PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()
        guard try MomentBlockWithdrawalStore.entries(installationMarker: pending.installationMarker).isEmpty
        else { throw PairingError.stateUnavailable }
        do {
            _ = try MomentBlockWithdrawalStore.entries(installationMarker: UUID().uuidString)
            throw MomentSharingError.invalidPayload
        } catch PairingError.installationChanged { /* another install cannot read the history */ }
    }

    private static func testModerationDualKeyConfiguration() throws {
        func configuration(_ keyID: String?) -> SharingAPIConfiguration {
            SharingAPIConfiguration(
                isEnabled: true,
                isMediaEnabled: true,
                isShareExtensionHandoffEnabled: true,
                isShareExtensionSendEnabled: false,
                isReviewPreviewEnabled: false,
                baseURL: URL(string: "https://sharing.nekonomado.jp")!,
                moderationKeyID: keyID,
                moderationPublicKey: Data(repeating: 0xA5, count: 32),
                supportURL: URL(string: "https://nekonomado.jp/support")!,
                communityStandardsURL: URL(string: "https://nekonomado.jp/community")!,
                privacyURL: URL(string: "https://nekonomado.jp/privacy")!,
                releaseMode: "media-staging"
            )
        }

        guard configuration("moderation-v1").hasOperationalSafetyConfiguration,
              configuration("moderation-v2").hasOperationalSafetyConfiguration,
              configuration("moderation-v2").isMediaAvailable,
              !configuration("moderation-v2").isEncryptedReportAvailable
        else { throw MomentSharingError.stateUnavailable }
        for rejected in [nil, "", "moderation-v3", " moderation-v2", "moderation-v2 "] {
            guard !configuration(rejected).hasOperationalSafetyConfiguration,
                  !configuration(rejected).isMediaAvailable
            else { throw MomentSharingError.stateUnavailable }
        }

        let internalInfo: [String: Any] = [
            "SharingFeatureEnabled": true,
            "SharingMediaEnabled": true,
            "SharingShareExtensionHandoffEnabled": true,
            "SharingShareExtensionSendEnabled": false,
            "SharingReviewPreviewEnabled": false,
            "SharingReleaseMode": "media-staging",
            "SharingAPIBaseURL": "https://neko-window-sharing-staging.nakanishisoya.workers.dev",
            "SharingModerationKeyID": "moderation-v2",
            "SharingModerationPublicKey": "T5C7__1xlc4XmIDr6zTJqMtdhBjPnMD10O3vFK_bYWg",
            "SharingPrivacyURL": "https://nekonomado.jp/privacy",
            "SharingSupportURL": "https://nekonomado.jp/support",
            "SharingCommunityStandardsURL": "https://nekonomado.jp/community",
            "SharingInternalEncryptedReportEnabled": true,
            "SharingInternalEncryptedReportScope": "internal-owner-first-connection",
        ]
        guard SharingAPIConfiguration.from(info: internalInfo).isEncryptedReportAvailable
        else { throw MomentSharingError.stateUnavailable }
        let rejectedValues: [(String, Any?)] = [
            ("SharingInternalEncryptedReportEnabled", nil),
            ("SharingInternalEncryptedReportEnabled", false),
            ("SharingInternalEncryptedReportEnabled", "true"),
            ("SharingInternalEncryptedReportEnabled", NSNumber(value: 1)),
            ("SharingInternalEncryptedReportEnabled", NSNumber(value: 2)),
            ("SharingInternalEncryptedReportScope", nil),
            ("SharingInternalEncryptedReportScope", ""),
            ("SharingInternalEncryptedReportScope", "internal-owner-first-connection "),
            ("SharingInternalEncryptedReportScope", "limited-external-beta"),
            ("SharingReleaseMode", "disabled"),
            ("SharingReleaseMode", "review-preview"),
            ("SharingReleaseMode", "pairing-only"),
            ("SharingAPIBaseURL", "https://sharing.nekonomado.jp"),
            ("SharingFeatureEnabled", false),
            ("SharingMediaEnabled", false),
            ("SharingReviewPreviewEnabled", true),
            ("SharingShareExtensionSendEnabled", true),
            ("SharingModerationKeyID", "moderation-v1"),
            ("SharingModerationPublicKey", nil),
            ("SharingModerationPublicKey", "mN9Gkz6jgfcajurTLGYCgfIqQEsevKeWmMvX4zrqhDo"),
            ("SharingPrivacyURL", nil),
        ]
        for (key, value) in rejectedValues {
            var changed = internalInfo
            changed[key] = value
            guard !SharingAPIConfiguration.from(info: changed).isEncryptedReportAvailable
            else { throw MomentSharingError.stateUnavailable }
        }
    }

    /// Installing a fully-disabled build over a previously paired media build
    /// must revoke the entire local room before any relay client exists. The
    /// fixture includes every user-visible sharing class plus a cleanup marker
    /// left by an interrupted attempt; a second pass proves convergence.
    private static func testDisabledUpgradePurge() async throws {
        let initial = try PairingInstallationGuard.bootstrap()
        _ = try PairingInstallationGuard.resetLocalSharing(
            expectedState: initial.state,
            lifecycleToken: initial.lifecycleToken,
            message: nil
        )
        let bootstrap = try PairingInstallationGuard.bootstrap()
        let lifecycleToken = bootstrap.lifecycleToken
        let unpaired = bootstrap.state
        guard unpaired.phase == .unpaired,
              let root = SharedContainer.containerURL,
              let personalWidgetDirectory = SharedContainer.widgetCacheDirectoryURL
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-001", MomentSharingError.stateUnavailable) }

        let personalSentinels = [
            root.appendingPathComponent(
                ".runtime-disabled-upgrade-photo-scan",
                isDirectory: false
            ),
            root.appendingPathComponent(
                ".runtime-disabled-upgrade-likes",
                isDirectory: false
            ),
            personalWidgetDirectory.appendingPathComponent(
                ".runtime-disabled-upgrade-personal-widget",
                isDirectory: false
            )
        ]
        let personalSentinelData = Data("personal-local-state".utf8)
        try FileManager.default.createDirectory(
            at: personalWidgetDirectory,
            withIntermediateDirectories: true
        )
        for url in personalSentinels {
            try SharingSecureFile.write(personalSentinelData, to: url)
        }
        defer {
            for url in personalSentinels {
                try? FileManager.default.removeItem(at: url)
            }
            try? PairingInstallationGuard
                .resetLocalSharingForDisabledConfiguration()
        }

        let credential = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: true
        )
        let peerCredential = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: false
        )
        let orphanCredential = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: true
        )
        let localMember = PairingMemberIdentity(
            memberID: opaque(0x81),
            participantID: credential.participantIDString,
            agreementPublicKey: try PairingCrypto.agreementPublicKey(for: credential)
                .base64URLEncodedString(),
            signingPublicKey: try PairingCrypto.signingPublicKey(for: credential)
                .base64URLEncodedString()
        )
        let peerMember = PairingMemberIdentity(
            memberID: opaque(0x82),
            participantID: peerCredential.participantIDString,
            agreementPublicKey: try PairingCrypto.agreementPublicKey(for: peerCredential)
                .base64URLEncodedString(),
            signingPublicKey: try PairingCrypto.signingPublicKey(for: peerCredential)
                .base64URLEncodedString()
        )
        let spaceID = opaque(0x83)
        let invitationID = opaque(0x84)
        let enrollmentID = opaque(0x85)
        let transcript = PairingVerificationTranscript(
            spaceID: spaceID,
            invitationID: invitationID,
            enrollmentID: enrollmentID,
            dailyBoundaryMinuteUTC: 240,
            inviter: localMember,
            invitee: peerMember
        )
        let transcriptData = try transcript.canonicalData()
        let transcriptHash = PairingCrypto.sha256(transcriptData)

        var creating = unpaired
        creating.phase = .creatingInvitation
        creating.role = .inviter
        creating.credentialAccount = credential.account
        creating.participantID = credential.participantIDString
        creating.pendingClientRequestID = UUID().uuidString.lowercased()
        creating.pendingOperation = "create"
        creating.lastUpdatedAt = .now
        creating = try PairingStateStore.saveInitialCredentialAndState(
            credential: credential,
            state: creating,
            expected: unpaired,
            lifecycleToken: lifecycleToken
        )
        var paired = creating
        paired.phase = .paired
        paired.spaceID = spaceID
        paired.memberID = localMember.memberID
        paired.invitationID = invitationID
        paired.enrollmentID = enrollmentID
        paired.peerMemberID = peerMember.memberID
        paired.peerParticipantID = peerMember.participantID
        paired.peerAgreementPublicKey = peerMember.agreementPublicKey
        paired.peerSigningPublicKey = peerMember.signingPublicKey
        paired.transcript = transcriptData.base64URLEncodedString()
        paired.transcriptHash = transcriptHash.base64URLEncodedString()
        paired.verificationPhrase = PairingCrypto.verificationPhrase(for: transcriptHash)
        paired.dailyBoundaryMinuteUTC = 240
        paired.pendingClientRequestID = nil
        paired.pendingOperation = nil
        paired.mediaSharingConsentVersion = PairingMediaSharingConsent.currentVersion
        paired.mediaSharingConsentAcceptedAt = .now
        paired.lastUpdatedAt = .now
        paired = try PairingStateStore.save(
            paired,
            expected: creating,
            lifecycleToken: lifecycleToken
        )
        try await testRetainedSentPhotoStorage(
            pairing: paired,
            credential: credential,
            lifecycleToken: lifecycleToken
        )
        // A crash before state publication can leave more than the one account
        // referenced by PairingState. The disabled purge must delete the exact
        // sharing service wholesale, not only the currently bound account.
        try PairingKeychainStore.save(
            orphanCredential,
            lifecycleToken: lifecycleToken
        )

        _ = try PrivateWindowPresentationStore.save(
            displayName: "以前のまど",
            pairing: paired,
            validating: lifecycleToken
        )
        guard let familyWidgetManifestURL = SharedContainer.familyWidgetManifestURL else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-002", MomentSharingError.stateUnavailable)
        }
        guard let windowNameSyncURL = SharedContainer.privateWindowNameSyncStateURL,
              let familyWidgetHistoryURL = SharedContainer.familyWidgetCacheHistoryURL,
              let familyWidgetCacheDirectory = SharedContainer.familyWidgetCacheDirectoryURL
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-003", MomentSharingError.stateUnavailable) }
        try SharingSecureFile.write(
            Data("stale-family-widget".utf8),
            to: familyWidgetManifestURL
        )
        try SharingSecureFile.write(
            Data("stale-window-name-sync".utf8),
            to: windowNameSyncURL
        )
        try SharingSecureFile.write(
            Data("stale-family-history".utf8),
            to: familyWidgetHistoryURL
        )
        try FileManager.default.createDirectory(
            at: familyWidgetCacheDirectory,
            withIntermediateDirectories: true
        )
        let familyWidgetJPEGURL = familyWidgetCacheDirectory.appendingPathComponent(
            "stale-family-widget.jpg",
            isDirectory: false
        )
        try SharingSecureFile.write(
            Data(repeating: 0x93, count: 64),
            to: familyWidgetJPEGURL
        )

        // Availability is not a destructive policy boundary. A pairing-only
        // candidate with a missing/invalid relay URL must fail closed for
        // networking without erasing an already-authorized room.
        let unavailablePairingOnlyConfiguration = SharingAPIConfiguration(
            isEnabled: true,
            isMediaEnabled: false,
            isShareExtensionHandoffEnabled: false,
            isShareExtensionSendEnabled: false,
            isReviewPreviewEnabled: false,
            baseURL: nil,
            moderationKeyID: nil,
            moderationPublicKey: nil,
            supportURL: nil,
            communityStandardsURL: nil,
            releaseMode: "pairing-only"
        )
        guard !unavailablePairingOnlyConfiguration.isAvailable,
              !unavailablePairingOnlyConfiguration.requiresLocalSharingPurge
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-004", MomentSharingError.stateUnavailable) }
        guard (try PairingStateStore.load())?.phase == .paired,
              try PairingKeychainStore.load(
                  account: credential.account,
                  installationMarker: paired.installationMarker
              ) == credential,
              try PairingKeychainStore.load(
                  account: orphanCredential.account,
                  installationMarker: paired.installationMarker
              ) == orphanCredential,
              FileManager.default.fileExists(atPath: familyWidgetManifestURL.path),
              FileManager.default.fileExists(atPath: familyWidgetJPEGURL.path)
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-005", MomentSharingError.stateUnavailable) }

        let reviewPreviewConfiguration = SharingAPIConfiguration(
            isEnabled: false,
            isMediaEnabled: false,
            isShareExtensionHandoffEnabled: false,
            isShareExtensionSendEnabled: false,
            isReviewPreviewEnabled: true,
            baseURL: nil,
            moderationKeyID: nil,
            moderationPublicKey: nil,
            supportURL: nil,
            communityStandardsURL: nil,
            releaseMode: "review-preview"
        )
        guard !reviewPreviewConfiguration.isAvailable,
              !reviewPreviewConfiguration.requiresLocalSharingPurge
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-006", MomentSharingError.stateUnavailable) }
        guard (try PairingStateStore.load())?.phase == .paired,
              try PairingKeychainStore.load(
                  account: credential.account,
                  installationMarker: paired.installationMarker
              ) == credential,
              FileManager.default.fileExists(atPath: familyWidgetManifestURL.path),
              FileManager.default.fileExists(atPath: familyWidgetJPEGURL.path)
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-007", MomentSharingError.stateUnavailable) }

        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let preview = try MomentCanonicalPreviewBuilder.build(image: generatedImage())
        let binding = try MomentShareHandoffStore.makeBindingSHA256(
            installationMarker: paired.installationMarker,
            spaceID: spaceID,
            participantID: credential.participantIDString
        )
        let catalog = try MomentShareHandoffStore.publishAdmissions(
            [MomentShareAdmissionInput(
                bindingSHA256: binding,
                displayName: "以前のまど"
            )],
            validating: lifecycleToken,
            now: base
        )
        guard let admission = catalog.destinations.first else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-008", MomentSharingError.stateUnavailable)
        }
        let pendingCapture = try MomentShareHandoffStore.stageCapture(
            admissionID: admission.id,
            canonicalJPEG: preview.jpeg,
            capturedAt: base,
            pixelWidth: preview.pixelWidth,
            pixelHeight: preview.pixelHeight,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: base,
            now: base.addingTimeInterval(1)
        )

        guard let roomKey = credential.roomKey else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-009", MomentSharingError.stateUnavailable)
        }
        let prepared = try MomentCrypto.prepare(
            canonicalJPEG: preview.jpeg,
            capturedAt: base,
            pixelWidth: preview.pixelWidth,
            pixelHeight: preview.pixelHeight,
            context: MomentRequestContext(
                spaceID: spaceID,
                senderParticipantID: localMember.participantID,
                senderDeviceID: localMember.participantID,
                clientRequestID: UUID(),
                clientMomentID: UUID(),
                kind: .live,
                keyEpoch: 1
            ),
            spaceGenerationKey: roomKey
        )
        let outboxItem = try MomentSharingStateStore.enqueue(
            payload: prepared,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: base,
            validating: lifecycleToken,
            now: base
        )
        guard let ciphertextDirectory = SharedContainer.momentSharingCiphertextDirectoryURL
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-010", MomentSharingError.stateUnavailable) }
        let ciphertextURL = ciphertextDirectory.appendingPathComponent(
            outboxItem.ciphertextFileName,
            isDirectory: false
        )

        let receivedMomentID = opaque(0x86)
        let receivedItem = try MomentInboxItem(
            id: receivedMomentID,
            senderParticipantID: peerMember.participantID,
            kind: .live,
            keyEpoch: 1,
            localJPEGFileName: "\(receivedMomentID).jpg",
            capturedAt: base,
            captureDateIsMissing: false,
            committedAt: base,
            receivedAt: base,
            state: .available,
            accessExpiresAt: base.addingTimeInterval(30 * 24 * 60 * 60)
        ).validated()
        _ = try MomentSharingStateStore.publishReceivedJPEG(
            receivedItem,
            jpeg: preview.jpeg,
            validating: lifecycleToken
        )
        guard let receivedDirectory = SharedContainer.momentSharingReceivedDirectoryURL
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-011", MomentSharingError.stateUnavailable) }
        guard let receivedFileName = receivedItem.localJPEGFileName else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-012", MomentSharingError.stateUnavailable)
        }
        let receivedURL = receivedDirectory.appendingPathComponent(
            receivedFileName,
            isDirectory: false
        )
        let reportCiphertext = Data(repeating: 0x91, count: 128)
        _ = try MomentSharingStateStore.enqueueReport(
            momentID: receivedMomentID,
            reason: .privacy,
            prepared: MomentPreparedReport(
                ciphertext: reportCiphertext,
                ciphertextSHA256: PairingCrypto.sha256(reportCiphertext),
                moderationKeyID: "moderation-v1"
            ),
            reporterConsentAcceptedAt: base,
            validating: lifecycleToken,
            now: base
        )

        let moderationDirectories = [
            "NekoWidgetMomentHandoffModeration",
            "NekoWidgetMomentInboundModeration"
        ].map {
            FileManager.default.temporaryDirectory.appendingPathComponent(
                $0,
                isDirectory: true
            )
        }
        for directory in moderationDirectories {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try Data([0x92]).write(
                to: directory.appendingPathComponent(
                    ".disabled-upgrade-residue",
                    isDirectory: false
                )
            )
        }

        let seededState = try MomentSharingStateStore.load()
        guard (try PairingStateStore.load())?.phase == .paired,
              try PairingKeychainStore.load(
                  account: credential.account,
                  installationMarker: paired.installationMarker
              ) == credential,
              try PairingKeychainStore.load(
                  account: orphanCredential.account,
                  installationMarker: paired.installationMarker
              ) == orphanCredential,
              seededState.inbox.contains(where: { $0.id == receivedMomentID }),
              seededState.outbox.contains(where: { $0.id == outboxItem.id }),
              seededState.reportOutbox.contains(where: { $0.momentID == receivedMomentID }),
              MomentShareHandoffStore.captureExists(pendingCapture),
              FileManager.default.fileExists(atPath: ciphertextURL.path),
              FileManager.default.fileExists(atPath: receivedURL.path),
              FileManager.default.fileExists(atPath: familyWidgetManifestURL.path),
              FileManager.default.fileExists(atPath: windowNameSyncURL.path),
              FileManager.default.fileExists(atPath: familyWidgetHistoryURL.path),
              FileManager.default.fileExists(atPath: familyWidgetJPEGURL.path),
              personalSentinels.allSatisfy({
                  (try? Data(contentsOf: $0)) == personalSentinelData
              })
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-013", MomentSharingError.stateUnavailable) }

        // Model a killed cleanup after its fail-closed marker became durable.
        try SharingLifecycleGate.withExclusive {
            try SharingLifecycleGate.markCleanupRequired()
        }
        let disabledConfiguration = SharingAPIConfiguration(
            // The disabled marker remains authoritative even if an archive was
            // accidentally injected with otherwise-enabled network values.
            isEnabled: true,
            isMediaEnabled: true,
            isShareExtensionHandoffEnabled: true,
            isShareExtensionSendEnabled: false,
            isReviewPreviewEnabled: false,
            baseURL: URL(string: "https://unexpected.invalid")!,
            moderationKeyID: nil,
            moderationPublicKey: nil,
            supportURL: nil,
            communityStandardsURL: nil,
            releaseMode: "disabled"
        )
        guard disabledConfiguration.isAvailable,
              disabledConfiguration.requiresLocalSharingPurge
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-014", MomentSharingError.stateUnavailable) }
        _ = try PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()

        guard let reset = try PairingStateStore.load(),
              reset.phase == .unpaired,
              reset.credentialAccount == nil,
              !SharingLifecycleGate.isCleanupRequired,
              SharedContainer.momentSharingStateURL.map({
                  !FileManager.default.fileExists(atPath: $0.path)
              }) == true,
              SharedContainer.momentShareHandoffDirectoryURL.map({
                  !FileManager.default.fileExists(atPath: $0.path)
              }) == true,
              SharedContainer.privateWindowPresentationURL.map({
                  !FileManager.default.fileExists(atPath: $0.path)
              }) == true,
              SharedContainer.familyWidgetManifestURL.map({
                  !FileManager.default.fileExists(atPath: $0.path)
              }) == true,
              !FileManager.default.fileExists(atPath: windowNameSyncURL.path),
              !FileManager.default.fileExists(atPath: familyWidgetHistoryURL.path),
              !FileManager.default.fileExists(atPath: familyWidgetJPEGURL.path),
              !FileManager.default.fileExists(atPath: ciphertextURL.path),
              !FileManager.default.fileExists(atPath: receivedURL.path),
              moderationDirectories.allSatisfy({
                  !FileManager.default.fileExists(atPath: $0.path)
              }),
              personalSentinels.allSatisfy({
                  (try? Data(contentsOf: $0)) == personalSentinelData
              })
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-015", MomentSharingError.stateUnavailable) }
        for removedCredential in [credential, orphanCredential] {
            do {
                _ = try PairingKeychainStore.load(
                    account: removedCredential.account,
                    installationMarker: paired.installationMarker
                )
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-016", MomentSharingError.stateUnavailable)
            } catch PairingError.malformedCredential {
                // Expected: no bound or orphan room capability survives.
            }
        }

        _ = try PairingInstallationGuard.resetLocalSharingForDisabledConfiguration()
        guard (try PairingStateStore.load())?.phase == .unpaired,
              !SharingLifecycleGate.isCleanupRequired,
              personalSentinels.allSatisfy({
                  (try? Data(contentsOf: $0)) == personalSentinelData
              })
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-017", MomentSharingError.stateUnavailable) }
    }

    /// A report-only transition must be enforced by the shared store itself.
    /// The Share Extension and host app are separate processes, so a UI-only
    /// check would allow older image preparation work to recreate a normal
    /// outbox entry after a peer block/revocation was already persisted.
    private static func testMomentReportOnlyTerminalGate() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }

        let lifecycleToken = try SharingLifecycleGate.issueToken()
        let roomKey = Data(repeating: 0x31, count: 32)
        let firstMomentID = UUID()
        let firstPayload = try MomentCrypto.prepare(
            canonicalJPEG: Data(repeating: 0x42, count: 512),
            capturedAt: nil,
            pixelWidth: 32,
            pixelHeight: 16,
            context: MomentRequestContext(
                spaceID: "space_runtime_fixture",
                senderParticipantID: "member_runtime_fixture",
                senderDeviceID: "member_runtime_fixture",
                clientRequestID: UUID(),
                clientMomentID: firstMomentID,
                kind: .live,
                keyEpoch: 1
            ),
            spaceGenerationKey: roomKey
        )
        let first = try MomentSharingStateStore.enqueue(
            payload: firstPayload,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: Date(timeIntervalSince1970: 1_700_000_000),
            validating: lifecycleToken
        )
        guard let ciphertextDirectory = SharedContainer.momentSharingCiphertextDirectoryURL
        else { throw MomentSharingError.stateUnavailable }
        let firstCiphertext = ciphertextDirectory.appendingPathComponent(
            first.ciphertextFileName,
            isDirectory: false
        )
        guard FileManager.default.fileExists(atPath: firstCiphertext.path) else {
            throw MomentSharingError.stateUnavailable
        }

        let reportOnlyUntil = Date(timeIntervalSince1970: 1_900_000_000)
        try MomentSharingStateStore.enterReportOnlyMode(
            until: reportOnlyUntil,
            validating: lifecycleToken,
            now: reportOnlyUntil.addingTimeInterval(-60)
        )
        let terminal = try MomentSharingStateStore.load()
        guard terminal.reportOnlyUntil == reportOnlyUntil,
              terminal.outbox.isEmpty,
              !FileManager.default.fileExists(atPath: firstCiphertext.path)
        else { throw MomentSharingError.stateUnavailable }

        let secondPayload = try MomentCrypto.prepare(
            canonicalJPEG: Data(repeating: 0x43, count: 512),
            capturedAt: nil,
            pixelWidth: 32,
            pixelHeight: 16,
            context: MomentRequestContext(
                spaceID: "space_runtime_fixture",
                senderParticipantID: "member_runtime_fixture",
                senderDeviceID: "member_runtime_fixture",
                clientRequestID: UUID(),
                clientMomentID: UUID(),
                kind: .live,
                keyEpoch: 1
            ),
            spaceGenerationKey: roomKey
        )
        do {
            _ = try MomentSharingStateStore.enqueue(
                payload: secondPayload,
                senderPolicyVersion: 1,
                senderPolicyAcceptedAt: Date(timeIntervalSince1970: 1_700_000_100),
                validating: lifecycleToken
            )
            throw MomentSharingError.stateUnavailable
        } catch let error as MomentSharingError {
            guard case let .reportOnly(until) = error,
                  until == reportOnlyUntil,
                  try MomentSharingStateStore.load().outbox.isEmpty
            else { throw MomentSharingError.stateUnavailable }
        }

        guard try MomentSharingStateStore.isPersistedStateDefinitelyCorrupt(
            validating: lifecycleToken
        ) == false,
        let stateURL = SharedContainer.momentSharingStateURL else {
            throw MomentSharingError.stateUnavailable
        }
        try SharingSecureFile.write(Data("{".utf8), to: stateURL)
        guard try MomentSharingStateStore.isPersistedStateDefinitelyCorrupt(
            validating: lifecycleToken
        ) else { throw MomentSharingError.stateUnavailable }
    }

    private static func testMomentSavedMemoryBoundary() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }

        let lifecycleToken = try SharingLifecycleGate.issueToken()
        let baseDate = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970)
        )
        let momentID = "moment_saved_memory_fixture"
        let item = try MomentInboxItem(
            id: momentID,
            senderParticipantID: "participant_saved_memory_fixture",
            kind: .live,
            keyEpoch: 1,
            localJPEGFileName: "\(momentID).jpg",
            capturedAt: baseDate,
            captureDateIsMissing: false,
            committedAt: baseDate,
            receivedAt: baseDate,
            state: .available,
            accessExpiresAt: baseDate.addingTimeInterval(30 * 24 * 60 * 60),
            caption: "失効した写真と一緒に消すひとこと"
        ).validated()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        _ = try MomentSharingStateStore.publishReceivedJPEG(
            item,
            jpeg: jpeg,
            validating: lifecycleToken
        )

        let likesBefore = SharedContainer.likesURL.flatMap {
            try? Data(contentsOf: $0)
        }
        try MomentSharingStateStore.setSavedMemory(
            momentID: momentID,
            isSaved: true,
            now: baseDate.addingTimeInterval(1),
            validating: lifecycleToken
        )
        let saved = try MomentSharingStateStore.load()
        let likesAfter = SharedContainer.likesURL.flatMap {
            try? Data(contentsOf: $0)
        }
        guard saved.savedMemories == [
            MomentSavedMemoryRecord(
                momentID: momentID,
                savedAt: baseDate.addingTimeInterval(1)
            )
        ],
        let receivedDirectory = SharedContainer.momentSharingReceivedDirectoryURL,
        try Data(contentsOf: receivedDirectory.appendingPathComponent("\(momentID).jpg"))
            == jpeg,
        likesBefore == likesAfter
        else { throw MomentSharingError.stateUnavailable }

        // A relay acknowledgement can arrive while the user changes this
        // local-only marker. The inbox state transition must not remove it.
        let acknowledgedAt = baseDate.addingTimeInterval(2)
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.inbox.firstIndex(where: { $0.id == momentID })
            else { throw MomentSharingError.stateUnavailable }
            state.inbox[index].state = .acknowledged
            state.inbox[index].acknowledgedAt = acknowledgedAt
        }
        let acknowledged = try MomentSharingStateStore.load()
        guard acknowledged.savedMemories == saved.savedMemories,
              acknowledged.inbox.first(where: { $0.id == momentID })?.state
                == .acknowledged
        else { throw MomentSharingError.stateUnavailable }

        guard try MomentSharingStateStore.savedMemoryState(
            momentID: momentID,
            validating: lifecycleToken
        ) else { throw MomentSharingError.stateUnavailable }
        let removed = try MomentSharingStateStore.toggleSavedMemory(
            momentID: momentID,
            now: baseDate.addingTimeInterval(3),
            validating: lifecycleToken
        )
        guard removed == MomentSavedMemoryMutation(
            previousIsSaved: true,
            isSaved: false
        ),
        !(try MomentSharingStateStore.savedMemoryState(
            momentID: momentID,
            validating: lifecycleToken
        )) else { throw MomentSharingError.stateUnavailable }
        let restored = try MomentSharingStateStore.toggleSavedMemory(
            momentID: momentID,
            now: baseDate.addingTimeInterval(1),
            validating: lifecycleToken
        )
        guard restored == MomentSavedMemoryMutation(
            previousIsSaved: false,
            isSaved: true
        ),
        (try MomentSharingStateStore.load()).savedMemories == saved.savedMemories
        else { throw MomentSharingError.stateUnavailable }

        let blockedMomentID = "moment_saved_then_blocked_fixture"
        let blockedItem = try MomentInboxItem(
            id: blockedMomentID,
            senderParticipantID: item.senderParticipantID,
            kind: item.kind,
            keyEpoch: item.keyEpoch,
            localJPEGFileName: "\(blockedMomentID).jpg",
            capturedAt: baseDate.addingTimeInterval(3),
            captureDateIsMissing: false,
            committedAt: baseDate.addingTimeInterval(3),
            receivedAt: baseDate.addingTimeInterval(3),
            state: .available,
            accessExpiresAt: baseDate.addingTimeInterval(30 * 24 * 60 * 60)
        ).validated()
        _ = try MomentSharingStateStore.publishReceivedJPEG(
            blockedItem,
            jpeg: jpeg,
            validating: lifecycleToken
        )
        try MomentSharingStateStore.setSavedMemory(
            momentID: blockedMomentID,
            isSaved: true,
            now: baseDate.addingTimeInterval(4),
            validating: lifecycleToken
        )
        var blockedCandidate = blockedItem
        blockedCandidate.state = .blocked
        let blockedJPEG = Data([0xFF, 0xD8, 0x00, 0xFF, 0xD9])
        _ = try MomentSharingStateStore.publishReceivedJPEG(
            blockedCandidate,
            jpeg: blockedJPEG,
            validating: lifecycleToken
        )
        let blockedState = try MomentSharingStateStore.load()
        guard blockedState.savedMemories == saved.savedMemories,
              blockedState.inbox.first(where: { $0.id == blockedMomentID })?.state == .blocked,
              try Data(
                contentsOf: receivedDirectory.appendingPathComponent("\(blockedMomentID).jpg")
              ) == blockedJPEG
        else { throw MomentSharingError.stateUnavailable }

        let reportOnlyUntil = baseDate.addingTimeInterval(60 * 60)
        try MomentSharingStateStore.enterReportOnlyMode(
            until: reportOnlyUntil,
            validating: lifecycleToken,
            now: baseDate
        )
        do {
            try MomentSharingStateStore.setSavedMemory(
                momentID: momentID,
                isSaved: false,
                now: baseDate.addingTimeInterval(2),
                validating: lifecycleToken
            )
            throw MomentSharingError.stateUnavailable
        } catch let error as MomentSharingError {
            guard case .reportOnly = error else { throw error }
        }

        let tombstone = try MomentInboxItem(
            id: momentID,
            senderParticipantID: item.senderParticipantID,
            kind: item.kind,
            keyEpoch: item.keyEpoch,
            localJPEGFileName: nil,
            capturedAt: item.capturedAt,
            captureDateIsMissing: item.captureDateIsMissing,
            committedAt: item.committedAt,
            receivedAt: item.receivedAt,
            state: .revoked,
            accessExpiresAt: item.accessExpiresAt
        ).validated()
        try MomentSharingStateStore.revokeInbox(
            tombstone: tombstone,
            validating: lifecycleToken
        )
        let revoked = try MomentSharingStateStore.load()
        guard revoked.savedMemories.isEmpty,
              revoked.inbox.first(where: { $0.id == momentID })?.state == .revoked,
              revoked.inbox.first(where: { $0.id == momentID })?.caption == nil,
              revoked.inbox.first(where: { $0.id == blockedMomentID })?.state == .blocked
        else { throw MomentSharingError.stateUnavailable }

        // Exercise the real 500-item pruning boundary without letting old
        // bookmarks displace safety evidence or the newest visible photo.
        try clearMomentSharingFixture()
        guard let retentionDirectory = SharedContainer.momentSharingReceivedDirectoryURL
        else { throw MomentSharingError.stateUnavailable }
        let retentionNow = baseDate.addingTimeInterval(10_000)
        func retentionItem(
            id: String,
            state: MomentInboxState,
            receivedAt: Date
        ) throws -> MomentInboxItem {
            try MomentInboxItem(
                id: id,
                senderParticipantID: item.senderParticipantID,
                kind: item.kind,
                keyEpoch: item.keyEpoch,
                localJPEGFileName: state == .revoked ? nil : "\(id).jpg",
                capturedAt: receivedAt,
                captureDateIsMissing: false,
                committedAt: receivedAt,
                receivedAt: receivedAt,
                state: state,
                accessExpiresAt: receivedAt.addingTimeInterval(30 * 24 * 60 * 60)
            ).validated()
        }

        let newestVisible = try retentionItem(
            id: "retention_newest_visible",
            state: .available,
            receivedAt: retentionNow.addingTimeInterval(-2)
        )
        let blockedEvidence = try retentionItem(
            id: "retention_blocked_evidence",
            state: .blocked,
            receivedAt: retentionNow.addingTimeInterval(-1)
        )
        let revocationTombstone = try retentionItem(
            id: "retention_revocation_tombstone",
            state: .revoked,
            receivedAt: retentionNow
        )
        let ordinaryVisible = try retentionItem(
            id: "retention_ordinary_visible",
            state: .available,
            receivedAt: retentionNow.addingTimeInterval(-2_000)
        )
        var retentionItems = [
            newestVisible,
            blockedEvidence,
            revocationTombstone,
            ordinaryVisible
        ]
        var retentionBookmarks: [MomentSavedMemoryRecord] = []
        for index in 0..<499 {
            let receivedAt = retentionNow.addingTimeInterval(-1_000 - Double(index))
            let savedItem = try retentionItem(
                id: String(format: "retention_saved_%03d", index),
                state: .available,
                receivedAt: receivedAt
            )
            retentionItems.append(savedItem)
            retentionBookmarks.append(
                MomentSavedMemoryRecord(
                    momentID: savedItem.id,
                    savedAt: receivedAt.addingTimeInterval(1)
                )
            )
        }
        for retentionItem in retentionItems {
            if let fileName = retentionItem.localJPEGFileName {
                try SharingSecureFile.write(
                    jpeg,
                    to: retentionDirectory.appendingPathComponent(fileName)
                )
            }
        }
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            state.inbox = retentionItems
            state.savedMemories = retentionBookmarks
        }
        try MomentSharingStateStore.pruneLocalHistory(now: retentionNow)
        let capped = try MomentSharingStateStore.load()
        guard capped.inbox.count == MomentSharingStateStore.maximumLocalHistoryCount,
              capped.savedMemories.count == 497,
              capped.inbox.contains(where: { $0.id == newestVisible.id }),
              capped.inbox.contains(where: { $0.id == blockedEvidence.id }),
              capped.inbox.contains(where: { $0.id == revocationTombstone.id }),
              !capped.inbox.contains(where: { $0.id == ordinaryVisible.id })
        else { throw MomentSharingError.stateUnavailable }

        try MomentSharingStateStore.pruneLocalHistory(
            now: retentionNow.addingTimeInterval(90 * 24 * 60 * 60 + 1)
        )
        let expired = try MomentSharingStateStore.load()
        let remainingJPEGs = try FileManager.default.contentsOfDirectory(
            at: retentionDirectory,
            includingPropertiesForKeys: nil
        )
        guard expired.inbox.isEmpty,
              expired.savedMemories.isEmpty,
              remainingJPEGs.isEmpty
        else { throw MomentSharingError.stateUnavailable }
    }

    private static func testMomentImportedMemoryBoundary() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }

        let lifecycleToken = try SharingLifecycleGate.issueToken()
        let baseDate = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970)
        )
        let momentID = "moment_imported_memory_fixture"
        let item = try MomentInboxItem(
            id: momentID,
            senderParticipantID: "participant_imported_memory_fixture",
            kind: .live,
            keyEpoch: 1,
            localJPEGFileName: "\(momentID).jpg",
            capturedAt: baseDate,
            captureDateIsMissing: false,
            committedAt: baseDate,
            receivedAt: baseDate,
            state: .available,
            accessExpiresAt: baseDate.addingTimeInterval(30 * 24 * 60 * 60)
        ).validated()
        _ = try MomentSharingStateStore.publishReceivedJPEG(
            item,
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            validating: lifecycleToken
        )
        try MomentSharingStateStore.setSavedMemory(
            momentID: momentID,
            isSaved: true,
            now: baseDate,
            validating: lifecycleToken
        )

        let preparation = try MomentSharingStateStore.prepareMemoryImport(
            momentID: momentID,
            now: baseDate.addingTimeInterval(1),
            validating: lifecycleToken
        )
        guard !preparation.wasAlreadyPending else {
            throw MomentSharingError.stateUnavailable
        }
        let retriedPreparation = try MomentSharingStateStore.prepareMemoryImport(
            momentID: momentID,
            now: baseDate.addingTimeInterval(2),
            validating: lifecycleToken
        )
        guard retriedPreparation.wasAlreadyPending,
              retriedPreparation.record == preparation.record
        else { throw MomentSharingError.stateUnavailable }

        let localIdentifier = "photos-imported-memory-fixture/L0/001"
        try MomentSharingStateStore.completeMemoryImport(
            momentID: momentID,
            importToken: preparation.record.importToken,
            photoLocalIdentifier: localIdentifier,
            importedAt: baseDate.addingTimeInterval(3),
            validating: lifecycleToken
        )
        // Retrying the exact completion is idempotent and must not create a
        // second mapping. A different Photos identifier for the same moment
        // fails closed so a caller cannot silently lose duplicate evidence.
        try MomentSharingStateStore.completeMemoryImport(
            momentID: momentID,
            importToken: preparation.record.importToken,
            photoLocalIdentifier: localIdentifier,
            importedAt: baseDate.addingTimeInterval(4),
            validating: lifecycleToken
        )
        let imported = try MomentSharingStateStore.load()
        guard imported.importedMemories == [
            MomentImportedMemoryRecord(
                momentID: momentID,
                photoLocalIdentifier: localIdentifier,
                importedAt: baseDate.addingTimeInterval(3)
            )
        ], imported.savedMemories.isEmpty,
        imported.pendingMemoryImports.isEmpty,
        try MomentSharingStateStore.importedMemoryRecord(
            momentID: momentID,
            validating: lifecycleToken
        ) == imported.importedMemories.first
        else { throw MomentSharingError.stateUnavailable }

        do {
            try MomentSharingStateStore.completeMemoryImport(
                momentID: momentID,
                importToken: preparation.record.importToken,
                photoLocalIdentifier: "photos-imported-memory-fixture/L0/duplicate",
                importedAt: baseDate.addingTimeInterval(5),
                validating: lifecycleToken
            )
            throw MomentSharingError.stateUnavailable
        } catch let error as MomentSharingError {
            guard case .stateUnavailable = error else { throw error }
        }

        var revoked = item
        revoked.state = .revoked
        revoked.localJPEGFileName = nil
        try MomentSharingStateStore.revokeInbox(
            tombstone: try revoked.validated(),
            validating: lifecycleToken
        )
        let revokedState = try MomentSharingStateStore.load()
        guard revokedState.importedMemories.isEmpty,
              revokedState.pendingMemoryImports.isEmpty else {
            throw MomentSharingError.stateUnavailable
        }
    }

    private static func testMomentSentDeliveryReceiptBoundary() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .started
        )

        let lifecycleToken = try SharingLifecycleGate.issueToken()
        guard let fixtureJPEG = generatedImage(
            size: CGSize(width: 640, height: 480)
        ).jpegData(compressionQuality: 0.92) else {
            throw MomentSharingError.stateUnavailable
        }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .sourceGenerated
        )
        let privateMarker = Data("Exif\u{0}\u{0}sent-history-private-fixture".utf8)
        let privateMarkerLength = privateMarker.count + 2
        var privateJPEG = Data([0xff, 0xd8, 0xff, 0xe1])
        privateJPEG.append(UInt8((privateMarkerLength >> 8) & 0xff))
        privateJPEG.append(UInt8(privateMarkerLength & 0xff))
        privateJPEG.append(privateMarker)
        privateJPEG.append(fixtureJPEG.dropFirst(2))
        guard privateJPEG.range(of: privateMarker) != nil,
              let historyThumbnail = Self.retainedPhotoThumbnail(
                from: privateJPEG
              ),
              historyThumbnail.count <= MomentOutboxItem.maximumLocalThumbnailBytes,
              historyThumbnail.starts(with: [UInt8(0xff), 0xd8, 0xff]),
              historyThumbnail.suffix(2).elementsEqual([UInt8(0xff), 0xd9]),
              historyThumbnail.range(of: privateMarker) == nil
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .thumbnailGenerated
        )
        let createdAt = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970)
        )
        let committedAt = createdAt.addingTimeInterval(1)
        let clientMomentID = UUID()
        let context = MomentRequestContext(
            spaceID: "space_sent_receipt_fixture",
            senderParticipantID: "member_sent_receipt_fixture",
            senderDeviceID: "device_sent_receipt_fixture",
            clientRequestID: UUID(),
            clientMomentID: clientMomentID,
            kind: .live,
            keyEpoch: 1
        )
        let committed = try MomentOutboxItem(
            id: clientMomentID,
            context: context,
            phase: .committed,
            ciphertextFileName: "\(clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x42, count: 32),
            moderationVersion: MomentSharingProtocol.moderationVersion,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: createdAt,
            serverMomentID: "moment_sent_receipt_fixture",
            attemptCount: 1,
            commitStartedAt: createdAt,
            committedAt: committedAt,
            unreceivedExpiresAt: committedAt.addingTimeInterval(30 * 24 * 60 * 60),
            recipientCount: 1,
            createdAt: createdAt,
            updatedAt: committedAt
        ).validated()

        // Recreate the short-lived Build 92 inline state and verify that load
        // moves it to a protected file, then rewrites JSON without image bytes.
        var legacyState = MomentSharingState.empty
        legacyState.outbox = [committed]
        let stateEncoder = JSONEncoder()
        stateEncoder.dateEncodingStrategy = .iso8601
        stateEncoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encodedState = try stateEncoder.encode(legacyState)
        guard var legacyStateJSON = try JSONSerialization.jsonObject(
            with: encodedState
        ) as? [String: Any],
        var legacyOutbox = legacyStateJSON["outbox"] as? [[String: Any]],
        legacyOutbox.count == 1,
        let stateURL = SharedContainer.momentSharingStateURL
        else { throw MomentSharingError.stateUnavailable }
        legacyOutbox[0]["localThumbnailJPEG"] = historyThumbnail.base64EncodedString()
        legacyStateJSON["outbox"] = legacyOutbox
        try SharingSecureFile.write(
            try JSONSerialization.data(withJSONObject: legacyStateJSON),
            to: stateURL
        )
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .legacyStateWritten
        )
        let migratedState = try MomentSharingStateStore.load()
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedStateLoaded
        )
        guard let migrated = migratedState.outbox.first,
              migrated.legacyInlineLocalThumbnailJPEG == nil,
              migrated.localThumbnailFileName
                == MomentOutboxItem.localThumbnailFileName(for: clientMomentID)
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedFieldsValidated
        )
        guard MomentSharingStateStore.readLocalThumbnail(for: migrated)
                == historyThumbnail
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedThumbnailReadable
        )
        guard let thumbnailDirectory =
                SharedContainer.momentSharingSentThumbnailDirectoryURL,
              let thumbnailFileName = migrated.localThumbnailFileName,
              FileManager.default.fileExists(
                atPath: thumbnailDirectory.appendingPathComponent(
                    thumbnailFileName
                ).path
              )
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedLocationValidated
        )
        guard SharingSecureFile.hasRequiredProtectionAndBackupExclusion(
                thumbnailDirectory.appendingPathComponent(thumbnailFileName)
              )
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedProtectionValidated
        )
        guard let rewrittenJSON = try JSONSerialization.jsonObject(
                with: Data(contentsOf: stateURL)
              ) as? [String: Any],
              let rewrittenOutbox = rewrittenJSON["outbox"] as? [[String: Any]],
              rewrittenOutbox.first?["localThumbnailJPEG"] == nil,
              rewrittenOutbox.first?["localThumbnailFileName"] as? String
                == thumbnailFileName
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedJSONValidated
        )
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .migratedStateValidated
        )
        var traversal = migrated
        traversal.localThumbnailFileName = "../private.jpg"
        do {
            _ = try traversal.validated()
            throw MomentSharingError.stateUnavailable
        } catch MomentSharingError.stateUnavailable {
            // Exact UUID-derived basenames reject traversal and substitution.
        }

        guard !(try MomentSharingStateStore.markRecipientDeliveryConfirmed(
            serverMomentID: "moment_unrelated_fixture",
            clientMomentID: clientMomentID,
            observedAt: committedAt.addingTimeInterval(2),
            validating: lifecycleToken
        )), (try MomentSharingStateStore.load().outbox[0])
            .recipientDeliveryConfirmedAt == nil
        else { throw MomentSharingError.stateUnavailable }

        let firstObservation = committedAt.addingTimeInterval(3)
        guard try MomentSharingStateStore.markRecipientDeliveryConfirmed(
            serverMomentID: "moment_sent_receipt_fixture",
            clientMomentID: clientMomentID,
            observedAt: firstObservation,
            validating: lifecycleToken
        ) else { throw MomentSharingError.stateUnavailable }
        let confirmed = try MomentSharingStateStore.load().outbox[0]
        guard confirmed.recipientDeliveryConfirmedAt == firstObservation,
              confirmed.updatedAt == firstObservation,
              MomentSharingStateStore.readLocalThumbnail(for: confirmed)
                == historyThumbnail,
              !(try MomentSharingStateStore.markRecipientDeliveryConfirmed(
                serverMomentID: "moment_sent_receipt_fixture",
                clientMomentID: clientMomentID,
                observedAt: firstObservation.addingTimeInterval(30),
                validating: lifecycleToken
              )),
              (try MomentSharingStateStore.load().outbox[0])
                .recipientDeliveryConfirmedAt == firstObservation
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .deliveryConfirmed
        )

        // An optional corrupt Build-92 preview must be dropped without making
        // the otherwise valid sharing ledger unavailable.
        guard var invalidLegacyJSON = try JSONSerialization.jsonObject(
            with: Data(contentsOf: stateURL)
        ) as? [String: Any],
        var invalidLegacyOutbox = invalidLegacyJSON["outbox"] as? [[String: Any]],
        invalidLegacyOutbox.count == 1
        else { throw MomentSharingError.stateUnavailable }
        invalidLegacyOutbox[0].removeValue(forKey: "localThumbnailFileName")
        invalidLegacyOutbox[0]["localThumbnailJPEG"] = Data([
            0xff, 0xd8, 0xff, 0xd9
        ]).base64EncodedString()
        invalidLegacyJSON["outbox"] = invalidLegacyOutbox
        try SharingSecureFile.write(
            try JSONSerialization.data(withJSONObject: invalidLegacyJSON),
            to: stateURL
        )
        let recoveredWithoutPreview = try MomentSharingStateStore.load()
        guard recoveredWithoutPreview.outbox.count == 1,
              recoveredWithoutPreview.outbox[0].id == clientMomentID,
              recoveredWithoutPreview.outbox[0].localThumbnailFileName == nil,
              recoveredWithoutPreview.outbox[0].legacyInlineLocalThumbnailJPEG == nil
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .invalidMigrationRecovered
        )
        writeThumbnailProgress(
            caseID: .sentDeliveryReceipt,
            phase: .completed
        )
    }

    private static func testMomentPawReactionBoundary() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }

        let lifecycleToken = try SharingLifecycleGate.issueToken()
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let incomingID = "moment_paw_incoming_fixture"
        let incoming = try MomentInboxItem(
            id: incomingID,
            senderParticipantID: "participant_paw_sender_fixture",
            kind: .live,
            keyEpoch: 1,
            localJPEGFileName: "\(incomingID).jpg",
            capturedAt: nil,
            captureDateIsMissing: true,
            committedAt: now,
            receivedAt: now,
            state: .available,
            accessExpiresAt: now.addingTimeInterval(7 * 24 * 60 * 60)
        ).validated()
        _ = try MomentSharingStateStore.publishReceivedJPEG(
            incoming,
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            validating: lifecycleToken
        )
        let queued = try MomentSharingStateStore.queuePaw(
            momentID: incomingID,
            now: now.addingTimeInterval(1),
            validating: lifecycleToken
        )
        let duplicate = try MomentSharingStateStore.queuePaw(
            momentID: incomingID,
            now: now.addingTimeInterval(2),
            validating: lifecycleToken
        )
        guard queued == duplicate,
              (try MomentSharingStateStore.load()).savedMemories.isEmpty
        else { throw MomentSharingError.stateUnavailable }
        var expiredPawWasRejected = false
        do {
            _ = try MomentSharingStateStore.queuePaw(
                momentID: incomingID,
                now: incoming.accessExpiresAt.addingTimeInterval(1),
                validating: lifecycleToken
            )
        } catch MomentSharingError.stateUnavailable {
            // Expected: history may remain visible after relay reaction access
            // expires, but it must not create an outbox item that cannot send.
            expiredPawWasRejected = true
        }
        guard expiredPawWasRejected else { throw MomentSharingError.stateUnavailable }
        try MomentSharingStateStore.markPawCommitting(
            clientRequestID: queued.clientRequestID,
            now: now.addingTimeInterval(2),
            validating: lifecycleToken
        )
        try MomentSharingStateStore.discardRejectedPaw(
            clientRequestID: queued.clientRequestID,
            validating: lifecycleToken
        )
        guard (try MomentSharingStateStore.load()).pawOutbox.isEmpty
        else { throw MomentSharingError.stateUnavailable }
        let retry = try MomentSharingStateStore.queuePaw(
            momentID: incomingID,
            now: now.addingTimeInterval(2),
            validating: lifecycleToken
        )
        try MomentSharingStateStore.markPawCommitting(
            clientRequestID: retry.clientRequestID,
            now: now.addingTimeInterval(2),
            validating: lifecycleToken
        )
        try MomentSharingStateStore.markPawSent(
            clientRequestID: retry.clientRequestID,
            momentID: incomingID,
            reactionID: "reaction_paw_fixture",
            now: now.addingTimeInterval(3),
            validating: lifecycleToken
        )
        guard (try MomentSharingStateStore.load()).pawOutbox.first?.phase == .sent
        else { throw MomentSharingError.stateUnavailable }

        let tombstone = try MomentInboxItem(
            id: incoming.id,
            senderParticipantID: incoming.senderParticipantID,
            kind: incoming.kind,
            keyEpoch: incoming.keyEpoch,
            localJPEGFileName: nil,
            capturedAt: incoming.capturedAt,
            captureDateIsMissing: incoming.captureDateIsMissing,
            committedAt: incoming.committedAt,
            receivedAt: incoming.receivedAt,
            state: .revoked,
            accessExpiresAt: incoming.accessExpiresAt
        ).validated()
        try MomentSharingStateStore.revokeInbox(
            tombstone: tombstone,
            validating: lifecycleToken
        )
        guard (try MomentSharingStateStore.load()).pawOutbox.isEmpty
        else { throw MomentSharingError.stateUnavailable }

        try clearMomentSharingFixture()
        let clientMomentID = UUID()
        let context = MomentRequestContext(
            spaceID: "space_paw_receipt_fixture",
            senderParticipantID: "member_paw_receipt_fixture",
            senderDeviceID: "device_paw_receipt_fixture",
            clientRequestID: UUID(),
            clientMomentID: clientMomentID,
            kind: .live,
            keyEpoch: 1
        )
        let committed = try MomentOutboxItem(
            id: clientMomentID,
            context: context,
            phase: .committed,
            ciphertextFileName: "\(clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x52, count: 32),
            moderationVersion: MomentSharingProtocol.moderationVersion,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: now,
            serverMomentID: "moment_paw_receipt_fixture",
            attemptCount: 1,
            commitStartedAt: now,
            committedAt: now.addingTimeInterval(1),
            unreceivedExpiresAt: now.addingTimeInterval(30 * 24 * 60 * 60),
            recipientCount: 1,
            createdAt: now,
            updatedAt: now.addingTimeInterval(1)
        ).validated()
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            state.outbox.append(committed)
        }
        guard try MomentSharingStateStore.recordReceivedPaw(
            reactionID: "reaction_paw_received_fixture",
            momentID: "moment_paw_receipt_fixture",
            observedAt: now.addingTimeInterval(4),
            validating: lifecycleToken
        ),
        !(try MomentSharingStateStore.recordReceivedPaw(
            reactionID: "reaction_paw_received_fixture",
            momentID: "moment_paw_receipt_fixture",
            observedAt: now.addingTimeInterval(5),
            validating: lifecycleToken
        )),
        try MomentSharingStateStore.advanceReactionCursor(
            expected: nil,
            next: "reaction_cursor_fixture",
            validating: lifecycleToken
        ),
        (try MomentSharingStateStore.load()).receivedPaws.count == 1
        else { throw MomentSharingError.stateUnavailable }

        try MomentSharingStateStore.enterReportOnlyMode(
            until: now.addingTimeInterval(60 * 60),
            validating: lifecycleToken,
            now: now
        )
        let reportOnly = try MomentSharingStateStore.load()
        guard reportOnly.pawOutbox.isEmpty,
              reportOnly.receivedPaws.isEmpty,
              reportOnly.reactionCursor == nil
        else { throw MomentSharingError.stateUnavailable }
    }




    private static func testMomentInboundModerationRetryPolicy() throws {
        guard try MomentInboundModerationPolicy.inboxState(after: nil) == .available,
              try MomentInboundModerationPolicy.inboxState(
                  after: .sensitiveContent
              ) == .blocked
        else { throw MomentSharingError.stateUnavailable }

        for expected in [
            MomentSharingError.moderationDisabled,
            MomentSharingError.moderationUnavailable
        ] {
            do {
                _ = try MomentInboundModerationPolicy.inboxState(after: expected)
                throw MomentSharingError.stateUnavailable
            } catch let received as MomentSharingError {
                guard received == expected else {
                    throw MomentSharingError.stateUnavailable
                }
            }
        }

        do {
            _ = try MomentInboundModerationPolicy.inboxState(
                after: .invalidPayload
            )
            throw MomentSharingError.stateUnavailable
        } catch let received as MomentSharingError {
            guard received == .moderationUnavailable else {
                throw MomentSharingError.stateUnavailable
            }
        }
    }

    /// Keep production cache/decoder checks independent of the retired relay.
    private static func testRetainedWidgetPublication() async throws {
        var operationID: StaticString = "RWP-OP-001"
        do {
            operationID = "RWP-OP-001"
            try clearMomentSharingFixture()
            defer { try? clearMomentSharingFixture() }
            operationID = "RWP-OP-002"
            let lifecycleToken = try SharingLifecycleGate.issueToken()
            operationID = "RWP-OP-003"
            let preview = try MomentCanonicalPreviewBuilder.build(
                image: widgetPortraitReviewImageIfRequested() ?? generatedImage()
            )
            let anchor = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            let momentID = "retained_widget_fixture"
            operationID = "RWP-OP-004"
            let receivedPhoto = try MomentInboxItem(
                id: momentID, senderParticipantID: "retained_widget_sender",
                kind: .live, keyEpoch: 1, localJPEGFileName: "\(momentID).jpg",
                capturedAt: anchor, captureDateIsMissing: false,
                committedAt: anchor, receivedAt: anchor, state: .available,
                accessExpiresAt: anchor.addingTimeInterval(86_400),
                caption: "受信した写真のひとこと"
            ).validated()
            operationID = "RWP-OP-005"
            let publishedReceivedPhoto = try MomentSharingStateStore.publishReceivedJPEG(
                receivedPhoto, jpeg: preview.jpeg, validating: lifecycleToken)
            // Follow the retained synthetic receipt into the production cache.
            // A reused JPEG must still refresh optional text, including its removal.
            guard publishedReceivedPhoto == receivedPhoto else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-ACK-001", MomentSharingError.stateUnavailable)
            }
            // Follow the retained inbox acknowledgement transition, after the
            // available JPEG has been published through its guarded entry point.
            operationID = "RWP-OP-028"
            _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
                guard let index = state.inbox.firstIndex(where: { $0.id == momentID }),
                      state.inbox[index] == receivedPhoto else {
                    throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-ACK-002", MomentSharingError.stateUnavailable)
                }
                state.inbox[index].state = .acknowledged
                state.inbox[index].acknowledgedAt = anchor
            }
            operationID = "RWP-OP-029"
            let acknowledgedState = try MomentSharingStateStore.load()
            var expectedAcknowledgedPhoto = receivedPhoto
            expectedAcknowledgedPhoto.state = .acknowledged
            expectedAcknowledgedPhoto.acknowledgedAt = anchor
            guard let widgetPhoto = acknowledgedState.inbox.first(where: { $0.id == momentID }),
                  widgetPhoto == expectedAcknowledgedPhoto else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-ACK-003", MomentSharingError.stateUnavailable)
            }
            let widgetBuilder = WidgetCacheBuilder()
            let widgetFreshUntil = widgetPhoto.receivedAt.addingTimeInterval(3_600)
            operationID = "RWP-OP-006"
            let captionedWidget = try await widgetBuilder.buildFamilyWindow(
                from: widgetPhoto, freshUntil: widgetFreshUntil,
                windowDisplayName: "受信テストのまど", validating: lifecycleToken
            )
            guard let widgetManifestURL = SharedContainer.familyWidgetManifestURL,
                  let widgetCacheURL = SharedContainer.familyWidgetCacheDirectoryURL,
                  let publishedPhoto = captionedWidget.item,
                  publishedPhoto.momentID == widgetPhoto.id,
                  publishedPhoto.caption == widgetPhoto.caption
            else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-001", MomentSharingError.stateUnavailable) }
            operationID = "RWP-OP-007"
            try exportWidgetPortraitReviewIfRequested(
                filenames: publishedPhoto.cacheFilenames,
                cacheDirectory: widgetCacheURL
            )
            let widgetJPEGURL = widgetCacheURL.appendingPathComponent(publishedPhoto.cacheFilenames.small)
            operationID = "RWP-OP-008"
            let firstWidgetBytes = try Data(contentsOf: widgetJPEGURL)
            // Model an old app/extension handoff with no caption in the cache.
            var oldWidget = captionedWidget
            oldWidget.item?.caption = nil
            operationID = "RWP-OP-009"
            try AtomicJSON.write(oldWidget, to: widgetManifestURL)
            operationID = "RWP-OP-010"
            let repairedWidget = try await widgetBuilder.buildFamilyWindow(
                from: widgetPhoto, freshUntil: widgetFreshUntil,
                windowDisplayName: "受信テストのまど", validating: lifecycleToken
            )
            operationID = "RWP-OP-011"
            guard repairedWidget.item == captionedWidget.item,
                  try Data(contentsOf: widgetJPEGURL) == firstWidgetBytes
            else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-002", MomentSharingError.stateUnavailable) }
            operationID = "RWP-OP-012"
            _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
                state.inbox[0].caption = nil
            }
            // Pass the older snapshot deliberately: publication must use current
            // lifecycle-locked state, never the stale caller's caption.
            operationID = "RWP-OP-013"
            let photoOnlyWidget = try await widgetBuilder.buildFamilyWindow(
                from: widgetPhoto, freshUntil: widgetFreshUntil,
                windowDisplayName: "受信テストのまど", validating: lifecycleToken
            )
            operationID = "RWP-OP-014"
            guard photoOnlyWidget.item?.caption == nil,
                  photoOnlyWidget.item?.sourceDigest == publishedPhoto.sourceDigest,
                  try Data(contentsOf: widgetJPEGURL) == firstWidgetBytes
            else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-003", MomentSharingError.stateUnavailable) }
            operationID = "RWP-OP-015"
            _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
                state.inbox[0].caption = widgetPhoto.caption
            }


            guard let receivedDirectory = SharedContainer.momentSharingReceivedDirectoryURL else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-004", MomentSharingError.stateUnavailable)
            }
            let receivedURL = receivedDirectory.appendingPathComponent("\(momentID).jpg")
            operationID = "RWP-OP-016"
            try MomentSharingStateStore.setSavedMemory(momentID: momentID, isSaved: true,
                validating: lifecycleToken)
            operationID = "RWP-OP-017"
            let beforeHide = try MomentSharingStateStore.load()
            let widgetWindowID = PrivateWindowCatalogStore.activeEntry()?.localWindowID
            let widgetSourceID = widgetWindowID.map { WidgetPhotoSource.familyWindowIDPrefix + $0 }
                ?? WidgetPhotoSource.familyWindowID
            for (revision, hidden, remainsHidden) in [(1, true, true), (0, false, true), (2, false, false)] {
                operationID = "RWP-OP-018"
                _ = try MomentSharingStateStore.applyModeration(momentID: momentID,
                    status: .init(revision: revision, hidden: hidden), committedAt: anchor,
                    validating: lifecycleToken)
                operationID = "RWP-OP-019"
                let state = try MomentSharingStateStore.load()
                operationID = "RWP-OP-020"
                guard state.isModerationHidden(momentID) == remainsHidden,
                      state.inbox == beforeHide.inbox, state.savedMemories == beforeHide.savedMemories,
                      try Data(contentsOf: receivedURL) == preview.jpeg,
                      MomentSharingStateStore.isLocalSharedImageVisible(at: receivedURL) == !remainsHidden,
                      MomentSharingStateStore.isFamilyWidgetCacheVisible(filename: publishedPhoto.cacheFilenames.small,
                        localWindowID: nil) == !remainsHidden
                else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-005", MomentSharingError.stateUnavailable) }
                if remainsHidden {
                    guard WidgetManifestReader.familyItem(for: .small, localWindowID: widgetWindowID) == nil,
                          WidgetCacheImageLoader.image(cacheFilename: publishedPhoto.cacheFilenames.small,
                            photoSourceIdentifier: widgetSourceID, maximumPixelSize: 400) == nil
                    else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-006", MomentSharingError.stateUnavailable) }
                }
                operationID = "RWP-OP-021"
                let publication = try await widgetBuilder.buildFamilyWindow(from: widgetPhoto,
                    freshUntil: widgetFreshUntil, windowDisplayName: "受信テストのまど", validating: lifecycleToken)
                guard (publication.item == nil) == remainsHidden,
                      (WidgetManifestReader.familyItem(for: .small, localWindowID: widgetWindowID) == nil) == remainsHidden,
                      (WidgetCacheImageLoader.image(cacheFilename: publishedPhoto.cacheFilenames.small,
                        photoSourceIdentifier: widgetSourceID, maximumPixelSize: 400) == nil) == remainsHidden
                else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-007", MomentSharingError.stateUnavailable) }
                if remainsHidden {
                    do {
                        operationID = "RWP-OP-022"
                        _ = try MomentSharingStateStore.photoLibraryCopyPayload(momentID: momentID,
                            validating: lifecycleToken)
                        throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-008", DailySharingError.stateUnavailable)
                    } catch MomentSharingError.stateUnavailable {}
                }
            }
            operationID = "RWP-OP-023"
            _ = try MomentSharingStateStore.queuePaw(momentID: momentID, now: .now, validating: lifecycleToken)
            operationID = "RWP-OP-024"
            try MomentSharingStateStore.deleteInbox(momentID: momentID, validating: lifecycleToken)
            operationID = "RWP-OP-025"
            _ = try MomentSharingStateStore.applyModeration(momentID: momentID,
                status: .init(revision: 3, hidden: false), committedAt: anchor, validating: lifecycleToken)
            operationID = "RWP-OP-026"
            let deleted = try MomentSharingStateStore.load()
            guard deleted.inbox.count == 1, deleted.inbox[0].state == .revoked,
                  deleted.inbox[0].localJPEGFileName == nil, deleted.inbox[0].caption == nil,
                  deleted.savedMemories.isEmpty, deleted.pawOutbox.isEmpty,
                  !FileManager.default.fileExists(atPath: receivedURL.path)
            else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-009", MomentSharingError.stateUnavailable) }
            operationID = "RWP-OP-027"
            let removed = try await widgetBuilder.buildFamilyWindow(from: widgetPhoto,
                freshUntil: widgetFreshUntil, windowDisplayName: "受信テストのまど", validating: lifecycleToken)
            guard removed.item == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("RWP-010", MomentSharingError.stateUnavailable) }
        } catch {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure(operationID, error)
        }
    }

    /// The disposable Simulator may opt into one repository-owned portrait for
    /// Gallery review. Its fixed hash excludes arbitrary Photos or user files;
    /// ordinary runtime tests continue to use the generated image below.
    private static func widgetPortraitReviewImageIfRequested() throws -> UIImage? {
        guard CommandLine.arguments.contains(launchArgument),
              CommandLine.arguments.contains(widgetPortraitReviewArgument)
        else { return nil }
#if targetEnvironment(simulator)
        let sourceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sharing-widget-review-source.png", isDirectory: false)
        let data = try Data(contentsOf: sourceURL)
        let hash = PairingCrypto.sha256(data)
            .map { String(format: "%02x", $0) }.joined()
        guard hash == "bd5a348e5e6df1b32837c51ab0357505119ea564d13ac4afefe3803b1b8dfbf8",
              let image = UIImage(data: data),
              image.imageOrientation == .up,
              image.cgImage?.width == 1_024,
              image.cgImage?.height == 1_536
        else { throw MomentSharingError.invalidPayload }
        return image
#else
        throw MomentSharingError.stateUnavailable
#endif
    }

    /// Preserve the actual production JPEGs before the receipt/purge test
    /// removes its App Group cache. Only the fixed public portrait may export;
    /// no catalog, account, keys, paths, or arbitrary image data are exported.
    private static func exportWidgetPortraitReviewIfRequested(
        filenames: WidgetCacheFilenames,
        cacheDirectory: URL
    ) throws {
        guard try widgetPortraitReviewImageIfRequested() != nil else { return }
        for variant in WidgetImageVariant.allCases {
            let fileURL = cacheDirectory.appendingPathComponent(
                filenames.filename(for: variant), isDirectory: false
            )
            let data = try Data(contentsOf: fileURL)
            guard data.starts(with: [0xff, 0xd8]),
                  data.count <= variant.maximumJPEGByteCount,
                  let image = UIImage(data: data)?.cgImage,
                  image.width == variant.pixelWidth,
                  image.height == variant.pixelHeight
            else { throw MomentSharingError.invalidPayload }
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "sharing-widget-review-\(variant.rawValue).jpg", isDirectory: false
                )
            try data.write(to: outputURL, options: .atomic)
        }
    }


    private static func verifyLegacyRejectionRecheck(
        item: MomentOutboxItem,
        lifecycleToken: SharingLifecycleGate.Token
    ) throws {
        guard item.hasCurrentRetryClassification else {
            throw MomentSharingError.stateUnavailable
        }
        guard var legacyJSON = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(item)
        ) as? [String: Any] else { throw MomentSharingError.stateUnavailable }
        legacyJSON.removeValue(forKey: "hasCurrentRetryClassification")
        var legacy = try JSONDecoder().decode(
            MomentOutboxItem.self,
            from: JSONSerialization.data(withJSONObject: legacyJSON)
        )
        guard !legacy.hasCurrentRetryClassification else {
            throw MomentSharingError.stateUnavailable
        }
        // Match the store's ISO8601 second precision before comparing the
        // in-memory mutation result with the value loaded back from disk.
        let retryAt = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 1_920
        )
        legacy.lastErrorCode = "request-rejected"
        legacy.nextRetryAt = retryAt
        legacy.attemptCount = 7
        for code in [MomentOutboxRetryPolicy.dailyQuotaErrorCode, "retryable-server", "unknown"] {
            var protected = legacy
            protected.lastErrorCode = code
            var expected = protected
            expected.hasCurrentRetryClassification = true
            guard protected.applyLegacyRetryClassificationUpgrade(), protected == expected else {
                throw MomentSharingError.stateUnavailable
            }
        }
        for phase in [MomentOutboxPhase.reserved, .uploaded, .committing, .committed, .deliveryResultUnknown, .failed] {
            var protected = legacy
            protected.phase = phase
            var expected = protected
            expected.hasCurrentRetryClassification = true
            guard protected.applyLegacyRetryClassificationUpgrade(), protected == expected else {
                throw MomentSharingError.stateUnavailable
            }
        }
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.outbox.firstIndex(where: { $0.id == item.id }) else {
                throw MomentSharingError.stateUnavailable
            }
            state.outbox[index] = legacy
        }
        let before = try MomentSharingStateStore.load()
        let ciphertextBefore = try MomentSharingStateStore.readCiphertext(for: item)
        var expected = before
        guard let index = expected.outbox.firstIndex(where: { $0.id == item.id }) else {
            throw MomentSharingError.stateUnavailable
        }
        expected.outbox[index].hasCurrentRetryClassification = true
        expected.outbox[index].nextRetryAt = nil
        expected.storageRevision += 1
        let upgraded = try MomentSharingStateStore.prepareOutboxForRetryClassification(
            validating: lifecycleToken
        )
        guard upgraded == expected,
              try MomentSharingStateStore.load() == expected,
              try MomentSharingStateStore.readCiphertext(for: upgraded.outbox[index])
                == ciphertextBefore
        else { throw MomentSharingError.stateUnavailable }
        // Simulate a new generic rejection after recheck, then reload from disk.
        // Neither another poll nor a restart may accelerate that new backoff.
        let retried = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            state.outbox[index].nextRetryAt = retryAt
            state.outbox[index].attemptCount += 1
        }
        guard try MomentSharingStateStore.prepareOutboxForRetryClassification(
            validating: lifecycleToken
        ) == retried else { throw MomentSharingError.stateUnavailable }
    }

    private static func testSharedPhotoCommitPersistence() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        let token = try SharingLifecycleGate.issueToken()
        let key = Data(repeating: 0x61, count: 32)
        let context = MomentRequestContext(spaceID: "space_shared_commit_fixture",
            senderParticipantID: "member_shared_commit_fixture", senderDeviceID: "device_shared_commit_fixture",
            clientRequestID: UUID(), clientMomentID: UUID(), kind: .live, keyEpoch: 1)
        let payload = try MomentCrypto.prepare(canonicalJPEG: Data(repeating: 0x41, count: 512),
            capturedAt: nil, pixelWidth: 32, pixelHeight: 16, context: context, spaceGenerationKey: key)
        let queued = try MomentSharingStateStore.enqueue(payload: payload, senderPolicyVersion: 2,
            senderPolicyAcceptedAt: .now, validating: token)
        var state = try MomentSharingStateStore.mutate(validating: token) { state in
            state.outbox[0].phase = .uploaded
            state.outbox[0].serverMomentID = "moment_shared_commit_fixture"
        }
        var item = state.outbox[0]
        let shared = try FamilyRecordCommitPayload.prepare(jpeg: Data(repeating: 0x41, count: 512),
            capturedAt: nil, caption: "一緒に過ごした日", spaceID: context.spaceID,
            momentID: item.serverMomentID!, authorID: context.senderParticipantID, roomKey: key)
        let bytes = try JSONEncoder().encode(shared)
        item = try MomentSharingStateStore.saveSharedRecordCommit(bytes, for: item, validating: token)
        try MomentSharingStateStore.pruneLocalHistory()
        state = try MomentSharingStateStore.load()
        guard state.outbox.first?.sharedRecordCommit == item.sharedRecordCommit,
              try MomentSharingStateStore.readSharedRecordCommit(for: state.outbox[0]) == bytes else {
            throw MomentSharingError.stateUnavailable
        }
        _ = try MomentSharingStateStore.mutate(validating: token) { state in
            state.outbox[0].phase = .committing
            state.outbox[0].commitStartedAt = .now
            state.outbox[0].updatedAt = .now
        }
        guard try MomentSharingStateStore.recoverExpiredReservation(itemID: queued.id, validating: token),
              try MomentSharingStateStore.load().outbox[0].sharedRecordCommit == nil else {
            throw MomentSharingError.stateUnavailable
        }
        // A new reservation must not reuse ciphertext authenticated for the old moment.
        state = try MomentSharingStateStore.mutate(validating: token) { state in
            state.outbox[0].phase = .uploaded
            state.outbox[0].serverMomentID = "moment_shared_commit_retry"
        }
        let replacement = try FamilyRecordCommitPayload.prepare(jpeg: Data(repeating: 0x41, count: 512),
            capturedAt: nil, caption: "一緒に過ごした日", spaceID: context.spaceID,
            momentID: state.outbox[0].serverMomentID!, authorID: context.senderParticipantID, roomKey: key)
        guard replacement.photoID != shared.photoID else { throw MomentSharingError.stateUnavailable }
        item = try MomentSharingStateStore.saveSharedRecordCommit(JSONEncoder().encode(replacement),
            for: state.outbox[0], validating: token)
        _ = try MomentSharingStateStore.mutate(validating: token) { state in
            state.outbox[0].phase = .committing
            state.outbox[0].commitStartedAt = .now
            state.outbox[0].updatedAt = .now
        }
        try MomentSharingStateStore.markSharedPhotoCapacityRejected(itemID: item.id, validating: token)
        guard let rejected = try MomentSharingStateStore.load().outbox.first,
              rejected.phase == .failed, rejected.commitStartedAt == nil,
              rejected.lastErrorCode == "shared-photo-capacity" else { throw MomentSharingError.stateUnavailable }
        if let directory = SharedContainer.momentSharingCiphertextDirectoryURL, let reference = item.sharedRecordCommit {
            guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent(reference.fileName).path)
            else { throw MomentSharingError.stateUnavailable }
        }
        // Missing additive metadata never opts a pre-upgrade queue into retention.
        let old = try MomentOutboxItem(id: payload.context.clientMomentID, context: payload.context,
            phase: .prepared, ciphertextFileName: "\(payload.context.clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: payload.ciphertext.count, ciphertextSHA256: payload.ciphertextSHA256,
            moderationVersion: payload.moderationVersion, senderPolicyVersion: 1, senderPolicyAcceptedAt: .now,
            attemptCount: 0, createdAt: .now, updatedAt: .now).validated()
        let decoded = try JSONDecoder().decode(MomentOutboxItem.self, from: JSONEncoder().encode(old))
        guard decoded.senderPolicyVersion == 1, decoded.sharedRecordCommit == nil else {
            throw MomentSharingError.stateUnavailable
        }
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let oldInbox = MomentInboxItem(id: "legacy_caption_fixture",
            senderParticipantID: "member_legacy_caption", kind: .live, keyEpoch: 1,
            localJPEGFileName: "legacy_caption_fixture.jpg", capturedAt: nil,
            captureDateIsMissing: true, committedAt: receivedAt, receivedAt: receivedAt,
            state: .available, accessExpiresAt: receivedAt.addingTimeInterval(3_600),
            caption: "前から届いたひとこと")
        let oldReceipt = try JSONDecoder().decode(MomentInboxItem.self,
            from: JSONEncoder().encode(oldInbox)).validated()
        guard oldReceipt.senderPolicyVersion == nil,
              oldReceipt.caption == oldInbox.caption else { throw MomentSharingError.stateUnavailable }
        var newInbox = oldInbox
        newInbox.senderPolicyVersion = 2
        let newReceipt = try JSONDecoder().decode(MomentInboxItem.self,
            from: JSONEncoder().encode(newInbox)).validated()
        guard newReceipt.senderPolicyVersion == 2 else { throw MomentSharingError.stateUnavailable }
    }

    private static func testMomentOutboxBoundsAndExpiry() throws {
        try testSharedPhotoCommitPersistence()
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .started
        )
        let lifecycleToken = try SharingLifecycleGate.issueToken()
        let roomKey = Data(repeating: 0x61, count: 32)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        guard let thumbnailSource = generatedImage(
            size: CGSize(width: 320, height: 240)
        ).jpegData(compressionQuality: 0.9),
        let localThumbnail = Self.retainedPhotoThumbnail(
            from: thumbnailSource
        ),
        MomentOutboxItem.isValidLocalThumbnail(localThumbnail)
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .thumbnailValidated
        )

        func payload(index: Int) throws -> MomentPreparedPayload {
            try MomentCrypto.prepare(
                canonicalJPEG: Data(repeating: UInt8(0x30 + index), count: 512),
                capturedAt: nil,
                pixelWidth: 32,
                pixelHeight: 16,
                context: MomentRequestContext(
                    spaceID: "space_outbox_fixture",
                    senderParticipantID: "member_outbox_fixture",
                    senderDeviceID: "member_outbox_fixture",
                    clientRequestID: UUID(),
                    clientMomentID: UUID(),
                    kind: .live,
                    keyEpoch: 1
                ),
                spaceGenerationKey: roomKey
            )
        }

        for index in 0..<10 {
            _ = try MomentSharingStateStore.enqueue(
                payload: payload(index: index),
                senderPolicyVersion: 1,
                senderPolicyAcceptedAt: baseDate,
                localThumbnailJPEG: index == 0 || index == 2
                    ? localThumbnail
                    : (index == 1 ? Data([0xff, 0xd8, 0xff, 0xd9]) : nil),
                validating: lifecycleToken,
                now: baseDate
            )
        }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .outboxEnqueued
        )
        var capacityWasUnexpectedlyAccepted = false
        do {
            _ = try MomentSharingStateStore.enqueue(
                payload: payload(index: 10),
                senderPolicyVersion: 1,
                senderPolicyAcceptedAt: baseDate,
                validating: lifecycleToken,
                now: baseDate
            )
            capacityWasUnexpectedlyAccepted = true
        } catch MomentSharingError.outboxFull {
            // Expected: offline use cannot grow a hidden unbounded queue.
        } catch {
            writeThumbnailProgress(
                caseID: .outboxBounds,
                phase: .outboxCapacityWrongError
            )
            throw error
        }
        guard !capacityWasUnexpectedlyAccepted else {
            writeThumbnailProgress(
                caseID: .outboxBounds,
                phase: .outboxCapacityUnexpectedlyAccepted
            )
            throw MomentSharingError.stateUnavailable
        }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .outboxCapacityValidated
        )

        let initialOutbox = try MomentSharingStateStore.load().outbox
        guard initialOutbox.count == 10 else {
            throw MomentSharingError.stateUnavailable
        }
        try verifyLegacyRejectionRecheck(
            item: initialOutbox[0], lifecycleToken: lifecycleToken
        )
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .outboxLoaded
        )
        let ambiguous = initialOutbox[0]
        let invalidPreviewItem = initialOutbox[1]
        let pendingPreviewItem = initialOutbox[2]
        guard invalidPreviewItem.localThumbnailFileName == nil,
              let thumbnailDirectory =
                SharedContainer.momentSharingSentThumbnailDirectoryURL,
              let ambiguousThumbnailName = ambiguous.localThumbnailFileName,
              let pendingThumbnailName = pendingPreviewItem.localThumbnailFileName
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .thumbnailReferencesValidated
        )
        let ambiguousThumbnailURL = thumbnailDirectory.appendingPathComponent(
            ambiguousThumbnailName
        )
        let pendingThumbnailURL = thumbnailDirectory.appendingPathComponent(
            pendingThumbnailName
        )
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.outbox.firstIndex(where: { $0.id == ambiguous.id })
            else { throw MomentSharingError.stateUnavailable }
            state.outbox[index].serverMomentID = "moment_commit_fixture"
            state.outbox[index].phase = .committing
            state.outbox[index].commitStartedAt = baseDate
            state.outbox[index].uploadExpiresAt = baseDate.addingTimeInterval(60 * 60)
        }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .committingStateWritten
        )
        try MomentSharingStateStore.discardPendingOutbox(validating: lifecycleToken)
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .pendingDiscardExecuted
        )
        let afterDiscard = try MomentSharingStateStore.load().outbox
        guard afterDiscard.count == 1,
              afterDiscard[0].id == ambiguous.id,
              afterDiscard[0].phase == .committing,
              FileManager.default.fileExists(atPath: ambiguousThumbnailURL.path),
              !FileManager.default.fileExists(atPath: pendingThumbnailURL.path)
        else {
            throw MomentSharingError.stateUnavailable
        }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .pendingDiscarded
        )
        try MomentSharingStateStore.markOutboxFailed(
            itemID: ambiguous.id,
            code: "must-not-overwrite-commit-ambiguity",
            validating: lifecycleToken
        )
        guard try MomentSharingStateStore.load().outbox.first?.phase == .committing
        else { throw MomentSharingError.stateUnavailable }
        guard try MomentSharingStateStore.recoverExpiredReservation(
            itemID: ambiguous.id,
            validating: lifecycleToken,
            now: baseDate.addingTimeInterval(30)
        ),
        let recoveredReservation = try MomentSharingStateStore.load().outbox.first,
        recoveredReservation.phase == .prepared,
        recoveredReservation.serverMomentID == nil,
        recoveredReservation.uploadExpiresAt == nil,
        recoveredReservation.commitStartedAt == nil
        else { throw MomentSharingError.stateUnavailable }
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.outbox.firstIndex(where: { $0.id == ambiguous.id })
            else { throw MomentSharingError.stateUnavailable }
            state.outbox[index].serverMomentID = "moment_commit_fixture_retried"
            state.outbox[index].phase = .committing
            state.outbox[index].commitStartedAt = baseDate
            // Simulate malformed/corrupt persisted relay input. Local retention
            // must remain bounded even if this wall-clock date is far future.
            state.outbox[index].uploadExpiresAt = baseDate.addingTimeInterval(365 * 24 * 60 * 60)
        }
        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(
                MomentSharingProtocol.commitReplayRetentionSeconds + 1
            )
        )
        guard try MomentSharingStateStore.load().outbox.first?.phase == .committing
        else { throw MomentSharingError.stateUnavailable }
        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(
                MomentSharingProtocol.maximumUploadLeaseSeconds
                    + MomentSharingProtocol.maximumRelayClockSkewSeconds
                    + MomentSharingProtocol.commitReplayRetentionSeconds + 1
            )
        )
        guard let unresolved = try MomentSharingStateStore.load().outbox.first,
              unresolved.phase == .deliveryResultUnknown,
              let ambiguityCiphertextDirectory =
                SharedContainer.momentSharingCiphertextDirectoryURL,
              !FileManager.default.fileExists(
                  atPath: ambiguityCiphertextDirectory.appendingPathComponent(
                      unresolved.ciphertextFileName
                  ).path
              )
        else { throw MomentSharingError.stateUnavailable }
        try MomentSharingStateStore.discardFailedOutbox(validating: lifecycleToken)
        guard try MomentSharingStateStore.load().outbox.isEmpty,
              !FileManager.default.fileExists(atPath: ambiguousThumbnailURL.path)
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .ambiguityRecovered
        )

        let reportOnlyItem = try MomentSharingStateStore.enqueue(
            payload: payload(index: 11),
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: baseDate,
            localThumbnailJPEG: localThumbnail,
            validating: lifecycleToken,
            now: baseDate
        )
        guard let reportOnlyThumbnailName = reportOnlyItem.localThumbnailFileName
        else { throw MomentSharingError.stateUnavailable }
        let reportOnlyThumbnailURL = thumbnailDirectory.appendingPathComponent(
            reportOnlyThumbnailName
        )
        try MomentSharingStateStore.enterReportOnlyMode(
            until: baseDate.addingTimeInterval(60 * 60),
            validating: lifecycleToken,
            now: baseDate
        )
        guard !FileManager.default.fileExists(atPath: reportOnlyThumbnailURL.path)
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .reportOnlyValidated
        )
        try clearMomentSharingFixture()

        let expiring = try MomentSharingStateStore.enqueue(
            payload: payload(index: 12),
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: baseDate,
            localThumbnailJPEG: localThumbnail,
            validating: lifecycleToken,
            now: baseDate
        )
        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(7 * 24 * 60 * 60 + 1)
        )
        guard let expired = try MomentSharingStateStore.load().outbox.first,
              expired.id == expiring.id,
              expired.phase == .failed,
              MomentSharingStateStore.readLocalThumbnail(for: expired)
                == localThumbnail,
              let directory = SharedContainer.momentSharingCiphertextDirectoryURL,
              !FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(expired.ciphertextFileName).path
              )
        else { throw MomentSharingError.stateUnavailable }

        try MomentSharingStateStore.pruneLocalHistory(
            now: expired.updatedAt.addingTimeInterval(30 * 24 * 60 * 60)
        )
        guard let exactBoundary = try MomentSharingStateStore.load().outbox.first,
              MomentSharingStateStore.readLocalThumbnail(for: exactBoundary)
                == localThumbnail,
              let expiringThumbnailDirectory =
                SharedContainer.momentSharingSentThumbnailDirectoryURL,
              let expiringThumbnailName = exactBoundary.localThumbnailFileName
        else {
            throw MomentSharingError.stateUnavailable
        }
        let expiringThumbnailURL = expiringThumbnailDirectory.appendingPathComponent(
            expiringThumbnailName
        )
        try MomentSharingStateStore.pruneLocalHistory(
            now: expired.updatedAt.addingTimeInterval(30 * 24 * 60 * 60 + 1)
        )
        guard try MomentSharingStateStore.load().outbox.isEmpty,
              !FileManager.default.fileExists(atPath: expiringThumbnailURL.path)
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .expiryValidated
        )

        var oldestTerminalID: UUID?
        var oldestThumbnailFileName: String?
        guard let terminalThumbnailDirectory =
                SharedContainer.momentSharingSentThumbnailDirectoryURL
        else { throw MomentSharingError.stateUnavailable }
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            for index in 0...MomentSharingStateStore.maximumTerminalOutboxMetadataCount {
                let id = UUID()
                let thumbnailFileName = MomentOutboxItem.localThumbnailFileName(for: id)
                if index == 0 {
                    oldestTerminalID = id
                    oldestThumbnailFileName = thumbnailFileName
                }
                let createdAt = baseDate.addingTimeInterval(
                    60 * 24 * 60 * 60 + TimeInterval(index)
                )
                let context = MomentRequestContext(
                    spaceID: "space_terminal_\(index)",
                    senderParticipantID: "member_terminal_\(index)",
                    senderDeviceID: "device_terminal_\(index)",
                    clientRequestID: UUID(),
                    clientMomentID: id,
                    kind: .live,
                    keyEpoch: 1
                )
                state.outbox.append(try MomentOutboxItem(
                    id: id,
                    context: context,
                    phase: .failed,
                    ciphertextFileName: "\(id.uuidString.lowercased()).ciphertext",
                    ciphertextSize: 128,
                    ciphertextSHA256: Data(repeating: UInt8(index % 255), count: 32),
                    moderationVersion: MomentSharingProtocol.moderationVersion,
                    senderPolicyVersion: 1,
                    senderPolicyAcceptedAt: createdAt,
                    attemptCount: 1,
                    lastErrorCode: "state-unavailable",
                    createdAt: createdAt,
                    updatedAt: createdAt,
                    localThumbnailFileName: thumbnailFileName
                ).validated())
                try SharingSecureFile.write(
                    localThumbnail,
                    to: terminalThumbnailDirectory.appendingPathComponent(
                        thumbnailFileName
                    )
                )
            }
        }
        guard let crashCiphertextDirectory =
                SharedContainer.momentSharingCiphertextDirectoryURL,
              let crashReceivedDirectory =
                SharedContainer.momentSharingReceivedDirectoryURL,
              let oldestThumbnailFileName
        else { throw MomentSharingError.stateUnavailable }
        let crashCiphertext = crashCiphertextDirectory.appendingPathComponent(
            ".sharing-secure-runtime-crash-ciphertext",
            isDirectory: false
        )
        let crashReceivedJPEG = crashReceivedDirectory.appendingPathComponent(
            ".sharing-secure-runtime-crash-jpeg",
            isDirectory: false
        )
        let crashThumbnail = terminalThumbnailDirectory.appendingPathComponent(
            ".sharing-secure-runtime-crash-thumbnail",
            isDirectory: false
        )
        try SharingSecureFile.write(Data([0x71]), to: crashCiphertext)
        try SharingSecureFile.write(Data([0x72]), to: crashReceivedJPEG)
        try SharingSecureFile.write(localThumbnail, to: crashThumbnail)
        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(60 * 24 * 60 * 60 + 200)
        )
        let boundedTerminal = try MomentSharingStateStore.load().outbox
        guard boundedTerminal.count
                == MomentSharingStateStore.maximumTerminalOutboxMetadataCount,
              boundedTerminal.allSatisfy({
                  MomentSharingStateStore.readLocalThumbnail(for: $0) == localThumbnail
              }),
              oldestTerminalID.map({ id in
                  !boundedTerminal.contains(where: { $0.id == id })
              }) == true,
              !FileManager.default.fileExists(
                atPath: terminalThumbnailDirectory.appendingPathComponent(
                    oldestThumbnailFileName
                ).path
              ),
              !FileManager.default.fileExists(atPath: crashCiphertext.path),
              !FileManager.default.fileExists(atPath: crashReceivedJPEG.path),
              FileManager.default.fileExists(atPath: crashThumbnail.path)
        else { throw MomentSharingError.stateUnavailable }
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .terminalBoundsValidated
        )
        writeThumbnailProgress(
            caseID: .outboxBounds,
            phase: .completed
        )
    }

    private static func testBuild61NonEmptySchema7Migration() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        let baseDate = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970)
        )
        let sentContext = MomentRequestContext(
            spaceID: "space_build61_fixture",
            senderParticipantID: "participant_build61_sender_fixture",
            senderDeviceID: "device_build61_sender_fixture",
            clientRequestID: UUID(),
            clientMomentID: UUID(),
            kind: .live,
            keyEpoch: 1
        )
        let sent = try MomentOutboxItem(
            id: sentContext.clientMomentID,
            context: sentContext,
            phase: .committed,
            ciphertextFileName:
                "\(sentContext.clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x61, count: 32),
            moderationVersion: MomentSharingProtocol.moderationVersion,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: baseDate,
            serverMomentID: "moment_build61_sent_fixture",
            attemptCount: 0,
            createdAt: baseDate,
            updatedAt: baseDate
        ).validated()
        let receivedMomentID = "moment_build61_received_fixture"
        let received = MomentInboxItem(
            id: receivedMomentID,
            senderParticipantID: "participant_build61_peer_fixture",
            kind: .live,
            keyEpoch: 1,
            localJPEGFileName: "\(receivedMomentID).jpg",
            capturedAt: baseDate,
            captureDateIsMissing: false,
            committedAt: baseDate,
            receivedAt: baseDate.addingTimeInterval(1),
            state: .acknowledged,
            acknowledgedAt: baseDate.addingTimeInterval(2),
            accessExpiresAt: baseDate.addingTimeInterval(30 * 24 * 60 * 60)
        )
        let saved = MomentSavedMemoryRecord(
            momentID: receivedMomentID,
            savedAt: baseDate.addingTimeInterval(3)
        )
        let sentHeart = MomentPawOutboxItem(
            clientRequestID: UUID(),
            momentID: receivedMomentID,
            phase: .sent,
            serverReactionID: "reaction_build61_sent_fixture",
            createdAt: baseDate.addingTimeInterval(4),
            updatedAt: baseDate.addingTimeInterval(5)
        )
        let receivedHeart = MomentPawReceipt(
            reactionID: "reaction_build61_received_fixture",
            momentID: "moment_build61_sent_fixture",
            observedAt: baseDate.addingTimeInterval(6)
        )
        let build61State = MomentSharingState(
            storageRevision: 61,
            changeCursor: "moment_cursor_build61_fixture",
            reactionCursor: "reaction_cursor_build61_fixture",
            outbox: [sent],
            inbox: [received],
            savedMemories: [saved],
            pawOutbox: [sentHeart],
            receivedPaws: [receivedHeart],
            reportOutbox: []
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var legacyObject = try JSONSerialization.jsonObject(
            with: encoder.encode(build61State)
        ) as? [String: Any],
              let stateURL = SharedContainer.momentSharingStateURL
        else { throw MomentSharingError.stateUnavailable }
        legacyObject["schemaVersion"] = 7
        legacyObject.removeValue(forKey: "importedMemories")
        legacyObject.removeValue(forKey: "pendingMemoryImports")
        try SharingSecureFile.write(
            JSONSerialization.data(withJSONObject: legacyObject, options: [.sortedKeys]),
            to: stateURL
        )

        let migrated = try MomentSharingStateStore.load()
        guard migrated.schemaVersion == MomentSharingState.schemaVersion,
              migrated.storageRevision == 61,
              migrated.changeCursor == "moment_cursor_build61_fixture",
              migrated.reactionCursor == "reaction_cursor_build61_fixture",
              migrated.outbox == [sent],
              migrated.inbox == [received],
              migrated.savedMemories == [saved],
              migrated.pawOutbox == [sentHeart],
              migrated.receivedPaws == [receivedHeart],
              migrated.importedMemories.isEmpty,
              migrated.pendingMemoryImports.isEmpty
        else { throw MomentSharingError.stateUnavailable }

        let token = try SharingLifecycleGate.issueToken()
        _ = try MomentSharingStateStore.mutate(validating: token) { _ in }
        let roundTripped = try MomentSharingStateStore.load()
        guard roundTripped.storageRevision == 62,
              roundTripped.outbox == [sent],
              roundTripped.inbox == [received],
              roundTripped.savedMemories == [saved],
              roundTripped.pawOutbox == [sentHeart],
              roundTripped.receivedPaws == [receivedHeart]
        else { throw MomentSharingError.stateUnavailable }
    }

    private static func testMomentOutcomeLedgerAndMigration() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        let baseDate = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970)
        )
        let legacyContext = MomentRequestContext(
            spaceID: "space_legacy_outcome_fixture",
            senderParticipantID: "member_legacy_outcome_fixture",
            senderDeviceID: "device_legacy_outcome_fixture",
            clientRequestID: UUID(),
            clientMomentID: UUID(),
            kind: .live,
            keyEpoch: 1
        )
        let legacyOutbox = try MomentOutboxItem(
            id: legacyContext.clientMomentID,
            context: legacyContext,
            phase: .committed,
            ciphertextFileName:
                "\(legacyContext.clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x42, count: 32),
            moderationVersion: MomentSharingProtocol.moderationVersion,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: baseDate,
            serverMomentID: "moment_legacy_outcome_fixture",
            attemptCount: 0,
            createdAt: baseDate,
            updatedAt: baseDate
        ).validated()
        let legacyCommittingContext = MomentRequestContext(
            spaceID: "space_legacy_committing_fixture",
            senderParticipantID: "member_legacy_committing_fixture",
            senderDeviceID: "device_legacy_committing_fixture",
            clientRequestID: UUID(),
            clientMomentID: UUID(),
            kind: .live,
            keyEpoch: 1
        )
        let legacyCommitting = MomentOutboxItem(
            id: legacyCommittingContext.clientMomentID,
            context: legacyCommittingContext,
            phase: .committing,
            ciphertextFileName:
                "\(legacyCommittingContext.clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x43, count: 32),
            moderationVersion: MomentSharingProtocol.moderationVersion,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: baseDate,
            serverMomentID: "moment_legacy_committing_fixture",
            uploadExpiresAt: baseDate.addingTimeInterval(3_600),
            attemptCount: 2,
            createdAt: baseDate,
            updatedAt: baseDate.addingTimeInterval(100)
        )
        let legacyReportID = UUID()
        let legacyReport = MomentReportOutboxItem(
            id: legacyReportID,
            momentID: "moment_legacy_report_fixture",
            reason: .privacy,
            ciphertextFileName:
                "report-\(legacyReportID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x44, count: 32),
            moderationKeyID: "moderation-v1",
            reporterConsentAcceptedAt: baseDate,
            commitRequestID: UUID(),
            phase: .committing,
            serverReportID: "report_legacy_committing_fixture",
            createdAt: baseDate,
            updatedAt: baseDate.addingTimeInterval(120)
        )
        let currentEncoding = MomentSharingState(
            storageRevision: 3,
            changeCursor: nil,
            outbox: [legacyOutbox, legacyCommitting],
            inbox: [],
            reportOutbox: [legacyReport]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let currentEncoded = try encoder.encode(currentEncoding)
        var schema8Object = try JSONSerialization.jsonObject(
            with: encoder.encode(MomentSharingState.empty)
        ) as? [String: Any]
        schema8Object?["schemaVersion"] = 8
        schema8Object?.removeValue(forKey: "pendingMemoryImports")
        var schema7Object = schema8Object
        schema7Object?["schemaVersion"] = 7
        schema7Object?.removeValue(forKey: "importedMemories")
        var schema5Object = try JSONSerialization.jsonObject(
            with: encoder.encode(MomentSharingState.empty)
        ) as? [String: Any]
        schema5Object?["schemaVersion"] = 5
        schema5Object?.removeValue(forKey: "savedMemories")
        schema5Object?.removeValue(forKey: "importedMemories")
        schema5Object?.removeValue(forKey: "pendingMemoryImports")
        schema5Object?.removeValue(forKey: "reactionCursor")
        schema5Object?.removeValue(forKey: "pawOutbox")
        schema5Object?.removeValue(forKey: "receivedPaws")
        var legacyObject = try JSONSerialization.jsonObject(
            with: currentEncoded
        ) as? [String: Any]
        legacyObject?["schemaVersion"] = 3
        legacyObject?.removeValue(forKey: "outgoingOutcomes")
        legacyObject?.removeValue(forKey: "savedMemories")
        legacyObject?.removeValue(forKey: "importedMemories")
        legacyObject?.removeValue(forKey: "pendingMemoryImports")
        legacyObject?.removeValue(forKey: "reactionCursor")
        legacyObject?.removeValue(forKey: "pawOutbox")
        legacyObject?.removeValue(forKey: "receivedPaws")
        if var legacyOutboxItems = legacyObject?["outbox"] as? [[String: Any]],
           !legacyOutboxItems.isEmpty {
            for index in legacyOutboxItems.indices {
                legacyOutboxItems[index].removeValue(forKey: "committedAt")
                legacyOutboxItems[index].removeValue(forKey: "unreceivedExpiresAt")
                legacyOutboxItems[index].removeValue(forKey: "recipientCount")
                legacyOutboxItems[index].removeValue(forKey: "commitStartedAt")
            }
            legacyObject?["outbox"] = legacyOutboxItems
        }
        if var legacyReports = legacyObject?["reportOutbox"] as? [[String: Any]],
           !legacyReports.isEmpty {
            legacyReports[0].removeValue(forKey: "commitStartedAt")
            legacyObject?["reportOutbox"] = legacyReports
        }
        guard let schema8Object,
              let schema7Object,
              let schema5Object,
              let legacyObject,
              let stateURL = SharedContainer.momentSharingStateURL
        else { throw MomentSharingError.stateUnavailable }
        try SharingSecureFile.write(
            JSONSerialization.data(withJSONObject: schema8Object, options: [.sortedKeys]),
            to: stateURL
        )
        let migratedSchema8 = try MomentSharingStateStore.load()
        guard migratedSchema8.schemaVersion == MomentSharingState.schemaVersion,
              migratedSchema8.pendingMemoryImports.isEmpty,
              migratedSchema8 == .empty
        else { throw MomentSharingError.stateUnavailable }

        try SharingSecureFile.write(
            JSONSerialization.data(withJSONObject: schema7Object, options: [.sortedKeys]),
            to: stateURL
        )
        let migratedSchema7 = try MomentSharingStateStore.load()
        guard migratedSchema7.schemaVersion == MomentSharingState.schemaVersion,
              migratedSchema7.importedMemories.isEmpty,
              migratedSchema7.pendingMemoryImports.isEmpty,
              migratedSchema7 == .empty
        else { throw MomentSharingError.stateUnavailable }

        try SharingSecureFile.write(
            JSONSerialization.data(withJSONObject: schema5Object, options: [.sortedKeys]),
            to: stateURL
        )
        let migratedSchema5 = try MomentSharingStateStore.load()
        guard migratedSchema5.schemaVersion == MomentSharingState.schemaVersion,
              migratedSchema5.savedMemories.isEmpty,
              migratedSchema5.importedMemories.isEmpty,
              migratedSchema5.pendingMemoryImports.isEmpty,
              migratedSchema5.reactionCursor == nil,
              migratedSchema5.pawOutbox.isEmpty,
              migratedSchema5.receivedPaws.isEmpty,
              migratedSchema5 == .empty
        else { throw MomentSharingError.stateUnavailable }

        try SharingSecureFile.write(
            JSONSerialization.data(withJSONObject: legacyObject, options: [.sortedKeys]),
            to: stateURL
        )

        let migrated = try MomentSharingStateStore.load()
        guard migrated.schemaVersion == MomentSharingState.schemaVersion,
              migrated.savedMemories.isEmpty,
              migrated.importedMemories.isEmpty,
              migrated.pendingMemoryImports.isEmpty,
              migrated.reactionCursor == nil,
              migrated.pawOutbox.isEmpty,
              migrated.receivedPaws.isEmpty,
              migrated.outgoingOutcomes.isEmpty,
              migrated.outbox.count == 2,
              let migratedCommitted = migrated.outbox.first(where: {
                  $0.id == legacyOutbox.id
              }),
              migratedCommitted.phase == .committed,
              migratedCommitted.committedAt == nil,
              migratedCommitted.unreceivedExpiresAt == nil,
              migratedCommitted.recipientCount == nil,
              let migratedCommitting = migrated.outbox.first(where: {
                  $0.id == legacyCommitting.id
              }),
              migratedCommitting.phase == .committing,
              migratedCommitting.commitStartedAt == legacyCommitting.updatedAt,
              let migratedReport = migrated.reportOutbox.first(where: {
                  $0.id == legacyReport.id
              }),
              migratedReport.phase == .committing,
              migratedReport.commitStartedAt == legacyReport.updatedAt
        else { throw MomentSharingError.stateUnavailable }

        let lifecycleToken = try SharingLifecycleGate.issueToken()
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            state.outbox.removeAll()
            for index in 0...MomentOutgoingOutcome.maximumCount {
                let createdAt = baseDate.addingTimeInterval(TimeInterval(index))
                state.outgoingOutcomes.append(
                    try MomentOutgoingOutcome(
                        id: UUID(),
                        reason: index == 0 ? .sensitiveContent : .invalidPhoto,
                        createdAt: createdAt,
                        expiresAt: createdAt.addingTimeInterval(
                            MomentOutgoingOutcome.retentionSeconds
                        )
                    ).validated()
                )
            }
        }
        let bounded = try MomentSharingStateStore.load().outgoingOutcomes
        guard bounded.count == MomentOutgoingOutcome.maximumCount,
              !bounded.contains(where: { $0.reason == .sensitiveContent })
        else { throw MomentSharingError.stateUnavailable }

        let sensitive = try MomentSharingStateStore.recordOutgoingOutcome(
            reason: .sensitiveContent,
            validating: lifecycleToken,
            now: baseDate.addingTimeInterval(1_000)
        )
        let encodedState = try MomentSharingStateStore.load()
        let encoded = try encoder.encode(encodedState)
        guard let encodedObject = try JSONSerialization.jsonObject(with: encoded)
                as? [String: Any],
              let outcomes = encodedObject["outgoingOutcomes"] as? [[String: Any]],
              outcomes.allSatisfy({ Set($0.keys) == [
                  "schemaVersion", "id", "reason", "createdAt", "expiresAt"
              ] }),
              outcomes.contains(where: { $0["reason"] as? String == "sensitiveContent" })
        else { throw MomentSharingError.stateUnavailable }

        try MomentSharingStateStore.dismissOutgoingOutcome(
            id: sensitive.id,
            validating: lifecycleToken
        )
        let afterDismiss = try MomentSharingStateStore.load()
        guard !afterDismiss.outgoingOutcomes.contains(where: {
            $0.id == sensitive.id
        }) else { throw MomentSharingError.stateUnavailable }
        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(
                MomentOutgoingOutcome.retentionSeconds + 1_001
            )
        )
        guard try MomentSharingStateStore.load().outgoingOutcomes.isEmpty
        else { throw MomentSharingError.stateUnavailable }
    }

    private static func testMomentCommitAcknowledgementMetadata() throws {
        let baseDate = Date(timeIntervalSince1970: 1_900_000_000)
        guard try MomentSharingProtocol.validatedUploadExpiry(
            baseDate.addingTimeInterval(MomentSharingProtocol.maximumUploadLeaseSeconds),
            receivedAt: baseDate
        ) == baseDate.addingTimeInterval(MomentSharingProtocol.maximumUploadLeaseSeconds)
        else { throw MomentSharingError.stateUnavailable }
        do {
            _ = try MomentSharingProtocol.validatedUploadExpiry(
                baseDate.addingTimeInterval(
                    MomentSharingProtocol.maximumUploadLeaseSeconds
                        + MomentSharingProtocol.maximumRelayClockSkewSeconds + 1
                ),
                receivedAt: baseDate
            )
            throw MomentSharingError.stateUnavailable
        } catch MomentSharingError.invalidPayload {
            // A relay date cannot extend local ciphertext retention forever.
        }
        guard try MomentSharingProtocol.boundedReportOnlyUntil(
            baseDate.addingTimeInterval(
                MomentSharingProtocol.maximumReportOnlyWindowSeconds
                    + 2 * MomentSharingProtocol.maximumRelayClockSkewSeconds
            ),
            receivedAt: baseDate
        ) == baseDate.addingTimeInterval(
            MomentSharingProtocol.maximumReportOnlyWindowSeconds
                + MomentSharingProtocol.maximumRelayClockSkewSeconds
        ) else { throw MomentSharingError.stateUnavailable }
        let reportOnlyUntil = baseDate.addingTimeInterval(60)
        guard !MomentSharingProtocol.isReportOnlyWindowClosed(
            until: reportOnlyUntil,
            now: reportOnlyUntil.addingTimeInterval(
                MomentSharingProtocol.maximumRelayClockSkewSeconds - 1
            )
        ),
        MomentSharingProtocol.isReportOnlyWindowClosed(
            until: reportOnlyUntil,
            now: reportOnlyUntil.addingTimeInterval(
                MomentSharingProtocol.maximumRelayClockSkewSeconds
            )
        ) else { throw MomentSharingError.stateUnavailable }
        let context = MomentRequestContext(
            spaceID: "space_commit_ack_fixture",
            senderParticipantID: "member_commit_ack_fixture",
            senderDeviceID: "device_commit_ack_fixture",
            clientRequestID: UUID(),
            clientMomentID: UUID(),
            kind: .live,
            keyEpoch: 1
        )
        let committedAt = baseDate.addingTimeInterval(60)
        let unreceivedExpiresAt = committedAt.addingTimeInterval(24 * 60 * 60)
        let committed = try MomentOutboxItem(
            id: context.clientMomentID,
            context: context,
            phase: .committed,
            ciphertextFileName:
                "\(context.clientMomentID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x44, count: 32),
            moderationVersion: MomentSharingProtocol.moderationVersion,
            senderPolicyVersion: 1,
            senderPolicyAcceptedAt: baseDate,
            serverMomentID: "moment_commit_ack_fixture",
            attemptCount: 0,
            commitStartedAt: baseDate.addingTimeInterval(30),
            committedAt: committedAt,
            unreceivedExpiresAt: unreceivedExpiresAt,
            recipientCount: 3,
            createdAt: baseDate,
            updatedAt: committedAt
        ).validated()
        guard committed.committedAt == committedAt,
              committed.unreceivedExpiresAt == unreceivedExpiresAt,
              committed.recipientCount == 3
        else { throw MomentSharingError.stateUnavailable }

        var partial = committed
        partial.unreceivedExpiresAt = nil
        var rejectedPartialTuple = false
        do {
            _ = try partial.validated()
        } catch MomentSharingError.stateUnavailable {
            rejectedPartialTuple = true
        }
        guard rejectedPartialTuple else { throw MomentSharingError.stateUnavailable }

        var missingNewCommitTuple = committed
        missingNewCommitTuple.committedAt = nil
        missingNewCommitTuple.unreceivedExpiresAt = nil
        missingNewCommitTuple.recipientCount = nil
        var rejectedMissingNewCommitTuple = false
        do {
            _ = try missingNewCommitTuple.validated()
        } catch MomentSharingError.stateUnavailable {
            rejectedMissingNewCommitTuple = true
        }
        guard rejectedMissingNewCommitTuple else {
            throw MomentSharingError.stateUnavailable
        }

        var tupleWithoutCommitStart = committed
        tupleWithoutCommitStart.commitStartedAt = nil
        var rejectedTupleWithoutCommitStart = false
        do {
            _ = try tupleWithoutCommitStart.validated()
        } catch MomentSharingError.stateUnavailable {
            rejectedTupleWithoutCommitStart = true
        }
        guard rejectedTupleWithoutCommitStart else {
            throw MomentSharingError.stateUnavailable
        }

        var commitStartAfterUpdate = committed
        commitStartAfterUpdate.commitStartedAt = committed.updatedAt.addingTimeInterval(1)
        var rejectedCommitStartAfterUpdate = false
        do {
            _ = try commitStartAfterUpdate.validated()
        } catch MomentSharingError.stateUnavailable {
            rejectedCommitStartAfterUpdate = true
        }
        guard rejectedCommitStartAfterUpdate else {
            throw MomentSharingError.stateUnavailable
        }
    }

    private static func testMomentReportOutboxBoundsAndRecovery() throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        let lifecycleToken = try SharingLifecycleGate.issueToken()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        func prepared(
            index: Int,
            moderationKeyID: String = "moderation-v1"
        ) -> MomentPreparedReport {
            let ciphertext = Data(repeating: UInt8(0x70 + index), count: 128)
            return MomentPreparedReport(
                ciphertext: ciphertext,
                ciphertextSHA256: PairingCrypto.sha256(ciphertext),
                moderationKeyID: moderationKeyID
            )
        }

        for rejectedKeyID in ["", "moderation-v3", " moderation-v2", "moderation-v2 "] {
            do {
                _ = try MomentSharingStateStore.enqueueReport(
                    momentID: "moment_rejected_key_fixture",
                    reason: .privacy,
                    prepared: prepared(index: 0, moderationKeyID: rejectedKeyID),
                    reporterConsentAcceptedAt: baseDate,
                    validating: lifecycleToken,
                    now: baseDate
                )
                throw MomentSharingError.invalidPayload
            } catch MomentSharingError.stateUnavailable {
                // Expected: persisted outbox items accept only exact reviewed IDs.
            }
        }

        let missingKeyID = UUID()
        let missingKeyFixture = MomentReportOutboxItem(
            id: missingKeyID,
            momentID: "moment_missing_key_fixture",
            reason: .privacy,
            ciphertextFileName:
                "report-\(missingKeyID.uuidString.lowercased()).ciphertext",
            ciphertextSize: 128,
            ciphertextSHA256: Data(repeating: 0x44, count: 32),
            moderationKeyID: "moderation-v2",
            reporterConsentAcceptedAt: baseDate,
            commitRequestID: UUID(),
            phase: .prepared,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        var missingKeyObject = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(missingKeyFixture)
        ) as? [String: Any]
        missingKeyObject?.removeValue(forKey: "moderationKeyID")
        let missingKeyData = try JSONSerialization.data(withJSONObject: missingKeyObject ?? [:])
        var missingKeyRejected = false
        do {
            _ = try JSONDecoder().decode(MomentReportOutboxItem.self, from: missingKeyData)
        } catch {
            missingKeyRejected = true
        }
        guard missingKeyRejected else { throw MomentSharingError.stateUnavailable }

        var first: MomentReportOutboxItem?
        for index in 0..<10 {
            let item = try MomentSharingStateStore.enqueueReport(
                momentID: "moment_report_fixture_\(index)",
                reason: .privacy,
                prepared: prepared(
                    index: index,
                    moderationKeyID: index == 0 ? "moderation-v2" : "moderation-v1"
                ),
                reporterConsentAcceptedAt: baseDate,
                validating: lifecycleToken,
                now: baseDate
            )
            if index == 0 { first = item }
        }
        do {
            _ = try MomentSharingStateStore.enqueueReport(
                momentID: "moment_report_fixture_10",
                reason: .privacy,
                prepared: prepared(index: 10),
                reporterConsentAcceptedAt: baseDate,
                validating: lifecycleToken,
                now: baseDate
            )
            throw MomentSharingError.stateUnavailable
        } catch MomentSharingError.outboxFull {
            // Expected: moderation copies are bounded independently too.
        }

        guard let first else { throw MomentSharingError.stateUnavailable }
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.reportOutbox.firstIndex(where: { $0.id == first.id })
            else { throw MomentSharingError.stateUnavailable }
            state.reportOutbox[index].serverReportID = "report_reservation_fixture"
            state.reportOutbox[index].phase = .reserved
        }
        guard try MomentSharingStateStore.recoverExpiredReportReservation(
            itemID: first.id,
            validating: lifecycleToken,
            now: baseDate.addingTimeInterval(60)
        ),
        let recovered = try MomentSharingStateStore.load().reportOutbox.first(where: {
            $0.id == first.id
        }),
        recovered.phase == .prepared,
        recovered.serverReportID == nil
        else { throw MomentSharingError.stateUnavailable }

        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.reportOutbox.firstIndex(where: { $0.id == first.id })
            else { throw MomentSharingError.stateUnavailable }
            state.reportOutbox[index].serverReportID = "report_commit_fixture"
            state.reportOutbox[index].phase = .committing
            state.reportOutbox[index].commitStartedAt = baseDate
        }
        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(24 * 60 * 60 + 1)
        )
        let retained = try MomentSharingStateStore.load().reportOutbox
        guard retained.count == 1,
              retained[0].id == first.id,
              retained[0].moderationKeyID == "moderation-v2",
              retained[0].phase == .committing,
              let directory = SharedContainer.momentSharingCiphertextDirectoryURL,
              FileManager.default.fileExists(
                  atPath: directory.appendingPathComponent(first.ciphertextFileName).path
              )
        else { throw MomentSharingError.stateUnavailable }

        try MomentSharingStateStore.pruneLocalHistory(
            now: baseDate.addingTimeInterval(
                MomentSharingProtocol.maximumUploadLeaseSeconds
                    + MomentSharingProtocol.reportContentRetentionSeconds
                    + (2 * MomentSharingProtocol.maximumRelayClockSkewSeconds)
                    + 1
            )
        )
        guard let unresolved = try MomentSharingStateStore.load().reportOutbox.first,
              unresolved.id == first.id,
              unresolved.phase == .deliveryResultUnknown,
              !FileManager.default.fileExists(
                  atPath: directory.appendingPathComponent(first.ciphertextFileName).path
              )
        else { throw MomentSharingError.stateUnavailable }
    }

    /// Exercises retained-photo storage with a generated canonical image and
    /// the real isolated App Group/Keychain fixture. No relay request, Photo
    /// Library access, or personal image is involved.
    private static func testRetainedSentPhotoStorage(
        pairing: PairingState,
        credential: PairingCredential,
        lifecycleToken: SharingLifecycleGate.Token
    ) async throws {
        try clearMomentSharingFixture()
        defer { try? clearMomentSharingFixture() }
        writeThumbnailProgress(caseID: .handoffPreview, phase: .started)
        let preview = try MomentCanonicalPreviewBuilder.build(
            image: generatedImage(size: CGSize(width: 1_536, height: 2_048))
        )
        guard let expectedThumbnail = Self.retainedPhotoThumbnail(
            from: preview.jpeg
        ), MomentOutboxItem.isValidLocalThumbnail(expectedThumbnail),
           let thumbnailSource = CGImageSourceCreateWithData(expectedThumbnail as CFData, nil),
           let thumbnailImage = CGImageSourceCreateImageAtIndex(thumbnailSource, 0, nil),
           max(thumbnailImage.width, thumbnailImage.height) == 512,
           expectedThumbnail.count <= MomentOutboxItem.maximumLocalThumbnailBytes
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-001", MomentSharingError.stateUnavailable) }
        writeThumbnailProgress(caseID: .handoffPreview, phase: .thumbnailValidated)
        let payload = try MomentCrypto.prepare(
            canonicalJPEG: preview.jpeg, capturedAt: nil,
            pixelWidth: preview.pixelWidth, pixelHeight: preview.pixelHeight,
            context: MomentRequestContext(spaceID: pairing.spaceID!,
                senderParticipantID: pairing.participantID!, senderDeviceID: "retained_device",
                clientRequestID: UUID(), clientMomentID: UUID(), kind: .live, keyEpoch: 1),
            spaceGenerationKey: credential.roomKey!)
        let prepared = try MomentSharingStateStore.enqueue(
            payload: payload, senderPolicyVersion: 1, senderPolicyAcceptedAt: .now,
            localThumbnailJPEG: expectedThumbnail, localCaption: "生成した写真の控え",
            localDetailJPEG: preview.jpeg, validating: lifecycleToken)
        guard prepared.phase == .prepared, prepared.localCaption == "生成した写真の控え"
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-002", MomentSharingError.stateUnavailable) }
        writeThumbnailProgress(caseID: .handoffPreview, phase: .outboxLoaded)
        guard prepared.localThumbnailFileName
                == MomentOutboxItem.localThumbnailFileName(for: prepared.id),
              let detail = prepared.localDetail,
              detail.fileName == MomentOutboxItem.localDetailFileName(for: prepared.id),
              detail.sha256 == PairingCrypto.sha256(preview.jpeg),
              let detailDirectory = SharedContainer.momentSharingSentThumbnailDirectoryURL
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-003", MomentSharingError.stateUnavailable) }
        let detailURL = detailDirectory.appendingPathComponent(detail.fileName)
        guard try Data(contentsOf: detailURL) == preview.jpeg,
              preview.jpeg != expectedThumbnail,
              SharingSecureFile.hasRequiredProtectionAndBackupExclusion(detailURL),
              try MomentSharingStateStore.localDetailURL(
                itemID: prepared.id, expectedSpaceID: prepared.context.spaceID,
                validating: lifecycleToken
              ) == nil
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-004", MomentSharingError.stateUnavailable) }
        let durableJSON = try JSONEncoder().encode(prepared)
        guard var legacyJSON = try JSONSerialization.jsonObject(with: durableJSON) as? [String: Any],
              legacyJSON["localDetailJPEG"] == nil
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-005", MomentSharingError.stateUnavailable) }
        legacyJSON.removeValue(forKey: "localDetail")
        guard try JSONDecoder().decode(MomentOutboxItem.self,
            from: JSONSerialization.data(withJSONObject: legacyJSON)).localDetail == nil
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-006", MomentSharingError.stateUnavailable) }
        // Reconciliation retains this exact photo, even if a stale caller
        // supplies different optional presentation bytes on an idempotent retry.
        let replay = try MomentSharingStateStore.enqueue(
            payload: MomentPreparedPayload(
                context: prepared.context,
                ciphertext: MomentSharingStateStore.readCiphertext(for: prepared),
                ciphertextSHA256: prepared.ciphertextSHA256,
                moderationVersion: prepared.moderationVersion
            ),
            senderPolicyVersion: prepared.senderPolicyVersion,
            senderPolicyAcceptedAt: prepared.senderPolicyAcceptedAt,
            localCaption: prepared.localCaption,
            localDetailJPEG: expectedThumbnail,
            validating: lifecycleToken
        )
        // The first enqueue returns subsecond Dates; an idempotent replay is
        // decoded from the existing ISO-8601-second store. Compare all fields at
        // that persistence precision, keeping the exact JPEG check independent.
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let persisted = try decoder.decode(MomentOutboxItem.self, from: encoder.encode(prepared))
        guard replay == persisted else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-007", MomentSharingError.stateUnavailable)
        }
        guard try Data(contentsOf: detailURL) == preview.jpeg else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-007-JPEG", MomentSharingError.stateUnavailable)
        }
        writeThumbnailProgress(caseID: .handoffPreview, phase: .thumbnailReferencesValidated)
        guard MomentSharingStateStore.readLocalThumbnail(for: prepared) == expectedThumbnail
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-008", MomentSharingError.stateUnavailable) }
        writeThumbnailProgress(caseID: .handoffPreview, phase: .handoffThumbnailReadable)

        // Apply the persisted acceptance fields and ciphertext cleanup used by
        // the coordinator, then reload/prune as a foreground refresh does.
        let committedAt = Date().addingTimeInterval(1)
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.outbox.firstIndex(where: { $0.id == prepared.id })
            else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-009", MomentSharingError.stateUnavailable) }
            state.outbox[index].phase = .committed
            state.outbox[index].serverMomentID = "moment_sent_preview_fixture"
            state.outbox[index].commitStartedAt = committedAt
            state.outbox[index].committedAt = committedAt
            state.outbox[index].unreceivedExpiresAt = committedAt.addingTimeInterval(3_600)
            state.outbox[index].recipientCount = 1
            state.outbox[index].updatedAt = committedAt
        }
        try MomentSharingStateStore.removeCiphertext(for: prepared)
        try MomentSharingStateStore.pruneLocalHistory(now: committedAt)
        guard let committed = try MomentSharingStateStore.load().outbox.first(where: {
            $0.id == prepared.id
        }), committed.phase == .committed,
        MomentSharingStateStore.readLocalThumbnail(for: committed) == expectedThumbnail
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-010", MomentSharingError.stateUnavailable) }
        writeThumbnailProgress(caseID: .handoffPreview, phase: .committedThumbnailReadable)
        guard let resolved = try MomentSharingStateStore.localDetailURL(
            itemID: committed.id, expectedSpaceID: committed.context.spaceID,
            validating: lifecycleToken
        ), try Data(contentsOf: resolved) == preview.jpeg,
        try MomentSharingStateStore.localDetailURL(
            itemID: committed.id, expectedSpaceID: "another_space",
            validating: lifecycleToken
        ) == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-011", MomentSharingError.stateUnavailable) }
        try SharingSecureFile.write(expectedThumbnail, to: resolved)
        guard try MomentSharingStateStore.localDetailURL(
            itemID: committed.id, expectedSpaceID: committed.context.spaceID,
            validating: lifecycleToken
        ) == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-012", MomentSharingError.stateUnavailable) }
        try SharingSecureFile.write(preview.jpeg, to: resolved)
        // Rechecking the same current record may recover after the file is
        // readable again; it must still resolve and validate the original JPEG.
        guard let recovered = try MomentSharingStateStore.localDetailURL(
            itemID: committed.id, expectedSpaceID: committed.context.spaceID,
            validating: lifecycleToken
        ), recovered == resolved, try Data(contentsOf: recovered) == preview.jpeg
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-013", MomentSharingError.stateUnavailable) }
        let expiry = committed.createdAt.addingTimeInterval(30 * 24 * 60 * 60 + 1)
        // A late status update keeps the ledger, not the full-detail photo.
        _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
            guard let index = state.outbox.firstIndex(where: { $0.id == committed.id }) else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-014", MomentSharingError.stateUnavailable)
            }
            state.outbox[index].updatedAt = expiry
        }
        guard try MomentSharingStateStore.localDetailURL(
            itemID: committed.id, expectedSpaceID: committed.context.spaceID,
            validating: lifecycleToken, now: expiry
        ) == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-015", MomentSharingError.stateUnavailable) }
        try MomentSharingStateStore.pruneLocalHistory(now: expiry)
        guard !FileManager.default.fileExists(atPath: resolved.path),
              let retained = try MomentSharingStateStore.load().outbox.first(where: { $0.id == committed.id }),
              retained.localDetail == nil,
              retained.localThumbnailFileName == committed.localThumbnailFileName
        else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("DUP-RS-016", MomentSharingError.stateUnavailable)
        }
        try verifySentDetailDeletion(jpeg: preview.jpeg, lifecycleToken: lifecycleToken)
    }

    private static func verifySentDetailDeletion(
        jpeg: Data, lifecycleToken: SharingLifecycleGate.Token
    ) throws {
        func enqueue(detailJPEG: Data? = nil) throws -> MomentOutboxItem {
            let payload = try MomentCrypto.prepare(
                canonicalJPEG: jpeg, capturedAt: nil, pixelWidth: 1_536, pixelHeight: 2_048,
                context: MomentRequestContext(
                    spaceID: "detail_cleanup_fixture", senderParticipantID: "sender_fixture",
                    senderDeviceID: "device_fixture", clientRequestID: UUID(),
                    clientMomentID: UUID(), kind: .live, keyEpoch: 1
                ), spaceGenerationKey: Data(repeating: 0x41, count: 32)
            )
            return try MomentSharingStateStore.enqueue(
                payload: payload, senderPolicyVersion: 1, senderPolicyAcceptedAt: .now,
                localDetailJPEG: detailJPEG ?? jpeg, validating: lifecycleToken
            )
        }
        let withoutDetail = try enqueue(detailJPEG: Data([0xff, 0xd8]))
        guard withoutDetail.phase == .prepared, withoutDetail.localDetail == nil,
              try MomentSharingStateStore.readCiphertext(for: withoutDetail).count > 100
        else { throw MomentSharingError.stateUnavailable }
        try MomentSharingStateStore.discardPendingOutbox(validating: lifecycleToken)
        for action in 0..<3 {
            let item = try enqueue()
            guard let detail = item.localDetail,
                  let directory = SharedContainer.momentSharingSentThumbnailDirectoryURL
            else { throw MomentSharingError.stateUnavailable }
            let url = directory.appendingPathComponent(detail.fileName)
            switch action {
            case 0:
                try MomentSharingStateStore.discardPendingOutbox(validating: lifecycleToken)
            case 1:
                try MomentSharingStateStore.markOutboxFailed(
                    itemID: item.id, code: "invalid-payload", validating: lifecycleToken
                )
                try MomentSharingStateStore.discardFailedOutbox(validating: lifecycleToken)
            default:
                let acceptedAt = Date()
                _ = try MomentSharingStateStore.mutate(validating: lifecycleToken) { state in
                    guard let index = state.outbox.firstIndex(where: { $0.id == item.id }) else {
                        throw MomentSharingError.stateUnavailable
                    }
                    state.outbox[index].phase = .committed
                    state.outbox[index].serverMomentID = "detail_committed_fixture"
                    state.outbox[index].commitStartedAt = acceptedAt
                    state.outbox[index].committedAt = acceptedAt
                    state.outbox[index].unreceivedExpiresAt = acceptedAt.addingTimeInterval(3_600)
                    state.outbox[index].recipientCount = 1
                    state.outbox[index].updatedAt = acceptedAt
                }
                try MomentSharingStateStore.enterReportOnlyMode(
                    until: Date().addingTimeInterval(3_600), validating: lifecycleToken
                )
            }
            guard !FileManager.default.fileExists(atPath: url.path),
                  try MomentSharingStateStore.localDetailURL(
                    itemID: item.id, expectedSpaceID: item.context.spaceID,
                    validating: lifecycleToken
                  ) == nil
            else { throw MomentSharingError.stateUnavailable }
        }
    }

    private static func clearMomentSharingFixture() throws {
        try SharingLifecycleGate.withExclusive {
            for url in [
                SharedContainer.momentSharingStateURL,
                SharedContainer.momentSharingCiphertextDirectoryURL,
                SharedContainer.momentSharingReceivedDirectoryURL,
                SharedContainer.momentSharingSentThumbnailDirectoryURL,
                SharedContainer.momentShareHandoffReportOnlyMarkerURL
            ].compactMap({ $0 }) where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func retainedPhotoThumbnail(from canonicalJPEG: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(
            canonicalJPEG as CFData,
            nil
        ) else { return nil }
        for candidate in [(512, 0.72), (384, 0.72), (240, 0.72), (160, 0.60)] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: candidate.0
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                options as CFDictionary
            ) else { continue }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { continue }
            CGImageDestinationAddImage(
                destination,
                image,
                [kCGImageDestinationLossyCompressionQuality: candidate.1]
                    as CFDictionary
            )
            guard CGImageDestinationFinalize(destination) else { continue }
            let result = output as Data
            if result.count <= MomentOutboxItem.maximumLocalThumbnailBytes {
                return result
            }
        }
        return nil
    }

    private static func generatedImage(
        size: CGSize = CGSize(width: 96, height: 72)
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(
            size: size,
            format: format
        ).image { context in
            let scaleX = size.width / 96
            let scaleY = size.height / 72
            func scaled(_ rect: CGRect) -> CGRect {
                CGRect(
                    x: rect.minX * scaleX,
                    y: rect.minY * scaleY,
                    width: rect.width * scaleX,
                    height: rect.height * scaleY
                )
            }
            UIColor(red: 0.08, green: 0.16, blue: 0.28, alpha: 1).setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.92, green: 0.24, blue: 0.12, alpha: 1).setFill()
            context.cgContext.fill(scaled(CGRect(x: 3, y: 5, width: 31, height: 19)))
            UIColor(red: 0.12, green: 0.78, blue: 0.34, alpha: 1).setFill()
            context.cgContext.fill(scaled(CGRect(x: 51, y: 11, width: 38, height: 47)))
            UIColor(red: 0.94, green: 0.86, blue: 0.18, alpha: 1).setFill()
            context.cgContext.fill(scaled(CGRect(x: 17, y: 49, width: 23, height: 13)))
        }
    }

    /// Adds fixed synthetic APPn/COM segments without using any device or photo
    /// metadata. The Moment encoder must remove every segment byte-for-byte.
    private static func momentJPEGWithSyntheticPrivateMetadata(_ jpeg: Data) throws -> Data {
        guard jpeg.count >= 4,
              jpeg[0] == 0xFF,
              jpeg[1] == 0xD8,
              jpeg[jpeg.count - 2] == 0xFF,
              jpeg[jpeg.count - 1] == 0xD9
        else {
            throw MomentSharingError.invalidPayload
        }
        let segments = try momentSyntheticPrivateMetadataSegments()
        var result = Data([0xFF, 0xD8])
        // Exercise both the ordinary header and markers found after entropy
        // data but before EOI. The latter prevents an SOS-to-EOF shortcut from
        // silently accepting private metadata between scans.
        result.append(segments)
        result.append(contentsOf: jpeg.dropFirst(2).dropLast(2))
        result.append(segments)
        result.append(contentsOf: [0xFF, 0xD9])
        return result
    }

    private static func momentSyntheticPrivateMetadataSegments() throws -> Data {
        var result = Data()
        for (marker, payload) in [
            (UInt8(0xE0), Array("JFIF\u{0}runtime-private".utf8)),
            (UInt8(0xE1), Array("Exif\u{0}\u{0}runtime".utf8)),
            (UInt8(0xE3), Array("runtime-unknown-app".utf8)),
            (UInt8(0xED), Array("Photoshop 3.0\u{0}runtime".utf8)),
            (UInt8(0xFE), Array("runtime-comment".utf8))
        ] {
            let length = payload.count + 2
            guard length <= Int(UInt16.max) else {
                throw MomentSharingError.invalidPayload
            }
            result.append(0xFF)
            result.append(marker)
            result.append(UInt8((length >> 8) & 0xFF))
            result.append(UInt8(length & 0xFF))
            result.append(contentsOf: payload)
        }
        return result
    }

    private static func legacyNormalizedImage(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up || image.scale != 1 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private static func rgba(_ image: UIImage) throws -> (Int, Int, [UInt8]) {
        guard let source = image.cgImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        else { throw DailySharingError.canonicalEncodingFailed }
        var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let rendered = bytes.withUnsafeMutableBytes {
            (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: source.width,
                height: source.height,
                bitsPerComponent: 8,
                bytesPerRow: source.width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(
                source,
                in: CGRect(x: 0, y: 0, width: source.width, height: source.height)
            )
            return true
        }
        guard rendered else { throw DailySharingError.canonicalEncodingFailed }
        return (source.width, source.height, bytes)
    }

    private static func testNormalizerParity() throws {
        guard let source = generatedImage().cgImage else {
            throw DailySharingError.canonicalEncodingFailed
        }
        let orientations: [UIImage.Orientation] = [
            .up, .down, .left, .right,
            .upMirrored, .downMirrored, .leftMirrored, .rightMirrored
        ]
        for scale in [CGFloat(1), CGFloat(2), CGFloat(3)] {
            for orientation in orientations {
                let input = UIImage(cgImage: source, scale: scale, orientation: orientation)
                let expected = try rgba(legacyNormalizedImage(input))
                let actual = try rgba(WidgetSourceImageNormalizer.normalizedUIImage(input))
                guard expected.0 == actual.0, expected.1 == actual.1,
                      expected.2.count == actual.2.count
                else { throw DailySharingError.invalidLocalManifest }
                var maximumDifference = 0
                var totalDifference = 0
                for (lhs, rhs) in zip(expected.2, actual.2) {
                    let difference = abs(Int(lhs) - Int(rhs))
                    maximumDifference = max(maximumDifference, difference)
                    totalDifference += difference
                }
                let mean = Double(totalDifference) / Double(max(1, expected.2.count))
                guard maximumDifference <= 2, mean <= 0.5 else {
                    throw DailySharingError.invalidLocalManifest
                }
            }
        }
    }

    private static func testCanonicalPrivacyAndBudget() throws {
        try testSharingRectQuantization()
        guard !CanonicalPreviewBuilder.automaticNetworkAccessAllowed else {
            throw DailySharingError.localPhotoUnavailable
        }
        let image = generatedImage(size: CGSize(width: 1_200, height: 1_200))
        guard let source = image.cgImage else {
            throw DailySharingError.canonicalEncodingFailed
        }
        let sourceSize = WidgetSourcePixelSize(width: source.width, height: source.height)
        let plans = WidgetRenderPlanner.plans(
            visionBoundingBox: nil,
            sourcePixelSize: sourceSize
        )
        let preview = try CanonicalPreviewBuilder.runtimeSelfTestPreview(
            image: image,
            renderPlans: plans,
            diagnosticCase: .canonicalLocalOnlyPrivacyBudget
        )
        let plainHash = preview.plaintextSHA256.base64URLEncodedString()
        try CanonicalPreviewBuilder.validateReceivedJPEG(
            preview.jpeg,
            binding: preview.binding,
            expectedPlaintextSHA256: plainHash
        )
        let tamperedProfileJPEG = try CanonicalPreviewBuilder
            .runtimeSelfTestJPEGWithTamperedColorProfile(preview.jpeg)
        var rejectedTamperedProfile = false
        do {
            try CanonicalPreviewBuilder.validateReceivedJPEG(
                tamperedProfileJPEG,
                binding: preview.binding,
                expectedPlaintextSHA256: PairingCrypto.sha256(tamperedProfileJPEG)
                    .base64URLEncodedString()
            )
        } catch DailySharingError.invalidSharedManifest {
            rejectedTamperedProfile = true
        }
        guard rejectedTamperedProfile else {
            throw DailySharingError.invalidSharedManifest
        }
        let aad = try DailySharingCrypto.mediaAAD(
            spaceID: opaque(1),
            sourceID: opaque(2),
            publisherMemberID: opaque(3),
            generationID: opaque(4),
            shareDayKey: 20_682,
            mediaID: opaque(5),
            mediaBindingHash: try preview.binding.bindingHash()
        )
        let roomKey = Data(repeating: 0xA5, count: 32)
        let ciphertext = try DailySharingCrypto.sealMedia(
            preview.jpeg,
            roomKey: roomKey,
            aad: aad
        )
        guard ciphertext.count <= DailySharingProtocol.maximumMediaCiphertextBytes,
              try DailySharingCrypto.openMedia(
                ciphertext,
                roomKey: roomKey,
                aad: aad
              ) == preview.jpeg
        else { throw DailySharingError.canonicalEncodingFailed }
    }

    private static func testSharingRectQuantization() throws {
        let scale = DailySharingProtocol.coordinateScale
        let edge = SharingNormalizedRect(
            WidgetRenderRect(
                CGRect(x: 0.0546875, y: 0.03125, width: 0.9453125, height: 0.96875)
            )
        )
        guard edge.isValid,
              edge.x + edge.width == scale,
              edge.y + edge.height == scale
        else { throw DailySharingError.invalidSharedManifest }

        // Deterministic edge-clamped fuzz: every source rect reaches exactly
        // one or both unit-square edges and must survive fixed-point encoding
        // without independently-rounded origin/extent overflow.
        for index in 1...512 {
            let x = Double((index * 7_919) % 900_000) / Double(scale)
            let y = Double((index * 104_729) % 900_000) / Double(scale)
            let reachesRightEdge = index.isMultiple(of: 2)
            let reachesBottomEdge = index.isMultiple(of: 3)
            let width = reachesRightEdge ? 1 - x : max(0.000_01, (1 - x) * 0.731_257)
            let height = reachesBottomEdge ? 1 - y : max(0.000_01, (1 - y) * 0.619_873)
            let rect = SharingNormalizedRect(
                WidgetRenderRect(CGRect(x: x, y: y, width: width, height: height))
            )
            guard rect.isValid,
                  rect.x + rect.width <= scale,
                  rect.y + rect.height <= scale,
                  !reachesRightEdge || rect.x + rect.width == scale,
                  !reachesBottomEdge || rect.y + rect.height == scale
            else { throw DailySharingError.invalidSharedManifest }
        }
    }

    private static func testLegacyWidgetCacheMigration() throws {
        guard let root = SharedContainer.containerURL else {
            throw DailySharingError.stateUnavailable
        }
        let directory = root.appendingPathComponent(
            ".sharing-runtime-widget-v5-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        let modificationDate = Date(timeIntervalSince1970: 1_700_000_000)
        let record = AssetRecord(
            localIdentifier: "runtime-v5-local-photo",
            creationDate: modificationDate,
            sourceModificationDate: modificationDate,
            sourceModificationDateWasCaptured: true,
            isFavorite: true,
            isScreenshot: false,
            burstIdentifier: nil,
            cat: CatDetection(
                detected: true,
                confidence: 0.99,
                boundingBox: nil,
                areaRatio: 0.5,
                catCount: 1
            ),
            analysisStatus: .detected,
            analysisFingerprint: "runtime-v5-analysis"
        )
        let oldFilenames = WidgetCacheFilenames(
            small: "asset-cat-aware-full-bleed-v5-small-runtime.jpg",
            medium: "asset-cat-aware-full-bleed-v5-medium-runtime.jpg",
            large: "asset-cat-aware-full-bleed-v5-large-runtime.jpg"
        )
        guard WidgetCacheBuilder.runtimeSelfTestCurrentCacheFilenames(for: record)
                != oldFilenames
        else { throw DailySharingError.stateUnavailable }
        let fileBytes = Dictionary(uniqueKeysWithValues: oldFilenames.all.enumerated().map {
            ($0.element, Data(repeating: UInt8(0x31 + $0.offset), count: 128))
        })
        for (filename, data) in fileBytes {
            try SharingSecureFile.write(
                data,
                to: directory.appendingPathComponent(filename, isDirectory: false)
            )
        }
        let manifest = WidgetManifest(
            items: [WidgetManifestItem(
                localIdentifier: record.localIdentifier,
                cacheFilename: oldFilenames.small,
                cacheFilenames: oldFilenames,
                scheduledDate: modificationDate,
                rendererVersion: "cat-aware-full-bleed-v5",
                sourcePixelSize: nil,
                renderPlans: nil,
                sourceModificationDate: modificationDate
            )],
            generatedAt: modificationDate
        )
        let manifestURL = directory.appendingPathComponent("manifest.json", isDirectory: false)
        try AtomicJSON.write(manifest, to: manifestURL)
        let originalManifestBytes = try Data(contentsOf: manifestURL)

        // A missing family and a known modification mismatch must not qualify.
        let missingURL = directory.appendingPathComponent(oldFilenames.medium, isDirectory: false)
        try FileManager.default.removeItem(at: missingURL)
        guard WidgetCacheBuilder.runtimeSelfTestRetainedActiveManifestIfPhotoUnavailable(
            manifest,
            record: record,
            cacheDirectory: directory
        ) == nil else { throw DailySharingError.stateUnavailable }
        guard let restoredMedium = fileBytes[oldFilenames.medium] else {
            throw DailySharingError.stateUnavailable
        }
        try SharingSecureFile.write(restoredMedium, to: missingURL)
        var editedRecord = record
        editedRecord.sourceModificationDate = modificationDate.addingTimeInterval(1)
        guard WidgetCacheBuilder.runtimeSelfTestRetainedActiveManifestIfPhotoUnavailable(
            manifest,
            record: editedRecord,
            cacheDirectory: directory
        ) == nil else { throw DailySharingError.stateUnavailable }

        let familyFilesAreUnchanged = try oldFilenames.all.allSatisfy { filename in
            guard let expected = fileBytes[filename] else { return false }
            return try Data(contentsOf: directory.appendingPathComponent(filename)) == expected
        }
        guard let retained = WidgetCacheBuilder
            .runtimeSelfTestRetainedActiveManifestIfPhotoUnavailable(
                manifest,
                record: record,
                cacheDirectory: directory
            ),
              retained.manifest == manifest,
              retained.selectedIdentifiers == [record.localIdentifier],
              try Data(contentsOf: manifestURL) == originalManifestBytes,
              familyFilesAreUnchanged
        else { throw DailySharingError.stateUnavailable }

        do {
            _ = try DailyManifestFreezer.freeze(
                retained.manifest,
                localDayKey: 20_682,
                now: modificationDate
            )
            throw DailySharingError.stateUnavailable
        } catch DailySharingError.invalidLocalManifest {
            // Personal v5 bytes remain active; sharing keeps its prior day.
        }
        try testPersonalWidgetFallbackRendering()
        try testPersonalWidgetBootstrapCache(record: record, directory: directory, now: modificationDate)
    }

    private static func testPersonalWidgetBootstrapCache(
        record: AssetRecord, directory: URL, now: Date
    ) throws {
        let filenames = WidgetCacheBuilder.runtimeSelfTestCurrentCacheFilenames(for: record)
        let sourceSize = WidgetSourcePixelSize(width: 32, height: 32)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        guard let jpeg = image.jpegData(compressionQuality: 0.8) else {
            throw DailySharingError.canonicalEncodingFailed
        }
        for filename in filenames.all {
            try SharingSecureFile.write(jpeg, to: directory.appendingPathComponent(filename))
        }
        let item = WidgetManifestItem(
            localIdentifier: record.localIdentifier, cacheFilename: filenames.small,
            cacheFilenames: filenames, scheduledDate: now,
            rendererVersion: WidgetRenderPlanner.rendererVersion, sourcePixelSize: sourceSize,
            renderPlans: WidgetRenderPlanner.plans(
                visionBoundingBox: record.cat.boundingBox?.cgRect, sourcePixelSize: sourceSize),
            sourceModificationDate: record.sourceModificationDate)
        let manifest = WidgetManifest(items: [item], generatedAt: now)
        // None of the first thirty eligible records has a prepared JPEG. The
        // migration adapter must find the cached record beyond that probe limit.
        let uncached: [AssetRecord] = (0..<30).map { index in
            var value = record
            value.localIdentifier = "runtime-bootstrap-uncached-\(index)"
            return value
        }
        let adopted = WidgetCacheBuilder.personalBootstrapCandidates(
            from: uncached + [record], manifest: manifest, cacheDirectory: directory, now: now)
        guard adopted.count == 1, adopted[0].item == item,
              adopted[0].creationDate == record.creationDate,
              adopted[0].isFavorite == record.isFavorite,
              adopted[0].isSaved == record.liked,
              adopted[0].preparedAt == now,
              WidgetCacheBuilder.personalBootstrapCandidates(
                from: uncached, manifest: manifest, cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }

        // After an empty compatibility manifest was written, the same current
        // three JPEGs can still restore display without inventing lost geometry.
        let recovered = WidgetCacheBuilder.runtimeSelfTestRecoveredPersonalCache(
            from: uncached + [record], cacheDirectory: directory, now: now)
        guard recovered.count == 1, recovered[0].item.localIdentifier == record.localIdentifier,
              recovered[0].item.cacheFilenames == filenames,
              recovered[0].item.sourceModificationDate == record.sourceModificationDate,
              recovered[0].item.sourcePixelSize == nil, recovered[0].item.renderPlans == nil,
              WidgetCacheBuilder.runtimeSelfTestRecoveredPersonalCache(
                from: uncached, cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }

        var edited = record
        edited.sourceModificationDate = now.addingTimeInterval(1)
        var changedBox = record
        changedBox.cat.boundingBox = NormalizedRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)
        var changedAnalysis = record
        changedAnalysis.analysisFingerprint += "-changed"
        for changed in [edited, changedBox, changedAnalysis] {
            guard WidgetCacheBuilder.personalBootstrapCandidates(
                from: [changed], manifest: manifest, cacheDirectory: directory, now: now).isEmpty
                && WidgetCacheBuilder.runtimeSelfTestRecoveredPersonalCache(
                    from: [changed], cacheDirectory: directory, now: now).isEmpty
            else { throw DailySharingError.stateUnavailable }
        }
        var oldRenderer = item
        oldRenderer.rendererVersion = "unknown-v99"
        guard WidgetCacheBuilder.personalBootstrapCandidates(
            from: [record], manifest: WidgetManifest(items: [oldRenderer], generatedAt: now),
            cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }
        try FileManager.default.removeItem(at: directory.appendingPathComponent(filenames.large))
        guard WidgetCacheBuilder.personalBootstrapCandidates(
            from: [record], manifest: manifest, cacheDirectory: directory, now: now).isEmpty
            && WidgetCacheBuilder.runtimeSelfTestRecoveredPersonalCache(
                from: [record], cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }
        try Data([0xff, 0xd8, 0xff, 0xe0, 0, 2, 0xff, 0xd9]).write(
            to: directory.appendingPathComponent(filenames.large))
        guard WidgetCacheBuilder.runtimeSelfTestRecoveredPersonalCache(
            from: [record], cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }

        // Build 166 can still have an active v5 manifest. Its readable photos
        // remain displayable, while obsolete sharing geometry must be cleared.
        let v5Filenames = WidgetCacheFilenames(
            small: "asset-cat-aware-full-bleed-v5-small-bootstrap.jpg",
            medium: "asset-cat-aware-full-bleed-v5-medium-bootstrap.jpg",
            large: "asset-cat-aware-full-bleed-v5-large-bootstrap.jpg")
        for filename in v5Filenames.all {
            try SharingSecureFile.write(jpeg, to: directory.appendingPathComponent(filename))
        }
        var v5Item = item
        v5Item.cacheFilename = v5Filenames.small
        v5Item.cacheFilenames = v5Filenames
        v5Item.rendererVersion = "cat-aware-full-bleed-v5"
        let v5Manifest = WidgetManifest(items: [v5Item], generatedAt: now)
        let v5Adopted = WidgetCacheBuilder.personalBootstrapCandidates(
            from: uncached + [record], manifest: v5Manifest, cacheDirectory: directory, now: now)
        var displayOnly = v5Item
        displayOnly.rendererVersion = nil
        displayOnly.sourcePixelSize = nil
        displayOnly.renderPlans = nil
        guard v5Adopted.count == 1, v5Adopted[0].item == displayOnly,
              WidgetCacheBuilder.personalBootstrapCandidates(
                from: [edited], manifest: v5Manifest, cacheDirectory: directory, now: now).isEmpty,
              WidgetCacheBuilder.personalBootstrapCandidates(
                from: uncached, manifest: v5Manifest, cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }
        // JPEG framing alone must not qualify a damaged old cache for adoption.
        try SharingSecureFile.write(Data([0xff, 0xd8, 0xff, 0xe0, 0, 2, 0xff, 0xd9]),
            to: directory.appendingPathComponent(v5Filenames.medium))
        guard WidgetCacheBuilder.personalBootstrapCandidates(
            from: [record], manifest: v5Manifest, cacheDirectory: directory, now: now).isEmpty
        else { throw DailySharingError.stateUnavailable }
    }

    private static func testPersonalWidgetFallbackRendering() throws {
        // The right half stands in for an off-center cat. A centered crop shows
        // red at its first quarter; the cat-focused crop shows green there.
        // These are generated pixels, not claims about real-photo composition.
        let sourceSize = WidgetSourcePixelSize(width: 2_000, height: 1_000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(
            size: CGSize(width: CGFloat(sourceSize.width), height: CGFloat(sourceSize.height)),
            format: format
        ).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1_000, height: 1_000))
            UIColor.green.setFill()
            context.fill(CGRect(x: 1_000, y: 0, width: 1_000, height: 1_000))
        }
        let cases: [(box: CGRect?, focusesCat: Bool)] = [
            (CGRect(x: 0.51, y: 0.30, width: 0.46, height: 0.40), true), // Margin only exceeds.
            (CGRect(x: 0.45, y: 0.20, width: 0.55, height: 0.60), true), // Cat itself exceeds.
            (nil, false),
            (CGRect(x: CGFloat.nan, y: 0.20, width: 0.40, height: 0.40), false),
        ]
        for testCase in cases {
            try autoreleasepool {
                let plans = WidgetRenderPlanner.plans(
                    visionBoundingBox: testCase.box,
                    sourcePixelSize: sourceSize
                )
                for variant in WidgetImageVariant.allCases {
                    let plan = plans.plan(for: variant)
                    if variant != .medium {
                        guard plan.compositionMode == .blurredFitFallback,
                              plan.sourceRect == .fullSource
                        else { throw DailySharingError.invalidLocalManifest }
                    }
                    guard let jpeg = WidgetCacheBuilder.runtimeSelfTestPersonalWidgetJPEG(
                        image: image,
                        renderPlan: plan,
                        catBoundingBox: testCase.box,
                        variant: variant
                    ), jpeg.count <= variant.maximumJPEGByteCount,
                          let decoded = UIImage(data: jpeg)
                    else { throw DailySharingError.canonicalEncodingFailed }
                    let (width, height, pixels) = try rgba(decoded)
                    guard width == variant.pixelWidth, height == variant.pixelHeight else {
                        throw DailySharingError.canonicalEncodingFailed
                    }
                    let left = ((height / 2) * width + width / 4) * 4
                    let right = ((height / 2) * width + width * 3 / 4) * 4
                    let shouldFocus = testCase.focusesCat && variant != .medium
                    let leftDifference = Int(pixels[left + 1]) - Int(pixels[left])
                    guard (shouldFocus ? leftDifference > 100 : leftDifference < -100),
                          Int(pixels[right + 1]) - Int(pixels[right]) > 100
                    else { throw DailySharingError.canonicalEncodingFailed }
                    for (x, y) in [(1, 1), (width - 2, 1), (1, height - 2), (width - 2, height - 2)] {
                        let pixel = (y * width + x) * 4
                        guard Int(pixels[pixel]) + Int(pixels[pixel + 1]) > 200,
                              pixels[pixel + 3] == 255
                        else { throw DailySharingError.canonicalEncodingFailed }
                    }
                }

                // Local display resolution must not leak into the persisted
                // canonical plan or the existing sharing freezer's geometry.
                let date = Date(timeIntervalSince1970: 1_700_000_000)
                let manifest = WidgetManifest(items: [WidgetManifestItem(
                    localIdentifier: "runtime-personal-crop",
                    cacheFilename: "runtime-personal-crop.jpg",
                    scheduledDate: date,
                    rendererVersion: WidgetRenderPlanner.rendererVersion,
                    sourcePixelSize: sourceSize,
                    renderPlans: plans,
                    sourceModificationDate: date
                )], generatedAt: date)
                let frozen = try DailyManifestFreezer.freeze(manifest, localDayKey: 20_682, now: date)
                guard frozen.media.count == 1,
                      frozen.media[0].frozen.renderPlans == plans,
                      frozen.media[0].frozen.sourcePixelSize == sourceSize,
                      manifest.items[0].renderPlans == plans
                else { throw DailySharingError.invalidLocalManifest }
            }
        }
    }


    private static func makeStoreFixture() throws -> StoreFixture {
        let initial = try PairingInstallationGuard.bootstrap()
        guard initial.state.phase == .unpaired else {
            throw PairingError.stateUnavailable
        }
        // The DEBUG launch is intentionally repeatable on the same simulator.
        // Remove only sharing state/ciphertext left by an interrupted earlier
        // self-test; the normal personal Widget evidence is outside this tree.
        _ = try PairingInstallationGuard.resetLocalSharing(
            expectedState: initial.state,
            lifecycleToken: initial.lifecycleToken,
            message: nil
        )
        let bootstrap = try PairingInstallationGuard.bootstrap()
        guard bootstrap.state.phase == .unpaired else {
            throw PairingError.stateUnavailable
        }
        let spaceID = opaque(11)
        let memberID = opaque(12)
        let peerMemberID = opaque(13)
        let ownSourceID = opaque(14)
        let acquisition = try DailySharingStateStore.acquireSyncLease(
            spaceID: spaceID,
            memberID: memberID,
            lifecycleToken: bootstrap.lifecycleToken
        )
        guard case .acquired(let lease) = acquisition else {
            throw DailySharingError.stateChanged
        }
        var state = try DailySharingStateStore.load(
            spaceID: spaceID,
            memberID: memberID,
            lease: lease
        )
        guard state.storageRevision == 0 else {
            lease.release()
            throw DailySharingError.stateChanged
        }
        state.ownSourceID = ownSourceID
        state = try DailySharingStateStore.save(
            state,
            expectedStorageRevision: state.storageRevision,
            lease: lease
        )
        guard case .busy(let retryAt) = try DailySharingStateStore.acquireSyncLease(
            spaceID: spaceID,
            memberID: memberID,
            lifecycleToken: bootstrap.lifecycleToken
        ), retryAt > .now else {
            lease.release()
            throw DailySharingError.stateChanged
        }
        try lease.renew()
        guard case .busy(let renewedRetryAt) = try DailySharingStateStore.acquireSyncLease(
            spaceID: spaceID,
            memberID: memberID,
            lifecycleToken: bootstrap.lifecycleToken
        ), renewedRetryAt > .now else {
            lease.release()
            throw DailySharingError.stateChanged
        }
        return StoreFixture(
            lifecycleToken: bootstrap.lifecycleToken,
            installationMarker: bootstrap.state.installationMarker,
            spaceID: spaceID,
            memberID: memberID,
            peerMemberID: peerMemberID,
            ownSourceID: ownSourceID,
            ownGenerationID: opaque(15),
            ownAttemptID: opaque(16),
            ownMediaID: opaque(17),
            lease: lease,
            state: state,
            leaseChecksPassed: true
        )
    }

    private static func testStoreCASHighWaterAndAnchor(
        _ fixture: inout StoreFixture
    ) throws {
        let stale = fixture.state
        fixture.state.lastSyncAt = .now
        fixture.state = try DailySharingStateStore.save(
            fixture.state,
            expectedStorageRevision: fixture.state.storageRevision,
            lease: fixture.lease
        )
        do {
            _ = try DailySharingStateStore.save(
                stale,
                expectedStorageRevision: stale.storageRevision,
                lease: fixture.lease
            )
            throw DailySharingError.stateUnavailable
        } catch DailySharingError.stateChanged {
            // Expected CAS loser.
        }

    }


    private static func testPartialDownloadAndTamper(
        _ fixture: inout StoreFixture
    ) throws {
        let sourceID = opaque(21)
        let generationID = opaque(22)
        let attemptID = opaque(23)
        let mediaID = opaque(24)
        let manifest = Data(repeating: 0x53, count: 29)
        let media = Data(repeating: 0x64, count: 29)
        let anchor = ((Int(Date().timeIntervalSince1970) / 1_200) + 2) * 1_200
        let draft = InboundDownloadDraft(
            sourceID: sourceID,
            publisherMemberID: fixture.peerMemberID,
            shareDayKey: 20_682,
            revision: 1,
            generationID: generationID,
            prepareAttemptID: attemptID,
            prepareAttemptRevision: 1,
            reservedRevision: 1,
            rotationAnchorUTC: anchor,
            uniqueMediaCount: 1,
            manifestCiphertextSize: manifest.count,
            manifestCiphertextSHA256: PairingCrypto.sha256(manifest)
                .base64URLEncodedString(),
            media: [InboundDownloadMedia(
                mediaID: mediaID,
                ciphertextSize: media.count,
                ciphertextSHA256: PairingCrypto.sha256(media).base64URLEncodedString()
            )],
            stagingDirectoryName: ".download-\(sourceID)-\(generationID)",
            manifestVerified: false,
            completedMediaIDs: [],
            startedAt: .now
        )
        fixture.state = try DailySharingStateStore.beginInboundDownload(
            expectedState: fixture.state,
            candidate: draft,
            lease: fixture.lease
        )
        fixture.state = try DailySharingStateStore.stageVerifiedInboundManifest(
            manifest,
            expectedState: fixture.state,
            sourceID: sourceID,
            lease: fixture.lease
        )
        fixture.state = try DailySharingStateStore.stageVerifiedInboundMedia(
            media,
            mediaID: mediaID,
            expectedState: fixture.state,
            sourceID: sourceID,
            lease: fixture.lease
        )
        guard let persisted = fixture.state.inboundDownloadBySource[sourceID],
              try DailySharingStateStore.readInboundDraftMedia(
                persisted,
                media: persisted.media[0],
                lease: fixture.lease
              ) == media,
              let root = SharedContainer.sharingInboundDirectoryURL
        else { throw DailySharingError.stateUnavailable }
        let mediaURL = root
            .appendingPathComponent(persisted.stagingDirectoryName, isDirectory: true)
            .appendingPathComponent("\(mediaID).enc", isDirectory: false)
        try Data(repeating: 0xFF, count: media.count).write(to: mediaURL, options: .atomic)
        guard try DailySharingStateStore.readInboundDraftMedia(
            persisted,
            media: persisted.media[0],
            lease: fixture.lease
        ) == nil else { throw DailySharingError.invalidCiphertext }
        fixture.state = try DailySharingStateStore.stageVerifiedInboundMedia(
            media,
            mediaID: mediaID,
            expectedState: fixture.state,
            sourceID: sourceID,
            lease: fixture.lease
        )
        guard let repaired = fixture.state.inboundDownloadBySource[sourceID],
              try DailySharingStateStore.readInboundDraftMedia(
                repaired,
                media: persisted.media[0],
                lease: fixture.lease
              ) == media
        else { throw DailySharingError.stateUnavailable }
        fixture.state = try DailySharingStateStore.finalizeInboundDownload(
            expectedState: fixture.state,
            sourceID: sourceID,
            lease: fixture.lease,
            now: Date(timeIntervalSince1970: TimeInterval(anchor - 1))
        )
        guard fixture.state.inboundDownloadBySource[sourceID] == nil,
              fixture.state.inboundPendingBySource[sourceID] != nil,
              fixture.state.inboundHighWaterBySource[sourceID] != nil,
              fixture.state.inboundActiveBySource[sourceID] == nil
        else { throw DailySharingError.stateUnavailable }
    }


    private static func finishLeaseChecks(
        _ fixture: inout StoreFixture
    ) async throws {
        guard fixture.leaseChecksPassed else { throw DailySharingError.stateChanged }
        let busy = try DailySharingStateStore.acquireSyncLease(
            spaceID: fixture.spaceID, memberID: fixture.memberID,
            lifecycleToken: fixture.lifecycleToken)
        guard case .busy = busy else { throw DailySharingError.stateChanged }
        fixture.lease.release()
        let acquisition = try DailySharingStateStore.acquireSyncLease(
            spaceID: fixture.spaceID,
            memberID: fixture.memberID,
            lifecycleToken: fixture.lifecycleToken
        )
        guard case .acquired(let replacement) = acquisition else {
            throw DailySharingError.stateChanged
        }
        replacement.release()
    }

    private static func testTerminalPurge(_ fixture: StoreFixture) async throws {
        let snapshot = try PairingStateStore.beginOperation()
        guard let unpaired = snapshot.state,
              unpaired.phase == .unpaired,
              let directory = SharedContainer.sharingOutboundDirectoryURL
        else { throw PairingError.stateUnavailable }

        let keychainProbe = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: true
        )
        let peerCredential = PairingCrypto.makeCredential(
            installationMarker: unpaired.installationMarker,
            includesInvitationSecret: false,
            includesRoomKey: false
        )
        let localMember = PairingMemberIdentity(
            memberID: opaque(41),
            participantID: keychainProbe.participantIDString,
            agreementPublicKey: try PairingCrypto.agreementPublicKey(for: keychainProbe)
                .base64URLEncodedString(),
            signingPublicKey: try PairingCrypto.signingPublicKey(for: keychainProbe)
                .base64URLEncodedString()
        )
        let peerMember = PairingMemberIdentity(
            memberID: opaque(42),
            participantID: peerCredential.participantIDString,
            agreementPublicKey: try PairingCrypto.agreementPublicKey(for: peerCredential)
                .base64URLEncodedString(),
            signingPublicKey: try PairingCrypto.signingPublicKey(for: peerCredential)
                .base64URLEncodedString()
        )
        let spaceID = opaque(43)
        let invitationID = opaque(44)
        let enrollmentID = opaque(45)
        let transcript = PairingVerificationTranscript(
            spaceID: spaceID,
            invitationID: invitationID,
            enrollmentID: enrollmentID,
            dailyBoundaryMinuteUTC: 240,
            inviter: localMember,
            invitee: peerMember
        )
        let transcriptData = try transcript.canonicalData()
        let transcriptHash = PairingCrypto.sha256(transcriptData)

        var creating = unpaired
        creating.phase = .creatingInvitation
        creating.role = .inviter
        creating.credentialAccount = keychainProbe.account
        creating.participantID = keychainProbe.participantIDString
        creating.pendingClientRequestID = UUID().uuidString.lowercased()
        creating.pendingOperation = "create"
        creating.lastUpdatedAt = .now
        creating = try PairingStateStore.saveInitialCredentialAndState(
            credential: keychainProbe,
            state: creating,
            expected: unpaired,
            lifecycleToken: snapshot.lifecycleToken
        )
        let creatorDraftName = try PairingStateStore.updateActiveDraftDisplayName(
            "  朝のまど  ",
            expected: creating,
            lifecycleToken: snapshot.lifecycleToken
        )
        guard creatorDraftName.displayName == "朝のまど" else {
            throw PairingError.stateUnavailable
        }
        var staleCreating = creating
        staleCreating.storageRevision = max(0, (creating.storageRevision ?? 0) - 1)
        var staleDraftWasRejected = false
        do {
            _ = try PairingStateStore.updateActiveDraftDisplayName(
                "古い操作の名前",
                expected: staleCreating,
                lifecycleToken: snapshot.lifecycleToken
            )
        } catch PairingError.stateUnavailable {
            staleDraftWasRejected = true
        }
        guard staleDraftWasRejected else { throw PairingError.stateUnavailable }
        var paired = creating
        paired.phase = .paired
        paired.spaceID = spaceID
        paired.memberID = localMember.memberID
        paired.invitationID = invitationID
        paired.enrollmentID = enrollmentID
        paired.peerMemberID = peerMember.memberID
        paired.peerParticipantID = peerMember.participantID
        paired.peerAgreementPublicKey = peerMember.agreementPublicKey
        paired.peerSigningPublicKey = peerMember.signingPublicKey
        paired.transcript = transcriptData.base64URLEncodedString()
        paired.transcriptHash = transcriptHash.base64URLEncodedString()
        paired.verificationPhrase = PairingCrypto.verificationPhrase(for: transcriptHash)
        paired.dailyBoundaryMinuteUTC = 240
        paired.pendingClientRequestID = nil
        paired.pendingOperation = nil
        paired.mediaSharingConsentVersion = PairingMediaSharingConsent.currentVersion
        paired.mediaSharingConsentAcceptedAt = .now
        paired.lastUpdatedAt = .now
        paired = try PairingStateStore.save(
            paired,
            expected: creating,
            lifecycleToken: snapshot.lifecycleToken
        )
        var connectedDraftWasRejected = false
        do {
            _ = try PairingStateStore.updateActiveDraftDisplayName(
                "接続後のdraft上書き",
                expected: paired,
                lifecycleToken: snapshot.lifecycleToken
            )
        } catch PairingError.stateUnavailable {
            connectedDraftWasRejected = true
        }
        // Connected windows must use the creator-authenticated encrypted
        // presentation path, never the local draft shortcut.
        guard connectedDraftWasRejected else { throw PairingError.stateUnavailable }
        // A normal read may hide legacy diagnostic text in memory, but it must
        // never rewrite the full PairingState without the lifecycle flock. A
        // locked operation performs the physical scrub without changing the
        // authorization identity or its CAS revision.
        guard let pairingStateURL = SharedContainer.pairingStateURL else {
            throw PairingError.stateUnavailable
        }
        let legacyPairingError =
            "https://example.invalid/private/var/mobile/pairing?token=SUPERSECRET\nsecond-line"
        var legacyPairing = paired
        legacyPairing.lastError = legacyPairingError
        let legacyPairingEncoder = JSONEncoder()
        legacyPairingEncoder.dateEncodingStrategy = .iso8601
        legacyPairingEncoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys,
            .withoutEscapingSlashes,
        ]
        let legacyPairingData = try legacyPairingEncoder.encode(legacyPairing.validated())
        try SharingLifecycleGate.withValidatedToken(snapshot.lifecycleToken) {
            try SharingSecureFile.write(legacyPairingData, to: pairingStateURL)
        }
        guard String(decoding: legacyPairingData, as: UTF8.self).contains("SUPERSECRET"),
              let readOnlyPairing = try PairingStateStore.load(),
              readOnlyPairing.lastError == DiagnosticLogPrivacy.persistedPairingFailureCopy,
              try Data(contentsOf: pairingStateURL) == legacyPairingData
        else { throw PairingError.stateUnavailable }

        let lockedMigration = try PairingStateStore.beginOperation()
        guard lockedMigration.lifecycleToken == snapshot.lifecycleToken,
              let migratedPairing = lockedMigration.state,
              migratedPairing.lastError == DiagnosticLogPrivacy.persistedPairingFailureCopy,
              migratedPairing.storageRevision == paired.storageRevision
        else { throw PairingError.stateUnavailable }
        let migratedPairingData = try Data(contentsOf: pairingStateURL)
        let migratedPairingText = String(decoding: migratedPairingData, as: UTF8.self)
        for forbidden in [
            "SUPERSECRET",
            "example.invalid",
            "/private/var/",
            "second-line",
        ] where migratedPairingText.contains(forbidden) {
            throw PairingError.stateUnavailable
        }
        paired = migratedPairing

        let pairingRevisionBeforeRename = paired.storageRevision
        let firstWindowName = try PrivateWindowPresentationStore.save(
            displayName: "  しずくのまど  ",
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        let secondWindowName = try PrivateWindowPresentationStore.save(
            displayName: "夜のまど",
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        guard firstWindowName.displayName == "しずくのまど",
              secondWindowName.displayName == "夜のまど",
              secondWindowName.storageRevision == firstWindowName.storageRevision + 1,
              (try PairingStateStore.load())?.storageRevision
                == pairingRevisionBeforeRename,
              PrivateWindowPresentationStore.resolvedDisplayName(
                  pairing: paired,
                  validating: snapshot.lifecycleToken
              ) == "夜のまど",
              let windowPresentationURL = SharedContainer.privateWindowPresentationURL,
              FileManager.default.fileExists(atPath: windowPresentationURL.path)
        else { throw PairingError.stateUnavailable }

        guard let roomKey = keychainProbe.roomKey,
              let windowNameSyncURL = SharedContainer.privateWindowNameSyncStateURL
        else { throw PairingError.stateUnavailable }

        let pairingRevisionAfterLegacyNormalization = paired.storageRevision

        let synchronizedName = try PrivateWindowNameCrypto.prepare(
            displayName: secondWindowName.displayName,
            context: PrivateWindowNameCiphertextContext(
                spaceID: spaceID,
                ownerMemberID: localMember.memberID,
                ownerRevision: secondWindowName.storageRevision,
                keyEpoch: 1
            ),
            roomKey: roomKey,
            ownerSigningPrivateKey: keychainProbe.signingPrivateKey
        )
        let retryID = UUID()
        let stagedName = try PrivateWindowNameSyncStore.stagePending(
            synchronizedName,
            clientRequestID: retryID,
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        let reloadedPending = try PrivateWindowNameSyncStore.pending(
            ownerRevision: secondWindowName.storageRevision,
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        let firstPendingFile = try Data(contentsOf: windowNameSyncURL)
        let independentlyPreparedRetry = try PrivateWindowNameCrypto.prepare(
            displayName: secondWindowName.displayName,
            context: synchronizedName.context,
            roomKey: roomKey,
            ownerSigningPrivateKey: keychainProbe.signingPrivateKey
        )
        let replacementRetryID = UUID()
        let exactRetry = try PrivateWindowNameSyncStore.stagePending(
            independentlyPreparedRetry,
            clientRequestID: replacementRetryID,
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        let retriedPendingFile = try Data(contentsOf: windowNameSyncURL)
        guard stagedName.payload == synchronizedName,
              stagedName.clientRequestID == retryID,
              reloadedPending?.payload == synchronizedName,
              reloadedPending?.clientRequestID == retryID,
              independentlyPreparedRetry != synchronizedName,
              replacementRetryID != retryID,
              exactRetry.payload == synchronizedName,
              exactRetry.clientRequestID == retryID,
              retriedPendingFile == firstPendingFile,
              FileManager.default.fileExists(atPath: windowNameSyncURL.path)
        else { throw PairingError.stateUnavailable }

        // Build 33 persisted no transcript-encoding marker. Reproduce that
        // exact JSON shape, prove it is never exposed for verbatim retry, then
        // migrate only the ambiguous envelope while retaining the rollback
        // floor before a corrected payload receives a fresh idempotency key.
        guard var legacyPendingState = try PrivateWindowNameSyncStore.load(
            pairing: paired,
            validating: snapshot.lifecycleToken
        ) else { throw PairingError.stateUnavailable }
        let legacyAcceptedHash = Data(repeating: 0x6A, count: 32)
        legacyPendingState.acceptedOwnerRevision = firstWindowName.storageRevision
        legacyPendingState.acceptedCiphertextSHA256 = legacyAcceptedHash
        legacyPendingState.pendingTranscriptEncodingVersion = nil
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        legacyEncoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys,
            .withoutEscapingSlashes
        ]
        let legacyPendingData = try legacyEncoder.encode(legacyPendingState.validated())
        guard legacyPendingData.range(
            of: Data("pendingTranscriptEncodingVersion".utf8)
        ) == nil else { throw PairingError.stateUnavailable }
        try SharingLifecycleGate.withValidatedToken(snapshot.lifecycleToken) {
            try SharingSecureFile.write(legacyPendingData, to: windowNameSyncURL)
        }
        guard try PrivateWindowNameSyncStore.pending(
            ownerRevision: secondWindowName.storageRevision,
            pairing: paired,
            validating: snapshot.lifecycleToken
        ) == nil,
              let legacyBeforeMigration = try PrivateWindowNameSyncStore.load(
                  pairing: paired,
                  validating: snapshot.lifecycleToken
              )
        else { throw PairingError.stateUnavailable }

        let migrationDate = Date(timeIntervalSince1970: 1_780_000_000)
        guard try PrivateWindowNameSyncStore.discardLegacyPendingAfterAuthoritativeRead(
            pairing: paired,
            validating: snapshot.lifecycleToken,
            now: migrationDate
        ),
              let migratedLegacyState = try PrivateWindowNameSyncStore.load(
                  pairing: paired,
                  validating: snapshot.lifecycleToken
              ),
              migratedLegacyState.storageRevision
                == legacyBeforeMigration.storageRevision + 1,
              migratedLegacyState.acceptedOwnerRevision
                == firstWindowName.storageRevision,
              migratedLegacyState.acceptedCiphertextSHA256 == legacyAcceptedHash,
              migratedLegacyState.pendingPayload == nil,
              migratedLegacyState.pendingClientRequestID == nil,
              migratedLegacyState.pendingTranscriptEncodingVersion == nil,
              !(try PrivateWindowNameSyncStore
                  .discardLegacyPendingAfterAuthoritativeRead(
                      pairing: paired,
                      validating: snapshot.lifecycleToken,
                      now: migrationDate
                  ))
        else { throw PairingError.stateUnavailable }

        let correctedRetryID = UUID()
        let correctedPending = try PrivateWindowNameSyncStore.stagePending(
            synchronizedName,
            clientRequestID: correctedRetryID,
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        guard correctedRetryID != retryID,
              correctedPending.payload == synchronizedName,
              correctedPending.clientRequestID == correctedRetryID,
              let correctedState = try PrivateWindowNameSyncStore.load(
                  pairing: paired,
                  validating: snapshot.lifecycleToken
              ),
              correctedState.pendingTranscriptEncodingVersion
                == PrivateWindowNameSyncState.currentPendingTranscriptEncodingVersion,
              try PrivateWindowNameSyncStore.recordAccepted(
                synchronizedName,
                pairing: paired,
                validating: snapshot.lifecycleToken
              ),
              try PrivateWindowNameSyncStore.pending(
                ownerRevision: secondWindowName.storageRevision,
                pairing: paired,
                validating: snapshot.lifecycleToken
              ) == nil
        else { throw PairingError.stateUnavailable }

        let staleName = try PrivateWindowNameCrypto.prepare(
            displayName: firstWindowName.displayName,
            context: PrivateWindowNameCiphertextContext(
                spaceID: spaceID,
                ownerMemberID: localMember.memberID,
                ownerRevision: firstWindowName.storageRevision,
                keyEpoch: 1
            ),
            roomKey: roomKey,
            ownerSigningPrivateKey: keychainProbe.signingPrivateKey
        )
        guard !(try PrivateWindowNameSyncStore.recordAccepted(
            staleName,
            pairing: paired,
            validating: snapshot.lifecycleToken
        )) else { throw PairingError.stateUnavailable }

        let conflictingName = try PrivateWindowNameCrypto.prepare(
            displayName: "別のまど",
            context: synchronizedName.context,
            roomKey: roomKey,
            ownerSigningPrivateKey: keychainProbe.signingPrivateKey
        )
        do {
            _ = try PrivateWindowNameSyncStore.recordAccepted(
                conflictingName,
                pairing: paired,
                validating: snapshot.lifecycleToken
            )
            throw PairingError.stateUnavailable
        } catch PairingError.stateUnavailable {
            // Same creator revision with different authenticated bytes is a
            // conflict, never a last-arrival-wins rename.
        }
        let acceptedFloorRevision = secondWindowName.storageRevision + 5
        let acceptedAheadOfPresentation = try PrivateWindowNameCrypto.prepare(
            displayName: "相手に受理済みのまど",
            context: PrivateWindowNameCiphertextContext(
                spaceID: spaceID,
                ownerMemberID: localMember.memberID,
                ownerRevision: acceptedFloorRevision,
                keyEpoch: 1
            ),
            roomKey: roomKey,
            ownerSigningPrivateKey: keychainProbe.signingPrivateKey
        )
        guard try PrivateWindowNameSyncStore.recordAccepted(
            acceptedAheadOfPresentation,
            pairing: paired,
            validating: snapshot.lifecycleToken
        ) else { throw PairingError.stateUnavailable }
        let renameAfterAcceptedFloor = try PrivateWindowPresentationStore.save(
            displayName: "次のまど",
            pairing: paired,
            validating: snapshot.lifecycleToken
        )
        guard renameAfterAcceptedFloor.storageRevision == acceptedFloorRevision + 1
        else { throw PairingError.stateUnavailable }
        guard (try PairingStateStore.load())?.storageRevision
                == pairingRevisionAfterLegacyNormalization
        else { throw PairingError.stateUnavailable }

        let reportOnlyUntil = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 60 * 60
        )
        try MomentSharingStateStore.enterReportOnlyMode(
            until: reportOnlyUntil,
            validating: snapshot.lifecycleToken,
            now: .now
        )
        var wrongWindowIdentity = paired
        wrongWindowIdentity.spaceID = opaque(46)
        guard PrivateWindowPresentationStore.resolvedDisplayName(
            pairing: wrongWindowIdentity,
            validating: snapshot.lifecycleToken
        ) == PrivateWindowDisplayName.fallback else {
            throw PairingError.stateUnavailable
        }

        let sentinel = directory.appendingPathComponent("runtime-purge.enc", isDirectory: false)
        try SharingSecureFile.write(Data(repeating: 0x71, count: 29), to: sentinel)

        // An authenticated response from an older/different pairing must not
        // purge a newly established identity.
        var staleIdentity = paired
        staleIdentity.spaceID = opaque(46)
        try PairingInstallationGuard.resetAfterRemoteRevocation(
            expectedState: staleIdentity,
            lifecycleToken: snapshot.lifecycleToken
        )
        guard (try PairingStateStore.load()) == paired,
              try PairingKeychainStore.load(
                  account: keychainProbe.account,
                  installationMarker: unpaired.installationMarker
              ) == keychainProbe,
              FileManager.default.fileExists(atPath: sentinel.path),
              FileManager.default.fileExists(atPath: windowPresentationURL.path),
              FileManager.default.fileExists(atPath: windowNameSyncURL.path)
        else { throw PairingError.stateUnavailable }

        let recovered = try testQuarantinedPairedStateRecovery(
            paired,
            previousLifecycleToken: snapshot.lifecycleToken
        )
        paired = recovered.state

        // A benign mutable revision change must not prevent cleanup of the
        // exact same immutable pairing identity after authenticated revoke.
        var refreshed = paired
        refreshed.lastError = "runtime benign refresh"
        refreshed.lastUpdatedAt = .now
        refreshed = try PairingStateStore.save(
            refreshed,
            expected: paired,
            lifecycleToken: recovered.lifecycleToken
        )
        guard refreshed.storageRevision != paired.storageRevision else {
            throw PairingError.stateUnavailable
        }
        try PairingInstallationGuard.resetAfterRemoteRevocation(
            expectedState: paired,
            lifecycleToken: recovered.lifecycleToken
        )
        guard !FileManager.default.fileExists(atPath: sentinel.path),
              !FileManager.default.fileExists(atPath: windowPresentationURL.path),
              !FileManager.default.fileExists(atPath: windowNameSyncURL.path),
              (try PairingStateStore.load())?.phase == .unpaired
        else { throw PairingError.stateUnavailable }
        do {
            _ = try PrivateWindowNameSyncStore.recordAccepted(
                synchronizedName,
                pairing: paired,
                validating: recovered.lifecycleToken
            )
            throw PairingError.stateUnavailable
        } catch PairingError.stateUnavailable {
            // Models a GET/PUT response resuming after unlink. The stale
            // lifecycle cannot recreate either presentation file.
        } catch SharingLifecycleGate.Error.unavailable {
            // The terminal purge invalidates the lifecycle before a stale
            // response can reach either presentation store.
        }
        guard !FileManager.default.fileExists(atPath: windowPresentationURL.path),
              !FileManager.default.fileExists(atPath: windowNameSyncURL.path)
        else { throw PairingError.stateUnavailable }
        do {
            _ = try PairingKeychainStore.load(
                account: keychainProbe.account,
                installationMarker: unpaired.installationMarker
            )
            throw PairingError.stateUnavailable
        } catch PairingError.malformedCredential {
            // Service-scoped cleanup removed the room key/private keys.
        }
        do {
            try SharingLifecycleGate.validate(fixture.lifecycleToken)
            throw PairingError.stateUnavailable
        } catch SharingLifecycleGate.Error.unavailable {
            // The terminal purge invalidated every old media writer.
        }
    }

    /// Mirrors the Build 63 failure boundary without deleting any fixture
    /// data: equivalent paired copies are displaced to the protected migration
    /// quarantine while the active slot contains a synthetic unpaired state.
    /// Bootstrap must choose the newest marker+Keychain-authenticated copy and
    /// preserve the other copies for later privacy cleanup.
    private static func testQuarantinedPairedStateRecovery(
        _ expected: PairingState,
        previousLifecycleToken: SharingLifecycleGate.Token
    ) throws -> PairingInstallationGuard.BootstrapResult {
        guard let activeDirectory = SharedContainer.sharingCacheDirectoryURL,
              let quarantineRoot = SharedContainer
                .privateWindowLegacySharingQuarantineDirectoryURL,
              let credentialAccount = expected.credentialAccount,
              let participantID = expected.participantID,
              var mismatchedParticipant = Data(base64URLString: participantID)
        else { throw PairingError.stateUnavailable }
        let credential = try PairingKeychainStore.load(
            account: credentialAccount,
            installationMarker: expected.installationMarker
        )
        guard PairingInstallationGuard
            .runtimeTestCredentialMatchesRecoveryState(
                credential,
                state: expected
            )
        else { throw PairingError.stateUnavailable }
        guard PairingInstallationGuard
            .runtimeTestRecoveryStatesHaveSingleAuthority([expected, expected])
        else { throw PairingError.stateUnavailable }
        var differentAuthority = expected
        differentAuthority.spaceID = Self.opaque(0xf1)
        guard !PairingInstallationGuard
            .runtimeTestRecoveryStatesHaveSingleAuthority([
                expected,
                differentAuthority,
            ])
        else { throw PairingError.stateUnavailable }
        differentAuthority = expected
        differentAuthority.dailyBoundaryMinuteUTC =
            (expected.dailyBoundaryMinuteUTC ?? 0) + 1
        guard !PairingInstallationGuard
            .runtimeTestRecoveryStatesHaveSingleAuthority([
                expected,
                differentAuthority,
            ])
        else { throw PairingError.stateUnavailable }
        differentAuthority = expected
        differentAuthority.localDeviceIsAdditional =
            !(expected.localDeviceIsAdditional ?? false)
        guard !PairingInstallationGuard
            .runtimeTestRecoveryStatesHaveSingleAuthority([
                expected,
                differentAuthority,
            ])
        else { throw PairingError.stateUnavailable }
        differentAuthority = expected
        differentAuthority.canonicalParticipantSigningPublicKey =
            Data(repeating: 0x7f, count: 32).base64URLEncodedString()
        guard !PairingInstallationGuard
            .runtimeTestRecoveryStatesHaveSingleAuthority([
                expected,
                differentAuthority,
            ])
        else { throw PairingError.stateUnavailable }
        mismatchedParticipant[0] ^= 0xff
        var mismatchedState = expected
        mismatchedState.participantID = mismatchedParticipant
            .base64URLEncodedString()
        guard !PairingInstallationGuard
            .runtimeTestCredentialMatchesRecoveryState(
                credential,
                state: mismatchedState
            )
        else { throw PairingError.stateUnavailable }
        let fileManager = FileManager.default
        let quarantineCopies = (0..<2).map { _ in
            quarantineRoot.appendingPathComponent(
                UUID().uuidString.lowercased(),
                isDirectory: true
            )
        }.sorted {
            $0.standardizedFileURL.path < $1.standardizedFileURL.path
        }
        guard quarantineCopies.count == 2 else {
            throw PairingError.stateUnavailable
        }
        let quarantined = quarantineCopies[0]
        let duplicateQuarantined = quarantineCopies[1]
        try SharingLifecycleGate.withExclusive {
            guard let originalCatalog = try PrivateWindowCatalogStore.load(),
                  originalCatalog.windows.count == 1,
                  originalCatalog.activeWindowID
                    == originalCatalog.windows.first?.localWindowID,
                  let firstWindowID = originalCatalog.windows.first?.localWindowID,
                  let firstWindowDisplayName = originalCatalog.windows.first?.displayName,
                  firstWindowDisplayName == "朝のまど"
            else { throw PairingError.stateUnavailable }

            // An unrelated catalog slot with unreadable/mismatched authority
            // must not decide whether a newly selected empty slot can
            // initialize. This is a read-only preflight; no implicit switch is
            // performed by the guard.
            let second = try PrivateWindowCatalogStore
                .createAndActivateWhileLifecycleLocked()
            guard second.displayName == PrivateWindowDisplayName.fallback
            else { throw PairingError.stateUnavailable }
            let renamedDraft = try PrivateWindowCatalogStore
                .updateActiveDraftDisplayNameWhileLifecycleLocked(
                    "  旅のまど  ",
                    expectedCredentialAccount: nil
                )
            guard renamedDraft.localWindowID == second.localWindowID,
                  renamedDraft.displayName == "旅のまど",
                  try PrivateWindowCatalogStore.load()?.windows.first(where: {
                      $0.localWindowID == second.localWindowID
                  })?.displayName == "旅のまど"
            else { throw PairingError.stateUnavailable }
            do {
                try PrivateWindowCatalogStore
                    .updateActiveMetadataWhileLifecycleLocked(
                        displayName: firstWindowDisplayName,
                        spaceID: nil,
                        credentialAccount: nil
                    )
                throw PairingError.stateUnavailable
            } catch PrivateWindowCatalogStore.Error.duplicateWindowName {
                // A name edit cannot make Share destinations ambiguous.
            }
            _ = try PrivateWindowCatalogStore.activateWhileLifecycleLocked(
                localWindowID: firstWindowID
            )
            let unreadableAccount = UUID().uuidString.lowercased()
            try PrivateWindowCatalogStore.updateActiveMetadataWhileLifecycleLocked(
                spaceID: "space_unrelated_runtime_fixture",
                credentialAccount: unreadableAccount
            )
            var unrelatedState = expected
            unrelatedState.credentialAccount = unreadableAccount
            try PairingStateStore.saveWhileLifecycleLocked(unrelatedState)
            _ = try PrivateWindowCatalogStore.activateWhileLifecycleLocked(
                localWindowID: second.localWindowID
            )
            guard PairingInstallationGuard
                .runtimeTestTargetCanInitializeUnpairedWhileLocked(
                    localWindowID: second.localWindowID
                )
            else { throw PairingError.stateUnavailable }
            _ = try PrivateWindowCatalogStore.activateWhileLifecycleLocked(
                localWindowID: firstWindowID
            )
            try PairingStateStore.saveWhileLifecycleLocked(expected)
            try PrivateWindowCatalogStore.updateActiveMetadataWhileLifecycleLocked(
                spaceID: expected.spaceID,
                credentialAccount: expected.credentialAccount
            )

            try fileManager.createDirectory(
                at: quarantineRoot,
                withIntermediateDirectories: true
            )
            try SharingSecureFile.enforceProtectionAndBackupExclusion(quarantineRoot)
            guard fileManager.fileExists(atPath: activeDirectory.path),
                  !fileManager.fileExists(atPath: quarantined.path),
                  !fileManager.fileExists(atPath: duplicateQuarantined.path)
            else { throw PairingError.stateUnavailable }
            try fileManager.moveItem(at: activeDirectory, to: quarantined)
            try fileManager.copyItem(at: quarantined, to: duplicateQuarantined)
            try SharingSecureFile.enforceProtectionAndBackupExclusion(
                duplicateQuarantined
            )
            try SharingSecureFile.enforceProtectionAndBackupExclusion(
                duplicateQuarantined.appendingPathComponent(
                    "pairing-state.json",
                    isDirectory: false
                )
            )
            var newestCopy = expected
            newestCopy.storageRevision = (expected.storageRevision ?? 0) + 7
            newestCopy.lastUpdatedAt = expected.lastUpdatedAt.addingTimeInterval(7)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [
                .prettyPrinted,
                .sortedKeys,
                .withoutEscapingSlashes,
            ]
            try SharingSecureFile.write(
                encoder.encode(try newestCopy.validated()),
                to: duplicateQuarantined.appendingPathComponent(
                    "pairing-state.json",
                    isDirectory: false
                )
            )
            try fileManager.createDirectory(
                at: activeDirectory,
                withIntermediateDirectories: true
            )
            try SharingSecureFile.enforceProtectionAndBackupExclusion(activeDirectory)
            try PairingStateStore.saveWhileLifecycleLocked(
                .unpaired(installationMarker: expected.installationMarker)
            )
            try PrivateWindowCatalogStore.updateActiveMetadataWhileLifecycleLocked(
                spaceID: nil,
                credentialAccount: nil
            )
        }

        let result = try PairingInstallationGuard.bootstrap()
        let recoveredCatalog = try PrivateWindowCatalogStore.load()
        let previousTokenWasInvalidated: Bool
        do {
            try SharingLifecycleGate.validate(previousLifecycleToken)
            previousTokenWasInvalidated = false
        } catch SharingLifecycleGate.Error.unavailable {
            previousTokenWasInvalidated = true
        }
        try SharingLifecycleGate.validate(result.lifecycleToken)
        let repeatedBootstrap = try PairingInstallationGuard.bootstrap()
        try SharingLifecycleGate.validate(repeatedBootstrap.lifecycleToken)
        guard result.state.phase == .paired,
              previousTokenWasInvalidated,
              result.state.installationMarker == expected.installationMarker,
              result.state.credentialAccount == expected.credentialAccount,
              result.state.spaceID == expected.spaceID,
              result.state.participantID == expected.participantID,
              result.state.peerParticipantID == expected.peerParticipantID,
              result.state.storageRevision == (expected.storageRevision ?? 0) + 7,
              repeatedBootstrap.state == result.state,
              recoveredCatalog?.windows.count == 2,
              recoveredCatalog?.activeWindowID
                == recoveredCatalog?.windows.first?.localWindowID,
              FileManager.default.fileExists(atPath: activeDirectory.path),
              FileManager.default.fileExists(atPath: quarantined.path),
              !FileManager.default.fileExists(atPath: duplicateQuarantined.path),
              (try? fileManager.contentsOfDirectory(
                  at: quarantineRoot,
                  includingPropertiesForKeys: nil
              ).isEmpty) == false
        else { throw PairingError.stateUnavailable }
        return try testCatalogAuthoritativeLegacyConflictRecovery(
            result,
            activeDirectory: activeDirectory,
            quarantineRoot: quarantineRoot
        )
    }

    /// Reproduces the Build 65 real-device dead loop: the catalog destination
    /// is a valid paired room while a late legacy writer leaves another valid
    /// credential copy beside it. The committed catalog location must win, the
    /// conflicting copy must be retained whole in quarantine, and report-only
    /// or other active-room state must remain byte-for-byte unchanged.
    private static func testCatalogAuthoritativeLegacyConflictRecovery(
        _ current: PairingInstallationGuard.BootstrapResult,
        activeDirectory: URL,
        quarantineRoot: URL
    ) throws -> PairingInstallationGuard.BootstrapResult {
        guard let legacy = SharedContainer.legacySharingCacheDirectoryURL,
              let activeAccount = current.state.credentialAccount
        else { throw PairingError.stateUnavailable }

        var conflictingCredential = try PairingKeychainStore.load(
            account: activeAccount,
            installationMarker: current.state.installationMarker
        )
        let conflictingAccount = UUID().uuidString.lowercased()
        conflictingCredential.account = conflictingAccount
        defer { try? PairingKeychainStore.delete(account: conflictingAccount) }

        var conflictingState = current.state
        conflictingState.credentialAccount = conflictingAccount
        conflictingState.storageRevision = (current.state.storageRevision ?? 0) + 1
        conflictingState.lastUpdatedAt = current.state.lastUpdatedAt
            .addingTimeInterval(1)
        conflictingState = try conflictingState.validated()

        guard var catalog = try PrivateWindowCatalogStore.load(),
              let activeEntryIndex = catalog.windows.firstIndex(where: {
                  $0.localWindowID == catalog.activeWindowID
              })
        else { throw PairingError.stateUnavailable }
        let activeWindowID = catalog.activeWindowID
        let candidateStates = [current.state, conflictingState]
        let candidateKinds: [PrivateWindowRecoveryLocation.Kind] = [
            .catalogWindow(localWindowID: activeWindowID),
            .legacy,
        ]
        guard PairingInstallationGuard
            .runtimeTestCatalogAuthoritativeRecoveryCandidateIndex(
                states: candidateStates,
                locationKinds: candidateKinds,
                catalog: catalog,
                targetLocalWindowID: activeWindowID
            ) == 0
        else { throw PairingError.stateUnavailable }
        if let otherWindowID = catalog.windows.first(where: {
            $0.localWindowID != activeWindowID
        })?.localWindowID {
            var inactiveOwnerCatalog = catalog
            inactiveOwnerCatalog.activeWindowID = otherWindowID
            guard PairingInstallationGuard
                .runtimeTestCatalogAuthoritativeRecoveryCandidateIndex(
                    states: candidateStates,
                    locationKinds: candidateKinds,
                    catalog: inactiveOwnerCatalog,
                    targetLocalWindowID: activeWindowID
                ) == 0
            else { throw PairingError.stateUnavailable }
        }
        catalog.windows[activeEntryIndex].spaceID = nil
        catalog.windows[activeEntryIndex].credentialAccount = nil
        guard PairingInstallationGuard
            .runtimeTestCatalogAuthoritativeRecoveryCandidateIndex(
                states: candidateStates,
                locationKinds: candidateKinds,
                catalog: catalog,
                targetLocalWindowID: activeWindowID
            ) == nil,
              PairingInstallationGuard
                .runtimeTestCatalogAuthoritativeRecoveryCandidateIndex(
                    states: [conflictingState],
                    locationKinds: [.legacy],
                    catalog: catalog,
                    targetLocalWindowID: activeWindowID
                ) == nil
        else { throw PairingError.stateUnavailable }
        catalog.pendingLegacyMigrationWindowID = activeWindowID
        guard PairingInstallationGuard
            .runtimeTestCatalogAuthoritativeRecoveryCandidateIndex(
                states: [conflictingState],
                locationKinds: [.legacy],
                catalog: catalog,
                targetLocalWindowID: activeWindowID
            ) == 0
        else { throw PairingError.stateUnavailable }

        let activePreservationURL = activeDirectory.appendingPathComponent(
            ".build66-recovery-preservation",
            isDirectory: false
        )
        let activePreservationBytes = Data(repeating: 0x66, count: 41)
        try SharingSecureFile.write(
            activePreservationBytes,
            to: activePreservationURL
        )
        defer { try? FileManager.default.removeItem(at: activePreservationURL) }
        let fileManager = FileManager.default
        try SharingLifecycleGate.withExclusive {
            guard !fileManager.fileExists(atPath: legacy.path) else {
                throw PairingError.stateUnavailable
            }
            try PairingKeychainStore.saveWhileLifecycleLocked(
                conflictingCredential
            )
            try fileManager.copyItem(at: activeDirectory, to: legacy)
            try SharingSecureFile.enforceProtectionAndBackupExclusion(legacy)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [
                .prettyPrinted,
                .sortedKeys,
                .withoutEscapingSlashes,
            ]
            try SharingSecureFile.write(
                encoder.encode(conflictingState),
                to: legacy.appendingPathComponent(
                    "pairing-state.json",
                    isDirectory: false
                )
            )
            // Without both immutable catalog identifiers, physical location
            // alone must not decide between different authenticated rooms.
            try PrivateWindowCatalogStore
                .updateActiveMetadataWhileLifecycleLocked(
                    spaceID: nil,
                    credentialAccount: nil
                )
        }

        do {
            _ = try PairingInstallationGuard.bootstrap()
            throw PairingError.stateUnavailable
        } catch let error as PairingInstallationGuard.RetryableBootstrapError {
            guard error.reason == .privateWindowMigrationUnavailable,
                  error.migrationRecoveryStage
                    == .authenticatedCandidatesAmbiguous,
                  fileManager.fileExists(atPath: activeDirectory.path),
                  fileManager.fileExists(atPath: legacy.path)
            else { throw PairingError.stateUnavailable }
        }
        try SharingLifecycleGate.withExclusive {
            try PrivateWindowCatalogStore
                .updateActiveMetadataWhileLifecycleLocked(
                    spaceID: current.state.spaceID,
                    credentialAccount: current.state.credentialAccount
                )
        }

        let recovered = try PairingInstallationGuard.bootstrap()
        let repeated = try PairingInstallationGuard.bootstrap()
        try SharingLifecycleGate.validate(recovered.lifecycleToken)
        try SharingLifecycleGate.validate(repeated.lifecycleToken)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let retained = try fileManager.contentsOfDirectory(
            at: quarantineRoot,
            includingPropertiesForKeys: nil
        )
        let conflictingCopyWasPreserved = retained.contains { directory in
            let stateURL = directory.appendingPathComponent(
                "pairing-state.json",
                isDirectory: false
            )
            guard let data = try? Data(contentsOf: stateURL, options: .mappedIfSafe),
                  let state = try? decoder.decode(PairingState.self, from: data)
            else { return false }
            return state.credentialAccount == conflictingAccount
        }
        let activePreservationAfter = try Data(
            contentsOf: activePreservationURL,
            options: .mappedIfSafe
        )
        let retainedCredential = try PairingKeychainStore.load(
            account: conflictingAccount,
            installationMarker: current.state.installationMarker
        )
        guard recovered.state == current.state,
              repeated.state == recovered.state,
              retainedCredential == conflictingCredential,
              !fileManager.fileExists(atPath: legacy.path),
              conflictingCopyWasPreserved,
              activePreservationAfter == activePreservationBytes
        else { throw PairingError.stateUnavailable }
        return recovered
    }

    // An isolated simulator can run this before its UI locale is set.
    // Keep the expected archive entry independent of the writer and catalog.
    private static var expectedExportReadme: Data {
        let english = Bundle.main.preferredLocalizations.first?.split(separator: "-").first == "en"
        return Data((english ? "Read me first.txt" : "はじめにお読みください.txt").utf8)
    }

    @MainActor
    private static func testManagedPreservationExportBoundary() async throws {
        guard !ManagedPreservationConfiguration.current.isEnabled else {
            throw ManagedPreservationError.invalidRecord
        }
        let document = ManagedPreservationDocument(text: "export-boundary-fixture", capturedAt: nil,
            writtenAt: nil, updatedAt: nil, catNames: [], photoFile: nil)
        let snapshot = ManagedPreservationExportSnapshot(record: .init(recordId: UUID(), revision: 1,
            document: document), jpegData: nil)
        let exporter = RecordExportController()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoMemoryNoteExports")
        func files() throws -> Set<String> {
            var result = Set<String>()
            for name in ["PhotoMemoryNoteExports", "ReadablePreservationExports"] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: root.path) {
                    result.formUnion(try FileManager.default.contentsOfDirectory(atPath: root.path).map { name + "/" + $0 })
                }
            }
            return result
        }
        let before = try files()
        func finish() async throws {
            let limit = ContinuousClock.now + .seconds(5)
            while exporter.preparing && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard !exporter.preparing else { exporter.invalidate(); throw ManagedPreservationError.interrupted }
        }

        var checks = 0
        ManagedPreservationExport.prepare(snapshot, using: exporter) { checks += 1 }
        try await finish()
        guard checks == 2, let payload = exporter.payload else { throw ManagedPreservationError.invalidRecord }
        let bytes = try Data(contentsOf: payload.fileURL)
        guard bytes.range(of: Data(document.text.utf8)) != nil else { throw ManagedPreservationError.invalidRecord }
        exporter.finishSharing(payload)
        guard try files() == before else { throw ManagedPreservationError.secureStorage }

        // Simulate a changed owner after ZIP creation, at the actual host verification boundary.
        checks = 0
        ManagedPreservationExport.prepare(snapshot, using: exporter) {
            checks += 1
            if checks == 2 { throw ManagedPreservationError.staleSession }
        }
        try await finish()
        guard checks == 2, exporter.payload == nil, exporter.error != nil,
              try files() == before else { throw ManagedPreservationError.staleSession }

        // The background path cancels preparation; its just-built ZIP must be removed.
        checks = 0
        ManagedPreservationExport.prepare(snapshot, using: exporter) {
            checks += 1
            if checks == 2 { exporter.cancelPreparation() }
        }
        try await finish()
        guard checks == 2, exporter.payload == nil, try files() == before,
              snapshot.document == document else { throw ManagedPreservationError.interrupted }

        // A real paginated client path, using an isolated synthetic transport,
        // must export without a paid membership and clean up on owner change.
        let fixture = try PreservationNativeFixture.make()
        defer { try? fixture.cleanup() }
        checks = 0
        ManagedPreservationExport.prepareAll(client: fixture.client, using: exporter,
            validate: { checks += 1 }, progress: { _, _ in })
        try await finish()
        // Bulk verification checks identity once before export, then on both
        // sides of the final inventory-generation request.
        guard checks == 3, let bulk = exporter.payload,
              try Data(contentsOf: bulk.fileURL).range(of: expectedExportReadme) != nil else {
            throw ManagedPreservationError.invalidRecord
        }
        exporter.finishSharing(bulk)
        guard try files() == before else { throw ManagedPreservationError.secureStorage }

        checks = 0
        ManagedPreservationExport.prepareAll(client: fixture.client, using: exporter,
            validate: {
                checks += 1
                if checks == 2 { throw ManagedPreservationError.staleSession }
            }, progress: { _, _ in })
        try await finish()
        guard checks == 2, exporter.payload == nil, exporter.error != nil,
              try files() == before else { throw ManagedPreservationError.staleSession }

        // A session can change and return to the same owner between requests.
        // Owner-only checks must not allow that archive to reach the share sheet.
        let changed = try PreservationNativeFixture.make()
        defer { try? changed.cleanup() }
        let changedClient = changed.client
        ManagedPreservationExport.prepareAll(client: changedClient, using: exporter,
            validate: {}, progress: { completed, _ in
                if completed == 1 { await changedClient.cancelSignIn() }
            })
        try await finish()
        guard exporter.payload == nil, exporter.error != nil,
              try files() == before else { throw ManagedPreservationError.staleSession }
        try await testManagedPreservationExportPagesBoundary()
        try await testManagedPreservationExportReauthentication()
    }

    @MainActor
    private static func testManagedPreservationExportPagesBoundary() async throws {
        try await ManagedPreservationClient.testExportTransportFileBoundary()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoMemoryNoteExports")
        func files() throws -> Set<String> {
            var result = Set<String>()
            for name in ["PhotoMemoryNoteExports", "ReadablePreservationExports"] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: root.path) {
                    result.formUnion(try FileManager.default.contentsOfDirectory(atPath: root.path).map { name + "/" + $0 })
                }
            }
            return result
        }
        let before = try files()
        let exporter = RecordExportController()
        func finish() async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while exporter.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            guard !exporter.preparing else { exporter.invalidate(); throw ManagedPreservationError.interrupted }
        }
        let full = try PreservationNativeFixture.make()
        defer { try? full.cleanup() }
        await full.server.setExportMode(.aboveThousand)
        ManagedPreservationExport.prepareAll(client: full.client, using: exporter, validate: {}, progress: { _, _ in })
        try await finish()
        let counts = await full.server.exportCounts()
        guard counts.pages == 21, counts.details == 0, let archive = exporter.payload else {
            throw ManagedPreservationError.invalidResponse
        }
        let bytes = try Data(contentsOf: archive.fileURL)
        guard bytes.range(of: Data("00000000-0000-4000-8000-000000000001".utf8)) != nil,
              bytes.range(of: Data("00000000-0000-4000-8000-0000000003e9".utf8)) != nil,
              bytes.range(of: expectedExportReadme) != nil else { throw ManagedPreservationError.invalidResponse }
        exporter.finishSharing(archive)
        guard try files() == before else { throw ManagedPreservationError.secureStorage }

        for mode in [PreservationFixtureServer.ExportMode.truncated, .changedGeneration, .duplicate, .gone, .missing] {
            let bad = try PreservationNativeFixture.make()
            defer { try? bad.cleanup() }
            await bad.server.setExportMode(mode)
            ManagedPreservationExport.prepareAll(client: bad.client, using: exporter, validate: {}, progress: { _, _ in })
            try await finish()
            guard exporter.payload == nil, exporter.error != nil, try files() == before,
                  await bad.server.exportCounts().details == 0 else { throw ManagedPreservationError.invalidResponse }
        }
        let legacy = try PreservationNativeFixture.make()
        defer { try? legacy.cleanup() }
        await legacy.server.setExportMode(.unsupported)
        ManagedPreservationExport.prepareAll(client: legacy.client, using: exporter, validate: {}, progress: { _, _ in })
        try await finish()
        // The legacy list omits automatic fragments: do not claim a complete ZIP.
        guard exporter.payload == nil, exporter.failureKind == .unsupported,
              await legacy.server.exportCounts().details == 0 else {
            throw ManagedPreservationError.invalidResponse
        }

        let changed = try PreservationNativeFixture.make()
        defer { try? changed.cleanup() }
        await changed.server.setExportMode(.thousand)
        ManagedPreservationExport.prepareAll(client: changed.client, using: exporter, validate: {},
            progress: { count, _ in if count == 1 { await changed.client.cancelSignIn() } })
        try await finish()
        guard exporter.payload == nil, exporter.error != nil, try files() == before,
              await changed.server.exportCounts().pages == 1 else { throw ManagedPreservationError.staleSession }

        for mode in [PreservationFixtureServer.ExportMode.throttledOnce, .finalCheckThrottled] {
            let retry = try PreservationNativeFixture.make()
            defer { try? retry.cleanup() }
            await retry.server.setExportMode(mode)
            ManagedPreservationExport.prepareAll(client: retry.client, using: exporter, validate: {}, progress: { _, _ in })
            try await finish()
            guard let archive = exporter.payload, await retry.server.exportCounts().details == 0,
                  await retry.server.exportCounts().pages == (mode == .throttledOnce ? 2 : 1),
                  await retry.server.counts().reads == (mode == .finalCheckThrottled ? 3 : 2) else {
                throw ManagedPreservationError.invalidResponse
            }
            exporter.finishSharing(archive)
        }
        for mode in [PreservationFixtureServer.ExportMode.throttledAlways, .invalidRetry] {
            let limited = try PreservationNativeFixture.make()
            defer { try? limited.cleanup() }
            await limited.server.setExportMode(mode)
            ManagedPreservationExport.prepareAll(client: limited.client, using: exporter, validate: {}, progress: { _, _ in })
            try await finish()
            guard exporter.payload == nil, exporter.error != nil, try files() == before,
                  await limited.server.exportCounts().pages == (mode == .throttledAlways ? 2 : 1),
                  await limited.server.exportCounts().details == 0 else { throw ManagedPreservationError.invalidResponse }
        }
        let expiring = try PreservationNativeFixture.make(sessionDuration: 0.75)
        defer { try? expiring.cleanup() }
        await expiring.server.setExportMode(.throttledOnce)
        ManagedPreservationExport.prepareAll(client: expiring.client, using: exporter, validate: {}, progress: { _, _ in })
        try await finish()
        guard exporter.payload == nil, exporter.error != nil, try files() == before,
              await expiring.server.exportCounts().pages <= 1 else { throw ManagedPreservationError.authenticationRequired }

        for cancel in [false, true] {
            let waiting = try PreservationNativeFixture.make()
            defer { try? waiting.cleanup() }
            await waiting.server.setExportMode(.throttledOnce)
            ManagedPreservationExport.prepareAll(client: waiting.client, using: exporter, validate: {}, progress: { _, _ in })
            let requestDeadline = ContinuousClock.now + .seconds(2)
            while await waiting.server.exportCounts().pages == 0, ContinuousClock.now < requestDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard await waiting.server.exportCounts().pages == 1 else { throw ManagedPreservationError.invalidResponse }
            if cancel { exporter.cancelPreparation() }
            else { await waiting.client.cancelSignIn() }
            try await finish()
            let cleanupDeadline = ContinuousClock.now + .seconds(3)
            while try files() != before, ContinuousClock.now < cleanupDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard exporter.payload == nil, try files() == before,
                  await waiting.server.exportCounts().pages == 1 else { throw ManagedPreservationError.staleSession }
        }
        // A failed page cleanup must not hide the second private ZIP payload.
        let pendingPage = try PhotoMemoryNoteExporter.createServicePageBuffer()
        let pendingZIP = try PhotoMemoryNoteExporter.createServicePageBuffer()
        exporter.prepare(build: {
            throw PhotoMemoryNoteExportCleanupPending(payload: pendingPage, additionalPayloads: [pendingZIP])
        })
        try await finish()
        guard exporter.payload == nil, exporter.error != nil, try files() == before else {
            throw ManagedPreservationError.secureStorage
        }
    }

    @MainActor
    private static func testManagedPreservationExportReauthentication() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoMemoryNoteExports")
        func files() throws -> Set<String> {
            var result = Set<String>()
            for name in ["PhotoMemoryNoteExports", "ReadablePreservationExports"] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: root.path) {
                    result.formUnion(try FileManager.default.contentsOfDirectory(atPath: root.path).map { name + "/" + $0 })
                }
            }
            return result
        }
        let before = try files()
        let exporter = RecordExportController()
        func finish() async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while exporter.preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            guard !exporter.preparing else { exporter.invalidate(); throw ManagedPreservationError.interrupted }
        }
        for outcome in [PreservationFixtureServer.ExportRenewalOutcome.sameOwner, .otherOwner, .changedGeneration, .unchangedToken] {
            let clock = PreservationExportClock()
            let fixture = try PreservationNativeFixture.make(exportNow: { clock.now() })
            defer { try? fixture.cleanup() }
            await fixture.server.setExportMode(.thousand)
            await fixture.server.setRenewalOutcome(outcome)
            var renewals = 0
            ManagedPreservationExport.prepareAll(client: fixture.client, using: exporter, validate: {},
                reauthenticate: { previous in
                    renewals += 1
                    // A complete first page must precede the explicit sign-in handoff.
                    guard await fixture.server.exportCounts().pages == 1 else { throw ManagedPreservationError.invalidResponse }
                    let challenge = try await fixture.client.prepareExportSignIn(replacing: previous)
                    try await fixture.client.finishSignIn(state: challenge.state, identityToken: Data("synthetic".utf8),
                                                         authorizationCode: Data("synthetic".utf8), appleUserID: "synthetic-apple-user")
                    clock.advance(0)
                    return try await fixture.client.captureSessionCheckpoint()
                }, progress: { count, _ in
                    // Counts restart when packaging begins. Expire only at the
                    // first download-page boundary, not a later writing phase.
                    if count == 50, await fixture.server.exportCounts().pages == 1 { clock.advance(500) }
                })
            try await finish()
            guard renewals == 1, await fixture.server.authCounts().exchanges == 1 else {
                throw ManagedPreservationError.invalidResponse
            }
            if outcome == .sameOwner {
                guard let archive = exporter.payload, await fixture.server.exportCounts().pages == 20,
                      try Data(contentsOf: archive.fileURL).range(of: Data("00000000-0000-4000-8000-0000000003e8".utf8)) != nil else {
                    throw ManagedPreservationError.invalidResponse
                }
                exporter.finishSharing(archive)
            } else {
                guard exporter.payload == nil, exporter.error != nil, await fixture.server.exportCounts().pages == 1 else {
                    throw ManagedPreservationError.staleSession
                }
            }
            guard try files() == before else { throw ManagedPreservationError.secureStorage }
        }
        // A same-owner epoch change during the last UI validation still rejects sharing.
        let changed = try PreservationNativeFixture.make(); defer { try? changed.cleanup() }
        var validations = 0
        ManagedPreservationExport.prepareAll(client: changed.client, using: exporter, validate: {
            validations += 1
            if validations == 3 { await changed.client.cancelSignIn() }
        }, progress: { _, _ in })
        try await finish()
        guard validations == 3, exporter.payload == nil, exporter.error != nil, try files() == before else {
            throw ManagedPreservationError.staleSession
        }
        // The production coordinator waits without any challenge call until an
        // explicit button, and cancel/closing the view resolves its continuation.
        for prepare in [false, true] {
            let clock = PreservationExportClock()
            let fixture = try PreservationNativeFixture.make(exportNow: { clock.now() })
            defer { try? fixture.cleanup() }
            await fixture.server.setExportMode(.thousand, onFirstPage: { clock.advance(500) })
            let coordinator = ManagedPreservationCoordinator(configuration: fixture.configuration,
                onExport: { _, _ in }, client: fixture.client)
            coordinator.start()
            let startDeadline = ContinuousClock.now + .seconds(5)
            while coordinator.isBusy && ContinuousClock.now < startDeadline { try await Task.sleep(for: .milliseconds(10)) }
            guard coordinator.isSignedIn else { throw ManagedPreservationError.authenticationRequired }
            coordinator.exportAllCopies(using: exporter)
            let waitDeadline = ContinuousClock.now + .seconds(5)
            while !coordinator.exportAuthenticationNeeded && ContinuousClock.now < waitDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard coordinator.exportAuthenticationNeeded, exporter.preparing,
                  coordinator.exportProgress?.completed == 50, try files() != before,
                  await fixture.server.authCounts().issues == 0, await fixture.server.exportCounts().pages == 1 else {
                throw ManagedPreservationError.invalidResponse
            }
            if prepare {
                coordinator.prepareExportSignIn()
                let prepareDeadline = ContinuousClock.now + .seconds(5)
                while coordinator.isBusy && ContinuousClock.now < prepareDeadline { try await Task.sleep(for: .milliseconds(10)) }
                guard coordinator.preparedExportSignIn != nil, await fixture.server.authCounts().issues == 1 else {
                    throw ManagedPreservationError.invalidResponse
                }
            }
            exporter.cancelPreparation(); coordinator.stop()
            let cleanupDeadline = ContinuousClock.now + .seconds(3)
            while try files() != before, ContinuousClock.now < cleanupDeadline { try await Task.sleep(for: .milliseconds(10)) }
            guard !coordinator.exportAuthenticationNeeded, exporter.payload == nil,
                  await fixture.server.authCounts().exchanges == 0, await fixture.server.exportCounts().pages == 1,
                  try files() == before else {
                throw ManagedPreservationError.secureStorage
            }
        }
    }

    @MainActor
    static func testManagedPreservationPilotBoundary() async throws {
        let pilotUntil = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
        let pilot = try ManagedPreservationWire.decoder().decode(ManagedPreservationMembership.self,
            from: Data("{\"linked\":false,\"status\":\"unknown\",\"access\":\"pilot\",\"pilotEndsAt\":\(pilotUntil)}".utf8))
        guard pilot.canSave,
              !ManagedPreservationMembership(linked: true, status: .active, access: .pilot, pilotEndsAt: pilotUntil).canSave,
              !ManagedPreservationMembership(linked: false, status: .unknown, access: .pilot, pilotEndsAt: 0).canSave,
              ManagedPreservationMembership(linked: true, status: .active).canSave
        else { throw ManagedPreservationError.invalidResponse }
    }

    @MainActor
    private static func testManagedPreservationSignInFeedback() async throws {
        actor Requests {
            var exchanges = 0
            func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
                guard let url = request.url, request.httpMethod == "POST" else {
                    throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-001", ManagedPreservationError.invalidResponse)
                }
                let body: [String: Any]
                let status: Int
                if url.path == "/v1/auth/challenges" {
                    body = ["challengeId": String(repeating: "c", count: 43), "challengeProof": "synthetic-proof",
                            "nonce": String(repeating: "n", count: 43), "expiresAt": try ManagedPreservationWire.string(Date().addingTimeInterval(300))]
                    status = 200
                } else if url.path == "/v1/auth/sessions" {
                    exchanges += 1
                    body = ["error": ["code": "PILOT_REGISTRATION_PENDING",
                                      "registrationReference": "1b639e35-dd44-46a7-a888-94b33c15b803"]]
                    status = 403
                } else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-002", ManagedPreservationError.invalidResponse) }
                return (try JSONSerialization.data(withJSONObject: body),
                        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                        headerFields: ["Content-Type": "application/json"])!)
            }
        }
        let requests = Requests()
        let origin = URL(string: "https://" + UUID().uuidString.lowercased() + ".preservation-auth-fixture.invalid")!
        let configuration = ManagedPreservationConfiguration(isEnabled: true, origin: origin,
            membershipAudience: "preservation.native-fixture")
        let client = ManagedPreservationClient(configuration: configuration,
            requestOverride: { request, _ in try await requests.respond(request) })
        _ = try await client.prepareSignIn()
        do {
            try await client.finishSignIn(state: "wrong-state", identityToken: Data("synthetic-token".utf8),
                                          authorizationCode: Data("synthetic-code".utf8), appleUserID: "synthetic-apple-user")
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-003", ManagedPreservationError.invalidResponse)
        } catch ManagedPreservationError.authenticationStepFailed(.state) { }
        guard await requests.exchanges == 0, try await !client.hasSession() else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-004", ManagedPreservationError.invalidResponse)
        }
        let challenge = try await client.prepareSignIn()
        do {
            try await client.finishSignIn(state: challenge.state, identityToken: Data("synthetic-token".utf8),
                                          authorizationCode: Data("synthetic-code".utf8), appleUserID: "synthetic-apple-user")
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-005", ManagedPreservationError.invalidResponse)
        } catch ManagedPreservationError.pilotRegistrationPending { }
        guard await requests.exchanges == 1, try await !client.hasSession() else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-006", ManagedPreservationError.invalidResponse)
        }
        let coordinator = ManagedPreservationCoordinator(configuration: configuration, client: client)
        func settle() async throws {
            let deadline = Date().addingTimeInterval(5)
            while coordinator.isBusy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            guard !coordinator.isBusy else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-007", ManagedPreservationError.interrupted) }
        }
        coordinator.prepareSignIn(); try await settle()
        let previousState = coordinator.preparedSignIn?.state
        coordinator.prepareSignIn()
        guard coordinator.preparedSignIn == nil else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-010", ManagedPreservationError.invalidResponse)
        }
        try await settle()
        guard let next = coordinator.preparedSignIn, next.state != previousState else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-011", ManagedPreservationError.invalidResponse)
        }
        coordinator.completeSignIn(.failure(ASAuthorizationError(.failed))); try await settle()
        guard coordinator.errorMessage == ManagedPreservationError.appleAuthorizationFailed(1004).errorDescription else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-008", ManagedPreservationError.invalidResponse)
        }
        coordinator.prepareSignIn(); try await settle()
        coordinator.completeSignIn(.failure(ASAuthorizationError(.canceled))); try await settle()
        guard coordinator.errorMessage == nil, coordinator.statusMessage != nil,
              !coordinator.isSignedIn, await requests.exchanges == 1 else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SIGNIN-009", ManagedPreservationError.invalidResponse)
        }
        coordinator.stop()
    }

    @MainActor
    private static func testManagedPreservationDeviceSessionRenewal() async throws {
        func wait(_ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !(await condition()) {
                guard ContinuousClock.now < deadline else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-001", ManagedPreservationError.interrupted) }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        func replacement(_ f: PreservationDeviceSessionFixture) -> ManagedPreservationSessionStore.Credential {
            .init(token: String(repeating: "z", count: 43), ownerId: UUID().uuidString.lowercased(),
                  expiresAt: Date(timeIntervalSince1970: f.clock.now().timeIntervalSince1970.rounded(.down) + 900))
        }
        let first = try PreservationDeviceSessionFixture.make()
        defer { first.cleanup() }
        let client = first.client()
        guard try await client.hasSession() else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-002", ManagedPreservationError.invalidResponse) }
        first.clock.advance(901) // Actual source lifetime is 15 minutes, not a one-hour fixture.
        guard try await !client.hasSession(), try first.store.load() == first.initial else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-003", ManagedPreservationError.secureStorage)
        }
        var binding = AppRecordPersistence.Binding(version: 1, origin: first.store.origin,
            owner: first.initial.ownerId, consent: AppRecordPersistence.consentVersion, enabled: true)
        binding.fingerprint = "unchanged"
        for _ in 0..<8 where AppRecordPersistence.needsAuthenticatedWork(binding, fingerprint: "unchanged", requested: false) {
            _ = try await client.prepareSession(expectedOwner: first.initial.ownerId)
        }
        guard await first.server.renewals == 0,
              AppRecordPersistence.needsAuthenticatedWork(binding, fingerprint: "changed", requested: false),
              AppRecordPersistence.needsAuthenticatedWork(binding, fingerprint: "unchanged", requested: true) else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-004", ManagedPreservationError.invalidResponse)
        }
        let other = first.client()
        async let a = client.prepareSession(expectedOwner: first.initial.ownerId)
        async let b = other.prepareSession(expectedOwner: first.initial.ownerId)
        let (ca, cb) = try await (a, b)
        guard ca.ownerID == first.initial.ownerId, cb.ownerID == first.initial.ownerId,
              await first.server.renewals == 1, let renewed = try first.store.load(),
              renewed.token != first.initial.token, renewed.devicePrivateKey == first.initial.devicePrivateKey,
              renewed.deviceGrant?.appleUserID == first.initial.deviceGrant?.appleUserID else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-005", ManagedPreservationError.invalidResponse)
        }
        let restarted = first.client()
        _ = try await restarted.prepareSession(expectedOwner: first.initial.ownerId)
        guard await first.server.renewals == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-006", ManagedPreservationError.invalidResponse) }

        // A long restore renews only at a complete page boundary. The 210s
        // margin covers a bounded page plus one owner-rate-window wait.
        let restore = try PreservationDeviceSessionFixture.make(); defer { restore.cleanup() }
        let restoreClient = restore.client()
        let originalRestore = try await restoreClient.captureSessionCheckpoint()
        restore.clock.advance(700) // 200s left: ordinary prepareSession would keep this token.
        let nextRestore = try await restoreClient.prepareRestoreBoundary(replacing: originalRestore)
        guard await restore.server.renewals == 1, nextRestore.ownerID == originalRestore.ownerID else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-007", ManagedPreservationError.invalidResponse)
        }
        var oldRejected = false
        do { try await restoreClient.requireSessionCheckpoint(originalRestore) } catch { oldRejected = true }
        guard oldRejected else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-008", ManagedPreservationError.staleSession) }
        try await restoreClient.requireSessionCheckpoint(nextRestore)
        restore.clock.advance(1601) // The same grant also renews after actual access expiry.
        let afterExpiry = try await restoreClient.prepareRestoreBoundary(replacing: nextRestore)
        try await restoreClient.requireSessionCheckpoint(afterExpiry)
        guard await restore.server.renewals == 2, let prior = try restore.store.load() else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-009", ManagedPreservationError.invalidResponse)
        }
        let external = ManagedPreservationSessionStore.Credential(token: String(repeating: "z", count: 43),
            ownerId: prior.ownerId, expiresAt: restore.clock.now().addingTimeInterval(900))
        guard try restore.store.save(external, replacing: prior) else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-010", ManagedPreservationError.secureStorage) }
        var replacementRejected = false
        do { _ = try await restoreClient.prepareRestoreBoundary(replacing: afterExpiry) } catch { replacementRejected = true }
        guard replacementRejected, await restore.server.renewals == 2 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-011", ManagedPreservationError.staleSession) }

        // Run the complete production restore, not only its renewal helper.
        // Each complete synthetic page advances 700s; actual wall-clock sleep
        // and real Apple/network requests are deliberately absent.
        let long = try PreservationDeviceSessionFixture.make(); defer { long.cleanup() }
        let rootID = UUID(), payload = Data("{}".utf8)
        let files = ["CatPreparedness/records.json", "LostCatDrafts/drafts.json"].map {
            ToolBackupIndex.File(path: $0, bytes: payload.count, sha256: ToolBackupIndex.hash(payload), records: [UUID()])
        }
        let index = try ToolBackupTree.build(.init(version: 4, snapshotID: rootID, createdAt: .now, files: files), previous: nil)
        var documents: [UUID: ManagedPreservationDocument] = [:]
        func document(_ part: ToolBackupPart) -> ManagedPreservationDocument {
            .init(formatVersion: 3, text: "synthetic restore", capturedAt: nil, writtenAt: nil, updatedAt: nil,
                catNames: [], photoFile: nil, toolBackup: part)
        }
        for file in files {
            documents[file.records[0]] = document(.init(snapshotId: rootID.uuidString.lowercased(), kind: "json",
                path: file.path, part: 0, count: 1, sha256: file.sha256, payload: payload.base64EncodedString()))
        }
        for part in index.nodes ?? [] { documents[UUID(uuidString: part.snapshotId)!] = document(part) }
        guard let rootDocument = documents[rootID] else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-012", ToolBackupError.invalid) }
        await long.server.configureRestore(documents)
        let longClient = long.client()
        let oldLong = try await longClient.captureSessionCheckpoint()
        let restored = try await ToolBackupTransfer.restoreWithSession(
            .init(recordId: rootID, revision: 1, document: rootDocument), client: longClient) { _, _ in }
        try await longClient.requireSessionCheckpoint(restored.checkpoint)
        var oldLongRejected = false
        do { try await longClient.requireSessionCheckpoint(oldLong) } catch { oldLongRejected = true }
        guard oldLongRejected, await long.server.restorePages >= 3, await long.server.renewals >= 2,
              restored.saved.owner == long.initial.ownerId, restored.saved.index.files == index.files,
              try ToolBackupFiles.read(ToolBackupFiles.restoredSource(rootID, owner: long.initial.ownerId)
                .appendingPathComponent(files[0].path), maximum: 10) == payload else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-013", ToolBackupError.invalid) }

        for outcome in [PreservationDeviceSessionFixtureServer.Outcome.lostResponse, .unavailable, .wrongOwner] {
            let f = try PreservationDeviceSessionFixture.make(); defer { f.cleanup() }
            f.clock.advance(901); await f.server.configure(outcome)
            var rejected = false
            do { _ = try await f.client().prepareSession(expectedOwner: f.initial.ownerId) } catch { rejected = true }
            guard rejected, await f.server.renewals == 1, try f.store.load() == f.initial else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-014", ManagedPreservationError.secureStorage)
            }
            await f.server.configure(.success)
            _ = try await f.client().prepareSession(expectedOwner: f.initial.ownerId)
            guard await f.server.renewals == 2 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-015", ManagedPreservationError.invalidResponse) }
        }
        let osFailure = try PreservationDeviceSessionFixture.make(); defer { osFailure.cleanup() }
        osFailure.clock.advance(901); await osFailure.os.configure(fails: true)
        var stopped = false
        do { _ = try await osFailure.client().prepareSession() } catch { stopped = true }
        guard stopped, try osFailure.store.load() == osFailure.initial, await osFailure.server.renewals == 0 else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-016", ManagedPreservationError.secureStorage)
        }
        for state in [ManagedPreservationClient.AppleCredentialState.revoked, .notFound, .transferred] {
            let f = try PreservationDeviceSessionFixture.make(); defer { f.cleanup() }
            await f.os.configure(state)
            var rejected = false
            do { _ = try await f.client().prepareSession() } catch { rejected = true }
            guard rejected, try f.store.load() == nil, await f.server.renewals == 0 else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-017", ManagedPreservationError.secureStorage)
            }
        }
        let revoked = try PreservationDeviceSessionFixture.make(); defer { revoked.cleanup() }
        revoked.clock.advance(901); await revoked.server.configure(.unauthorized)
        var rejected = false
        do { _ = try await revoked.client().prepareSession() } catch { rejected = true }
        guard rejected, try revoked.store.load() == nil, await revoked.server.renewals == 1 else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-018", ManagedPreservationError.secureStorage)
        }
        // A renewal already in flight cannot publish after logout, a newer
        // login, deletion receipt, or caller cancellation.
        for race in 0..<4 {
            let f = try PreservationDeviceSessionFixture.make(); defer { f.cleanup() }
            let c = f.client(); f.clock.advance(901); await f.server.configure(.heldRenewal)
            let work = Task { try await c.prepareSession(expectedOwner: f.initial.ownerId) }
            try await wait { await f.server.entered() }
            let newer = replacement(f)
            if race == 0 { try await c.signOut() }
            if race == 1 { guard try f.store.save(newer, replacing: f.initial) else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-019", ManagedPreservationError.secureStorage) } }
            if race == 2 {
                try f.store.saveDeletionReceipt(.init(ownerId: f.initial.ownerId,
                    token: String(repeating: "d", count: 43), state: .unconfirmed), replacing: nil)
            }
            if race == 3 { work.cancel() }
            await f.server.release()
            var failed = false
            do { _ = try await work.value } catch { failed = true }
            guard failed else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-020", ManagedPreservationError.invalidResponse) }
            if race == 0 { guard try f.store.load() == nil, await f.server.revocations == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-021", ManagedPreservationError.secureStorage) } }
            if race == 1 { guard try f.store.load() == newer else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-022", ManagedPreservationError.secureStorage) } }
            if race >= 2 { guard try f.store.load() == f.initial else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-023", ManagedPreservationError.secureStorage) } }
        }
        // An ordinary access 401 preserves its renewal key; a late old 401
        // cannot expire or clear a newly published login.
        for replace in [false, true] {
            let f = try PreservationDeviceSessionFixture.make(); defer { f.cleanup() }
            let c = f.client(); await f.server.configure(.heldRead)
            let read = Task { try await c.membership() }
            try await wait { await f.server.entered() }
            let newer = replacement(f)
            if replace { guard try f.store.save(newer, replacing: f.initial) else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-024", ManagedPreservationError.secureStorage) } }
            await f.server.release()
            do { _ = try await read.value } catch { }
            guard let current = try f.store.load() else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-025", ManagedPreservationError.secureStorage) }
            if replace { guard current == newer else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-026", ManagedPreservationError.secureStorage) } }
            else { guard current.devicePrivateKey == f.initial.devicePrivateKey, current.expiresAt < f.clock.now() else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-027", ManagedPreservationError.secureStorage) } }
        }
        // A subjectless OS notification must not delete a newer authorized
        // credential while an older subject's state callback was suspended.
        let notification = try PreservationDeviceSessionFixture.make(); defer { notification.cleanup() }
        let notifiedClient = notification.client()
        await notification.os.configure(.revoked, hold: true)
        let notice = Task { try await notifiedClient.appleAuthorizationDidChange() }
        try await wait { await notification.os.entered() }
        let newer = replacement(notification)
        guard try notification.store.save(newer, replacing: notification.initial) else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-028", ManagedPreservationError.secureStorage) }
        await notification.os.release()
        do { _ = try await notice.value } catch { }
        guard try notification.store.load() == newer, await notification.server.revocations == 0 else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-SESSION-029", ManagedPreservationError.secureStorage)
        }
    }

    static func testManagedPreservationUsageBoundary() throws {
        #if DEBUG
        for scenario in ManagedPreservationUsage.ProductQuota.PrototypeScenario.allCases {
            try ManagedPreservationUsage.ProductQuota.prototype(scenario).validate()
        }
        #endif
        func read(_ records: [String: Any], productQuota: [String: Any]? = nil) throws -> ManagedPreservationUsage {
            var body: [String: Any] = ["version": 1, "accounting": "encrypted-records-v1",
                "storage": ["usedBytes": 0, "reservedBytes": 0, "limitBytes": 5_000_000_000,
                            "availableBytes": 5_000_000_000, "overLimit": false], "records": records]
            if let productQuota { body["productQuota"] = productQuota }
            let data = try JSONSerialization.data(withJSONObject: body)
            return try JSONDecoder().decode(ManagedPreservationUsage.self, from: data).validated()
        }
        let legacy = try read(["saved": 2, "pending": 0, "creationLimitReached": false])
        guard legacy.records.maximumRecords == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-USAGE-001", ManagedPreservationError.invalidResponse) }
        let policy: [String: Any] = ["version": 2, "byteUnit": "decimal", "recordUnit": "visible-records-v1",
            "plus": ["limitBytes": 3_000_000_000, "maximumRecords": 3000, "includesAppleFamily": false],
            "trial": ["limitBytes": 250_000_000, "maximumRecords": 3000, "durationDays": 14],
            "familyParticipationRequiresPersonalStoragePurchase": false]
        var unsupported = policy
        unsupported["plus"] = ["limitBytes": 3_000_000_000, "maximumRecords": 3000, "includesAppleFamily": true]
        var rejectedFamilyFlag = false
        do {
            _ = try read(["saved": 2, "pending": 0, "creationLimitReached": false], productQuota:
                ["policy": unsupported, "configurationStatus": "valid", "accountingStatus": "not_available", "enforcementStatus": "not_enabled"])
        } catch { rejectedFamilyFlag = true }
        guard rejectedFamilyFlag else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-USAGE-002", ManagedPreservationError.invalidResponse) }
        let pending: [String: Any] = ["policy": policy, "configurationStatus": "valid",
            "accountingStatus": "not_available", "enforcementStatus": "not_enabled", "usage": NSNull()]
        let records: [String: Any] = ["saved": 6000, "pending": 0, "maximumRecords": 200000, "creationLimitReached": false]
        let product = try read(records, productQuota: pending)
        guard product.productQuota?.policy?.plus.maximumRecords == 3000,
              product.productQuota?.usage == nil, product.records.saved == 6000,
              legacy.productQuota == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-USAGE-003", ManagedPreservationError.invalidResponse) }
        // A future ready response requires its own accounting validation first.
        for field in ["accountingStatus", "enforcementStatus", "configurationStatus"] {
            var invalid = pending; invalid[field] = "ready"
            var rejected = false
            do { _ = try read(records, productQuota: invalid) } catch { rejected = true }
            guard rejected else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-USAGE-004", ManagedPreservationError.invalidResponse) }
        }
        var invalidSettings = pending; invalidSettings["policy"] = NSNull(); invalidSettings["configurationStatus"] = "invalid"
        _ = try read(records, productQuota: invalidSettings)
        let reserved = try read(["saved": 0, "pending": 1, "maximumRecords": 1, "creationLimitReached": true])
        guard reserved.records.maximumRecords == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-USAGE-005", ManagedPreservationError.invalidResponse) }
        // A later reduction may put existing records above the configured limit.
        _ = try read(["saved": 2, "pending": 0, "maximumRecords": 1, "creationLimitReached": true])
        let invalidRecords: [[String: Any]] = [
            ["saved": 0, "pending": 0, "maximumRecords": 0, "creationLimitReached": false],
            ["saved": 0, "pending": 0, "maximumRecords": -1, "creationLimitReached": false],
            ["saved": 1, "pending": 1, "maximumRecords": 2, "creationLimitReached": false],
            ["saved": 0, "pending": 0, "maximumRecords": 2, "creationLimitReached": true],
            ["saved": Int64.max, "pending": 1, "creationLimitReached": true],
            ["saved": 0, "pending": 0, "maximumRecords": "200", "creationLimitReached": false]
        ]
        for records in invalidRecords {
            var rejected = false
            do { _ = try read(records) } catch { rejected = true }
            guard rejected else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-USAGE-006", ManagedPreservationError.invalidResponse) }
        }
    }

    @MainActor
    private static func testManagedPreservationAccountPresentationBoundary() async throws {
        func wait(_ condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !(await condition()) {
                guard ContinuousClock.now < deadline else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-001", ManagedPreservationError.interrupted) }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        // 11/6 (#808): the account screen also reads usage, beside membership.
        func settle(_ coordinator: ManagedPreservationCoordinator) async throws {
            try await wait { !coordinator.isBusy && !coordinator.membershipLoading && !coordinator.usageLoading }
        }

        // A real list 409 is the positive control, not a fabricated presentation
        // error. The account screen must never make that irrelevant request.
        let archive = try PreservationNativeFixture.make(.archiveChanged)
        defer { try? archive.cleanup() }
        let archiveUI = ManagedPreservationCoordinator(configuration: archive.configuration, client: archive.client)
        archiveUI.start(); try await settle(archiveUI)
        guard archiveUI.errorMessage == ManagedPreservationError.conflict.errorDescription,
              await archive.server.endpointCounts() == ["GET /v1/records": 1] else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-002", ManagedPreservationError.invalidResponse)
        }
        archiveUI.stop()

        let account = try PreservationNativeFixture.make(.archiveChanged)
        defer { try? account.cleanup() }
        let accountUI = ManagedPreservationCoordinator(configuration: account.configuration, client: account.client, purpose: .account)
        accountUI.start(); try await settle(accountUI)
        guard accountUI.isSignedIn, accountUI.membership?.canSave == true, accountUI.errorMessage == nil,
              accountUI.records.isEmpty, accountUI.usage != nil, accountUI.usageMessage == nil,
              await account.server.endpointCounts() == ["GET /v1/membership": 1, "GET /v1/usage": 1] else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-003", ManagedPreservationError.invalidResponse)
        }
        accountUI.refresh(); try await settle(accountUI)
        guard accountUI.isSignedIn, accountUI.membership?.canSave == true, accountUI.errorMessage == nil,
              accountUI.records.isEmpty, accountUI.selected == nil, accountUI.usage != nil,
              accountUI.pendingMemoDrafts.isEmpty, accountUI.pendingToolDeletions.isEmpty,
              await account.server.endpointCounts() == ["GET /v1/membership": 2, "GET /v1/usage": 2] else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-004", ManagedPreservationError.invalidResponse)
        }
        accountUI.stop()

        // Replace secure credentials only after the authenticated GET is in
        // flight. Even a new token for the same owner invalidates that response.
        for changeOwner in [true, false] {
            let fixture = try PreservationNativeFixture.make(.archiveChanged)
            defer { try? fixture.cleanup() }
            await fixture.server.holdNextMembershipResponse()
            let coordinator = ManagedPreservationCoordinator(configuration: fixture.configuration, client: fixture.client, purpose: .account)
            defer {
                coordinator.stop()
                Task { await fixture.server.releaseMembershipResponse() }
            }
            coordinator.start()
            try await wait { await fixture.server.membershipResponseIsHeld() }
            // Usage is not held: let it finish for the old credential first.
            try await wait { !coordinator.usageLoading }
            let replacement = ManagedPreservationSessionStore.Credential(token: String(repeating: "z", count: 43),
                ownerId: changeOwner ? UUID().uuidString.lowercased() : fixture.session.ownerId,
                expiresAt: fixture.session.expiresAt)
            guard try fixture.store.save(replacement, replacing: fixture.session) else {
                await fixture.server.releaseMembershipResponse()
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-005", ManagedPreservationError.secureStorage)
            }
            await fixture.server.releaseMembershipResponse(); try await settle(coordinator)
            guard !coordinator.isSignedIn, coordinator.membership == nil, coordinator.records.isEmpty,
                  coordinator.selected == nil, coordinator.usage == nil,
                  try fixture.store.load() == replacement,
                  await fixture.server.endpointCounts() == ["GET /v1/membership": 1, "GET /v1/usage": 1] else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-006", ManagedPreservationError.staleSession)
            }
            coordinator.stop()
        }

        // Disappearance must cancel publication, while a later start may still
        // use the intact credential. The old response stays blocked until then.
        let stopped = try PreservationNativeFixture.make(.archiveChanged)
        defer { try? stopped.cleanup() }
        await stopped.server.holdNextMembershipResponse()
        let stoppedUI = ManagedPreservationCoordinator(configuration: stopped.configuration, client: stopped.client, purpose: .account)
        defer {
            stoppedUI.stop()
            Task { await stopped.server.releaseMembershipResponse() }
        }
        stoppedUI.start(); try await wait { await stopped.server.membershipResponseIsHeld() }
        try await wait { !stoppedUI.usageLoading }
        stoppedUI.stop()
        guard stoppedUI.membership == nil, stoppedUI.records.isEmpty, stoppedUI.usage == nil,
              !stoppedUI.isBusy, !stoppedUI.membershipLoading else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-007", ManagedPreservationError.invalidResponse) }
        stoppedUI.start(); try await settle(stoppedUI)
        guard stoppedUI.membership?.canSave == true, stoppedUI.errorMessage == nil else {
            await stopped.server.releaseMembershipResponse()
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-008", ManagedPreservationError.invalidResponse)
        }
        await stopped.server.releaseMembershipResponse()
        try await wait { await stopped.server.membershipResponseCount() == 2 }
        // Give the canceled presentation task its final actor turn; neither its
        // success nor cancellation may erase the newer view's membership.
        try await Task.sleep(for: .milliseconds(20))
        guard stoppedUI.isSignedIn, stoppedUI.membership?.canSave == true, stoppedUI.errorMessage == nil,
              stoppedUI.records.isEmpty, stoppedUI.usage != nil,
              await stopped.server.endpointCounts() == ["GET /v1/membership": 2, "GET /v1/usage": 2] else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-009", ManagedPreservationError.staleSession)
        }
        stoppedUI.stop()

        let unauthorized = try PreservationNativeFixture.make(.unauthorizedMembership)
        defer { try? unauthorized.cleanup() }
        let unauthorizedUI = ManagedPreservationCoordinator(configuration: unauthorized.configuration, client: unauthorized.client, purpose: .account)
        unauthorizedUI.start(); try await settle(unauthorizedUI)
        // An observation-only 401 preserves an in-flight save batch's session.
        let observationSessionRemainsValid = try await unauthorized.client.hasSession()
        guard observationSessionRemainsValid, unauthorizedUI.isSignedIn, unauthorizedUI.membership == nil,
              unauthorizedUI.membershipMessage == ManagedPreservationError.unavailable.errorDescription,
              unauthorizedUI.errorMessage == nil,
              try unauthorized.store.load() == unauthorized.session,
              unauthorizedUI.records.isEmpty, unauthorizedUI.usage != nil,
              await unauthorized.server.endpointCounts() == ["GET /v1/membership": 1, "GET /v1/usage": 1] else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-010", ManagedPreservationError.authenticationRequired)
        }
        unauthorizedUI.stop()

        let deleting = try PreservationNativeFixture.make(.deletionElsewhere)
        defer { try? deleting.cleanup() }
        try await deleting.client.requestAccountDeletion()
        let beforeDeletion = await deleting.server.endpointCounts()
        let deletionUI = ManagedPreservationCoordinator(configuration: deleting.configuration, client: deleting.client, purpose: .account)
        deletionUI.start(); try await settle(deletionUI)
        guard deletionUI.accountDeletionState == .requestedElsewhere, !deletionUI.isSignedIn,
              deletionUI.membership == nil, deletionUI.records.isEmpty, deletionUI.usage == nil,
              await deleting.server.endpointCounts() == beforeDeletion else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-ACCOUNT-011", ManagedPreservationError.invalidResponse)
        }
        deletionUI.stop()
    }

    @MainActor
    static func testManagedPreservationMembershipBoundary() async throws {
        try testManagedPreservationUsageBoundary()
        try await testManagedPreservationDeletionReceiptBoundary()
        try await testManagedPreservationSignInFeedback()
        try await testManagedPreservationDeviceSessionRenewal()
        try await testManagedPreservationAccountPresentationBoundary()
        guard !ManagedPreservationConfiguration.current.isEnabled,
              BillingProtocolV1.isSupportedSignedRequest(method: "POST", pathname: "/v1/preservation/membership-link"),
              !BillingProtocolV1.isSupportedSignedRequest(method: "GET", pathname: "/v1/preservation/membership-link"),
              !BillingProtocolV1.isSupportedSignedRequest(method: "POST", pathname: "/v1/preservation/membership-link/other")
        else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-001", ManagedPreservationError.invalidResponse) }
        for scenario in [PreservationFixtureScenario.wrongOwner, .wrongAudience, .wrongPath, .tamperedBody, .expired,
                         .changedKey, .changedSession, .missingKey, .wrongInstallation] {
            let f = try PreservationNativeFixture.make(scenario); defer { try? f.cleanup() }
            var rejected = false
            do { _ = try await f.client.linkMembership(consent: true) } catch { rejected = true }
            let counts = await f.server.counts()
            guard rejected, counts.completes == 0, counts.saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-002", ManagedPreservationError.invalidResponse) }
        }
        for scenario in [PreservationFixtureScenario.changedKeyAfterLink, .changedSessionAfterLink,
                         .changedKeyDuringStatus, .changedSessionDuringStatus] {
            let f = try PreservationNativeFixture.make(scenario); defer { try? f.cleanup() }
            var rejected = false
            do { _ = try await f.client.linkMembership(consent: true) } catch { rejected = true }
            let counts = await f.server.counts()
            guard rejected, counts.completes == 1, counts.saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-003", ManagedPreservationError.invalidResponse) }
        }
        let f = try PreservationNativeFixture.make(.firstFailure); defer { try? f.cleanup() }
        do { _ = try await f.client.linkMembership(consent: false); throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-004", ManagedPreservationError.invalidResponse) }
        catch ManagedPreservationError.membershipLinkConsent { }
        let untouched = await f.server.counts()
        guard untouched.issues == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-005", ManagedPreservationError.invalidResponse) }
        var failed = false
        do { _ = try await f.client.linkMembership(consent: true) } catch { failed = true }
        let afterFailure = try await f.client.membership()
        guard failed, !afterFailure.linked else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-006", ManagedPreservationError.invalidResponse) }
        let unlinkedRetention = try await f.client.retention()
        guard unlinkedRetention.status == .unlinked, unlinkedRetention.dueAt == nil,
              !unlinkedRetention.paused else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-007", ManagedPreservationError.invalidResponse) }
        let result = try await f.client.linkMembership(consent: true)
        let counts = await f.server.counts()
        guard result.linked, result.status == .expired, !result.canSave, counts.issues == 2, counts.completes == 2,
              counts.saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-008", ManagedPreservationError.invalidResponse) }
        let page = try await f.client.list()
        guard page.items.count == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-009", ManagedPreservationError.invalidResponse) }
        _ = try await f.client.detail(PreservationFixtureServer.recordID)
        let usage = try await f.client.usage()
        guard usage.storage.usedBytes == 1_048_576, usage.storage.availableBytes == 4_998_951_424,
              usage.records.saved == 1, usage.records.maximumRecords == 200 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-010", ManagedPreservationError.invalidResponse) }
        let retention = try await f.client.retention()
        guard retention.status == .expired, retention.dueAt != nil,
              retention.finalNoticeDeliveredAt == nil else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-011", ManagedPreservationError.invalidResponse)
        }
        for (scenario, expected) in [(PreservationFixtureScenario.malformedRetention, ManagedPreservationError.invalidResponse),
                                     (.changedSessionDuringRetention, .staleSession),
                                     (.unavailableRetention, .unavailable)] {
            let fixture = try PreservationNativeFixture.make(scenario); defer { try? fixture.cleanup() }
            var rejected = false
            do { _ = try await fixture.client.retention() }
            catch let error as ManagedPreservationError where error == expected { rejected = true }
            guard rejected else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-012", ManagedPreservationError.invalidResponse) }
        }
        for (scenario, expected) in [(PreservationFixtureScenario.malformedUsage, ManagedPreservationError.accountingUnavailable),
                                     (.changedSessionDuringUsage, .staleSession),
                                     (.unavailableUsage, .accountingUnavailable)] {
            let fixture = try PreservationNativeFixture.make(scenario); defer { try? fixture.cleanup() }
            var rejected = false
            do { _ = try await fixture.client.usage() }
            catch let error as ManagedPreservationError where error == expected { rejected = true }
            guard rejected else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-013", ManagedPreservationError.invalidResponse) }
        }
        let contact = try await f.client.noticeContact()
        guard contact.email == "owner@example.com", contact.source == "apple" else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-014", ManagedPreservationError.invalidResponse)
        }
        for (scenario, expected) in [(PreservationFixtureScenario.malformedNoticeContact, ManagedPreservationError.invalidResponse),
                                     (.changedSessionDuringNoticeContact, .staleSession)] {
            let fixture = try PreservationNativeFixture.make(scenario); defer { try? fixture.cleanup() }
            var rejected = false
            do { _ = try await fixture.client.noticeContact() }
            catch let error as ManagedPreservationError where error == expected { rejected = true }
            guard rejected else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-015", ManagedPreservationError.invalidResponse) }
        }
        let lost = try PreservationNativeFixture.make(.lostResult); defer { try? lost.cleanup() }
        do { _ = try await lost.client.linkMembership(consent: true) } catch { }
        let afterLostResult = try await lost.client.membership()
        guard afterLostResult.linked else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-016", ManagedPreservationError.invalidResponse) }
        let lostCounts = await lost.server.counts()
        guard lostCounts.completes == 1, lostCounts.saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-017", ManagedPreservationError.invalidResponse) }

        // Linking must invalidate an already displayed "unlinked" carry-out
        // snapshot instead of leaving a known-false status on the screen.
        let linking = try PreservationNativeFixture.make(); defer { try? linking.cleanup() }
        let linkingUI = ManagedPreservationCoordinator(configuration: linking.configuration, client: linking.client)
        func settleLink() async throws {
            let deadline = Date().addingTimeInterval(5)
            while (linkingUI.isBusy || linkingUI.membershipLoading) && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            guard !linkingUI.isBusy, !linkingUI.membershipLoading else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-018", ManagedPreservationError.interrupted) }
        }
        linkingUI.start(); try await settleLink()
        linkingUI.checkRetention(); try await settleLink()
        guard linkingUI.retention?.status == .unlinked else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-019", ManagedPreservationError.invalidResponse) }
        linkingUI.connectMembership(consent: true)
        guard linkingUI.retention == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-020", ManagedPreservationError.invalidResponse) }
        try await settleLink()
        guard linkingUI.membership?.linked == true, linkingUI.retention == nil else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-021", ManagedPreservationError.invalidResponse)
        }
        linkingUI.stop()

        // Eligibility can change after the screen check. The server remains
        // authoritative, and a rejected save must clear stale positive UI state.
        let rejected = try PreservationNativeFixture.make(.saveRejected); defer { try? rejected.cleanup() }
        let document = ManagedPreservationDocument(text: "選んだメモ", capturedAt: nil, writtenAt: nil,
            updatedAt: nil, catNames: [], photoFile: nil)
        let coordinator = ManagedPreservationCoordinator(configuration: rejected.configuration,
            draft: .init(recordID: UUID(), document: document, jpegData: nil), client: rejected.client)
        func settle() async throws {
            let deadline = Date().addingTimeInterval(5)
            while (coordinator.isBusy || coordinator.membershipLoading) && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            guard !coordinator.isBusy, !coordinator.membershipLoading else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-022", ManagedPreservationError.interrupted) }
        }
        coordinator.start(); try await settle()
        guard coordinator.membership?.canSave == true else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-023", ManagedPreservationError.invalidResponse) }
        let automaticCounts = await rejected.server.counts()
        guard automaticCounts.issues == 0, automaticCounts.completes == 0, automaticCounts.saves == 0 else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-024", ManagedPreservationError.invalidResponse)
        }
        coordinator.consentToNewSave = true
        coordinator.saveSelectedCopy(); try await settle()
        guard coordinator.membership == nil, !coordinator.draftWasSaved, coordinator.records.count == 1,
              coordinator.errorMessage == ManagedPreservationError.membershipRequired.errorDescription else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-025", ManagedPreservationError.invalidResponse)
        }
        coordinator.stop()

        // A cached client must reject a changed vault during a mutation, but an
        // explicit entry/sign-in preparation can recover without making a new view.
        let rebinding = try PreservationNativeFixture.make(); defer { try? rebinding.cleanup() }
        _ = try await rebinding.client.hasSession()
        let replacement = ManagedPreservationSessionStore.Credential(token: String(repeating: "c", count: 43),
            ownerId: UUID().uuidString.lowercased(), expiresAt: Date().addingTimeInterval(600))
        guard try rebinding.store.save(replacement, replacing: rebinding.session) else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-026", ManagedPreservationError.secureStorage)
        }
        var refusedStale = false
        do { _ = try await rebinding.client.hasSession() }
        catch let error as ManagedPreservationError where error == .staleSession { refusedStale = true }
        guard refusedStale else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-027", ManagedPreservationError.invalidResponse) }
        try await rebinding.client.reloadSessionFromSecureStorage()
        guard try await rebinding.client.sessionOwnerID() == replacement.ownerId,
              await rebinding.server.counts().saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-028", ManagedPreservationError.invalidResponse) }

        let outage = try PreservationNativeFixture.make(.unavailableMembership); defer { try? outage.cleanup() }
        let outageUI = ManagedPreservationCoordinator(configuration: outage.configuration, client: outage.client)
        outageUI.start()
        let outageDeadline = Date().addingTimeInterval(5)
        while (outageUI.isBusy || outageUI.membershipLoading) && Date() < outageDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard outageUI.records.count == 1, outageUI.errorMessage == nil, outageUI.membership == nil,
              outageUI.membershipMessage != nil, !outageUI.membershipLoading,
              await outage.server.counts().saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-029", ManagedPreservationError.invalidResponse) }
        outageUI.stop()

        for (scenario, code) in [(PreservationFixtureScenario.requestRejected, "S01"), (.saveTimedOut, "S02")] {
            let fixture = try PreservationNativeFixture.make(scenario); defer { try? fixture.cleanup() }
            let copyUI = ManagedPreservationCoordinator(configuration: fixture.configuration,
                draft: .init(recordID: PreservationFixtureServer.recordID, document: document, jpegData: nil),
                client: fixture.client)
            func settleFailure() async throws {
                let deadline = Date().addingTimeInterval(5)
                while (copyUI.isBusy || copyUI.membershipLoading) && Date() < deadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                guard !copyUI.isBusy, !copyUI.membershipLoading else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-030", ManagedPreservationError.interrupted) }
            }
            copyUI.start(); try await settleFailure()
            guard copyUI.membership?.canSave == true else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-031", ManagedPreservationError.invalidResponse) }
            copyUI.consentToNewSave = true
            copyUI.saveSelectedCopy(); try await settleFailure()
            guard copyUI.saveFailureCode == code,
                  copyUI.copyState == (scenario == .requestRejected ? .failed : .needsConfirmation),
                  await fixture.server.counts().saves == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-032", ManagedPreservationError.invalidResponse) }
            if scenario == .saveTimedOut {
                copyUI.confirmCopyResult(); try await settleFailure()
                guard copyUI.copyState == .failed, copyUI.saveFailureCode == code,
                      copyUI.errorMessage == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-033", ManagedPreservationError.invalidResponse) }
            }
            copyUI.stop()
        }

        // A lost PUT response is not a failure. Verify its ID/content (including
        // Date() sub-millisecond rounding) before enabling a manual retry.
        for scenario in [PreservationFixtureScenario.copyResultLost, .copyNotCommitted] {
            let fixture = try PreservationNativeFixture.make(scenario); defer { try? fixture.cleanup() }
            var copyDocument = document; copyDocument.writtenAt = Date()
            let copyUI = ManagedPreservationCoordinator(configuration: fixture.configuration,
                draft: .init(recordID: PreservationFixtureServer.recordID, document: copyDocument, jpegData: nil),
                client: fixture.client)
            func settleCopy() async throws {
                let deadline = Date().addingTimeInterval(5)
                while (copyUI.isBusy || copyUI.membershipLoading) && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
                guard !copyUI.isBusy, !copyUI.membershipLoading else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-034", ManagedPreservationError.interrupted) }
            }
            copyUI.start(); try await settleCopy()
            copyUI.consentToNewSave = true
            copyUI.saveSelectedCopy(); try await settleCopy()
            guard copyUI.copyState == .needsConfirmation else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-035", ManagedPreservationError.invalidResponse) }
            copyUI.saveSelectedCopy(); try await settleCopy()
            guard await fixture.server.counts().saves == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-036", ManagedPreservationError.invalidResponse) }
            let other = ManagedPreservationSessionStore.Credential(token: String(repeating: "c", count: 43),
                ownerId: UUID().uuidString.lowercased(), expiresAt: Date().addingTimeInterval(600))
            guard try fixture.store.save(other, replacing: fixture.session) else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-037", ManagedPreservationError.staleSession) }
            // Compare-and-replace uses the persisted wire value, whose Date is
            // millisecond-normalized. The pre-encoding Date() is not that value.
            guard let persistedOther = try fixture.store.load(),
                  persistedOther.token == other.token, persistedOther.ownerId == other.ownerId else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-038", ManagedPreservationError.secureStorage)
            }
            copyUI.start(); try await settleCopy()
            guard copyUI.copyState == .deviceOnly, copyUI.records.isEmpty else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-039", ManagedPreservationError.staleSession) }
            guard try fixture.store.save(fixture.session, replacing: persistedOther) else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-040", ManagedPreservationError.staleSession) }
            copyUI.start(); try await settleCopy()
            guard copyUI.copyState == .needsConfirmation else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-041", ManagedPreservationError.invalidResponse) }
            copyUI.confirmCopyResult(); try await settleCopy()
            guard copyUI.copyState == (scenario == .copyResultLost ? .stored : .failed),
                  await fixture.server.counts().saves == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-042", ManagedPreservationError.invalidResponse) }
            copyUI.stop()
        }

        // A bad accounting response must not turn the successful record list
        // into an empty archive or a fabricated amount of free space.
        let invalid = try PreservationNativeFixture.make(.malformedUsage); defer { try? invalid.cleanup() }
        let invalidUI = ManagedPreservationCoordinator(configuration: invalid.configuration, client: invalid.client)
        invalidUI.start()
        var deadline = Date().addingTimeInterval(5)
        while (invalidUI.isBusy || invalidUI.usageLoading) && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard invalidUI.isSignedIn, invalidUI.records.count == 1, invalidUI.usage == nil,
              invalidUI.usageMessage != nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-043", ManagedPreservationError.invalidResponse) }
        invalidUI.stop()

        // A session swap while fetching usage must erase the prior owner's
        // list and never publish that owner's capacity to the next session.
        let switched = try PreservationNativeFixture.make(.changedSessionDuringUsage)
        defer { try? switched.cleanup() }
        let switchedUI = ManagedPreservationCoordinator(configuration: switched.configuration, client: switched.client)
        switchedUI.start()
        deadline = Date().addingTimeInterval(5)
        while (switchedUI.isBusy || switchedUI.usageLoading) && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard !switchedUI.isSignedIn, switchedUI.records.isEmpty, switchedUI.usage == nil else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-044", ManagedPreservationError.staleSession)
        }
        switchedUI.stop()

        // Exercise the durable-draft failure path without a private Keychain hook:
        // the store rejects this oversized local edit before writing any item.
        let local = try PreservationNativeFixture.make(); defer { try? local.cleanup() }
        let localUI = ManagedPreservationCoordinator(configuration: local.configuration, client: local.client)
        func settleLocal() async throws {
            let deadline = Date().addingTimeInterval(5)
            while (localUI.isBusy || localUI.membershipLoading) && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            guard !localUI.isBusy, !localUI.membershipLoading else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-045", ManagedPreservationError.interrupted) }
        }
        localUI.start(); try await settleLocal()
        guard let record = localUI.records.first else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-046", ManagedPreservationError.invalidResponse) }
        localUI.open(record); try await settleLocal()
        localUI.editedText = String(repeating: "a", count: 262_145)
        localUI.retainUnsentEdit()
        guard localUI.hasUnsecuredMemo, localUI.draftRecoveryWarning != nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-047", ManagedPreservationError.invalidResponse) }
        localUI.closeDetail()
        guard localUI.selected != nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-048", ManagedPreservationError.invalidResponse) }
        localUI.stop(); localUI.start(); try await settleLocal()
        guard localUI.hasUnsecuredMemo, localUI.pendingMemoDrafts.count == 1 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-049", ManagedPreservationError.invalidResponse) }
        localUI.signOut(); try await settleLocal()
        guard localUI.hasUnsecuredMemo, localUI.pendingMemoDrafts.isEmpty else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-050", ManagedPreservationError.staleSession) }
        localUI.discardUnsecuredMemos()
        guard !localUI.hasUnsecuredMemo, await local.server.counts().saves == 0 else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-051", ManagedPreservationError.invalidResponse) }
    }

    @MainActor
    private static func testManagedPreservationDeletionReceiptBoundary() async throws {
        let cancelled = try PreservationNativeFixture.make(); defer { try? cancelled.cleanup() }
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await cancelled.client.requestAccountDeletion()
        }
        do { try await attempt.value; throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-001", ManagedPreservationError.invalidResponse) }
        catch is CancellationError { }
        guard try cancelled.store.deletionReceipt() == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-002", ManagedPreservationError.invalidResponse) }
        for scenario in [PreservationFixtureScenario.deletionDisabled, .deletionUnauthorized] {
            let f = try PreservationNativeFixture.make(scenario); defer { try? f.cleanup() }
            do { try await f.client.requestAccountDeletion(); throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-003", ManagedPreservationError.invalidResponse) }
            catch ManagedPreservationError.deletionNotAccepted { }
            guard try f.store.deletionReceipt() == nil, try f.store.load() == f.session else {
                throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-004", ManagedPreservationError.invalidResponse)
            }
        }
        let lost = try PreservationNativeFixture.make(.deletionResultLost); defer { try? lost.cleanup() }
        do { try await lost.client.requestAccountDeletion(); throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-005", ManagedPreservationError.invalidResponse) }
        catch ManagedPreservationError.unavailable { }
        guard let receipt = try lost.store.deletionReceipt(), receipt.state == .unconfirmed else {
            throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-006", ManagedPreservationError.invalidResponse)
        }
        _ = try lost.store.clear(ifMatching: lost.session)
        let resumed = ManagedPreservationClient(configuration: lost.configuration,
            requestOverride: { request, maximum in try await lost.server.request(request, maximum: maximum) })
        guard try await resumed.checkAccountDeletion() == .processing,
              try await resumed.checkAccountDeletion() == .completed else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-007", ManagedPreservationError.invalidResponse) }
        let other = try PreservationNativeFixture.make(.deletionElsewhere); defer { try? other.cleanup() }
        try await other.client.requestAccountDeletion()
        guard try other.store.deletionReceipt()?.state == .requestedElsewhere,
              try other.store.load() == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-008", ManagedPreservationError.invalidResponse) }
        try await other.client.dismissCompletedDeletion()
        guard try other.store.deletionReceipt() == nil else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-009", ManagedPreservationError.invalidResponse) }
        let interrupted = try PreservationNativeFixture.make(.deletionElsewhereLost); defer { try? interrupted.cleanup() }
        do { try await interrupted.client.requestAccountDeletion(); throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-010", ManagedPreservationError.invalidResponse) }
        catch ManagedPreservationError.unavailable { }
        guard try interrupted.store.deletionReceipt()?.state == .resolvingPending else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-011", ManagedPreservationError.invalidResponse) }
        _ = try interrupted.store.clear(ifMatching: interrupted.session)
        let again = ManagedPreservationClient(configuration: interrupted.configuration,
            requestOverride: { request, maximum in try await interrupted.server.request(request, maximum: maximum) })
        guard try await again.checkAccountDeletion() == .requestedElsewhere else { throw SharingRuntimeSelfTestRunner.recordAssertionFailure("MPM-DELETE-012", ManagedPreservationError.invalidResponse) }
        try await again.dismissCompletedDeletion()
    }

    private static func opaque(_ byte: UInt8) -> String {
        Data(repeating: byte, count: 16).base64URLEncodedString()
    }

}
#endif
