import Foundation

/// 12/25: what the app does with the age range Apple shares where a law has an
/// app check it (Texas since 2026-06-04, California from 2027-01-01; Apple's
/// "Age assurance frameworks and updates"). Elsewhere nothing is asked, and on
/// an iPhone in Japan nothing is shown. The range stays in memory: it is not
/// written to this iPhone and it is not sent anywhere.
enum AgeAssurancePolicy {
    /// The privacy policy's 「13歳以上」.
    static let minimumAge = 13
    /// Apple's categories in those regions: under 13, 13–15, 16–17, 18 and over.
    static let ageGates = [13, 16, 18]
    /// After an answer that leaves the app open, the next question waits this
    /// long, so a person who shares by choice is not asked at every launch.
    static let clearedInterval: TimeInterval = 30 * 24 * 60 * 60
    /// Only the date of that answer. No age and no range.
    static let clearedAtKey = "ageAssurance.clearedAt.v1"

    enum Answer: Equatable {
        case range(lowerBound: Int?, upperBound: Int?)
        case declined
    }

    enum Verdict: Equatable { case open, underMinimumAge }

    static func verdict(for answer: Answer) -> Verdict {
        guard case let .range(lowerBound, upperBound) = answer, let upperBound else { return .open }
        // Apple's sandbox gives an inclusive upper bound (12 for under 13); its
        // reference describes the gate above (13). Either way the whole range
        // is below 13. A range that reaches 13 or over leaves the app open.
        if upperBound < minimumAge { return .underMinimumAge }
        return lowerBound == nil && upperBound == minimumAge ? .underMinimumAge : .open
    }

    /// `clearedAt`: the last time an answer left the app open, if any.
    static func asksNow(clearedAt: Date?, now: Date = Date()) -> Bool {
        guard let clearedAt else { return true }
        return clearedAt > now || now.timeIntervalSince(clearedAt) >= clearedInterval
    }
}

#if os(iOS)
import SwiftUI
import UIKit
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

/// Asks once the app is in front, and covers it while the answer is under 13.
/// Its own window, like the update notice: sheets and tabs do not matter.
/// Nothing on this iPhone is deleted; the cover goes when the answer changes.
@MainActor
final class AgeAssurancePresenter {
    static let shared = AgeAssurancePresenter()

    private enum Outcome {
        /// An iOS before 26.2, or a place whose law does not ask for this.
        case notRequired
        case answered(AgeAssurancePolicy.Answer)
        /// No answer this time (no Apple Account, no network, no screen yet).
        case failed
    }

    private var observer: NSObjectProtocol?
    private var windows: [UIWindow] = []
    private var isAsking = false
    /// This launch has its answer; it is not asked again until the next one.
    private var isSettled = false
    private var isCovered = false
    private var retriesLeft = 5
    private let defaults = UserDefaults.standard

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in await AgeAssurancePresenter.shared.sceneDidActivate() }
        }
    }

    private func sceneDidActivate() async {
        if isCovered { cover(); return }
        guard !isSettled, AgeAssurancePolicy.asksNow(
            clearedAt: defaults.object(forKey: AgeAssurancePolicy.clearedAtKey) as? Date) else { return }
        await ask()
    }

    private func ask() async {
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        switch await request() {
        case .notRequired:
            isSettled = true
            uncover()
        case let .answered(answer):
            isSettled = true
            if AgeAssurancePolicy.verdict(for: answer) == .underMinimumAge {
                defaults.removeObject(forKey: AgeAssurancePolicy.clearedAtKey)
                isCovered = true
                cover()
            } else {
                defaults.set(Date(), forKey: AgeAssurancePolicy.clearedAtKey)
                uncover()
            }
        case .failed:
            // Asked again when the app next comes to the front, and a few
            // times a minute apart while it stays there. A cover that is
            // already up stays until an answer says otherwise.
            guard retriesLeft > 0 else { break }
            retriesLeft -= 1
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !AgeAssurancePresenter.shared.isSettled else { return }
                await AgeAssurancePresenter.shared.ask()
            }
        }
    }

    private func request() async -> Outcome {
#if canImport(DeclaredAgeRange)
        guard #available(iOS 26.2, *) else { return .notRequired }
        do {
            guard try await AgeRangeService.shared.isEligibleForAgeFeatures else { return .notRequired }
            var front = Self.anchor()
            if front == nil {
                // The first screen may not be up yet at launch.
                try? await Task.sleep(nanoseconds: 500_000_000)
                front = Self.anchor()
            }
            guard let anchor = front else { return .failed }
            let gates = AgeAssurancePolicy.ageGates
            let response = try await AgeRangeService.shared.requestAgeRange(
                ageGates: gates[0], gates[1], gates[2], in: anchor)
            if case let .sharing(range) = response {
                return .answered(.range(lowerBound: range.lowerBound, upperBound: range.upperBound))
            }
            return .answered(.declined)
        } catch {
            return .failed
        }
#else
        return .notRequired
#endif
    }

    /// The screen in front, for Apple's own sheet where it shows one.
    private static func anchor() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let window = scene?.windows.first(where: { $0.isKeyWindow })
            ?? scene?.windows.first(where: { $0.windowLevel == .normal && !$0.isHidden })
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    private func cover() {
        windows.removeAll { $0.windowScene == nil || $0.windowScene?.activationState == .unattached }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            where scene.activationState == .foregroundActive {
            guard !windows.contains(where: { $0.windowScene === scene }) else { continue }
            let window = UIWindow(windowScene: scene)
            // Above the update notice (.alert + 1): nothing else is reachable.
            window.windowLevel = .alert + 2
            // The owner's 外観 choice, as the app's own window has it.
            window.overrideUserInterfaceStyle = scene.windows
                .first(where: { $0.windowLevel == .normal })?.overrideUserInterfaceStyle ?? .unspecified
            window.rootViewController = UIHostingController(rootView: AgeNoticeView(onCheckAgain: {
                await AgeAssurancePresenter.shared.ask()
            }))
            window.makeKeyAndVisible()
            windows.append(window)
        }
    }

    private func uncover() {
        isCovered = false
        for window in windows {
            window.isHidden = true
            window.windowScene?.windows.first { $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
        }
        windows.removeAll()
    }
}

struct AgeNoticeView: View {
    var onCheckAgain: (() async -> Void)? = nil
    @State private var isChecking = false

    var body: some View {
        // Centered while it fits; scrolls at the largest text sizes.
        GeometryReader { proxy in
            ScrollView {
                notice
                    .padding(32)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var notice: some View {
        VStack(spacing: 16) {
            Text("ねこのまどは13歳以上の方向けです")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("age-notice-title")
            Text("このiPhoneのApple Accountの年齢の区分が13歳未満のため、お使いいただけません。")
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("age-notice-reason")
            Text("年齢の区分が変わったときは、下のボタンでもう一度確認できます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let onCheckAgain {
                Button("もう一度確認する") {
                    guard !isChecking else { return }
                    isChecking = true
                    Task {
                        await onCheckAgain()
                        isChecking = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isChecking)
                .padding(.top, 8)
                .accessibilityIdentifier("age-notice-check-again")
            }
        }
    }
}
#endif
