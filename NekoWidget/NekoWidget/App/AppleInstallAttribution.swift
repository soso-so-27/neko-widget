import Foundation
import StoreKit

/// One install signal. No user, purchase, or app activity is encoded in the value.
/// StoreKit decides whether an eligible ad exists and handles the postback.
@MainActor
final class AppleInstallAttribution {
    static let shared = AppleInstallAttribution()
    private static let attemptsKey = "installAttribution.attempts.v1"
    private static let maxAttempts = 3
    private var inFlight = false

    // Record the attempt before yielding. The first-open markers will already
    // exist on the next activation, including after an interrupted first call.
    @discardableResult
    func startIfNeeded(
        defaults: UserDefaults,
        firstOpen: Bool,
        register: @escaping @MainActor (Int) async throws -> Void = { value in
            try await SKAdNetwork.updatePostbackConversionValue(value)
        }
    ) -> Task<Void, Never>? {
        let attempts = defaults.integer(forKey: Self.attemptsKey)
        guard !inFlight, attempts >= 0, attempts < Self.maxAttempts,
              firstOpen || attempts > 0 else { return nil }

        inFlight = true
        defaults.set(attempts + 1, forKey: Self.attemptsKey)
        return Task { @MainActor in
            defer { inFlight = false }
            do {
                try await register(0)
                // A negative sentinel closes this installation even if onboarding resets.
                defaults.set(-1, forKey: Self.attemptsKey)
            } catch {
                // A later foreground activation may retry. Never block startup,
                // start a timer, or send error details to an analytics service.
            }
        }
    }
}
