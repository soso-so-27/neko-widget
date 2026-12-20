import Foundation
import CryptoKit
import ImageIO
import AuthenticationServices

struct ManagedPreservationConfiguration: Sendable {
    let origin: URL?
    let membershipAudience: String?
    var isEnabled: Bool { origin != nil && membershipAudience != nil }

    /// Bundle/build configuration only. Never accept a user, deep-link or server supplied origin.
    init(isEnabled: Bool = false, origin: URL? = nil, membershipAudience: String? = nil) {
        self.membershipAudience = membershipAudience.flatMap {
            $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]{7,127}$"#, options: .regularExpression) != nil ? $0 : nil
        }
        guard isEnabled, let origin,
              let parts = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              parts.path.isEmpty || parts.path == "/",
              parts.query == nil, parts.fragment == nil else { self.origin = nil; return }
        var normalized = parts
        normalized.path = ""; normalized.port = nil
        self.origin = normalized.url
    }

    static var current: Self {
        let enabledValue = Bundle.main.object(forInfoDictionaryKey: "ManagedPreservationEnabled")
        let enabled = (enabledValue as? NSNumber)?.boolValue == true
            || (enabledValue as? String)?.uppercased() == "YES"
        return Self(isEnabled: enabled,
             origin: (Bundle.main.object(forInfoDictionaryKey: "ManagedPreservationOrigin") as? String)
                .flatMap(URL.init(string:)),
             membershipAudience: Bundle.main.object(forInfoDictionaryKey: "ManagedPreservationMembershipAudience") as? String)
    }
}

enum ManagedPreservationError: Error, LocalizedError, Equatable, Sendable {
    enum ProductLimit: String, Sendable { case storage, records, both }
    case productQuotaExceeded(ProductLimit)
    enum AuthenticationStep: String, Sendable {
        case appleResponse = "A01", credential = "A02", challenge = "A03", state = "A04"
        case challengeExpired = "A05", payload = "A06", sessionExpired = "A07"
        case serverConfiguration = "A08", appleUnavailable = "A09", appleResponseInvalid = "A10"
        case identityProtection = "A11", authStorage = "A12", recoveryUnavailable = "A13"
    }
    /// Only fixed server codes from the sign-in exchange; never echo arbitrary response text.
    static func signInServerStep(_ code: String?) -> AuthenticationStep? {
        switch code {
        case "PRESERVATION_NOT_CONFIGURED", "APPLE_CONFIGURATION_ERROR", "APPLE_SIGNIN_DISABLED": .serverConfiguration
        case "APPLE_UNAVAILABLE": .appleUnavailable
        case "APPLE_RESPONSE_INVALID": .appleResponseInvalid
        case "identity_key_unavailable": .identityProtection
        case "auth_unavailable": .authStorage
        case "OWNER_RECOVERY_UNAVAILABLE", "RECOVERY_POLICY_INACTIVE": .recoveryUnavailable
        default: nil
        }
    }
    case disabled, authenticationRequired, authenticationFailed, staleSession
    case authenticationStepFailed(AuthenticationStep), appleAuthorizationFailed(Int)
    case secureStorage, invalidRecord, invalidResponse, responseTooLarge
    case membershipRequired, consentRequired, conflict, notFound, unavailable, interrupted
    case capacityReached, accessUnconfirmed, photoReplacement, rateLimited, integrityFailure, accountingUnavailable
    case membershipLinkConsent, membershipLinkConflict, membershipLinkExpired, billingIdentityUnavailable, billingIdentityChanged
    case pilotRegistrationPending(String)
    case requestRejected, uploadTimedOut, servicePaused
    case deletionNotReceived, deletionPending, deletionNotAccepted, exportUnsupported, toolPartReferenced, snapshotAbandoned
    case exportThrottled(seconds: Int)

    /// Fixed support codes only: never include a URL, owner, token or raw error.
    var preservationSupportCode: String {
        switch self {
        case .requestRejected: "S01"
        case .uploadTimedOut: "S02"
        case .unavailable: "S03"
        case .invalidResponse: "S04"
        case .interrupted: "S05"
        case .staleSession: "S06"
        case .authenticationRequired: "S07"
        case .servicePaused: "S08"
        case .invalidRecord, .responseTooLarge: "S09"
        case .conflict: "S10"
        case .capacityReached, .accountingUnavailable, .productQuotaExceeded: "S11"
        case .membershipRequired, .accessUnconfirmed: "S12"
        default: "S99"
        }
    }

    /// The internal pilot's registration words (11/8, 37): internal and DEBUG builds only.
    private static func pilotRegistrationText(_ reference: String) -> String {
#if DEBUG || INTERNAL_PRESENTATION
        return "内部テストの登録確認待ちです。登録番号：\(reference)"
#else
        return NSLocalizedString("いまは新しく保存できません。保存した記録は開けます。", comment: "")
#endif
    }

    var errorDescription: String? {
        switch self {
        case .toolPartReferenced: NSLocalizedString("この写真はほかのコピーでも使われているため、残しておきます。", comment: "")
        case .snapshotAbandoned: NSLocalizedString("途中で止まった保存を取り消しました。このiPhoneの記録から保存し直します。", comment: "")
        case .deletionNotReceived: NSLocalizedString("削除の依頼が届いたか、まだ確かめられません。「届いたか確かめる」か「もう一度削除を依頼する」を押してください。", comment: "")
        case .deletionPending: NSLocalizedString("このアカウントは削除の途中です。「削除状況を確認」で確かめてください。", comment: "")
        case .deletionNotAccepted: NSLocalizedString("削除できませんでした。アカウントと記録はそのままです。", comment: "")
        case .requestRejected: NSLocalizedString("保存できませんでした。元の写真とメモはこのiPhoneに残っています。", comment: "")
        case .uploadTimedOut: NSLocalizedString("通信に時間がかかりすぎました。保存できたか、読み込み直して確かめてください。", comment: "")
        case .servicePaused: NSLocalizedString("いまは新しく保存できません。保存した記録は開けます。", comment: "")
        case .disabled: NSLocalizedString("この機能はまだ使えません。", comment: "")
        case .authenticationRequired: NSLocalizedString("もう一度サインインしてください。", comment: "")
        case .authenticationFailed: NSLocalizedString("サインインできませんでした。もう一度お試しください。", comment: "")
        case .authenticationStepFailed(let step): String(format: NSLocalizedString("サインインできませんでした（%@）。", comment: ""), "\(step.rawValue)")
        // 1001 is ASAuthorizationError.canceled. The number itself is never shown.
        case .appleAuthorizationFailed(let code): code == 1001
            ? NSLocalizedString("Appleでのサインインを途中でやめました。", comment: "")
            : NSLocalizedString("Appleでサインインできませんでした。もう一度お試しください。", comment: "")
        case .pilotRegistrationPending(let reference): Self.pilotRegistrationText(reference)
        case .staleSession: NSLocalizedString("サインインの状況が変わりました。記録を読み込み直してください。", comment: "")
        case .secureStorage: NSLocalizedString("サインインの情報を保存できませんでした。iPhoneのロックを解除してから、もう一度お試しください。", comment: "")
        case .invalidRecord: NSLocalizedString("この写真かメモは保存できません。大きさや形式を確かめてください。", comment: "")
        case .invalidResponse: NSLocalizedString("保存できたか確認できませんでした。記録を読み込み直してください。", comment: "")
        case .responseTooLarge: NSLocalizedString("記録が大きすぎるため、読み込めませんでした。", comment: "")
        case .membershipRequired: NSLocalizedString("新しく保存するにはPlusが必要です。保存した記録はこれまでどおり使えます。", comment: "")
        case .consentRequired: NSLocalizedString("保存するには、内容を確認して同意してください。", comment: "")
        case .conflict: NSLocalizedString("記録が更新されています。最新の内容を読み込み直してください。", comment: "")
        case .notFound: NSLocalizedString("この記録は見つからないか、削除されています。", comment: "")
        case .exportUnsupported: NSLocalizedString("この書き出しには、まだ対応していません。", comment: "")
        // 11/24: the app's one line for no connection. It is also what
        // opening 自動保存 offline before signing in shows, where nothing changed.
        case .unavailable: NSLocalizedString("接続できません。電波のあるところで、もう一度お試しください。", comment: "")
        case .interrupted: NSLocalizedString("途中で止まりました。変更が保存されているかもしれないので、記録を読み込み直してください。", comment: "")
        case .capacityReached: NSLocalizedString("保存できる容量か件数がいっぱいです。保存した記録はそのまま残っています。", comment: "")
        case .productQuotaExceeded(.storage): NSLocalizedString("容量がいっぱいのため、保存できませんでした。保存する写真やメモを減らすと、また保存できます。元の写真と記録は残っています。", comment: "")
        case .productQuotaExceeded(.records): NSLocalizedString("記録の件数がいっぱいのため、保存できませんでした。保存する写真やメモを減らすと、また保存できます。元の写真と記録は残っています。", comment: "")
        case .productQuotaExceeded(.both): NSLocalizedString("容量と記録の件数がいっぱいのため、保存できませんでした。保存する写真やメモを減らすと、また保存できます。元の写真と記録は残っています。", comment: "")
        case .accessUnconfirmed: NSLocalizedString("Plusを確認できないため、まだ新しく保存できません。保存した記録はこれまでどおり使えます。", comment: "")
        case .photoReplacement: NSLocalizedString("保存した写真は差し替えられません。別の写真は、新しく選んで保存してください。", comment: "")
        case .rateLimited, .exportThrottled: NSLocalizedString("操作が続いたため、いまは使えません。少し待ってから、もう一度お試しください。", comment: "")
        case .integrityFailure: NSLocalizedString("保存した記録の内容を確認できませんでした。元の写真やメモは消さずに、設定の「お問い合わせ」からご連絡ください。", comment: "")
        case .accountingUnavailable: NSLocalizedString("保存できる容量を確認できません。少し待ってから、もう一度お試しください。", comment: "")
        // 11/24: no 「連携」, and no button the screen showing it may not have.
        case .membershipLinkConsent: NSLocalizedString("このアカウントでPlusを使うことに同意してください。", comment: "")
        case .membershipLinkConflict: NSLocalizedString("このPlusはほかの保存で使われています。購入し直さずに、お問い合わせください。", comment: "")
        case .membershipLinkExpired: NSLocalizedString("時間がたったため、止まりました。もう一度お試しください。", comment: "")
        case .billingIdentityUnavailable: NSLocalizedString("Plusを確かめられません。購入し直さずに、お問い合わせください。", comment: "")
        case .billingIdentityChanged: NSLocalizedString("購入情報が変わったため、途中で止まりました。もう一度お試しください。", comment: "")
        }
    }
}

enum ManagedPreservationWire {
    static func string(_ date: Date) throws -> String {
        let value = date.timeIntervalSince1970
        guard value.isFinite, value >= -62_135_596_800, value < 253_402_300_800 else {
            throw ManagedPreservationError.invalidRecord
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func date(_ value: String) throws -> Date {
        guard value.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?Z$"#,
                          options: .regularExpression) != nil else {
            throw ManagedPreservationError.invalidResponse
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = value.contains(".")
            ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        guard let date = formatter.date(from: value),
              try string(date) == (value.contains(".") ? value : String(value.dropLast()) + ".000Z") else {
            throw ManagedPreservationError.invalidResponse
        }
        return date
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { value, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(string(value))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try date(decoder.singleValueContainer().decode(String.self))
        }
        return decoder
    }
}

/// Public single-record export fields only. Unknown dates remain null, not inferred.
struct ManagedPreservationDocument: Codable, Equatable, Sendable {
    var formatVersion: Int = 1
    var text: String
    var capturedAt: Date?
    var writtenAt: Date?
    var updatedAt: Date?
    var catNames: [String]
    var photoFile: String?
    var weight: PhotoMemoWeightValue? = nil
    var toolBackup: ToolBackupPart? = nil

    private enum CodingKeys: String, CodingKey {
        case formatVersion, text, capturedAt, writtenAt, updatedAt, catNames, photoFile, weight, toolBackup
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(formatVersion, forKey: .formatVersion)
        try values.encode(text, forKey: .text)
        try values.encode(capturedAt, forKey: .capturedAt)
        try values.encode(writtenAt, forKey: .writtenAt)
        try values.encode(updatedAt, forKey: .updatedAt)
        try values.encode(catNames, forKey: .catNames)
        try values.encode(photoFile, forKey: .photoFile)
        try values.encodeIfPresent(weight, forKey: .weight)
        try values.encodeIfPresent(toolBackup, forKey: .toolBackup)
    }

    func validated() throws -> Self {
        do { try weight?.validate() } catch { throw ManagedPreservationError.invalidRecord }
        try toolBackup?.validate(photo: photoFile != nil)
        guard (1...3).contains(formatVersion), (formatVersion == 3) == (toolBackup != nil), weight == nil || formatVersion == 2,
              text.count <= 500, text.utf8.count <= 65_536,
              catNames.count <= 100,
              catNames.allSatisfy({ !$0.isEmpty && $0.count <= 200 && $0.utf8.count <= 800 }),
              photoFile == nil || photoFile == "photo.jpg",
              photoFile != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || weight != nil else {
            throw ManagedPreservationError.invalidRecord
        }
        for date in [capturedAt, writtenAt, updatedAt].compactMap({ $0 }) {
            _ = try ManagedPreservationWire.string(date)
        }
        return self
    }
}

struct ManagedPreservationDraft: Sendable {
    /// Keep this UUID stable across an uncertain save/retry; never silently generate another record.
    var recordID: UUID = UUID()
    var document: ManagedPreservationDocument
    var jpegData: Data?
}

extension ManagedPreservationDocument {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try values.decode(Int.self, forKey: .formatVersion)
        text = try values.decode(String.self, forKey: .text)
        capturedAt = try values.decode(Date?.self, forKey: .capturedAt)
        writtenAt = try values.decode(Date?.self, forKey: .writtenAt)
        updatedAt = try values.decode(Date?.self, forKey: .updatedAt)
        catNames = try values.decode([String].self, forKey: .catNames)
        photoFile = try values.decode(String?.self, forKey: .photoFile)
        weight = try values.decodeIfPresent(PhotoMemoWeightValue.self, forKey: .weight)
        toolBackup = try values.decodeIfPresent(ToolBackupPart.self, forKey: .toolBackup)
    }
}

struct ManagedPreservationRecord: Codable, Identifiable, Sendable {
    let recordId: UUID
    let revision: Int
    let document: ManagedPreservationDocument
    var toolPhotoReusable: Bool? = nil
    var id: UUID { recordId }
}

struct ManagedPreservationPage: Decodable, Sendable {
    let items: [ManagedPreservationRecord]
    let nextCursor: String?
    let generation: Int
}

struct ManagedPreservationExportSnapshot: Sendable {
    let record: ManagedPreservationRecord
    let jpegData: Data?
    var document: ManagedPreservationDocument { record.document }
}

struct ManagedPreservationChallenge: Sendable {
    let nonce: String
    let state: String
    let expiresAt: Date
}

struct ManagedPreservationMembership: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case active, grace, expired, unknown }
    enum Access: String, Codable, Sendable { case pilot }
    let linked: Bool
    let status: Status
    let access: Access?
    let pilotEndsAt: Int64?
    init(linked: Bool, status: Status, access: Access? = nil, pilotEndsAt: Int64? = nil) {
        self.linked = linked; self.status = status; self.access = access; self.pilotEndsAt = pilotEndsAt
    }
    var canSave: Bool {
        if access == .pilot {
            return !linked && status == .unknown && (pilotEndsAt ?? 0) > Int64(Date().timeIntervalSince1970 * 1000)
        }
        return linked && (status == .active || status == .grace)
    }
}

struct ManagedPreservationNoticeContact: Decodable, Equatable, Sendable {
    var language: String? = nil
    let version: Int
    let email: String?
    let source: String?

    var selectableLanguage: String? {
        guard version == 1, source == "apple", email != nil, language == "ja" || language == "en" else { return nil }
        return language
    }

    func canChangeLanguage(to requested: String) -> Bool {
        guard let selectableLanguage, requested == "ja" || requested == "en" else { return false }
        return requested != selectableLanguage
    }

    func validated() throws -> Self {
        guard version == 1, (email == nil) == (source == nil),
              source == nil || source == "apple" else {
            throw ManagedPreservationError.invalidResponse
        }
        if let email {
            guard email.utf8.count <= 254,
                  email.range(of: #"^[^\s\x00-\x1f\x7f@]+@[^\s\x00-\x1f\x7f@]+\.[^\s\x00-\x1f\x7f@]+$"#,
                              options: .regularExpression) != nil else {
                throw ManagedPreservationError.invalidResponse
            }
        }
        return self
    }
}

struct ManagedPreservationRetention: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable { case unlinked, active, grace, expired, unknown }
    let version: Int
    let status: Status
    let dueAt: Int64?
    let paused: Bool
    let finalNoticeDeliveredAt: Int64?

    func validated() throws -> Self {
        guard version == 1,
              dueAt == nil || (dueAt! > 0 && dueAt! < 253_402_300_800_000),
              finalNoticeDeliveredAt == nil || (finalNoticeDeliveredAt! > 0
                  && finalNoticeDeliveredAt! < 253_402_300_800_000) else {
            throw ManagedPreservationError.invalidResponse
        }
        switch status {
        case .unlinked, .active, .grace:
            guard dueAt == nil, !paused, finalNoticeDeliveredAt == nil else {
                throw ManagedPreservationError.invalidResponse
            }
        case .unknown:
            guard dueAt == nil, finalNoticeDeliveredAt == nil else {
                throw ManagedPreservationError.invalidResponse
            }
        case .expired:
            guard dueAt != nil, !paused,
                  finalNoticeDeliveredAt == nil || finalNoticeDeliveredAt! <= dueAt! else {
                throw ManagedPreservationError.invalidResponse
            }
        }
        return self
    }
}

struct ManagedPreservationUsage: Decodable, Equatable, Sendable {
    /// Product policy is independent of legacy encrypted-fragment accounting.
    /// No usage bar may be calculated from the approved limits until logical
    /// accounting is available. Older services omit this object entirely.
    struct ProductQuota: Decodable, Equatable, Sendable {
        struct Policy: Decodable, Equatable, Sendable {
            struct Plus: Decodable, Equatable, Sendable {
                let limitBytes: Int64
                let maximumRecords: Int64
                let includesAppleFamily: Bool
            }
            struct Trial: Decodable, Equatable, Sendable {
                let limitBytes: Int64
                let maximumRecords: Int64
                let durationDays: Int
            }
            let version: Int
            let byteUnit: String
            let recordUnit: String
            let plus: Plus
            let trial: Trial
            let familyParticipationRequiresPersonalStoragePurchase: Bool
        }
        struct Usage: Decodable, Equatable, Sendable {
            struct Storage: Decodable, Equatable, Sendable {
                let usedBytes: Int64; let limitBytes: Int64; let availableBytes: Int64; let overLimit: Bool
            }
            struct Records: Decodable, Equatable, Sendable {
                let saved: Int64; let maximumRecords: Int64; let available: Int64; let overLimit: Bool
            }
            let version: Int
            let accounting: String
            let tier: String
            let storage: Storage
            let records: Records
        }
        let policy: Policy?
        let configurationStatus: String
        let accountingStatus: String
        let enforcementStatus: String
        let usage: Usage?

        func validate() throws {
            guard ["not_available", "ready"].contains(accountingStatus),
                  ["not_enabled", "enabled"].contains(enforcementStatus),
                  (accountingStatus == "ready") == (usage != nil),
                  accountingStatus == "ready" || enforcementStatus == "not_enabled" else {
                throw ManagedPreservationError.invalidResponse
            }
            if configurationStatus == "invalid", policy == nil, usage == nil { return }
            guard configurationStatus == "valid", let policy,
                  policy.version == 2, policy.byteUnit == "decimal", policy.recordUnit == "visible-records-v1",
                  policy.plus.limitBytes > 0, policy.plus.limitBytes <= 9_007_199_254_740_991,
                  policy.trial.limitBytes > 0, policy.trial.limitBytes <= policy.plus.limitBytes,
                  policy.plus.maximumRecords > 0, policy.plus.maximumRecords <= 9_007_199_254_740_991,
                  policy.trial.maximumRecords == policy.plus.maximumRecords,
                  policy.trial.durationDays == 14, !policy.plus.includesAppleFamily,
                  !policy.familyParticipationRequiresPersonalStoragePurchase else {
                throw ManagedPreservationError.invalidResponse
            }
            if let usage {
                let limit = usage.tier == "trial" ? policy.trial.limitBytes : policy.plus.limitBytes
                let maximum = policy.plus.maximumRecords
                guard usage.version == 1, usage.accounting == "committed-visible-records-v1",
                      ["plus", "trial"].contains(usage.tier),
                      usage.storage.usedBytes >= 0, usage.storage.usedBytes <= 9_007_199_254_740_991,
                      usage.storage.limitBytes == limit,
                      usage.storage.availableBytes == max(0, limit - usage.storage.usedBytes),
                      usage.storage.overLimit == (usage.storage.usedBytes > limit),
                      usage.records.saved >= 0, usage.records.saved <= 9_007_199_254_740_991,
                      usage.records.maximumRecords == maximum,
                      usage.records.available == max(0, maximum - usage.records.saved),
                      usage.records.overLimit == (usage.records.saved > maximum) else {
                    throw ManagedPreservationError.invalidResponse
                }
            }
        }

        #if DEBUG
        enum PrototypeScenario: CaseIterable {
            case unknown, withinLimits, storageExceeded, recordsExceeded, bothExceeded
        }
        /// UI fixtures only: no requests, billing, settings or real records.
        static func prototype(_ scenario: PrototypeScenario) -> Self {
            let policy = Policy(version: 2, byteUnit: "decimal", recordUnit: "visible-records-v1",
                plus: .init(limitBytes: 3_000_000_000, maximumRecords: 3_000, includesAppleFamily: false),
                trial: .init(limitBytes: 250_000_000, maximumRecords: 3_000, durationDays: 14),
                familyParticipationRequiresPersonalStoragePurchase: false)
            guard scenario != .unknown else {
                return .init(policy: policy, configurationStatus: "valid", accountingStatus: "not_available",
                             enforcementStatus: "not_enabled", usage: nil)
            }
            let bytes: Int64 = [.storageExceeded, .bothExceeded].contains(scenario) ? 3_000_000_001 : 1_000_000
            let records: Int64 = [.recordsExceeded, .bothExceeded].contains(scenario) ? 3_001 : 10
            return .init(policy: policy, configurationStatus: "valid", accountingStatus: "ready",
                enforcementStatus: "not_enabled", usage: .init(version: 1, accounting: "committed-visible-records-v1", tier: "plus",
                    storage: .init(usedBytes: bytes, limitBytes: 3_000_000_000, availableBytes: max(0, 3_000_000_000 - bytes), overLimit: bytes > 3_000_000_000),
                    records: .init(saved: records, maximumRecords: 3_000, available: max(0, 3_000 - records), overLimit: records > 3_000)))
        }
        #endif
    }
    struct ToolSnapshots: Decodable, Equatable, Sendable {
        let maximumIndexVersion: Int
        let strictPartDeletion: Bool
        var metadataBatchVersion: Int? = nil
        var supportedTools: [String]? = nil
    }
    struct Storage: Decodable, Equatable, Sendable {
        let usedBytes: Int64
        let reservedBytes: Int64
        let limitBytes: Int64
        let availableBytes: Int64
        let overLimit: Bool
    }
    struct Records: Decodable, Equatable, Sendable {
        let saved: Int64
        let pending: Int64
        // Older deployed services do not include the record limit yet.
        let maximumRecords: Int64?
        let creationLimitReached: Bool
    }
    let version: Int
    let accounting: String
    let storage: Storage
    let records: Records
    var toolSnapshots: ToolSnapshots? = nil
    var productQuota: ProductQuota? = nil

    func validated() throws -> Self {
        try productQuota?.validate()
        let space = storage
        guard version == 1, accounting == "encrypted-records-v1",
              space.usedBytes >= 0, space.reservedBytes >= 0,
              space.limitBytes > 0, space.availableBytes >= 0,
              space.usedBytes <= Int64.max - space.reservedBytes,
              records.saved >= 0, records.pending >= 0,
              records.saved <= Int64.max - records.pending else {
            throw ManagedPreservationError.invalidResponse
        }
        let allocated = space.usedBytes + space.reservedBytes
        guard space.overLimit == (allocated > space.limitBytes),
              space.availableBytes == max(0, space.limitBytes - allocated) else {
            throw ManagedPreservationError.invalidResponse
        }
        if let limit = records.maximumRecords {
            guard limit > 0,
                  records.creationLimitReached == (records.saved + records.pending >= limit) else {
                throw ManagedPreservationError.invalidResponse
            }
        }
        return self
    }
}

/// Read existing host-only identity. No bootstrap, purchase, recovery or deletion.
struct ManagedPreservationBillingIdentity: Sendable {
    var credential: @Sendable () throws -> BillingCredential? = { try BillingKeychainStore.load() }
    var installation: @Sendable () throws -> UUID = { try BillingInstallationMarkerStore.loadOrCreate() }

    func existing() throws -> BillingCredential {
        do {
            guard let value = try credential()?.validated(), value.phase == .registered,
                  value.installationMarker == (try installation()).uuidString.lowercased() else {
                throw ManagedPreservationError.billingIdentityUnavailable
            }
            return value
        } catch { throw ManagedPreservationError.billingIdentityUnavailable }
    }
}

struct ManagedPreservationLinkChallenge: Codable, Sendable {
    let version: Int; let purpose: String; let audience: String
    let challengeId: String; let ownerId: String; let billingAccountId: String
    let issuedAt: Int64; let expiresAt: Int64

    func signingBody(owner: String, billing: String, audience expected: String, now: Date = .now) throws -> Data {
        let millis = now.timeIntervalSince1970 * 1000
        guard version == 1, purpose == "preservation-membership-link", audience == expected,
              audience.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:-]{7,127}$"#, options: .regularExpression) != nil,
              ownerId == owner, billingAccountId == billing,
              BillingValidation.canonicalUUIDv4(ownerId) != nil,
              BillingValidation.canonicalUUIDv4(billingAccountId) != nil,
              BillingValidation.canonicalOpaqueID(challengeId, bytes: 32),
              issuedAt >= 0, expiresAt > issuedAt, expiresAt - issuedAt == 300_000,
              Double(issuedAt) <= millis + 30_000, Double(expiresAt) > millis,
              Double(expiresAt) <= millis + 330_000 else { throw ManagedPreservationError.invalidResponse }
        // Every interpolated string was restricted above to non-escaping ASCII.
        // Match the server's insertion order exactly; do not sign arbitrary JSON.
        return Data("{\"version\":1,\"purpose\":\"preservation-membership-link\",\"audience\":\"\(audience)\",\"challengeId\":\"\(challengeId)\",\"ownerId\":\"\(ownerId)\",\"billingAccountId\":\"\(billingAccountId)\",\"issuedAt\":\(issuedAt),\"expiresAt\":\(expiresAt)}".utf8)
    }
}

/// One device proof, scoped to the server's exact one-use challenge and route.
enum PreservationDeviceProof {
    /// 11/21: how far this iPhone's clock may be from the save server's. The
    /// server takes a proof dated at most 30 s ahead of its own clock that
    /// lasts at most 120 s (device-proof.ts, clockTolerance 0). Dating the
    /// proof 30 s back keeps it valid with this iPhone up to 60 s ahead, and
    /// still valid for 30 s after sending with it up to 60 s behind.
    static let clockSkew: TimeInterval = 60
    static let backdate: Int64 = 30
    struct PublicKey: Codable, Equatable, Sendable {
        let kty: String; let crv: String; let x: String; let y: String
    }
    static func encoded(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func publicKey(_ key: Data) throws -> PublicKey {
        let bytes = try P256.Signing.PrivateKey(rawRepresentation: key).publicKey.x963Representation
        guard bytes.count == 65, bytes.first == 4 else { throw ManagedPreservationError.secureStorage }
        return PublicKey(kty: "EC", crv: "P-256", x: encoded(Data(bytes[1..<33])), y: encoded(Data(bytes[33..<65])))
    }
    static func make(key: Data, challengeID: String, subject: String, nonce: String,
                     origin: String, path: String, expiresAt: Date, now: Date) throws -> String {
        struct Header: Encodable { let alg = "ES256"; let typ = "dpop+jwt"; let jwk: PublicKey }
        struct Claims: Encodable {
            let v = 1; let jti: String; let sub: String; let nonce: String
            let htm = "POST"; let htu: String; let iat: Int64; let exp: Int64
        }
        guard now.timeIntervalSince1970.isFinite, expiresAt.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970 >= 0, now.timeIntervalSince1970 <= 8_640_000_000_000,
              expiresAt.timeIntervalSince1970 >= 0, expiresAt.timeIntervalSince1970 <= 8_640_000_000_000,
              challengeID.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil,
              nonce.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            throw ManagedPreservationError.invalidResponse
        }
        let issued = Int64(now.timeIntervalSince1970.rounded(.down)) - backdate
        let end = min(issued + 120, Int64(expiresAt.timeIntervalSince1970.rounded(.down)))
        guard end > issued else { throw ManagedPreservationError.authenticationRequired }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let header = try encoded(encoder.encode(Header(jwk: publicKey(key))))
        let claims = try encoded(encoder.encode(Claims(jti: challengeID, sub: subject, nonce: nonce,
            htu: origin + path, iat: issued, exp: end)))
        let input = header + "." + claims
        let signature = try P256.Signing.PrivateKey(rawRepresentation: key).signature(for: Data(input.utf8))
        return input + "." + encoded(signature.rawRepresentation)
    }
}

/// Separate client instances share one refresh only for the exact old item.
private actor PreservationDeviceRenewals {
    static let shared = PreservationDeviceRenewals()
    private struct Entry: Sendable {
        let id: UUID
        let previous: ManagedPreservationSessionStore.Credential
        let task: Task<ManagedPreservationSessionStore.Credential, Error>
    }
    private var entries: [String: Entry] = [:]
    func run(origin: String, previous: ManagedPreservationSessionStore.Credential,
             operation: @escaping @Sendable () async throws -> ManagedPreservationSessionStore.Credential) async throws -> ManagedPreservationSessionStore.Credential {
        let entry: Entry
        if let current = entries[origin] {
            guard current.previous == previous else { throw ManagedPreservationError.staleSession }
            entry = current
        } else {
            entry = Entry(id: UUID(), previous: previous, task: Task { try await operation() })
            entries[origin] = entry
        }
        defer { if entries[origin]?.id == entry.id { entries[origin] = nil } }
        return try await withTaskCancellationHandler {
            let value = try await entry.task.value
            try Task.checkCancellation()
            return value
        } onCancel: { entry.task.cancel() }
    }
    func cancel(origin: String, previous: ManagedPreservationSessionStore.Credential?) {
        guard let previous, let entry = entries[origin], entry.previous == previous else { return }
        entry.task.cancel(); entries[origin] = nil
    }
}

actor ManagedPreservationClient {
    enum AppleCredentialState: Equatable, Sendable { case authorized, revoked, notFound, transferred }
    typealias CredentialStateReader = @Sendable (String) async throws -> AppleCredentialState
    typealias RequestTransport = @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)
    /// An opaque identity for one uninterrupted authenticated operation. The
    /// epoch changes even when the same owner signs out and back in.
    struct SessionCheckpoint: Sendable {
        fileprivate let epoch: UInt64
        fileprivate let credential: ManagedPreservationSessionStore.Credential
        var ownerID: String { credential.ownerId }
    }
    static let consentVersion = "managed-preservation-v1"
    private static let maximumPhotoBytes = 20 * 1024 * 1024
    private let configuration: ManagedPreservationConfiguration
    private let transport = ManagedPreservationTransport()
    private let requestOverride: RequestTransport?
    /// 1115v-4: the owner-limit gate. Checks that replace the network keep
    /// their own pace unless they bring a budget.
    private let callBudget: PreservationCallBudget?
    private let exportNow: @Sendable () -> Date
    private let sessionNow: @Sendable () -> Date
    private let credentialState: CredentialStateReader
    private let billingIdentity: ManagedPreservationBillingIdentity
    private let store: ManagedPreservationSessionStore
    private var credential: ManagedPreservationSessionStore.Credential?
    private var loaded = false
    private var epoch: UInt64 = 0
    private var challenge: (wire: ChallengeResponse, state: String, epoch: UInt64,
                            replacing: ManagedPreservationSessionStore.Credential?, deviceKey: Data)?

    private struct ChallengeResponse: Decodable {
        let challengeId: String; let challengeProof: String; let nonce: String; let expiresAt: Date
    }
    private struct Exchange: Encodable {
        let challengeId: String; let challengeProof: String
        let identityToken: String; let authorizationCode: String
        let deviceProof: String
    }
    private struct DeviceChallenge: Decodable { let challengeId: String; let nonce: String; let expiresAt: Date }
    private struct Put: Codable {
        let expectedRevision: Int?; let consentVersion: String
        let document: ManagedPreservationDocument; let photoBase64: String?
        private enum CodingKeys: String, CodingKey { case expectedRevision, consentVersion, document, photoBase64 }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(expectedRevision, forKey: .expectedRevision)
            try c.encode(consentVersion, forKey: .consentVersion)
            try c.encode(document, forKey: .document)
            try c.encode(photoBase64, forKey: .photoBase64)
        }
    }
    private struct Detail: Decodable {
        let recordId: UUID; let revision: Int; let document: ManagedPreservationDocument
        let photoBase64: String?; let photoSHA256: String?
    }
    private struct Mutation: Decodable { let recordId: UUID; let revision: Int }
    private struct Failure: Decodable {
        struct Code: Decodable { let code: String; let registrationReference: String? }
        let error: Code
    }

    init(configuration: ManagedPreservationConfiguration = .current,
         billingIdentity: ManagedPreservationBillingIdentity = .init(), requestOverride: RequestTransport? = nil,
         exportNow: @escaping @Sendable () -> Date = { Date() },
         sessionNow: @escaping @Sendable () -> Date = { Date() },
         credentialState: CredentialStateReader? = nil, callBudget: PreservationCallBudget? = nil) {
        self.configuration = configuration
        self.callBudget = callBudget ?? (requestOverride == nil ? .shared : nil)
        self.exportNow = exportNow
        self.sessionNow = sessionNow
        self.credentialState = credentialState ?? { user in try await ManagedPreservationClient.nativeCredentialState(user) }
        self.billingIdentity = billingIdentity; self.requestOverride = requestOverride
        self.store = ManagedPreservationSessionStore(origin: configuration.origin?.absoluteString ?? "disabled")
    }

    deinit { transport.invalidate() }

    private static func nativeCredentialState(_ user: String) async throws -> AppleCredentialState {
        try await withCheckedThrowingContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: user) { state, error in
                if error != nil { continuation.resume(throwing: ManagedPreservationError.unavailable); return }
                switch state {
                case .authorized: continuation.resume(returning: .authorized)
                case .revoked: continuation.resume(returning: .revoked)
                case .notFound: continuation.resume(returning: .notFound)
                case .transferred: continuation.resume(returning: .transferred)
                @unknown default: continuation.resume(throwing: ManagedPreservationError.unavailable)
                }
            }
        }
    }

    func hasSession() throws -> Bool {
        guard configuration.isEnabled else { return false }
        let persisted = try store.load()
        if !loaded { credential = persisted; loaded = true }
        else if persisted != credential { throw ManagedPreservationError.staleSession }
        if let value = credential, value.expiresAt <= sessionNow() {
            // Access expiry must not discard this device's independent proof key.
            if value.isRenewable { return false }
            credential = nil; epoch &+= 1
            guard try store.clear(ifMatching: value) else { throw ManagedPreservationError.staleSession }
        }
        return credential != nil
    }

    /// Explicit operation boundary. Existing in-flight checkpoints never refresh.
    func prepareSession(expectedOwner: String? = nil, minimumLifetime: TimeInterval = 60) async throws -> SessionCheckpoint {
        try Task.checkCancellation()
        guard minimumLifetime.isFinite, (60...210).contains(minimumLifetime) else { throw ManagedPreservationError.invalidResponse }
        guard challenge == nil else { throw ManagedPreservationError.staleSession }
        let persisted = try store.load()
        if !loaded || persisted != credential {
            credential = persisted; loaded = true; epoch &+= 1
        }
        guard let captured = credential, try store.deletionReceipt() == nil else {
            throw ManagedPreservationError.authenticationRequired
        }
        guard expectedOwner == nil || expectedOwner == captured.ownerId else { throw ManagedPreservationError.staleSession }
        let capturedEpoch = epoch
        if captured.isRenewable {
            let updated: ManagedPreservationSessionStore.Credential
            if captured.expiresAt.timeIntervalSince(sessionNow()) > minimumLifetime {
                updated = try await prepareDeviceSession(captured, expectedEpoch: capturedEpoch, minimumLifetime: minimumLifetime)
            } else {
                updated = try await PreservationDeviceRenewals.shared.run(origin: store.origin, previous: captured) {
                    try await self.prepareDeviceSession(captured, expectedEpoch: capturedEpoch, minimumLifetime: minimumLifetime)
                }
            }
            try Task.checkCancellation(); try ensureEpoch(capturedEpoch)
            guard credential == captured, try store.load() == updated,
                  updated.ownerId == captured.ownerId, try store.deletionReceipt() == nil else {
                throw ManagedPreservationError.staleSession
            }
            if updated != captured { credential = updated; epoch &+= 1 }
        }
        return try captureSessionCheckpoint()
    }

    func prepareSessionIfAvailable() async throws -> Bool {
        guard try store.load() != nil, try store.deletionReceipt() == nil else { return false }
        do { _ = try await prepareSession(); return true }
        catch ManagedPreservationError.authenticationRequired { return false }
    }

    /// Merely opening automatic-save settings must not renew or invalidate the
    /// credential used by an in-flight save. Expired renewable access is unknown,
    /// not evidence that the person has signed out.
    func observeSessionIfAvailable() throws -> Bool {
        guard configuration.isEnabled else { return false }
        let current = try store.load()
        if !loaded || credential != current { credential = current; loaded = true; epoch &+= 1 }
        guard let current, try store.deletionReceipt() == nil else { return false }
        if current.expiresAt <= sessionNow() {
            if current.isRenewable { throw ManagedPreservationError.unavailable }
            return false
        }
        return true
    }

    /// 11/21: opening the 自動保存 screen after the 15-minute access ran out
    /// renews it quietly instead of reporting a failed connection. Only
    /// expired access is renewed here: a credential that has expired cannot
    /// be the one an in-flight save is still using.
    func observeSessionRenewingExpired() async throws -> Bool {
        do { return try observeSessionIfAvailable() }
        catch ManagedPreservationError.unavailable {
            guard let current = try store.load(), current.isRenewable, current.expiresAt <= sessionNow() else {
                throw ManagedPreservationError.unavailable
            }
            return try await prepareSessionIfAvailable()
        }
    }

    /// The access lifetime counted on this iPhone's clock: never longer than
    /// the server's 15 minutes from now, so a clock running behind cannot
    /// keep using access the server has already ended.
    private func locallyTimed(_ value: ManagedPreservationSessionStore.Credential) -> ManagedPreservationSessionStore.Credential {
        let latest = sessionNow().addingTimeInterval(15 * 60)
        guard value.expiresAt > latest else { return value }
        return .init(token: value.token, ownerId: value.ownerId, expiresAt: latest,
                     deviceGrant: value.deviceGrant, devicePrivateKey: value.devicePrivateKey)
    }

    func accountObservationOwnerID() throws -> String {
        try Task.checkCancellation()
        guard loaded, let credential, credential.expiresAt > sessionNow(),
              try store.load() == credential, try store.deletionReceipt() == nil else {
            throw ManagedPreservationError.staleSession
        }
        return credential.ownerId
    }

    func captureAccountObservationCheckpoint() throws -> SessionCheckpoint {
        _ = try accountObservationOwnerID()
        guard let credential else { throw ManagedPreservationError.staleSession }
        return SessionCheckpoint(epoch: epoch, credential: credential)
    }

    func requireAccountObservationCheckpoint(_ checkpoint: SessionCheckpoint) throws {
        try ensureEpoch(checkpoint.epoch)
        _ = try accountObservationOwnerID()
        guard credential == checkpoint.credential else { throw ManagedPreservationError.staleSession }
    }

    private func requireDeviceItem(_ captured: ManagedPreservationSessionStore.Credential, epoch expectedEpoch: UInt64) throws {
        try Task.checkCancellation()
        try ensureEpoch(expectedEpoch)
        guard try store.load() == captured, try store.deletionReceipt() == nil else { throw ManagedPreservationError.staleSession }
    }

    private func prepareDeviceSession(_ captured: ManagedPreservationSessionStore.Credential, expectedEpoch: UInt64,
                                      minimumLifetime: TimeInterval = 60) async throws -> ManagedPreservationSessionStore.Credential {
        try requireDeviceItem(captured, epoch: expectedEpoch)
        guard let grant = captured.deviceGrant, let key = captured.devicePrivateKey,
              let user = grant.appleUserID, grant.idleExpiresAt > sessionNow() else {
            throw ManagedPreservationError.authenticationRequired
        }
        let state = try await credentialState(user)
        try requireDeviceItem(captured, epoch: expectedEpoch)
        guard state == .authorized else {
            if try store.clear(ifMatching: captured) { try? await revokeDeviceGrant(captured) }
            throw ManagedPreservationError.authenticationRequired
        }
        if captured.expiresAt.timeIntervalSince(sessionNow()) > minimumLifetime { return captured }
        do {
            let proof = try await deviceProof(captured, purpose: "renew", path: "/v1/auth/session-renewals")
            try requireDeviceItem(captured, epoch: expectedEpoch)
            let body = try ManagedPreservationWire.encoder().encode(proof)
            let data = try await request("POST", path: "/v1/auth/session-renewals", body: body)
            try requireDeviceItem(captured, epoch: expectedEpoch)
            var value: ManagedPreservationSessionStore.Credential = try decode(data)
            guard value.ownerId == captured.ownerId, value.devicePrivateKey == nil,
                  let renewed = value.deviceGrant, renewed.grantId == grant.grantId,
                  renewed.appleUserID == nil || renewed.appleUserID == user,
                  renewed.idleExpiresAt >= grant.idleExpiresAt,
                  renewed.idleExpiresAt > sessionNow(),
                  renewed.idleExpiresAt.timeIntervalSince(sessionNow()) <= 31 * 86400,
                  value.expiresAt > sessionNow(),
                  value.expiresAt.timeIntervalSince(sessionNow()) <= 16 * 60 + PreservationDeviceProof.clockSkew else {
                throw ManagedPreservationError.invalidResponse
            }
            value.deviceGrant = .init(grantId: renewed.grantId, idleExpiresAt: renewed.idleExpiresAt, appleUserID: user)
            value.devicePrivateKey = key
            value = locallyTimed(value)
            _ = try value.validated()
            try requireDeviceItem(captured, epoch: expectedEpoch)
            guard try store.save(value, replacing: captured) else { throw ManagedPreservationError.staleSession }
            return value
        } catch ManagedPreservationError.authenticationRequired {
            // Only this captured grant is invalid. A later login cannot be cleared.
            _ = try store.clear(ifMatching: captured)
            throw ManagedPreservationError.authenticationRequired
        }
    }

    private struct DeviceExchange: Encodable { let grantId: String; let challengeId: String; let deviceProof: String }
    private func revokeDeviceGrant(_ captured: ManagedPreservationSessionStore.Credential) async throws {
        let proof = try await deviceProof(captured, purpose: "revoke", path: "/v1/auth/session-revocations")
        _ = try await request("POST", path: "/v1/auth/session-revocations",
            body: ManagedPreservationWire.encoder().encode(proof), expectedStatus: 204)
    }
    private func deviceProof(_ captured: ManagedPreservationSessionStore.Credential, purpose: String,
                             path: String) async throws -> DeviceExchange {
        guard let grant = captured.deviceGrant, let key = captured.devicePrivateKey,
              let origin = configuration.origin?.absoluteString else { throw ManagedPreservationError.authenticationRequired }
        let body = try JSONEncoder().encode(["grantId": grant.grantId, "purpose": purpose])
        let data = try await request("POST", path: "/v1/auth/session-challenges", body: body)
        try Task.checkCancellation()
        let issued: DeviceChallenge = try decode(data)
        guard issued.expiresAt > sessionNow(),
              issued.expiresAt.timeIntervalSince(sessionNow()) <= 330 + PreservationDeviceProof.clockSkew else {
            throw ManagedPreservationError.invalidResponse
        }
        return DeviceExchange(grantId: grant.grantId, challengeId: issued.challengeId,
            deviceProof: try PreservationDeviceProof.make(key: key, challengeID: issued.challengeId,
                subject: grant.grantId, nonce: issued.nonce, origin: origin, path: path,
                expiresAt: issued.expiresAt, now: sessionNow()))
    }

    func sessionOwnerID() throws -> String? {
        try hasSession() ? credential?.ownerId : nil
    }

    func captureSessionCheckpoint() throws -> SessionCheckpoint {
        guard try hasSession(), let credential else { throw ManagedPreservationError.authenticationRequired }
        return SessionCheckpoint(epoch: epoch, credential: credential)
    }

    /// The final local dataset publication has no await between this secure
    /// credential comparison and its atomic pointer write.
    typealias LocalSessionFence = @Sendable (_ publication: () throws -> Void) throws -> Void
    func localSessionFence(_ checkpoint: SessionCheckpoint) throws -> LocalSessionFence {
        try requireSessionCheckpoint(checkpoint)
        let store = self.store, credential = checkpoint.credential, now = sessionNow
        return { publication in
            try store.withCurrentCredential(credential, now: now(), perform: publication)
        }
    }

    func savedDeletionState() throws -> ManagedPreservationSessionStore.DeletionReceipt.State? {
        try store.deletionReceipt()?.state
    }

    func requestAccountDeletion() async throws {
        try Task.checkCancellation()
        let checkpoint = try captureSessionCheckpoint()
        let existing = try store.deletionReceipt()
        guard existing == nil || (existing?.ownerId == checkpoint.credential.ownerId
            && existing?.state == .unconfirmed) else { throw ManagedPreservationError.staleSession }
        var generator = SystemRandomNumberGenerator()
        let token = BillingProtocolCodec.base64URLEncode(Data((0..<32).map { _ in
            UInt8.random(in: .min ... .max, using: &generator)
        }))
        let receipt = existing ?? .init(ownerId: checkpoint.credential.ownerId,
                                        token: token, state: .unconfirmed)
        let body = try JSONEncoder().encode(["confirmation": "delete-service-account", "receipt": receipt.token])
        try await admitOwnerCall()
        do {
            _ = try await request("POST", path: "/v1/account-deletion", body: body,
                                  token: checkpoint.credential.token, maximumBytes: 2048, expectedStatus: 202,
                                  beforeDispatch: {
                if existing == nil { try self.store.saveDeletionReceipt(receipt, replacing: nil) }
            })
        } catch ManagedPreservationError.deletionNotAccepted {
            // A rejected retry cannot settle an older request still in flight.
            if existing == nil { try store.clearRejectedDeletion(receipt) }
            throw ManagedPreservationError.deletionNotAccepted
        } catch ManagedPreservationError.deletionPending {
            // Persist the proof before the next network hop, so a lost status
            // response/restart does not turn another device's request into 404 limbo.
            var pending = receipt; pending.state = .resolvingPending
            try store.saveDeletionReceipt(pending, replacing: receipt)
            _ = try await checkAccountDeletion()
            if try store.clear(ifMatching: checkpoint.credential) {
                credential = nil; loaded = true; challenge = nil; epoch &+= 1
            }
            return
        }
        var accepted = receipt; accepted.state = .processing
        try store.saveDeletionReceipt(accepted, replacing: receipt)
        // Forget only the login that issued this request; keep the receipt.
        if try store.clear(ifMatching: checkpoint.credential) {
            credential = nil; loaded = true; challenge = nil; epoch &+= 1
        }
    }

    func checkAccountDeletion() async throws -> ManagedPreservationSessionStore.DeletionReceipt.State {
        guard let receipt = try store.deletionReceipt() else { throw ManagedPreservationError.staleSession }
        struct Result: Decodable { let state: String }
        let data: Data
        do {
            data = try await request("GET", path: "/v1/account-deletion/" + receipt.ownerId.lowercased(),
                                     token: receipt.token, maximumBytes: 2048, expectedStatus: 200)
        } catch ManagedPreservationError.deletionNotReceived where receipt.state == .resolvingPending {
            var elsewhere = receipt; elsewhere.state = .requestedElsewhere
            try store.saveDeletionReceipt(elsewhere, replacing: receipt)
            if let login = try store.load(), login.ownerId == receipt.ownerId,
               try store.clear(ifMatching: login) {
                credential = nil; loaded = true; challenge = nil; epoch &+= 1
            }
            return .requestedElsewhere
        }
        let result: Result = try decode(data)
        guard let state = ManagedPreservationSessionStore.DeletionReceipt.State(rawValue: result.state),
              state == .processing || state == .completed else { throw ManagedPreservationError.invalidResponse }
        var updated = receipt; updated.state = state
        try store.saveDeletionReceipt(updated, replacing: receipt)
        return state
    }

    func dismissCompletedDeletion() throws { try store.dismissCompletedDeletion() }

    func requireSessionCheckpoint(_ checkpoint: SessionCheckpoint) throws {
        try ensureEpoch(checkpoint.epoch)
        guard try hasSession(), credential == checkpoint.credential,
              checkpoint.credential.expiresAt > sessionNow(),
              try store.load() == checkpoint.credential else {
            throw ManagedPreservationError.staleSession
        }
    }

    /// A completed restore page is an operation boundary. Only this device's
    /// existing grant may renew the exact prior credential here; a concurrent
    /// sign-out/sign-in (even for the same owner) is never adopted.
    func prepareRestoreBoundary(replacing checkpoint: SessionCheckpoint) async throws -> SessionCheckpoint {
        try ensureEpoch(checkpoint.epoch)
        guard credential == checkpoint.credential, try store.load() == checkpoint.credential,
              try store.deletionReceipt() == nil else { throw ManagedPreservationError.staleSession }
        if checkpoint.credential.expiresAt.timeIntervalSince(sessionNow()) > 210 {
            try requireSessionCheckpoint(checkpoint)
            return checkpoint
        }
        guard checkpoint.credential.isRenewable else { throw ManagedPreservationError.authenticationRequired }
        let replacement = try await prepareSession(expectedOwner: checkpoint.ownerID, minimumLifetime: 210)
        try requireSessionCheckpoint(replacement)
        guard replacement.ownerID == checkpoint.ownerID,
              replacement.credential.token != checkpoint.credential.token,
              replacement.epoch != checkpoint.epoch,
              replacement.credential.expiresAt.timeIntervalSince(sessionNow()) > 210 else { throw ManagedPreservationError.staleSession }
        return replacement
    }

    /// Export alone may ask the person to authenticate again at a complete page
    /// boundary. Expiry is distinct from an unexpected credential/epoch change.
    func exportNeedsReauthentication(_ checkpoint: SessionCheckpoint, minimumLifetime: TimeInterval) throws -> Bool {
        try ensureEpoch(checkpoint.epoch)
        guard credential == checkpoint.credential, try store.load() == checkpoint.credential,
              try store.deletionReceipt() == nil else { throw ManagedPreservationError.staleSession }
        return checkpoint.credential.expiresAt.timeIntervalSince(exportNow()) <= minimumLifetime
    }

    func prepareExportSignIn(replacing checkpoint: SessionCheckpoint) async throws -> ManagedPreservationChallenge {
        _ = try exportNeedsReauthentication(checkpoint, minimumLifetime: 0)
        return try await prepareSignIn()
    }

    func requireExportReplacement(_ replacement: SessionCheckpoint, for previous: SessionCheckpoint) throws {
        try requireSessionCheckpoint(replacement)
        guard replacement.credential.ownerId == previous.credential.ownerId,
              replacement.credential.token != previous.credential.token,
              replacement.epoch != previous.epoch else { throw ManagedPreservationError.staleSession }
    }

    func cancelSignIn(ifState state: String) {
        guard challenge?.state == state else { return }
        cancelSignIn()
    }

    func membership(observingOnly: Bool = false) async throws -> ManagedPreservationMembership {
        let data = try await authenticated("GET", path: "/v1/membership", maximumBytes: 4096,
                                           invalidatesSession: !observingOnly)
        let result: ManagedPreservationMembership = try decode(data)
        guard result.linked || result.status == .unknown else { throw ManagedPreservationError.invalidResponse }
        if result.access == .pilot {
            guard !result.linked, result.status == .unknown, let end = result.pilotEndsAt,
                  end > 0, end < 253_402_300_800_000 else { throw ManagedPreservationError.invalidResponse }
        } else if result.pilotEndsAt != nil { throw ManagedPreservationError.invalidResponse }
        return result
    }

    /// The server's authenticated snapshot is independent of membership.
    func usage(observingOnly: Bool = false) async throws -> ManagedPreservationUsage {
        let data: Data
        var legacyResponse = false
        do {
            data = try await authenticated("GET", path: "/v1/usage",
                query: [.init(name: "productQuotaVersion", value: "2")], maximumBytes: 4096,
                invalidatesSession: !observingOnly)
        } catch ManagedPreservationError.requestRejected {
            // The old service rejects v2. Read its existing usage once; its
            // obsolete family-sharing policy is not a membership grant.
            legacyResponse = true
            data = try await authenticated("GET", path: "/v1/usage", query: [], maximumBytes: 4096,
                                           invalidatesSession: !observingOnly)
        }
        do {
            var result: ManagedPreservationUsage = try decode(data)
            if legacyResponse { result.productQuota = nil }
            return try result.validated()
        } catch ManagedPreservationError.invalidResponse {
            throw ManagedPreservationError.accountingUnavailable
        }
    }

    /// A single save may reuse its preflight read, but never another owner's
    /// observation or an unbounded capacity cache. The server still admits PUTs.
    struct SaveUsage: Sendable {
        let value: ManagedPreservationUsage
        fileprivate let checkpoint: SessionCheckpoint
        fileprivate let observedAt: Date
    }
    func saveUsage() async throws -> SaveUsage {
        let checkpoint = try captureSessionCheckpoint()
        let value = try await usage()
        try requireSessionCheckpoint(checkpoint)
        return SaveUsage(value: value, checkpoint: checkpoint, observedAt: sessionNow())
    }
    func usageForUpload(_ observation: SaveUsage?) async throws -> ManagedPreservationUsage {
        guard let observation else { return try await usage() }
        try requireSessionCheckpoint(observation.checkpoint)
        let age = sessionNow().timeIntervalSince(observation.observedAt)
        guard age >= 0, age <= 30 else { return try await usage() }
        return observation.value
    }

    struct ProductQuotaRecount: Decodable, Sendable {
        let version: Int; let processed: Int; let nextCursor: String?
    }
    /// Explicitly refreshes at most 20 old archive records; UI can continue by
    /// cursor. Never run a full decrypt scan as part of an ordinary usage read.
    func refreshProductQuota(after: String? = nil) async throws -> ProductQuotaRecount {
        struct Input: Encodable { let after: String? }
        let data = try await authenticated("POST", path: "/v1/product-quota/recount",
            body: try JSONEncoder().encode(Input(after: after)), maximumBytes: 4096)
        let result: ProductQuotaRecount = try decode(data)
        guard result.version == 1, (0...20).contains(result.processed),
              result.nextCursor.map({ UUID(uuidString: $0) != nil }) ?? true else { throw ManagedPreservationError.invalidResponse }
        return result
    }

    func setNoticeLanguage(_ language: String, owner: String) async throws -> ManagedPreservationNoticeContact {
        guard language == "en" || language == "ja" else { throw ManagedPreservationError.invalidResponse }
        let checkpoint = try await prepareSession(expectedOwner: owner)
        let data = try await authenticated("POST", path: "/v1/notice-language",
            body: try JSONEncoder().encode(["language": language]), maximumBytes: 4096, checkpoint: checkpoint)
        let result: ManagedPreservationNoticeContact = try decode(data)
        guard result.selectableLanguage == language else { throw ManagedPreservationError.invalidResponse }
        return try result.validated()
    }

    func noticeContact() async throws -> ManagedPreservationNoticeContact {
        let data = try await authenticated("GET", path: "/v1/notice-contact", maximumBytes: 4096)
        let result: ManagedPreservationNoticeContact = try decode(data)
        return try result.validated()
    }

    func retention() async throws -> ManagedPreservationRetention {
        let data = try await authenticated("GET", path: "/v1/retention", maximumBytes: 4096)
        let result: ManagedPreservationRetention = try decode(data)
        return try result.validated()
    }

    func linkMembership(consent: Bool) async throws -> ManagedPreservationMembership {
        guard consent else { throw ManagedPreservationError.membershipLinkConsent }
        guard let audience = configuration.membershipAudience else { throw ManagedPreservationError.accessUnconfirmed }
        guard try hasSession(), let session = credential else { throw ManagedPreservationError.authenticationRequired }
        let capturedEpoch = epoch
        let billing = try billingIdentity.existing()
        guard let billingID = billing.billingAccountID, let keyID = billing.billingKeyID else {
            throw ManagedPreservationError.billingIdentityUnavailable
        }
        struct Issue: Encodable { let billingAccountId: String }
        struct Issued: Decodable { let challenge: ManagedPreservationLinkChallenge; let signingPath: String; let signingBody: String }
        struct Proof: Encodable { let billingKeyId: String; let timestamp: String; let nonce: String; let signature: String }
        struct Complete: Encodable { let challengeId: String; let proof: Proof }
        struct Completed: Decodable { let linked: Bool }
        func unchanged() throws {
            try ensureEpoch(capturedEpoch)
            guard credential == session, session.expiresAt > Date(), try store.load() == session else {
                throw ManagedPreservationError.staleSession
            }
            guard try billingIdentity.existing() == billing else { throw ManagedPreservationError.billingIdentityChanged }
        }
        let issueData = try await authenticated("POST", path: "/v1/membership/challenges",
            body: ManagedPreservationWire.encoder().encode(Issue(billingAccountId: billingID)), maximumBytes: 4096)
        try unchanged()
        let issued: Issued = try decode(issueData)
        let body = try issued.challenge.signingBody(owner: session.ownerId, billing: billingID, audience: audience)
        guard issued.signingPath == BillingProtocolV1.preservationMembershipLinkPath,
              Data(issued.signingBody.utf8) == body else { throw ManagedPreservationError.invalidResponse }
        let timestamp = Int(Date().timeIntervalSince1970)
        let nonce = BillingProtocolCodec.randomNonce()
        let transcript = try BillingProtocolCodec.signedRequestTranscript(billingAccountID: billingID, billingKeyID: keyID,
            timestamp: timestamp, nonce: nonce, method: "POST", pathname: BillingProtocolV1.preservationMembershipLinkPath,
            bodySHA256: BillingProtocolCodec.sha256(body))
        let proof = Proof(billingKeyId: keyID, timestamp: String(timestamp), nonce: nonce,
                          signature: try BillingProtocolCodec.sign(transcript, credential: billing))
        try unchanged()
        let completedData = try await authenticated("POST", path: "/v1/membership/link",
            body: ManagedPreservationWire.encoder().encode(Complete(challengeId: issued.challenge.challengeId, proof: proof)), maximumBytes: 4096)
        try unchanged()
        let completed: Completed = try decode(completedData)
        guard completed.linked else { throw ManagedPreservationError.invalidResponse }
        let result = try await membership()
        try unchanged()
        guard result.linked else { throw ManagedPreservationError.invalidResponse }
        return result
    }

    func prepareSignIn() async throws -> ManagedPreservationChallenge {
        guard configuration.isEnabled else { throw ManagedPreservationError.disabled }
        // Explicit reauthentication may replace a persisted session, but only if
        // that exact snapshot is still current when the Apple exchange finishes.
        let replacing = try store.load()
        credential = nil; loaded = true
        epoch &+= 1; let capturedEpoch = epoch; challenge = nil
        await PreservationDeviceRenewals.shared.cancel(origin: store.origin, previous: replacing)
        try Task.checkCancellation()
        guard try store.load() == replacing, try store.deletionReceipt() == nil else {
            throw ManagedPreservationError.staleSession
        }
        try ensureEpoch(capturedEpoch)
        let deviceKey = P256.Signing.PrivateKey().rawRepresentation
        struct InitialChallenge: Encodable { let devicePublicKey: PreservationDeviceProof.PublicKey }
        let body = try JSONEncoder().encode(InitialChallenge(devicePublicKey: PreservationDeviceProof.publicKey(deviceKey)))
        let data = try await request("POST", path: "/v1/auth/challenges", body: body)
        try ensureEpoch(capturedEpoch)
        let value: ChallengeResponse = try decode(data)
        guard !value.challengeId.isEmpty, value.challengeId.utf8.count <= 256,
              !value.challengeProof.isEmpty, value.challengeProof.utf8.count <= 1024,
              !value.nonce.isEmpty, value.nonce.utf8.count <= 1024,
              value.expiresAt > sessionNow(),
              value.expiresAt.timeIntervalSince(sessionNow()) <= 330 + PreservationDeviceProof.clockSkew else {
            throw ManagedPreservationError.invalidResponse
        }
        let state = UUID().uuidString
        challenge = (value, state, capturedEpoch, replacing, deviceKey)
        return ManagedPreservationChallenge(nonce: value.nonce, state: state, expiresAt: value.expiresAt)
    }

    func cancelSignIn() {
        challenge = nil
        epoch &+= 1
    }

    func finishSignIn(state: String?, identityToken: Data, authorizationCode: Data, appleUserID: String) async throws {
        guard let pending = challenge else { throw ManagedPreservationError.authenticationStepFailed(.challenge) }
        challenge = nil // one attempt, including failed/cancelled exchanges
        try ensureEpoch(pending.epoch)
        guard state == pending.state else { throw ManagedPreservationError.authenticationStepFailed(.state) }
        guard pending.wire.expiresAt > sessionNow() else {
            throw ManagedPreservationError.authenticationStepFailed(.challengeExpired)
        }
        guard identityToken.count <= 32_768, authorizationCode.count <= 8192,
              let token = String(data: identityToken, encoding: .utf8), !token.isEmpty,
              let code = String(data: authorizationCode, encoding: .utf8), !code.isEmpty,
              !appleUserID.isEmpty, appleUserID.utf8.count <= 1024,
              let origin = configuration.origin?.absoluteString else {
            throw ManagedPreservationError.authenticationStepFailed(.payload)
        }
        let payload = Exchange(challengeId: pending.wire.challengeId, challengeProof: pending.wire.challengeProof,
                               identityToken: token, authorizationCode: code,
                               deviceProof: try PreservationDeviceProof.make(key: pending.deviceKey,
                                challengeID: pending.wire.challengeId, subject: pending.wire.challengeId,
                                nonce: pending.wire.nonce, origin: origin, path: "/v1/auth/sessions",
                                expiresAt: pending.wire.expiresAt, now: sessionNow()))
        let data = try await request("POST", path: "/v1/auth/sessions",
                                     body: ManagedPreservationWire.encoder().encode(payload))
        try ensureEpoch(pending.epoch)
        var value: ManagedPreservationSessionStore.Credential = try decode(data)
        guard let grant = value.deviceGrant, grant.appleUserID == appleUserID,
              value.devicePrivateKey == nil, grant.idleExpiresAt > sessionNow(),
              grant.idleExpiresAt.timeIntervalSince(sessionNow()) <= 31 * 86400 else {
            throw ManagedPreservationError.invalidResponse
        }
        value.devicePrivateKey = pending.deviceKey
        _ = try value.validated()
        guard value.expiresAt > sessionNow(),
              value.expiresAt.timeIntervalSince(sessionNow()) <= 16 * 60 + PreservationDeviceProof.clockSkew else {
            throw ManagedPreservationError.authenticationStepFailed(.sessionExpired)
        }
        value = locallyTimed(value)
        try Task.checkCancellation()
        guard try store.deletionReceipt() == nil, try store.save(value, replacing: pending.replacing) else {
            throw ManagedPreservationError.staleSession
        }
        credential = value; loaded = true; epoch &+= 1
    }

    /// Rebind only at an explicit screen entry or sign-in preparation. Mutations
    /// still reject a changed credential; they never silently switch owners.
    func reloadSessionFromSecureStorage() throws {
        let current = try store.load()?.validated()
        credential = current; challenge = nil; loaded = true; epoch &+= 1
    }

    /// Locally forget first even if revocation is unavailable. Never deletes archive records.
    func signOut() async throws {
        let previous: ManagedPreservationSessionStore.Credential?
        if loaded { previous = credential } else { previous = try store.load() }
        credential = nil; challenge = nil; loaded = true; epoch &+= 1
        guard try store.clear(ifMatching: previous) else { throw ManagedPreservationError.staleSession }
        await PreservationDeviceRenewals.shared.cancel(origin: store.origin, previous: previous)
        if let previous {
            if previous.isRenewable {
                try await revokeDeviceGrant(previous)
            } else {
                _ = try await request("DELETE", path: "/v1/auth/session", token: previous.token, expectedStatus: 204)
            }
        }
    }

    @discardableResult
    func appleAuthorizationDidChange() async throws -> Bool {
        guard let captured = try store.load(), let user = captured.deviceGrant?.appleUserID else { return false }
        let state = try await credentialState(user)
        try Task.checkCancellation()
        guard try store.load() == captured else { throw ManagedPreservationError.staleSession }
        if state == .authorized { return false }
        // No await separates the exact current-item adoption from local logout.
        credential = captured; loaded = true; challenge = nil; epoch &+= 1
        do { try await signOut() }
        catch {
            // Definite OS revocation already cleared the exact local item.
            // Remote failure must not leave stale UI labelled signed in.
            if try store.load() == nil { return true }
            throw error
        }
        return try store.load() == nil
    }

    func list(after: String? = nil, forExport: Bool = false, visibleOnly: Bool = false) async throws -> ManagedPreservationPage {
        if let after, UUID(uuidString: after) == nil { throw ManagedPreservationError.invalidRecord }
        // Ten maximum-sized tool indexes fit the existing 4 MiB read bound.
        let query = [URLQueryItem(name: "limit", value: "10")]
            + (after.map { [URLQueryItem(name: "after", value: $0)] } ?? [])
            + (visibleOnly ? [URLQueryItem(name: "view", value: "visible")] : [])
        let data: Data
        if forExport {
            data = try await exportRead(path: "/v1/records", query: query, maximumBytes: 4 * 1024 * 1024)
        } else {
            data = try await authenticated("GET", path: "/v1/records", query: query, maximumBytes: 4 * 1024 * 1024)
        }
        let page: ManagedPreservationPage = try decode(data)
        guard page.items.count <= 20, page.generation >= 0,
              Set(page.items.map(\.recordId)).count == page.items.count,
              page.nextCursor == nil || UUID(uuidString: page.nextCursor!) != nil,
              page.nextCursor == nil || page.nextCursor != after else { throw ManagedPreservationError.invalidResponse }
        for item in page.items { try validate(item) }
        return page
    }

    func detail(_ id: UUID, checkpoint: SessionCheckpoint? = nil) async throws -> ManagedPreservationExportSnapshot {
        let data = try await authenticated("GET", path: recordPath(id), maximumBytes: 30 * 1024 * 1024, checkpoint: checkpoint)
        let snapshot = try decodeExportRecord(data)
        guard snapshot.record.id == id else { throw ManagedPreservationError.invalidResponse }
        return snapshot
    }

    func automaticRecordHeadID() throws -> UUID {
        let checkpoint = try captureSessionCheckpoint()
        guard let origin = configuration.origin?.absoluteString else { throw ManagedPreservationError.disabled }
        return AppRecordHead.id(origin: origin, owner: checkpoint.ownerID)
    }

    func exportPage(after: String? = nil, generation: Int? = nil,
                    recordIDs: [UUID]? = nil) async throws -> ManagedPreservationExportPageFile {
        if let after, UUID(uuidString: after) == nil || generation == nil { throw ManagedPreservationError.invalidRecord }
        if let generation, generation < 0 { throw ManagedPreservationError.invalidRecord }
        if let recordIDs {
            guard after == nil, !recordIDs.isEmpty, recordIDs.count <= 50,
                  Set(recordIDs).count == recordIDs.count else { throw ManagedPreservationError.invalidRecord }
        }
        let query = (after.map { [URLQueryItem(name: "after", value: $0)] } ?? [])
            + (generation.map { [URLQueryItem(name: "generation", value: String($0))] } ?? [])
            + (recordIDs.map { [URLQueryItem(name: "ids", value: $0.map { $0.uuidString.lowercased() }.sorted().joined(separator: ","))] } ?? [])
        let payload = try PhotoMemoryNoteExporter.createServicePageBuffer()
        do {
            _ = try await exportRead(path: "/v1/export-page", query: query,
                maximumBytes: 96 * 1024 * 1024, responseFile: payload.fileURL,
                expectedMIMEType: "application/x-ndjson")
            return try ManagedPreservationExportPageFile(payload: payload, after: after, generation: generation)
        } catch {
            do { try payload.cleanup() }
            catch { throw PhotoMemoryNoteExportCleanupPending(payload: payload) }
            throw error
        }
    }

    /// Only export reads may wait for the owner's next request window. The
    /// original session stays fixed; mutations and ordinary browsing never retry.
    private func exportRead(path: String, query: [URLQueryItem], maximumBytes: Int,
                            responseFile: URL? = nil, expectedMIMEType: String = "application/json") async throws -> Data {
        guard ["/v1/export-page", "/v1/records"].contains(path) else { throw ManagedPreservationError.invalidRecord }
        let checkpoint = try captureSessionCheckpoint()
        for attempt in 0...1 {
            try requireSessionCheckpoint(checkpoint)
            do {
                let data = try await authenticated("GET", path: path, query: query, maximumBytes: maximumBytes,
                    responseFile: responseFile, expectedMIMEType: expectedMIMEType)
                try requireSessionCheckpoint(checkpoint)
                return data
            } catch ManagedPreservationError.exportThrottled(let seconds) where attempt == 0 {
                try requireSessionCheckpoint(checkpoint)
                guard checkpoint.credential.expiresAt > Date().addingTimeInterval(TimeInterval(seconds)) else {
                    throw ManagedPreservationError.authenticationRequired
                }
                try await Task.sleep(for: .seconds(seconds))
                try requireSessionCheckpoint(checkpoint)
            }
        }
        throw ManagedPreservationError.rateLimited
    }

    func decodeExportRecord(_ data: Data) throws -> ManagedPreservationExportSnapshot {
        let value: Detail = try decode(data)
        let record = ManagedPreservationRecord(recordId: value.recordId, revision: value.revision, document: value.document)
        try validate(record)
        var photo: Data?
        if let base64 = value.photoBase64 {
            guard base64.utf8.count <= ((Self.maximumPhotoBytes + 2) / 3) * 4,
                  let decoded = Data(base64Encoded: base64),
                  value.document.photoFile == "photo.jpg",
                  value.photoSHA256 == SHA256.hash(data: decoded).map({ String(format: "%02x", $0) }).joined() else {
                throw ManagedPreservationError.invalidResponse
            }
            try Self.validateJPEG(decoded)
            photo = decoded
        } else if value.document.photoFile != nil || value.photoSHA256 != nil {
            throw ManagedPreservationError.invalidResponse
        }
        try Task.checkCancellation()
        return ManagedPreservationExportSnapshot(record: record, jpegData: photo)
    }

    /// Existing edits use the current revision and unchanged photo copy. Server enforces both.
    func put(_ draft: ManagedPreservationDraft, expectedRevision: Int? = nil,
             consent: Bool, checkpoint: SessionCheckpoint? = nil) async throws -> Int {
        if expectedRevision == nil && !consent { throw ManagedPreservationError.consentRequired }
        if let expectedRevision, expectedRevision <= 0 { throw ManagedPreservationError.invalidRecord }
        let document = try draft.document.validated()
        guard (draft.jpegData == nil) == (document.photoFile == nil) else { throw ManagedPreservationError.invalidRecord }
        if let photo = draft.jpegData { try Self.validateJPEG(photo) }
        let payload = Put(expectedRevision: expectedRevision, consentVersion: Self.consentVersion,
                          document: document, photoBase64: draft.jpegData?.base64EncodedString())
        let body = try ManagedPreservationWire.encoder().encode(payload)
        guard body.count <= 30 * 1024 * 1024 else { throw ManagedPreservationError.invalidRecord }
        let data = try await authenticated("PUT", path: recordPath(draft.recordID), body: body, checkpoint: checkpoint)
        let result: Mutation = try decode(data)
        guard result.recordId == draft.recordID, result.revision > 0,
              expectedRevision == nil || result.revision > expectedRevision! else {
            throw ManagedPreservationError.invalidResponse
        }
        return result.revision
    }

    struct MetadataBatch: Codable, Sendable {
        struct Item: Codable, Sendable { let recordID: UUID; let body: Data }
        let id: UUID
        let owner: String
        let snapshotID: UUID
        let items: [Item]
        /// Per-part staging ACKs are not a completed snapshot or union receipt.
        /// Optional for journals written by earlier app versions.
        var staged: [UUID]? = nil
    }
    func metadataBatchItem(_ draft: ManagedPreservationDraft) throws -> MetadataBatch.Item {
        let document = try draft.document.validated()
        guard draft.jpegData == nil, document.formatVersion == 3, document.photoFile == nil,
              let part = document.toolBackup, ["index", "json"].contains(part.kind) else {
            throw ManagedPreservationError.invalidRecord
        }
        let encoder = ManagedPreservationWire.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(Put(expectedRevision: nil, consentVersion: Self.consentVersion,
            document: document, photoBase64: nil))
        guard body.count <= 512 * 1024 else { throw ManagedPreservationError.invalidRecord }
        return .init(recordID: draft.recordID, body: body)
    }
    func validateMetadataBatchItem(_ item: MetadataBatch.Item, draft: ManagedPreservationDraft) throws {
        guard item.recordID == draft.recordID, item.body.count <= 512 * 1024, draft.jpegData == nil else {
            throw ManagedPreservationError.invalidRecord
        }
        let input = try ManagedPreservationWire.decoder().decode(Put.self, from: item.body)
        let document = try input.document.validated()
        guard input.expectedRevision == nil, input.photoBase64 == nil, input.consentVersion == Self.consentVersion,
              document.formatVersion == 3, document.photoFile == nil,
              let part = document.toolBackup, part == draft.document.toolBackup, ["index", "json"].contains(part.kind) else {
            throw ManagedPreservationError.invalidRecord
        }
        // Send the original durable bytes. A later app's encoder or display
        // text is not allowed to change the server's immutable raw-body hash.
    }
    private func validateMetadataBatch(_ batch: MetadataBatch, checkpoint: SessionCheckpoint) throws {
        try requireSessionCheckpoint(checkpoint)
        guard batch.owner == checkpoint.ownerID, (1...16).contains(batch.items.count),
              Set(batch.items.map(\.recordID)).count == batch.items.count,
              batch.items.allSatisfy({ !$0.body.isEmpty && $0.body.count <= 512 * 1024 }) else {
            throw ManagedPreservationError.invalidRecord
        }
    }
    func beginMetadataBatch(_ batch: MetadataBatch, checkpoint: SessionCheckpoint) async throws {
        try validateMetadataBatch(batch, checkpoint: checkpoint)
        struct Entry: Encodable { let recordId: String; let bodySHA256: String }
        struct Input: Encodable { let batchId: String; let items: [Entry] }
        struct Reply: Decodable { let batchId: UUID; let status: String }
        // UUID record strings in manifests use the same lower-case wire form as paths.
        let items = batch.items.map { Entry(recordId: $0.recordID.uuidString.lowercased(),
            bodySHA256: SHA256.hash(data: $0.body).map { String(format: "%02x", $0) }.joined()) }
        let raw = try JSONEncoder().encode(Input(batchId: batch.id.uuidString.lowercased(), items: items))
        let data = try await authenticated("POST", path: "/v1/tool-metadata-batches", body: raw, checkpoint: checkpoint)
        let reply: Reply = try decode(data)
        guard reply.batchId == batch.id, ["open", "parts-ready"].contains(reply.status) else { throw ManagedPreservationError.invalidResponse }
    }
    func stageMetadataBatch(_ batch: MetadataBatch, item: MetadataBatch.Item, checkpoint: SessionCheckpoint) async throws {
        try validateMetadataBatch(batch, checkpoint: checkpoint)
        guard batch.items.contains(where: { $0.recordID == item.recordID && $0.body == item.body }) else { throw ManagedPreservationError.invalidRecord }
        struct Reply: Decodable { let batchId: UUID; let recordId: UUID; let revision: Int; let status: String }
        let data = try await authenticated("PUT", path: "/v1/tool-metadata-batches/" + batch.id.uuidString.lowercased()
            + "/parts/" + item.recordID.uuidString.lowercased(), body: item.body, checkpoint: checkpoint)
        let reply: Reply = try decode(data)
        guard reply.batchId == batch.id, reply.recordId == item.recordID, reply.revision == 1,
              reply.status == "part-staged" else { throw ManagedPreservationError.invalidResponse }
    }
    func finishMetadataBatch(_ batch: MetadataBatch, checkpoint: SessionCheckpoint) async throws -> Bool {
        try validateMetadataBatch(batch, checkpoint: checkpoint)
        struct Reply: Decodable { let batchId: UUID; let status: String }
        let data = try await authenticated("POST", path: "/v1/tool-metadata-batches/" + batch.id.uuidString.lowercased()
            + "/finish", checkpoint: checkpoint)
        let reply: Reply = try decode(data)
        guard reply.batchId == batch.id, ["pending", "parts-ready"].contains(reply.status) else { throw ManagedPreservationError.invalidResponse }
        return reply.status == "parts-ready"
    }
    func recoverMetadataInventory(checkpoint: SessionCheckpoint) async throws -> Bool {
        try requireSessionCheckpoint(checkpoint)
        struct Reply: Decodable { let status: String }
        let data = try await authenticated("POST", path: "/v1/tool-metadata-batches/recovery", checkpoint: checkpoint)
        let reply: Reply = try decode(data)
        guard ["pending", "inventory-ready"].contains(reply.status) else { throw ManagedPreservationError.invalidResponse }
        return reply.status == "inventory-ready"
    }

    func delete(_ record: ManagedPreservationRecord, checkpoint: SessionCheckpoint? = nil, requireUnreferenced: Bool = false) async throws {
        try validate(record)
        let data = try await authenticated("DELETE", path: recordPath(record.id), revision: record.revision, checkpoint: checkpoint, strictToolDeletion: requireUnreferenced)
        let result: Mutation = try decode(data)
        guard result.recordId == record.id, result.revision > record.revision else {
            throw ManagedPreservationError.invalidResponse
        }
    }
    struct ToolCleanup: Decodable, Sendable {
        struct Item: Decodable, Sendable { let recordId: UUID; let kind: String }
        let items: [Item]
        let hasMore: Bool
        let nextCursor: UUID?
    }
    func toolCleanupCandidates(after: UUID? = nil, checkpoint: SessionCheckpoint) async throws -> ToolCleanup {
        let query = after.map { [URLQueryItem(name: "after", value: $0.uuidString.lowercased())] } ?? []
        let data = try await authenticated("GET", path: "/v1/tool-cleanup", query: query, maximumBytes: 16 * 1024, checkpoint: checkpoint)
        let value: ToolCleanup = try decode(data)
        guard value.hasMore == (value.nextCursor != nil), value.items.count <= 50, Set(value.items.map(\.recordId)).count == value.items.count,
              value.items.allSatisfy({ ["index", "json", "photo"].contains($0.kind) }) else { throw ManagedPreservationError.invalidResponse }
        return value
    }
    func deleteToolCleanupCandidate(_ item: ToolCleanup.Item, checkpoint: SessionCheckpoint) async throws {
        let data = try await authenticated("DELETE", path: recordPath(item.recordId), revision: 1,
            checkpoint: checkpoint, strictToolDeletion: item.kind != "index")
        let result: Mutation = try decode(data)
        guard result.recordId == item.recordId, result.revision == 2 else { throw ManagedPreservationError.invalidResponse }
    }
    func abandonToolSnapshot(_ id: UUID, checkpoint: SessionCheckpoint) async throws {
        struct Reply: Decodable { let snapshotId: UUID }
        let data = try await authenticated("POST", path: "/v1/tool-snapshots/" + id.uuidString.lowercased() + "/abandon", maximumBytes: 1024, checkpoint: checkpoint)
        let value: Reply = try decode(data)
        guard value.snapshotId == id else { throw ManagedPreservationError.invalidResponse }
    }

    private func validate(_ record: ManagedPreservationRecord) throws {
        guard record.revision > 0 else { throw ManagedPreservationError.invalidResponse }
        _ = try record.document.validated()
    }

    private func recordPath(_ id: UUID) -> String { "/v1/records/" + id.uuidString.lowercased() }

    private func ensureEpoch(_ captured: UInt64) throws {
        try Task.checkCancellation()
        guard epoch == captured else { throw ManagedPreservationError.staleSession }
    }

    /// 1115v-4: every call the server's owner limit counts passes here
    /// first. It may wait for a free place; an automatic call within the
    /// pause after a 429 is not sent and reads as the server's RATE_LIMITED.
    private func admitOwnerCall() async throws {
        guard let callBudget else { return }
        do { try await PreservationCallBudget.admit(callBudget) }
        catch is PreservationCallHeld { throw ManagedPreservationError.rateLimited }
    }

    /// Calls let through the gate so far (nil: no gate).
    func admittedCalls() -> Int? { callBudget?.admittedCalls }

    private func authenticated(_ method: String, path: String, query: [URLQueryItem] = [],
                               body: Data? = nil, revision: Int? = nil,
                               maximumBytes: Int = 65_536, responseFile: URL? = nil,
                               expectedMIMEType: String = "application/json", checkpoint: SessionCheckpoint? = nil,
                               strictToolDeletion: Bool = false, invalidatesSession: Bool = true) async throws -> Data {
        // The gate comes before the session is captured: a wait never sends
        // a credential that changed meanwhile.
        try await admitOwnerCall()
        // Validate and capture in one actor turn, before the first suspension.
        // A caller's earlier check cannot bind a later request after sign-in changes.
        if let checkpoint { try requireSessionCheckpoint(checkpoint) }
        if invalidatesSession {
            guard try hasSession() else { throw ManagedPreservationError.authenticationRequired }
        } else {
            // Only these two observation reads may preserve an unconfirmed
            // session. They still reject 401, expiry, deletion and owner changes.
            guard method == "GET", ["/v1/membership", "/v1/usage"].contains(path), checkpoint == nil else {
                throw ManagedPreservationError.invalidRecord
            }
            _ = try accountObservationOwnerID()
        }
        guard let captured = credential else { throw ManagedPreservationError.authenticationRequired }
        let capturedEpoch = epoch
        do {
            let data = try await request(method, path: path, query: query, body: body,
                                         token: captured.token, revision: revision, maximumBytes: maximumBytes,
                                         responseFile: responseFile, expectedMIMEType: expectedMIMEType, strictToolDeletion: strictToolDeletion)
            try ensureEpoch(capturedEpoch)
            guard credential?.ownerId == captured.ownerId, credential?.token == captured.token,
                  captured.expiresAt > sessionNow(), try store.load() == captured else {
                throw ManagedPreservationError.staleSession
            }
            if !invalidatesSession { _ = try accountObservationOwnerID() }
            return data
        } catch ManagedPreservationError.authenticationRequired {
            // A temporarily uncovered owner generation also returns 401. A
            // screen read must not expire the token of the batch completing it.
            guard invalidatesSession else { throw ManagedPreservationError.unavailable }
            if epoch == capturedEpoch {
                if captured.isRenewable {
                    // Access failure alone cannot invalidate the device proof key.
                    let expired = ManagedPreservationSessionStore.Credential(token: captured.token,
                        ownerId: captured.ownerId, expiresAt: Date(timeIntervalSince1970: 0),
                        deviceGrant: captured.deviceGrant, devicePrivateKey: captured.devicePrivateKey)
                    if try store.save(expired, replacing: captured) { credential = expired; epoch &+= 1 }
                } else {
                    credential = nil; epoch &+= 1
                    _ = try store.clear(ifMatching: captured)
                }
            }
            throw ManagedPreservationError.authenticationRequired
        }
    }

    private func request(_ method: String, path: String, query: [URLQueryItem] = [], body: Data? = nil,
                         token: String? = nil, revision: Int? = nil, maximumBytes: Int = 65_536,
                         expectedStatus: Int? = nil, beforeDispatch: (() throws -> Void)? = nil,
                         responseFile: URL? = nil, expectedMIMEType: String = "application/json", strictToolDeletion: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        try ClientUpgradeRequirement.shared.checkAllowed()
        guard let origin = configuration.origin,
              var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            throw ManagedPreservationError.disabled
        }
        parts.path = path; parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw ManagedPreservationError.disabled }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        request.httpMethod = method; request.httpBody = body
        if method == "GET", path == "/v1/notice-contact" {
            request.setValue("1", forHTTPHeaderField: "X-Neko-Include-Language")
        }
        if method == "POST", path == "/v1/auth/sessions" {
            request.setValue(NekoDisplayLocale.usesEnglish ? "en" : "ja", forHTTPHeaderField: "X-Neko-Notice-Language")
        }
        request.httpShouldHandleCookies = false
        request.setValue(ClientUpgradeRequirement.buildHeader, forHTTPHeaderField: "X-Neko-App-Build")
        request.setValue(expectedMIMEType, forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let revision { request.setValue(String(revision), forHTTPHeaderField: "If-Match") }
        if strictToolDeletion { request.setValue("1", forHTTPHeaderField: "X-Tool-Delete-Unreferenced") }
        do {
            let (data, response): (Data, URLResponse)
            try beforeDispatch?()
            if let requestOverride {
                let result = try await requestOverride(request, maximumBytes)
                guard result.0.count <= maximumBytes else { throw ManagedPreservationError.responseTooLarge }
                if let responseFile {
                    let file = try FileHandle(forWritingTo: responseFile)
                    do { try file.truncate(atOffset: 0); try file.write(contentsOf: result.0); try file.close() }
                    catch { try? file.close(); throw error }
                    data = Data(result.0.prefix(65_536))
                } else { data = result.0 }
                response = result.1
            } else { (data, response) = try await transport.data(for: request, maximumBytes: maximumBytes, responseFile: responseFile) }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url == url else {
                throw ManagedPreservationError.invalidResponse
            }
            // 1115v-4: automatic calls wait at least a minute from this reply
            // (longer when Retry-After says so), whichever limit answered.
            if http.statusCode == 429 {
                callBudget?.noteRateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After")
                    .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }, at: Date())
            }
            try ClientUpgradeRequirement.shared.checkResponse(status: http.statusCode, data: data)
            guard (200...299).contains(http.statusCode) else {
                let failure = (try? ManagedPreservationWire.decoder().decode(Failure.self, from: data))?.error
                let code = failure?.code
                if method == "POST", path == "/v1/auth/sessions", http.statusCode >= 500,
                   let step = ManagedPreservationError.signInServerStep(code) {
                    throw ManagedPreservationError.authenticationStepFailed(step)
                }
                if method == "GET", path == "/v1/export-page", http.statusCode == 404, code == "NOT_FOUND" {
                    throw ManagedPreservationError.exportUnsupported
                }
                if method == "GET", ["/v1/export-page", "/v1/records"].contains(path),
                   http.statusCode == 429, code == "RATE_LIMITED",
                   let value = http.value(forHTTPHeaderField: "Retry-After"),
                   let seconds = Int(value), (1...60).contains(seconds) {
                    throw ManagedPreservationError.exportThrottled(seconds: seconds)
                }
                if method == "POST", path == "/v1/account-deletion",
                   ["OWNER_DELETION_DISABLED", "PRESERVATION_DISABLED", "INVALID_REQUEST", "SESSION_INVALID", "unauthorized"].contains(code ?? "") {
                    throw ManagedPreservationError.deletionNotAccepted
                }
                switch code {
                case "OWNER_DELETION_NOT_FOUND": throw ManagedPreservationError.deletionNotReceived
                case "OWNER_DELETION_PENDING": throw ManagedPreservationError.deletionPending
                case "PILOT_REGISTRATION_PENDING":
                    guard let reference = failure?.registrationReference, UUID(uuidString: reference) != nil else {
                        throw ManagedPreservationError.invalidResponse
                    }
                    throw ManagedPreservationError.pilotRegistrationPending(reference)
                case "MEMBERSHIP_LINK_CONFLICT": throw ManagedPreservationError.membershipLinkConflict
                case "LINK_CHALLENGE_INVALID", "INVALID_LINK_CHALLENGE": throw ManagedPreservationError.membershipLinkExpired
                case "BILLING_PROOF_UNCONFIRMED", "MEMBERSHIP_UNCONFIRMED", "MEMBERSHIP_NOT_CONFIGURED": throw ManagedPreservationError.accessUnconfirmed
                case "NEW_SAVE_REQUIRES_MEMBERSHIP": throw ManagedPreservationError.membershipRequired
                case "PRESERVATION_CONSENT_REQUIRED": throw ManagedPreservationError.consentRequired
                case "REVISION_CONFLICT", "ARCHIVE_CHANGED": throw ManagedPreservationError.conflict
                case "TOOL_PART_REFERENCED": throw ManagedPreservationError.toolPartReferenced
                case "TOOL_SNAPSHOT_ABANDONED": throw ManagedPreservationError.snapshotAbandoned
                case "RECORD_NOT_FOUND", "RECORD_DELETED": throw ManagedPreservationError.notFound
                case "ARCHIVE_CAPACITY_REACHED": throw ManagedPreservationError.capacityReached
                case "PRODUCT_STORAGE_LIMIT_EXCEEDED": throw ManagedPreservationError.productQuotaExceeded(.storage)
                case "PRODUCT_RECORD_LIMIT_EXCEEDED": throw ManagedPreservationError.productQuotaExceeded(.records)
                case "PRODUCT_STORAGE_AND_RECORD_LIMIT_EXCEEDED": throw ManagedPreservationError.productQuotaExceeded(.both)
                case "PRODUCT_QUOTA_ACCOUNTING_UNAVAILABLE": throw ManagedPreservationError.accountingUnavailable
                case "ACCESS_UNCONFIRMED": throw ManagedPreservationError.accessUnconfirmed
                case "PHOTO_REPLACEMENT_REQUIRES_NEW_RECORD": throw ManagedPreservationError.photoReplacement
                case "ARCHIVE_INTEGRITY_FAILED", "ARCHIVE_PHOTO_UNAVAILABLE": throw ManagedPreservationError.integrityFailure
                case "ARCHIVE_ACCOUNTING_UNAVAILABLE": throw ManagedPreservationError.accountingUnavailable
                case "INVALID_RECORD", "INVALID_RECORD_ID", "INVALID_REVISION", "INVALID_JPEG",
                     "ARCHIVE_TOO_LARGE", "REQUEST_TOO_LARGE": throw ManagedPreservationError.invalidRecord
                case "INVALID_REQUEST": throw ManagedPreservationError.requestRejected
                case "PILOT_WRITES_PAUSED", "PRESERVATION_INTAKE_PAUSED", "PRESERVATION_DISABLED":
                    throw ManagedPreservationError.servicePaused
                case "RATE_LIMITED": throw ManagedPreservationError.rateLimited
                case "SESSION_INVALID", "unauthorized": throw ManagedPreservationError.authenticationRequired
                default:
                    if http.statusCode == 401 { throw ManagedPreservationError.authenticationRequired }
                    if http.statusCode == 409 || http.statusCode == 412 { throw ManagedPreservationError.conflict }
                    if http.statusCode == 404 || http.statusCode == 410 { throw ManagedPreservationError.notFound }
                    throw ManagedPreservationError.unavailable
                }
            }
            guard http.statusCode == 204 || http.mimeType == expectedMIMEType else {
                throw ManagedPreservationError.invalidResponse
            }
            if let expectedStatus, http.statusCode != expectedStatus {
                throw ManagedPreservationError.invalidResponse
            }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as ClientUpgradeRequiredError { throw error }
        catch let error as ManagedPreservationError { throw error }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as URLError where error.code == .timedOut { throw ManagedPreservationError.uploadTimedOut }
        catch { throw ManagedPreservationError.unavailable }
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        do { return try ManagedPreservationWire.decoder().decode(Value.self, from: data) }
        catch { throw ManagedPreservationError.invalidResponse }
    }

    private static func validateJPEG(_ data: Data) throws {
        guard !data.isEmpty, data.count <= maximumPhotoBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 64,
                kCGImageSourceShouldCache: false
              ] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw ManagedPreservationError.invalidRecord
        }
    }
}

/// A completed HTTP page remains private until every record and the terminal
/// frame have been checked. The ZIP writer reads only one bounded frame at a time.
final class ManagedPreservationExportPageFile: @unchecked Sendable {
    let generation: Int
    let totalRecords: Int
    private let payload: PhotoMemoryNoteExportPayload
    private let file: FileHandle
    private let lock = NSLock()
    private var buffer: Data
    private var count = 0
    private var previousID: String?
    private var finished = false
    private var closed = false
    private var cursor: String?

    fileprivate init(payload: PhotoMemoryNoteExportPayload, after: String?, generation: Int?) throws {
        let file = try FileHandle(forReadingFrom: payload.fileURL)
        var buffer = Data()
        do {
            let line = try Self.readLine(file, buffer: &buffer, maximum: 1024)
            guard let header = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  Set(header.keys) == ["version", "type", "generation", "totalRecords"],
                  header["type"] as? String == "header", Self.integer(header["version"]) == 1,
                  let actualGeneration = Self.integer(header["generation"]), actualGeneration >= 0,
                  generation == nil || generation == actualGeneration,
                  let total = Self.integer(header["totalRecords"]), (0...200_000).contains(total) else {
                throw ManagedPreservationError.invalidResponse
            }
            self.generation = actualGeneration; self.totalRecords = total
            self.payload = payload; self.file = file; self.buffer = buffer; self.previousID = after
        } catch { try? file.close(); throw error }
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue.rounded() == value.doubleValue,
              value.doubleValue >= 0, value.doubleValue <= 9_007_199_254_740_991 else { return nil }
        return value.intValue
    }

    private static func readLine(_ file: FileHandle, buffer: inout Data, maximum: Int) throws -> Data {
        var scanned = 0
        while true {
            try Task.checkCancellation()
            if let newline = buffer.dropFirst(scanned).firstIndex(of: 10) {
                let length = buffer.distance(from: buffer.startIndex, to: newline)
                guard length > 0, length <= maximum else { throw ManagedPreservationError.invalidResponse }
                let line = Data(buffer.prefix(length)); buffer.removeFirst(length + 1)
                return line
            }
            guard buffer.count <= maximum else { throw ManagedPreservationError.responseTooLarge }
            scanned = buffer.count
            guard let bytes = try file.read(upToCount: 65_536), !bytes.isEmpty else {
                throw ManagedPreservationError.invalidResponse // EOF without terminal newline is truncated.
            }
            buffer.append(bytes)
        }
    }

    func nextRecordData() throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw ManagedPreservationError.invalidResponse }
        if finished { return nil }
        let line = try Self.readLine(file, buffer: &buffer, maximum: 29 * 1024 * 1024)
        guard let frame = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw ManagedPreservationError.invalidResponse
        }
        if frame["type"] as? String == "record" {
            guard count < 50, count < totalRecords,
                  let id = frame["recordId"] as? String, UUID(uuidString: id)?.uuidString.lowercased() == id,
                  previousID == nil || id > previousID! else { throw ManagedPreservationError.invalidResponse }
            previousID = id; count += 1
            return line
        }
        guard Set(frame.keys) == ["type", "generation", "recordCount", "nextCursor"],
              frame["type"] as? String == "complete", Self.integer(frame["generation"]) == generation,
              Self.integer(frame["recordCount"]) == count,
              frame["nextCursor"] is NSNull || (count > 0 && frame["nextCursor"] as? String == previousID),
              count > 0 || totalRecords == 0,
              buffer.isEmpty, (try file.read(upToCount: 1) ?? Data()).isEmpty else {
            throw ManagedPreservationError.invalidResponse
        }
        cursor = frame["nextCursor"] as? String; finished = true
        return nil
    }

    func nextCursor() throws -> String? {
        lock.lock(); defer { lock.unlock() }
        guard finished else { throw ManagedPreservationError.invalidResponse }
        return cursor
    }

    func cleanup() throws {
        lock.lock(); defer { lock.unlock() }
        do {
            if !closed { try file.close(); closed = true }
            try payload.cleanup()
        } catch { throw PhotoMemoryNoteExportCleanupPending(payload: payload) }
    }

    deinit { try? file.close() } // Normal/error ownership always calls cleanup explicitly.
}

/// Streaming delegate bounds accumulated bytes before appending (not data(for:) after the fact).
private final class ManagedPreservationTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class Pending {
        let limit: Int
        let continuation: CheckedContinuation<(Data, URLResponse), Error>
        let file: FileHandle?
        var received = 0
        var data = Data(); var response: URLResponse?; var failure: Error?
        init(_ limit: Int, _ continuation: CheckedContinuation<(Data, URLResponse), Error>, file: FileHandle?) {
            self.limit = limit; self.continuation = continuation; self.file = file
        }
    }
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock(); private var task: URLSessionTask?; private var cancelled = false
        func set(_ task: URLSessionTask) {
            lock.lock(); self.task = task; let cancel = cancelled; lock.unlock()
            if cancel { task.cancel() }
        }
        func cancel() {
            lock.lock(); cancelled = true; let task = task; lock.unlock(); task?.cancel()
        }
    }
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private var session: URLSession!

    override convenience init() { self.init(protocolClasses: nil) }

    fileprivate init(protocolClasses: [AnyClass]?) {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        configuration.urlCache = nil; configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    func data(for request: URLRequest, maximumBytes: Int, responseFile: URL? = nil) async throws -> (Data, URLResponse) {
        let file = try responseFile.map { try FileHandle(forWritingTo: $0) }
        do { try file?.truncate(atOffset: 0) }
        catch { try? file?.close(); throw error }
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                lock.lock(); pending[task.taskIdentifier] = Pending(maximumBytes, continuation, file: file); lock.unlock()
                cancellation.set(task); task.resume()
            }
        } onCancel: { cancellation.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        guard let item = pending[dataTask.taskIdentifier] else { lock.unlock(); completionHandler(.cancel); return }
        item.response = response
        if response.expectedContentLength > Int64(item.limit) {
            item.failure = ManagedPreservationError.responseTooLarge
            lock.unlock(); completionHandler(.cancel)
        } else { lock.unlock(); completionHandler(.allow) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard let item = pending[dataTask.taskIdentifier], item.failure == nil else { lock.unlock(); return }
        guard data.count <= item.limit - item.received else {
            item.failure = ManagedPreservationError.responseTooLarge
            lock.unlock(); dataTask.cancel(); return
        }
        do {
            if let file = item.file {
                try file.write(contentsOf: data)
                // Only retain the bounded error envelope in memory. Successful
                // export pages are consumed record by record from protected disk.
                item.data.append(data.prefix(max(0, 65_536 - item.data.count)))
            } else { item.data.append(data) }
            item.received += data.count
            lock.unlock()
        } catch {
            item.failure = error; lock.unlock(); dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let item = pending.removeValue(forKey: task.taskIdentifier); lock.unlock()
        guard let item else { return }
        do { try item.file?.close() }
        catch { if item.failure == nil { item.failure = error } }
        if let error = item.failure ?? error { item.continuation.resume(throwing: error) }
        else if let response = item.response { item.continuation.resume(returning: (item.data, response)) }
        else { item.continuation.resume(throwing: ManagedPreservationError.invalidResponse) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    willCacheResponse proposedResponse: CachedURLResponse,
                    completionHandler: @escaping (CachedURLResponse?) -> Void) { completionHandler(nil) }
}

#if DEBUG
/// Exercises the real URLSession delegate/file path without external traffic.
private final class PreservationExportTransportFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "export-transport-fixture.invalid"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/x-ndjson"])!, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: 42, count: 65_536)
        client?.urlProtocol(self, didLoad: chunk)
        if url.path == "/cancel" { return }
        client?.urlProtocol(self, didLoad: chunk)
        client?.urlProtocol(self, didLoad: chunk)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension ManagedPreservationClient {
    static func testExportTransportFileBoundary() async throws {
        let transport = ManagedPreservationTransport(protocolClasses: [PreservationExportTransportFixture.self])
        defer { transport.invalidate() }
        let payload = try PhotoMemoryNoteExporter.createServicePageBuffer()
        defer { try? payload.cleanup() }
        let request = URLRequest(url: URL(string: "https://export-transport-fixture.invalid/complete")!)
        let (prefix, _) = try await transport.data(for: request, maximumBytes: 196_608, responseFile: payload.fileURL)
        guard prefix.count == 65_536,
              try Data(contentsOf: payload.fileURL) == Data(repeating: 42, count: 196_608) else {
            throw ManagedPreservationError.invalidResponse
        }
        do {
            _ = try await transport.data(for: request, maximumBytes: 100_000, responseFile: payload.fileURL)
            throw ManagedPreservationError.invalidResponse
        } catch ManagedPreservationError.responseTooLarge {}
        let size = try FileManager.default.attributesOfItem(atPath: payload.fileURL.path)[.size] as? NSNumber
        guard let size, size.intValue <= 100_000 else { throw ManagedPreservationError.responseTooLarge }
        let empty = try FileHandle(forWritingTo: payload.fileURL)
        try empty.truncate(atOffset: 0); try empty.close()
        let cancelRequest = URLRequest(url: URL(string: "https://export-transport-fixture.invalid/cancel")!)
        let task = Task { try await transport.data(for: cancelRequest, maximumBytes: 100_000, responseFile: payload.fileURL) }
        let deadline = ContinuousClock.now + .seconds(2)
        var received = false
        // Wait for the actual delegate write, then cancel the unfinished response.
        while ContinuousClock.now < deadline {
            let bytes = try FileManager.default.attributesOfItem(atPath: payload.fileURL.path)[.size] as? NSNumber
            if bytes?.intValue == 65_536 { received = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        do { _ = try await task.value; throw ManagedPreservationError.invalidResponse }
        catch is CancellationError {}
        catch let error as URLError where error.code == .cancelled {}
        guard received else { throw ManagedPreservationError.invalidResponse }
        try payload.cleanup()
        guard !FileManager.default.fileExists(atPath: payload.fileURL.path) else { throw ManagedPreservationError.secureStorage }
    }
}
#endif
