import CryptoKit
import Foundation

/// Relay restriction on the shared copy, independent of delivery revocation.
/// Only an entirely absent pair is a legacy response; null/partial pairs fail.
struct MomentModerationStatus: Codable, Equatable, Sendable {
    let revision: Int
    let hidden: Bool
    static let unrestricted = Self(revision: 0, hidden: false)

    private enum CodingKeys: String, CodingKey {
        case revision = "moderationRevision", hidden = "moderationHidden"
    }

    init(revision: Int, hidden: Bool) {
        self.revision = revision
        self.hidden = hidden
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if !values.contains(.revision) && !values.contains(.hidden) {
            self = .unrestricted
            return
        }
        revision = try values.decode(Int.self, forKey: .revision)
        hidden = try values.decode(Bool.self, forKey: .hidden)
        _ = try validated()
    }

    func validated() throws -> Self {
        guard revision >= 0, revision <= 9_007_199_254_740_991,
              revision != 0 || !hidden else { throw MomentSharingError.invalidPayload }
        return self
    }
}

/// A 404 received after a changes snapshot hides without inventing a revision.
/// Equal/older releases cannot clear that uncertainty; a newer event can.
struct MomentModerationOverlay: Codable, Equatable, Sendable {
    let momentID: String
    var status: MomentModerationStatus
    var downloadHidden: Bool
    let committedAt: Date

    var isHidden: Bool { status.hidden || downloadHidden }

    mutating func apply(_ incoming: MomentModerationStatus, downloadHidden: Bool = false) throws {
        _ = try incoming.validated()
        if incoming.revision > status.revision {
            status = incoming
            self.downloadHidden = downloadHidden
        } else if incoming.revision == status.revision {
            // Inconsistent equal revisions fail closed and cannot be used as a release.
            status = MomentModerationStatus(revision: status.revision,
                hidden: status.hidden || incoming.hidden)
            self.downloadHidden = self.downloadHidden || downloadHidden
        } else if downloadHidden {
            self.downloadHidden = true
        }
    }
}

struct MomentReportResponse: Decodable, Equatable, Identifiable, Sendable {
    enum Template: String, Decodable, Sendable {
        case hide, release
        case noAction = "no_action"

        var message: String {
            switch self {
            case .hide: NSLocalizedString("通報いただいた写真を、いったん見えないようにしました。", comment: "")
            case .release: NSLocalizedString("確認の結果、写真を元どおり見られるようにしました。期限が切れている場合などは表示されません。", comment: "")
            case .noAction: NSLocalizedString("通報いただいた内容を確認しました。今回は、写真はそのままにします。", comment: "")
            }
        }
    }
    let id: String
    let reportID: String
    let templateCode: Template
    let createdAt: Int
    let expiresAt: Int

    static func isReadWindowOpen(reportOnlyUntil: Date?, now: Date) -> Bool {
        reportOnlyUntil.map { now < $0 } ?? true
    }

    func isVisible(reportOnlyUntil: Date?, now: Date) -> Bool {
        Self.isReadWindowOpen(reportOnlyUntil: reportOnlyUntil, now: now)
            && now < Date(timeIntervalSince1970: Double(expiresAt))
    }

    private enum CodingKeys: String, CodingKey {
        case id, reportID = "reportId", templateCode, createdAt, expiresAt
    }
}

/// This is an authenticated read result, never a read receipt or a sending ACK.
struct MomentReportResponsesPage: Decodable, Sendable {
    let protocolVersion: Int
    let responses: [MomentReportResponse]
    let hasMore: Bool
    let nextCursor: String

    func validated(after cursor: String?, now: Date = .now) throws -> Self {
        guard protocolVersion == MomentSharingProtocol.version, responses.count <= 100,
              Set(responses.map(\.id)).count == responses.count,
              cursor == nil || Self.isCursor(cursor!),
              responses.allSatisfy({ row in
                  Self.isCursor(row.id) && row.id != cursor
                    && PrivateWindowNameSyncProtocol.isOpaqueIdentifier(row.reportID)
                    && row.createdAt > 0 && row.expiresAt > row.createdAt
                    && Double(row.createdAt) <= now.timeIntervalSince1970
                        + MomentSharingProtocol.maximumRelayClockSkewSeconds
              }),
              nextCursor == (responses.last?.id ?? ""),
              !hasMore || !responses.isEmpty
        else { throw MomentSharingError.invalidPayload }
        return self
    }

    static func isCursor(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }
}

enum MomentSharingProtocol {
    static let version = 2
    static let APIPathVersion = "v2"
    static let maximumCanonicalPixelDimension = 2_048
    static let maximumObjectCiphertextBytes = 1_024 * 1_024
    static let maximumMediaCiphertextBytes = maximumObjectCiphertextBytes - 96 * 1_024
    static let maximumManifestCiphertextBytes = 64 * 1_024
    static let maximumWrappedKeyBytes = 512
    static let moderationVersion = 1
    static let acknowledgedRetentionSeconds: TimeInterval = 7 * 24 * 60 * 60
    static let unreceivedRetentionSeconds: TimeInterval = 30 * 24 * 60 * 60
    static let reportContentRetentionSeconds: TimeInterval = 7 * 24 * 60 * 60
    /// Must match the relay's MOMENT_UPLOAD_TTL_SECONDS. Relay wall-clock
    /// values never become unbounded local-retention authority.
    static let maximumUploadLeaseSeconds: TimeInterval = 60 * 60
    static let maximumRelayClockSkewSeconds: TimeInterval = 5 * 60
    /// Must match the relay's report-only window. A signed but malformed
    /// deadline may shorten this safety window, never extend local retention
    /// or authorization beyond one day plus explicit clock skew.
    static let maximumReportOnlyWindowSeconds: TimeInterval = 24 * 60 * 60
    /// Must match the relay's IDEMPOTENCY_TTL_SECONDS. A lost commit response
    /// can only be reconciled while the relay retains that exact response.
    static let commitReplayRetentionSeconds: TimeInterval = 2 * 24 * 60 * 60

    static func validatedUploadExpiry(
        _ expiresAt: Date,
        receivedAt: Date
    ) throws -> Date {
        guard expiresAt > receivedAt.addingTimeInterval(-maximumRelayClockSkewSeconds),
              expiresAt <= receivedAt.addingTimeInterval(
                maximumUploadLeaseSeconds + maximumRelayClockSkewSeconds
              )
        else { throw MomentSharingError.invalidPayload }
        return expiresAt
    }

    static func boundedReportOnlyUntil(
        _ until: Date,
        receivedAt: Date
    ) throws -> Date {
        guard until > receivedAt.addingTimeInterval(-maximumRelayClockSkewSeconds)
        else { throw MomentSharingError.invalidPayload }
        return min(
            until,
            receivedAt.addingTimeInterval(
                maximumReportOnlyWindowSeconds + maximumRelayClockSkewSeconds
            )
        )
    }

    /// Treat the relay deadline as closed only after the explicit clock-skew
    /// allowance. Keeping the local safety/reporting gate slightly longer can
    /// never re-enable normal delivery: the durable handoff marker remains
    /// fail-closed throughout this interval.
    static func isReportOnlyWindowClosed(
        until: Date,
        now: Date = .now
    ) -> Bool {
        until.addingTimeInterval(maximumRelayClockSkewSeconds) <= now
    }
}

/// The private-window label is synchronized independently from photos. The
/// relay only sees this small opaque AEAD value and ordering metadata; the
/// plaintext display name is never a server field, log field, identifier, or
/// part of pairing authority.
enum PrivateWindowNameSyncProtocol {
    static let version = 1
    static let maximumCiphertextBytes = 512
    static let maximumClientRevision = 9_007_199_254_740_991

    static func isOpaqueIdentifier(_ value: String) -> Bool {
        guard (8...128).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57)
                || ($0 >= 65 && $0 <= 90)
                || ($0 >= 97 && $0 <= 122)
                || $0 == 45
                || $0 == 95
        }
    }
}

struct PrivateWindowNameCiphertextContext: Codable, Equatable, Sendable {
    var protocolVersion: Int = PrivateWindowNameSyncProtocol.version
    let spaceID: String
    let ownerMemberID: String
    let ownerRevision: Int
    let keyEpoch: Int

    func validated() throws -> Self {
        guard protocolVersion == PrivateWindowNameSyncProtocol.version,
              PrivateWindowNameSyncProtocol.isOpaqueIdentifier(spaceID),
              PrivateWindowNameSyncProtocol.isOpaqueIdentifier(ownerMemberID),
              (0...PrivateWindowNameSyncProtocol.maximumClientRevision)
                .contains(ownerRevision),
              keyEpoch >= 1
        else { throw MomentSharingError.invalidPayload }
        return self
    }

    fileprivate func canonicalFields() throws -> [String] {
        _ = try validated()
        return [
            "NW2.WINDOW-NAME-CIPHERTEXT",
            String(protocolVersion),
            spaceID,
            ownerMemberID,
            String(ownerRevision),
            String(keyEpoch)
        ]
    }
}

struct PrivateWindowNamePreparedPayload: Codable, Equatable, Sendable {
    let context: PrivateWindowNameCiphertextContext
    let ciphertext: Data
    let ciphertextSHA256: Data
    let ownerSignature: Data

    func validated() throws -> Self {
        _ = try context.validated()
        guard (29...PrivateWindowNameSyncProtocol.maximumCiphertextBytes)
            .contains(ciphertext.count),
              ciphertextSHA256.count == 32,
              ciphertextSHA256 == Data(SHA256.hash(data: ciphertext)),
              ownerSignature.count == 64
        else { throw MomentSharingError.invalidPayload }
        return self
    }
}

enum PrivateWindowNameCrypto {
    private static let plaintextByteCount = 1 + 8 + 2
        + PrivateWindowDisplayName.maximumUTF8ByteCount

    static func prepare(
        displayName rawDisplayName: String,
        context: PrivateWindowNameCiphertextContext,
        roomKey: Data,
        ownerSigningPrivateKey: Data
    ) throws -> PrivateWindowNamePreparedPayload {
        let context = try context.validated()
        let displayName = PrivateWindowDisplayName.normalized(rawDisplayName)
        guard roomKey.count == 32,
              ownerSigningPrivateKey.count == 32,
              PrivateWindowDisplayName.isValid(displayName),
              !displayName.isEmpty
        else { throw MomentSharingError.invalidPayload }
        let plaintext = try encodedPlaintext(
            displayName: displayName,
            ownerRevision: context.ownerRevision
        )
        let aad = try canonicalData(context.canonicalFields())
        let key = derivedKey(roomKey: roomKey, aad: aad)
        let ciphertext: Data
        do {
            ciphertext = try ChaChaPoly.seal(
                plaintext,
                using: key,
                authenticating: aad
            ).combined
        } catch {
            throw MomentSharingError.invalidPayload
        }
        let hash = Data(SHA256.hash(data: ciphertext))
        let signature: Data
        do {
            signature = try Curve25519.Signing.PrivateKey(
                rawRepresentation: ownerSigningPrivateKey
            ).signature(for: recordData(context: context, ciphertextSHA256: hash))
        } catch {
            throw MomentSharingError.invalidPayload
        }
        return try PrivateWindowNamePreparedPayload(
            context: context,
            ciphertext: ciphertext,
            ciphertextSHA256: hash,
            ownerSignature: signature
        ).validated()
    }

    static func open(
        _ payload: PrivateWindowNamePreparedPayload,
        roomKey: Data,
        ownerSigningPublicKey: Data
    ) throws -> String {
        let payload = try payload.validated()
        guard roomKey.count == 32,
              ownerSigningPublicKey.count == 32,
              (try? Curve25519.Signing.PublicKey(
                rawRepresentation: ownerSigningPublicKey
              ).isValidSignature(
                payload.ownerSignature,
                for: recordData(
                    context: payload.context,
                    ciphertextSHA256: payload.ciphertextSHA256
                )
              )) == true
        else { throw MomentSharingError.invalidPayload }
        let aad = try canonicalData(payload.context.canonicalFields())
        let plaintext: Data
        do {
            plaintext = try ChaChaPoly.open(
                ChaChaPoly.SealedBox(combined: payload.ciphertext),
                using: derivedKey(roomKey: roomKey, aad: aad),
                authenticating: aad
            )
        } catch {
            throw MomentSharingError.invalidPayload
        }
        let opened = try decodePlaintext(plaintext)
        guard opened.ownerRevision == payload.context.ownerRevision else {
            throw MomentSharingError.invalidPayload
        }
        return opened.displayName
    }

    private static func derivedKey(roomKey: Data, aad: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: roomKey),
            salt: Data(SHA256.hash(data: domainData("key-salt", root: aad))),
            info: Data("jp.nekowidget.private-window-name.v1".utf8),
            outputByteCount: 32
        )
    }

    static func recordData(
        context: PrivateWindowNameCiphertextContext,
        ciphertextSHA256: Data
    ) throws -> Data {
        _ = try context.validated()
        guard ciphertextSHA256.count == 32 else {
            throw MomentSharingError.invalidPayload
        }
        return try canonicalData([
            "NW2.WINDOW-NAME-RECORD",
            String(PrivateWindowNameSyncProtocol.version),
            context.spaceID,
            context.ownerMemberID,
            String(context.ownerRevision),
            String(context.keyEpoch),
            base64URLEncodedString(ciphertextSHA256)
        ])
    }

    /// A fixed 75-byte plaintext keeps the relay from learning the UTF-8 name
    /// length through ciphertext length. Unused bytes are random and are
    /// authenticated together with the explicit length.
    private static func encodedPlaintext(
        displayName: String,
        ownerRevision: Int
    ) throws -> Data {
        let name = Data(displayName.utf8)
        guard ownerRevision >= 0,
              name.count <= PrivateWindowDisplayName.maximumUTF8ByteCount
        else { throw MomentSharingError.invalidPayload }
        var value = Data([UInt8(PrivateWindowNameSyncProtocol.version)])
        var revision = UInt64(ownerRevision).bigEndian
        withUnsafeBytes(of: &revision) { value.append(contentsOf: $0) }
        var nameCount = UInt16(name.count).bigEndian
        withUnsafeBytes(of: &nameCount) { value.append(contentsOf: $0) }
        var generator = SystemRandomNumberGenerator()
        var padded = Data((0..<PrivateWindowDisplayName.maximumUTF8ByteCount).map { _ in
            UInt8.random(in: UInt8.min ... UInt8.max, using: &generator)
        })
        padded.replaceSubrange(0..<name.count, with: name)
        value.append(padded)
        guard value.count == plaintextByteCount else {
            throw MomentSharingError.invalidPayload
        }
        return value
    }

    private static func decodePlaintext(
        _ data: Data
    ) throws -> (ownerRevision: Int, displayName: String) {
        guard data.count == plaintextByteCount,
              data[data.startIndex] == UInt8(PrivateWindowNameSyncProtocol.version)
        else { throw MomentSharingError.invalidPayload }
        let bytes = [UInt8](data)
        let revisionValue = bytes[1..<9].reduce(UInt64(0)) {
            ($0 << 8) | UInt64($1)
        }
        guard revisionValue <= UInt64(Int.max) else {
            throw MomentSharingError.invalidPayload
        }
        let nameCount = bytes[9..<11].reduce(UInt16(0)) {
            ($0 << 8) | UInt16($1)
        }
        guard nameCount > 0,
              Int(nameCount) <= PrivateWindowDisplayName.maximumUTF8ByteCount
        else { throw MomentSharingError.invalidPayload }
        let nameBytes = Data(bytes[11..<(11 + Int(nameCount))])
        guard let displayName = String(data: nameBytes, encoding: .utf8),
              PrivateWindowDisplayName.isValid(displayName),
              displayName == PrivateWindowDisplayName.normalized(displayName)
        else { throw MomentSharingError.invalidPayload }
        return (Int(revisionValue), displayName)
    }

    private static func canonicalData(_ fields: [String]) throws -> Data {
        var value = Data()
        for field in fields {
            let bytes = Data(field.utf8)
            guard bytes.count <= Int(UInt16.max) else {
                throw MomentSharingError.invalidPayload
            }
            var count = UInt16(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { value.append(contentsOf: $0) }
            value.append(bytes)
        }
        return value
    }

    private static func domainData(_ domain: String, root: Data) -> Data {
        var value = Data(domain.utf8)
        value.append(0)
        value.append(root)
        return value
    }

    private static func base64URLEncodedString(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum MomentKind: String, Codable, CaseIterable, Sendable {
    case live
    case memory
    case bootstrap
}

enum MomentReportReason: String, Codable, CaseIterable, Sendable {
    case objectionable
    case harassment
    case privacy
    case other
}

/// Keep only a closed transport category, never NSError userInfo (which may
/// contain the signed URL, a file path or a server's description).
enum MomentTransportFailure: String, CaseIterable, Sendable {
    case unclassified = "transport-unclassified"
    case timeout = "transport-timeout"
    case offline = "transport-offline"
    case connectionLost = "transport-connection-lost"
    case connectionFailed = "transport-connection-failed"
    case secureConnection = "transport-secure-connection"
    case cancelled

    static func classify(_ error: Error) -> Self {
        if error is CancellationError { return .cancelled }
        let value = error as NSError
        guard value.domain == NSURLErrorDomain else { return .unclassified }
        switch value.code {
        case URLError.timedOut.rawValue: return .timeout
        case URLError.notConnectedToInternet.rawValue: return .offline
        case URLError.networkConnectionLost.rawValue: return .connectionLost
        case URLError.cannotFindHost.rawValue, URLError.cannotConnectToHost.rawValue,
             URLError.dnsLookupFailed.rawValue: return .connectionFailed
        case URLError.secureConnectionFailed.rawValue,
             URLError.serverCertificateHasBadDate.rawValue,
             URLError.serverCertificateUntrusted.rawValue,
             URLError.serverCertificateHasUnknownRoot.rawValue,
             URLError.serverCertificateNotYetValid.rawValue,
             URLError.clientCertificateRejected.rawValue,
             URLError.clientCertificateRequired.rawValue: return .secureConnection
        case URLError.cancelled.rawValue: return .cancelled
        default: return .unclassified
        }
    }
}

enum MomentSharingError: LocalizedError, Equatable, Sendable {
    case featureDisabled
    case notPaired
    case consentRequired
    case moderationDisabled
    case moderationUnavailable
    case sensitiveContent
    case invalidPayload
    case payloadTooLarge
    case outboxFull
    case stateUnavailable
    case reportOnly(until: Date)
    case retryableServer(retryAfterSeconds: Int?, transportFailure: MomentTransportFailure = .unclassified)
    case requestRejected(status: Int, code: String?, message: String)

    var errorDescription: String? {
        switch self {
        case .featureDisabled:
            NSLocalizedString("写真を届けるまどはまだ利用できません。", comment: "")
        case .notPaired:
            NSLocalizedString("先にまどを作るか、招待されたまどに参加してください。", comment: "")
        case .consentRequired:
            NSLocalizedString("写真を届ける前に、まどの設定で内容を読んで同意してください。", comment: "")
        case .moderationDisabled:
            NSLocalizedString("「設定」→「プライバシーとセキュリティ」→「センシティブな内容の警告」をオンにしてから、もう一度お試しください。", comment: "")
        case .moderationUnavailable:
            NSLocalizedString("写真の安全確認ができなかったため、届けませんでした。少し待ってから、もう一度お試しください。", comment: "")
        case .sensitiveContent:
            NSLocalizedString("この写真は届けられません。別の写真を選んでください。", comment: "")
        case .invalidPayload:
            NSLocalizedString("写真を準備できませんでした。別の写真をお試しください。", comment: "")
        case .payloadTooLarge:
            NSLocalizedString("写真が大きすぎて届けられません。別の写真を選んでください。", comment: "")
        case .outboxFull:
            NSLocalizedString("届ける途中の写真が多いため、いまは追加できません。まどの「届けている写真」から取り消すか、少し待ってください。", comment: "")
        case .stateUnavailable:
            NSLocalizedString("うまく保存できませんでした。もう一度お試しください。", comment: "")
        case let .reportOnly(until):
            String(format: NSLocalizedString("このまどは終わりました。%@までは、届いた写真を通報できます。", comment: ""), "\(until.formatted(.dateTime.month().day().hour().minute()))")
        case .retryableServer:
            NSLocalizedString("うまくつながりませんでした。あとで自動でもう一度試します。", comment: "")
        case let .requestRejected(status, code, _):
            switch code {
            case "family_record_capacity":
                NSLocalizedString("このまどに残せる写真・メモがいっぱいです。今回の写真は届けていません（これまでの写真は残っています）。", comment: "")
            case "window_support_required" where status == 403:
                NSLocalizedString("まどを作った人のPlusが切れているため、いまは届けられません。届いた写真はこれまでどおり見られます。", comment: "")
            case "window_support_unavailable" where status == 503:
                NSLocalizedString("このまどに届けられるか確かめられませんでした。写真は残して、あとでもう一度試します。", comment: "")
            case "sharing_revoked":
                NSLocalizedString("このまどは終わりました。また届け合うには、新しく招待してください。", comment: "")
            case "invalid_authentication":
                NSLocalizedString("いまはまどにつながりません。まどはそのままで、あとで自動でもう一度試します。", comment: "")
            case "reservation_expired":
                NSLocalizedString("時間がかかったため、続きから自動でもう一度試します。", comment: "")
            case "report_window_closed":
                NSLocalizedString("このまどの写真は、もう通報できません。", comment: "")
            case "moment_daily_quota_exceeded" where status == 429:
                NSLocalizedString("今日届けられる枚数の上限に達しました。上限が戻ったら、自動で届けます。", comment: "")
            case "report_daily_quota_exceeded":
                NSLocalizedString("きょうはこれ以上通報できません。急ぎのときは、サポートへ連絡してください。", comment: "")
            default:
                if status == 429 {
                    NSLocalizedString("操作が続いたため、少し待ってからもう一度お試しください。", comment: "")
                } else if status >= 500 {
                    NSLocalizedString("いまはつながりにくくなっています。あとで自動でもう一度試します。", comment: "")
                } else {
                    NSLocalizedString("うまくいきませんでした。少し待ってから、もう一度お試しください。", comment: "")
                }
            }
        }
    }
}

/// Diagnostics only. No identifiers, relay text or paths leave this boundary.
/// Correlation changes each process launch; it cannot join sends across launches.
enum MomentDeliveryDiagnostic {
    enum Stage: String, CaseIterable, Sendable {
        case load = "load-outbox"
        case reserve
        case saveReservation = "save-reservation"
        case readCiphertext = "read-ciphertext"
        case upload
        case saveUpload = "save-upload"
        case beginCommit = "begin-commit"
        case commit
        case saveCommit = "save-commit"
        case cleanup
    }

    enum Reason: String, CaseIterable, Sendable {
        case transport = "transport-unclassified"
        case timeout = "transport-timeout"
        case offline = "transport-offline"
        case connectionLost = "transport-connection-lost"
        case connectionFailed = "transport-connection-failed"
        case secureConnection = "transport-secure-connection"
        case authentication = "authentication-rejected"
        case quota = "daily-quota"
        case rateLimited = "rate-limited"
        case server = "server-error"
        case httpTransient = "http-transient"
        case httpOther = "http-other"
        case reservationExpired = "reservation-expired"
        case state = "local-state"
        case fileIO = "local-file-io"
        case cancelled
        case payload = "invalid-payload"
        case unavailable
        case unknown
    }

    static func correlation(for id: UUID, processNonce: UUID) -> String {
        let bytes = Data((processNonce.uuidString + ":" + id.uuidString).utf8)
        return SHA256.hash(data: bytes).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    static func reason(for error: Error) -> Reason {
        if error is CancellationError { return .cancelled }
        if let error = error as? MomentSharingError {
            switch error {
            case let .retryableServer(_, failure):
                return Reason(rawValue: failure.rawValue) ?? .transport
            case .stateUnavailable: return .state
            case .invalidPayload, .payloadTooLarge: return .payload
            case let .requestRejected(status, code, _):
                if status == 429 && code == "moment_daily_quota_exceeded" { return .quota }
                if status == 401 && code == "invalid_authentication" { return .authentication }
                if status == 410 && code == "reservation_expired" { return .reservationExpired }
                if status == 429 { return .rateLimited }
                if (500...599).contains(status) { return .server }
                if status == 408 || status == 425 { return .httpTransient }
                return .httpOther
            default: return .unavailable
            }
        }
        let value = error as NSError
        if value.domain == NSCocoaErrorDomain || value.domain == NSPOSIXErrorDomain { return .fileIO }
        return .unknown
    }
}

enum MomentOutboxRetryPolicy {
    static let dailyQuotaErrorCode = "daily-quota-exceeded"
    static let supportRequiredErrorCode = "window-support-required"
    static let supportUnavailableErrorCode = "window-support-unavailable"

    static func supportErrorCode(for error: Error) -> String? {
        guard case let MomentSharingError.requestRejected(status, code, _) = error else { return nil }
        if status == 403 && code == "window_support_required" { return supportRequiredErrorCode }
        if status == 503 && code == "window_support_unavailable" { return supportUnavailableErrorCode }
        return nil
    }

    /// A known-ended window never enters the ordinary automatic retry loop.
    /// A person may explicitly check again; the server still decides admission.
    static func shouldAttempt(lastErrorCode: String?, retryAt: Date?, awaitingReservation: Bool,
                              explicitlyCheckingSupport: Bool,
                              now: Date) -> Bool {
        if awaitingReservation && lastErrorCode == supportRequiredErrorCode { return explicitlyCheckingSupport }
        return retryAt.map { $0 <= now } ?? true
    }

    static func isDailyQuotaExceeded(_ error: Error) -> Bool {
        guard case let MomentSharingError.requestRejected(status, code, _) = error
        else { return false }
        return status == 429 && code == "moment_daily_quota_exceeded"
    }

    static func nextRetryAt(
        for error: Error,
        awaitingReservation: Bool,
        attemptCount: Int,
        now: Date
    ) -> Date {
        if awaitingReservation && isDailyQuotaExceeded(error) {
            // The relay's quota day is floor(Unix seconds / 86400), not the
            // device's calendar day. A Japanese device resets at 09:00 JST.
            let nextDay = floor(now.timeIntervalSince1970 / 86_400) + 1
            return Date(timeIntervalSince1970: nextDay * 86_400)
        }
        let exponent = min(max(attemptCount - 1, 0), 6)
        return now.addingTimeInterval(min(3_600, 30 * pow(2, Double(exponent))))
    }
}

/// Values known to the Server for one logical send. The ciphertext AAD binds
/// protocol, space, client moment, kind, key epoch, and participant. Device ID
/// stays outside AAD so a future device replacement can recover the same
/// participant's payload; `clientRequestID` is the stable reserve idempotency
/// key and is separately bound to the ciphertext descriptor by the Server.
struct MomentRequestContext: Codable, Equatable, Sendable {
    let spaceID: String
    let senderParticipantID: String
    let senderDeviceID: String
    let clientRequestID: UUID
    let clientMomentID: UUID
    let kind: MomentKind
    let keyEpoch: Int

    func validated() throws -> Self {
        guard Self.isOpaqueIdentifier(spaceID),
              Self.isOpaqueIdentifier(senderParticipantID),
              Self.isOpaqueIdentifier(senderDeviceID),
              keyEpoch >= 1
        else { throw MomentSharingError.invalidPayload }
        return self
    }

    fileprivate func ciphertextCanonicalFields() throws -> [String] {
        _ = try validated()
        return [
            "NW2.MOMENT-CIPHERTEXT",
            String(MomentSharingProtocol.version),
            spaceID,
            clientMomentID.uuidString.lowercased(),
            kind.rawValue,
            String(keyEpoch),
            senderParticipantID
        ]
    }

    private static func isOpaqueIdentifier(_ value: String) -> Bool {
        guard (1...128).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57)
                || ($0 >= 65 && $0 <= 90)
                || ($0 >= 97 && $0 <= 122)
                || $0 == 45 || $0 == 95
        }
    }
}

enum MomentCaption {
    static let maximumCharacters = 100
    static let maximumLineBreaks = 2
    static let maximumUTF8Bytes = 4_096

    static func normalized(_ text: String?) throws -> String? {
        guard let text else { return nil }
        let value = canonicalValue(text)
        guard !value.isEmpty else { return nil }
        guard violation(value) == nil else { throw MomentSharingError.invalidPayload }
        return value
    }

    static func validationMessage(for text: String) -> String? {
        violation(canonicalValue(text))
    }

    private static func canonicalValue(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func violation(_ value: String) -> String? {
        if value.utf8.count > maximumUTF8Bytes { return NSLocalizedString("メモを短くしてください。", comment: "") }
        if value.count > maximumCharacters { return NSLocalizedString("メモは100文字までです。", comment: "") }
        if value.filter({ $0 == "\n" }).count > maximumLineBreaks {
            return NSLocalizedString("改行は2個までです。", comment: "")
        }
        return nil
    }
}

/// This entire value is encrypted. In particular, `capturedAt` and `caption` must never be
/// copied into a Server row, object metadata, URL, or application log.
struct MomentEncryptedManifest: Codable, Equatable, Sendable {
    var protocolVersion: Int = MomentSharingProtocol.version
    let kind: MomentKind
    let capturedAt: Date?
    let captureDateIsMissing: Bool
    let pixelWidth: Int
    let pixelHeight: Int
    let plaintextSHA256: Data
    var caption: String? = nil
    /// Missing on older encrypted sends, which used sender policy 1.
    var senderPolicyVersion: Int? = nil

    func validated() throws -> Self {
        guard try MomentCaption.normalized(caption) == caption else {
            throw MomentSharingError.invalidPayload
        }
        guard protocolVersion == MomentSharingProtocol.version,
              senderPolicyVersion.map({ $0 == 1 || $0 == 2 }) ?? true,
              captureDateIsMissing == (capturedAt == nil),
              (1...MomentSharingProtocol.maximumCanonicalPixelDimension).contains(pixelWidth),
              (1...MomentSharingProtocol.maximumCanonicalPixelDimension).contains(pixelHeight),
              plaintextSHA256.count == 32
        else { throw MomentSharingError.invalidPayload }
        return self
    }

    func encoded() throws -> Data {
        _ = try validated()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let value = try encoder.encode(self)
        guard value.count <= MomentSharingProtocol.maximumManifestCiphertextBytes - 28 else {
            throw MomentSharingError.payloadTooLarge
        }
        return value
    }

    static func decodeValidated(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        do {
            return try decoder.decode(Self.self, from: data).validated()
        } catch let error as MomentSharingError {
            throw error
        } catch {
            throw MomentSharingError.invalidPayload
        }
    }
}

/// Ciphertexts are stored in the protected App Group outbox. This type is not
/// used by diagnostics or any JSON export offered to the user.
struct MomentPreparedPayload: Codable, Equatable, Sendable {
    var protocolVersion: Int = MomentSharingProtocol.version
    let context: MomentRequestContext
    let ciphertext: Data
    let ciphertextSHA256: Data
    let moderationVersion: Int

    func validated() throws -> Self {
        _ = try context.validated()
        guard protocolVersion == MomentSharingProtocol.version,
              (100...MomentSharingProtocol.maximumObjectCiphertextBytes)
                .contains(ciphertext.count),
              ciphertextSHA256 == Data(SHA256.hash(data: ciphertext)),
              moderationVersion == MomentSharingProtocol.moderationVersion
        else { throw MomentSharingError.invalidPayload }
        return self
    }
}

enum MomentCrypto {
    private struct CiphertextObject: Codable {
        let protocolVersion: Int
        let mediaCiphertext: Data
        let manifestCiphertext: Data
        let wrappedMediaKey: Data

        func encoded() throws -> Data {
            guard protocolVersion == MomentSharingProtocol.version,
                  (29...MomentSharingProtocol.maximumMediaCiphertextBytes)
                    .contains(mediaCiphertext.count),
                  (29...MomentSharingProtocol.maximumManifestCiphertextBytes)
                    .contains(manifestCiphertext.count),
                  (29...MomentSharingProtocol.maximumWrappedKeyBytes)
                    .contains(wrappedMediaKey.count)
            else { throw MomentSharingError.invalidPayload }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let value = try encoder.encode(self)
            guard value.count <= MomentSharingProtocol.maximumObjectCiphertextBytes else {
                throw MomentSharingError.payloadTooLarge
            }
            return value
        }

        static func decodeValidated(_ data: Data) throws -> Self {
            guard data.count <= MomentSharingProtocol.maximumObjectCiphertextBytes else {
                throw MomentSharingError.payloadTooLarge
            }
            do {
                let value = try PropertyListDecoder().decode(Self.self, from: data)
                _ = try value.encoded()
                return value
            } catch let error as MomentSharingError {
                throw error
            } catch {
                throw MomentSharingError.invalidPayload
            }
        }
    }

    static func prepare(
        canonicalJPEG: Data,
        capturedAt: Date?,
        pixelWidth: Int,
        pixelHeight: Int,
        context: MomentRequestContext,
        spaceGenerationKey: Data,
        moderationVersion: Int = MomentSharingProtocol.moderationVersion,
        caption: String? = nil,
        senderPolicyVersion: Int = 1
    ) throws -> MomentPreparedPayload {
        _ = try context.validated()
        guard !canonicalJPEG.isEmpty,
              (senderPolicyVersion == 1 || senderPolicyVersion == 2),
              canonicalJPEG.count <= MomentSharingProtocol.maximumMediaCiphertextBytes - 28,
              spaceGenerationKey.count == 32,
              moderationVersion == MomentSharingProtocol.moderationVersion
        else { throw MomentSharingError.invalidPayload }

        let mediaKey = SymmetricKey(size: .bits256)
        let rootAAD = try canonicalData(context.ciphertextCanonicalFields())
        let mediaAAD = domainAAD("media", root: rootAAD)
        let manifestAAD = domainAAD("manifest", root: rootAAD)
        let keyAAD = domainAAD("media-key", root: rootAAD)
        let mediaCiphertext = try seal(canonicalJPEG, key: mediaKey, aad: mediaAAD)

        let manifest = MomentEncryptedManifest(
            kind: context.kind,
            capturedAt: capturedAt,
            captureDateIsMissing: capturedAt == nil,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            plaintextSHA256: Data(SHA256.hash(data: canonicalJPEG)),
            caption: try MomentCaption.normalized(caption),
            senderPolicyVersion: senderPolicyVersion == 1 ? nil : senderPolicyVersion
        )
        let manifestCiphertext = try seal(
            try manifest.encoded(),
            key: mediaKey,
            aad: manifestAAD
        )
        let wrappingKey = try derivedWrappingKey(
            spaceGenerationKey: spaceGenerationKey,
            context: context
        )
        let wrappedMediaKey = try seal(
            mediaKey.withUnsafeBytes { Data($0) },
            key: wrappingKey,
            aad: keyAAD
        )

        let ciphertext = try CiphertextObject(
            protocolVersion: MomentSharingProtocol.version,
            mediaCiphertext: mediaCiphertext,
            manifestCiphertext: manifestCiphertext,
            wrappedMediaKey: wrappedMediaKey
        ).encoded()

        return try MomentPreparedPayload(
            context: context,
            ciphertext: ciphertext,
            ciphertextSHA256: Data(SHA256.hash(data: ciphertext)),
            moderationVersion: moderationVersion
        ).validated()
    }

    static func open(
        _ payload: MomentPreparedPayload,
        spaceGenerationKey: Data
    ) throws -> (jpeg: Data, manifest: MomentEncryptedManifest) {
        let payload = try payload.validated()
        guard spaceGenerationKey.count == 32 else {
            throw MomentSharingError.invalidPayload
        }
        let context = payload.context
        let object = try CiphertextObject.decodeValidated(payload.ciphertext)
        let wrappingKey = try derivedWrappingKey(
            spaceGenerationKey: spaceGenerationKey,
            context: context
        )
        let rootAAD = try canonicalData(context.ciphertextCanonicalFields())
        let keyAAD = domainAAD("media-key", root: rootAAD)
        let mediaKeyData = try open(object.wrappedMediaKey, key: wrappingKey, aad: keyAAD)
        guard mediaKeyData.count == 32 else { throw MomentSharingError.invalidPayload }
        let mediaKey = SymmetricKey(data: mediaKeyData)
        let mediaAAD = domainAAD("media", root: rootAAD)
        let manifestAAD = domainAAD("manifest", root: rootAAD)
        let jpeg = try open(object.mediaCiphertext, key: mediaKey, aad: mediaAAD)
        let manifestData = try open(
            object.manifestCiphertext,
            key: mediaKey,
            aad: manifestAAD
        )
        let manifest = try MomentEncryptedManifest.decodeValidated(manifestData)
        guard manifest.kind == context.kind,
              manifest.plaintextSHA256 == Data(SHA256.hash(data: jpeg))
        else { throw MomentSharingError.invalidPayload }
        return (jpeg, manifest)
    }

    private static func derivedWrappingKey(
        spaceGenerationKey: Data,
        context: MomentRequestContext
    ) throws -> SymmetricKey {
        let rootAAD = try canonicalData(context.ciphertextCanonicalFields())
        let salt = Data(SHA256.hash(data: domainAAD("key-salt", root: rootAAD)))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: spaceGenerationKey),
            salt: salt,
            info: Data("jp.nekowidget.moment.media-key.v1".utf8),
            outputByteCount: 32
        )
    }

    private static func seal(_ plaintext: Data, key: SymmetricKey, aad: Data) throws -> Data {
        do {
            return try ChaChaPoly.seal(
                plaintext,
                using: key,
                authenticating: aad
            ).combined
        } catch let error as MomentSharingError {
            throw error
        } catch {
            throw MomentSharingError.invalidPayload
        }
    }

    private static func open(_ ciphertext: Data, key: SymmetricKey, aad: Data) throws -> Data {
        do {
            return try ChaChaPoly.open(
                ChaChaPoly.SealedBox(combined: ciphertext),
                using: key,
                authenticating: aad
            )
        } catch {
            throw MomentSharingError.invalidPayload
        }
    }

    private static func canonicalData(_ fields: [String]) throws -> Data {
        var value = Data()
        for field in fields {
            let bytes = Data(field.utf8)
            guard bytes.count <= Int(UInt32.max) else {
                throw MomentSharingError.invalidPayload
            }
            var count = UInt32(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { value.append(contentsOf: $0) }
            value.append(bytes)
        }
        return value
    }

    private static func domainAAD(_ domain: String, root: Data) -> Data {
        var value = Data(domain.utf8)
        value.append(0)
        value.append(root)
        return value
    }
}

struct MomentPreparedReport: Equatable, Sendable {
    let ciphertext: Data
    let ciphertextSHA256: Data
    let moderationKeyID: String
}

/// Produces a separate, short-lived report copy for the moderation public key.
/// The family room key and the Worker cannot decrypt this envelope.
enum MomentReportCrypto {
    // Deliberately fixed: the key ID is authenticated as part of the AAD.
    private static let reviewedModerationKeyIDs: Set<String> = [
        "moderation-v1",
        "moderation-v2"
    ]

    private struct Plaintext: Codable {
        var protocolVersion: Int = MomentSharingProtocol.version
        let momentID: String
        let reporterParticipantID: String
        let reason: MomentReportReason
        let capturedAt: Date?
        let reportedAt: Date
        let canonicalJPEG: Data
    }

    private struct Envelope: Codable {
        var protocolVersion: Int = MomentSharingProtocol.version
        let moderationKeyID: String
        let ephemeralPublicKey: Data
        let ciphertext: Data
    }

    static func prepare(
        canonicalJPEG: Data,
        momentID: String,
        reporterParticipantID: String,
        reason: MomentReportReason,
        capturedAt: Date?,
        reportedAt: Date,
        moderationKeyID: String,
        moderationPublicKey: Data
    ) throws -> MomentPreparedReport {
        guard !canonicalJPEG.isEmpty,
              canonicalJPEG.count <= MomentSharingProtocol.maximumMediaCiphertextBytes - 28,
              isOpaqueIdentifier(momentID),
              isOpaqueIdentifier(reporterParticipantID),
              reviewedModerationKeyIDs.contains(moderationKeyID),
              moderationPublicKey.count == 32
        else { throw MomentSharingError.invalidPayload }

        let recipient = try Curve25519.KeyAgreement.PublicKey(
            rawRepresentation: moderationPublicKey
        )
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let aad = try canonicalData([
            "NW2.MODERATION-REPORT",
            String(MomentSharingProtocol.version),
            momentID,
            reporterParticipantID,
            reason.rawValue,
            moderationKeyID
        ])
        let key = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(SHA256.hash(data: aad)),
            sharedInfo: Data("jp.nekowidget.moment.report.v1".utf8),
            outputByteCount: 32
        )
        let plaintextEncoder = PropertyListEncoder()
        plaintextEncoder.outputFormat = .binary
        let plaintext = try plaintextEncoder.encode(Plaintext(
            momentID: momentID,
            reporterParticipantID: reporterParticipantID,
            reason: reason,
            capturedAt: capturedAt,
            reportedAt: reportedAt,
            canonicalJPEG: canonicalJPEG
        ))
        let sealed = try ChaChaPoly.seal(plaintext, using: key, authenticating: aad).combined
        let envelopeEncoder = PropertyListEncoder()
        envelopeEncoder.outputFormat = .binary
        let envelope = try envelopeEncoder.encode(Envelope(
            moderationKeyID: moderationKeyID,
            ephemeralPublicKey: ephemeral.publicKey.rawRepresentation,
            ciphertext: sealed
        ))
        guard envelope.count <= MomentSharingProtocol.maximumObjectCiphertextBytes else {
            throw MomentSharingError.payloadTooLarge
        }
        return MomentPreparedReport(
            ciphertext: envelope,
            ciphertextSHA256: Data(SHA256.hash(data: envelope)),
            moderationKeyID: moderationKeyID
        )
    }

    private static func isOpaqueIdentifier(_ value: String) -> Bool {
        guard (1...128).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57)
                || ($0 >= 65 && $0 <= 90)
                || ($0 >= 97 && $0 <= 122)
                || $0 == 45 || $0 == 95
        }
    }

    private static func canonicalData(_ fields: [String]) throws -> Data {
        var value = Data()
        for field in fields {
            let bytes = Data(field.utf8)
            guard bytes.count <= Int(UInt32.max) else {
                throw MomentSharingError.invalidPayload
            }
            var count = UInt32(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { value.append(contentsOf: $0) }
            value.append(bytes)
        }
        return value
    }
}
