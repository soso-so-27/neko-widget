import Darwin
import UIKit
import XCTest
@testable import NekoWidget

#if DEBUG && os(iOS)
final class SuspensionSafeFileLockTests: XCTestCase {
    private typealias Lock = SuspensionSafeFileLock
    private static let grant: @Sendable (Lock.Activity) -> Void = { activity in
        DispatchQueue.global().async { activity.handleGrant(expired: false) }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Each attempted edit would change the real store. Deny the initial grant,
    /// then grant the lock and expire it at the store's cancellation checkpoint.
    private func assertFailedEditsPreserveFile(
        _ url: URL, file: StaticString = #filePath, line: UInt = #line,
        edit: () async throws -> Void
    ) async throws {
        let before = try Data(contentsOf: url)
        XCTAssertFalse(before.isEmpty, file: file, line: line)
        do {
            try await Lock.$testingGrant.withValue({ $0.handleGrant(expired: true) }) {
                try await edit()
            }
            XCTFail("A denied grant performed the edit", file: file, line: line)
        } catch {
            XCTAssertTrue(error is Lock.GrantUnavailable, "\(error)", file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: url), before, file: file, line: line)
        do {
            try await Lock.$testingGrant.withValue(Self.grant) {
                try await Lock.$testingBeforeExpirationCheck.withValue({ $0.expireForTesting() }) {
                    try await edit()
                }
            }
            XCTFail("An expired grant performed the edit", file: file, line: line)
        } catch {
            XCTAssertTrue(error is Lock.Expired, "\(error)", file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: url), before, file: file, line: line)
    }

    func testLikeSurvivesDeniedAndExpiredUnlike() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await SharedContainer.$testingLikesDirectory.withValue(directory) {
            try Lock.$testingGrant.withValue(Self.grant) {
                try SharedLikeStore.ensureInitialized()
                _ = try SharedLikeStore.set(localIdentifier: "liked-photo", isLiked: true)
            }
            let url = try XCTUnwrap(SharedContainer.likesURL)
            try await assertFailedEditsPreserveFile(url) {
                _ = try SharedLikeStore.set(localIdentifier: "liked-photo", isLiked: false)
            }
        }
    }

    @MainActor
    private func smallJPEG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
        return UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.8) {
            UIColor.gray.setFill()
            $0.fill(rect)
        }
    }

    @MainActor
    func testRediscoveryTurnSurvivesDenialAndExpiryWithQuotaAvailable() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("widget-cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let jpeg = smallJPEG()
        let candidates = try ["photo-a", "photo-b"].map { id in
            let files = WidgetCacheFilenames(small: "\(id)-s.jpg", medium: "\(id)-m.jpg", large: "\(id)-l.jpg")
            for name in files.all { try jpeg.write(to: cache.appendingPathComponent(name)) }
            let item = WidgetManifestItem(localIdentifier: id, cacheFilename: files.small,
                                          cacheFilenames: files, scheduledDate: now)
            return PersonalRediscoveryCandidate(item: item, preparedAt: now)
        }
        let store = PersonalRediscoveryStore(containerURL: directory)
        let entry = try Lock.$testingGrant.withValue(Self.grant) {
            try store.updateEligibility(photoIDs: Set(candidates.map { $0.item.localIdentifier }),
                                        scopeIdentifier: "fixture", isAuthorized: true, now: now,
                                        bootstrapCandidates: candidates)
            return try XCTUnwrap(store.issueTimeline(now: now, variant: .medium)?.entries.first)
        }
        guard case let .available(token) = entry.action else { return XCTFail("Missing daily turn") }
        let operationID = UUID().uuidString
        let stateURL = directory.appendingPathComponent("personal-rediscovery.v1/state.json")
        try await assertFailedEditsPreserveFile(stateURL) {
            _ = try store.perform(token: token, operationID: operationID, operationCreatedAt: now, now: now)
        }
        let retry = try Lock.$testingGrant.withValue(Self.grant) {
            try store.perform(token: token, operationID: operationID, operationCreatedAt: now, now: now)
        }
        guard case let .committed(grant) = retry else { return XCTFail("The turn was already spent") }
        XCTAssertNotEqual(grant.photoID, token.photoID)
    }

    @MainActor
    func testRediscoveryPublicationFinishesAfterFirstImageIsCommittedAndGrantExpires() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("widget-cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let manifestURL = directory.appendingPathComponent("widget-manifest.json")
        let store = PersonalRediscoveryStore(containerURL: directory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let files = WidgetCacheFilenames(small: "new-s.jpg", medium: "new-m.jpg", large: "new-l.jpg")
        let item = WidgetManifestItem(localIdentifier: "new-photo", cacheFilename: files.small,
                                      cacheFilenames: files, scheduledDate: now)
        let candidate = PersonalRediscoveryCandidate(item: item, preparedAt: now)
        let manifest = WidgetManifest(items: [item], generatedAt: now)
        let jpeg = smallJPEG()

        try Lock.$testingGrant.withValue(Self.grant) {
            let revision = try store.updateEligibility(photoIDs: [item.localIdentifier], scopeIdentifier: "fixture",
                                                       isAuthorized: true, now: now)
            try store.publish(candidates: [candidate], expectedRevision: revision, now: now) { _ in
                try jpeg.write(to: cache.appendingPathComponent(files.small), options: .atomic)
                XCTAssertThrowsError(try Lock.$testingBeforeExpirationCheck.withValue({ $0.expireForTesting() }) {
                    try Lock.checkExpiration()
                }) { XCTAssertTrue($0 is Lock.Expired) }
                for name in [files.medium, files.large] {
                    try jpeg.write(to: cache.appendingPathComponent(name), options: .atomic)
                }
                try AtomicJSON.write(manifest, to: manifestURL)
            }
        }

        XCTAssertEqual(try store.snapshot(now: now)?.candidates, [candidate])
        XCTAssertEqual(try AtomicJSON.read(WidgetManifest.self, from: manifestURL), manifest)
        for name in files.all {
            XCTAssertEqual(try Data(contentsOf: cache.appendingPathComponent(name)), jpeg)
        }
    }

    func testCatPhotoMembershipSurvivesDeniedAndExpiredEdit() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("identity.json")
        let store = try CatHouseholdIdentityStore(stateURL: url)
        let profile = CatProfile(displayName: "Sample")
        let saved = try await Lock.$testingGrant.withValue(Self.grant) {
            var state = try await store.loadOrMigrate(legacyLifeReference: nil, legacyCuration: .empty)
            state.upsertProfile(profile)
            state.memberships = [.init(assetLocalIdentifier: "photo-a", profileID: profile.id, decision: .included)]
            return try await store.save(state, expectedMutationRevision: state.mutationRevision)
        }
        var edit = saved
        XCTAssertEqual(saved.memberships.count, 1)
        edit.memberships.removeAll()
        try await assertFailedEditsPreserveFile(url) {
            _ = try await store.save(edit, expectedMutationRevision: saved.mutationRevision)
        }
    }

    func testNestedLocksReuseTheOuterGrant() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let outer = try openLock(in: directory, name: "outer")
        defer { Darwin.close(outer) }
        let inner = try openLock(in: directory, name: "inner")
        defer { Darwin.close(inner) }
        let value = try Lock.$testingGrant.withValue(Self.grant) {
            try Lock.withExclusive(outer, failure: SharedLikeStoreError.lockFailed) {
                try Lock.$testingGrant.withValue({ activity in
                    XCTFail("Nested lock requested a second grant")
                    activity.handleGrant(expired: true)
                }) {
                    try Lock.withExclusive(inner, failure: SharedLikeStoreError.lockFailed) { 42 }
                }
            }
        }
        XCTAssertEqual(value, 42)
    }

    func testNoGrantTimesOutAfterOneSecondWithoutEnteringOperation() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let descriptor = try openLock(in: directory, name: "timeout")
        defer { Darwin.close(descriptor) }
        let clock = ContinuousClock()
        let start = clock.now
        XCTAssertThrowsError(try Lock.$testingGrant.withValue({ activity in
            // Bound the test even if the one-second deadline regresses.
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { activity.handleGrant(expired: false) }
        }) {
            try Lock.withExclusive(descriptor, failure: SharedLikeStoreError.lockFailed) {
                XCTFail("A late grant must not start the work")
            }
        }) { XCTAssertTrue($0 is Lock.GrantUnavailable, "\($0)") }
        let elapsed = start.duration(to: clock.now)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(900))
        XCTAssertLessThan(elapsed, .seconds(2))
    }

    private func openLock(in directory: URL, name: String) throws -> Int32 {
        let descriptor = Darwin.open(directory.appendingPathComponent(name).path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw SharedLikeStoreError.lockOpenFailed(errno) }
        return descriptor
    }
}
#endif

/// 11/14: the decisions that keep the first seconds after opening the app
/// light. Synthetic records only: no photos, no PhotoKit, no network.
final class LaunchWorkTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    func testBackgroundFarewellRetriesOnForegroundNotificationAndReads2400Memberships() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("identity.json")
        let store = try CatHouseholdIdentityStore(stateURL: url)
        let suite = "farewell-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var state = try await store.loadOrMigrate(legacyLifeReference: nil, legacyCuration: .empty)
        let profile = CatProfile(displayName: "Sample")
        state.upsertProfile(profile)
        state.memberships = (0..<2400).map {
            CatAssetProfileMembership(assetLocalIdentifier: "sample-\($0)", profileID: profile.id, decision: .included)
        }
        let days = ["sample": CatFarewellDay(year: 2026, month: 10, day: 1)]
        state.farewellDays = days
        _ = try await store.save(state, expectedMutationRevision: state.mutationRevision)
        let savedBytes = try Data(contentsOf: url)

        var active = false
        let center = NotificationCenter()
        let failed = expectation(description: "unreadable record")
        let done = expectation(description: "foreground reconciliation")
        let retry = AppRecordLinkRetry(isActive: { active }) {
            do {
                let wrote = try await AppRecordLinkRetry.reconcileFarewell(store: store, defaultsSuite: suite)
                XCTAssertTrue(wrote)
                done.fulfill()
                return wrote
            } catch {
                failed.fulfill()
                throw error
            }
        }
        retry.start(notifications: center, requestPhotoLinks: { _ in })
        retry.syncFarewell()
        XCTAssertTrue(retry.farewellIsDeferred)
        XCTAssertNil(retry.farewellTask)
        try Data("incomplete record".utf8).write(to: url)
        active = true
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await fulfillment(of: [failed], timeout: 8)
        await retry.farewellTask?.value
        XCTAssertTrue(retry.farewellIsDeferred)
        XCTAssertNil(defaults.string(forKey: CatFarewell.key))
        XCTAssertNil(defaults.string(forKey: AppRecordLinkRetry.mirroredFarewellKey))

        try savedBytes.write(to: url)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await fulfillment(of: [done], timeout: 8)
        await retry.farewellTask?.value
        XCTAssertFalse(retry.farewellIsDeferred)
        XCTAssertEqual(CatFarewellDay.decodeAll(defaults.string(forKey: CatFarewell.key) ?? ""), days)
        let saved = try await store.load()
        XCTAssertEqual(saved?.memberships.count, 2400)
    }

    // MARK: - Library verification (Photos' change token)

    private func record(_ id: String, favorite: Bool = false, modified: Date? = nil) -> AssetRecord {
        AssetRecord(localIdentifier: id, creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                    sourceModificationDate: modified ?? Date(timeIntervalSince1970: 1_700_000_100),
                    sourceModificationDateWasCaptured: true, isFavorite: favorite, isScreenshot: false,
                    burstIdentifier: nil, cat: .none, analysisStatus: .noCat,
                    analysisFingerprint: AppSettings.default.normalized().analysisFingerprint)
    }

    private func completedSnapshot(lastScannedAt: Date? = nil) -> LibrarySnapshot {
        var value = LibrarySnapshot.empty
        value.settings = AppSettings.default.normalized()
        value.assets = (0..<5).map { record("photo-\($0)") }
        value.scanState.phase = .completed
        value.scanState.resultKind = .final
        value.scanState.requiresFullRescan = false
        value.scanState.purpose = nil
        value.scanState.lastScannedAt = lastScannedAt ?? now.addingTimeInterval(-3_600)
        return value
    }

    private func receipt(for snapshot: LibrarySnapshot, source: String? = nil) -> LibraryVerificationReceipt {
        LibraryVerificationReceipt(token: Data("token".utf8),
                                   analysisFingerprint: snapshot.settings.analysisFingerprint,
                                   sourceAlbumIdentifier: source,
                                   lastScannedAt: snapshot.scanState.lastScannedAt!,
                                   recordCount: snapshot.assets.count)
    }

    private func decide(
        _ snapshot: LibrarySnapshot,
        receipt: LibraryVerificationReceipt?,
        source: String? = nil,
        limited: Bool = false,
        force: Bool = false,
        at date: Date? = nil,
        _ check: PhotoLibraryChangeCheck = .changes(PhotoLibraryChangeSummary())
    ) -> LibraryVerificationPolicy.Decision {
        LibraryVerificationPolicy.decide(receipt: receipt, snapshot: snapshot, sourceAlbumIdentifier: source,
                                         isLimitedAccess: limited, forceFullAnalysis: force,
                                         now: date ?? now, check: check)
    }

    func testUnchangedLibrarySkipsThePass() {
        let snapshot = completedSnapshot()
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot)), .skip)
    }

    func testNewPhotoTakenWhileClosedMakesAPass() {
        let snapshot = completedSnapshot()
        var summary = PhotoLibraryChangeSummary()
        summary.insertedAssets = 1
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(summary)), .verify("inserted"))
    }

    func testPhotoDeletedInPhotosMakesAPass() {
        let snapshot = completedSnapshot()
        var summary = PhotoLibraryChangeSummary()
        summary.deletedAssets = 1
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(summary)), .verify("deleted"))
    }

    func testExpiredTokenMakesAFullPass() {
        let snapshot = completedSnapshot()
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .unavailable), .verify("no-history"))
        XCTAssertEqual(decide(snapshot, receipt: nil), .verify("no-receipt"))
    }

    func testDetectorSettingsChangeMakesAPass() {
        let snapshot = completedSnapshot()
        var old = receipt(for: snapshot)
        old.analysisFingerprint = "an-older-detector"
        XCTAssertEqual(decide(snapshot, receipt: old), .verify("settings"))
        // A full rescan request always passes.
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), force: true), .verify("full-rescan"))
        var pending = snapshot
        pending.scanState.requiresFullRescan = true
        XCTAssertEqual(decide(pending, receipt: receipt(for: snapshot)), .verify("no-completed-pass"))
    }

    func testUnfinishedPassOrOtherSnapshotMakesAPass() {
        var stopped = completedSnapshot()
        stopped.scanState.phase = .cancelled
        XCTAssertEqual(decide(stopped, receipt: receipt(for: completedSnapshot())), .verify("no-completed-pass"))
        let snapshot = completedSnapshot()
        var other = receipt(for: snapshot)
        other.recordCount += 1
        XCTAssertEqual(decide(snapshot, receipt: other), .verify("other-snapshot"))
        var older = receipt(for: snapshot)
        older.lastScannedAt = older.lastScannedAt.addingTimeInterval(-60)
        XCTAssertEqual(decide(snapshot, receipt: older), .verify("other-snapshot"))
        // The snapshot file keeps whole seconds; the receipt keeps more.
        var precise = receipt(for: snapshot)
        precise.lastScannedAt = precise.lastScannedAt.addingTimeInterval(0.4)
        XCTAssertEqual(decide(snapshot, receipt: precise), .skip)
    }

    func testLimitedAccessAndDailyPassStillPass() {
        let snapshot = completedSnapshot()
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), limited: true), .verify("limited-access"))
        let dayOld = completedSnapshot(lastScannedAt: now.addingTimeInterval(-LibraryVerificationPolicy.maximumAge - 1))
        XCTAssertEqual(decide(dayOld, receipt: receipt(for: dayOld)), .verify("daily"))
    }

    func testAlbumScopedSourceWatchesAlbumChanges() {
        let snapshot = completedSnapshot()
        var summary = PhotoLibraryChangeSummary()
        summary.collectionsChanged = true
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(summary)), .skip)
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot, source: "album"), source: "album",
                              .changes(summary)), .verify("source-album"))
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot, source: "album")), .verify("source"))
    }

    func testUpdatesThatChangeNoStoredFactAreSkipped() {
        let snapshot = completedSnapshot()
        let stored = snapshot.assets[2]
        var summary = PhotoLibraryChangeSummary()
        // Photos' own analysis touched the photo: same facts (sub-second
        // modification dates are stored in whole seconds).
        summary.updatedAssets = ["photo-2": LibraryAssetFacts(
            creationDate: stored.creationDate,
            modificationDate: stored.sourceModificationDate!.addingTimeInterval(0.3),
            isFavorite: false, isScreenshot: false, burstIdentifier: nil),
                                 // A video the scan never stored.
                                 "video-1": nil]
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(summary)), .skip)

        var favorite = summary
        favorite.updatedAssets["photo-2"] = LibraryAssetFacts(
            creationDate: stored.creationDate, modificationDate: stored.sourceModificationDate,
            isFavorite: true, isScreenshot: false, burstIdentifier: nil)
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(favorite)), .verify("updated"))

        var edited = summary
        edited.updatedAssets["photo-2"] = LibraryAssetFacts(
            creationDate: stored.creationDate, modificationDate: now,
            isFavorite: false, isScreenshot: false, burstIdentifier: nil)
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(edited)), .verify("updated"))

        var unknown = PhotoLibraryChangeSummary()
        unknown.updatedAssets = ["not-stored": LibraryAssetFacts(
            creationDate: nil, modificationDate: nil, isFavorite: false, isScreenshot: false, burstIdentifier: nil)]
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(unknown)), .verify("updated-unknown"))

        var gone = PhotoLibraryChangeSummary()
        gone.updatedAssets = ["photo-1": nil]
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(gone)), .verify("updated-unreadable"))

        var many = PhotoLibraryChangeSummary()
        many.isTruncated = true
        XCTAssertEqual(decide(snapshot, receipt: receipt(for: snapshot), .changes(many)), .verify("many-updates"))
    }

    func testReceiptAndRetryDateSurviveInTheirFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("verification-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LibraryVerificationStore(url: url)
        XCTAssertNil(store.receipt)
        let value = receipt(for: completedSnapshot())
        store.saveReceipt(value)
        store.noteAlbumTraitRetry(at: now)
        let reopened = LibraryVerificationStore(url: url)
        XCTAssertEqual(reopened.receipt, value)
        XCTAssertEqual(reopened.albumTraitRetryAt, now)
    }

    // MARK: - Retry of failed and iCloud-only photos

    func testFailedAndTraitlessPhotosAreRetriedOnceADay() {
        XCTAssertFalse(ScanRetryPolicy.retriesFailedPhoto(lastAttempt: now.addingTimeInterval(-3_600), now: now))
        XCTAssertTrue(ScanRetryPolicy.retriesFailedPhoto(lastAttempt: now.addingTimeInterval(-86_400), now: now))
        // A clock moved backwards does not freeze the retry.
        XCTAssertTrue(ScanRetryPolicy.retriesFailedPhoto(lastAttempt: now.addingTimeInterval(60), now: now))
        XCTAssertTrue(ScanRetryPolicy.retriesMissingAlbumTraits(lastRetry: nil, now: now))
        XCTAssertFalse(ScanRetryPolicy.retriesMissingAlbumTraits(lastRetry: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(ScanRetryPolicy.retriesMissingAlbumTraits(lastRetry: now.addingTimeInterval(-86_401), now: now))
    }

    // MARK: - Widget authority sync: reuse while nothing changed

    func testSyncIsReusedOnlyForTheSameInputsAndForAWhile() {
        var gate = ReuseGate<String, String>(reuseSeconds: 600)
        XCTAssertNil(gate.reusable(for: "inputs-1", uptime: 10))
        gate.record("revision-1", for: "inputs-1", uptime: 10)
        // The burst after launch: same inputs, same answer, no work.
        XCTAssertEqual(gate.reusable(for: "inputs-1", uptime: 11), "revision-1")
        XCTAssertEqual(gate.reusable(for: "inputs-1", uptime: 609), "revision-1")
        // Changed inputs, an old result, or a forced forget run it again.
        XCTAssertNil(gate.reusable(for: "inputs-2", uptime: 11))
        XCTAssertNil(gate.reusable(for: "inputs-1", uptime: 611))
        gate.forget()
        XCTAssertNil(gate.reusable(for: "inputs-1", uptime: 12))
        // A sync of another value (no key) never reuses and replaces the last.
        gate.record("revision-2", for: "inputs-1", uptime: 20)
        XCTAssertNil(gate.reusable(for: nil, uptime: 21))
        gate.record("revision-3", for: nil, uptime: 21)
        XCTAssertNil(gate.reusable(for: "inputs-1", uptime: 22))
    }

    // MARK: - No publication when a pass changes nothing

    func testMergingKnownRecordsChangesNothing() {
        var assets = (0..<4).map { record("photo-\($0)") }
        assets[1].liked = true
        assets[1].shownCount = 3
        var index = Dictionary(uniqueKeysWithValues: assets.enumerated().map { ($1.localIdentifier, $0) })
        let before = assets
        // The scanner hands back what it read; user state comes from the app.
        var reread = assets.map { value -> AssetRecord in
            var copy = value
            copy.liked = false
            copy.shownCount = 0
            return copy
        }
        XCTAssertFalse(ScanProgressMerge.merge(reread, into: &assets, index: &index, likes: [:]))
        XCTAssertEqual(assets, before)

        reread[2].isFavorite = true
        XCTAssertTrue(ScanProgressMerge.merge(reread, into: &assets, index: &index, likes: [:]))
        XCTAssertTrue(assets[2].isFavorite)
        XCTAssertTrue(assets[1].liked, "user state is kept")

        XCTAssertTrue(ScanProgressMerge.merge([record("photo-new")], into: &assets, index: &index, likes: [:]))
        XCTAssertEqual(assets.count, 5)
        XCTAssertEqual(index["photo-new"], 4)
    }

    func testSavingTheSameSnapshotWritesOnce() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try LibraryStore(snapshotURL: url)
        let snapshot = completedSnapshot()
        let first = try await store.save(snapshot)
        let second = try await store.save(snapshot)
        XCTAssertTrue(first)
        XCTAssertFalse(second)
        var changed = snapshot
        changed.assets[0].isFavorite = true
        let third = try await store.save(changed)
        XCTAssertTrue(third)
        let loaded = try await store.load()
        XCTAssertTrue(loaded.assets[0].isFavorite)
    }

    /// 11/20: the app stores a posture summary of its filtered cat
    /// candidates. Loading that file must not rewrite it, and the
    /// background reader never writes at all.
    func testPlainLoadAndBackgroundReadDoNotRewrite() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var snapshot = completedSnapshot()
        snapshot.scanState.postureSummary = PostureScanSummary(records: [])
        try await LibraryStore(snapshotURL: url).save(snapshot)
        let written = try Data(contentsOf: url)
        _ = try await LibraryStore(snapshotURL: url).load()
        XCTAssertEqual(try Data(contentsOf: url), written, "a plain load does not rewrite the snapshot")
        _ = try await LibraryStore(snapshotURL: url).read()
        XCTAssertEqual(try Data(contentsOf: url), written, "a background read never writes")
    }

    // MARK: - 写真 tab: a spinner after 「〇枚」, only for real work

    @MainActor
    func testSpinnerShowsOnlyAfterASecondOfChecking() async throws {
        let activity = ScanActivity()
        activity.passStarted()
        activity.passEnded()  // a pass that ends at once shows nothing
        try await Task.sleep(for: .milliseconds(1_300))
        XCTAssertFalse(activity.isChecking)
        activity.passStarted()
        try await Task.sleep(for: .milliseconds(1_300))
        XCTAssertTrue(activity.isChecking)
        activity.passEnded()
        XCTAssertFalse(activity.isChecking)
    }

    // MARK: - Cats per photo, built once

    func testConfirmationIndexAnswersLikeTheLedger() {
        let cats = [UUID(), UUID(), UUID()]
        let photos = (0..<60).map { "p\($0)" }
        var memberships: [CatAssetProfileMembership] = []
        for (offset, photo) in photos.enumerated() {
            switch offset % 7 {
            case 0: memberships.append(.init(assetLocalIdentifier: photo, profileID: cats[offset % 3], decision: .included))
            case 1: memberships.append(.init(assetLocalIdentifier: photo, profileID: cats[offset % 3], decision: .excluded))
            case 2:
                // Two decisions for one pair: the first one counts.
                memberships.append(.init(assetLocalIdentifier: photo, profileID: cats[0], decision: .excluded))
                memberships.append(.init(assetLocalIdentifier: photo, profileID: cats[0], decision: .included))
            case 3: memberships.append(.init(assetLocalIdentifier: photo, profileID: cats[1], decision: .unknown))
            default: break
            }
        }
        let profiles = cats.enumerated().map { offset, id in
            CatProfile(id: id, displayName: "猫\(offset)",
                       photoAlbumLink: offset == 2 ? nil : CatProfilePhotoAlbumLink(
                           localIdentifier: "album-\(offset)",
                           lastKnownAssetLocalIdentifiers: photos.enumerated()
                               .filter { $0.offset % (offset + 2) == 0 }.map(\.element)))
        }
        let state = CatHouseholdIdentityState(
            mode: .profiled, profiles: profiles, memberships: memberships,
            globalExcludedAssets: [ExcludedCatAsset(localIdentifier: "p10", excludedAt: now),
                                   ExcludedCatAsset(localIdentifier: "p21", excludedAt: now)],
            legacyUnscoped: nil)
        let index = CatProfileConfirmationIndex(state)
        for photo in photos + ["not-a-photo"] {
            XCTAssertEqual(index.confirmedProfileIDs(for: photo), state.confirmedProfileIDs(for: photo), photo)
        }
    }
}
