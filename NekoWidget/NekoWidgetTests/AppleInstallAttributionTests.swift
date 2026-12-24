import StoreKitTest
import XCTest
@testable import NekoWidget

final class AppleInstallAttributionTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let name = "InstallTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    @MainActor
    func testRegistersAnInstallWithNoBehaviorValue() async throws {
        let session = SKAdTestSession()
        let winner = try XCTUnwrap(SKAdTestPostback(
            version: .version3_0, adNetworkIdentifier: "test000001.skadnetwork",
            adCampaignIdentifier: 1, appStoreItemIdentifier: 123456789,
            sourceAppStoreItemIdentifier: 987654321, conversionValue: 0,
            fidelityType: 1, isRedownload: false, didWin: true,
            postbackURL: "https://example.invalid/postback"
        ))
        try session.setPostbacks([winner])
        XCTAssertFalse(try XCTUnwrap(session.postbacks.first).isRegistered)
        let defaults = try isolatedDefaults()
        let registration = AppleInstallAttribution()
        let attempt = try XCTUnwrap(registration.startIfNeeded(defaults: defaults, firstOpen: true))
        await attempt.value
        // Inspect locally. Do not flush test postbacks to an external server.
        let registered = try XCTUnwrap(session.postbacks.first)
        XCTAssertTrue(registered.isRegistered)
        XCTAssertEqual(registered.conversionValue, 0)
        XCTAssertNil(registration.startIfNeeded(defaults: defaults, firstOpen: false) {
            XCTFail("Successful registration must not repeat")
        })
    }

    @MainActor
    func testUpgradeMarkersExcludeEarlierInstallsEvenWithoutAnalyticsConsent() async throws {
        let defaults = try isolatedDefaults()
        let registration = AppleInstallAttribution()
        XCTAssertTrue(ProductionAppRootView.isFirstOpen(defaults))
        for key in [OnboardingPresentationPersistence.completedVersionKey,
                    OnboardingPresentationPersistence.resumePageIndexKey] {
            defaults.set(1, forKey: key)
            XCTAssertFalse(ProductionAppRootView.isFirstOpen(defaults))
            defaults.removeObject(forKey: key)
        }
        ReviewPromptPolicy.noteActive(defaults: defaults)
        XCTAssertFalse(ProductionAppRootView.isFirstOpen(defaults))
        let attempt = registration.startIfNeeded(
            defaults: defaults, firstOpen: ProductionAppRootView.isFirstOpen(defaults)
        ) { XCTFail("An existing install must not register") }
        await attempt?.value
        XCTAssertNil(attempt)
    }

    @MainActor
    func testExistingInstallDoesNotStartAndNewInstallDoesNotRepeat() async throws {
        let defaults = try isolatedDefaults()
        let registration = AppleInstallAttribution()
        var calls = 0
        XCTAssertNil(registration.startIfNeeded(defaults: defaults, firstOpen: false) { calls += 1 })
        let first = try XCTUnwrap(registration.startIfNeeded(defaults: defaults, firstOpen: true) { calls += 1 })
        XCTAssertNil(registration.startIfNeeded(defaults: defaults, firstOpen: true) { calls += 1 })
        await first.value
        XCTAssertNil(AppleInstallAttribution().startIfNeeded(defaults: defaults, firstOpen: true) { calls += 1 })
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testRetryAfterRelaunchOnlyUntilSuccessOrAttemptLimit() async throws {
        struct Unavailable: Error {}
        for succeeds in [true, false] {
            let defaults = try isolatedDefaults()
            var calls = 0
            for index in 0..<6 {
                let attempt = AppleInstallAttribution().startIfNeeded(defaults: defaults, firstOpen: index == 0) {
                    calls += 1
                    if !succeeds || calls == 1 { throw Unavailable() }
                }
                await attempt?.value
            }
            XCTAssertEqual(calls, succeeds ? 2 : 3)
        }
    }
}
