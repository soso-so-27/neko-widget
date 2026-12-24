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
        // Apple requires a physical iOS device for SKAdTestSession.
        // https://developer.apple.com/documentation/storekittest/testing-and-validating-ad-impression-signatures-and-postbacks-for-skadnetwork
#if targetEnvironment(simulator)
        try XCTSkipIf(true, "SKAdNetwork postback registration needs a physical iPhone")
#endif
        let session = SKAdTestSession()
        let winner = try XCTUnwrap(SKAdTestPostback(
            version: .version3_0, adNetworkIdentifier: "v9wttpbfk9.skadnetwork",
            adCampaignIdentifier: 1, appStoreItemIdentifier: 6801962436,
            sourceAppStoreItemIdentifier: 0, conversionValue: 0,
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
        XCTAssertNil(registration.startIfNeeded(defaults: defaults, firstOpen: false) { _ in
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
        ) { _ in XCTFail("An existing install must not register") }
        await attempt?.value
        XCTAssertNil(attempt)
    }

    @MainActor
    func testExistingInstallDoesNotStartAndNewInstallDoesNotRepeat() async throws {
        let defaults = try isolatedDefaults()
        let registration = AppleInstallAttribution()
        var values: [Int] = []
        let record: @MainActor (Int) async throws -> Void = { values.append($0) }
        XCTAssertNil(registration.startIfNeeded(defaults: defaults, firstOpen: false, register: record))
        let first = try XCTUnwrap(registration.startIfNeeded(defaults: defaults, firstOpen: true, register: record))
        XCTAssertNil(registration.startIfNeeded(defaults: defaults, firstOpen: true, register: record))
        await first.value
        XCTAssertNil(AppleInstallAttribution().startIfNeeded(defaults: defaults, firstOpen: true, register: record))
        XCTAssertEqual(values, [0])
    }

    @MainActor
    func testRetryAfterRelaunchOnlyUntilSuccessOrAttemptLimit() async throws {
        struct Unavailable: Error {}
        for succeeds in [true, false] {
            let defaults = try isolatedDefaults()
            var calls = 0
            for index in 0..<6 {
                let attempt = AppleInstallAttribution().startIfNeeded(defaults: defaults, firstOpen: index == 0) { value in
                    XCTAssertEqual(value, 0)
                    calls += 1
                    if !succeeds || calls == 1 { throw Unavailable() }
                }
                await attempt?.value
            }
            XCTAssertEqual(calls, succeeds ? 2 : 3)
        }
    }
}
