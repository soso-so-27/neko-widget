import XCTest
@testable import NekoWidget

/// 11/14: the family journey (design review A1–A6). Pure decisions only: no
/// network, no purchase, no PhotoKit. The screens are pinned by
/// ci/test-family-journey.py.
@MainActor
final class FamilyJourneyTests: XCTestCase {
    // MARK: - A3: buying Plus goes on with what was asked

    func testOnlyACompletedPurchaseOrRestoreGoesOn() {
        XCTAssertTrue(PlusPurchaseContinuation.continues(after: .completed))
        let stops: [MembershipOfferActionResult] = [
            .cancelled, .waiting, .nothingToRestore, .unavailable, .failed, .offerChanged,
            .restoreFailed(.appleConfirmation),
        ]
        for result in stops {
            XCTAssertFalse(PlusPurchaseContinuation.continues(after: result), "\(result)")
        }
    }

    func testEntryUsesTheSelectedCoverThenRecentCatPhotosWithoutDuplicates() {
        let cat = CatProfilePhotoPresentation(localIdentifier: "cover")
        let older = PhotoPresentation(localIdentifier: "older", creationDate: .distantPast)
        let newer = PhotoPresentation(localIdentifier: "newer", creationDate: .now)
        let recent = [older, newer, PhotoPresentation(localIdentifier: "cover")]
        XCTAssertEqual(WindowEntryCard.photos(cover: cat, recent: recent).map(\.localIdentifier), ["cover", "newer", "older"])
        XCTAssertEqual(WindowEntryCard.photos(cover: nil, recent: [older, newer]).first?.localIdentifier, "newer")
        XCTAssertTrue(WindowEntryCard.photos(cover: nil, recent: []).isEmpty)
    }

    private var invitation: GroupInvitation {
        GroupInvitation(id: "invite", windowID: "window", expiresAt: .distantFuture,
                        revoked: false, shareText: "fixture")
    }

    func testSharedInvitationIsOneTextWithItsIntactLinkOnTheLastLine() throws {
        // Use the real URL writers and readers offline. These fixtures never contact a service.
        let sample = Data(repeating: 0xFF, count: 32)
        let window = GroupInvitationCapability(
            windowID: GroupWire.base64(Data(repeating: 1, count: 16)),
            invitationID: GroupWire.base64(Data(repeating: 2, count: 16)),
            privateKey: sample, ownerRoot: sample, expiresAt: .distantFuture)
        let familyID = UUID()
        let family = FamilyNotebookInvitationCapability(
            familyID: familyID, invitationID: UUID(), secret: sample, inviterIdentityPublicKey: sample,
            pin: FamilyNotebookRosterPin(familyID: familyID, epoch: 1, hash: sample))
        for url in [try window.shareURL(), try family.url] {
            let link = url.absoluteString
            for message in ["Join “Milo & Luna”", "「むぎとあめ」の招待", ""] {
                let sheet = GroupInvitationShareSheet(item: link, message: message, onFinish: {})
                XCTAssertEqual(sheet.shareText.components(separatedBy: "\n"), message.isEmpty ? [link] : [message, link])
                let last = try XCTUnwrap(sheet.shareText.split(separator: "\n").last)
                let received = try XCTUnwrap(URL(string: String(last)))
                XCTAssertEqual(received.absoluteString, link)
                if GroupInvitationLink.isCandidate(received) {
                    let parsed = try GroupInvitationCapability(url: received)
                    XCTAssertEqual(parsed.windowID, window.windowID)
                    XCTAssertEqual(parsed.invitationID, window.invitationID)
                } else {
                    XCTAssertEqual(try FamilyNotebookInvitationCapability(url: received), family)
                }
            }
        }
    }

    func testFirstInviteWaitsForBothCallbacksInEitherOrderAndAdvancesOnce() throws {
        for dismissFirst in [true, false] {
            var share = FirstInviteShare()
            share.present(invitation)
            let attempt = try XCTUnwrap(share.presentation).id
            if dismissFirst {
                share.presentation = nil
                XCTAssertFalse(share.didDismiss())
                share.finish(attempt)
                XCTAssertTrue(share.didComplete(attempt))
            } else {
                share.finish(attempt)
                XCTAssertFalse(share.didComplete(attempt))
                XCTAssertTrue(share.didDismiss())
            }
            XCTAssertNil(share.presentation)
            XCTAssertFalse(share.didDismiss())
            XCTAssertFalse(share.didComplete(attempt))
        }
    }

    func testCancelledFirstInviteCannotCompleteOrCloseTheNextAttempt() throws {
        var share = FirstInviteShare()
        share.present(invitation)
        let cancelled = try XCTUnwrap(share.presentation).id
        share.finish(cancelled)
        XCTAssertNil(share.presentation)
        XCTAssertFalse(share.didDismiss())

        share.present(invitation)
        let retry = try XCTUnwrap(share.presentation).id
        XCTAssertNotEqual(cancelled, retry)
        share.finish(cancelled)
        XCTAssertEqual(share.presentation?.invitation, invitation)
        XCTAssertFalse(share.didComplete(cancelled))
        XCTAssertFalse(share.didDismiss())
        share.finish(retry)
        XCTAssertTrue(share.didComplete(retry))
    }

    func testNewWindowInvitationRemainsShareableAfterReload() async throws {
        let client = GroupWindowFixture(scenario: .empty, now: .now)
        let room = try await client.createWindow(name: "Mado", ownerDisplayName: "Sora", operationID: UUID())
        let made = try await client.createInvitation(windowID: room.id, operation: GroupOperation(expectedRevision: room.revision))
        let members = GroupWindowMembersModel(client: client, windowID: room.id)
        await members.load()
        XCTAssertEqual(members.activeInvitation?.id, made.id)
        let share = await members.invitationToShare()
        XCTAssertEqual(share?.id, made.id)
    }

    func testWindowPurchaseReportsOneFixedOutcomeForEveryAttempt() {
        XCTAssertEqual(MembershipOfferActionResult.completed.usageOutcome, .completed)
        XCTAssertEqual(MembershipOfferActionResult.cancelled.usageOutcome, .cancelled)
        XCTAssertEqual(MembershipOfferActionResult.waiting.usageOutcome, .pending)
        for result in [MembershipOfferActionResult.denied, .offerChanged, .failed, .unavailable] {
            XCTAssertEqual(result.usageOutcome, .failed)
        }
    }

    func testWindowIsMadeWithTheNamesAlreadyTyped() {
        XCTAssertTrue(PlusPurchaseContinuation.createsWindow(
            name: "実家のまど", ownerName: "お母さん", namesFit: true, isWorking: false, alreadyCreated: false))
        // An emptied name, a name too long, a making already running, or a
        // window already made: nothing more is made.
        XCTAssertFalse(PlusPurchaseContinuation.createsWindow(
            name: "", ownerName: "お母さん", namesFit: true, isWorking: false, alreadyCreated: false))
        XCTAssertFalse(PlusPurchaseContinuation.createsWindow(
            name: "実家のまど", ownerName: "", namesFit: true, isWorking: false, alreadyCreated: false))
        XCTAssertFalse(PlusPurchaseContinuation.createsWindow(
            name: "実家のまど", ownerName: "お母さん", namesFit: false, isWorking: false, alreadyCreated: false))
        XCTAssertFalse(PlusPurchaseContinuation.createsWindow(
            name: "実家のまど", ownerName: "お母さん", namesFit: true, isWorking: true, alreadyCreated: false))
        XCTAssertFalse(PlusPurchaseContinuation.createsWindow(
            name: "実家のまど", ownerName: "お母さん", namesFit: true, isWorking: false, alreadyCreated: true))
    }

    func testFamilyPayerIsTakenOverOnlyWhenTheFamilyAllowsIt() {
        XCTAssertTrue(PlusPurchaseContinuation.claimsFamilyPayer(bought: true, canClaim: true, handoverPending: false))
        XCTAssertFalse(PlusPurchaseContinuation.claimsFamilyPayer(bought: false, canClaim: true, handoverPending: false))
        // The family has not seen the new Plus yet: the section offers its check.
        XCTAssertFalse(PlusPurchaseContinuation.claimsFamilyPayer(bought: true, canClaim: false, handoverPending: false))
        XCTAssertFalse(PlusPurchaseContinuation.claimsFamilyPayer(bought: true, canClaim: true, handoverPending: true))
    }

    // MARK: - 11/15 (TestFlight 378): after Plus was bought

    func testFamilySaysItHasNotSeenThePlusOnlyWhileItStillStops() {
        // The payer's own Plus, or no payer and nobody's Plus to claim with.
        XCTAssertTrue(PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: .payerPlusUnverified(isPayer: true), hasPersonalPlus: true))
        XCTAssertTrue(PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: .noPayer(canClaim: false, handoverPending: false), hasPersonalPlus: true))
        // Sharing came back, the family offers the claim, someone was asked
        // to take over, another person pays, or this iPhone has no Plus.
        XCTAssertFalse(PlusPurchaseContinuation.familyStillAwaitsPlus(pause: nil, hasPersonalPlus: true))
        XCTAssertFalse(PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: .noPayer(canClaim: true, handoverPending: false), hasPersonalPlus: true))
        XCTAssertFalse(PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: .noPayer(canClaim: false, handoverPending: true), hasPersonalPlus: true))
        XCTAssertFalse(PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: .payerPlusUnverified(isPayer: false), hasPersonalPlus: true))
        XCTAssertFalse(PlusPurchaseContinuation.familyStillAwaitsPlus(
            pause: .payerPlusUnverified(isPayer: true), hasPersonalPlus: false))
        XCTAssertFalse(FamilyNotebookWords.familyAwaitsPlus.contains("確認できました"))
    }

    func testRestoreStandsUnderTheLineThatAsksForIt() {
        // The server has not confirmed the purchase, or the state is unknown:
        // the line says 「購入を復元」, so the button moves under it.
        XCTAssertTrue(MembershipOfferModel.preview(state: .authorityPending).asksForRestore)
        // 11/24: unknown has 「購入を復元」 as its one main button instead.
        XCTAssertFalse(MembershipOfferModel.preview(state: .unknown).asksForRestore)
        XCTAssertTrue(MembershipOfferModel.preview(state: .unknown).restoresInsteadOfPurchase)
        // Apple's own pending purchase, a member, and a fresh offer keep it
        // among the links.
        XCTAssertFalse(MembershipOfferModel.preview(state: .applePending).asksForRestore)
        XCTAssertFalse(MembershipOfferModel.preview(state: .active).asksForRestore)
        XCTAssertFalse(MembershipOfferModel.preview(state: .fresh).asksForRestore)
    }

    // 11/24: Apple still holds a subscription the server did not confirm: once
    // the price is read, the one button restores (never a greyed trial).
    func testStoreTransactionRestoresInsteadOfBuyingAgain() async {
        let held = MembershipOfferModel.preview(state: .storeTransaction)
        await held.load()
        XCTAssertTrue(held.restoresInsteadOfPurchase)
        XCTAssertFalse(held.canPurchase)
        XCTAssertEqual(held.purchaseTitle, "購入を復元")
        let fresh = MembershipOfferModel.preview(state: .fresh)
        await fresh.load()
        XCTAssertFalse(fresh.restoresInsteadOfPurchase)
    }

    private typealias AuthorityReply = Result<BillingAuthoritativeEntitlementStatus, BillingClientError>

    private actor PurchaseAuthority {
        var replies: [AuthorityReply]
        init(_ replies: [AuthorityReply]) { self.replies = replies }

        func fetch() throws -> BillingAuthoritativeEntitlement {
            let status = try (replies.count > 1 ? replies.removeFirst() : replies[0]).get()
            let now = Int(Date().timeIntervalSince1970 * 1_000)
            return .init(status: status, productId: "jp.sample.plus",
                         accessUntilMs: status.grantsAccess ? now + 60_000 : nil,
                         authorityStaleAtMs: now + 60_000, evaluatedAtMs: now,
                         provisional: false, grantsPlus: status.grantsAccess)
        }
    }

    private func purchaseStore(_ replies: AuthorityReply...) -> PlusPurchaseStore {
        let authority = PurchaseAuthority(replies)
        let store = PlusPurchaseStore(configuration: .init(isEnabled: true, monthlyProductID: "jp.sample.plus",
                                                           annualProductID: nil),
                                      fetchAuthoritativeEntitlement: { try await authority.fetch() })
        store.billingBudget = BillingCallBudget()
        return store
    }

    func testRepurchaseWaitsForActiveAfterAnOldServerDenial() async {
        for status in [BillingAuthoritativeEntitlementStatus.expired, .revoked] {
            let store = purchaseStore(.success(status), .success(.active))
            defer { store.stop() }
            let first = await store.confirmRecordedPurchase(recordedAt: .now)
            XCTAssertEqual(first, .awaitingServerConfirmation)
            XCTAssertTrue(store.awaitingServerConfirmation)
            XCTAssertFalse(store.entitlementState.grantsPlus)
            XCTAssertFalse(store.canStartNewPurchase)
            let waiting = await MembershipOfferModel.preview(purchases: store)
            XCTAssertEqual(waiting.purchaseTitle, "購入の確認待ちです")

            let recheck = await store.refreshServerAuthority()
            XCTAssertEqual(recheck, .confirmed)
            XCTAssertTrue(store.entitlementState.grantsPlus)
            XCTAssertFalse(store.awaitingServerConfirmation)
        }
    }

    func testPersistentExpiryOffersRestoreOnlyAtTheOriginalDeadline() async {
        let store = purchaseStore(.success(.expired))
        defer { store.stop() }
        let recordedAt = Date()
        let deadline = recordedAt.addingTimeInterval(PlusPurchaseStore.serverConfirmationWindow)
        var now = recordedAt
        store.confirmationNow = { now }
        let first = await store.confirmRecordedPurchase(recordedAt: recordedAt)
        XCTAssertEqual(first, .awaitingServerConfirmation)
        now = deadline.addingTimeInterval(-1)
        let beforeDeadline = await store.refreshServerAuthority()
        XCTAssertEqual(beforeDeadline, .indeterminate)
        XCTAssertTrue(store.awaitingServerConfirmation)
        now = deadline
        let atDeadline = await store.refreshServerAuthority()
        XCTAssertEqual(atDeadline, .denied)
        XCTAssertEqual(store.entitlementState, .inactive)
        XCTAssertFalse(store.awaitingServerConfirmation)
        let offer = await MembershipOfferModel.preview(purchases: store)
        XCTAssertEqual(offer.message, "有効な購入が見つかりません。")
        XCTAssertEqual(offer.purchaseTitle, "購入を復元")
        XCTAssertTrue(offer.restoresInsteadOfPurchase)
    }

    func testExpiryOutsideAPurchaseWaitIsDeniedImmediately() async {
        let store = purchaseStore(.success(.expired))
        defer { store.stop() }
        let result = await store.refreshServerAuthority()
        XCTAssertEqual(result, .denied)
        XCTAssertEqual(store.entitlementState, .inactive)
        XCTAssertFalse(store.awaitingServerConfirmation)
    }

    func testTransportFailureAnd503KeepWaitingEvenAtTheDeadline() async {
        for failure in [BillingClientError.transportUnavailable, .requestRejected(status: 503, code: nil)] {
            let store = purchaseStore(.failure(failure))
            defer { store.stop() }
            let recordedAt = Date()
            let first = await store.confirmRecordedPurchase(recordedAt: recordedAt)
            XCTAssertEqual(first, .awaitingServerConfirmation)
            store.confirmationNow = { recordedAt.addingTimeInterval(PlusPurchaseStore.serverConfirmationWindow) }
            let recheck = await store.refreshServerAuthority()
            XCTAssertEqual(recheck, .indeterminate)
            XCTAssertTrue(store.awaitingServerConfirmation)
            XCTAssertFalse(store.entitlementState.grantsPlus)
            XCTAssertFalse(store.canStartNewPurchase)
        }
    }

    func testRecordedPurchaseWithNoServerDecisionYetKeepsWaiting() async {
        let store = PlusPurchaseStore(fetchAuthoritativeEntitlement: {
            .init(status: .unconfirmed, productId: nil, accessUntilMs: nil, authorityStaleAtMs: nil,
                  evaluatedAtMs: 1, provisional: false, grantsPlus: false)
        })
        store.billingBudget = BillingCallBudget()
        let result = await store.confirmRecordedPurchase(recordedAt: .now)
        XCTAssertEqual(result, .awaitingServerConfirmation)
        XCTAssertFalse(store.canStartNewPurchase)
        store.stop()
    }

    func testServerConfirmationIsAskedAgainAFewTimesWithinTwoMinutes() {
        // 1115q: three tries in the first minute (5, 20 and 45 s after the
        // purchase); the billing relay allows 10 calls a minute.
        let delays = PlusPurchaseStore.serverConfirmationRecheckDelays
        XCTAssertEqual(delays.count, 3)
        XCTAssertEqual(delays.reduce(.zero, +), .seconds(45))
        // Then every 30 s until 10 minutes after the purchase (11/15: the
        // server confirmed one about 4 minutes after it).
        XCTAssertEqual(PlusPurchaseStore.serverConfirmationFollowUpInterval, .seconds(30))
        XCTAssertEqual(PlusPurchaseStore.serverConfirmationWindow, 600)
        // An automatic try needs room for itself within the billing gate's
        // 4 automatic calls of each kind a minute (1115v).
        XCTAssertTrue(PlusConfirmationSchedule.allowsAutomaticCheck(transactions: 3, entitlements: 3))
        XCTAssertFalse(PlusConfirmationSchedule.allowsAutomaticCheck(transactions: 4, entitlements: 0))
        XCTAssertFalse(PlusConfirmationSchedule.allowsAutomaticCheck(transactions: 0, entitlements: 4))
    }

    func testFamilyScheduleBacksOffAndStopsWhenOnlyTheOtherIPhoneCanMoveIt() {
        var s = FamilyAutoCheckPolicy.Situation(keysMove: true, awaitingApproval: true)
        let delays = (0..<5).map { quiet -> TimeInterval? in
            s.quietKeyPasses = quiet; s.notebookOpen = true
            return FamilyAutoCheckPolicy.next(s)?.after
        }
        XCTAssertEqual(delays, [5, 10, 20, 40, 60])
        s.notebookOpen = false; s.quietKeyPasses = 4
        XCTAssertNil(FamilyAutoCheckPolicy.next(s), "no screen: once per coming to the front")
        // Waiting to be let in: one light read every 30 s.
        XCTAssertEqual(FamilyAutoCheckPolicy.next(.init(awaitingApproval: true))?.after, 30)
        // The open notebook: the list every 20 s, the whole family every 60 s.
        XCTAssertEqual(FamilyAutoCheckPolicy.next(.init(notebookOpen: true, inFamily: true, secondsSinceFull: 0)),
                       .init(pass: .requestsOnly, after: 20))
        XCTAssertEqual(FamilyAutoCheckPolicy.next(.init(notebookOpen: true, inFamily: true, secondsSinceFull: 40))?.pass, .full)
        // A burst of openings is one pass; a sooner plan is kept.
        let now = Date()
        XCTAssertEqual(FamilyAutoCheckPolicy.wakeDelay(now: now, lastPassAt: now.addingTimeInterval(-5), plannedAt: nil, gap: 20), 15)
        XCTAssertEqual(FamilyAutoCheckPolicy.wakeDelay(now: now, lastPassAt: now.addingTimeInterval(-5),
                                                       plannedAt: now.addingTimeInterval(3), gap: 20), 3)
    }

    func testAutomaticCallsStayWithin30AMinuteAndPauseAfter429() throws {
        let budget = SharingAutoCallBudget(), start = Date()
        for i in 0..<30 { XCTAssertNoThrow(try budget.admit(personAction: false, at: start.addingTimeInterval(Double(i)))) }
        XCTAssertThrowsError(try budget.admit(personAction: false, at: start.addingTimeInterval(59)))
        XCTAssertNoThrow(try budget.admit(personAction: false, at: start.addingTimeInterval(60.5)))
        budget.noteRateLimited(retryAfter: nil, at: start.addingTimeInterval(61))
        XCTAssertThrowsError(try budget.admit(personAction: false, at: start.addingTimeInterval(120)))
        // A tap goes during the pause; it is not automatic.
        XCTAssertNoThrow(try budget.admit(personAction: true, at: start.addingTimeInterval(120)))
        XCTAssertNoThrow(try budget.admit(personAction: false, at: start.addingTimeInterval(122)))
        // 1115s: a call nobody marked is automatic.
        XCTAssertFalse(SharingAutoCallBudget.isPersonAction)
        let unmarked = SharingAutoCallBudget()
        try SharingAutoCallBudget.admit(unmarked, at: start)
        XCTAssertEqual(unmarked.automaticCalls(at: start), 1)
    }

    /// 1115v: the billing gate sits at the send. After a 429 the Widget's
    /// background read sends nothing; the person's own read still goes; and
    /// automatic reads stop at 4 a minute.
    func testBillingGateHoldsAutomaticReadsAfter429ButNotTheTap() async {
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let store = PlusPurchaseStore(
            configuration: PlusPurchaseConfiguration(isEnabled: true, monthlyProductID: "jp.neko.monthly", annualProductID: nil),
            recordVerifiedTransactionEvent: { _, _ in throw BillingClientError.transportUnavailable },
            fetchAuthoritativeEntitlement: { reads.count += 1; throw BillingClientError.transportUnavailable })
        store.billingBudget = BillingCallBudget()
        store.billingBudget.noteRateLimited(at: Date())
        await store.refreshWidgetAuthorityInBackground()
        XCTAssertEqual(reads.count, 0, "no automatic read within 60 s of a 429")
        await SharingPersonAction.run { await store.refreshWidgetAuthorityInBackground() }
        XCTAssertEqual(reads.count, 1, "the person's own read goes")
        store.billingBudget = BillingCallBudget()
        for _ in 0..<6 { await store.refreshWidgetAuthorityInBackground() }
        XCTAssertEqual(reads.count, 1 + BillingCallBudget.automaticPerMinute)
    }

    /// 11/20: a read the gate refuses with nothing held to retry it never
    /// leaves the first 「Plusを確認しています…」 spinner on screen for good.
    func testRefusedReadWithNoRetryNeverStaysChecking() async {
        final class Reads: @unchecked Sendable { var count = 0 }
        let reads = Reads()
        let store = PlusPurchaseStore(
            configuration: PlusPurchaseConfiguration(isEnabled: true, monthlyProductID: "jp.neko.monthly", annualProductID: nil),
            recordVerifiedTransactionEvent: { _, _ in throw BillingClientError.transportUnavailable },
            fetchAuthoritativeEntitlement: { reads.count += 1; throw BillingClientError.transportUnavailable })
        store.billingBudget = BillingCallBudget()
        XCTAssertEqual(store.entitlementState, .checking)
        for _ in 0..<BillingCallBudget.devicePerMinute {
            XCTAssertTrue(store.billingBudget.admit(.entitlement, personAction: true))
        }
        await SharingPersonAction.run { await store.refreshWidgetAuthorityInBackground() }
        XCTAssertEqual(reads.count, 0, "the iPhone's minute is full: nothing is sent")
        XCTAssertNotEqual(store.entitlementState, .checking)
        XCTAssertTrue(store.entitlementState.cannotBeConfirmed, "「購入を復元」 instead of a spinner")
    }

    func testTapsStopAtTheIPhonesLimitSoTwoIPhonesStayUnder120() {
        let budget = SharingAutoCallBudget(), start = Date()
        var taps = 0
        while (try? budget.admit(personAction: true, at: start)) != nil, taps < 200 { taps += 1 }
        XCTAssertEqual(taps, SharingAutoCallBudget.devicePerMinute)
        XCTAssertLessThan(2 * SharingAutoCallBudget.devicePerMinute, 120)
        // The iPhone's minute is full: nothing automatic either.
        XCTAssertThrowsError(try budget.admit(personAction: false, at: start))
    }

    // MARK: - A5: one press makes and sends the family invitation

    func testOnePressMakesTheLinkAndASecondPressWhileMakingDoesNothing() {
        XCTAssertEqual(FamilyInviteSendTap.action(isCreating: false, hasInvitation: false), .create)
        XCTAssertEqual(FamilyInviteSendTap.action(isCreating: true, hasInvitation: false), .ignore)
        XCTAssertEqual(FamilyInviteSendTap.action(isCreating: true, hasInvitation: true), .ignore)
        // Made already (the share sheet was closed): the same link is sent again.
        XCTAssertEqual(FamilyInviteSendTap.action(isCreating: false, hasInvitation: true), .share)
    }

    // MARK: - A6: the 写真 tab for someone in a まど with no cat photos

    func testEmptyPhotosPointToTheWindowsOnlyForAMemberAfterTheScan() {
        XCTAssertTrue(PhotosEmptyStatePolicy.pointsToWindows(scanFinished: true, catPhotoCount: 0, isWindowMember: true))
        XCTAssertFalse(PhotosEmptyStatePolicy.pointsToWindows(scanFinished: true, catPhotoCount: 0, isWindowMember: false))
        XCTAssertFalse(PhotosEmptyStatePolicy.pointsToWindows(scanFinished: false, catPhotoCount: 0, isWindowMember: true))
        XCTAssertFalse(PhotosEmptyStatePolicy.pointsToWindows(scanFinished: true, catPhotoCount: 3, isWindowMember: true))
        XCTAssertEqual(PhotosEmptyStatePolicy.windowMemberLine, "まどに届いた写真は、まどのタブで見られます。")
        XCTAssertEqual(PhotosEmptyStatePolicy.openWindowsAction, "まどを開く")
    }

    // MARK: - A2 / A4: words

    func testJoinedWindowIsNamedFromTheInvitation() {
        let model = GroupJoinModel(client: nil, invitationID: "invitation",
                                   context: GroupInvitationContext(windowName: "実家のまど", inviterName: "お母さん"),
                                   windowID: "window")
        XCTAssertEqual(model.placementWindowName, "実家のまど")
        XCTAssertEqual(model.windowID, "window")
        XCTAssertEqual(GroupWindowPresentation.placeOnHomeScreenAction, "ホーム画面に置く")
        XCTAssertEqual(GroupWindowPresentation.invitationLifetimeCaption, "24時間使えます。")
    }
}
