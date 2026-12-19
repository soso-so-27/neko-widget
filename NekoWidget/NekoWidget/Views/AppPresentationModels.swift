import CoreGraphics
import Foundation

/// UI-only representation of a scanned photo. The image itself always remains in PhotoKit.
struct PhotoPresentation: Identifiable, Hashable, Sendable {
    let localIdentifier: String
    let creationDate: Date?
    // Only a verified capture zone is eligible. An absolute Photos date
    // alone does not identify where a photo was taken.
    let captureTimeZone: TimeZone?
    func photoCalendar(_ fallback: Calendar) -> Calendar {
        guard let captureTimeZone else { return fallback }
        var calendar = fallback
        calendar.timeZone = captureTimeZone
        return calendar
    }
    let catBoundingBox: CGRect?
    let isLiked: Bool
    let likedAt: Date?
    /// Apple Photos' separate favorite flag. `isLiked` is the app's explicit
    /// 「お気に入り」 state and must remain the stronger, canonical user signal.
    let isPhotoLibraryFavorite: Bool
    /// Album traits are intentionally reduced to the derived, privacy-minimal
    /// values needed by the UI. Raw pose joints, face rectangles and locations
    /// never cross this presentation boundary.
    let albumPostures: Set<CatPostureTag>
    let albumContainsPerson: Bool?
    let albumIsOuting: Bool?
    let detectedCatCount: Int
    let largestCatAreaRatio: Double?
    /// False when a profile contains a multi-cat photo but no subject cat was
    /// selected. Individual growth must not use it; household/time/special
    /// albums may because they make no individual-subject claim.
    let isGrowthEligible: Bool
    let hasCurrentAlbumAnalysis: Bool
    /// 11/14 確かな猫 (CatPickTier): the stored best cat confidence reaches
    /// 0.7, or the user vouched for the photo (saved it, included it for a
    /// cat, chose it as a key photo, or it is in a linked album). False is
    /// たぶん猫: shown in lists, chosen by the app only when nothing else fits.
    let isConfidentCat: Bool

    var id: String { localIdentifier }

    init(
        localIdentifier: String,
        creationDate: Date? = nil,
        captureTimeZone: TimeZone? = nil,
        catBoundingBox: CGRect? = nil,
        isLiked: Bool = false,
        likedAt: Date? = nil,
        isPhotoLibraryFavorite: Bool = false,
        albumPostures: Set<CatPostureTag> = [],
        albumContainsPerson: Bool? = nil,
        albumIsOuting: Bool? = nil,
        detectedCatCount: Int = 1,
        largestCatAreaRatio: Double? = nil,
        isGrowthEligible: Bool = true,
        hasCurrentAlbumAnalysis: Bool = false,
        isConfidentCat: Bool = true
    ) {
        self.localIdentifier = localIdentifier
        self.creationDate = creationDate
        self.captureTimeZone = captureTimeZone
        self.catBoundingBox = catBoundingBox
        self.isLiked = isLiked
        self.likedAt = likedAt
        self.isPhotoLibraryFavorite = isPhotoLibraryFavorite
        self.albumPostures = albumPostures
        self.albumContainsPerson = albumContainsPerson
        self.albumIsOuting = albumIsOuting
        self.detectedCatCount = max(0, detectedCatCount)
        self.largestCatAreaRatio = largestCatAreaRatio
        self.isGrowthEligible = isGrowthEligible
        self.hasCurrentAlbumAnalysis = hasCurrentAlbumAnalysis
        self.isConfidentCat = isConfidentCat
    }
}

enum CuratedAlbumGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case time
    case cuteness
    case special

    var id: Self { self }

    var title: String {
        switch self {
        case .all: NSLocalizedString("すべて", comment: "")
        case .time: NSLocalizedString("時間", comment: "")
        case .cuteness: NSLocalizedString("かわいさ", comment: "")
        case .special: NSLocalizedString("特別", comment: "")
        }
    }

    var logKey: String { rawValue }
}

enum CuratedAlbumID: Hashable, Identifiable, Sendable {
    case allCatPhotos
    case householdGrowth
    case growth
    case profileGrowth(identifier: String, displayName: String)
    case kitten
    case age(Int)
    case adoptionStart
    case yearsTogether(Int)
    case calendarYear(Int)
    case closeUp
    case together
    case multipleCats
    case outing
    case catDay
    case nationalCatDay
    case internationalCatDay

    var id: Self { self }

    var title: String {
        switch self {
        case .allCatPhotos: NSLocalizedString("すべての猫写真", comment: "")
        case .householdGrowth: NSLocalizedString("昔と最近", comment: "")
        case .growth: NSLocalizedString("成長", comment: "")
        case let .profileGrowth(_, displayName): String(format: NSLocalizedString("%@の成長", comment: ""), displayName)
        case .kitten: NSLocalizedString("子猫のころ", comment: "")
        case let .age(years): String(format: NSLocalizedString("%d歳のころ", comment: ""), years)
        case .adoptionStart: NSLocalizedString("お迎えしたころ", comment: "")
        case let .yearsTogether(years): years == 1 ? NSLocalizedString("いっしょに暮らして1年", comment: "") : String(format: NSLocalizedString("いっしょに暮らして%d年", comment: ""), years)
        case let .calendarYear(year): String(format: NSLocalizedString("%d年", comment: ""), year)
        case .closeUp: NSLocalizedString("大きく写った猫", comment: "")
        case .together: NSLocalizedString("人といっしょ", comment: "")
        case .multipleCats: NSLocalizedString("猫たちがいっしょ", comment: "")
        case .outing: NSLocalizedString("おでかけ", comment: "")
        case .nationalCatDay: NSLocalizedString("米国の猫の日（10月29日）", comment: "")
        case .internationalCatDay: NSLocalizedString("世界猫の日（8月8日）", comment: "")
        case .catDay: NSLocalizedString("猫の日（2月22日）", comment: "")
        }
    }

    var logKey: String {
        switch self {
        case .allCatPhotos: "all_cat_photos"
        case .householdGrowth: "household_growth"
        case .growth: "growth"
        case .profileGrowth(_, _): "profile_growth"
        case .kitten: "kitten"
        case let .age(years): "age_\(years)"
        case .adoptionStart: "adoption_start"
        case let .yearsTogether(years): "years_together_\(years)"
        case let .calendarYear(year): "calendar_year_\(year)"
        case .closeUp: "close_up"
        case .together: "together"
        case .multipleCats: "multiple_cats"
        case .outing: "outing"
        case .catDay: "cat_day"
        case .nationalCatDay: "national_cat_day"
        case .internationalCatDay: "international_cat_day"
        }
    }

    var isGrowthComparison: Bool {
        switch self {
        case .householdGrowth, .growth, .profileGrowth(_, _):
            true
        default:
            false
        }
    }

    func growthOverrideNamespace(
        selectedProfileIdentifier: String?
    ) -> String? {
        switch self {
        case .householdGrowth:
            "household"
        case .growth:
            selectedProfileIdentifier.map { "profile:\($0)" } ?? "legacy-profile"
        case let .profileGrowth(identifier, _):
            "profile:\(identifier)"
        default:
            nil
        }
    }
}

struct CuratedAlbumPresentation: Identifiable, Hashable, Sendable {
    let id: CuratedAlbumID
    let group: CuratedAlbumGroup
    let photos: [PhotoPresentation]

    var title: String { id.title }
    var cardTitle: String { title }
    /// 11/14: the app picks the cover, so it is a 確かな猫 whenever the album
    /// has one; the photo order inside is the album's own.
    var coverPhoto: PhotoPresentation {
        photos.first(where: \.isConfidentCat) ?? photos[0]
    }
    var countLabel: String {
        id.isGrowthComparison
            ? String(format: NSLocalizedString("%@年分", comment: ""), "\(photos.count.formatted())")
            : NekoDisplayLocale.photoCount(photos.count.formatted())
    }
}

struct CuratedAlbumSectionPresentation: Identifiable, Hashable, Sendable {
    let id: CuratedAlbumGroup
    let albums: [CuratedAlbumPresentation]

    var title: String { id.title }
}

/// Presentation only: every collection and its selected photos stay intact.
enum AlbumShelfLayoutPolicy {
    static let primaryThemeIDs: [CuratedAlbumID] = [.multipleCats, .together, .closeUp]
    static let minimumPrimaryThemePhotoCount = 2

    static func primaryThemes(in sections: [CuratedAlbumSectionPresentation]) -> [CuratedAlbumPresentation] {
        let albums = sections.flatMap(\.albums)
        return primaryThemeIDs.compactMap { id in
            albums.first { $0.id == id && $0.photos.count >= minimumPrimaryThemePhotoCount }
        }
    }

    static func secondaryThemes(in sections: [CuratedAlbumSectionPresentation]) -> [CuratedAlbumPresentation] {
        let primaryIDs = Set(primaryThemes(in: sections).map(\.id))
        return sections.flatMap(\.albums).filter {
            (primaryThemeIDs.contains($0.id) || $0.id == .outing)
                && !primaryIDs.contains($0.id) && !$0.photos.isEmpty
        }
    }

    static func dateAlbums(in sections: [CuratedAlbumSectionPresentation]) -> [CuratedAlbumPresentation] {
        sections.flatMap(\.albums).filter { [.catDay, .nationalCatDay, .internationalCatDay].contains($0.id) && !$0.photos.isEmpty }
    }
}

/// Chooses a small, stable preview for the Photos root. Relationship albums
/// carry more discovery value than a purely visual trait, while a time album
/// explains that the library keeps becoming more useful as it grows.
struct HomeAlbumHighlightSelector {
    static let minimumPhotoCount = 4
    static let maximumHighlights = 2

    func select(
        from sections: [CuratedAlbumSectionPresentation],
        prefersMultipleCats: Bool
    ) -> [CuratedAlbumPresentation] {
        let calendar = Calendar.nekoGregorian
        let today = calendar.dateComponents([.month, .day], from: Date())
        let candidates = sections
            .flatMap(\.albums)
            .filter { album in
                guard album.id != .allCatPhotos else { return false }
                if album.id == .internationalCatDay {
                    return today.month == 8 && (7...9).contains(today.day ?? 0) && !album.photos.isEmpty
                }
                return isEligible(album)
            }
        var selected: [CuratedAlbumPresentation] = []

        let relationshipIDs: [CuratedAlbumID] = prefersMultipleCats
            ? [.multipleCats, .together]
            : [.together, .multipleCats]
        appendFirst(
            relationshipIDs.compactMap { id in
                candidates.first { $0.id == id }
            }.first,
            to: &selected
        )

        let timeCandidates = candidates.filter { $0.group == .time }
        let growth = timeCandidates.first { $0.id.isGrowthComparison }
        let latestTimeAlbum = timeCandidates.max { lhs, rhs in
            (lhs.coverPhoto.creationDate ?? .distantPast)
                < (rhs.coverPhoto.creationDate ?? .distantPast)
        }
        appendFirst(growth ?? latestTimeAlbum, to: &selected)

        let fallbackIDs: [CuratedAlbumID] = [.outing, .closeUp, .catDay, .nationalCatDay, .internationalCatDay]
        for id in fallbackIDs where selected.count < Self.maximumHighlights {
            appendFirst(candidates.first { $0.id == id }, to: &selected)
        }

        for candidate in candidates where selected.count < Self.maximumHighlights {
            appendFirst(candidate, to: &selected)
        }

        return Array(selected.prefix(Self.maximumHighlights))
    }

    private func isEligible(_ album: CuratedAlbumPresentation) -> Bool {
        if album.id.isGrowthComparison {
            return album.photos.count >= GrowthAlbumVisibilityPolicy.minimumComparablePeriods
        }
        return album.photos.count >= Self.minimumPhotoCount
    }

    private func appendFirst(
        _ album: CuratedAlbumPresentation?,
        to selected: inout [CuratedAlbumPresentation]
    ) {
        guard let album, !selected.contains(where: { $0.id == album.id }) else { return }
        selected.append(album)
    }
}

struct ProfileGrowthAlbumSource {
    let profileIdentifier: String
    let displayName: String
    let photos: [PhotoPresentation]
    let lifeReference: CatLifeReference?
}

enum GrowthAlbumVisibilityPolicy {
    static let minimumComparablePeriods = 2
}

/// Builds one household history without claiming that photos from different
/// years contain the same cat. Household input comes from the visible detected
/// cat set, so profile-level subject ambiguity must not remove multi-cat photos.
struct HouseholdGrowthAlbumBuilder {
    private let timeZone: TimeZone

    init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    func album(
        from inputPhotos: [PhotoPresentation]
    ) -> CuratedAlbumPresentation? {
        let photos = GrowthAlbumSelector(timeZone: timeZone)
            .select(
                from: inputPhotos.map(\.householdGrowthCandidate),
                lifeReference: nil
            )
            .map(\.photo)
        guard photos.count >= GrowthAlbumVisibilityPolicy.minimumComparablePeriods else {
            return nil
        }
        return CuratedAlbumPresentation(
            id: .householdGrowth,
            group: .time,
            photos: photos
        )
    }
}

/// The expensive household root projection crosses back to the main actor as
/// one value. It contains no images, stores, callbacks, or inferred cat scope.
struct PreparedHouseholdAlbumCatalog: Sendable {
    let sections: [CuratedAlbumSectionPresentation]
    let highlights: [AlbumHighlightPresentation]
}

struct HouseholdAlbumCatalogBuilder {
    func build(
        from inputPhotos: [PhotoPresentation],
        excludedIdentifiers: Set<String>,
        lifeReference: CatLifeReference?,
        growthPhotoOverridesJSON: String,
        referenceDate: Date,
        timeZone: TimeZone = .current
    ) throws -> PreparedHouseholdAlbumCatalog {
        try Task.checkCancellation()
        let photos = inputPhotos.filter { !excludedIdentifiers.contains($0.localIdentifier) }
        var sections = CuratedAlbumBuilder(timeZone: timeZone).sections(
            from: photos, lifeReference: lifeReference, includesGrowth: false
        )
        try Task.checkCancellation()

        // The household comparison remains calendar based even when the legacy
        // single-cat reference controls the other time albums.
        let candidates = photos.map(\.householdGrowthCandidate)
        let selector = GrowthAlbumSelector(timeZone: timeZone)
        let overrides = GrowthAlbumPhotoOverrides.decode(growthPhotoOverridesJSON)
        var preferredIdentifiers: [GrowthAlbumPeriod: String] = [:]
        if overrides.albums["household"] != nil {
            for group in selector.candidateGroups(from: candidates, lifeReference: nil) {
                preferredIdentifiers[group.period] = overrides.photoIdentifier(
                    albumNamespace: "household", period: group.period
                )
            }
        }
        let comparisonPhotos = selector.select(
            from: candidates, lifeReference: nil, preferredPhotoIdentifiers: preferredIdentifiers
        ).map(\.photo)
        if comparisonPhotos.count >= GrowthAlbumVisibilityPolicy.minimumComparablePeriods {
            let comparison = CuratedAlbumPresentation(
                id: .householdGrowth, group: .time, photos: comparisonPhotos
            )
            if let index = sections.firstIndex(where: { $0.id == .time }) {
                sections[index] = CuratedAlbumSectionPresentation(
                    id: .time, albums: [comparison] + sections[index].albums
                )
            } else {
                sections.insert(CuratedAlbumSectionPresentation(id: .time, albums: [comparison]), at: 0)
            }
        }
        try Task.checkCancellation()
        let highlights = AlbumHighlightBuilder(now: referenceDate, timeZone: timeZone)
            .highlights(from: sections)
        try Task.checkCancellation()
        return PreparedHouseholdAlbumCatalog(sections: sections, highlights: highlights)
    }
}

/// Builds one comparison per explicitly assigned profile. Keeping this pure
/// prevents a household timeline from alternating between different cats.
struct ProfileGrowthAlbumBuilder {
    private let timeZone: TimeZone

    init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    func albums(
        from sources: [ProfileGrowthAlbumSource]
    ) -> [CuratedAlbumPresentation] {
        sources.compactMap { source in
            let photos = GrowthAlbumSelector(timeZone: timeZone)
                .select(from: source.photos, lifeReference: source.lifeReference)
                .map(\.photo)
            guard photos.count >= GrowthAlbumVisibilityPolicy.minimumComparablePeriods else {
                return nil
            }
            return CuratedAlbumPresentation(
                id: .profileGrowth(
                    identifier: source.profileIdentifier,
                    displayName: source.displayName
                ),
                group: .time,
                photos: photos
            )
        }
    }
}

enum AlbumRoute: Hashable {
    case album(CuratedAlbumID)
    case photo(album: CuratedAlbumID, localIdentifier: String)
    case catAlbum(profileIdentifier: String, album: CuratedAlbumID)
    case catPhoto(profileIdentifier: String, album: CuratedAlbumID, localIdentifier: String)
}

/// Catalog levels share the bound navigation path with their photo details.
/// A cat's year catalog carries its scope instead of reading a mutable picker.
enum AlbumCatalogRoute: Hashable {
    case months
    case movies
    case years(profileIdentifier: String?)
    case cats
}

/// Builds the product's fixed, spoken-language albums from evidence already
/// stored on each photo. Membership can overlap, but empty albums are omitted.
struct CuratedAlbumBuilder {
    static let closeUpAreaRatio = 0.50

    private let calendar: Calendar

    private let includesUSCatDays: Bool
    private let includesJapaneseCatDay: Bool

    init(timeZone: TimeZone = .current, includesJapaneseCatDay: Bool = NekoDisplayLocale.includesJapaneseCatDay(),
         includesUSCatDays: Bool = NekoDisplayLocale.includesUSCatDay()) {
        self.includesUSCatDays = includesUSCatDays
        self.includesJapaneseCatDay = includesJapaneseCatDay
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    private func catDayAlbum(_ id: CuratedAlbumID, month: Int, day: Int, enabled: Bool,
                             photos: [PhotoPresentation]) -> CuratedAlbumPresentation? {
        guard enabled else { return nil }
        return album(id, group: .special, photos: photos.filter {
            guard let captured = $0.creationDate else { return false }
            let date = $0.photoCalendar(calendar).dateComponents([.month, .day], from: captured)
            return date.month == month && date.day == day
        })
    }

    func sections(
        from inputPhotos: [PhotoPresentation],
        lifeReference: CatLifeReference?,
        includesGrowth: Bool = true
    ) -> [CuratedAlbumSectionPresentation] {
        let photos = orderedUniquePhotos(inputPhotos)
        let allAlbums = compactAlbums([
            albumPreservingOrder(
                .allCatPhotos,
                group: .all,
                photos: photos
            )
        ])
        let timeAlbums = makeTimeAlbums(
            from: photos,
            lifeReference: lifeReference,
            includesGrowth: includesGrowth
        )
        let analyzed = photos.filter(\.hasCurrentAlbumAnalysis)

        let cutenessAlbums = compactAlbums([
            album(.closeUp, group: .cuteness, photos: photos.filter {
                ($0.largestCatAreaRatio ?? 0) >= Self.closeUpAreaRatio
            })
        ])

        let specialAlbums = compactAlbums([
            album(.together, group: .special, photos: analyzed.filter {
                $0.albumContainsPerson == true
            }),
            album(.multipleCats, group: .special, photos: photos.filter {
                $0.detectedCatCount >= 2
            }),
            album(.outing, group: .special, photos: analyzed.filter {
                $0.albumIsOuting == true
            }),
            catDayAlbum(.catDay, month: 2, day: 22, enabled: includesJapaneseCatDay, photos: photos),
            catDayAlbum(.nationalCatDay, month: 10, day: 29, enabled: includesUSCatDays, photos: photos),
            catDayAlbum(.internationalCatDay, month: 8, day: 8, enabled: true, photos: photos)
        ])

        return [
            section(.all, albums: allAlbums),
            section(.time, albums: timeAlbums),
            section(.cuteness, albums: cutenessAlbums),
            section(.special, albums: specialAlbums)
        ].compactMap { $0 }
    }

    private func makeTimeAlbums(
        from photos: [PhotoPresentation],
        lifeReference: CatLifeReference?,
        includesGrowth: Bool
    ) -> [CuratedAlbumPresentation] {
        let datedPhotos = photos.filter { $0.creationDate != nil }
        var albums: [CuratedAlbumPresentation?] = []
        if includesGrowth {
            let growthPhotos = GrowthAlbumSelector(timeZone: calendar.timeZone)
                .select(from: datedPhotos, lifeReference: lifeReference)
                .map(\.photo)
            if growthPhotos.count >= GrowthAlbumVisibilityPolicy.minimumComparablePeriods {
                albums.append(albumPreservingOrder(
                    .growth,
                    group: .time,
                    photos: growthPhotos
                ))
            }
        }

        if let rawReferenceDate = lifeReference?.date.date(in: calendar),
           let referenceDate = calendarDay(rawReferenceDate) {
            let firstAnniversary = calendar.date(
                byAdding: .year,
                value: 1,
                to: referenceDate
            ) ?? referenceDate
            albums.append(album(
                lifeReference?.kind == .adoptionDay ? .adoptionStart : .kitten,
                group: .time,
                photos: datedPhotos.filter {
                    guard let capturedAt = $0.creationDate,
                          let date = calendarDay(capturedAt) else { return false }
                    return date >= referenceDate && date < firstAnniversary
                }
            ))

            var grouped: [Int: [PhotoPresentation]] = [:]
            for photo in datedPhotos {
                guard let capturedAt = photo.creationDate,
                      let date = calendarDay(capturedAt),
                      date >= firstAnniversary,
                      let elapsedYears = calendar.dateComponents(
                          [.year],
                          from: referenceDate,
                          to: date
                      ).year,
                      elapsedYears >= 1 else { continue }
                grouped[elapsedYears, default: []].append(photo)
            }
            for elapsedYears in grouped.keys.sorted() {
                albums.append(album(
                    lifeReference?.kind == .adoptionDay
                        ? .yearsTogether(elapsedYears)
                        : .age(elapsedYears),
                    group: .time,
                    photos: grouped[elapsedYears] ?? []
                ))
            }
        } else {
            var grouped: [Int: [PhotoPresentation]] = [:]
            for photo in datedPhotos {
                guard let capturedAt = photo.creationDate else { continue }
                grouped[photo.photoCalendar(calendar).component(.year, from: capturedAt), default: []]
                    .append(photo)
            }
            for year in grouped.keys.sorted() {
                albums.append(album(
                    .calendarYear(year),
                    group: .time,
                    photos: grouped[year] ?? []
                ))
            }
        }

        return compactAlbums(albums)
    }

    private func orderedUniquePhotos(_ photos: [PhotoPresentation]) -> [PhotoPresentation] {
        var unique: [String: PhotoPresentation] = [:]
        for photo in photos { unique[photo.localIdentifier] = photo }
        return unique.values.sorted(by: newestFirst)
    }

    private func calendarDay(_ date: Date) -> Date? {
        let values = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = values.year,
              let month = values.month,
              let day = values.day else { return nil }
        return calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: 12
        ))
    }

    private func newestFirst(_ lhs: PhotoPresentation, _ rhs: PhotoPresentation) -> Bool {
        switch (lhs.creationDate, rhs.creationDate) {
        case let (left?, right?):
            if left == right { return lhs.localIdentifier < rhs.localIdentifier }
            return left > right
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return lhs.localIdentifier < rhs.localIdentifier
        }
    }

    /// Theme and period albums (年ごと, 大きく写った猫, 人といっしょ, ...): 確かな猫
    /// newest first, then たぶん猫 newest first, so the cover and the first
    /// photos are ones the app is sure of. Membership and counts are unchanged.
    private func album(
        _ id: CuratedAlbumID,
        group: CuratedAlbumGroup,
        photos: [PhotoPresentation]
    ) -> CuratedAlbumPresentation? {
        let ordered = CatPickTier.confidentFirst(
            photos.sorted(by: newestFirst),
            isConfident: \.isConfidentCat
        )
        // 11/15: an automatic theme never stands on たぶん猫 alone, so its
        // cover (the first photo) is always a 確かな猫.
        guard ordered.first?.isConfidentCat == true else { return nil }
        return CuratedAlbumPresentation(id: id, group: group, photos: ordered)
    }

    private func albumPreservingOrder(
        _ id: CuratedAlbumID,
        group: CuratedAlbumGroup,
        photos: [PhotoPresentation]
    ) -> CuratedAlbumPresentation? {
        guard !photos.isEmpty else { return nil }
        return CuratedAlbumPresentation(id: id, group: group, photos: photos)
    }

    private func compactAlbums(
        _ albums: [CuratedAlbumPresentation?]
    ) -> [CuratedAlbumPresentation] {
        albums.compactMap { $0 }
    }

    private func section(
        _ group: CuratedAlbumGroup,
        albums: [CuratedAlbumPresentation]
    ) -> CuratedAlbumSectionPresentation? {
        guard !albums.isEmpty else { return nil }
        return CuratedAlbumSectionPresentation(id: group, albums: albums)
    }
}

extension PhotoPresentation {
    /// Individual eligibility protects a profile from an unresolved subject.
    /// A household timeline makes no individual-subject claim, so it can use
    /// every visible detected-cat photo, including multi-cat photos.
    var householdGrowthCandidate: PhotoPresentation {
        guard !isGrowthEligible else { return self }
        return PhotoPresentation(
            localIdentifier: localIdentifier,
            creationDate: creationDate,
            captureTimeZone: captureTimeZone,
            catBoundingBox: catBoundingBox,
            isLiked: isLiked,
            likedAt: likedAt,
            isPhotoLibraryFavorite: isPhotoLibraryFavorite,
            albumPostures: albumPostures,
            albumContainsPerson: albumContainsPerson,
            albumIsOuting: albumIsOuting,
            detectedCatCount: detectedCatCount,
            largestCatAreaRatio: largestCatAreaRatio,
            isGrowthEligible: true,
            hasCurrentAlbumAnalysis: hasCurrentAlbumAnalysis,
            isConfidentCat: isConfidentCat
        )
    }
}

/// The quick result and the completed result are intentionally represented separately.
/// A quick result is based on the newest first-stage batch and must not be presented as
/// the final library-wide count.
struct ScanPresentation: Equatable {
    var scannedAssets = 0
    var totalAssets = 0
    var preliminaryCatAssets: Int?
    var preliminaryOldestDate: Date?
    var finalCatAssets: Int?
    var finalOldestDate: Date?
    var deferredAssets = 0
    var isScanning = false
    var isPaused = false
    var lastScannedAt: Date?
    var isGroupedAlbumUpgrade = false
    var hasFailed = false
    /// 11/20: the start could not read the app's own records, so no search
    /// can begin. The 写真 tab then offers the first run's 「もう一度」.
    var startupLoadFailed = false
    /// 11/22: the photos are still being made ready at launch; no count yet.
    var isPreparingPhotos = false

    /// A final result also satisfies the first-result gate when the app is relaunched
    /// after the full scan completed.
    var hasPreliminaryResult: Bool {
        preliminaryCatAssets != nil || finalCatAssets != nil
    }
    var hasFinalResult: Bool { finalCatAssets != nil }
    /// 11/22: not while a search is running: it may still read them, and
    /// 「読み込めなかった」 beside the spinner read as a failure.
    var hasDeferredAssets: Bool { deferredAssets > 0 && !isScanning }

    var progress: Double {
        guard totalAssets > 0 else { return isScanning ? 0 : 1 }
        return min(max(Double(scannedAssets) / Double(totalAssets), 0), 1)
    }

    var displayedCatCount: Int {
        finalCatAssets ?? preliminaryCatAssets ?? 0
    }

    var displayedOldestDate: Date? {
        finalOldestDate ?? preliminaryOldestDate
    }

    var isPreparingGroupedAlbums: Bool {
        !hasFailed && isGroupedAlbumUpgrade && (isScanning || isPaused || !hasFinalResult)
    }
}

enum PhotoRangePresentation: String, CaseIterable, Identifiable {
    case all = "すべての期間"
    case recentYear = "この1年"

    var id: String { rawValue }
    var displayTitle: String { NSLocalizedString(rawValue, comment: "") }
}

struct SettingsPresentation: Equatable {
    var range: PhotoRangePresentation = .all
    var albumLimit = 300
    var confidenceThreshold = Double(AppSettings.defaultConfidenceThreshold)
    var minimumAreaRatio = 0.08
    var catLifeReference: CatLifeReference?
}

/// UI-only metadata for one item in the exported detection-accuracy sample.
/// The order and review number come from the same core sampler used by the
/// verification JSON, while the photo itself remains in PhotoKit.
struct DetectionAccuracySampleItemPresentation: Identifiable, Hashable {
    let reviewNumber: Int
    let localIdentifier: String
    let creationDate: Date?

    var id: Int { reviewNumber }
}

struct DetectionAccuracySamplePresentation: Equatable {
    var snapshotIsFinal = false
    var items: [DetectionAccuracySampleItemPresentation] = []
}

enum AlbumPresentationState: Equatable {
    case idle
    case updating
    case ready(photoCount: Int, updatedAt: Date?)
    case failed(message: String)
}

enum AppTab: String, Hashable {
    case photos
    case memories
    case windows
    case tools
}

/// A small, revisitable collection derived only from albums in the current
/// personal-photo scope. Its identity survives weekly featured-card changes.
struct AlbumHighlightPresentation: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let photos: [PhotoPresentation]
    let sourceAlbumID: CuratedAlbumID

    var subtitle: String { NekoDisplayLocale.photoCount(photos.count.formatted()) }
    var coverPhoto: PhotoPresentation {
        photos.first(where: \.isConfidentCat) ?? photos[0]
    }
}

struct AlbumHighlightBuilder {
    static let minimumSceneCount = 3
    static let maximumPhotoCount = 6

    private static let sceneGap: TimeInterval = 30 * 60
    private static let themeIDs: [CuratedAlbumID] = [
        .closeUp, .together, .multipleCats, .outing, .catDay, .nationalCatDay, .internationalCatDay
    ]

    private struct Month: Hashable {
        let year: Int
        let month: Int

        var key: String { String(format: "%04d-%02d", year, month) }
    }

    private let now: Date
    private let calendar: Calendar

    init(now: Date = Date(), timeZone: TimeZone = .current) {
        self.now = now
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        self.calendar = calendar
    }

    /// No candidate limit: the archive retains every eligible month/theme even
    /// when the featured card can show only one. Callers supply scoped albums;
    /// this builder never fetches photos or combines personal/shared sources.
    func highlights(
        from sections: [CuratedAlbumSectionPresentation]
    ) -> [AlbumHighlightPresentation] {
        let albums = sections.flatMap(\.albums)
        var highlights: [AlbumHighlightPresentation] = []
        for themeID in Self.themeIDs {
            let dated = albums.filter { $0.id == themeID }
                .flatMap(\.photos)
                .filter {
                    guard let date = $0.creationDate else { return false }
                    return date.timeIntervalSinceReferenceDate.isFinite && date <= now
                }
                .sorted {
                    if $0.creationDate == $1.creationDate { return $0.id < $1.id }
                    return $0.creationDate! < $1.creationDate!
                }
            var seen = Set<String>()
            var months: [Month: [PhotoPresentation]] = [:]
            for photo in dated where seen.insert(photo.id).inserted {
                let components = photo.photoCalendar(calendar).dateComponents([.year, .month], from: photo.creationDate!)
                guard let year = components.year, year > 0,
                      let month = components.month else { continue }
                months[Month(year: year, month: month), default: []].append(photo)
            }
            for (month, photos) in months {
                // 11/14: the app picks these scenes, so 確かな猫 alone when
                // they make enough scenes; otherwise every photo as before.
                // 11/15: 確かな猫 scenes only; a month without enough of them
                // has no highlight (たぶん猫 stay in the theme's own list).
                let scenes = sceneRepresentatives(from: photos.filter(\.isConfidentCat))
                guard scenes.count >= Self.minimumSceneCount else { continue }
                highlights.append(AlbumHighlightPresentation(
                    id: "highlight-\(month.key)-\(themeID.logKey)",
                    title: themeID == .catDay
                        ? String(format: NSLocalizedString("%@年2月22日", comment: ""), "\(month.year)")
                        : String(format: NSLocalizedString("%@年%@月の%@", comment: ""), "\(month.year)", "\(month.month)", "\(themeID.title)"),
                    photos: spreadAcrossTime(scenes),
                    sourceAlbumID: themeID
                ))
            }
        }
        return highlights.sorted { $0.id > $1.id }
    }

    /// A provisional weekly cadence, not a promise of new daily material.
    /// Sorting before rotation makes the result independent of input ordering;
    /// walking the entire list lets older collections surface as well.
    func featured(
        from highlights: [AlbumHighlightPresentation],
        on date: Date
    ) -> AlbumHighlightPresentation? {
        let candidates = highlights.sorted { $0.id < $1.id }
        guard !candidates.isEmpty,
              let weekStart = calendar.dateInterval(of: .weekOfYear, for: date)?.start,
              let epoch = calendar.date(from: DateComponents(year: 1970, month: 1, day: 5)),
              let days = calendar.dateComponents([.day], from: epoch, to: weekStart).day else {
            return nil
        }
        let week = days / 7
        let index = ((week % candidates.count) + candidates.count) % candidates.count
        return candidates[index]
    }

    private func sceneRepresentatives(
        from photos: [PhotoPresentation]
    ) -> [PhotoPresentation] {
        var representatives: [PhotoPresentation] = []
        var previousDate: Date?
        for photo in photos {
            guard let date = photo.creationDate else { continue }
            // This is only a conservative burst/session heuristic. Consecutive
            // gaps within 30 minutes do not count as evidence of a new scene.
            if previousDate.map({ date.timeIntervalSince($0) > Self.sceneGap }) ?? true {
                representatives.append(photo)
            }
            previousDate = date
        }
        return representatives
    }

    private func spreadAcrossTime(
        _ photos: [PhotoPresentation]
    ) -> [PhotoPresentation] {
        guard photos.count > Self.maximumPhotoCount else { return photos }
        var selected = Set([0, photos.count - 1])
        while selected.count < Self.maximumPhotoCount {
            var bestIndex: Int?
            var greatestDistance: TimeInterval = -1
            for index in photos.indices where !selected.contains(index) {
                let date = photos[index].creationDate!
                let distance = selected.map {
                    abs(date.timeIntervalSince(photos[$0].creationDate!))
                }.min() ?? 0
                if distance > greatestDistance {
                    bestIndex = index
                    greatestDistance = distance
                }
            }
            guard let bestIndex else { break }
            selected.insert(bestIndex)
        }
        return selected.sorted().map { photos[$0] }
    }
}

/// Only collection identities and local viewing dates are persisted. Photo
/// membership, image data and favorite state always come from current inputs.
struct AlbumHighlightRecommendationState: Codable, Equatable {
    struct Scope: Codable, Equatable {
        var dayKey: String?
        var selectedIDs: [String] = []
        var openedAt: [String: Date] = [:]
        var touchedAt: Date
    }

    var scopes: [String: Scope] = [:]
}

struct AlbumHighlightRecommendationSelector {
    static let maximumRecommendations = 3
    static let maximumScopes = 16
    static let maximumOpenedPerScope = 128
    private static let sceneGap: TimeInterval = 30 * 60
    private let calendar: Calendar

    init(timeZone: TimeZone = .autoupdatingCurrent) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    /// The first nonempty selection of the local day fixes the collection IDs
    /// and their order. Resolve those IDs against current, scoped candidates on
    /// every call: a cached choice can never reintroduce an unavailable photo.
    /// Missing candidates are not replaced during the day. Their IDs can still
    /// resolve after a transient load only if the caller supplies them again.
    func recommendations(
        from candidates: [AlbumHighlightPresentation],
        scopeKey: String,
        on date: Date,
        state: inout AlbumHighlightRecommendationState
    ) -> [AlbumHighlightPresentation] {
        guard validKey(scopeKey), let dayKey = dayKey(on: date) else { return [] }
        trim(&state)
        let groups = Dictionary(grouping: candidates, by: \.id)
        let valid = groups.keys.sorted().compactMap { id -> AlbumHighlightPresentation? in
            guard let group = groups[id], let first = group.first,
                  group.allSatisfy({ $0 == first }), isEligible(first, on: date) else {
                return nil
            }
            return first
        }
        var scope = state.scopes[scopeKey]
            ?? AlbumHighlightRecommendationState.Scope(touchedAt: date)
        if scope.dayKey == dayKey {
            let current = Dictionary(uniqueKeysWithValues: valid.map { ($0.id, $0) })
            return distinct(scope.selectedIDs.compactMap { current[$0] })
        }
        guard !valid.isEmpty else { return [] }

        let previousIDs = Set(scope.selectedIDs)
        let epoch = calendar.date(from: DateComponents(year: 1970, month: 1, day: 1))!
        let day = calendar.dateComponents([.day], from: epoch,
                                          to: calendar.startOfDay(for: date)).day ?? 0
        let offset = (((day % valid.count) + valid.count) % valid.count
                      * Self.maximumRecommendations) % valid.count
        let rotated = Array(valid[offset...]) + Array(valid[..<offset])
        let position = Dictionary(uniqueKeysWithValues: rotated.enumerated().map {
            ($0.element.id, $0.offset)
        })
        let ranked = valid.sorted { lhs, rhs in
            let leftOpened = scope.openedAt[lhs.id]
            let rightOpened = scope.openedAt[rhs.id]
            if (leftOpened == nil) != (rightOpened == nil) { return leftOpened == nil }
            if let leftOpened, let rightOpened, leftOpened != rightOpened {
                return leftOpened < rightOpened
            }
            if previousIDs.contains(lhs.id) != previousIDs.contains(rhs.id) {
                return !previousIDs.contains(lhs.id)
            }
            return position[lhs.id]! < position[rhs.id]!
        }
        let selected = distinct(ranked)
        scope.dayKey = dayKey
        scope.selectedIDs = selected.map(\.id)
        scope.touchedAt = date
        state.scopes[scopeKey] = scope
        trim(&state)
        return selected
    }

    /// Opening an archive collection also counts, but never changes today's
    /// selection. A profile and the household maintain separate histories.
    func markOpened(
        _ highlightID: String,
        scopeKey: String,
        on date: Date,
        state: inout AlbumHighlightRecommendationState
    ) {
        guard validKey(scopeKey), validKey(highlightID), dayKey(on: date) != nil else { return }
        var scope = state.scopes[scopeKey]
            ?? AlbumHighlightRecommendationState.Scope(touchedAt: date)
        scope.openedAt[highlightID] = date
        scope.touchedAt = date
        state.scopes[scopeKey] = scope
        trim(&state)
    }

    private func dayKey(on date: Date) -> String? {
        guard date.timeIntervalSinceReferenceDate.isFinite else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, year > 0,
              let month = parts.month, let day = parts.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private func validKey(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256
    }

    private func isEligible(_ highlight: AlbumHighlightPresentation, on date: Date) -> Bool {
        guard validKey(highlight.id),
              [.closeUp, .together, .multipleCats, .outing, .catDay, .nationalCatDay, .internationalCatDay].contains(highlight.sourceAlbumID),
              (AlbumHighlightBuilder.minimumSceneCount...AlbumHighlightBuilder.maximumPhotoCount)
                .contains(highlight.photos.count),
              Set(highlight.photos.map(\.id)).count == highlight.photos.count else { return false }
        let dates = highlight.photos.compactMap(\.creationDate).sorted()
        guard dates.count == highlight.photos.count,
              dates.allSatisfy({ $0.timeIntervalSinceReferenceDate.isFinite && $0 <= date }) else {
            return false
        }
        return zip(dates, dates.dropFirst()).allSatisfy {
            $1.timeIntervalSince($0) > Self.sceneGap
        }
    }

    private func distinct(_ candidates: [AlbumHighlightPresentation]) -> [AlbumHighlightPresentation] {
        var selected: [AlbumHighlightPresentation] = []
        var photoIDs = Set<String>()
        var sceneDates: [Date] = []
        for candidate in candidates {
            guard candidate.photos.allSatisfy({ photo in
                !photoIDs.contains(photo.id) && !sceneDates.contains { date in
                    abs(date.timeIntervalSince(photo.creationDate!)) <= Self.sceneGap
                }
            }) else { continue }
            selected.append(candidate)
            photoIDs.formUnion(candidate.photos.map(\.id))
            sceneDates.append(contentsOf: candidate.photos.compactMap(\.creationDate))
            if selected.count == Self.maximumRecommendations { break }
        }
        return selected
    }

    private func trim(_ state: inout AlbumHighlightRecommendationState) {
        state.scopes = state.scopes.filter {
            validKey($0.key) && $0.value.touchedAt.timeIntervalSinceReferenceDate.isFinite
        }
        for key in Array(state.scopes.keys) {
            guard var scope = state.scopes[key] else { continue }
            var seen = Set<String>()
            scope.selectedIDs = Array(scope.selectedIDs.filter {
                validKey($0) && seen.insert($0).inserted
            }.prefix(Self.maximumRecommendations))
            let opened = scope.openedAt.filter {
                validKey($0.key) && $0.value.timeIntervalSinceReferenceDate.isFinite
            }.sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key < $1.key
            }.prefix(Self.maximumOpenedPerScope)
            scope.openedAt = Dictionary(uniqueKeysWithValues: opened.map { ($0.key, $0.value) })
            if let day = scope.dayKey, !validKey(day) { scope.dayKey = nil }
            state.scopes[key] = scope
        }
        let retained = state.scopes.sorted {
            if $0.value.touchedAt != $1.value.touchedAt { return $0.value.touchedAt > $1.value.touchedAt }
            return $0.key < $1.key
        }.prefix(Self.maximumScopes)
        state.scopes = Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0.value) })
    }
}

/// App-local convenience wrapper; it does not use the Widget app group,
/// synchronize to a server, or write to the photo/favorites stores.
@MainActor
final class AlbumHighlightRecommendationStore {
    static let shared = AlbumHighlightRecommendationStore()
    private static let maximumStoredBytes = 1_048_576
    private let defaults: UserDefaults
    private let storageKey: String
    private let selector: AlbumHighlightRecommendationSelector
    private var state: AlbumHighlightRecommendationState

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "album.highlightRecommendations.v1",
        timeZone: TimeZone = .autoupdatingCurrent
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.selector = AlbumHighlightRecommendationSelector(timeZone: timeZone)
        if let data = defaults.data(forKey: storageKey), data.count <= Self.maximumStoredBytes,
           let decoded = try? JSONDecoder().decode(AlbumHighlightRecommendationState.self, from: data) {
            state = decoded
        } else {
            state = AlbumHighlightRecommendationState()
        }
    }

    func recommendations(
        from candidates: [AlbumHighlightPresentation],
        scopeKey: String,
        on date: Date
    ) -> [AlbumHighlightPresentation] {
        let previous = state
        let result = selector.recommendations(from: candidates, scopeKey: scopeKey,
                                              on: date, state: &state)
        persistIfChanged(from: previous)
        return result
    }

    func markOpened(_ highlightID: String, scopeKey: String, on date: Date) {
        let previous = state
        selector.markOpened(highlightID, scopeKey: scopeKey, on: date, state: &state)
        persistIfChanged(from: previous)
    }

    private func persistIfChanged(from previous: AlbumHighlightRecommendationState) {
        guard state != previous, let data = try? JSONEncoder().encode(state),
              data.count <= Self.maximumStoredBytes else { return }
        defaults.set(data, forKey: storageKey)
    }
}

/// Device-local navigation preference; never a delivery/read receipt.
/// The tab a cold launch opens when nothing routed it: まど with new photos,
/// else the last tab the person picked. ツール is for a task, not a place to
/// come back to, so it opens アルバム instead (11/8: the app kept opening in
/// ツール after the showcase widget had taken it there).
enum MainTabStartupPolicy {
    static func selection(lastTab: String?, hasNewPhotos: Bool, showsMado: Bool) -> AppTab {
        if showsMado && hasNewPhotos { return .windows }
        switch lastTab.flatMap(AppTab.init(rawValue:)) ?? .memories {
        case .photos: return .photos
        case .windows where showsMado: return .windows
        default: return .memories
        }
    }
}

enum FavoritePhotoOrigin: String, CaseIterable {
    case all, ownCats, received
    var title: String {
        switch self { case .all: NSLocalizedString("すべて", comment: ""); case .ownCats: NSLocalizedString("自分の猫", comment: ""); case .received: NSLocalizedString("まどから届いた", comment: "") }
    }
    func includes(isReceived: Bool, hasOwnCat: Bool = false) -> Bool {
        switch self { case .all: true; case .ownCats: !isReceived || hasOwnCat; case .received: isReceived }
    }
}

/// A stored day ("2026-10-28", the records' own form) read as a date: 「2026年10月28日」.
/// Anything else is shown as it is.
enum DayText {
    static func japanese(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return day }
        if NekoOutput.english { return NekoDisplayLocale.englishRecordDay(year: parts[0], month: parts[1], day: parts[2]) }
        return String(format: NekoOutput.label("%@年%@月%@日", comment: ""), "\(parts[0])", "\(parts[1])", "\(parts[2])")
    }
}

enum ReceivedPhotoAlbumPolicy {
    static func includes(isReceived: Bool, hasExplicitCat: Bool) -> Bool {
        !isReceived || hasExplicitCat
    }
}
