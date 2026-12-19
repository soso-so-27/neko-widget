import Photos
import Observation
import PhotosUI
import StoreKit
import SwiftUI
import UIKit
import UserNotifications

/// The app's half of Version1 (OfficialWindowCatalog.swift).
extension Version1 {
    /// 家族の手帳: internal builds try it on the prototype; a public build shows
    /// it only once the real sharing is on (FamilyNotebookProductionEnabled).
    @MainActor static var familyNotebook: Bool {
#if DEBUG
        // The App Store shot shows the entry as the production build has it
        // (Config.Production.xcconfig turns the real sharing on).
        if AppStoreScreenshotFixture.showsProductionFamilyEntry { return true }
#endif
        return InternalBuildPresentationAvailability.isAvailable || FamilyNotebookServiceFactory.productionRequested
    }
}

/// The album as "works that arrive" and the monthly story (Version1).
enum AlbumPrototype {
    static func coverTitle(year: Int, month: Int?) -> String {
        let period = month.map { String(format: NSLocalizedString("%@年%@月", comment: ""), String(year), monthName($0)) }
            ?? String(format: NSLocalizedString("%@年", comment: ""), String(year))
        return String(format: NSLocalizedString("%@の表紙", comment: ""), period)
    }

    static func printDate(year: Int, month: Int, day: Int) -> String {
        if NekoDisplayLocale.usesEnglish { return NekoDisplayLocale.englishDay(month: month, day: day, year: year) }
        return String(format: NSLocalizedString("%@年%@月%@日", comment: ""), String(year), String(month), String(day))
    }

    static func monthName(_ month: Int) -> String {
        guard NekoDisplayLocale.usesEnglish, (1...12).contains(month) else { return String(month) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        return calendar.monthSymbols[month - 1]
    }

    // The 76-point shelf tiles need short labels. Keep full months for the
    // large cover, VoiceOver and the arrival messages.
    static func shelfMonthTitle(_ month: Int) -> String {
        guard NekoDisplayLocale.usesEnglish, (1...12).contains(month) else {
            return String(format: NSLocalizedString("%@月", comment: ""), monthName(month))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        return calendar.shortMonthSymbols[month - 1]
    }

    /// Reading a PHAsset before access is granted shows the system prompt.
    /// The works only ever use photos the app was already allowed to read.
    static var canReadPhotos: Bool {
        [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }
    // The "debug." prefix is historical: these keys hold real state in every
    // build, so they keep their names (renaming would lose what was opened).
    static let enabledAtKey = "debug.albumPrototype.enabledAt.v1"
    static let openedKey = "debug.albumPrototype.opened.v1"
#if DEBUG || INTERNAL_PRESENTATION
    /// Test only: deliver this year's work today instead of on 12/6.
    static let yearNowKey = "debug.albumPrototype.yearNow.v1"
    /// Test only: a month's work opens as a book; this switch goes back to
    /// the earlier slideshow story instead.
    static let slideshowKey = "debug.albumPrototype.slideshow.v1"

#endif
    /// The year's work arrives on 12/6: inside the early-December wave of year
    /// reviews, after November's work (12/1), before the holidays. December's
    /// own photos come with December's work on 1/1.
    static let yearArrival = (month: 12, day: 6)

    static func yearArrivalDate(_ year: Int) -> Date? {
        Calendar.nekoGregorian.date(from: DateComponents(year: year, month: yearArrival.month, day: yearArrival.day))
    }

    /// Years whose work has arrived, newest first: earlier years with photos,
    /// and this year once 12/6 has come (or the test switch says now).
    static func arrivedYears(from catPhotos: [PhotoPresentation], now: Date = Date(), deliverNow: Bool) -> [Int] {
        let calendar = Calendar.nekoGregorian
        let thisYear = calendar.component(.year, from: now)
        var byYear: [Int: [PhotoPresentation]] = [:]
        var months: [Int: Set<Int>] = [:]
        var seen = Set<String>()
        for photo in catPhotos {
            guard let date = photo.creationDate, date <= now,
                  seen.insert(photo.localIdentifier).inserted else { continue }
            let year = calendar.component(.year, from: date)
            byYear[year, default: []].append(photo)
            if photo.isConfidentCat {
                months[year, default: []].insert(calendar.component(.month, from: date))
            }
        }
        return byYear.keys.filter { year in
            guard year < thisYear || (year == thisYear &&
                (deliverNow || (yearArrivalDate(year).map { now >= $0 } ?? false))),
                let represented = months[year], !represented.isEmpty else { return false }
            // Two months can tell a story even with one shot each. Keep existing
            // single-month retrospectives for nine distinct scenes, never a burst.
            if represented.count >= 2 { return true }
            guard let photos = byYear[year], photos.count >= 9 else { return false }
            return yearScenes(year, photos: photos).count >= 9
        }.sorted(by: >)
    }

    /// Every cat photo taken in `year`.
    static func photos(inYear year: Int, from catPhotos: [PhotoPresentation]) -> [PhotoPresentation] {
        let calendar = Calendar.nekoGregorian
        return catPhotos.filter { photo in
            photo.creationDate.map { calendar.component(.year, from: $0) == year } ?? false
        }
    }

    /// Use the same month boundaries and duplicate collapse as the monthly books.
    static func yearScenes(_ year: Int, photos: [PhotoPresentation]) -> [PhotoPresentation] {
        let calendar = Calendar.nekoGregorian
        let builder = MonthlyWindowBuilder(timeZone: calendar.timeZone)
        let scoped = photosInMonths(year, photos: photos)
        return scoped.keys.sorted().flatMap { month -> [PhotoPresentation] in
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let interval = calendar.dateInterval(of: .month, for: start) else { return [] }
            return builder.scenes(from: scoped[month] ?? [], in: interval)
        }
    }

    private static func photosInMonths(_ year: Int, photos: [PhotoPresentation]) -> [Int: [PhotoPresentation]] {
        let calendar = Calendar.nekoGregorian
        var result: [Int: [PhotoPresentation]] = [:]
        var seen = Set<String>()
        for photo in photos {
            guard let date = photo.creationDate, calendar.component(.year, from: date) == year,
                  seen.insert(photo.localIdentifier).inserted else { continue }
            result[calendar.component(.month, from: date), default: []].append(photo)
        }
        return result
    }

    struct YearPage: Hashable {
        let month: Int
        let photos: [PhotoPresentation]
    }

    /// Give each represented month a place first. Extra prints come from
    /// distinct scenes, never an invented date, a duplicate or a blank slot.
    static func yearPages(_ year: Int, photos: [PhotoPresentation]) -> [YearPage] {
        let scenes = yearScenes(year, photos: photos)
        return yearLayout(year, scenes: scenes)
    }

    static func yearLayout(_ year: Int, scenes: [PhotoPresentation]) -> [YearPage] {
        let grouped = photosInMonths(year, photos: scenes.filter(\.isConfidentCat))
        let months = grouped.keys.sorted()
        let rankedMonths = months.map { pick(grouped[$0] ?? [], count: 9) }
        var selected = Array(repeating: [PhotoPresentation](), count: months.count)
        var total = 0
        // Rank additional prints within a round so January doesn't always
        // receive a third photograph at the expense of December.
        for round in 0..<9 where total < 30 {
            let available = months.indices.filter { rankedMonths[$0].indices.contains(round) }
            let order = available.sorted { lhs, rhs in
                let a = score(rankedMonths[lhs][round])
                let b = score(rankedMonths[rhs][round])
                return a == b ? lhs < rhs : a > b
            }
            for i in order.prefix(30 - total) {
                selected[i].append(rankedMonths[i][round])
                total += 1
            }
        }

        // Keep short years unhurried. For a longer year start with one
        // composition per month (up to four prints), then split the busiest
        // groups first. Never put photos from two months on the same leaf.
        var groups: [YearPage] = []
        for i in months.indices {
            let prints = selected[i].sorted {
                let a = $0.creationDate ?? .distantFuture, b = $1.creationDate ?? .distantFuture
                return a == b ? $0.localIdentifier < $1.localIdentifier : a < b
            }
            for start in stride(from: 0, to: prints.count, by: 4) {
                groups.append(.init(month: months[i], photos: Array(prints.dropFirst(start).prefix(4))))
            }
        }
        while groups.count < min(total, 16) {
            guard let index = groups.indices.filter({ groups[$0].photos.count > 1 }).max(by: {
                groups[$0].photos.count < groups[$1].photos.count
            }) else { break }
            let group = groups[index]
            groups.replaceSubrange(index...index, with: [
                YearPage(month: group.month, photos: Array(group.photos.prefix(1))),
                YearPage(month: group.month, photos: Array(group.photos.dropFirst()))
            ])
        }
        return groups
    }

    /// The year's nine: the best photos, at most two from one month, so the
    /// nine are the whole year and not one good week.
    static func pickYear(_ photos: [PhotoPresentation]) -> [PhotoPresentation] {
        let calendar = Calendar.nekoGregorian
        var chosen: [PhotoPresentation] = []
        var perMonth: [Int: Int] = [:]
        var days: Set<Date> = []
        // 11/14: 確かな猫 fill the nine first (spread, then the rest); たぶん猫
        // only fill what is still empty.
        for tier in tiers(photos) {
            let ordered = ranked(tier)
            for photo in ordered {
                guard chosen.count < 9 else { break }
                if let date = photo.creationDate {
                    let month = calendar.component(.month, from: date)
                    let day = calendar.startOfDay(for: date)
                    guard perMonth[month, default: 0] < 2, !days.contains(day) else { continue }
                    perMonth[month, default: 0] += 1
                    days.insert(day)
                }
                chosen.append(photo)
            }
            // A thin year: fill up with what is left, best first.
            if chosen.count < 9 {
                let ids = Set(chosen.map(\.localIdentifier))
                chosen += ordered.filter { !ids.contains($0.localIdentifier) }.prefix(9 - chosen.count)
            }
        }
        return chosen
    }

    static func cover(of letter: MonthlyWindowPresentation, from catPhotos: [PhotoPresentation]) -> PhotoPresentation? {
        pick(photos(in: letter.monthStart, from: catPhotos), count: 1).first ?? letter.coverPhoto
    }

#if DEBUG || INTERNAL_PRESENTATION
    /// Test only: the newest finished month (and the year's work) arrive
    /// again under cloud, so holding to clear can be tried any day.
    static func cloudLatestAgain(now: Date = Date()) {
        let calendar = Calendar.nekoGregorian
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start,
              let lastMonth = calendar.date(byAdding: .month, value: -1, to: thisMonth) else { return }
        let defaults = UserDefaults.standard
        defaults.set(lastMonth.timeIntervalSince1970, forKey: enabledAtKey)
        defaults.removeObject(forKey: openedKey)
    }
#endif

    static func markOpened(_ period: String) {
        UsageCounter.shared.count(.albumWorkOpened)  // Usage (11/7): every opening, not only the first.
        // 11/22 (⑦): before the opened list changes, which sets the notices again.
        AlbumArrivalNotice.noteOpened()
        let defaults = UserDefaults.standard
        var opened = Set((defaults.string(forKey: openedKey) ?? "").split(separator: ",").map(String.init))
        guard opened.insert(period).inserted else { return }
        defaults.set(opened.sorted().joined(separator: ","), forKey: openedKey)
    }

    /// Every cat photo taken in the month of `monthStart`.
    static func photos(in monthStart: Date, from catPhotos: [PhotoPresentation]) -> [PhotoPresentation] {
        let calendar = Calendar.nekoGregorian
        guard let end = calendar.date(byAdding: .month, value: 1, to: monthStart) else { return [] }
        return catPhotos.filter { photo in
            guard let date = photo.creationDate else { return false }
            return date >= monthStart && date < end
        }
    }

    /// Favorites first, then a cat that fills the frame; a person as the
    /// subject counts against it. No guessing beyond what the scan knows.
    static func score(_ photo: PhotoPresentation) -> Double {
        var value = (photo.isLiked || photo.isPhotoLibraryFavorite ? 10 : 0) + 3 * (photo.largestCatAreaRatio ?? 0)
        if photo.albumContainsPerson == true { value -= 2 }
        if photo.detectedCatCount == 0 { value -= 5 }
        return value
    }

    // Predict only the single featured window. The shelf still decides what
    // is eligible when it appears, including the actual date and exclusions.
    static func featuredWindow(photos: [PhotoPresentation], assignments: [String: Set<String>],
                               latestMonth: Date?, now: Date, deliverNow: Bool) -> PhotoPresentation? {
        let year = Calendar.nekoGregorian.component(.year, from: now)
        if deliverNow || (yearArrivalDate(year).map { now >= $0 } ?? false) {
            let annual = self.photos(inYear: year, from: photos)
            if arrivedYears(from: annual, now: now, deliverNow: deliverNow).first == year {
                return windowPhoto(in: annual, assignments: assignments, now: now)
            }
        }
        guard let latestMonth else { return nil }
        return windowPhoto(in: self.photos(in: latestMonth, from: photos), assignments: assignments, now: now)
    }

    /// Pass only the scoped photos of the featured work. A yearly book can
    /// already exist in December, but the unfinished month stays closed.
    static func windowPhoto(in photos: [PhotoPresentation], assignments: [String: Set<String>],
                            now: Date = Date()) -> PhotoPresentation? {
        guard let cutoff = Calendar.nekoGregorian.dateInterval(of: .month, for: now)?.start else { return nil }
        var best: PhotoPresentation?
        var bestScore = -Double.infinity
        for photo in photos {
            guard let date = photo.creationDate, date < cutoff,
                  photo.isConfidentCat, photo.detectedCatCount > 0, photo.albumContainsPerson != true else { continue }
            let assigned = assignments[photo.localIdentifier]?.isEmpty == false
            let value = score(photo) + (assigned ? 20 : 0)
            if value > bestScore {
                best = photo
                bestScore = value
            }
        }
        return best
    }

    /// 11/14: 確かな猫 always rank above たぶん猫, then by `rank`. The app picks
    /// the works' photos and covers itself, so a doubtful photo is used only
    /// when there are not enough sure ones.
    static func ranked(_ photos: [PhotoPresentation],
                       by rank: (PhotoPresentation) -> Double = AlbumPrototype.score) -> [PhotoPresentation] {
        photos.sorted { lhs, rhs in
            if lhs.isConfidentCat != rhs.isConfidentCat { return lhs.isConfidentCat }
            return rank(lhs) > rank(rhs)
        }
    }

    /// The best `count` photos, spread out: never two within 15 minutes of each
    /// other (bursts, near-duplicates) and at most two from the same day.
    static func pick(_ photos: [PhotoPresentation], count: Int,
                     by rank: (PhotoPresentation) -> Double = AlbumPrototype.score) -> [PhotoPresentation] {
        let calendar = Calendar.nekoGregorian
        var chosen: [PhotoPresentation] = []
        var perDay: [Date: Int] = [:]
        // 11/14: 確かな猫 fill the work first (spread, then the rest); たぶん猫
        // only fill what is still empty.
        for tier in tiers(photos) {
            let ordered = ranked(tier, by: rank)
            for photo in ordered {
                guard chosen.count < count else { break }
                if let date = photo.creationDate {
                    if chosen.contains(where: { other in
                        guard let otherDate = other.creationDate else { return false }
                        return abs(otherDate.timeIntervalSince(date)) < 15 * 60
                    }) { continue }
                    let day = calendar.startOfDay(for: date)
                    if perDay[day, default: 0] >= 2 { continue }
                    perDay[day, default: 0] += 1
                }
                chosen.append(photo)
            }
            // A month with few days: fill up with what is left, best first.
            if chosen.count < count {
                let ids = Set(chosen.map(\.localIdentifier))
                chosen += ordered.filter { !ids.contains($0.localIdentifier) }
                    .prefix(count - chosen.count)
            }
        }
        return chosen
    }

    /// 確かな猫, then たぶん猫 (CatPickTier); an empty tier is skipped.
    static func tiers(_ photos: [PhotoPresentation]) -> [[PhotoPresentation]] {
        [photos.filter(\.isConfidentCat), photos.filter { !$0.isConfidentCat }]
            .filter { !$0.isEmpty }
    }

    /// The cats actually in these photos, most often first, at most two.
    /// When no photo is assigned, the registered cats (two names, or 「うちの3匹」).
    static func names(for photos: [PhotoPresentation], assignments: [String: Set<String>],
                      profileNames: [String: String]) -> String {
        bookNames(for: photos, assignments: assignments, profileNames: profileNames).standalone
    }

    /// Only a generated description changes case in "A year with …".
    /// A registered name may itself be "My cats".
    static func bookNames(for photos: [PhotoPresentation], assignments: [String: Set<String>],
                          profileNames: [String: String]) -> (standalone: String, inSentence: String) {
        var counts: [String: Int] = [:]
        for photo in photos {
            for id in assignments[photo.localIdentifier] ?? [] { counts[id, default: 0] += 1 }
        }
        let names = counts.sorted { $0.value > $1.value }
            .compactMap { profileNames[$0.key] }
            .prefix(2)
        let registered = profileNames.values.sorted()
        let english = NekoDisplayLocale.usesEnglish
        if !names.isEmpty || (1...2).contains(registered.count) {
            let actual = names.isEmpty ? registered : Array(names)
            let text = actual.joined(separator: english ? " and " : "と")
            return (text, text)
        }
        let household = registered.isEmpty ? NSLocalizedString("うちの子", comment: "")
            : String(format: NSLocalizedString("うちの%@匹", comment: ""), "\(registered.count)")
        return (household, english ? household.lowercased() : household)
    }
}

/// Only the next delivery and its readiness belong on the closed book.
struct AlbumMonthProgress {
    let start: Date
    let arrives: Date
    let year: Int
    let month: Int
    let arrivalMonth: Int
    let sceneCount: Int
    let hasConfidentCat: Bool

    init?(photos: [PhotoPresentation], now: Date, calendar: Calendar = .nekoGregorian) {
        guard let interval = calendar.dateInterval(of: .month, for: now) else { return nil }
        start = interval.start
        arrives = interval.end
        year = calendar.component(.year, from: now)
        month = calendar.component(.month, from: now)
        arrivalMonth = calendar.component(.month, from: interval.end)
        // Limit the extra grouping work on the main thread to this month's photos.
        let candidates = photos.filter { photo in
            guard let date = photo.creationDate else { return false }
            return date >= interval.start && date < interval.end
        }
        let scenes = MonthlyWindowBuilder(timeZone: calendar.timeZone).scenes(from: candidates, in: interval)
        sceneCount = scenes.count
        hasConfidentCat = scenes.contains(where: \.isConfidentCat)
    }

    var ready: Bool { sceneCount >= MonthlyWindowBuilder.minimumSceneCount && hasConfidentCat }

    var progressTitle: String {
        if ready { return status }
        return NSLocalizedString("猫の写真が1枚でも、翌月に作品がとどきます。", comment: "")
    }

    var shelfLabel: String { ready ? String(format: NSLocalizedString("%@月1日お届け", comment: ""), NekoDisplayLocale.monthName(arrivalMonth)) : NSLocalizedString("準備中", comment: "") }

    var status: String { ready ? String(format: NSLocalizedString("%@月1日にお届け", comment: ""), AlbumPrototype.monthName(arrivalMonth)) : NSLocalizedString("準備中", comment: "") }
}

/// The featured work above this month's binding and the complete monthly shelf.
struct AlbumPrototypeView: View {
    let letters: [MonthlyWindowPresentation]
    let movies: [SeasonalMovieArchiveRecord]
    let catPhotos: [PhotoPresentation]
    let assignments: [String: Set<String>]
    let profileNames: [String: String]
    let openMovie: (SeasonalMoviePeriodID) -> Void
    /// Without Photos access there are no works to make: say that, not 「まだ作品はありません」.
    var hasPhotoAccess = true
    var requestPhotoAccess: () -> Void = {}
    /// 11/7: false while the works are still being built at launch; then the
    /// shelf stands alone instead of 「まだ作品はありません」.
    var lettersAreFinal = true
    /// 11/21: the photos are still being read or searched for the first
    /// works; the empty shelf says so instead of saying nothing.
    var lettersAreLoading = false
    /// The closed book offers an explicit jump to the originals in 写真.
    var openPhotosMonth: ((Date) -> Void)? = nil

    @AppStorage(AlbumPrototype.enabledAtKey) private var enabledAt: Double = 0
    @AppStorage(AlbumPrototype.openedKey) private var openedJSON = ""
#if DEBUG || INTERNAL_PRESENTATION
    @AppStorage(AlbumPrototype.yearNowKey) private var yearNow = false
#else
    private let yearNow = false
#endif
    @State private var story: MonthlyWindowPresentation?
    /// The card the open work came out of (the top card or a book on the shelf).
    @State private var storySource = ""
    @State private var yearStory: YearStory?
    @State private var showsPendingBook = false
    @State private var requestedPhotoMonth: Date?
    /// 11/22: covers cleared by a tap in this visit. A work stays 「とどきました」
    /// until it is really opened (AlbumPrototype.openedKey); this only keeps a
    /// cleared cover clear when the Plus screen is closed without opening it.
    @State private var clearedCovers: Set<String> = []
    @State private var clearingCover: String?
    @Namespace private var zoom
    @Environment(\.membershipAccess) private var membershipAccess
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct YearStory: Identifiable { let year: Int; var id: Int { year } }

    /// The works open with Plus; the card says so before a tap (ADR-027).
    private func workNeedsPlus(_ arrival: Date) -> Bool {
        membershipAccess.workDecision(arrival: arrival) == .membershipRequired
    }

    private var arrivedYears: [Int] {
        AlbumPrototype.arrivedYears(from: catPhotos, deliverNow: yearNow)
    }

    private var opened: Set<String> {
        Set(openedJSON.split(separator: ",").map(String.init))
    }

    private var calendar: Calendar { Calendar.nekoGregorian }

    private var latestPreparationKey: MonthlyStoryPreparationKey? {
        guard story == nil, yearStory == nil else { return nil }
        return letters.first.map { .init(letter: $0, catPhotos: catPhotos,
                                  assignments: assignments, profileNames: profileNames) }
    }

    /// Wrapped: finished after the prototype was turned on and not opened yet.
    /// Earlier months are already open, so a long library is not 36 parcels.
    private func isWrapped(_ letter: MonthlyWindowPresentation) -> Bool {
        guard !opened.contains(letter.periodIdentifier), enabledAt > 0,
              let monthEnd = calendar.date(byAdding: .month, value: 1, to: letter.monthStart) else { return false }
        return monthEnd.timeIntervalSince1970 > enabledAt
    }

    private var nextDelivery: AlbumMonthProgress? {
        AlbumMonthProgress(photos: catPhotos, now: Date(), calendar: calendar)
    }


    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !hasPhotoAccess {
                    ContentUnavailableView {
                        Label("写真へのアクセスが必要です", systemImage: "photo")
                    } description: {
                        Text("猫の写真から作品を作るには、写真へのアクセスを許可してください。")
                    } actions: {
                        Button("写真へのアクセスを許可") { requestPhotoAccess() }
                            .buttonStyle(.borderedProminent)
                    }
                    .accessibilityIdentifier("album-photo-access")
                } else {
                    let next = nextDelivery
                    let years = arrivedYears
                    let thisYear = calendar.component(.year, from: Date())
                    let heroYear = years.first == thisYear ? thisYear : nil
                    if let heroYear {
                        yearCard(heroYear)
                    } else if let latest = letters.first {
                        latestCard(latest)
                    } else if lettersAreFinal, let next {
                        noWorkYet(next)
                    }
                    let pending = next?.ready == true ? next : nil
                    if pending != nil || !letters.isEmpty || !years.isEmpty || !movies.isEmpty {
                        yearShelf(pending, years: years)
                    }
                    if heroYear == nil, let year = years.first {
                        Button { yearStory = YearStory(year: year) } label: {
                            HStack(spacing: 6) {
                                Text(verbatim: String(format: NSLocalizedString("%@年の一冊を開く", comment: ""), String(year)))
                                if workNeedsPlus(AlbumPrototype.yearArrivalDate(year) ?? .distantFuture) {
                                    Text("試し読み").font(.caption).foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }
                            .font(.subheadline)
                            .frame(minHeight: 44)
                            .zoomSource(YearStoryView.periodIdentifier(year), in: zoom)
                        }
                        .accessibilityIdentifier("album-latest-year")
                    }
                    // Keep the new movie reachable without splitting the books.
                    if let movie = movies.first, !movie.isFrozen {
                        newMovieCard(movie)
                    }
                    if letters.isEmpty && !lettersAreFinal && lettersAreLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("作品を準備しています").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("album-prototype-loading")
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("アルバム")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if enabledAt == 0 { enabledAt = Date().timeIntervalSince1970 }
        }
        // The one place the app asks for notifications about works: here,
        // and only when a work is on its way. 11/21: also when the work is
        // found while the album is already open (a launch into this tab).
        .task { await AlbumArrivalNotice.albumAppeared() }
        .onDisappear { AlbumArrivalNotice.albumDisappeared() }
        // Ready before the tap: opening the newest work should not wait.
        .task(id: latestPreparationKey) {
            guard let key = latestPreparationKey else { return }
            _ = await MonthlyStoryView.prepare(key)
        }
        .fullScreenCover(item: $story) { letter in
            AlbumWorkGate(month: letter.monthNumber, arrival: letter.workArrivalDate, cover: letter.coverPhoto,
                          sample: .init(letter: letter, catPhotos: catPhotos, assignments: assignments,
                                        profileNames: profileNames)) {
                MonthlyStoryView(letter: letter, catPhotos: catPhotos,
                                 assignments: assignments, profileNames: profileNames)
            }
            .zoomTransition(storySource, in: zoom)
        }
        .fullScreenCover(item: $yearStory) { story in
            AlbumWorkGate(month: nil, arrival: AlbumPrototype.yearArrivalDate(story.year) ?? .distantFuture,
                          year: story.year, sample: .annual(.init(year: story.year, catPhotos: catPhotos,
                                                                  assignments: assignments, profileNames: profileNames))) {
                YearStoryView(year: story.year, catPhotos: catPhotos,
                              assignments: assignments, profileNames: profileNames)
            }
            .zoomTransition(YearStoryView.periodIdentifier(story.year), in: zoom)
        }
    }

    /// Only the empty state has an illustration. Never substitute it for a photo in a book.
    private func noWorkYet(_ next: AlbumMonthProgress) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image("album-first-volume")
                .resizable()
                .scaledToFit()
                .accessibilityHidden(true)
            NextBookMessage(progress: next)
                .padding(16)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("album-prototype-no-work")
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// One closed book, then the latest delivered months in collection order.
    /// The full archive keeps its calendar, annual books and seasonal movies.
    private func yearShelf(_ next: AlbumMonthProgress?, years: [Int]) -> some View {
        let hasReadableBook = letters.contains { !workNeedsPlus($0.workArrivalDate) }
        let bookCount = letters.count + (next == nil ? 0 : 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("本棚").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("album-prototype-shelf")
                Spacer(minLength: 8)
                if !letters.isEmpty || !years.isEmpty || !movies.isEmpty {
                    NavigationLink {
                        PastWorksView(letters: letters, years: years, movies: movies,
                                      catPhotos: catPhotos, assignments: assignments, profileNames: profileNames,
                                      openMovie: openMovie)
                    } label: {
                        HStack(spacing: 4) {
                            Text("すべて見る")
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .tint(.accentColor)
                    .accessibilityIdentifier("album-prototype-past")
                }
            }
            .frame(minHeight: 44)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    if let next {
                        pendingSlot(next).shelfWidth(bookCount: bookCount)
                    }
                    ForEach(letters) { book in
                        shelfSlot(book, hasReadableBook: hasReadableBook)
                            .shelfWidth(bookCount: bookCount)
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 6)
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .accessibilityIdentifier("album-month-shelf")
        }
    }

    private func smallBook(year: Int, month: Int) -> some View {
        Color.clear.aspectRatio(0.75, contentMode: .fit)
            .overlay { AlbumJacket(year: year, month: month, names: "", placement: .compact) }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 2, y: 3)
    }

    private func shelfSlot(_ book: MonthlyWindowPresentation, hasReadableBook: Bool) -> some View {
        let workNeedsPlus = self.workNeedsPlus(book.workArrivalDate)
        let source = "shelf-" + book.periodIdentifier
        return Button { open(book, from: source) } label: {
            smallBook(year: book.yearNumber, month: book.monthNumber)
                .overlay(alignment: .topTrailing) {
                    // A former subscriber can own some, but not all, books.
                    if workNeedsPlus && hasReadableBook {
                        AlbumPlusMark(compact: true)
                    }
                }
                .zoomSource(source, in: zoom)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(book.accessibilityTitle + (workNeedsPlus ? NSLocalizedString("、表紙と最初の1ページを見る", comment: "") : ""))
        .accessibilityIdentifier(source)
    }

    private func pendingSlot(_ next: AlbumMonthProgress) -> some View {
        Button { showsPendingBook = true } label: {
            VStack(spacing: 7) {
                smallBook(year: next.year, month: next.month)
                Text(lettersAreFinal ? next.shelfLabel : NSLocalizedString("準備中", comment: ""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: NSLocalizedString("%@月、", comment: ""), AlbumPrototype.monthName(next.month))
                             + (lettersAreFinal ? next.status : NSLocalizedString("準備中", comment: "")))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("album-prototype-this-month")
        .sheet(isPresented: $showsPendingBook, onDismiss: {
            guard let month = requestedPhotoMonth else { return }
            requestedPhotoMonth = nil
            if hasPhotoAccess { openPhotosMonth?(month) }
        }) {
            NavigationStack {
                pendingBook(next)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            SheetCloseButton { showsPendingBook = false }
                        }
                    }
            }
        }
    }

    private func pendingBook(_ next: AlbumMonthProgress) -> some View {
        let names = AlbumPrototype.names(for: [], assignments: assignments, profileNames: profileNames)
        return GeometryReader { area in
            ScrollView {
                VStack(spacing: 22) {
                    Color.clear.aspectRatio(900.0 / 1168, contentMode: .fit)
                        .overlay { AlbumJacket(year: next.year, month: next.month, names: names, placement: .pending) }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 7)
                        .frame(maxWidth: 290)
                    if lettersAreFinal {
                        NextBookMessage(progress: next)
                    } else {
                        Text("準備中").font(.headline)
                            .accessibilityIdentifier("album-month-progress")
                    }
                    if next.sceneCount > 0 && openPhotosMonth != nil {
                        Button("今月の写真を見る") {
                            requestedPhotoMonth = next.start
                            showsPendingBook = false
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("album-open-month-photos")
                    }
                }
                .padding(.horizontal, 44)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.systemGroupedBackground))
    }

    /// The year's work, as large as a month's, under its own cloud.
    private func yearCard(_ year: Int) -> some View {
        let id = YearStoryView.periodIdentifier(year)
        let photos = AlbumPrototype.photos(inYear: year, from: catPhotos)
        return arrivalCard(arrival: AlbumPrototype.yearArrivalDate(year) ?? .distantFuture, id: id,
                           wrapped: !opened.contains(id), year: year, month: nil,
                           names: AlbumPrototype.bookNames(for: photos, assignments: assignments,
                                                           profileNames: profileNames).inSentence,
                           window: AlbumPrototype.windowPhoto(in: photos, assignments: assignments),
                           accessibilityTitle: String(format: NSLocalizedString("%@年の作品", comment: ""), "\(String(year))")) { yearStory = YearStory(year: year) }
            .accessibilityIdentifier("album-prototype-year")
    }

    /// A new season's movie: one row with its first scene, opened as from これまでの作品.
    private func newMovieCard(_ record: SeasonalMovieArchiveRecord) -> some View {
        let movie = record.effectivePresentation
        let workNeedsPlus = self.workNeedsPlus(movie.quarterEnd)
        return Button { openMovie(record.periodID) } label: {
            HStack(spacing: 12) {
                Color.clear.frame(width: 56, height: 56)
                    .overlay {
                        if let scene = movie.scenes.first {
                            PhotoAssetImageView(localIdentifier: scene.localIdentifier, catBoundingBox: scene.catBoundingBox,
                                                targetPixelSize: CGSize(width: 160, height: 160))
                        }
                    }
                    .overlay {
                        Image(systemName: "play.fill").font(.caption).foregroundStyle(.white)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("とどきました").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    Text(String(format: NSLocalizedString("%@の季節のムービー", comment: ""), "\(movie.periodTitle)"))
                        .font(.system(.subheadline, design: .serif).weight(.bold))
                        .foregroundStyle(.primary)
                }
                Spacer(minLength: 8)
                if workNeedsPlus { AlbumPlusMark(compact: true) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: NSLocalizedString("%@の季節のムービー、とどきました", comment: ""), "\(movie.periodTitle)") + (workNeedsPlus ? NSLocalizedString("、Plusでひらく", comment: "") : ""))
        .accessibilityIdentifier("album-prototype-new-movie")
    }

    private func open(_ letter: MonthlyWindowPresentation, from source: String? = nil) {
        storySource = source ?? letter.periodIdentifier
        story = letter
    }

    private func latestCard(_ letter: MonthlyWindowPresentation) -> some View {
        let photos = AlbumPrototype.photos(in: letter.monthStart, from: catPhotos)
        let short = letter.availableSceneCount < MonthlyWindowBuilder.fullBookSceneCount
        let prints = short ? letter.refreshed(from: photos, hasPhotoAccess: hasPhotoAccess).storyPhotos : []
        return arrivalCard(arrival: letter.workArrivalDate, id: letter.periodIdentifier, wrapped: isWrapped(letter),
                           year: letter.yearNumber, month: letter.monthNumber,
                           names: AlbumPrototype.names(for: photos, assignments: assignments, profileNames: profileNames),
                           window: AlbumPrototype.windowPhoto(in: photos, assignments: assignments),
                           accessibilityTitle: letter.accessibilityTitle, prints: prints) { open(letter) }
            .accessibilityIdentifier("album-prototype-latest")
    }

    /// The newest work as its cover. Just arrived: 「とどきました」 over it.
    /// A tap opens it (out of the card, and back into it, on iOS 18).
    /// 11/22: until it is opened once, the cover is under the Widget's
    /// 「くもり」; the one tap clears it with the Widget's timing, then opens.
    private func arrivalCard(arrival: Date, id: String, wrapped: Bool, year: Int, month: Int?,
                             names: String, window: PhotoPresentation?, accessibilityTitle: String,
                             prints: [PhotoPresentation] = [], open: @escaping () -> Void) -> some View {
        let workNeedsPlus = self.workNeedsPlus(arrival)
        let frosted = wrapped && !clearedCovers.contains(id)
        let jacket = AlbumJacket(year: year, month: month, names: names, window: window)
        return Button { clearThenOpen(id: id, frosted: frosted, open: open) } label: {
            Group {
                if let first = prints.first,
                   let photo = AlbumPrototype.windowPhoto(in: [first], assignments: assignments),
                   membershipAccess.workDecision(arrival: arrival) == .allowed {
                    Color.clear.aspectRatio(4.0 / 5.0, contentMode: .fit)
                        .overlay {
                            CloudyFrostPhoto(isCloudy: frosted, reduceMotion: reduceMotion) {
                                AlbumKeepsake(photo: photo, count: prints.count)
                            }
                        }
                } else {
                    jacket.onDesk {
                        CloudyFrostPhoto(isCloudy: frosted, reduceMotion: reduceMotion) { jacket }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if wrapped {
                    Text("とどきました").font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .padding(12)
                }
            }
            .overlay(alignment: .topTrailing) {
                if workNeedsPlus {
                    Text("試し読み").font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .padding(12)
                        .accessibilityIdentifier("album-prototype-plus-mark")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .zoomSource(id, in: zoom)
        }
        .buttonStyle(.plain)
        .accessibilityLabel((wrapped ? String(format: NSLocalizedString("%@、とどきました", comment: ""), "\(accessibilityTitle)") : accessibilityTitle)
                            + (workNeedsPlus ? NSLocalizedString("、表紙と最初の1ページを見る", comment: "") : ""))
    }

    /// One tap: a frosted cover clears (the Widget's 1.9 s), then the work
    /// opens as before (the Plus screen when it needs Plus). With Reduce
    /// Motion, or a cover already clear, it opens at once.
    private func clearThenOpen(id: String, frosted: Bool, open: @escaping () -> Void) {
        guard clearingCover == nil else { return }
        guard frosted else { open(); return }
        clearedCovers.insert(id)
        guard !reduceMotion else { open(); return }
        clearingCover = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(CloudyFrostLook.openAfter))
            clearingCover = nil
            open()
        }
    }
}

/// 11/22: the Widget's 「くもり」 drawn in the app, with the Widget's own
/// values: the photo blurred at こいめ's radius per 500 px of its width (the
/// default strength, as CloudyWindowImagePreparer blurs the Widget's photo),
/// under five soft white puffs (CloudyFogPuffs). Clearing thins the blur in
/// 1.9 s and the puffs in 1.7 s, easeInOut (CloudyRevealMotion); nothing
/// moves. Reduce Motion: no animation.
enum CloudyFrostLook {
    static let clearDuration: Double = 1.9
    /// 11/22: a tap opens the work once most of the frost has gone; waiting
    /// the whole 1.9 s after a tap felt slow (the Widget's clear is passive).
    static let openAfter: Double = 1.1
    static let photo = Animation.easeInOut(duration: 1.9)
    static let fog = Animation.easeInOut(duration: 1.7)
    static let puffOpacity = 0.42
    static let puffBlurShare: CGFloat = 0.12

    /// Centre and size of each puff as shares of the photo, as on the Widget.
    static let puffs: [(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat)] = [
        (0.20, 0.22, 1.15, 0.75), (0.82, 0.20, 1.10, 0.75), (0.50, 0.52, 1.30, 0.75),
        (0.18, 0.80, 1.10, 0.75), (0.84, 0.82, 1.10, 0.75),
    ]

    static func blurRadius(width: CGFloat) -> CGFloat {
        CGFloat(CloudyWindowStrength.strong.radius) * width / 500
    }
}

/// A photo under the Widget's 「くもり」 (CloudyFrostLook) while `isCloudy`.
struct CloudyFrostPhoto<Photo: View>: View {
    let isCloudy: Bool
    let reduceMotion: Bool
    let photo: Photo

    init(isCloudy: Bool, reduceMotion: Bool, @ViewBuilder photo: () -> Photo) {
        self.isCloudy = isCloudy
        self.reduceMotion = reduceMotion
        self.photo = photo()
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                photo
                    .frame(width: size.width, height: size.height)
                    .blur(radius: isCloudy ? CloudyFrostLook.blurRadius(width: size.width) : 0, opaque: true)
                    .animation(reduceMotion ? nil : CloudyFrostLook.photo, value: isCloudy)
                ZStack {
                    ForEach(CloudyFrostLook.puffs.indices, id: \.self) { index in
                        let puff = CloudyFrostLook.puffs[index]
                        Ellipse()
                            .fill(Color.white.opacity(CloudyFrostLook.puffOpacity))
                            .frame(width: size.width * puff.w, height: size.height * puff.h)
                            .blur(radius: min(size.width, size.height) * CloudyFrostLook.puffBlurShare)
                            .position(x: size.width * puff.x, y: size.height * puff.y)
                    }
                }
                .frame(width: size.width, height: size.height)
                .opacity(isCloudy ? 1 : 0)
                .animation(reduceMotion ? nil : CloudyFrostLook.fog, value: isCloudy)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }
}

/// 11/7: the lead card's small 「Plus」, also on the shelf, これまでの作品 and
/// movies, so every cover that opens with Plus says so before a tap.
struct AlbumPlusMark: View {
    var compact = false

    var body: some View {
        Text("Plus").font(.caption2.bold())
            .padding(.horizontal, compact ? 6 : 8).padding(.vertical, compact ? 2 : 4)
            .background(.thinMaterial, in: Capsule())
            .padding(compact ? 5 : 12)
            .accessibilityHidden(true)
    }
}

/// The window is an inset in the large, delivered book on the desk.
/// The embroidered cat underneath remains visible until PhotoKit succeeds.
private struct AlbumCoverWindow: View {
    let photo: PhotoPresentation
    let annual: Bool
    let unit: CGFloat
    @EnvironmentObject private var preview: PhotoAssetImageLoader

    var body: some View {
        AlbumWindowPrint(photo: photo, annual: annual, unit: unit, preview: preview)
            .task(id: ObjectIdentifier(preview)) { await preview.prepareWindow(photo) }
    }
}

/// Freeze only the exact matching image for this render pass. Do not retain
/// a transitioning layer with an old photo when the current scope changes.
struct AlbumWindowPrint: View {
    let picture: UIImage?
    let annual: Bool
    let unit: CGFloat

    @MainActor init(photo: PhotoPresentation, annual: Bool, unit: CGFloat, preview: PhotoAssetImageLoader) {
        self.picture = preview.windowImage(for: photo)
        self.annual = annual
        self.unit = unit
    }

    private var trim: LinearGradient {
        let foil = annual ? AlbumJacket.gold : Color(red: 0.50, green: 0.59, blue: 0.66)
        let edge = annual ? Color(red: 0.62, green: 0.41, blue: 0.21) : AlbumJacket.navy
        return LinearGradient(colors: [edge, foil, edge, foil, edge, foil], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        let arch = UnevenRoundedRectangle(topLeadingRadius: 243 * unit, bottomLeadingRadius: 4 * unit,
                                         bottomTrailingRadius: 4 * unit, topTrailingRadius: 243 * unit,
                                         style: .circular)
        Color.clear
            .frame(width: 486 * unit, height: 493 * unit)
            .overlay {
                if let image = picture {
                    ZStack {
                        arch.fill(trim)
                        arch.fill(annual ? Color.black : Color.white.opacity(0.8)).padding(3 * unit)
                        Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }
                            .clipShape(arch)
                            .overlay { arch.strokeBorder(trim, lineWidth: 2 * unit) }
                            .padding(12 * unit)
                    }
                    .overlay(alignment: .bottom) {
                        Capsule().fill(trim).frame(width: 506 * unit, height: 8 * unit)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 2 * unit, y: 2 * unit)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct NextBookMessage: View {
    let progress: AlbumMonthProgress

    var body: some View {
        Text(progress.progressTitle)
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("album-month-progress")
    }
}

/// A finished, owned month can be a single dated print. Keep the same
/// arrival overlay, access check and transition as the cloth-bound books.
private struct AlbumKeepsake: View {
    let photo: PhotoPresentation
    let count: Int

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let paper = Color(red: 1, green: 0.986, blue: 0.956)
            ZStack {
                LinearGradient(colors: [Color(red: 0.96, green: 0.92, blue: 0.86),
                                        Color(red: 0.89, green: 0.81, blue: 0.72)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if count > 1 {
                    paper.frame(width: w * 0.81, height: h * 0.84)
                        .rotationEffect(.degrees(3))
                        .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                }
                VStack(spacing: 0) {
                    PhotoAssetImageView(localIdentifier: photo.localIdentifier,
                                        catBoundingBox: photo.catBoundingBox,
                                        targetPixelSize: CGSize(width: 900, height: 1100),
                                        targetAspectRatio: 0.86, networkAccessAllowed: false)
                        .id(photo.localIdentifier)
                        .frame(width: w * 0.74, height: h * 0.69)
                        .clipped()
                    HStack {
                        if let date = photo.creationDate {
                            let parts = Calendar.nekoGregorian.dateComponents([.year, .month, .day], from: date)
                            let month = parts.month ?? 0
                            let year = parts.year ?? 0
                            Text(verbatim: count == 1
                                ? AlbumPrototype.printDate(year: year, month: month, day: parts.day ?? 0)
                                : String(format: NSLocalizedString("%@年%@月", comment: ""), String(year), NekoDisplayLocale.monthName(month)))
                        }
                        Spacer(minLength: 4)
                        if count > 1 {
                            Text(verbatim: String(format: NSLocalizedString("%@枚をめくる ›", comment: ""), NekoDisplayLocale.photoQuantityArgument(String(count))))
                        } else {
                            Image(systemName: "cat.fill").accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: max(13, w * 0.043), design: .serif))
                    .foregroundStyle(AlbumJacket.navy)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: w * 0.72, height: h * 0.12)
                }
                .padding(.top, h * 0.035)
                .padding(.horizontal, w * 0.04)
                .background(paper)
                .shadow(color: .black.opacity(0.2), radius: 7, x: 2, y: 6)
                .rotationEffect(.degrees(count > 1 ? -1.5 : 0))
            }
        }
        .accessibilityIdentifier("album-month-print")
    }
}

/// The tabletop belongs to the shelf and stays still around the preview.
/// Only the cloth or paper itself is ever inside the system page curl.
private struct AlbumJacket: View {
    enum Placement { case desk, compact, pending, reader }

    let year: Int
    let month: Int?
    let names: String
    var placement: Placement = .desk
    var window: PhotoPresentation? = nil

    static let gold = Color(red: 0.98, green: 0.85, blue: 0.64)
    static let navy = Color(red: 0.11, green: 0.20, blue: 0.31)
    private var compact: Bool { placement == .compact }
    private var annual: Bool { month == nil }
    private var asset: String { annual ? "album-year-linen" : "album-month-linen" }
    private var title: String {
        guard let month else { return String(year) }
        return compact ? AlbumPrototype.shelfMonthTitle(month)
            : String(format: NSLocalizedString("%@月", comment: ""), AlbumPrototype.monthName(month))
    }
    private var subtitle: String { annual ? String(format: NSLocalizedString("%@の一年", comment: ""), names) : names }

    // Tint only the cloth layer. Keep the desk, lettering and cats in their
    // own colors. The same month keeps its binding throughout the app.
    private var clothTint: Color? {
        switch month {
        case 1, 8: Color(red: 0.91, green: 0.94, blue: 0.97)
        case 2, 6: Color(red: 0.96, green: 0.89, blue: 1)
        case 3, 9: Color(red: 1, green: 0.87, blue: 0.88)
        case 4, 7, 10: Color(red: 0.89, green: 0.97, blue: 0.85)
        case 11: Color(red: 1, green: 0.81, blue: 0.68)
        default: nil
        }
    }

    @ViewBuilder private var linen: some View {
        let image = Image(asset).resizable()
        if let clothTint {
            image.saturation(0).brightness(month == 11 ? 0.17 : 0.08).colorMultiply(clothTint)
        } else {
            image
        }
    }

    // 1122 × 1402 artwork. Keep the vignette undistorted on tall phones.
    // The full book uses the entire native page, without the desk or shadow.
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            // On the desk the binding shifts the print axis 18 artwork units
            // right. In the reader crop equally around the embroidered window.
            let reader = placement == .reader
            let spine: CGFloat = 18
            let s = max(w / (reader ? 900 - 2 * spine : 900), h / 1168)
            let u = min(w / 900, h / 1168)
            let center = w / 2 + (reader ? 0 : spine * s)
            // Tracking includes a trailing gap. Balance it around the visible
            // letters, plus the generous right side bearing of the final 月.
            let tracking: CGFloat = annual ? 9 : 4
            let titleInset: CGFloat = annual || NekoDisplayLocale.usesEnglish ? 0 : 9
            ZStack(alignment: .topLeading) {
                linen
                    .frame(width: 1122 * s, height: 1402 * s)
                    // The arch in both 1122-wide originals is at x = 568.
                    .position(x: center - 7 * s, y: h / 2 + 12 * s)
                    .accessibilityHidden(true)
                if let window {
                    AlbumCoverWindow(photo: window, annual: annual, unit: u)
                        .id(window)
                        .position(x: center, y: h * 0.488)
                }
                if !annual && (!compact || year != Calendar.nekoGregorian.component(.year, from: Date())) {
                    Text(verbatim: String(year))
                        .font(.system(size: (compact ? 104 : 47) * u, design: .serif)).tracking(11 * u)
                        .offset(x: reader ? 5.5 * u : 0)
                        .position(x: center, y: h * (window == nil ? 0.16 : 0.09))
                }
                Text(verbatim: title)
                    .font(.system(size: (compact ? 158 : window == nil ? 125 : 106) * u, design: .serif))
                    .tracking(tracking * u)
                    .minimumScaleFactor(0.58)
                    .frame(maxWidth: w * 0.83)
                    .offset(x: reader ? (tracking / 2 + titleInset) * u : 0)
                    .position(x: center, y: h * (compact ? 0.31 : window != nil ? 0.185 : annual ? 0.245 : 0.275))
                if !compact {
                    Text(verbatim: subtitle)
                        .font(.system(size: 47 * u, design: .serif))
                        .tracking(5 * u)
                        .minimumScaleFactor(0.7)
                        .frame(width: w * 0.8)
                        .offset(x: reader ? 2.5 * u : 0)
                        .position(x: center, y: h * 0.79)
                    if placement == .desk {
                        Text("ねこのまど")
                            .font(.system(size: 31 * u, design: .serif)).tracking(7 * u)
                            .position(x: center, y: h * 0.914)
                    }
                }
            }
            .lineLimit(1)
            .foregroundStyle(annual ? Self.gold : Self.navy)
            .frame(width: w, height: h)
            .clipped()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: AlbumPrototype.coverTitle(year: year, month: month) + NSLocalizedString("、", comment: "") + subtitle))
    }

    // Extend the tint to the sewn edge as well. The curling page stays inset
    // so it never takes the tabletop with it.
    func onDesk<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let page = content()
        return Image(asset).resizable().aspectRatio(1122.0 / 1402.0, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let u = proxy.size.width / 1122
                    if clothTint != nil {
                        linen.frame(width: proxy.size.width, height: proxy.size.height)
                            .mask {
                                RoundedRectangle(cornerRadius: 22 * u)
                                    .frame(width: 910 * u, height: 1178 * u)
                                    .position(x: 550 * u, y: 689 * u)
                            }
                            .accessibilityHidden(true)
                    }
                    page
                        .frame(width: 900 * u, height: 1168 * u)
                        .clipShape(RoundedRectangle(cornerRadius: 16 * u))
                        .position(x: 550 * u, y: 689 * u)
                }
            }
    }
}

/// Only the annual reader supplies this proposal. Never substitute a different
/// pet if the photo from the shelf is absent from the edited book.
struct AnnualPaperIdea {
    let year: Int
    let names: String
    let window: PhotoPresentation?

    init?<L: BookLeaf>(year: Int, names: String, shelfWindow: PhotoPresentation?, leaves: [L]) {
        let prints = leaves.filter { !$0.isSummary }.flatMap(\.prints)
        guard Set(prints.map(\.id)).count >= 9 else { return nil }
        self.year = year
        self.names = names
        self.window = shelfWindow.flatMap { candidate in
            prints.first { $0 == candidate }
        }
    }
}

/// A separate, short-lived loader keeps this preview independent of the
/// featured year on the shelf, even if an older year is being considered.
struct AnnualPaperJacket: View {
    let idea: AnnualPaperIdea
    @Environment(\.scenePhase) private var phase
    @State private var loader = PhotoAssetImageLoader(isAlbumWindow: true)

    var body: some View {
        // The loader rechecks authorization before fetching a real PHAsset.
        let window = phase == .active ? idea.window : nil
        let jacket = AlbumJacket(year: idea.year, month: nil, names: idea.names, window: window)
        VStack(spacing: 8) {
            jacket.onDesk { jacket }
                .environmentObject(loader)
                .frame(maxWidth: 188)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: String(format: NSLocalizedString("%@年、%@の一年の表紙案", comment: ""), String(idea.year), idea.names)))
            if idea.window == nil {
                Text("本棚の写真が含まれていないため、刺繍の表紙で表示しています。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onDisappear { loader.cancel() }
        .onChange(of: phase) { _, next in
            if next != .active { invalidate() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .photoLibraryContentDidChange)) { _ in
            invalidate()
        }
    }

    private func invalidate() {
        loader.cancel()
        loader = PhotoAssetImageLoader(isAlbumWindow: true)
    }
}

private struct AlbumPaper: View {
    var body: some View {
        GeometryReader { proxy in
            // Only ivory paper, its gutter and the outer edge. Stretch the
            // blank stock, never a photo or a printed caption.
            Image("monthly-preview-paper").resizable()
                .frame(width: proxy.size.width * 1122 / 900, height: proxy.size.height * 1402 / 1168)
                .offset(x: -proxy.size.width * 100 / 900, y: -proxy.size.height * 111 / 1168)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// A binding and sample print made with the photo just tried on the Home
/// Screen. It is not a delivered work and never creates or opens a book.
struct OnboardingAlbumSample: View {
    let photo: PhotoPresentation
    let date: Date
    @State private var unavailable = false

    var body: some View {
        let calendar = Calendar.nekoGregorian
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        let year = calendar.component(.year, from: date)
        ZStack {
            NekoPalette.cream
            GeometryReader { proxy in
                let u = proxy.size.width / 2100
                let jacket = AlbumJacket(year: year, month: month, names: "", placement: .compact)
                jacket
                    .frame(width: 795 * u, height: 1032 * u)
                    .clipShape(RoundedRectangle(cornerRadius: 20 * u))
                    .shadow(color: .black.opacity(0.22), radius: 36 * u, x: 14 * u, y: 36 * u)
                    .rotationEffect(.degrees(-7))
                    .position(x: 565 * u, y: 674 * u)
                ZStack {
                    AlbumPaper()
                    if unavailable {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    } else {
                        PhotoAssetImageView(localIdentifier: photo.localIdentifier,
                                            targetPixelSize: CGSize(width: 820, height: 1040),
                                            showsFullImage: true, networkAccessAllowed: false,
                                            backdrop: .clear, onLoadResult: { unavailable = !$0 })
                            .frame(width: 728 * u, height: 884 * u)
                            .position(x: 459 * u, y: 524 * u)
                    }
                    HStack(spacing: 40 * u) {
                        Text(verbatim: NekoDisplayLocale.usesEnglish ? NekoDisplayLocale.englishDay(month: month, day: day)
                         : String(format: NSLocalizedString("%@月%@日", comment: ""), String(month), String(day)))
                        Rectangle().frame(height: 3 * u).opacity(0.4)
                        Text(verbatim: "01")
                    }
                    .font(.system(size: 50 * u, design: .serif))
                    .foregroundStyle(AlbumJacket.navy)
                    .frame(width: 728 * u)
                    .position(x: 459 * u, y: 1045 * u)
                }
                .frame(width: 880 * u, height: 1142 * u)
                .clipShape(RoundedRectangle(cornerRadius: 18 * u))
                .shadow(color: .black.opacity(0.2), radius: 36 * u, x: 12 * u, y: 32 * u)
                .rotationEffect(.degrees(4))
                .position(x: 1510 * u, y: 664 * u)
            }
        }
        .aspectRatio(2100.0 / 1350.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(unavailable ? NSLocalizedString("写真を読み込めませんでした", comment: "")
                            : String(format: NSLocalizedString("アルバムの見本、選んだ写真、%@", comment: ""),
                                     NekoDisplayLocale.usesEnglish ? NekoDisplayLocale.englishDay(month: month, day: day) : "\(month)月\(day)日"))
        .accessibilityIdentifier("initial-book-sample")
    }
}

enum BookPreviewKey: Hashable {
    case monthly(MonthlyStoryPreparationKey)
    case annual(YearStoryPreparationKey)

    init(letter: MonthlyWindowPresentation, catPhotos: [PhotoPresentation],
         assignments: [String: Set<String>], profileNames: [String: String]) {
        self = .monthly(.init(letter: letter, catPhotos: catPhotos, assignments: assignments, profileNames: profileNames))
    }

    var offerLine: String {
        if case let .monthly(key) = self, key.letter.photos.count == 1 {
            return NSLocalizedString("Plusで、この一枚を大きく見られます。", comment: "")
        }
        return NSLocalizedString("続きはPlusで読めます。", comment: "")
    }

    @MainActor
    func prepare() async -> AlbumFirstSpread? {
        switch self {
        case let .monthly(key):
            guard let result = await MonthlyStoryView.prepare(key), !Task.isCancelled else { return nil }
            return AlbumFirstSpread(pages: result.pages, year: key.letter.yearNumber, month: key.letter.monthNumber)
        case let .annual(key):
            return AlbumFirstSpread(year: key)
        }
    }
}

/// A photo-free cover and just the first inside photograph. No Live Photo,
/// share action, review request or "book opened" flag in either sample.
@MainActor
struct AlbumFirstSpread {
    let year: Int
    let month: Int?
    let names: String
    let photo: PhotoPresentation
    let caption: String?

    init?(pages: [MonthlyStoryView.Page], year: Int, month: Int) {
        guard case let .cover(photo, names)? = pages.first else { return nil }
        let date = MonthlyBookView.date(photo)
        self.year = year
        self.month = month
        self.names = names
        self.photo = photo
        self.caption = date
    }

    init?(year key: YearStoryPreparationKey) {
        let photos = AlbumPrototype.photos(inYear: key.year, from: key.library.catPhotos)
        guard let first = AlbumPrototype.yearPages(key.year, photos: photos).first,
              let lead = first.photos.first else { return nil }
        year = key.year
        month = nil
        names = AlbumPrototype.bookNames(for: photos, assignments: key.library.assignments,
                                         profileNames: key.library.profileNames).inSentence
        photo = lead
        caption = String(format: NSLocalizedString("%@月", comment: ""), AlbumPrototype.monthName(first.month))
    }
}

private struct AlbumFirstSpreadView: View {
    let key: BookPreviewKey
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spread: AlbumFirstSpread?
    @State private var finished = false
    @State private var failed = false
    // The cover was already on the shelf. Open at the single sample page,
    // retaining the native curl back to its cloth cover.
    @State private var index = 1

    var body: some View {
        VStack(spacing: 0) {
            if let spread, !failed {
                let jacket = AlbumJacket(year: spread.year, month: spread.month, names: spread.names)
                jacket.onDesk {
                    if reduceMotion {
                        leaf(spread, jacket: jacket, cover: index == 0)
                    } else {
                        PageCurlView(pages: [leaf(spread, jacket: jacket, cover: true),
                                             leaf(spread, jacket: jacket, cover: false)], index: $index)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(index == 0 ? AlbumPrototype.coverTitle(year: spread.year, month: spread.month)
                                     : String(format: NSLocalizedString("1ページ目、%@", comment: ""), spread.caption ?? NSLocalizedString("猫の写真", comment: "")))
                Button {
                    index = index == 0 ? 1 : 0
                } label: {
                    HStack(spacing: 12) {
                        if index == 1 { Image(systemName: "arrow.left") }
                        Text(index == 0 ? NSLocalizedString("1ページ目を開く", comment: "") : NSLocalizedString("表紙に戻る", comment: ""))
                        if index == 0 { Image(systemName: "arrow.right") }
                    }
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .padding(.vertical, 8)
                .accessibilityIdentifier("album-preview-turn")
                Divider().padding(.horizontal, 18)
            } else if finished {
                Text("今は見本を表示できません。")
                    .font(.subheadline).foregroundStyle(.secondary).padding()
            } else {
                ProgressView("見本を準備しています…").padding()
            }
        }
        .accessibilityIdentifier("album-first-spread")
        .task(id: key) {
            let prepared = await key.prepare()
            guard !Task.isCancelled else { return }
            spread = prepared
            finished = true
        }
    }

    @ViewBuilder private func leaf(_ spread: AlbumFirstSpread, jacket: AlbumJacket, cover: Bool) -> some View {
        if cover {
            jacket
        } else {
            GeometryReader { proxy in
                let u = proxy.size.width / 900
                ZStack {
                    AlbumPaper()
                    PhotoAssetImageView(localIdentifier: spread.photo.localIdentifier,
                                        targetPixelSize: CGSize(width: 1024, height: 1280),
                                        showsFullImage: true, networkAccessAllowed: false, backdrop: .clear,
                                        onLoadResult: { if !$0 { failed = true } })
                        .frame(width: 770 * u, height: 970 * u)
                        .position(x: 466 * u, y: 559 * u)
                    HStack(spacing: 45 * u) {
                        if let caption = spread.caption { Text(verbatim: caption) }
                        Rectangle().frame(height: 2 * u).opacity(0.45)
                        Text(verbatim: "01")
                    }
                    .font(.system(size: 43 * u, design: .serif))
                    .foregroundStyle(AlbumJacket.navy)
                    .frame(width: 727 * u)
                    .position(x: 461 * u, y: 1091 * u)
                }
            }
        }
    }
}

/// Owned works open the full reader. A locked book previews one page,
/// while unverified accounts still get the restore-only notice.
struct AlbumWorkGate<Content: View>: View {
    let month: Int?
    let arrival: Date
    /// The year's work (month nil): its own line, not the seasonal movie's.
    var year: Int? = nil
    /// The work's cover, shown at the top of the Plus screen.
    var cover: PhotoPresentation? = nil
    var sample: BookPreviewKey? = nil
    @ViewBuilder let content: () -> Content
    @State private var reading = BookReadingPosition()
    @Environment(\.membershipAccess) private var access
    @Environment(\.dismiss) private var dismiss
    @Environment(\.plusOfferPhoto) private var placePhoto

    private var coverPhoto: PlusOfferPhoto? {
        cover.map { PlusOfferPhoto(localIdentifier: $0.localIdentifier, catBoundingBox: $0.catBoundingBox) }
            ?? placePhoto
    }

    private var yearReason: String? {
        year.map { String(format: NSLocalizedString("%@年の作品ができています。Plusで開けます。", comment: ""), "\(String($0))") }
    }

    var body: some View {
        let decision = access.workDecision(arrival: arrival)
        if decision == .allowed {
            content().environment(reading)
        } else {
            NavigationStack {
                Group {
                    let prompt = PlusOfferPrompt(context: .monthlySummary(month: month), decision: decision,
                                                 presentsImmediately: sample == nil,
                                                 bookSampleLine: sample?.offerLine,
                                                 reasonOverride: yearReason, onDeclined: { dismiss() })
                        .environment(\.plusOfferPhoto, coverPhoto)
                    if let sample {
                        GeometryReader { space in
                            // Keep room for the page control, explanation and price button on a short phone.
                            // Scroll remains available for large text and landscape.
                            let coverWidth = max(190, (space.size.height - 220) * 1122 / 1402)
                            ScrollView {
                                VStack(spacing: 0) {
                                    if decision == .membershipRequired {
                                        AlbumFirstSpreadView(key: sample).id(sample)
                                            .frame(maxWidth: coverWidth)
                                    }
                                    prompt
                                }
                                .frame(maxWidth: 520)
                                .frame(maxWidth: .infinity)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        }
                        .navigationTitle(decision == .membershipRequired ? NSLocalizedString("試し読み", comment: "") : "")
                        .navigationBarTitleDisplayMode(.inline)
                    } else {
                        prompt
                    }
                }
                    // 11/22 (⑦): the cover led here, so the work notices come again.
                    .onAppear { AlbumArrivalNotice.noteOpened() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .toolbar {
                        // A sheet that is only read closes with the × at the
                        // top right, as the Plus screen does (11/11).
                        ToolbarItem(placement: .topBarTrailing) {
                            SheetCloseButton { dismiss() }
                        }
                    }
            }
            .accessibilityIdentifier("album-work-plus-gate")
        }
    }
}

private extension View {
    /// iOS 18: the card a work opens from, so it can zoom back into it.
    @ViewBuilder func zoomSource(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) { matchedTransitionSource(id: id, in: namespace) } else { self }
    }

    /// iOS 18: open out of the card and close back into it, as in Photos.
    @ViewBuilder func zoomTransition(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }
}

/// これまでの作品: one level below the album. Covers by year, the month
/// written on each, seasonal movies after them.
struct PastWorksView: View {
    let letters: [MonthlyWindowPresentation]
    var years: [Int] = []
    let movies: [SeasonalMovieArchiveRecord]
    let catPhotos: [PhotoPresentation]
    let assignments: [String: Set<String>]
    let profileNames: [String: String]
    let openMovie: (SeasonalMoviePeriodID) -> Void

    @State private var story: MonthlyWindowPresentation?
    @State private var yearStory: AlbumPrototypeView.YearStory?
    @Namespace private var zoom
    @Environment(\.membershipAccess) private var membershipAccess
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    /// Same condition as the album's lead card (11/7).
    private func workNeedsPlus(_ arrival: Date) -> Bool {
        membershipAccess.workDecision(arrival: arrival) == .membershipRequired
    }

    private func previewSuffix(_ arrival: Date) -> String {
        workNeedsPlus(arrival) ? NSLocalizedString("、表紙と最初の1ページを見る", comment: "") : ""
    }
    private func plusSuffix(_ arrival: Date) -> String { workNeedsPlus(arrival) ? NSLocalizedString("、Plusでひらく", comment: "") : "" }

    private var shelves: [Int] {
        Array(Set(letters.map(\.yearNumber)).union(years)).sorted(by: >)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(shelves, id: \.self) { year in
                    let books = letters.filter { $0.yearNumber == year }
                    Text(verbatim: String(year))
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    if years.contains(year) {
                        Button { yearStory = .init(year: year) } label: {
                            yearRow(year)
                                .zoomSource(YearStoryView.periodIdentifier(year), in: zoom)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: String(format: NSLocalizedString("%@年の作品", comment: ""), "\(year)") + previewSuffix(AlbumPrototype.yearArrivalDate(year) ?? .distantFuture)))
                    }
                    // A month without a work takes no place on the shelf.
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(books.sorted { $0.monthNumber < $1.monthNumber }) { letter in
                            Button { story = letter } label: {
                                Color.clear.aspectRatio(0.75, contentMode: .fit)
                                    .overlay { AlbumJacket(year: year, month: letter.monthNumber, names: "", placement: .compact) }
                                    .overlay(alignment: .topTrailing) {
                                        if workNeedsPlus(letter.workArrivalDate) { AlbumPlusMark(compact: true) }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .scrollTransition(.animated(.smooth)) { content, phase in
                                        content.opacity(phase.isIdentity ? 1 : 0.55)
                                            .scaleEffect(phase.isIdentity ? 1 : 0.94)
                                    }
                                    .zoomSource(letter.periodIdentifier, in: zoom)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(letter.accessibilityTitle + previewSuffix(letter.workArrivalDate))
                        }
                    }
                }
                if !movies.isEmpty {
                    Text("季節のムービー")
                        .font(.system(.title3, design: .serif).weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(movies) { record in
                            let movie = record.effectivePresentation
                            Button { openMovie(record.periodID) } label: {
                                cover(movie.scenes.first.map {
                                    PhotoPresentation(localIdentifier: $0.localIdentifier, catBoundingBox: $0.catBoundingBox)
                                }, title: movie.periodTitle, arrival: movie.quarterEnd, isMovie: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(format: NSLocalizedString("%@の季節のムービー", comment: ""), "\(movie.periodTitle)") + plusSuffix(movie.quarterEnd))
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("これまでの作品")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $story) { letter in
            AlbumWorkGate(month: letter.monthNumber, arrival: letter.workArrivalDate, cover: letter.coverPhoto,
                          sample: .init(letter: letter, catPhotos: catPhotos, assignments: assignments,
                                        profileNames: profileNames)) {
                MonthlyStoryView(letter: letter, catPhotos: catPhotos,
                                 assignments: assignments, profileNames: profileNames)
            }
            .zoomTransition(letter.periodIdentifier, in: zoom)
        }
        .fullScreenCover(item: $yearStory) { story in
            AlbumWorkGate(month: nil, arrival: AlbumPrototype.yearArrivalDate(story.year) ?? .distantFuture,
                          year: story.year, sample: .annual(.init(year: story.year, catPhotos: catPhotos,
                                                                  assignments: assignments, profileNames: profileNames))) {
                YearStoryView(year: story.year, catPhotos: catPhotos,
                              assignments: assignments, profileNames: profileNames)
            }
            .zoomTransition(YearStoryView.periodIdentifier(story.year), in: zoom)
        }
    }

    /// The year's work above its shelf: one row, not a thirteenth book.
    private func yearRow(_ year: Int) -> some View {
        let workNeedsPlus = self.workNeedsPlus(AlbumPrototype.yearArrivalDate(year) ?? .distantFuture)
        return HStack(spacing: 12) {
            AlbumJacket(year: year, month: nil, names: "", placement: .compact)
                .frame(width: 44, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(verbatim: String(format: NSLocalizedString("%@年の作品", comment: ""), "\(year)")).font(.system(.subheadline, design: .serif).weight(.bold))
            Spacer()
            if workNeedsPlus { AlbumPlusMark(compact: true) }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func cover(_ photo: PhotoPresentation?, title: String, arrival: Date, isMovie: Bool = false) -> some View {
        shelfCover(photo, title: title, arrival: arrival, isMovie: isMovie)
            .scrollTransition(.animated(.smooth)) { content, phase in
                content
                    .opacity(phase.isIdentity ? 1 : 0.55)
                    .scaleEffect(phase.isIdentity ? 1 : 0.94)
            }
    }

    private func shelfCover(_ photo: PhotoPresentation?, title: String, arrival: Date, isMovie: Bool) -> some View {
        let workNeedsPlus = self.workNeedsPlus(arrival)
        return Color.clear
            .aspectRatio(0.75, contentMode: .fit)
            .overlay {
                if let photo {
                    PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                                        targetPixelSize: CGSize(width: 360, height: 360), targetAspectRatio: 0.75)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if isMovie { Image(systemName: "play.fill").font(.caption2) }
                    Text(verbatim: title).font(.system(.headline, design: .serif).weight(.bold)).lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .topTrailing) {
                if workNeedsPlus { AlbumPlusMark(compact: true) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The monthly story, edited: a cover on the month's own colour, then one
/// photo large, a pair, a trio, last year and this year, the month in numbers,
/// and a card. Pages advance by themselves; tap the sides to move, hold to pause.
struct MonthlyStoryView: View {
    let letter: MonthlyWindowPresentation
    let catPhotos: [PhotoPresentation]
    let assignments: [String: Set<String>]
    let profileNames: [String: String]

#if DEBUG || INTERNAL_PRESENTATION
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pages: [Page] = []
    @State private var backdrop = Color(red: 0.11, green: 0.09, blue: 0.08)
    @State private var index = 0
    @State private var paused = false
    @State private var displayedPreparationKey: MonthlyStoryPreparationKey?
    /// The last page's nine as one picture, for the share sheet.
    @State private var cardShare = StoryCardShareState<UIImage>()
    @AppStorage(AlbumPrototype.slideshowKey) private var opensAsSlideshow = false

#endif
    static let pageSeconds: Double = 5

    enum Page: Hashable {
        case cover(PhotoPresentation, String)
        case single(PhotoPresentation)
        case pair(PhotoPresentation, PhotoPresentation)
        case trio(PhotoPresentation, PhotoPresentation, PhotoPresentation)
        case stats(count: Int, companion: String?)
        case card([PhotoPresentation], String)
    }

#if DEBUG || INTERNAL_PRESENTATION
    private struct AdvanceKey: Hashable { let index: Int; let paused: Bool; let count: Int }

    private var preparationKey: MonthlyStoryPreparationKey {
        .init(letter: letter, catPhotos: catPhotos, assignments: assignments, profileNames: profileNames)
    }

    private var currentPageCount: Int {
        displayedPreparationKey == preparationKey ? pages.count : 0
    }

    /// The card on screen now, if the last page is showing.
    private var shownCard: (photos: [PhotoPresentation], names: String)? {
        guard currentPageCount > 0, pages.indices.contains(index),
              case let .card(photos, names) = pages[index] else { return nil }
        return (photos, names)
    }

    private var cardShareInput: StoryCardShareInput? {
        guard let card = shownCard else { return nil }
        return .init(library: preparationKey.library, periodIdentifier: letter.periodIdentifier,
                     photos: card.photos, title: "\(card.names)　\(cardTitle(card.photos.count))")
    }

    /// 「10月の9枚」: the app's nines are named by when, the user's own by 自慢.
    private func cardTitle(_ count: Int) -> String { String(format: NSLocalizedString("%@月の%@枚", comment: ""), AlbumPrototype.monthName(letter.monthNumber), NekoDisplayLocale.photoQuantityArgument(String(count))) }

#endif
    var body: some View {
#if DEBUG || INTERNAL_PRESENTATION
        if !opensAsSlideshow || letter.availableSceneCount < MonthlyWindowBuilder.fullBookSceneCount {
            MonthlyBookView(letter: letter, catPhotos: catPhotos,
                            assignments: assignments, profileNames: profileNames)
        } else {
            storyBody
        }
#else
        MonthlyBookView(letter: letter, catPhotos: catPhotos,
                        assignments: assignments, profileNames: profileNames)
#endif
    }

#if DEBUG || INTERNAL_PRESENTATION
    private var storyBody: some View {
        ZStack {
            backdrop.ignoresSafeArea()
            if displayedPreparationKey == preparationKey, pages.indices.contains(index) {
                pageView(pages[index])
                    .id(index)
                    .transition(.opacity)
                    .onAppear { AlbumPrototype.markOpened(letter.periodIdentifier) }
            } else if displayedPreparationKey == preparationKey {
                ContentUnavailableView {
                    Label("この作品は開けません", systemImage: "photo.stack")
                } description: {
                    Text("写真へのアクセスと表示する写真の設定を確認してください。")
                } actions: {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { move(-1) }
                    .accessibilityLabel("前のページ")
                    .accessibilityAddTraits(.isButton)
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { move(1) }
                    .accessibilityLabel("次のページ")
                    .accessibilityAddTraits(.isButton)
            }
            .onLongPressGesture(minimumDuration: 0.2, perform: {}, onPressingChanged: { paused = $0 })
            .ignoresSafeArea()
            VStack(spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(0..<currentPageCount, id: \.self) { i in
                        Capsule().fill(i <= index ? Color.white : Color.white.opacity(0.3)).frame(height: 2.5)
                    }
                }
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("閉じる")
                }
                Spacer()
                if let cardImage = cardShare.image(for: cardShareInput), let card = shownCard {
                    let title = String(format: NSLocalizedString("%@の%@", comment: ""), card.names, cardTitle(card.photos.count))
                    // 11/7: 「共有」, the one word for every share button (was 「画像を書き出す」).
                    ShareLink(item: Image(uiImage: cardImage),
                              preview: SharePreview(title, image: Image(uiImage: cardImage))) {
                        Label("画像を共有", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 16)
                    .accessibilityIdentifier("monthly-story-share")
                }
            }
            .padding(.horizontal, 14)
        }
        .statusBarHidden()
        .accessibilityIdentifier("monthly-story")
        .task(id: preparationKey) { await build(preparationKey) }
        .task(id: AdvanceKey(index: index, paused: paused, count: currentPageCount)) {
            // VoiceOver readers turn pages themselves; never move under them.
            // Under Reduce Motion the pages wait for a tap too.
            guard !paused, !reduceMotion, !UIAccessibility.isVoiceOverRunning, index + 1 < currentPageCount else { return }
            try? await Task.sleep(for: .seconds(Self.pageSeconds))
            guard !Task.isCancelled else { return }
            move(1)
        }
        .task(id: cardShareInput) {
            guard let request = cardShare.begin(cardShareInput) else { return }
            var images: [UIImage] = []
            for photo in request.input.photos.prefix(9) {
                guard !Task.isCancelled else { return }
                if let image = await Self.thumbnail(photo.localIdentifier, side: 600) { images.append(image) }
            }
            guard !Task.isCancelled else { return }
            cardShare.complete(BestNineComposer.image(images, title: nil),
                               for: request, isCancelled: Task.isCancelled)
        }
    }

    private func move(_ step: Int) {
        let next = index + step
        guard displayedPreparationKey == preparationKey, pages.indices.contains(next) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { index = next }
    }

    // MARK: Building the pages

    private func build(_ key: MonthlyStoryPreparationKey) async {
        // 11/21: an overtaken build tries again, and the wait always ends.
        var prepared: (pages: [Page], backdrop: Color?)?
        for _ in 0..<3 where prepared == nil {
            prepared = await Self.prepare(key)
            guard !Task.isCancelled else { return }
        }
        let result = prepared ?? (pages: [], backdrop: nil)
        // The body also compares this key to its current inputs, so an old
        // completion cannot expose an old photo while SwiftUI replaces a task.
        withAnimation(.easeOut(duration: 0.3)) {
            backdrop = result.backdrop ?? Color(red: 0.11, green: 0.09, blue: 0.08)
            pages = result.pages
            index = 0
            paused = false
            displayedPreparationKey = key
        }
    }

#endif
    private typealias Prepared = (pages: [Page], backdrop: Color?)
    private static var prepared = MonthlyStoryPreparationCache<Prepared>()

    /// Keep the preview's opening print and the closing card's selection.
    /// Only the prints between them use shooting order. Equal dates keep rank.
    static func printPages(for picked: [PhotoPresentation], names: String,
                           assignments: [String: Set<String>], hashes: [String: UInt64]) -> [Page] {
        guard let lead = picked.first else { return [] }
        if picked.count < MonthlyWindowBuilder.fullBookSceneCount {
            return [.cover(lead, names)] + picked.dropFirst().map(Page.single)
        }
        let prints = [lead] + picked.dropFirst().sorted {
            ($0.creationDate ?? .distantFuture) < ($1.creationDate ?? .distantFuture)
        }
        var pages: [Page] = [.cover(lead, names)]
        // At most one sequence. Each half gets its own turn, never the
        // top and bottom of a single page. End on an uncropped print.
        var singles: Set<Int> = [prints.count - 1]
        for i in prints.indices.dropFirst() {
            let a = prints[i - 1], b = prints[i]
            guard let start = a.creationDate, let end = b.creationDate,
                  end > start, end.timeIntervalSince(start) <= 12,
                  Calendar.nekoGregorian.isDate(start, inSameDayAs: end),
                  a.isConfidentCat, b.isConfidentCat, a.detectedCatCount > 0,
                  a.detectedCatCount == b.detectedCatCount,
                  a.albumContainsPerson != true, b.albumContainsPerson != true,
                  assignments[a.id, default: []] == assignments[b.id, default: []],
                  let left = hashes[a.id], let right = hashes[b.id] else { continue }
            // A small change is likely a duplicate, a large one a cut.
            guard (6...22).contains((left ^ right).nonzeroBitCount) else { continue }
            singles.formUnion([i - 1, i])
            break
        }
        var i = 1
        while i < prints.count {
            if i + 1 >= prints.count || singles.contains(i) || singles.contains(i + 1) {
                pages.append(.single(prints[i]))
                i += 1
            } else if i + 2 >= prints.count || singles.contains(i + 2) {
                pages.append(.pair(prints[i], prints[i + 1]))
                i += 2
            } else {
                pages.append(.trio(prints[i], prints[i + 1], prints[i + 2]))
                i += 3
            }
        }
        return pages
    }

    /// Builds (or returns) a month's pages. The album calls this ahead of time
    /// for the newest work; thumbnails are read in parallel, not one by one.
    static func prepare(_ key: MonthlyStoryPreparationKey) async -> (pages: [Page], backdrop: Color?)? {
        guard !Task.isCancelled else { return nil }
        let ticket = prepared.begin(key)
        if let cached = prepared.cached(for: ticket) { return cached }
        let letter = key.letter
        let catPhotos = key.library.catPhotos
        let assignments = key.library.assignments
        let profileNames = key.library.profileNames
        let month = AlbumPrototype.photos(in: letter.monthStart, from: catPhotos)
        // Only current scoped/readable photos may be requested. A stale route
        // must not restore its old IDs when this month becomes unavailable.
        let builder = MonthlyWindowBuilder()
        let scenes = Calendar.nekoGregorian.dateInterval(of: .month, for: letter.monthStart)
            .map { builder.scenes(from: month, in: $0) } ?? []
        let source = MonthlyWindowBuilder.printCandidates(scenes)
        // Look at the best candidates themselves: sharp and well lit beats blurred or dark.
        let candidates = Array(AlbumPrototype.ranked(source).prefix(24))
        var thumbnails: [String: UIImage] = [:]
        await withTaskGroup(of: (String, UIImage?).self) { group in
            for photo in candidates {
                group.addTask { (photo.localIdentifier, await Self.thumbnail(photo.localIdentifier)) }
            }
            for await (id, image) in group { if let image { thumbnails[id] = image } }
        }
        guard !Task.isCancelled, prepared.isCurrent(ticket) else { return nil }
        var looks: [String: Double] = [:]
        for photo in candidates {
            if let image = thumbnails[photo.localIdentifier],
               let look = ShowcaseRecommender.lookScore(image, catArea: photo.largestCatAreaRatio) {
                looks[photo.localIdentifier] = Double(look)
            }
        }
        let picked: [PhotoPresentation]
        if source.count < MonthlyWindowBuilder.fullBookSceneCount {
            picked = source
        } else {
            picked = AlbumPrototype.pick(candidates, count: 9) { photo in
                AlbumPrototype.score(photo) + 6 * (looks[photo.localIdentifier] ?? 0.4)
            }
        }
        guard let cover = picked.first else {
            let empty: Prepared = ([], nil)
            guard prepared.publish(empty, for: ticket) else { return nil }
            return empty
        }
        let backdrop = thumbnails[cover.localIdentifier].flatMap(averageColor)
        var hashes: [String: UInt64] = [:]
        for photo in picked {
            if let image = thumbnails[photo.id] { hashes[photo.id] = ShowcaseRecommender.imageHash(image) }
        }
        let names = AlbumPrototype.names(for: source, assignments: assignments, profileNames: profileNames)
        var result = printPages(for: picked, names: names, assignments: assignments, hashes: hashes)
        if picked.count >= MonthlyWindowBuilder.fullBookSceneCount {
            var counts: [String: Int] = [:]
            for photo in source { for id in assignments[photo.localIdentifier] ?? [] { counts[id, default: 0] += 1 } }
            let companion = counts.max { $0.value < $1.value }.flatMap { profileNames[$0.key] }
            result.append(.stats(count: month.count, companion: companion))
            result.append(.card(picked, AlbumPrototype.names(for: picked, assignments: assignments,
                                                             profileNames: profileNames)))
        }
        let built = (pages: result, backdrop: backdrop)
        guard prepared.publish(built, for: ticket) else { return nil }
        return built
    }

    static func thumbnail(_ identifier: String, side: CGFloat = 160) async -> UIImage? {
#if DEBUG
        if let image = AppStoreScreenshotFixture.image(for: identifier) { return image }
#endif
        guard AlbumPrototype.canReadPhotos,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        options.resizeMode = .fast
        // 11/20: bounded and cancellable (PhotoKitTimedRequest); a photo that
        // does not come is left out, so the best nine never waits forever.
        return await PhotoKitTimedRequest.image(
            for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill,
            options: options, timeoutSeconds: 8, manager: PhotoAssetImagePipeline.manager)
    }

    /// The photo's average colour, darkened, for the page behind it.
    private static func averageColor(_ image: UIImage) -> Color? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        let shade = 0.55
        return Color(red: Double(pixel[0]) / 255 * shade, green: Double(pixel[1]) / 255 * shade,
                     blue: Double(pixel[2]) / 255 * shade)
    }

#if DEBUG || INTERNAL_PRESENTATION
    // MARK: Pages

    @ViewBuilder private func pageView(_ page: Page) -> some View {
        switch page {
        case let .cover(photo, names):
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 90)
                Color.clear
                    .aspectRatio(0.8, contentMode: .fit)
                    .overlay { tile(photo, aspect: 0.8, pixels: 1000) }
                    .clipped()
                    .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                    .padding(.horizontal, 26)
                Spacer(minLength: 20)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: String(format: NSLocalizedString("%@月", comment: ""), AlbumPrototype.monthName(letter.monthNumber)))
                        .font(.system(size: 56, weight: .bold, design: .serif))
                    Text(verbatim: "\(names)　\(letter.yearNumber)")
                        .font(.footnote.weight(.semibold)).tracking(2).opacity(0.9)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 28)
                .padding(.bottom, 54)
            }
        case let .single(photo):
            KenBurnsPhoto(localIdentifier: photo.localIdentifier, reduceMotion: reduceMotion)
        case let .pair(first, second):
            VStack(spacing: 10) {
                tile(first, aspect: 1.2, pixels: 900)
                tile(second, aspect: 1.2, pixels: 900)
            }
            .padding(.horizontal, 16).padding(.top, 100).padding(.bottom, 80)
        case let .trio(big, top, bottom):
            HStack(spacing: 8) {
                tile(big, aspect: 0.55, pixels: 900)
                VStack(spacing: 8) {
                    tile(top, aspect: 0.8, pixels: 600)
                    tile(bottom, aspect: 0.8, pixels: 600)
                }
            }
            .padding(.horizontal, 16).padding(.top, 100).padding(.bottom, 80)
        case let .stats(count, companion):
            VStack(alignment: .leading, spacing: 22) {
                Spacer()
                stat(String(count), String(format: NSLocalizedString("%@月に撮った猫の写真", comment: ""), AlbumPrototype.monthName(letter.monthNumber)))
                if let companion {
                    stat(companion, NSLocalizedString("いちばん写っていた子", comment: ""), size: 30)
                }
                Spacer()
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30)
        case let .card(photos, names):
            VStack(spacing: 14) {
                Spacer(minLength: 80)
                Text(verbatim: cardTitle(photos.count))
                    .font(.system(size: 34, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                        ForEach(photos) { photo in
                            Color.clear.aspectRatio(1, contentMode: .fit)
                                .overlay { tile(photo, aspect: 1, pixels: 400, rounded: false) }
                                .clipped()
                        }
                    }
                    Text(verbatim: "\(names)　\(letter.yearNumber).\(letter.monthNumber)")
                        .font(.system(.headline, design: .serif))
                        .foregroundStyle(Color(red: 0.17, green: 0.14, blue: 0.12))
                }
                .padding(12)
                .background(Color(red: 0.96, green: 0.95, blue: 0.92), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 24)
                Spacer(minLength: 110)
            }
        }
    }

    private func tile(_ photo: PhotoPresentation, aspect: CGFloat, pixels: CGFloat, rounded: Bool = true) -> some View {
        PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                            targetPixelSize: CGSize(width: pixels, height: pixels), targetAspectRatio: aspect)
            .clipShape(RoundedRectangle(cornerRadius: rounded ? 6 : 0, style: .continuous))
    }

    private func stat(_ value: String, _ caption: String, size: CGFloat = 46) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: value).font(.system(size: size, weight: .bold, design: .serif))
            Text(caption).font(.caption.weight(.semibold)).tracking(1.5).opacity(0.8)
        }
    }
#endif
}

/// A cold-start URL waits here until current Photos and album metadata resolve.
@MainActor
final class AlbumArrivalOpenInbox: ObservableObject {
    static let shared = AlbumArrivalOpenInbox()
    @Published var pending: CloudyWindowAlbumRoute?
    /// A tap on 「作品がとどきました」: just the album tab, where the work waits.
    @Published var showsAlbum = false
}

/// The day a work arrives, said once: 「10月の作品がとどきました」 on the 1st at
/// 9:00, 「2026年の作品がとどきました」 on 12/6. Only for a work that will really
/// come (this month already makes one, this year has its nine). The app asks
/// for notifications once, in the album, when such a work is on its way; until
/// then nothing is set. A tap opens the album.
enum AlbumArrivalNotice {
    static let userInfoKey = "albumArrival"
    /// A notice that waits only for the permission the app has not asked for yet.
    @MainActor private static var waitingForPermission: (month: (start: Date, at: Date)?, year: (year: Int, at: Date)?)?
    /// 11/15: the permission seen when a notice was last to be set. Turned
    /// on later in Settings, the notices are set on the next return to the
    /// app, not only after new photos are read.
    @MainActor private static var scheduleGeneration = 0
    @MainActor private static var permissionWhenSet: UNAuthorizationStatus?
    /// 11/21: the album is on screen, so a notice found to be waiting now asks
    /// there, not only on the next visit to the tab.
    @MainActor private static var albumIsShown = false
    private static let monthID = "album-arrival.month"
    private static let yearID = "album-arrival.year"
#if DEBUG || INTERNAL_PRESENTATION
    private static let tryID = "album-arrival.try"
#endif
    private static let hour = 9
    /// 11/22 (⑦): when the month's notice that is set now will be shown
    /// (seconds since 1970). Written only when the notices are set again.
    static let pendingMonthKey = "albumArrival.month.pending.v1"
    /// Month notices shown since a work was last opened (their times).
    static let unopenedKey = "albumArrival.month.unopened.v1"
    /// Two month notices in a row that led to no work rest the person's work
    /// notices. The album and the Widget's 「作品がとどきました」 stay as they are.
    static let restAfterUnopened = 2

    /// A month notice whose time has passed was shown: it joins the unopened
    /// ones until a work is opened. One still to come is left to `notePending`.
    static func restsAfterShownNotices(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        var unopened = defaults.array(forKey: unopenedKey) as? [Double] ?? []
        if defaults.object(forKey: pendingMonthKey) != nil {
            let at = defaults.double(forKey: pendingMonthKey)
            if now.timeIntervalSince1970 >= at {
                if !unopened.contains(at) {
                    unopened.append(at)
                    defaults.set(unopened, forKey: unopenedKey)
                }
                defaults.removeObject(forKey: pendingMonthKey)
            }
        }
        return unopened.count >= restAfterUnopened
    }

    /// The month notice now set (nil: none). Writes only when it changed.
    static func notePending(_ at: Date?, defaults: UserDefaults = .standard) {
        if let at {
            let value = at.timeIntervalSince1970
            guard defaults.object(forKey: pendingMonthKey) == nil
                    || defaults.double(forKey: pendingMonthKey) != value else { return }
            defaults.set(value, forKey: pendingMonthKey)
        } else if defaults.object(forKey: pendingMonthKey) != nil {
            defaults.removeObject(forKey: pendingMonthKey)
        }
    }

    /// A work was opened, its notice tapped, or its cover led to the Plus
    /// screen: the work notices come again. Writes only when something is kept.
    static func noteOpened(now: Date = Date(), defaults: UserDefaults = .standard) {
        if defaults.object(forKey: pendingMonthKey) != nil,
           now.timeIntervalSince1970 >= defaults.double(forKey: pendingMonthKey) {
            defaults.removeObject(forKey: pendingMonthKey)
        }
        if defaults.object(forKey: unopenedKey) != nil {
            defaults.removeObject(forKey: unopenedKey)
        }
    }

    /// The next 1st at 9:00, and the month whose work it brings.
    static func nextMonthDelivery(after now: Date = Date()) -> (month: Date, at: Date)? {
        let calendar = Calendar.nekoGregorian
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start,
              let firstAt = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: thisMonth) else { return nil }
        if now < firstAt, let previous = calendar.date(byAdding: .month, value: -1, to: thisMonth) {
            return (previous, firstAt)
        }
        guard let next = calendar.date(byAdding: .month, value: 1, to: thisMonth),
              let at = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: next) else { return nil }
        return (thisMonth, at)
    }

    static func yearDelivery(_ year: Int) -> Date? {
        AlbumPrototype.yearArrivalDate(year).flatMap {
            Calendar.nekoGregorian.date(bySettingHour: hour, minute: 0, second: 0, of: $0)
        }
    }

    /// Replaces what was set before; nil takes that notice away.
    @MainActor
    static func schedule(month: (start: Date, at: Date)?, year: (year: Int, at: Date)?) async {
        let center = UNUserNotificationCenter.current()
        scheduleGeneration &+= 1
        let ticket = scheduleGeneration
        waitingForPermission = nil
        // 11/22 (⑦): resting, no work notice is set (nor asked for).
        let resting = restsAfterShownNotices()
        let month = resting ? nil : month
        // The year's work comes once a year: its notice is never rested.
        if month == nil { notePending(nil); center.removePendingNotificationRequests(withIdentifiers: [monthID]) }
        if year == nil { center.removePendingNotificationRequests(withIdentifiers: [yearID]) }
        guard month != nil || year != nil else { permissionWhenSet = nil; return }
        let permission = await center.notificationSettings().authorizationStatus
        guard ticket == scheduleGeneration else { return }
        permissionWhenSet = permission
        if permission == .notDetermined {
            notePending(nil)
            waitingForPermission = (month, year)
            if albumIsShown { Task { await askIfNeeded() } }
            return
        }
        guard [.authorized, .provisional, .ephemeral].contains(permission) else { notePending(nil); return }
        notePending(month?.at)
        if let month, month.at > Date() {
            await add(monthID, monthNotice(month.start), trigger: calendarTrigger(month.at))
        }
        if ticket == scheduleGeneration, let year, year.at > Date() {
            await add(yearID, String(format: NSLocalizedString("%d年の作品がとどきました。", comment: ""), year.year), trigger: calendarTrigger(year.at))
        }
    }

    /// True when a notice waits and the permission changed since it was
    /// last to be set. Nothing to set (or not yet tried): false, no query.
    @MainActor
    static func permissionChangedSinceSet() async -> Bool {
        guard let permissionWhenSet else { return false }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != permissionWhenSet
    }

    /// The album tab is shown: a 「作品がとどきました」 already on the lock
    /// screen has led here, so it is taken away (11/21), and the ask below runs.
    @MainActor
    static func albumAppeared() async {
        albumIsShown = true
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [monthID, yearID])
        await askIfNeeded()
    }

    @MainActor
    static func albumDisappeared() {
        albumIsShown = false
    }

    /// From the album tab: ask once when a work is on its way, then set its
    /// notice. Nothing happens when nothing waits or the answer is known.
    /// Never in the same launch as the first Plus offer (or the review
    /// prompt): if one was shown, the request waits for a later launch (11/12).
    /// Never in the opening that ended the first run (11/24): the person
    /// meets the album before a second permission alert covers it.
    @MainActor
    static func askIfNeeded() async {
        guard let waiting = waitingForPermission,
              !FirstPlusOfferPolicy.promptedThisLaunch else { return }
        if let firstRunEnded = FirstPlusOfferPolicy.dueSince(),
           (FirstPlusOfferPolicy.activeSince ?? .distantPast) <= firstRunEnded { return }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined,
              !FirstPlusOfferPolicy.promptedThisLaunch else { return }
        // Claimed before the system alert, so the Plus offer waits too.
        FirstPlusOfferPolicy.promptedThisLaunch = true
        _ = try? await center.requestAuthorization(options: [.alert])
        await schedule(month: waiting.month, year: waiting.year)
    }

#if DEBUG || INTERNAL_PRESENTATION
    /// Test only: last month's notice in 5 seconds, to see how it reads and
    /// where a tap goes. Asks for notifications the first time. False: not allowed.
    static func tryNow() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert])
        }
        guard await isAllowed(center) else { return false }
        let calendar = Calendar.nekoGregorian
        let last = calendar.date(byAdding: .month, value: -1, to: Date()) ?? Date()
        await add(tryID, monthNotice(last),
                  trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false))
        return true
    }

#endif
    private static func isAllowed(_ center: UNUserNotificationCenter) async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return [UNAuthorizationStatus.authorized, .provisional, .ephemeral].contains(status)
    }

    private static func monthNotice(_ date: Date) -> String {
        let month = Calendar.nekoGregorian.component(.month, from: date)
        let text = NekoDisplayLocale.usesEnglish
            ? date.formatted(.dateTime.month(.wide).locale(Locale(identifier: "en_US"))) : String(month)
        return String(format: NSLocalizedString("%@月の作品がとどきました。", comment: ""), text)
    }

    private static func calendarTrigger(_ date: Date) -> UNCalendarNotificationTrigger {
        // 11/21: 西暦 on both sides, and the components say so. Without a
        // calendar, 和暦 or 仏暦 components (no era) never matched.
        let calendar = Calendar.nekoGregorian
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        parts.calendar = calendar
        parts.timeZone = calendar.timeZone
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }

    /// Text only, as the window notices: no photo, no cat's name.
    private static func add(_ id: String, _ body: String, trigger: UNNotificationTrigger) async {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("ねこのまど", comment: "")
        content.body = body
        content.userInfo = [userInfoKey: true]
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}

/// The year's work: the year large, each month's own photo in turn, the year
/// in numbers, and 「2026年の9枚」 to share. Same hands as the monthly story:
/// pages advance by themselves, tap the sides to move, hold to pause.
struct YearStoryView: View {
    let year: Int
    let catPhotos: [PhotoPresentation]
    let assignments: [String: Set<String>]
    let profileNames: [String: String]

    static func periodIdentifier(_ year: Int) -> String { "Y\(year)" }

    /// Test only: the earlier slideshow, for the year as for the month.
#if DEBUG || INTERNAL_PRESENTATION
    @AppStorage(AlbumPrototype.slideshowKey) private var opensAsSlideshow = false
#endif

    var body: some View {
        let input = YearStoryPreparationKey(year: year, catPhotos: catPhotos,
                                            assignments: assignments, profileNames: profileNames)
#if DEBUG || INTERNAL_PRESENTATION
        if opensAsSlideshow && AlbumPrototype.yearScenes(year, photos: catPhotos).count >= 9 {
            YearStoryContentView(input: input).id(input)
        } else {
            YearBookView(input: input).id(year)
        }
#else
        YearBookView(input: input).id(year)
#endif
    }
}

/// The annual book uses the same paper and page curl as the monthly reader.
private struct YearBookView: View {
    let input: YearStoryPreparationKey
    private var year: Int { input.year }

    enum Leaf: Hashable, BookLeaf {
        case cover
        case month(AlbumPrototype.YearPage)
        case nine([PhotoPresentation])
        case colophon

        var prints: [PhotoPresentation] {
            switch self {
            case .month(let page): page.photos
            case .nine(let photos): photos
            default: []
            }
        }

        func summary(using photos: [PhotoPresentation]) -> Self { .nine(photos) }

        var isSummary: Bool {
            if case .nine = self { return true }
            return false
        }

        func replacing(_ edits: [String: PhotoPresentation]) -> Self {
            guard case .month(let page) = self else { return self }
            return .month(.init(month: page.month, photos: page.photos.map { edits[$0.id] ?? $0 }))
        }
    }

    @Environment(\.dismiss) private var dismiss
    private let originalLeaves: [Leaf]
    @AppStorage private var monthOrder: String
    private var chapters: [Int] {
        BookMonthOrder.resolved(originalLeaves.compactMap { leaf in
            if case .month(let page) = leaf { return page.month }
            return nil
        }, saved: monthOrder)
    }

    private var leaves: [Leaf] {
        guard !monthOrder.isEmpty else { return originalLeaves }
        let pages = originalLeaves.compactMap { leaf -> AlbumPrototype.YearPage? in
            if case .month(let page) = leaf { return page }
            return nil
        }
        let groups = Dictionary(grouping: pages, by: \.month)
        var ordered = chapters.flatMap { groups[$0] ?? [] }.makeIterator()
        return originalLeaves.map { leaf in
            if case .month = leaf, let page = ordered.next() { return .month(page) }
            return leaf
        }
    }
    private let yearPhotos: [PhotoPresentation]
    @Environment(BookReadingPosition.self) private var reading
    private var pageSelection: Binding<Int> { reading.selection(for: YearStoryView.periodIdentifier(year), in: leaves) }
    private var index: Int { pageSelection.wrappedValue }
    private let names: String
    private let coverNames: String
    private let photoCount: Int
    private let monthCount: Int

    private var paper: Color { MonthlyBookView.paper }
    private var ink: Color { MonthlyBookView.ink }

    /// The year owns the reading position. The current, permission-scoped
    /// library owns every print and share input, even during a rescan.
    init(input: YearStoryPreparationKey) {
        self.input = input
        let year = input.year
        self._monthOrder = AppStorage(wrappedValue: "", "album.monthOrder.v1.Y\(year)")
        let catPhotos = input.library.catPhotos
        let yearPhotos = AlbumPrototype.photos(inYear: year, from: catPhotos)
        self.yearPhotos = yearPhotos
        let scenes = AlbumPrototype.yearScenes(year, photos: yearPhotos)
        let nine = scenes.count >= 9 ? AlbumPrototype.pickYear(scenes) : []
        let titles = AlbumPrototype.bookNames(for: yearPhotos, assignments: input.library.assignments,
                                              profileNames: input.library.profileNames)
        names = titles.standalone
        coverNames = titles.inSentence
        photoCount = yearPhotos.count
        let pages = AlbumPrototype.yearLayout(year, scenes: scenes)
        var result: [Leaf] = pages.isEmpty ? [] : [.cover]
        result += pages.map(Leaf.month)
        monthCount = Set(pages.map(\.month)).count
        if !pages.isEmpty && !nine.isEmpty { result += [.nine(nine), .colophon] }
        originalLeaves = result
    }

    var body: some View {
        ZStack {
            paper.ignoresSafeArea()
            if !leaves.isEmpty {
                EditableBook(period: YearStoryView.periodIdentifier(year), title: String(format: NSLocalizedString("%@年の一冊", comment: ""), String(year)),
                             page: exportPage, photos: yearPhotos,
                             leaves: leaves, index: pageSelection, months: chapters,
                             paperIdea: { edition in
                                 AnnualPaperIdea(year: year, names: coverNames,
                                     shelfWindow: AlbumPrototype.windowPhoto(
                                         in: yearPhotos, assignments: input.library.assignments
                                     ), leaves: edition)
                             },
                             reorder: { order in
                                 monthOrder = order == order.sorted() ? "" : order.map(String.init).joined(separator: ",")
                             }) { edition, editing, exporting in
                    BookPages(leaves: edition, index: pageSelection, coverInk: AlbumJacket.gold,
                              editing: editing, exporting: exporting, close: { dismiss() }, content: leafView)
                }
                .sensoryFeedback(.selection, trigger: index)
                .onAppear { AlbumPrototype.markOpened(YearStoryView.periodIdentifier(year)) }
            } else {
                ContentUnavailableView {
                    Label("この作品は開けません", systemImage: "photo.stack")
                } description: {
                    Text("写真へのアクセスと表示する写真の設定を確認してください。")
                } actions: {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    // 11/23: no title here; the cover already says the year.
                    Spacer()
                    if leaves.isEmpty {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("閉じる")
                    } else {
                        Color.clear.frame(width: 44, height: 44).allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 8)
                Spacer()
                if !leaves.isEmpty {
                    // 11/7: the same as the month's book: a turn hint first, a readable number.
                    if index == 0, leaves.count > 1 {
                        Text("めくる ›")
                            .font(.footnote)
                            .foregroundStyle(AlbumJacket.gold)
                            .padding(.bottom, 4)
                            .accessibilityHidden(true)
                    }
                    BookPageNumber(index: pageSelection, count: leaves.count)
                }
            }
        }
        .foregroundStyle(ink)
        .environment(\.colorScheme, .light)
        .statusBarHidden()
        .accessibilityIdentifier("year-book")
    }

    private func exportPage(_ leaf: Leaf) -> AnyView {
        AnyView(leafView(leaf, shown: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(MonthlyBookView.ink)
            .background { if case .cover = leaf { Color.clear } else { AlbumPaper() } })
    }

    @ViewBuilder private func leafView(_ leaf: Leaf, shown: Bool) -> some View {
        switch leaf {
        case .cover:
            AlbumJacket(year: year, month: nil, names: coverNames, placement: .reader)
        case let .month(page):
            if page.photos.count == 1, let photo = page.photos.first {
                BookPrint(photo: photo, caption: String(format: NSLocalizedString("%@月", comment: ""), AlbumPrototype.monthName(page.month)), shown: shown)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    let columns = page.photos.count == 4 ? 2 : 1
                    let rows = page.photos.count / columns
                    GeometryReader { area in
                        let width = max(1, (area.size.width - CGFloat(columns - 1) * 7) / CGFloat(columns))
                        let height = max(1, (area.size.height - CGFloat(rows - 1) * 7) / CGFloat(rows))
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 7), count: columns), spacing: 7) {
                            ForEach(page.photos) { photo in
                                crop(photo, aspect: width / height, pixels: 1000)
                                    .frame(width: width, height: height)
                                    .clipped()
                            }
                        }
                    }
                    Text(verbatim: String(format: NSLocalizedString("%@月", comment: ""), AlbumPrototype.monthName(page.month)))
                        .font(.system(.body, design: .serif))
                        .foregroundStyle(AlbumJacket.navy)
                        .layoutPriority(1)
                }
                .leafMargins()
            }
        case let .nine(nine):
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 0)
                Text(verbatim: String(format: NSLocalizedString("%@年の%@枚", comment: ""), String(year), NekoDisplayLocale.photoQuantityArgument(String(nine.count))))
                    .font(.system(.title, design: .serif))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                    ForEach(nine) { photo in
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { crop(photo, aspect: 1, pixels: 400) }
                            .clipped()
                    }
                }
                Text(verbatim: names)
                    .font(.footnote).tracking(2)
                    .foregroundStyle(ink.opacity(0.6))
                Spacer(minLength: 0)
            }
            .leafMargins()
        case .colophon:
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                Text(verbatim: String(format: NSLocalizedString("%@年の作品", comment: ""), "\(year)"))
                    .font(.system(.title2, design: .serif))
                Text(verbatim: names)
                    .font(.footnote)
                    .foregroundStyle(ink.opacity(0.6))
                    .padding(.top, 4)
                Rectangle().fill(ink.opacity(0.25)).frame(height: 0.5).padding(.vertical, 14)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    colophonRow(NSLocalizedString("写真", comment: ""), NekoDisplayLocale.photoCount(String(photoCount)))
                    colophonRow(NSLocalizedString("月", comment: ""), NekoDisplayLocale.monthCount(monthCount))
                    colophonRow(NSLocalizedString("届いた日", comment: ""), String(format: NSLocalizedString("%@年%@月%@日", comment: ""), "\(year)", "\(AlbumPrototype.yearArrival.month)", "\(AlbumPrototype.yearArrival.day)"))
                }
                .font(.system(.caption, design: .serif))
                Rectangle().fill(ink.opacity(0.25)).frame(height: 0.5).padding(.vertical, 14)
                Text("ねこのまど")
                    .font(.system(.caption2, design: .serif))
                    .tracking(2)
                    .foregroundStyle(ink.opacity(0.45))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .leafMargins(bottom: 90)
        }
    }

    private func colophonRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(ink.opacity(0.5))
            Text(verbatim: value)
        }
    }

    private func crop(_ photo: PhotoPresentation, aspect: CGFloat, pixels: CGFloat) -> some View {
        BookCrop(photo: photo, aspect: aspect, pixels: pixels).id(photo.id)
    }
}

/// A new input identity replaces the entire per-open state, cancels its tasks,
/// and removes the former image before rebuilding the year's pages.
#if DEBUG || INTERNAL_PRESENTATION
private struct YearStoryContentView: View {
    let input: YearStoryPreparationKey
    private var year: Int { input.year }
    private var catPhotos: [PhotoPresentation] { input.library.catPhotos }
    private var assignments: [String: Set<String>] { input.library.assignments }
    private var profileNames: [String: String] { input.library.profileNames }

    static let pageSeconds: Double = 4
    static let monthSeconds: Double = 2.2

    enum Page {
        case cover(PhotoPresentation)
        case month(Int, PhotoPresentation)
        case stats(count: Int, companion: String?)
        case card([PhotoPresentation])
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @State private var paused = false
    @State private var cardShare = StoryCardShareState<UIImage>()
    @State private var pages: [Page] = []
    @State private var nine: [PhotoPresentation] = []
    @State private var names = NSLocalizedString("うちの子", comment: "")
    @State private var coverNames = ""
    @State private var isBuilt = false

    private var cardTitle: String { String(format: NSLocalizedString("%@年の%@枚", comment: ""), "\(year)", NekoDisplayLocale.photoQuantityArgument(String(nine.count))) }

    private var cardShareInput: StoryCardShareInput? {
        guard isBuilt, !nine.isEmpty else { return nil }
        return .init(library: input.library, periodIdentifier: YearStoryView.periodIdentifier(year),
                     photos: nine, title: "\(names)　\(cardTitle)")
    }

    /// Built once when the story opens, not on every page turn.
    private func build() {
        let yearPhotos = AlbumPrototype.photos(inYear: year, from: catPhotos)
        nine = AlbumPrototype.pickYear(yearPhotos)
        let titles = AlbumPrototype.bookNames(for: yearPhotos, assignments: assignments, profileNames: profileNames)
        names = titles.standalone
        coverNames = titles.inSentence
        pages = Self.makePages(year: year, yearPhotos: yearPhotos, nine: nine, catPhotos: catPhotos,
                           assignments: assignments, profileNames: profileNames)
        isBuilt = true
    }

    private static func makePages(year: Int, yearPhotos: [PhotoPresentation], nine: [PhotoPresentation],
                              catPhotos: [PhotoPresentation], assignments: [String: Set<String>],
                              profileNames: [String: String]) -> [Page] {
        let calendar = Calendar.nekoGregorian
        guard let cover = nine.first else { return [] }
        var result: [Page] = [.cover(cover)]
        for month in 1...12 {
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else { continue }
            // 11/15: a month of たぶん猫 alone gets no page.
            let photos = AlbumPrototype.photos(in: start, from: catPhotos).filter(\.isConfidentCat)
            if let best = AlbumPrototype.pick(photos, count: 1).first { result.append(.month(month, best)) }
        }
        var counts: [String: Int] = [:]
        for photo in yearPhotos { for id in assignments[photo.localIdentifier] ?? [] { counts[id, default: 0] += 1 } }
        let companion = counts.max { $0.value < $1.value }.flatMap { profileNames[$0.key] }
        result.append(.stats(count: yearPhotos.count, companion: companion))
        result.append(.card(nine))
        return result
    }

    var body: some View {
        ZStack {
            Color(red: 0.11, green: 0.09, blue: 0.08).ignoresSafeArea()
            if !isBuilt {
                ProgressView().tint(.white)
            } else if pages.indices.contains(index) {
                pageView(pages[index])
                    .id(index)
                    .transition(.opacity)
                    .onAppear { AlbumPrototype.markOpened(YearStoryView.periodIdentifier(year)) }
            } else {
                ContentUnavailableView {
                    Label("この作品は開けません", systemImage: "photo.stack")
                } description: {
                    Text("写真へのアクセスと表示する写真の設定を確認してください。")
                } actions: {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                    .foregroundStyle(.white)
            }
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { move(-1) }
                    .accessibilityLabel("前のページ")
                    .accessibilityAddTraits(.isButton)
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { move(1) }
                    .accessibilityLabel("次のページ")
                    .accessibilityAddTraits(.isButton)
            }
            .onLongPressGesture(minimumDuration: 0.2, perform: {}, onPressingChanged: { paused = $0 })
            .ignoresSafeArea()
            VStack(spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        Capsule().fill(i <= index ? Color.white : Color.white.opacity(0.3)).frame(height: 2.5)
                    }
                }
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("閉じる")
                }
                Spacer()
                if let cardImage = cardShare.image(for: cardShareInput), index == pages.count - 1 {
                    ShareLink(item: Image(uiImage: cardImage),
                              preview: SharePreview(String(format: NSLocalizedString("%@の%@", comment: ""), names, cardTitle), image: Image(uiImage: cardImage))) {
                        Label("画像を共有", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 16)
                    .accessibilityIdentifier("year-story-share")
                }
            }
            .padding(.horizontal, 14)
        }
        .statusBarHidden()
        .accessibilityIdentifier("year-story")
        .onAppear { if !isBuilt { build() } }
        .task(id: [index, paused ? 1 : 0, pages.count]) {
            // As the month's story: VoiceOver and Reduce Motion turn pages by tap.
            guard !paused, !reduceMotion, !UIAccessibility.isVoiceOverRunning, index + 1 < pages.count else { return }
            let seconds: Double
            if case .month = pages[index] { seconds = Self.monthSeconds } else { seconds = Self.pageSeconds }
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            move(1)
        }
        .task(id: cardShareInput) {
            guard let request = cardShare.begin(cardShareInput) else { return }
            var images: [UIImage] = []
            for photo in request.input.photos {
                guard !Task.isCancelled else { return }
                if let image = await MonthlyStoryView.thumbnail(photo.localIdentifier, side: 600) { images.append(image) }
            }
            guard !Task.isCancelled else { return }
            cardShare.complete(BestNineComposer.image(images, title: nil),
                               for: request, isCancelled: Task.isCancelled)
        }
    }

    private func move(_ step: Int) {
        let next = index + step
        guard pages.indices.contains(next) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { index = next }
    }

    @ViewBuilder private func pageView(_ page: Page) -> some View {
        switch page {
        case let .cover(photo):
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 90)
                Color.clear
                    .aspectRatio(0.8, contentMode: .fit)
                    .overlay {
                        PhotoAssetImageView(localIdentifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                                            targetPixelSize: CGSize(width: 1000, height: 1000), targetAspectRatio: 0.8)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                    .padding(.horizontal, 26)
                Spacer(minLength: 20)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: String(year))
                        .font(.system(size: 72, weight: .bold, design: .serif))
                    Text(verbatim: String(format: NSLocalizedString("%@の 1 年", comment: ""), coverNames))
                        .font(.footnote.weight(.semibold)).tracking(2).opacity(0.9)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 28)
                .padding(.bottom, 54)
            }
        case let .month(month, photo):
            KenBurnsPhoto(localIdentifier: photo.localIdentifier, reduceMotion: reduceMotion)
                .overlay(alignment: .bottomLeading) {
                    Text(verbatim: AlbumPrototype.shelfMonthTitle(month))
                        .font(.system(size: 46, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 44)
                }
        case let .stats(count, companion):
            VStack(alignment: .leading, spacing: 22) {
                Spacer()
                stat(String(count), String(format: NSLocalizedString("%@年に撮った猫の写真", comment: ""), String(year)))
                if let companion { stat(companion, NSLocalizedString("いちばん写っていた子", comment: ""), size: 30) }
                Spacer()
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30)
        case let .card(photos):
            VStack(spacing: 14) {
                Spacer(minLength: 80)
                Text(verbatim: cardTitle)
                    .font(.system(size: 34, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                        ForEach(photos) { photo in
                            Color.clear.aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    PhotoAssetImageView(localIdentifier: photo.localIdentifier,
                                                        catBoundingBox: photo.catBoundingBox,
                                                        targetPixelSize: CGSize(width: 400, height: 400),
                                                        targetAspectRatio: 1)
                                }
                                .clipped()
                        }
                    }
                    Text(verbatim: "\(names)　\(year)")
                        .font(.system(.headline, design: .serif))
                        .foregroundStyle(Color(red: 0.17, green: 0.14, blue: 0.12))
                }
                .padding(12)
                .background(Color(red: 0.96, green: 0.95, blue: 0.92), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 24)
                Spacer(minLength: 110)
            }
        }
    }

    private func stat(_ value: String, _ caption: String, size: CGFloat = 46) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: value).font(.system(size: size, weight: .bold, design: .serif))
            Text(caption).font(.caption.weight(.semibold)).tracking(1.5).opacity(0.8)
        }
    }
}

/// Test builds only: the month's work as a book. Nothing is drawn to look
/// like paper or cloth: the photos, white space and one serif. The pages are
/// the story's own, laid out flat, and turn sideways at the reader's pace.
#endif
/// Retry the monthly build on 「もう一度試す」.
private struct BookBuildID: Hashable {
    let key: MonthlyStoryPreparationKey
    let attempt: Int
}

struct MonthlyBookView: View {
    let letter: MonthlyWindowPresentation
    private let key: MonthlyStoryPreparationKey
    private let monthPhotos: [PhotoPresentation]

    init(letter: MonthlyWindowPresentation, catPhotos: [PhotoPresentation],
         assignments: [String: Set<String>], profileNames: [String: String]) {
        self.letter = letter
        // A page turn does not need a fresh lookup table of the entire library.
        key = .init(letter: letter, catPhotos: catPhotos, assignments: assignments, profileNames: profileNames)
        monthPhotos = AlbumPrototype.photos(in: letter.monthStart, from: catPhotos)
    }

    enum Leaf: Hashable, BookLeaf {
        case cover(String)
        case photo(PhotoPresentation, String?)
        case pair(PhotoPresentation, String?, PhotoPresentation, String?)
        case nine([PhotoPresentation], String)
        /// The last page, like a printed book's colophon: title, cats, how many photos.
        case colophon(count: Int, names: String)

        var prints: [PhotoPresentation] {
            switch self {
            case .photo(let photo, _): [photo]
            case .pair(let a, _, let b, _): [a, b]
            case .nine(let photos, _): photos
            default: []
            }
        }

        func summary(using photos: [PhotoPresentation]) -> Self {
            guard case let .nine(_, names) = self else { return self }
            return .nine(photos, names)
        }

        var isSummary: Bool {
            if case .nine = self { return true }
            return false
        }

        @MainActor func replacing(_ edits: [String: PhotoPresentation]) -> Self {
            switch self {
            case .photo(let photo, _):
                let print = edits[photo.id] ?? photo
                return .photo(print, MonthlyBookView.date(print))
            case .pair(let a, _, let b, _):
                let left = edits[a.id] ?? a, right = edits[b.id] ?? b
                return .pair(left, MonthlyBookView.date(left), right, MonthlyBookView.date(right))
            default: return self
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var leaves: [Leaf] = []
    @State private var shownKey: MonthlyStoryPreparationKey?
    @Environment(BookReadingPosition.self) private var reading
    private var pageSelection: Binding<Int> { reading.selection(for: letter.periodIdentifier, in: leaves) }
    private var index: Int { pageSelection.wrappedValue }
    @State private var failedKey: MonthlyStoryPreparationKey?
    @State private var buildAttempt = 0
    @Environment(\.requestReview) private var requestReview
    /// Asked once, ever: at the last page of a month's work, the moment the
    /// app has given the most (11/6). Apple decides whether it is shown.
    @AppStorage("review.requestedAfterMonthlyBook.v1") private var reviewRequested = false

    static let paper = Color(red: 0.985, green: 0.98, blue: 0.97)
    static let ink = Color(red: 0.11, green: 0.10, blue: 0.09)

    private var isShown: Bool { shownKey == key }

    /// 11/21: new cat photos rebuild the same month behind the open page,
    /// instead of a spinner and page 1.
    private var showsLeaves: Bool {
        guard shownKey?.letter.periodIdentifier == letter.periodIdentifier, !leaves.isEmpty else { return false }
        if isShown { return true }
        let allowed = Set(monthPhotos.map(\.id))
        return leaves.allSatisfy { $0.prints.allSatisfy { allowed.contains($0.id) } }
    }

    private var hasCover: Bool {
        if case .cover? = leaves.first { return true }
        return false
    }

    /// The story's pages as a book: a trio becomes a page and a spread, and
    /// the month's numbers become the colophon at the end.
    static func leaves(from pages: [MonthlyStoryView.Page], month: Int) -> [Leaf] {
        var result: [Leaf] = []
        var count = 0
        var names = NSLocalizedString("うちの子", comment: "")
        for page in pages {
            switch page {
            case let .cover(photo, coverNames):
                // Preserve the former cover pick as the first full-size print.
                result.append(.cover(coverNames))
                result.append(.photo(photo, date(photo)))
            case let .single(photo): result.append(.photo(photo, date(photo)))
            case let .pair(first, second): result.append(.pair(first, date(first), second, date(second)))
            case let .trio(big, top, bottom):
                result.append(.photo(big, date(big)))
                result.append(.pair(top, date(top), bottom, date(bottom)))
            case let .stats(photoCount, _): count = photoCount
            case let .card(photos, cardNames):
                names = cardNames
                result.append(.nine(photos, cardNames))
            }
        }
        if !result.isEmpty {
            if count == 0, case .cover = result[0] {
                result.removeFirst()
            } else {
                result.append(.colophon(count: count, names: names))
            }
        }
        return result
    }

    /// 「10月3日」, as a book prints it (not 「10/3」).
    static func date(_ photo: PhotoPresentation) -> String? {
        guard let date = photo.creationDate else { return nil }
        let parts = Calendar.nekoGregorian.dateComponents([.month, .day], from: date)
        if NekoDisplayLocale.usesEnglish, let month = parts.month, let day = parts.day {
            return NekoDisplayLocale.englishDay(month: month, day: day)
        }
        return String(format: NSLocalizedString("%@月%@日", comment: ""), "\(parts.month ?? 0)", "\(parts.day ?? 0)")
    }

    var body: some View {
        ZStack {
            Self.paper.ignoresSafeArea()
            if showsLeaves {
                EditableBook(period: letter.periodIdentifier, title: letter.accessibilityTitle,
                             page: exportPage, photos: monthPhotos,
                             leaves: leaves, index: pageSelection) { edition, editing, exporting in
                    if edition.count == 1, let print = edition.first {
                        leafView(print, shown: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background { AlbumPaper().ignoresSafeArea() }
                            .overlay(alignment: .top) {
                                BookControls(ink: Self.ink, editable: !print.prints.isEmpty,
                                             editing: editing, exporting: exporting, close: { dismiss() })
                            }
                    } else {
                        BookPages(leaves: edition, index: pageSelection, startsWithCover: hasCover,
                                  editing: editing, exporting: exporting, close: { dismiss() }, content: leafView)
                    }
                }
                .sensoryFeedback(.selection, trigger: index)
                .onAppear { AlbumPrototype.markOpened(letter.periodIdentifier) }
                .task(id: index) {
                    guard Version1.isOn, !reviewRequested, index == leaves.count - 1,
                          case .colophon = leaves[index] else { return }
                    // Let the last page be read first.
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled, !reviewRequested else { return }
                    reviewRequested = true
                    requestReview()
                }
            } else if isShown {
                ContentUnavailableView {
                    Label("この作品は開けません", systemImage: "photo.stack")
                } description: {
                    Text("写真へのアクセスと表示する写真の設定を確認してください。")
                } actions: {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if failedKey == key {
                VStack(spacing: 12) {
                    Text("作品を開けませんでした")
                    Button("もう一度試す") {
                        failedKey = nil
                        buildAttempt += 1
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                ProgressView()
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    // 11/23: no title here; the cover already says the month.
                    Spacer()
                    if !showsLeaves {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("閉じる")
                    } else {
                        Color.clear.frame(width: 44, height: 44).allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 8)
                Spacer()
                if showsLeaves && leaves.count > 1 {
                    // 11/7: the first page says how to turn; the number is readable.
                    if index == 0, leaves.count > 1 {
                        Text("めくる ›")
                            .font(.footnote)
                            .foregroundStyle(Self.ink.opacity(0.6))
                            .padding(.bottom, 4)
                            .accessibilityHidden(true)
                    }
                    BookPageNumber(index: pageSelection, count: leaves.count)
                }
            }
        }
        .foregroundStyle(Self.ink)
        .environment(\.colorScheme, .light)
        .statusBarHidden()
        .accessibilityIdentifier("monthly-book")
        .task(id: BookBuildID(key: key, attempt: buildAttempt)) {
            let current = key
            // A build that another one overtook (nil, not cancelled) tries
            // again; one that still cannot finish says so instead of spinning.
            for _ in 0..<3 {
                if let result = await MonthlyStoryView.prepare(current) {
                    guard !Task.isCancelled else { return }
                    let next = Self.leaves(from: result.pages, month: letter.monthNumber)
                    leaves = next
                    shownKey = current
                    failedKey = nil
                    return
                }
                guard !Task.isCancelled else { return }
            }
            failedKey = current
        }
    }

    // MARK: Leaves

    private func exportPage(_ leaf: Leaf) -> AnyView {
        AnyView(leafView(leaf, shown: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(MonthlyBookView.ink)
            .background { if case .cover = leaf { Color.clear } else { AlbumPaper() } })
    }

    @ViewBuilder private func leafView(_ leaf: Leaf, shown: Bool) -> some View {
        switch leaf {
        case let .cover(names):
            AlbumJacket(year: letter.yearNumber, month: letter.monthNumber, names: names, placement: .reader)
        case let .photo(photo, caption):
            BookPrint(photo: photo, caption: caption, shown: shown)
        case let .pair(first, firstCaption, second, secondCaption):
            VStack(spacing: 20) {
                pairedPrint(first, caption: firstCaption)
                pairedPrint(second, caption: secondCaption)
            }
            .leafMargins()
        case let .nine(photos, names):
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 0)
                Text(verbatim: String(format: NSLocalizedString("%@月の%@枚", comment: ""), AlbumPrototype.monthName(letter.monthNumber), NekoDisplayLocale.photoQuantityArgument(String(photos.count))))
                    .font(.system(.title, design: .serif))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                    ForEach(photos) { photo in
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { crop(photo, aspect: 1, pixels: 400) }
                            .clipped()
                    }
                }
                Text(verbatim: "\(names)　\(letter.yearNumber)")
                    .font(.footnote).tracking(2)
                    .foregroundStyle(Self.ink.opacity(0.6))
                Spacer(minLength: 0)
            }
            .leafMargins()
        case let .colophon(count, names):
            // Like a printed book's last page: title, then the facts in two columns.
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                Text(verbatim: String(format: NSLocalizedString("%@月の作品", comment: ""), AlbumPrototype.monthName(letter.monthNumber)))
                    .font(.system(.title2, design: .serif))
                Text(verbatim: names)
                    .font(.footnote)
                    .foregroundStyle(Self.ink.opacity(0.6))
                    .padding(.top, 4)
                Rectangle().fill(Self.ink.opacity(0.25)).frame(height: 0.5).padding(.vertical, 14)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    colophonRow(NSLocalizedString("写真", comment: ""), NekoDisplayLocale.photoCount(String(count)))
                    colophonRow(NSLocalizedString("撮った月", comment: ""), String(format: NSLocalizedString("%@年%@月", comment: ""), "\(letter.yearNumber)", AlbumPrototype.monthName(letter.monthNumber)))
                    colophonRow(NSLocalizedString("届いた日", comment: ""), arrivalDay)
                }
                .font(.system(.caption, design: .serif))
                Rectangle().fill(Self.ink.opacity(0.25)).frame(height: 0.5).padding(.vertical, 14)
                Text("ねこのまど")
                    .font(.system(.caption2, design: .serif))
                    .tracking(2)
                    .foregroundStyle(Self.ink.opacity(0.45))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .leafMargins(bottom: 90)
        }
    }

    private func colophonRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(Self.ink.opacity(0.5))
            Text(verbatim: value)
        }
    }

    /// The 1st of the next month: the day the book arrives.
    private var arrivalDay: String {
        let next = Calendar.nekoGregorian.date(byAdding: .month, value: 1, to: letter.monthStart) ?? letter.monthStart
        let parts = Calendar.nekoGregorian.dateComponents([.year, .month, .day], from: next)
        return String(format: NSLocalizedString("%@年%@月%@日", comment: ""), "\(parts.year ?? 0)", "\(parts.month ?? 0)", "\(parts.day ?? 0)")
    }

    private func crop(_ photo: PhotoPresentation, aspect: CGFloat, pixels: CGFloat) -> some View {
        BookCrop(photo: photo, aspect: aspect, pixels: pixels).id(photo.id)
    }

    private func pairedPrint(_ photo: PhotoPresentation, caption: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.clear.aspectRatio(1.25, contentMode: .fit)
                .overlay { crop(photo, aspect: 1.25, pixels: 900) }
                .clipped()
            if let caption {
                Text(verbatim: caption)
                    .font(.system(.caption, design: .serif))
                    .foregroundStyle(AlbumJacket.navy)
                    .layoutPriority(1)
            }
        }
    }
}

protocol BookLeaf: Hashable {
    func summary(using photos: [PhotoPresentation]) -> Self
    var prints: [PhotoPresentation] { get }
    var isSummary: Bool { get }
    @MainActor func replacing(_ edits: [String: PhotoPresentation]) -> Self
}

/// Only an intentional turn changes the bookmark. The library may briefly
/// publish no pages or only the first few while the reader is on screen.
/// Keep neither an old edition nor its images across that gap.
@MainActor @Observable
final class BookReadingPosition {
    private struct Mark {
        let period: String
        let page: Int
        let ids: [String]
        let summary: Bool
        let last: Bool

        init<L: BookLeaf>(_ page: Int, in leaves: [L], period: String) {
            self.period = period
            self.page = page
            let leaf = leaves.indices.contains(page) ? leaves[page] : nil
            summary = leaf?.isSummary == true
            ids = summary ? [] : (leaf?.prints.map(\.id) ?? [])
            last = page > 0 && page == leaves.count - 1 && ids.isEmpty && !summary
        }

        func resolve<L: BookLeaf>(_ leaves: [L]) -> Int {
            guard !leaves.isEmpty else { return 0 }
            let bounded = min(max(0, page), leaves.count - 1)
            if summary { return leaves.firstIndex(where: \.isSummary) ?? bounded }
            if last { return leaves.count - 1 }
            for id in ids {
                if let match = leaves.firstIndex(where: { !$0.isSummary && $0.prints.contains { $0.id == id } }) {
                    return match
                }
            }
            guard !ids.isEmpty else { return bounded }
            // A short month has no cover. If a cover appears later, never
            // substitute it for a missing print when a body page is available.
            return leaves.indices.filter { !leaves[$0].isSummary && !leaves[$0].prints.isEmpty }
                .min { abs($0 - bounded) < abs($1 - bounded) } ?? bounded
        }
    }

    private var mark: Mark?

    func selection<L: BookLeaf>(for period: String, in leaves: [L]) -> Binding<Int> {
        Binding(get: {
            guard let mark = self.mark, mark.period == period else { return 0 }
            return mark.resolve(leaves)
        }, set: { page in
            guard leaves.indices.contains(page) else { return }
            self.mark = Mark(page, in: leaves, period: period)
        })
    }

    static func updated<L: BookLeaf>(_ index: Int, from previous: [L], to next: [L]) -> Int {
        Mark(index, in: previous, period: "").resolve(next)
    }

    static func nearby<L: BookLeaf>(_ leaves: [L], at index: Int) -> [String] {
        guard leaves.indices.contains(index) else { return [] }
        var seen = Set<String>()
        return [index + 1, index, index + 2, index - 1].filter { leaves.indices.contains($0) }
            .flatMap { leaves[$0].prints.map(\.id) }.filter { seen.insert($0).inserted }
    }
}

/// In-memory, per open book. The local preview can draw in the very first
/// frame of a curl, before the page's own high quality request starts.
@MainActor @Observable
final class BookPhotoPreviews {
    private(set) var images: [String: UIImage] = [:]

    func warm(_ ids: [String], load: @escaping @Sendable (String) async -> UIImage? = { id in
        await StoryPhotoView.load(id, side: 512, network: false)
    }) async {
        guard !Task.isCancelled else { return }
        let keep = Set(ids)
        images = images.filter { keep.contains($0.key) }
        var pending = ids.filter { images[$0] == nil }.makeIterator()
        await withTaskGroup(of: (String, UIImage?).self) { group in
            for _ in 0..<4 {
                if let id = pending.next() { group.addTask { (id, await load(id)) } }
            }
            for await (id, image) in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if let image { images[id] = image }
                if let next = pending.next() { group.addTask { (next, await load(next)) } }
            }
        }
    }
}

enum BookPrintCrop {
    static func preview(_ preview: UIImage, photo: PhotoPresentation, aspect: CGFloat) -> some View {
        GeometryReader { box in
            let rect = PhotoThumbnailCropPolicy.cropRect(
                aroundVisionRect: photo.catBoundingBox ?? CGRect(x: 0, y: 0, width: 1, height: 1),
                imagePixelSize: preview.size, targetAspectRatio: aspect) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let width = box.size.width / max(0.001, rect.width)
            let height = box.size.height / max(0.001, rect.height)
            Image(uiImage: preview).resizable()
                .frame(width: width, height: height)
                .offset(x: -rect.minX * width, y: -rect.minY * height)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct BookCrop: View {
    let photo: PhotoPresentation
    let aspect: CGFloat
    let pixels: CGFloat
    @Environment(\.bookPrintImages) private var printImages
    @Environment(BookPhotoPreviews.self) private var previews: BookPhotoPreviews?
    @State private var finished = false

    var body: some View {
        if let image = printImages?[photo.id] {
            BookPrintCrop.preview(image, photo: photo, aspect: aspect)
        } else {
            PhotoAssetImageView(localIdentifier: photo.id, catBoundingBox: photo.catBoundingBox,
                                targetPixelSize: CGSize(width: pixels, height: pixels), targetAspectRatio: aspect,
                                backdrop: .clear, onLoadResult: { _ in finished = true })
                .background {
                    if !finished, let preview = previews?.images[photo.id] {
                        BookPrintCrop.preview(preview, photo: photo, aspect: aspect)
                    } else if !finished {
                        ProgressView().controlSize(.small)
                    }
                }
                .onDisappear { finished = false }
        }
    }
}

/// These controls are printed on the turning leaf. Capture the dismissal
/// from the outer presentation, not the embedded hosting controller.
private struct BookControls: View {
    let ink: Color
    let editable: Bool
    @Binding var editing: Bool
    @Binding var exporting: Bool
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if editable {
                Button { editing = true } label: {
                    Image(systemName: "pencil")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("このページの写真を編集")
                .accessibilityIdentifier("book-edit")
            }
            Spacer()
            Button { exporting = true } label: {
                Image(systemName: "square.and.arrow.up")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("この本を書き出す")
            .accessibilityIdentifier("book-export")
            Button(action: close) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("閉じる")
        }
        .font(.headline)
        .foregroundStyle(ink)
        .padding(.horizontal, 8)
    }
}

/// Measure the controls' safe area once outside UIKit. Paper goes to the edge
/// of every turning leaf, while the print stays below the close/share buttons.
private struct BookPages<Leaf: BookLeaf, Content: View>: View {
    let leaves: [Leaf]
    @Binding var index: Int
    var startsWithCover = true
    var coverInk = MonthlyBookView.ink
    @Binding var editing: Bool
    @Binding var exporting: Bool
    let close: () -> Void
    let content: (Leaf, Bool) -> Content
    @State private var previews = BookPhotoPreviews()

    var body: some View {
        let nearby = BookReadingPosition.nearby(leaves, at: index)
        GeometryReader { viewport in
            PageCurlView(pages: leaves.enumerated().map { position, leaf in
                content(leaf, position == index)
                    .environment(previews)
                    .padding(position == 0 && startsWithCover ? EdgeInsets() : viewport.safeAreaInsets)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { if position != 0 || !startsWithCover { AlbumPaper() } }
                    .overlay(alignment: .top) {
                        BookControls(ink: position == 0 && startsWithCover ? coverInk : MonthlyBookView.ink,
                                     editable: !leaf.isSummary && !leaf.prints.isEmpty, editing: $editing,
                                     exporting: $exporting, close: close)
                            .padding(.top, viewport.safeAreaInsets.top)
                    }
            }, index: $index, fullBleed: true)
            .ignoresSafeArea()
        }
        .task(id: nearby) { await previews.warm(nearby) }
    }
}

/// A caption belongs to the fitted print, including for wide and tall originals.
private struct BookPrint: View {
    let photo: PhotoPresentation
    let caption: String?
    let shown: Bool
    @Environment(\.bookPrintImages) private var printImages

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let image = printImages?[photo.id] {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                BookPhotoView(localIdentifier: photo.localIdentifier)
                    .modifier(LivePhotoHold(localIdentifier: photo.localIdentifier, shown: shown))
                    .id(photo.id)
            }
            if let caption {
                Text(verbatim: caption)
                    .font(.system(.body, design: .serif))
                    .tracking(1)
                    .foregroundStyle(AlbumJacket.navy)
                    .layoutPriority(1)
            }
        }
        .leafMargins()
    }
}

private extension View {
    /// Expose part of the next spine only if the row continues off screen.
    func shelfWidth(bookCount: Int) -> some View {
        containerRelativeFrame(.horizontal) { width, _ in
            let columns: CGFloat = bookCount > 4 ? 3.55 : 4
            return min(112, max(1, (width - 30) / columns))
        }
    }

    func leafMargins(bottom: CGFloat = 42) -> some View {
        padding(.leading, 23).padding(.trailing, 19).padding(.top, 52).padding(.bottom, bottom)
    }
}

/// VoiceOver cannot drag a page curl (11/14), so the page number under the
/// book is the handle: swipe up or down on it, or pick 「次のページ」 or
/// 「前のページ」, and the page turns; it reads 「8ページ中3ページ目」.
/// Outside the UIKit pager, so its actions always reach SwiftUI.
enum BookPageAccess {
    static let label = NSLocalizedString("ページをめくる", comment: "")
    static let next = NSLocalizedString("次のページ", comment: "")
    static let previous = NSLocalizedString("前のページ", comment: "")

    static func value(index: Int, count: Int) -> String { String(format: NSLocalizedString("%@ページ中%@ページ目", comment: ""), "\(count)", "\(index + 1)") }

    /// The page after (or before) `index`, kept within the book.
    static func turned(_ index: Int, count: Int, forward: Bool) -> Int {
        guard count > 0 else { return 0 }
        return min(max(forward ? index + 1 : index - 1, 0), count - 1)
    }
}

/// The page handle under a book, the same on the month's and the year's.
/// 11/23: not drawn (「3 / 8」 was one more thing to read under 「めくる ›」);
/// it keeps its place and stays VoiceOver's handle for turning (11/14).
struct BookPageNumber: View {
    @Binding var index: Int
    let count: Int

    var body: some View {
        Text(verbatim: "\(index + 1) / \(count)")
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.clear)
            .padding(.bottom, 6)
            .accessibilityLabel(BookPageAccess.label)
            .accessibilityValue(BookPageAccess.value(index: index, count: count))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: turn(forward: true)
                case .decrement: turn(forward: false)
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text(BookPageAccess.next)) { turn(forward: true) }
            .accessibilityAction(named: Text(BookPageAccess.previous)) { turn(forward: false) }
            .accessibilityIdentifier("book-page-number")
    }

    private func turn(forward: Bool) {
        index = BookPageAccess.turned(index, count: count, forward: forward)
    }
}

/// Pages that turn like paper: the system's own page curl (as in Books),
/// nothing drawn by us. Swipe or tap the edge to turn.
struct PageCurlView<Page: View>: UIViewControllerRepresentable {
    let pages: [Page]
    @Binding var index: Int
    var fullBleed = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear
        context.coordinator.rebuild(pages)
        if let first = context.coordinator.page(at: index) {
            controller.setViewControllers([first], direction: .forward, animated: false)
        }
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.update(self, on: controller)
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        private var parent: PageCurlView
        // UIKit owns the displayed and pending hosts. A weak slot preserves
        // their identities without keeping every print in memory after a turn.
        private final class Slot {
            weak var host: UIHostingController<Page>?
        }
        private var pages: [Slot] = []
        private var source: [Page] = []
        private var turnsInFlight = 0
        private var didTurn = false
        private var refreshPending = false

        init(_ parent: PageCurlView) { self.parent = parent }

        func update(_ latest: PageCurlView, on controller: UIPageViewController) {
            parent = latest
            // UIKit can already show the next leaf while the binding still points
            // at the previous one. Keep the hosts stable until the curl settles.
            guard turnsInFlight == 0 else {
                refreshPending = true
                return
            }
            display(latest.index, on: controller)
        }

        private func display(_ index: Int, on controller: UIPageViewController) {
            refreshPending = false
            let shown = controller.viewControllers?.first
            let shownIndex = shown.flatMap(position(of:)) ?? 0
            if pages.count != parent.pages.count {
                rebuild(parent.pages)
            } else {
                source = parent.pages
                for (slot, view) in zip(pages, source) { slot.host?.rootView = view }
            }
            // A smaller edition can arrive a render before the clamped binding.
            guard let target = page(at: min(index, pages.count - 1)), shown !== target else { return }
            controller.setViewControllers([target], direction: index >= shownIndex ? .forward : .reverse, animated: false)
        }

        func rebuild(_ views: [Page]) {
            source = views
            pages = views.map { _ in Slot() }
        }

        func page(at position: Int) -> UIHostingController<Page>? {
            guard pages.indices.contains(position) else { return nil }
            if let host = pages[position].host { return host }
            // Do not force a hosting view to load for every page at launch.
            let host = UIHostingController(rootView: source[position])
            if parent.fullBleed { host.safeAreaRegions = [] }
            host.view.backgroundColor = UIColor(MonthlyBookView.paper)
            pages[position].host = host
            return host
        }

        func position(of controller: UIViewController) -> Int? {
            pages.firstIndex { $0.host === controller }
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerBefore viewController: UIViewController) -> UIViewController? {
            position(of: viewController).flatMap { page(at: $0 - 1) }
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerAfter viewController: UIViewController) -> UIViewController? {
            position(of: viewController).flatMap { page(at: $0 + 1) }
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                willTransitionTo pendingViewControllers: [UIViewController]) {
            // Two quick edge taps can start two turns before either one finishes.
            turnsInFlight += 1
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            guard turnsInFlight > 0 else { return }
            didTurn = didTurn || completed
            turnsInFlight -= 1
            guard turnsInFlight == 0 else { return }

            // Resolve against the original hosts before applying a new page count.
            // A cancelled gesture may have no binding change to trigger a redraw.
            var index = parent.index
            if didTurn, let shown = pageViewController.viewControllers?.first,
               let landed = position(of: shown) {
                index = min(landed, max(0, parent.pages.count - 1))
            }
            didTurn = false
            if parent.index != index { parent.index = index }
            if refreshPending { display(index, on: pageViewController) }
        }
    }
}

/// Hold a Live Photo and it plays, as in Photos: the moment around the shot.
/// When its page turns up it stirs for a moment (the system's hint, as Photos
/// does on a swipe), so it is plain which photos move. Still photos are left
/// alone. The movie loads only for the page being shown.
struct LivePhotoHold: ViewModifier {
    let localIdentifier: String
    var shown = false
    @State private var isLive = false
    @State private var livePhoto: PHLivePhoto?
    @State private var playing: PHLivePhotoViewPlaybackStyle?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if let playing, let livePhoto {
                    LivePhotoPlayer(livePhoto: livePhoto, style: playing) { self.playing = nil }
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if isLive, playing == nil {
                    Image(systemName: "livephoto")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .padding(8)
                        .accessibilityHidden(true)
                }
            }
            .onLongPressGesture(minimumDuration: 0.25, perform: {}, onPressingChanged: { pressing in
                guard pressing, isLive, playing != .full else { return }
                Task {
                    if livePhoto == nil { livePhoto = await Self.livePhoto(localIdentifier) }
                    if livePhoto != nil { withAnimation(.easeOut(duration: 0.15)) { playing = .full } }
                }
            })
            .sensoryFeedback(.impact(weight: .light), trigger: playing) { _, style in style == .full }
            .accessibilityAction(named: NSLocalizedString("動かす", comment: "")) {
                guard isLive else { return }
                Task {
                    if livePhoto == nil { livePhoto = await Self.livePhoto(localIdentifier) }
                    if livePhoto != nil { playing = .full }
                }
            }
            .task(id: localIdentifier) {
                isLive = AlbumPrototype.canReadPhotos
                    && PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
                        .firstObject?.mediaSubtypes.contains(.photoLive) ?? false
            }
            .task(id: shown) {
                guard shown else { playing = nil; return }
                // Under Reduce Motion nothing plays by itself; holding still plays it.
                guard !reduceMotion else { return }
                // Let the page finish turning first.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, isLive, playing == nil else { return }
                if livePhoto == nil { livePhoto = await Self.livePhoto(localIdentifier) }
                guard !Task.isCancelled, livePhoto != nil, playing == nil else { return }
                withAnimation(.easeOut(duration: 0.15)) { playing = .hint }
            }
    }

    private static func livePhoto(_ identifier: String) async -> PHLivePhoto? {
        guard AlbumPrototype.canReadPhotos,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else { return nil }
        let options = PHLivePhotoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        // 11/20: bounded and cancellable (PhotoKitTimedRequest).
        return await PhotoKitTimedRequest.livePhoto(
            for: asset, targetSize: CGSize(width: 1600, height: 1600),
            options: options, timeoutSeconds: 30)
    }
}

/// The system's Live Photo view, played once (in full, or just the hint), silent, then handed back.
struct LivePhotoPlayer: UIViewRepresentable {
    let livePhoto: PHLivePhoto
    var style: PHLivePhotoViewPlaybackStyle = .full
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEnd: onEnd) }

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.isMuted = true
        view.delegate = context.coordinator
        view.livePhoto = livePhoto
        view.startPlayback(with: style)
        context.coordinator.style = style
        return view
    }

    func updateUIView(_ view: PHLivePhotoView, context: Context) {
        context.coordinator.onEnd = onEnd
        // A hold during the hint plays the whole moment.
        if style != context.coordinator.style {
            context.coordinator.style = style
            view.startPlayback(with: style)
        }
    }

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var onEnd: () -> Void
        var style: PHLivePhotoViewPlaybackStyle = .full
        init(onEnd: @escaping () -> Void) { self.onEnd = onEnd }

        func livePhotoView(_ livePhotoView: PHLivePhotoView,
                           didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            // The hint cut short by a hold is not the end.
            guard playbackStyle == style else { return }
            onEnd()
        }
    }
}

/// A whole photo, never cropped: a book page shows what was taken.
struct BookPhotoView: View {
    let localIdentifier: String
    @Environment(BookPhotoPreviews.self) private var previews: BookPhotoPreviews?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let image = image ?? previews?.images[localIdentifier] {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("猫の写真")
            } else if failed {
                Button("もう一度読み込む") { retry += 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().accessibilityLabel("写真を読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: retry) {
            guard image == nil else { return }
            failed = false
            let loaded = await StoryPhotoView.load(localIdentifier)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

/// A story photo that drifts slowly closer while its page is shown.
struct KenBurnsPhoto: View {
    let localIdentifier: String
    let reduceMotion: Bool
    @State private var closer = false

    var body: some View {
        StoryPhotoView(localIdentifier: localIdentifier)
            .scaleEffect(closer ? 1.08 : 1.0)
            .clipped()
            .ignoresSafeArea()
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: MonthlyStoryView.pageSeconds + 1)) { closer = true }
            }
    }
}

/// One story photo. Loads once (aspect fit) and decides by its shape:
/// portrait → fill the screen; square or landscape → whole, over its blur.
struct StoryPhotoView: View {
    let localIdentifier: String
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    let aspect = image.size.width / max(image.size.height, 1)
                    if aspect < 0.85 {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                    } else {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                            .blur(radius: 30).opacity(0.5)
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: proxy.size.width)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .accessibilityLabel("猫の写真")
        .task(id: localIdentifier) { image = await Self.load(localIdentifier) }
    }

    static func load(_ identifier: String, side: CGFloat = 1600, network: Bool = true) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
#if DEBUG
        if let image = AppStoreScreenshotFixture.image(for: identifier) { return image }
#endif
        guard AlbumPrototype.canReadPhotos,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = network
        options.resizeMode = .fast
        // 11/20: bounded, and the PhotoKit request is cancelled with the view's task.
        return await PhotoKitTimedRequest.image(
            for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit,
            options: options, timeoutSeconds: network ? 30 : 3, manager: PhotoAssetImagePipeline.manager)
    }
}
