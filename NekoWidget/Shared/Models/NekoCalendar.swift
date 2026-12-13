import Foundation

extension Calendar {
    /// 西暦 in the iPhone's time zone. Stored days and every year/month number
    /// the app counts or shows use it, so an iPhone set to 和暦 or 仏暦 still
    /// saves 2026-11-09 and shows 「2026年」, never 「8年」. Relative checks
    /// (today, same day, adding days) may keep using the iPhone's calendar.
    static var nekoGregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.locale = Locale(identifier: "ja_JP")
        return calendar
    }

    /// 西暦 in `other`'s time zone, whatever calendar `other` is.
    static func nekoGregorian(in other: Calendar) -> Calendar {
        var calendar = nekoGregorian
        calendar.timeZone = other.timeZone
        return calendar
    }
}

/// The app's chosen language and the user's regional formats are separate inputs.
enum NekoDisplayLocale {
    static var usesEnglish: Bool {
        Bundle.main.localizations.contains("en") && Bundle.main.preferredLocalizations.first == "en"
    }

    static var inUS: Bool { Locale.current.region?.identifier == "US" }
    static var inJapan: Bool { Locale.current.region?.identifier == "JP" }

    static func monthName(_ month: Int) -> String {
        guard usesEnglish, (1...12).contains(month) else { return String(month) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        return calendar.shortMonthSymbols[month - 1]
    }

    static func englishDay(month: Int, day: Int, year: Int? = nil) -> String {
        let monthDay = "\(monthName(month)) \(day)"
        return year.map { "\(monthDay), \($0)" } ?? monthDay
    }

    static func photoCount(_ number: String) -> String {
        if usesEnglish { return number == "1" ? "1 photo" : "\(number) photos" }
        return String(format: NSLocalizedString("%@枚", comment: ""), number)
    }

    static func monthCount(_ months: Int) -> String {
        if usesEnglish && months == 1 { return "1 month" }
        return String(format: NSLocalizedString("%@か月", comment: ""), String(months))
    }

    /// Japanese count templates supply their own counter after the number.
    static func photoQuantityArgument(_ number: String) -> String {
        usesEnglish ? photoCount(number) : number
    }

    static var dateLocale: Locale {
        usesEnglish ? .autoupdatingCurrent : Locale(identifier: "ja_JP")
    }

    static func includesJapaneseCatDay(english: Bool = usesEnglish, region: Locale.Region? = Locale.current.region) -> Bool {
        !english || region?.identifier == "JP"
    }
}

extension Date {
    /// The day as exports print it (PDFs, sheets): 「2026/11/09」, 西暦 and
    /// the original numeric format for Japanese.
    func nekoExportText(time: Date.FormatStyle.TimeStyle = .omitted,
                        english: Bool = NekoDisplayLocale.usesEnglish, timeZone: TimeZone = .current, usFormat: Bool = NekoDisplayLocale.inUS) -> String {
        if english {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = usFormat ? "MM/dd/yyyy" : "dd MMM yyyy"
            let day = formatter.string(from: self)
            guard time != .omitted else { return day }
            let clock = formatted(Date.FormatStyle(date: .omitted, time: time, locale: Locale(identifier: "en_US"),
                                                   calendar: .nekoGregorian, timeZone: timeZone))
            return day + " " + clock
        }
        return formatted(Date.FormatStyle(date: .numeric, time: time, locale: NekoDisplayLocale.dateLocale,
                                   calendar: .nekoGregorian, timeZone: timeZone))
    }
}
