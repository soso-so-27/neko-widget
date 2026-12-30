import Foundation

/// Shared by the app and Widget. Distribution intent, not receipt environment,
/// controls internal-only UI; public TestFlight and App Review use sandbox too.
enum InternalBuildPresentationAvailability {
    static var isAvailable: Bool {
#if DEBUG
        !CommandLine.arguments.contains("--review-public-presentation")
#elseif INTERNAL_PRESENTATION
        (Bundle.main.object(forInfoDictionaryKey: "SharingReleaseMode") as? String) == "media-staging"
#else
        false
#endif
    }
}

/// The 1.0 shape, read by the app and the Widget alike: 写真・まど・アルバム・
/// ツール, the album of works that arrive, 旅立った日, 公式のまど. Internal
/// builds show it always (no switch). The explicit public production mode
/// enables the same 1.0 shape without enabling internal tools. What is not
/// part of 1.0 (the photobook check, test tools) stays behind
/// InternalBuildPresentationAvailability.
enum Version1 {
    static var isOn: Bool {
        InternalBuildPresentationAvailability.isAvailable
            || (Bundle.main.object(forInfoDictionaryKey: "SharingReleaseMode") as? String) == "production"
    }
}

/// 12/28 (お店・団体のまど): whose cats a window shows and where to meet them.
/// Entered once per window in the build-owned registry and never read from
/// the feed, so a feed cannot send a person to a page the build did not name.
struct PublicWindowHost: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case shop, shelter }
    let kind: Kind
    let name: String
    let place: String?
    let link: URL

    init?(kind: Kind, name: String, place: String? = nil, link: String) {
        guard let url = URL(string: link), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil,
              Self.isLine(name), place.map(Self.isLine) ?? true else { return nil }
        self.kind = kind
        self.name = name
        self.place = place
        self.link = url
    }

    /// One short line: the row has room for a name and a place, not a notice.
    private static func isLine(_ text: String) -> Bool {
        (1...40).contains(text.count) && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
            && !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    var linkTitle: String {
        switch kind {
        case .shop: return NSLocalizedString("お店のページを見る", comment: "")
        case .shelter: return NSLocalizedString("家族を募集中のページを見る", comment: "")
        }
    }
}

/// The build-owned registry defines which public windows the app offers.
/// Unknown but well-formed source IDs remain identifiable without falling back
/// to the legacy feed; discovery does not create definitions from remote data.
struct PublicWindowDefinition: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let subtitle: String
    let endpoint: URL?
    let catID: String?
    let host: PublicWindowHost?
    /// True when `nekonomado.com/w/<id>` is published for this window.
    let hasPage: Bool

    init(id: String, displayName: String, subtitle: String, endpoint: URL?, catID: String? = nil,
         host: PublicWindowHost? = nil, hasPage: Bool = false) {
        self.id = id
        self.displayName = NSLocalizedString(displayName, comment: "Official window name")
        self.subtitle = NSLocalizedString(subtitle, comment: "Official window description")
        self.endpoint = endpoint
        self.catID = catID
        self.host = host
        self.hasPage = hasPage
    }

    /// 12/29 (みんなに公開するまど): a window a person made. Its name is theirs,
    /// so it is shown as written and never looked up as a translation key.
    /// No host and no page: a link somebody typed is not shown by this build.
    init(receivedID id: String, name: String, subtitle: String, endpoint: URL?) {
        self.id = id
        self.displayName = name
        self.subtitle = subtitle
        self.endpoint = endpoint
        self.catID = nil
        self.host = nil
        self.hasPage = false
    }

    /// The link a shop puts on its own SNS, and the one 「このまどを共有」 hands over.
    var shareURL: URL? { hasPage ? OfficialWindowRoute.pageURL(windowID: id) : nil }

    var widgetSourceID: String { Self.widgetSourceID(forWindowID: id) }

    static func widgetSourceID(forWindowID id: String) -> String {
        id == OfficialWindowCatalog.sourceID ? id : "public-window:" + id
    }

    static func windowID(from sourceID: String) -> String? {
        if sourceID == OfficialWindowCatalog.sourceID { return sourceID }
        let prefix = "public-window:"
        guard sourceID.hasPrefix(prefix) else { return nil }
        let id = String(sourceID.dropFirst(prefix.count))
        return OfficialWindowCatalog.isIdentifier(id) ? id : nil
    }
}

/// Public, operator-curated content. No PhotoKit identifiers, private-window
/// IDs, authentication credentials, or automatic cat identification belong here.
struct OfficialCatPhoto: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let catID: String
    let catName: String
    let credit: String
    let caption: String?
    let photographedOn: String?
    let publishedAt: Date
    let expiresAt: Date
    let imageFilename: String
    let sha256: String
    let width: Int
    let height: Int

    var displayCatName: String {
        catID == "generated-black-cat" && catName == "のわ" ? NSLocalizedString("のわ", comment: "") : catName
    }

    func isAvailable(at date: Date) -> Bool {
        publishedAt <= date && date < expiresAt
    }
}

struct OfficialWindowCatalog: Codable, Equatable, Sendable {
    static let sourceID = "official-cats"
    static let displayName = "どこかの猫"
    static let maximumLifetime: TimeInterval = 48 * 60 * 60
    /// The feed lists the next day's photo up to 24 hours ahead so the device
    /// can hold it before local midnight. It is still shown only from publishedAt.
    static let prefetchWindow: TimeInterval = 24 * 60 * 60
    let schemaVersion: Int
    let channelID: String
    let enabled: Bool
    let generatedAt: Date
    let validUntil: Date
    let photos: [OfficialCatPhoto]

    func availablePhotos(at date: Date) -> [OfficialCatPhoto] {
        guard enabled, date < validUntil, generatedAt <= date.addingTimeInterval(300) else { return [] }
        return photos.filter { $0.isAvailable(at: date) }.sorted {
            $0.publishedAt == $1.publishedAt ? $0.id < $1.id : $0.publishedAt > $1.publishedAt
        }
    }

    /// Photos the device may keep on disk: published or due within the next
    /// 24 hours, and not yet expired. Display still uses availablePhotos.
    func retainedPhotos(at date: Date) -> [OfficialCatPhoto] {
        guard enabled, date < validUntil, generatedAt <= date.addingTimeInterval(300) else { return [] }
        return photos.filter {
            $0.publishedAt <= date.addingTimeInterval(Self.prefetchWindow) && date < $0.expiresAt
        }
    }

    /// The earliest photo due within the next 24 hours, for prefetching.
    func nextPublication(after date: Date) -> OfficialCatPhoto? {
        retainedPhotos(at: date).filter { $0.publishedAt > date }
            .min { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }
    }

    // 452's feed ignores the zone header. Its publication window
    // is a JST day. Use that schedule only for the exact dated Nowa format.
    // Never relabel a photo, extend its expiry, or show a future edition.
    private var editionCalendar: Calendar {
        guard channelID == "black-cats", !photos.isEmpty, photos.count <= 2 else {
            return Self.blackCatCalendar
        }
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        for photo in photos {
            let date = tokyo.dateComponents([.year, .month, .day], from: photo.publishedAt)
            guard photo.catID == "generated-black-cat",
                  tokyo.startOfDay(for: photo.publishedAt) == photo.publishedAt,
                  photo.expiresAt.timeIntervalSince(photo.publishedAt) == 86400,
                  let year = date.year, let month = date.month, let day = date.day,
                  photo.id == String(format: "black-%04d%02d%02d", year, month, day)
            else { return Self.blackCatCalendar }
        }
        return tokyo
    }

    func nextEdition(after date: Date) -> Date {
        editionCalendar.dateInterval(of: .day, for: date)!.end
    }

    /// The photo the black-cat Widget switches to at the next edition, when
    /// this catalog already lists it. Nil for every other window.
    func upcomingWidgetPhoto(after date: Date,
                             blackCatDailyEnabled: Bool = Version1.isOn) -> (at: Date, photo: OfficialCatPhoto)? {
        guard channelID == "black-cats", blackCatDailyEnabled else { return nil }
        let cutover = nextEdition(after: date)
        guard cutover < validUntil,
              let photo = widgetPhotos(at: cutover, blackCatDailyEnabled: true).first,
              photo.publishedAt > date else { return nil }
        return (cutover, photo)
    }

    /// The black-cat window changes at the publication day boundary.
    /// Never fall back to yesterday when today's image has not arrived yet.
    func widgetPhotos(at date: Date,
                      blackCatDailyEnabled: Bool = Version1.isOn) -> [OfficialCatPhoto] {
        let available = availablePhotos(at: date)
        if channelID == "black-cats", blackCatDailyEnabled {
            let start = editionCalendar.startOfDay(for: date)
            guard let latest = available.first, latest.publishedAt >= start else { return [] }
            return [latest]
        }
        return available
    }

    func widgetDeadline(for photo: OfficialCatPhoto,
                        blackCatDailyEnabled: Bool = Version1.isOn) -> Date {
        let expiry = min(photo.expiresAt, validUntil)
        if channelID == "black-cats", blackCatDailyEnabled {
            return min(expiry, nextEdition(after: photo.publishedAt))
        }
        return expiry
    }

    static var usesDeviceDay: Bool {
        true
    }

    static var blackCatCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    static func nextBlackCatCutover(after date: Date) -> Date {
        blackCatCalendar.dateInterval(of: .day, for: date)!.end
    }

    func validate(at now: Date, expectedChannelID: String = Self.sourceID, expectedCatID: String? = nil) throws {
        guard schemaVersion == 1, Self.isIdentifier(expectedChannelID), channelID == expectedChannelID,
              expectedCatID.map(Self.isIdentifier) ?? true,
              generatedAt <= now.addingTimeInterval(300), validUntil > now,
              validUntil > generatedAt,
              validUntil.timeIntervalSince(generatedAt) <= Self.maximumLifetime,
              photos.count <= 60, Set(photos.map(\.id)).count == photos.count,
              enabled || photos.isEmpty else { throw OfficialWindowError.invalidCatalog }
        for photo in photos {
            guard Self.isIdentifier(photo.id), Self.isIdentifier(photo.catID),
                  expectedCatID.map({ photo.catID == $0 }) ?? true,
                  Self.isText(photo.catName, limit: 30), Self.isText(photo.credit, limit: 80),
                  photo.caption.map({ Self.isText($0, limit: 100, allowsNewlines: true) }) ?? true,
                  photo.photographedOn.map(Self.isCalendarDate) ?? true,
                  photo.publishedAt <= generatedAt.addingTimeInterval(Self.prefetchWindow),
                  photo.expiresAt > photo.publishedAt,
                  // 12/30: a window a person made keeps its newest photos by count, not by
                  // days, so its service writes a far date here. Build-owned windows stay at 14 days.
                  photo.expiresAt.timeIntervalSince(photo.publishedAt)
                      <= Double(Self.isPersonWindowID(channelID) ? 3650 : 14) * 24 * 60 * 60,
                  (1...2048).contains(photo.width), (1...2048).contains(photo.height),
                  Self.isSHA256(photo.sha256), photo.imageFilename == photo.sha256 + ".jpg"
            else { throw OfficialWindowError.invalidCatalog }
        }
    }

    /// `w-` and sixteen lowercase hex digits: a window a person made. The same
    /// shape as `PublicWindowRegistry.isMadeByPerson`, kept here so this file
    /// still stands alone where it is compiled without the store.
    static func isPersonWindowID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 18 && bytes[0] == 119 && bytes[1] == 45
            && bytes.dropFirst(2).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isIdentifier(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count)
            && value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64
            && value.utf8.allSatisfy { (97...102).contains($0) || (48...57).contains($0) }
    }

    private static func isText(_ text: String, limit: Int, allowsNewlines: Bool = false) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
            && text.filter { $0 == "\n" }.count <= (allowsNewlines ? 2 : 0)
            && !text.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) && !(allowsNewlines && $0.value == 10)
            }
    }

    private static func isCalendarDate(_ text: String) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard text.count == 10, let date = formatter.date(from: text) else { return false }
        return formatter.string(from: date) == text
    }
}

enum OfficialWindowError: Error {
    case notConfigured, unavailableStorage, invalidCatalog, invalidImage, invalidResponse, subscriptionChanged
}

/// Keep the public route separate from the authenticated private-window router.
struct OfficialWindowRoute: Identifiable {
    let windowID: String
    let photoID: String?
    var id: String { windowID + "|" + (photoID ?? "") }

    init(windowID: String = OfficialWindowCatalog.sourceID, photoID: String? = nil) {
        self.windowID = windowID
        self.photoID = photoID
    }

    /// 12/28: `https://nekonomado.com/w/<window>`, a page with 「アプリで開く」
    /// and the App Store button. The site association does not list it yet, so
    /// iOS hands the app this address only once that is added; reading it from
    /// this version on means no installed app is then left unable to open it.
    static let pageHost = "nekonomado.com"

    static func pageURL(windowID: String) -> URL? {
        guard OfficialWindowCatalog.isIdentifier(windowID) else { return nil }
        return URL(string: "https://" + pageHost + "/w/" + windowID)
    }

    /// Only the path is read: apps that open links add query items of their own.
    private static func pageWindowID(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host?.lowercased() == pageHost,
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let names = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard names.count == 3 || (names.count == 4 && names[3].isEmpty), names[0].isEmpty, names[1] == "w",
              OfficialWindowCatalog.isIdentifier(names[2]) else { return nil }
        return names[2]
    }

    init?(url: URL) {
        if let id = Self.pageWindowID(url) {
            windowID = id
            photoID = nil
            return
        }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "nekowidget",
              parts.path.isEmpty, parts.fragment == nil, parts.user == nil,
              parts.password == nil, parts.port == nil else { return nil }
        let items = parts.queryItems ?? []
        guard Set(items.map(\.name)).count == items.count,
              items.allSatisfy({ $0.value.map(OfficialWindowCatalog.isIdentifier) == true })
        else { return nil }
        switch parts.host {
        case "official-window":
            guard items.count <= 1, items.allSatisfy({ $0.name == "photo" }) else { return nil }
            windowID = OfficialWindowCatalog.sourceID
        case "public-window":
            guard items.count <= 2, items.allSatisfy({ $0.name == "window" || $0.name == "photo" }),
                  let id = items.first(where: { $0.name == "window" })?.value else { return nil }
            windowID = id
        default:
            return nil
        }
        photoID = items.first(where: { $0.name == "photo" })?.value
    }

    var url: URL? {
        guard OfficialWindowCatalog.isIdentifier(windowID),
              photoID.map(OfficialWindowCatalog.isIdentifier) ?? true else { return nil }
        var parts = URLComponents()
        parts.scheme = "nekowidget"
        if windowID == OfficialWindowCatalog.sourceID {
            parts.host = "official-window"
            parts.queryItems = photoID.map { [URLQueryItem(name: "photo", value: $0)] }
        } else {
            parts.host = "public-window"
            parts.queryItems = [URLQueryItem(name: "window", value: windowID)]
                + (photoID.map { [URLQueryItem(name: "photo", value: $0)] } ?? [])
        }
        return parts.url
    }
}

/// 12/28: when to say that a photo arrived, for a person whose Home Screen has
/// no Widget for this window. The time comes from the catalog on the device
/// (it lists the next photo up to 24 hours ahead); nothing is sent anywhere.
struct OfficialWindowArrival: Equatable, Sendable {
    let photoID: String
    let at: Date
}

extension OfficialWindowCatalog {
    static let arrivalQuietUntilHour = 8
    static let arrivalQuietFromHour = 21

    /// Never at night: a photo published before 8:00 is told at 8:00, and one
    /// published from 21:00 on at 8:00 the next morning.
    static func arrivalTime(for publishedAt: Date, calendar: Calendar) -> Date? {
        let hour = calendar.component(.hour, from: publishedAt)
        let day = calendar.startOfDay(for: publishedAt)
        if hour < arrivalQuietUntilHour {
            return calendar.date(bySettingHour: arrivalQuietUntilHour, minute: 0, second: 0, of: day)
        }
        if hour >= arrivalQuietFromHour {
            return calendar.date(byAdding: .day, value: 1, to: day).flatMap {
                calendar.date(bySettingHour: arrivalQuietUntilHour, minute: 0, second: 0, of: $0)
            }
        }
        return publishedAt
    }

    /// The notices still to come, earliest first: at most one a day, and only
    /// while its photo can still be shown from this catalog.
    func arrivals(after date: Date, calendar: Calendar = OfficialWindowCatalog.blackCatCalendar) -> [OfficialWindowArrival] {
        guard enabled, date < validUntil, generatedAt <= date.addingTimeInterval(300) else { return [] }
        let all = photos.compactMap { photo -> OfficialWindowArrival? in
            guard let at = Self.arrivalTime(for: photo.publishedAt, calendar: calendar),
                  at > date, at < photo.expiresAt, at < validUntil else { return nil }
            return OfficialWindowArrival(photoID: photo.id, at: at)
        }.sorted { $0.at == $1.at ? $0.photoID < $1.photoID : $0.at < $1.at }
        var days = Set<Date>()
        return all.filter { days.insert(calendar.startOfDay(for: $0.at)).inserted }
    }
}
