import Foundation

/// Why new writing does not reach the family now (1029e). What is written
/// stays on every iPhone; only sharing stops. Read from the server's payer
/// state, never decided on this iPhone.
enum FamilySharingPause: Equatable, Sendable {
    /// The payer left without naming anyone. Whoever is confirmed first on the
    /// server becomes the payer; `canClaim` is the server's word that this
    /// person has Plus and may be the one.
    case noPayer(canClaim: Bool, handoverPending: Bool)
    /// The payer's Plus could not be confirmed. The payer stays the payer.
    case payerPlusUnverified(isPayer: Bool)

    init?(_ state: FamilyNotebookPayerState) {
        switch (state.sharingStatus, state.pauseReason) {
        case (.paused, .noPayer):
            self = .noPayer(canClaim: state.canClaimPayer, handoverPending: state.nominationPending)
        case (.paused, .payerPlusUnverified):
            self = .payerPlusUnverified(isPayer: state.role == .payer)
        default:
            return nil
        }
    }
}

struct FamilyInvitation: Equatable, Sendable {
    var link: URL
    var expiresAt: Date
}

/// What an invitation shows before joining: who asks and for which cats.
/// Only what the family chose to show; never an address or health notes.
struct FamilyInvitationPreview: Equatable, Sendable {
    var inviterName: String
    var catNames: [String]
    var expiresAt: Date?
    /// Opaque reference to a verified invitation kept in the private store.
    /// The screen never receives its capability secret.
    var contextID: UUID? = nil
    /// Fresh authenticated application result, even after the link was consumed.
    /// pending / approved / rejected / cancelled / expired; never inferred locally.
    var priorRequestState: String? = nil
}

struct FamilyFarewellPreview: Equatable, Sendable {
    let id: UUID, familyID: UUID, familyCatID: UUID
    let catName: String
    /// Gregorian YYYY-MM-DD, from this phone's record, validated before sharing.
    let day: String
    let currentSharedDay: String?
    let currentSharedAuthor: FamilyNotebookAuthor?
    let expiresAt: Date
    var explanation: String {
        NSLocalizedString("この子の旅立った日を、家族の手帳で共有します。あとから家族に加わる人にも、見えることがあります。", comment: "")
    }
}

struct FamilyFarewellSharingState: Equatable, Sendable {
    let familyID: UUID, familyCatID: UUID
    let localDay: String?, consentedDay: String?, sharedDay: String?
    let sharedAuthor: FamilyNotebookAuthor?
    let sharingPending: Bool, revocationPending: Bool
    let mayAlreadyHaveBeenShared: Bool
    var hasConsentForLocalDay: Bool { localDay != nil && localDay == consentedDay }
    var revocationExplanation: String {
        NSLocalizedString("家族の手帳から、あなたの日付を消します。このiPhoneの日付は残ります。すでに家族に届いた分は取り消せません。", comment: "")
    }
}

enum FamilyJoinResult: Equatable, Sendable {
    case pendingApproval
    case waitingForKeys
    case joined
}

enum FamilyExitResult: Equatable, Sendable {
    /// The server confirmed it.
    case confirmed
    /// Sent, result not known yet; ask again before doing it twice.
    case pending
}

enum FamilySharingError: Error, Equatable, Sendable {
    case invitationExpired, invitationRevoked, invitationUsed
    case alreadyInFamily, memberLimit
    case signInExpired, notAllowed
    case plusRequired, membershipChecking
    /// Taking over paying needs this person's own Plus (1029f).
    case handoverPlusRequired
    case staleRoster, removedOrDissolved
    /// Someone else in the family was confirmed as the payer first.
    case payerAlreadyChosen
    case offline, rateLimited, serviceUnavailable, unknownOutcome
    case unsupported, upgradeRequired
    case farewellDayMissing, farewellPreviewChanged
    /// Not possible before the family works between iPhones (the prototype).
    case notAvailableYet
    /// 11/21: a newly approved person is not signed into the family yet, so
    /// nothing new (an invitation) can be made until they open the app.
    case awaitingNewMember

    enum Recovery: Sendable { case retry, reload, personAction }

    var recovery: Recovery {
        switch self {
        case .offline, .rateLimited, .serviceUnavailable: .retry
        case .unknownOutcome, .staleRoster, .payerAlreadyChosen, .farewellPreviewChanged: .reload
        default: .personAction
        }
    }

    var message: String {
        switch self {
        case .invitationExpired: NSLocalizedString("この招待は期限が切れています。招待した人に、新しい招待リンクを送ってもらってください。", comment: "")
        // 11/21: a newer invitation, an approval or the family changing ends
        // a link (the relay keeps one open invitation, bound to the family's
        // generation). Not an old app: say so and how to get a working one.
        case .invitationRevoked: NSLocalizedString("この招待リンクはもう使えません。招待した人に、新しい招待リンクを送ってもらってください。", comment: "")
        case .invitationUsed: NSLocalizedString("この招待はもう使われています。", comment: "")
        case .alreadyInFamily: NSLocalizedString("参加できる家族の手帳は1つまでです。いまの手帳から抜けると参加できます。", comment: "")
        case .memberLimit: NSLocalizedString("この手帳は、もう人数がいっぱいです。", comment: "")
        case .signInExpired: NSLocalizedString("このiPhoneを確かめられませんでした。アプリを開き直してから、もう一度お試しください。", comment: "")
        case .notAllowed: NSLocalizedString("いまは、この操作はできません。", comment: "")
        case .plusRequired: NSLocalizedString("家族の手帳を作るにはPlusが必要です。", comment: "")
        case .handoverPlusRequired: NSLocalizedString("引き継ぐにはPlusが必要です。", comment: "")
        case .membershipChecking: NSLocalizedString("Plusを確認しています。少し待ってから、もう一度お試しください。", comment: "")
        case .staleRoster: NSLocalizedString("家族のメンバーが変わりました。もう一度お試しください。", comment: "")
        case .removedOrDissolved: NSLocalizedString("この手帳の共有は終わっています。", comment: "")
        case .payerAlreadyChosen: NSLocalizedString("ほかの家族のPlusで、先に共有が戻りました。あなたのPlusはそのまま使えます。", comment: "")
        // 11/22 (1122n): the app's one sentence for no connection.
        case .offline: NSLocalizedString("接続できません。電波のあるところで、もう一度お試しください。", comment: "")
        case .rateLimited: NSLocalizedString("少し待ってから、もう一度お試しください。", comment: "")
        case .serviceUnavailable: NSLocalizedString("いまは使えません。少し待ってから、もう一度お試しください。", comment: "")
        case .unknownOutcome: NSLocalizedString("結果を確かめています。少し待ってから開き直してください。", comment: "")
        case .upgradeRequired: NSLocalizedString("この手帳は新しい版で書けます（アプリを更新してください）", comment: "")
        case .unsupported: NSLocalizedString("App Storeでアプリを最新にしてください。記録は消えていません。", comment: "")
        case .notAvailableYet: NSLocalizedString("いまは、まだ使えません。", comment: "")
        case .awaitingNewMember: NSLocalizedString("新しい家族がアプリを開くと、招待できます。", comment: "")
        case .farewellDayMissing: NSLocalizedString("この子の旅立った日は、まだ記録されていません。", comment: "")
        case .farewellPreviewChanged: NSLocalizedString("日付か家族の手帳の内容が変わりました。共有する内容をもう一度確かめてください。", comment: "")
        }
    }
}


enum FamilySharingState: Equatable, Sendable {
    case checking
    case notInFamily
    /// Asked to join; the family has not let this person in yet.
    case pendingApproval
    /// Let in; the keys for the notebook have not arrived yet.
    case waitingForKeys
    case inFamily(FamilyMembership)
    /// Leaving or ending sent; the server has not confirmed it yet.
    case leaving

    var membership: FamilyMembership? {
        if case let .inFamily(membership) = self { return membership }
        return nil
    }
}

/// Every operation carries an operation ID; sending the same operation again
/// uses the same ID, so a retry never makes a second family or a second join.
@MainActor
protocol FamilyNotebookSharingService: AnyObject {
    /// Whether invitations can leave this iPhone (false in the prototype).
    var sendsInvitations: Bool { get }
    func loadState() async throws -> FamilySharingState
    /// Nil while sharing goes on.
    func loadPause() async throws -> FamilySharingPause?
    func createFamily(operationID: UUID) async throws
    func createInvitation(operationID: UUID) async throws -> FamilyInvitation
    func previewInvitation(_ link: URL?) async throws -> FamilyInvitationPreview
    func join(_ invitation: FamilyInvitationPreview, operationID: UUID) async throws -> FamilyJoinResult
    func leaveFamily(operationID: UUID) async throws -> FamilyExitResult
    func removeMember(personID: String, operationID: UUID) async throws
    func dissolveFamily(operationID: UUID) async throws -> FamilyExitResult
    /// After the payer left without naming anyone: become the payer, so
    /// sharing comes back. The server decides who came first.
    func claimPayer(operationID: UUID) async throws
    func loadHandover() async throws -> FamilyPayerHandover
    func nominatePayer(personID: String, expectedGeneration: Int64, operationID: UUID) async throws
    func acceptPayer(nominationID: UUID, expectedGeneration: Int64, operationID: UUID) async throws
    func cancelPayerNomination(nominationID: UUID, expectedGeneration: Int64, operationID: UUID) async throws
    func loadFarewellSharing(toolCatID: UUID) async throws -> FamilyFarewellSharingState
    func previewFarewellSharing(toolCatID: UUID) async throws -> FamilyFarewellPreview
    func consentToShareFarewell(previewID: UUID, operationID: UUID) async throws
    func revokeFarewellSharing(toolCatID: UUID, operationID: UUID) async throws
}

// A prototype never pretends to have nominated a real family member. Existing
// screen previews remain source-compatible until the production adapter lands.
extension FamilyNotebookSharingService {
    func loadFarewellSharing(toolCatID: UUID) async throws -> FamilyFarewellSharingState { throw FamilySharingError.notAvailableYet }
    func previewFarewellSharing(toolCatID: UUID) async throws -> FamilyFarewellPreview { throw FamilySharingError.notAvailableYet }
    func consentToShareFarewell(previewID: UUID, operationID: UUID) async throws { throw FamilySharingError.notAvailableYet }
    func revokeFarewellSharing(toolCatID: UUID, operationID: UUID) async throws { throw FamilySharingError.notAvailableYet }
    func loadHandover() async throws -> FamilyPayerHandover { throw FamilySharingError.notAvailableYet }
    func nominatePayer(personID: String, expectedGeneration: Int64, operationID: UUID) async throws { throw FamilySharingError.notAvailableYet }
    func acceptPayer(nominationID: UUID, expectedGeneration: Int64, operationID: UUID) async throws { throw FamilySharingError.notAvailableYet }
    func cancelPayerNomination(nominationID: UUID, expectedGeneration: Int64, operationID: UUID) async throws { throw FamilySharingError.notAvailableYet }
}

