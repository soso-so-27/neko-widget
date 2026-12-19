import Foundation

extension Calendar {
    /// 西暦 in the iPhone's time zone. Stored days and every year/month number
    /// the app counts or shows use it, so an iPhone set to 和暦 or 仏暦 still
    /// saves 2026-11-09 and shows 「2026年」, never 「8年」. Relative checks
    /// (today, same day, adding days) may keep using the iPhone's calendar.
    static var nekoGregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.locale = Locale.autoupdatingCurrent
        calendar.firstWeekday = Calendar.current.firstWeekday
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
        guard usesEnglish || NekoOutput.english else { return String(month) }
        return englishMonthName(month)
    }

    private static func englishMonthName(_ month: Int) -> String {
        guard (1...12).contains(month) else { return String(month) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        return calendar.shortMonthSymbols[month - 1]
    }

    static func englishDay(month: Int, day: Int, year: Int? = nil) -> String {
        let monthDay = "\(monthName(month)) \(day)"
        return year.map { "\(monthDay), \($0)" } ?? monthDay
    }

    /// Keep date-only records in their original day, even when the document is created abroad.
    static func englishRecordDay(year: Int, month: Int, day: Int, usFormat: Bool = NekoDisplayLocale.inUS) -> String {
        let name = englishMonthName(month)
        if usFormat { return "\(name) \(day), \(year)" }
        let paddedDay = (1...9).contains(day) ? "0\(day)" : String(day)
        return "\(paddedDay) \(name) \(year)"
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

    // The language of the UI never changes which local holiday appears.
    static func includesJapaneseCatDay(region: Locale.Region? = Locale.current.region) -> Bool {
        region?.identifier == "JP"
    }
    static func includesUSCatDay(region: Locale.Region? = Locale.current.region) -> Bool {
        region?.identifier == "US"
    }
}

/// Only generated labels go through this lookup. Never pass a name or free text.
enum NekoOutput {
    static func localized(_ key: String, language: String, comment: String) -> String {
        guard ["ja", "en"].contains(language),
              let path = Bundle.main.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return NSLocalizedString(key, comment: comment) }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
    static func invitation(_ key: String, comment: String) -> String {
        localized(key, language: UserDefaults.standard.string(forKey: "invite.language") ?? "auto", comment: comment)
    }
    @TaskLocal static var language = "auto"
    @TaskLocal static var weight = "auto"
    @TaskLocal static var temperature = "auto"
    static var english: Bool { language == "auto" ? NekoDisplayLocale.usesEnglish : language == "en" }
    static func label(_ key: String, comment: String) -> String {
        localized(key, language: language, comment: comment)
    }
    @MainActor static func makeReport(_ work: @MainActor () async -> Void) async {
        let defaults = UserDefaults.standard
        await $language.withValue(defaults.string(forKey: "report.language") ?? "auto") {
            await $weight.withValue(defaults.string(forKey: "report.weight") ?? "auto") {
                await $temperature.withValue(defaults.string(forKey: "report.temperature") ?? "auto") {
                    await work()
                }
            }
        }
    }
    static func report<T>(_ work: () throws -> T) rethrows -> T {
        let defaults = UserDefaults.standard
        return try $language.withValue(defaults.string(forKey: "report.language") ?? "auto") {
            try $weight.withValue(defaults.string(forKey: "report.weight") ?? "auto") {
                try $temperature.withValue(defaults.string(forKey: "report.temperature") ?? "auto", operation: work)
            }
        }
    }
}

extension Date {
    /// Unambiguous Gregorian day in the selected document language.
    func nekoExportText(time: Date.FormatStyle.TimeStyle = .omitted,
                        english: Bool = NekoOutput.english, timeZone: TimeZone = .current, usFormat: Bool = NekoDisplayLocale.inUS) -> String {
        let parts = Calendar.nekoGregorian.dateComponents(in: timeZone, from: self)
        let day = english
            ? NekoDisplayLocale.englishRecordDay(year: parts.year ?? 0, month: parts.month ?? 0,
                                                 day: parts.day ?? 0, usFormat: usFormat)
            : "\(parts.year ?? 0)年\(parts.month ?? 0)月\(parts.day ?? 0)日"
        guard time != .omitted else { return day }
        return day + " " + formatted(Date.FormatStyle(date: .omitted, time: time, locale: .autoupdatingCurrent,
                                                       calendar: .nekoGregorian, timeZone: timeZone))
    }
}
