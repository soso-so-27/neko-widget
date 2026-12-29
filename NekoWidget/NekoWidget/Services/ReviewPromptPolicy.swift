import Foundation

/// When the App Store review prompt may be asked for (11/10). The monthly
/// book's last page asks once, but only Plus reaches it. Free users get one
/// more moment: the first cat photo opened in a launch, once the widget is set
/// up and the app has been used on 3 different days. Apple's own prompt, no
/// text of ours; Apple still decides whether it shows. Asked once from here, ever.
/// 12/25: a day the cloudy window was cleared in the Widget is a used day too.
/// 12/29: with or without a Widget (the app is enough on its own), and the
/// first photo of each day has the chance, not only the first of a launch:
/// the app stays alive for days behind a Widget, so that was close to never.
enum ReviewPromptPolicy {
    /// Up to `requiredDays` 西暦 days ("2026-11-10") the app became active on.
    static let usedDaysKey = "review.usedDays.v1"
    static let askedAfterPhotoKey = "review.requestedAfterPhoto.v1"
    /// AlbumPrototypeView's @AppStorage key: one prompt is enough.
    static let askedAfterMonthlyBookKey = "review.requestedAfterMonthlyBook.v1"
    static let requiredDays = 3

    static func dayKey(_ date: Date, calendar: Calendar = .nekoGregorian) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04ld-%02ld-%02ld", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The kept days with `day` added; nil when nothing changes (no write).
    /// Only the first `requiredDays` are kept: that is all the rule needs.
    static func adding(_ day: String, to days: [String]) -> [String]? {
        guard !days.contains(day), days.count < requiredDays else { return nil }
        return days + [day]
    }

    /// 12/25: the days the app became active on, with the days a cloudy
    /// window was cleared in the Widget. That tap does not open the app, so
    /// someone who meets their cat on the Home Screen every day never reached
    /// 3 days. The same day counts once (`mayAskAfterPhoto` counts a set).
    static func usedDays(_ days: [String], clearedAt times: [Date],
                         calendar: Calendar = .nekoGregorian) -> [String] {
        days + times.map { dayKey($0, calendar: calendar) }
    }

    static func mayAskAfterPhoto(usedDays: [String], onboardingDone: Bool,
                                 askedAfterPhoto: Bool, askedAfterMonthlyBook: Bool,
                                 askedThisSession: Bool) -> Bool {
        onboardingDone && Set(usedDays).count >= requiredDays
            && !askedAfterPhoto && !askedAfterMonthlyBook && !askedThisSession
    }

    // MARK: UserDefaults (on becoming active and once at the prompt; never while scrolling)

    static func noteActive(now: Date = Date(), defaults: UserDefaults = .standard) {
        let days = defaults.stringArray(forKey: usedDaysKey) ?? []
        guard let next = adding(dayKey(now), to: days) else { return }
        defaults.set(next, forKey: usedDaysKey)
    }
}
