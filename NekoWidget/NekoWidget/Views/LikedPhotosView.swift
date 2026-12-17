import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A filter belongs to the open album, rather than either tab's navigation.
/// Retain a removed profile as an empty scope until the person chooses another.
struct AlbumScopedContent<Content: View>: View {
    let profiles: [CatProfilePresentation]
    private let content: (CatProfileScopePresentation) -> Content
    @State private var selectedScope: CatProfileScopePresentation

    init(
        profiles: [CatProfilePresentation],
        initialScope: CatProfileScopePresentation = .everyone,
        @ViewBuilder content: @escaping (CatProfileScopePresentation) -> Content
    ) {
        self.profiles = profiles
        self.content = content
        _selectedScope = State(initialValue: initialScope)
    }

    var body: some View {
        content(selectedScope)
            // Do not carry a selection or a comparison editor into another cat.
            .id(selectedScope)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !profiles.isEmpty || selectedScope != .everyone {
                    HStack {
                        Menu {
                            scopeButton(.everyone, title: NSLocalizedString("すべての猫", comment: ""), identifier: "everyone")
                            ForEach(profiles) { profile in
                                scopeButton(.profile(profile.identifier), title: profile.displayName,
                                            identifier: profile.identifier)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Label(scopeTitle, systemImage: "cat")
                                Image(systemName: "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityLabel("表示する猫")
                        .accessibilityValue(scopeTitle)
                        .accessibilityIdentifier("album-cat-filter")
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .background(.bar)
                }
            }
    }

    private var scopeTitle: String {
        guard case let .profile(identifier) = selectedScope else { return NSLocalizedString("すべての猫", comment: "") }
        return profiles.first { $0.identifier == identifier }?.displayName ?? NSLocalizedString("選択した猫", comment: "")
    }

    private func scopeButton(
        _ scope: CatProfileScopePresentation, title: String, identifier: String
    ) -> some View {
        Button {
            selectedScope = scope
        } label: {
            if scope == selectedScope {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityIdentifier("album-cat-filter-\(identifier)")
    }
}

struct AlbumView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let sections: [CuratedAlbumSectionPresentation]
    let scan: ScanPresentation
    let profiles: [CatProfilePresentation]
    let photoAlbumOptions: [CatProfilePhotoAlbumOptionPresentation]
    let profileActions: CatProfilesViewActions
    @Binding var selectedScope: CatProfileScopePresentation
    var showsAllPhotos = true
    var isEmbedded = false
    var featuredContent: AnyView? = nil
    var periodContent: AnyView? = nil
    var showsProfilePicker = true

    var body: some View {
        if isEmbedded {
            shelfContent
        } else {
            ScrollView {
                shelfContent
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .navigationTitle("アルバム")
            .navigationBarTitleDisplayMode(.inline)
            .background(Color(.systemGroupedBackground))
        }
    }

    var shelfContent: some View {
        // This is a small catalog of sections, not a photo list. Keep its full
        // height stable inside the parent's lazy shelf when scrolling back up.
        VStack(alignment: .leading, spacing: 26) {
            if showsProfilePicker && !profiles.isEmpty {
                profileScopeSection
            }
            if scan.hasFailed {
                VStack(alignment: .leading, spacing: 5) {
                    Label("写真を最後まで探せませんでした", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                    Text("写真へのアクセスを確認し、設定からもう一度探してください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("albums-scan-failed")
            } else if scan.isPreparingGroupedAlbums {
                groupedAlbumPreparationBanner
            }
            // 11/26: no banner for a few unreadable photos (retried by
            // themselves once a day; 設定's search details keep the count).

            if let featuredContent {
                featuredContent
            }

            ForEach(orderedSections) { section in
                if isEmbedded && section.id != orderedSections.first?.id {
                    Divider()
                }
                albumSection(section)
            }

            if isEmbedded, periodContent != nil,
               !orderedSections.contains(where: { $0.id == .time }) {
                Divider()
                timeAlbums([])
            }

            if orderedSections.isEmpty, featuredContent == nil, periodContent == nil {
                emptyState
            }
        }
    }

    @ViewBuilder
    private func albumSection(
        _ section: CuratedAlbumSectionPresentation
    ) -> some View {
        Group {
            if isPrimaryAlbumSection(section) {
                ForEach(section.albums) { album in
                    albumLink(album, isPrimary: true)
                }
            } else if isEmbedded && section.id == .time {
                timeAlbums(section.albums)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(sectionTitle(for: section.id))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)

                    LazyVGrid(columns: cardColumns, spacing: 12) {
                        ForEach(section.albums) { album in
                            albumLink(album, isPrimary: false)
                        }
                    }
                }
            }
        }
    }

    private func timeAlbums(_ albums: [CuratedAlbumPresentation]) -> some View {
        let comparisons = albums.filter { $0.id.isGrowthComparison }
        let periods = albums.filter { !$0.id.isGrowthComparison }
        let lifePeriods = periods.filter {
            if case .calendarYear = $0.id { return false }
            return true
        }
        let secondary = AlbumShelfLayoutPolicy.secondaryThemes(in: sections)
        let dates = AlbumShelfLayoutPolicy.dateAlbums(in: sections)

        // 成長 is for each cat (情報設計 4章): the album root lists every cat.
        let showsCatGrowth = selectedProfileIdentifier == nil && !profiles.isEmpty
        return VStack(alignment: .leading, spacing: 16) {
            Text(!comparisons.isEmpty ? NSLocalizedString("成長", comment: "") : showsCatGrowth ? NSLocalizedString("猫ごとのアルバム", comment: "") : NSLocalizedString("探す", comment: ""))
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            if showsCatGrowth {
                CatProfileNavigationStrip {
                    ForEach(profiles) { profile in
                        NavigationLink(value: MemoriesRoute.catAlbums(profile.identifier)) {
                            CatProfileNavigationLabel(profile: profile)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(format: NSLocalizedString("%@のアルバム", comment: ""), "\(profile.displayName)"))
                        .accessibilityIdentifier("albums-cat-growth-\(profile.identifier)")
                    }
                } more: { EmptyView() }
            }
            if let periodContent {
                periodContent
            }
            LazyVGrid(columns: cardColumns, spacing: 12) {
                ForEach(comparisons) { album in
                    NavigationLink(value: route(for: album.id)) {
                        AlbumOverviewCard(identifier: album.coverPhoto.localIdentifier,
                            catBoundingBox: album.coverPhoto.catBoundingBox, title: album.cardTitle,
                            subtitle: GrowthAlbumOverviewCard.dateRange(for: album), isMovie: false,
                            isNew: false, previewPhotos: [album.photos.first, album.photos.last].compactMap { $0 })
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("album-card-\(album.id.logKey)")
                    .accessibilityLabel(album.title)
                    .accessibilityValue(GrowthAlbumOverviewCard.dateRange(for: album))
                }
            }
            if !comparisons.isEmpty || showsCatGrowth {
                Text("探す").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            }
            if !periods.isEmpty || !dates.isEmpty {
                NavigationLink(value: AlbumCatalogRoute.years(profileIdentifier: selectedProfileIdentifier)) {
                    AlbumNavigationRow(title: NSLocalizedString("日付から探す", comment: ""), subtitle: "", symbol: "calendar")
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).accessibilityIdentifier("albums-years-toggle")
            }
            if !lifePeriods.isEmpty {
                periodShelf(lifePeriods, title: NSLocalizedString("年齢・暮らした時期", comment: ""), compact: true)
            }
            if !secondary.isEmpty {
                DisclosureGroup {
                    VStack(spacing: 8) {
                        ForEach(secondary) { album in
                            NavigationLink(value: route(for: album.id)) {
                                AlbumNavigationRow(title: album.title, subtitle: album.countLabel)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("album-secondary-\(album.id.logKey)")
                            .accessibilityLabel("\(album.title)、\(album.countLabel)")
                        }
                    }.padding(.top, 8)
                } label: {
                    // Identifying the entire group overrides its child links' IDs.
                    // Black like the rows around it: it opens more, it is not an action.
                    Text("ほかのテーマ")
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("albums-other-themes")
                }
                .tint(.secondary)
            }
        }
    }

    var yearArchive: some View {
        let periods = sections.filter { $0.id == .time }.flatMap(\.albums)
            .filter { !$0.id.isGrowthComparison }
        let years = periods.compactMap { album -> (year: Int, album: CuratedAlbumPresentation)? in
            guard case let .calendarYear(year) = album.id else { return nil }
            return (year, album)
        }.sorted { $0.year > $1.year }.map(\.album)
        let lifePeriods = periods.filter {
            if case .calendarYear = $0.id { return false }
            return true
        }
        let dates = AlbumShelfLayoutPolicy.dateAlbums(in: sections)
        return ScrollView {
            VStack(spacing: 12) {
                if years.isEmpty && lifePeriods.isEmpty && dates.isEmpty {
                    ContentUnavailableView("この範囲の写真はありません", systemImage: "calendar")
                        .accessibilityIdentifier("album-scope-empty")
                }
                if !lifePeriods.isEmpty { periodShelf(lifePeriods, title: NSLocalizedString("時期ごと", comment: "")) }
                ForEach(years) { album in albumLink(album, isPrimary: false) }
                if !dates.isEmpty { periodShelf(dates, title: NSLocalizedString("日付", comment: ""), compact: true) }
            }.padding(16)
        }
        .navigationTitle("日付から探す")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("albums-years-list")
    }

    private func periodShelf(
        _ albums: [CuratedAlbumPresentation], title: String, compact: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(albums) { album in
                    if compact {
                        NavigationLink(value: route(for: album.id)) {
                            AlbumNavigationRow(title: album.title, subtitle: album.countLabel)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("album-card-\(album.id.logKey)")
                        .accessibilityLabel("\(album.title)、\(album.countLabel)")
                    } else {
                        albumLink(album, isPrimary: false)
                    }
                    if album.id != albums.last?.id {
                        Divider().padding(.horizontal, 16)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func albumLink(
        _ album: CuratedAlbumPresentation,
        isPrimary: Bool
    ) -> some View {
        NavigationLink(value: route(for: album.id)) {
            if isPrimary {
                PrimaryCuratedAlbumCard(album: album)
            } else if isEmbedded && album.id.isGrowthComparison {
                GrowthAlbumOverviewCard(album: album)
            } else if isEmbedded && album.group == .time {
                PeriodAlbumOverviewCard(album: album)
            } else if isEmbedded {
                AlbumThemeEntry(album: album)
            } else {
                CuratedAlbumCard(album: album)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            isPrimary ? "album-primary-all-cat-photos" : "album-card-\(album.id.logKey)"
        )
        .accessibilityLabel("\(album.title)、\(album.countLabel)")
        .accessibilityValue(album.id.isGrowthComparison
            ? GrowthAlbumOverviewCard.dateRange(for: album) : "")
        .accessibilityHint(album.id.isGrowthComparison
            ? NSLocalizedString("時期ごとの写真を開きます", comment: "") : NSLocalizedString("写真の一覧を開きます", comment: ""))
    }

    private func isPrimaryAlbumSection(
        _ section: CuratedAlbumSectionPresentation
    ) -> Bool {
        section.id == .all
    }

    private func route(for id: CuratedAlbumID) -> AlbumRoute {
        if case let .profile(identifier) = selectedScope {
            return .catAlbum(profileIdentifier: identifier, album: id)
        }
        return .album(id)
    }

    private var orderedSections: [CuratedAlbumSectionPresentation] {
        if !showsAllPhotos {
            let time = sections.filter { $0.id == .time }
            let themes = AlbumShelfLayoutPolicy.primaryThemes(in: sections)
            let needsExploration = !AlbumShelfLayoutPolicy.secondaryThemes(in: sections).isEmpty
                || !AlbumShelfLayoutPolicy.dateAlbums(in: sections).isEmpty
            let exploration = time.isEmpty && needsExploration
                ? [CuratedAlbumSectionPresentation(id: .time, albums: [])] : time
            return (themes.isEmpty ? [] : [
                CuratedAlbumSectionPresentation(id: .special, albums: themes)
            ]) + exploration
        }
        return sections.filter { isPrimaryAlbumSection($0) }
            + sections.filter { !isPrimaryAlbumSection($0) }
    }

    private func sectionTitle(for group: CuratedAlbumGroup) -> String {
        switch group {
        case .all:
            NSLocalizedString("すべて", comment: "")
        case .time:
            NSLocalizedString("成長・年ごと", comment: "")
        case .cuteness:
            NSLocalizedString("近くで撮れた写真", comment: "")
        case .special:
            showsAllPhotos ? NSLocalizedString("いっしょ・特別な日", comment: "") : NSLocalizedString("テーマ", comment: "")
        }
    }

    private var cardColumns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    private var selectedProfile: CatProfilePresentation? {
        guard let identifier = selectedProfileIdentifier else { return nil }
        return profiles.first { $0.identifier == identifier }
    }

    private var selectedProfileIdentifier: String? {
        guard case let .profile(identifier) = selectedScope else { return nil }
        return identifier
    }

    private var profileScopeSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("表示する猫")
                    .font(.subheadline.weight(.semibold))

                Spacer(minLength: 8)
            }

            CatProfileScopePicker(
                profiles: profiles,
                selection: $selectedScope
            )
        }
    }

    private var groupedAlbumPreparationBanner: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("新しいアルバムを準備しています", systemImage: "sparkles.rectangle.stack")
                .font(.headline)

            ProgressView(value: scan.progress)
                .tint(.accentColor)

            HStack {
                Text(scan.isPaused
                    ? NSLocalizedString("一時停止中。アプリに戻ると続きから再開します。", comment: "")
                    : String(format: NSLocalizedString("%@ / %@枚", comment: ""), "\(scan.scannedAssets.formatted())", "\(scan.totalAssets.formatted())"))
                Spacer()
                Text(scan.progress, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var emptyState: some View {
        if scan.hasFailed {
            ContentUnavailableView(
                NSLocalizedString("アルバムを表示できません", comment: ""),
                systemImage: "exclamationmark.triangle",
                description: Text("写真を探し終えられませんでした。「この子」右上の設定→「写真の表示と整理」→「写真を最初から探し直す」で、もう一度探してください。")
            )
            .frame(maxWidth: .infinity, minHeight: isEmbedded ? 160 : 320)
        } else if scan.isPreparingGroupedAlbums || scan.isScanning {
            ContentUnavailableView(
                NSLocalizedString("アルバムを準備しています", comment: ""),
                systemImage: "rectangle.stack.badge.plus",
                description: Text("準備できた写真から、ここにまとまって表示されます。")
            )
            .frame(maxWidth: .infinity, minHeight: isEmbedded ? 160 : 320)
        } else {
            ContentUnavailableView(
                NSLocalizedString("猫のアルバムがまだありません", comment: ""),
                systemImage: "photo.on.rectangle",
                description: Text("猫の写真が見つかると、成長や撮影年ごとにまとまります。")
            )
            .frame(maxWidth: .infinity, minHeight: isEmbedded ? 180 : 420)
        }
    }
}

/// Theme covers use the same authorized photo pipeline as collection details.
private struct AlbumThemeEntry: View {
    let album: CuratedAlbumPresentation
    var body: some View {
        AlbumOverviewCard(identifier: album.coverPhoto.localIdentifier,
            catBoundingBox: album.coverPhoto.catBoundingBox, title: album.cardTitle,
            subtitle: album.countLabel, isMovie: false, isNew: false)
    }
}

private struct AlbumCatalogEntry: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary)
                .frame(width: 24).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// Reuses the selected (and user-overridden) period photos from the detail.
/// A household comparison remains a household history, not an identity claim.
private struct GrowthAlbumOverviewCard: View {
    let album: CuratedAlbumPresentation

    private var boundaryPhotos: [PhotoPresentation] {
        guard let first = album.photos.first else { return [] }
        guard let last = album.photos.last,
              first.localIdentifier != last.localIdentifier else { return [first] }
        return [first, last]
    }

    static func dateLabel(_ photo: PhotoPresentation) -> String {
        photo.creationDate?.formatted(.dateTime.year().month()) ?? NSLocalizedString("撮影日不明", comment: "")
    }

    static func dateRange(for album: CuratedAlbumPresentation) -> String {
        guard let first = album.photos.first else { return "" }
        guard let last = album.photos.last,
              first.localIdentifier != last.localIdentifier else { return dateLabel(first) }
        return "\(dateLabel(first))〜\(dateLabel(last))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(album.cardTitle).font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 8) {
                ForEach(boundaryPhotos) { photo in
                    VStack(alignment: .leading, spacing: 8) {
                        PhotoAssetImageView(
                            localIdentifier: photo.localIdentifier,
                            catBoundingBox: photo.catBoundingBox,
                            targetPixelSize: CGSize(width: 720, height: 720),
                            targetAspectRatio: 1, networkAccessAllowed: true
                        )
                        .aspectRatio(1, contentMode: .fit)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        Text(Self.dateLabel(photo))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// Date folders remain directly reachable without competing with comparisons.
private struct PeriodAlbumOverviewCard: View {
    let album: CuratedAlbumPresentation

    var body: some View {
        AlbumNavigationRow(title: album.cardTitle, subtitle: album.countLabel)
    }
}

/// A collection name or date is often a clearer destination than another cat cover.
private struct AlbumNavigationRow: View {
    let title: String
    let subtitle: String
    var symbol: String? = nil
    var newBadgeIdentifier: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3).foregroundStyle(Color.accentColor)
                    .frame(width: 24).accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    name.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    name
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if let newBadgeIdentifier {
                // The same red 「新着」 capsule as the album cards.
                Text("新着").font(.caption2.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.red, in: Capsule())
                    .accessibilityLabel("新着")
                    .accessibilityIdentifier(newBadgeIdentifier)
            }
        }
    }
}

private struct PrimaryCuratedAlbumCard: View {
    let album: CuratedAlbumPresentation

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PhotoAssetImageView(
                localIdentifier: album.coverPhoto.localIdentifier,
                catBoundingBox: album.coverPhoto.catBoundingBox,
                targetPixelSize: CGSize(width: 1_000, height: 700),
                targetAspectRatio: 10 / 7
            )
            .frame(maxWidth: .infinity)
            .aspectRatio(10 / 7, contentMode: .fit)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.68)],
                startPoint: .center,
                endPoint: .bottom
            )

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(album.cardTitle)
                    .font(.title3.bold())
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text(album.countLabel)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.white)
            .padding(16)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

private struct CuratedAlbumCard: View {
    let album: CuratedAlbumPresentation

    @ScaledMetric(relativeTo: .headline) private var footerHeight: CGFloat = 48

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PhotoAssetImageView(
                localIdentifier: album.coverPhoto.localIdentifier,
                catBoundingBox: album.coverPhoto.catBoundingBox,
                targetPixelSize: CGSize(width: 560, height: 560),
                targetAspectRatio: 1
            )
            .aspectRatio(1, contentMode: .fit)
            .clipped()

            HStack(alignment: .center, spacing: 6) {
                Text(album.cardTitle)
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Text(album.countLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(minHeight: footerHeight)
        }
        .frame(maxWidth: .infinity)
        .background(NekoPalette.groupedCard)
        .clipShape(NekoRadius.shape(NekoRadius.card))
    }
}

struct CuratedAlbumDetailView: View {
    let album: CuratedAlbumPresentation
    let albumOpened: (String, String) -> Void
    let excludeFromCatCandidates: ([String]) -> Void
    let profiles: [CatProfilePresentation]
    let assignmentsByPhotoIdentifier: [String: Set<String>]
    let replaceProfileAssignments: ([String: Set<String>]) async -> Bool
    var profileIdentifier: String? = nil

    /// 11/7: one cat's whole list is 「ミケの写真」, as in the 写真 tab and ツール,
    /// not 「すべての猫写真」.
    private var navigationTitleText: String {
        if album.id == .allCatPhotos, let profileIdentifier,
           let name = profiles.first(where: { $0.identifier == profileIdentifier })?.displayName {
            return String(format: NSLocalizedString("%@の写真", comment: ""), "\(name)")
        }
        return album.title
    }

    @State private var didRecordOpen = false
    @State private var isSelecting = false
    @State private var selectedIdentifiers = Set<String>()
    @State private var pendingExclusionIdentifiers: [String] = []
    @State private var showsExclusionConfirmation = false
    @State private var pendingAssignmentIdentifiers: [String] = []
    @State private var showsAssignmentSheet = false

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 2),
        count: 3
    )

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(album.photos) { photo in
                    albumGridItem(photo)
                }
            }
            .padding(.bottom, 12)
        }
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(NekoDisplayLocale.photoCount(album.photos.count.formatted()))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting {
                HStack(spacing: 12) {
                    if !profiles.isEmpty {
                        Button {
                            pendingAssignmentIdentifiers = Array(selectedIdentifiers)
                            showsAssignmentSheet = true
                        } label: {
                            // 11/7: one icon for this action everywhere.
                            Label("写っている猫を選ぶ", systemImage: "cat")
                        }
                        .disabled(selectedIdentifiers.isEmpty)
                    }
                    Button(role: .destructive) {
                        requestExclusion(Array(selectedIdentifiers))
                    } label: {
                        Label("猫の写真から外す", systemImage: "eye.slash")
                    }
                    .disabled(selectedIdentifiers.isEmpty)
                }
                .padding(12)
                .background(.bar)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? NSLocalizedString("完了", comment: "") : NSLocalizedString("選択", comment: "")) {
                    isSelecting.toggle()
                    if !isSelecting { selectedIdentifiers.removeAll() }
                }
            }
        }
        .confirmationDialog(
            NSLocalizedString("猫の写真から外しますか？", comment: ""),
            isPresented: $showsExclusionConfirmation,
            titleVisibility: .visible
        ) {
            Button("猫の写真から外す", role: .destructive) {
                let identifiers = pendingExclusionIdentifiers
                pendingExclusionIdentifiers.removeAll()
                selectedIdentifiers.subtract(identifiers)
                isSelecting = false
                excludeFromCatCandidates(identifiers)
            }
            Button("キャンセル", role: .cancel) {
                pendingExclusionIdentifiers.removeAll()
            }
        } message: {
            Text("写真アプリの写真は消えません。設定の「写真の表示と整理」→「出さない写真」から戻せます。")
        }
        .sheet(isPresented: $showsAssignmentSheet) {
            CatPhotoAssignmentSheet(
                photoIdentifiers: pendingAssignmentIdentifiers,
                profiles: profiles,
                initialAssignmentsByPhotoIdentifier: Dictionary(
                    pendingAssignmentIdentifiers.map {
                        ($0, assignmentsByPhotoIdentifier[$0] ?? [])
                    },
                    uniquingKeysWith: { first, _ in first }
                ),
                save: { values in
                    let saved = await replaceProfileAssignments(values)
                    if saved { pendingAssignmentIdentifiers.removeAll() }
                    return saved
                }
            )
        }
        .onAppear {
            guard !didRecordOpen else { return }
            didRecordOpen = true
            albumOpened(album.id.logKey, album.group.logKey)
        }
    }

    @ViewBuilder
    private func albumGridItem(_ photo: PhotoPresentation) -> some View {
        if isSelecting {
            Button {
                toggleSelection(photo.localIdentifier)
            } label: {
                albumGridThumbnail(photo, isSelected: selectedIdentifiers.contains(photo.localIdentifier))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(photoAccessibilityLabel(photo))
            .accessibilityValue(
                selectedIdentifiers.contains(photo.localIdentifier) ? NSLocalizedString("選択中", comment: "") : NSLocalizedString("未選択", comment: "")
            )
        } else {
            NavigationLink(
                value: profileIdentifier.map {
                    AlbumRoute.catPhoto(profileIdentifier: $0, album: album.id, localIdentifier: photo.localIdentifier)
                } ?? AlbumRoute.photo(album: album.id, localIdentifier: photo.localIdentifier)
            ) {
                albumGridThumbnail(photo, isSelected: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(photoAccessibilityLabel(photo))
            .accessibilityIdentifier("curated-album-photo-\(album.id.logKey)-\(photo.localIdentifier)")
            .contextMenu {
                if !profiles.isEmpty {
                    Button {
                        pendingAssignmentIdentifiers = [photo.localIdentifier]
                        showsAssignmentSheet = true
                    } label: {
                        Label("写っている猫を選ぶ", systemImage: "cat")
                    }
                }
                // 11/7: destructive everywhere, like the selection bar.
                Button(role: .destructive) {
                    requestExclusion([photo.localIdentifier])
                } label: {
                    Label("猫の写真から外す", systemImage: "eye.slash")
                }
            }
        }
    }

    private func albumGridThumbnail(
        _ photo: PhotoPresentation,
        isSelected: Bool
    ) -> some View {
        PhotoAssetImageView(
            localIdentifier: photo.localIdentifier,
            catBoundingBox: photo.catBoundingBox,
            targetPixelSize: CGSize(width: 360, height: 360),
            targetAspectRatio: 1
        )
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .bottomTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .padding(7)
            } else if photo.isLiked {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(6)
            }
        }
        .overlay {
            if isSelected { Color.accentColor.opacity(0.16) }
        }
        .contentShape(Rectangle())
    }

    private func toggleSelection(_ identifier: String) {
        if selectedIdentifiers.contains(identifier) {
            selectedIdentifiers.remove(identifier)
        } else {
            selectedIdentifiers.insert(identifier)
        }
    }

    private func requestExclusion(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        pendingExclusionIdentifiers = identifiers
        showsExclusionConfirmation = true
    }

    private func photoAccessibilityLabel(_ photo: PhotoPresentation) -> String {
        let date = photo.creationDate?.formatted(.dateTime.year().month().day().hour().minute())
            ?? NSLocalizedString("撮影日時不明", comment: "")
        // The cats this photo is given to, from what the page already holds.
        let assigned = assignmentsByPhotoIdentifier[photo.localIdentifier] ?? []
        let names = profiles.filter { assigned.contains($0.identifier) }.map(\.displayName)
        let subject = names.isEmpty ? String(format: NSLocalizedString("%@の猫の写真", comment: ""), "\(date)") : String(format: NSLocalizedString("%@、%@の写真", comment: ""), "\(names.joined(separator: NSLocalizedString("と", comment: "")))", "\(date)")
        return photo.isLiked ? String(format: NSLocalizedString("%@、お気に入りの写真", comment: ""), "\(subject)") : subject
    }
}

/// Album entry point. Explicit favorites keep their full personal collection;
/// generated collections continue to use the independently scoped photo input.
@MainActor
struct LikedPhotosView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("album.featuredSnapshot.v1") private var featuredSnapshotJSON = ""
    @State private var memoRecords: [PhotoMemoryNoteRecord] = []
    @State private var didLoadMemos = false
    @State private var memoLoadFailed = false
    @State private var memoRetryRevision = 0
    private let memoryNoteStore: PhotoMemoryNoteStore

    let photos: [PhotoPresentation]
    let hasPhotoAccess: Bool
    let isPhotoSourceUnavailable: Bool
    let monthlyWindowCollection: MonthlyWindowCollectionPresentation?
    let latestMonthlyWindowIsUnread: Bool
    let latestSeasonalMovieIsNew: Bool
    let seasonalMovies: [SeasonalMovieArchiveRecord]
    let exportPhotoBook: ([String]) async throws -> PhotoBookPDFExport
    let openPhotos: () -> Void
    let recoverPhotoSource: () -> Void
    var albumSections: [CuratedAlbumSectionPresentation]
    let isPreparingAlbums: Bool
    var albumScan: ScanPresentation?
    var albumProfiles: [CatProfilePresentation]
    var albumOptions: [CatProfilePhotoAlbumOptionPresentation]
    var albumProfileActions: CatProfilesViewActions
    var albumScope: Binding<CatProfileScopePresentation>
    var showSettings: (() -> Void)?
    var showsReflectionArchive: Bool
    var showsHighlightArchive: Bool
    var referenceDate: Date
    var isCatDetail: Bool
    var navigationTitleOverride: String?
    private let highlights: [AlbumHighlightPresentation]
    private let recommendedHighlights: [AlbumHighlightPresentation]

    init(
        photos: [PhotoPresentation], hasPhotoAccess: Bool,
        isPhotoSourceUnavailable: Bool = false,
        monthlyWindowCollection: MonthlyWindowCollectionPresentation?,
        latestMonthlyWindowIsUnread: Bool, latestSeasonalMovieIsNew: Bool,
        seasonalMovies: [SeasonalMovieArchiveRecord],
        exportPhotoBook: @escaping ([String]) async throws -> PhotoBookPDFExport,
        openPhotos: @escaping () -> Void,
        recoverPhotoSource: (() -> Void)? = nil,
        albumSections: [CuratedAlbumSectionPresentation] = [],
        preparedHighlights: [AlbumHighlightPresentation]? = nil,
        isPreparingAlbums: Bool = false,
        albumScan: ScanPresentation? = nil,
        albumProfiles: [CatProfilePresentation] = [],
        albumOptions: [CatProfilePhotoAlbumOptionPresentation] = [],
        albumProfileActions: CatProfilesViewActions = .noOp,
        albumScope: Binding<CatProfileScopePresentation> = .constant(.everyone),
        showSettings: (() -> Void)? = nil,
        openShowcase: (() -> Void)? = nil,
        showsReflectionArchive: Bool = false, showsHighlightArchive: Bool = false,
        referenceDate: Date = Date(),
        isCatDetail: Bool = false, navigationTitleOverride: String? = nil,
        recommendationStore: AlbumHighlightRecommendationStore = .shared,
        featuredSnapshotDefaults: UserDefaults = .standard,
        memoryNoteStore: PhotoMemoryNoteStore = .shared
    ) {
        self.photos = photos
        self.hasPhotoAccess = hasPhotoAccess
        self.isPhotoSourceUnavailable = isPhotoSourceUnavailable
        self.monthlyWindowCollection = monthlyWindowCollection
        self.latestMonthlyWindowIsUnread = latestMonthlyWindowIsUnread
        self.latestSeasonalMovieIsNew = latestSeasonalMovieIsNew
        self.seasonalMovies = seasonalMovies
        self.exportPhotoBook = exportPhotoBook
        self.openPhotos = openPhotos
        self.recoverPhotoSource = recoverPhotoSource ?? openPhotos
        self.albumSections = albumSections
        self.isPreparingAlbums = isPreparingAlbums
        self.albumScan = albumScan
        self.albumProfiles = albumProfiles
        self.albumOptions = albumOptions
        self.albumProfileActions = albumProfileActions
        self.albumScope = albumScope
        self.showSettings = showSettings
        self.showsReflectionArchive = showsReflectionArchive
        self.showsHighlightArchive = showsHighlightArchive
        self.referenceDate = referenceDate
        self.isCatDetail = isCatDetail
        self.navigationTitleOverride = navigationTitleOverride
        self.memoryNoteStore = memoryNoteStore
        _featuredSnapshotJSON = AppStorage(wrappedValue: "", "album.featuredSnapshot.v1", store: featuredSnapshotDefaults)
        let builder = AlbumHighlightBuilder(now: referenceDate)
        let current = hasPhotoAccess
            ? (preparedHighlights ?? builder.highlights(from: albumSections)) : []
        highlights = current
        let scopeKey: String
        if case let .profile(id) = albumScope.wrappedValue { scopeKey = "profile:\(id)" }
        else { scopeKey = "everyone" }
        recommendedHighlights = recommendationStore.recommendations(
            from: current, scopeKey: scopeKey, on: referenceDate
        )
    }

    @Environment(\.membershipAccess) private var membershipAccess
    /// The monthly summary and movie open with Plus; their cards say so before a tap.
    private var summaryNeedsPlus: Bool { membershipAccess.decision(for: .openGrowingSummary) == .membershipRequired }
    private func summaryNeedsPlus(arrival: Date) -> Bool {
        membershipAccess.workDecision(arrival: arrival) == .membershipRequired
    }

    private var showsReflectionPlaceholder: Bool {
        hasPhotoAccess && !isCatDetail && albumScope.wrappedValue == .everyone && !hasPeriodCollections
    }
    private var months: [MonthlyWindowPresentation] { monthlyWindowCollection?.letters ?? [] }
    private var hasPeriodCollections: Bool {
        hasPhotoAccess && !isCatDetail && albumScope.wrappedValue == .everyone
            && (!months.isEmpty || !seasonalMovies.isEmpty)
    }
    private var hasPickupArchive: Bool { !highlights.isEmpty || hasPeriodCollections }
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }
    private var catIdentifier: String? {
        if case let .profile(id) = albumScope.wrappedValue { return id }
        return nil
    }
    private var availableRecommendations: [AlbumRecommendationItem] {
        eligibleMemos.map { .memo($0.record, $0.photo) }
        + highlights.map(AlbumRecommendationItem.highlight)
        + (hasPeriodCollections ? months.map(AlbumRecommendationItem.month) + seasonalMovies.map(AlbumRecommendationItem.movie) : [])
    }
    private var recommendationDay: String {
        let parts = Calendar.nekoGregorian.dateComponents([.year, .month, .day], from: referenceDate)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
    private var proposedRecommendations: [AlbumRecommendationItem] {
        var items: [AlbumRecommendationItem] = []
        if let memo = dailyMemo { items.append(.memo(memo.record, memo.photo)) }
        if let first = recommendedHighlights.first { items.append(.highlight(first)) }
        if hasPeriodCollections, latestMonthlyWindowIsUnread, let month = months.first { items.append(.month(month)) }
        if hasPeriodCollections, latestSeasonalMovieIsNew, let movie = seasonalMovies.first { items.append(.movie(movie)) }
        items += recommendedHighlights.dropFirst().map(AlbumRecommendationItem.highlight)
        if hasPeriodCollections, let month = months.first { items.append(.month(month)) }
        if hasPeriodCollections, let movie = seasonalMovies.first { items.append(.movie(movie)) }
        return distinctRecommendations(items)
    }
    // Resolve only against the same authorized, scoped input as the albums.
    // A local memo is never a reason to restore an excluded or unavailable photo.
    private var eligibleMemos: [(record: PhotoMemoryNoteRecord, photo: PhotoPresentation)] {
        guard hasPhotoAccess, !isCatDetail else { return [] }
        let current = Dictionary(albumSections.flatMap(\.albums).flatMap(\.photos)
            .map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        return memoRecords.compactMap { record in
            guard let photo = current[record.photoIdentifier] else { return nil }
            return (record, photo)
        }.sorted { $0.record.id.uuidString < $1.record.id.uuidString }
    }
    private var dailyMemo: (record: PhotoMemoryNoteRecord, photo: PhotoPresentation)? {
        let candidates = eligibleMemos
        guard !candidates.isEmpty else { return nil }
        let day = Calendar.nekoGregorian.ordinality(of: .day, in: .era, for: referenceDate) ?? 0
        return candidates[day % candidates.count]
    }
    private func distinctRecommendations(_ items: [AlbumRecommendationItem]) -> [AlbumRecommendationItem] {
        var result: [AlbumRecommendationItem] = []
        var photoIDs = Set<String>()
        var dates: [Date] = []
        for item in items {
            if case .memo = item, result.contains(where: {
                if case .memo = $0 { return true }; return false
            }) { continue }
            guard !result.contains(where: { $0.id == item.id }),
                  photoIDs.isDisjoint(with: item.photoIdentifiers),
                  !item.creationDates.contains(where: { candidate in
                      dates.contains { abs($0.timeIntervalSince(candidate)) <= 30 * 60 }
                  }) else { continue }
            result.append(item)
            photoIDs.formUnion(item.photoIdentifiers)
            dates.append(contentsOf: item.creationDates)
            if result.count == 3 { break }
        }
        return result
    }
    private var featuredRecommendations: [AlbumRecommendationItem] {
        guard !isCatDetail,
              let data = featuredSnapshotJSON.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(AlbumFeaturedSnapshot.self, from: data),
              snapshot.day == recommendationDay else { return proposedRecommendations }
        // Only resolve identities against the currently authorized input.
        let current = Dictionary(availableRecommendations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return distinctRecommendations(snapshot.identifiers.prefix(3).compactMap { current[$0] })
    }
    private func freezeRecommendations(allowAppend: Bool = false) {
        guard didLoadMemos, !isPreparingAlbums, !isCatDetail, !showsReflectionArchive, !showsHighlightArchive,
              !proposedRecommendations.isEmpty else { return }
        var items = proposedRecommendations
        if let data = featuredSnapshotJSON.data(using: .utf8),
           let stored = try? JSONDecoder().decode(AlbumFeaturedSnapshot.self, from: data),
           stored.day == recommendationDay {
            guard allowAppend else { return }
            // A later visit can append asynchronously prepared collections.
            // Existing cards keep their order; new arrivals never shuffle a
            // carousel while the person is browsing it.
            items = distinctRecommendations(featuredRecommendations + proposedRecommendations)
        }
        let snapshot = AlbumFeaturedSnapshot(day: recommendationDay, identifiers: items.map(\.id))
        if let data = try? JSONEncoder().encode(snapshot), let json = String(data: data, encoding: .utf8) {
            if featuredSnapshotJSON != json { featuredSnapshotJSON = json }
        }
    }

    var body: some View {
        ScrollView {
        Group {
            if isPreparingAlbums {
                ProgressView()
                    .accessibilityLabel("アルバムを準備中")
                    .accessibilityIdentifier("albums-preparing")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)
            } else if showsHighlightArchive {
                highlightArchive.padding(16)
            } else if showsReflectionArchive {
                reflectionArchive.padding(16)
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    if isPhotoSourceUnavailable {
                        ContentUnavailableView {
                            Label("選んでいたアルバムが見つかりません", systemImage: "photo.on.rectangle")
                        } description: {
                            Text("「写真」タブから、使う写真を選び直してください。")
                        } actions: {
                            Button(action: recoverPhotoSource) {
                                Label("「写真」タブを開く", systemImage: "arrow.right")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("albums-source-recovery")
                        }
                        .accessibilityIdentifier("albums-source-unavailable")
                    } else if hasPhotoAccess {
                        if hasPeriodCollections { reflectionShelf }
                        else if showsReflectionPlaceholder { reflectionPlaceholder }
                        if let albumScan {
                            AlbumView(
                                sections: albumSections, scan: albumScan,
                                profiles: albumProfiles, photoAlbumOptions: albumOptions,
                                profileActions: albumProfileActions,
                                selectedScope: albumScope, showsAllPhotos: false,
                                isEmbedded: true,
                                featuredContent: hasPeriodCollections || featuredPhotoRecommendation == nil ? nil : AnyView(featuredShelf),
                                periodContent: nil,
                                showsProfilePicker: false
                            )
                        } else {
                            if !hasPeriodCollections, featuredPhotoRecommendation != nil { featuredShelf }
                        }
                    }
                    if memoLoadFailed, !isCatDetail {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("おすすめのメモを読み込めませんでした")
                                .font(.subheadline)
                            Button {
                                memoLoadFailed = false
                                memoRetryRevision &+= 1
                            } label: {
                                Label("もう一度読み込む", systemImage: "arrow.clockwise")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("albums-memo-retry")
                        }
                    }
                    if !isPhotoSourceUnavailable && !hasPhotoAccess {
                        ContentUnavailableView {
                            Label("猫の写真を自動でまとめます", systemImage: "photo.stack")
                        } description: {
                            Text("写真を見られるようにすると、月の作品や成長がここにできます。")
                        } actions: {
                            Button(action: openPhotos) {
                                Label("「写真」タブで許可する", systemImage: "arrow.right")
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("memories-open-photos")
                        }
                        .accessibilityIdentifier("memories-no-photo-access")
                    } else if !isPhotoSourceUnavailable && months.isEmpty && seasonalMovies.isEmpty
                        && albumSections.allSatisfy({ $0.id == .all }) {
                        Button(action: openPhotos) {
                            Label("写真を見る", systemImage: "photo.on.rectangle.angled")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .accessibilityIdentifier("memories-open-photos")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .membershipFeature(.browseAlbums, hasContent: hasPhotoAccess && !isPreparingAlbums
            && (!months.isEmpty || !seasonalMovies.isEmpty || albumSections.contains(where: { $0.id != .all })))
        }
        .navigationTitle(showsHighlightArchive ? NSLocalizedString("おすすめ", comment: "") : showsReflectionArchive ? Self.reflectionsTitle : navigationTitleOverride ?? NSLocalizedString("アルバム", comment: ""))
        // The same small title as every other tab.
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier(showsHighlightArchive ? "albums-highlights-archive" : showsReflectionArchive ? "albums-reflections-archive" : isCatDetail ? "albums-cat-detail" : "albums-root")
        .onAppear { freezeRecommendations(allowAppend: true) }
        .task(id: memoRetryRevision) {
            guard !isCatDetail, !showsReflectionArchive, !showsHighlightArchive else { return }
            didLoadMemos = false
            do {
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--album-memos-fail-once"),
                   memoRetryRevision == 0 {
                    throw PhotoMemoryNoteStoreError.storageUnavailable
                }
#endif
                let records = try await memoryNoteStore.records()
                guard !Task.isCancelled else { return }
                memoRecords = records
                memoLoadFailed = false
                didLoadMemos = true
                freezeRecommendations(allowAppend: true)
            } catch {
                guard !Task.isCancelled else { return }
                memoLoadFailed = true
            }
        }
        .onChange(of: isPreparingAlbums) { _, isPreparing in
            if !isPreparing { freezeRecommendations(allowAppend: true) }
        }
        .onChange(of: availableRecommendations.map(\.id)) { _, _ in freezeRecommendations() }
        .onChange(of: recommendationDay) { _, _ in freezeRecommendations() }
        .toolbar {
            // Settings lives in one place (the ツール tab); no gear here.
            if isCatDetail && !showsHighlightArchive {
                ToolbarItem(placement: .topBarTrailing) { catAlbumMenu }
            }
        }
    }

    private var catNavigation: some View {
        CatProfileNavigationStrip {
            ForEach(albumProfiles) { profile in catLink(profile) }
        } more: {
            NavigationLink(value: AlbumCatalogRoute.cats) {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }.accessibilityLabel("猫ごとのアルバムをすべて見る")
        }
        .accessibilityIdentifier("albums-cat-navigation")
    }

    var catArchive: some View {
        List(albumProfiles) { profile in catLink(profile) }
            .navigationTitle("猫ごと").navigationBarTitleDisplayMode(.inline)
    }

    var yearArchive: some View {
        AlbumView(sections: albumSections, scan: albumScan ?? ScanPresentation(),
            profiles: albumProfiles, photoAlbumOptions: albumOptions,
            profileActions: albumProfileActions, selectedScope: albumScope,
            showsAllPhotos: false, isEmbedded: true, showsProfilePicker: false)
            .yearArchive
    }

    private func catLink(_ profile: CatProfilePresentation) -> some View {
        NavigationLink(value: MemoriesRoute.catAlbums(profile.identifier)) {
            CatProfileNavigationLabel(profile: profile)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: NSLocalizedString("%@のアルバム", comment: ""), "\(profile.displayName)"))
        .accessibilityIdentifier("albums-cat-\(profile.identifier)")
    }
    private var catAlbumMenu: some View {
        Menu {
            if let identifier = catIdentifier,
               let album = albumSections.flatMap(\.albums).first(where: { $0.id == .allCatPhotos }) {
                NavigationLink(value: AlbumRoute.catAlbum(profileIdentifier: identifier, album: album.id)) {
                    Label("この猫の写真", systemImage: "photo.on.rectangle")
                }.accessibilityIdentifier("albums-cat-photos")
            }
            // 11/7: the cat's settings open from its page in ツール, not here.
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("この猫のアルバムの操作")
        .accessibilityIdentifier("albums-cat-more")
    }
    private var reflectionShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ふりかえり").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            if let month = months.first {
                monthLink(month, isLatest: true, isWide: true)
                    .overlay(alignment: .topLeading) { if summaryNeedsPlus(arrival: month.workArrivalDate) { plusMark.padding(10) } }
            } else {
                Label("猫の写真が1枚でも、翌月の1日にその月の作品がとどきます。", systemImage: "calendar")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let movie = seasonalMovies.first {
                let summaryNeedsPlus = self.summaryNeedsPlus(arrival: movie.effectivePresentation.quarterEnd)
                NavigationLink(value: MemoriesRoute.seasonalMovie(movie.periodID)) {
                    // Stacked at very large text, so the title is not squeezed.
                    ToolAdaptiveStack(spacing: 12) {
                        ZStack {
                            if let scene = movie.effectivePresentation.coverScene {
                                PhotoAssetImageView(localIdentifier: scene.localIdentifier,
                                    catBoundingBox: scene.catBoundingBox,
                                    targetPixelSize: CGSize(width: 180, height: 180))
                            }
                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white)
                        }
                        .frame(width: 64, height: 64).clipped()
                        .background(Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: NSLocalizedString("%@の季節のムービー", comment: ""), "\(movie.effectivePresentation.periodTitle)")).font(.headline)
                            Text(String(format: NSLocalizedString("%@場面", comment: ""), "\(movie.effectivePresentation.scenes.count)")).font(.caption).foregroundStyle(.secondary)
                        }
                        if summaryNeedsPlus { plusMark }
                        if latestSeasonalMovieIsNew && !summaryNeedsPlus {
                            Text("新着").font(.caption2.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.red, in: Capsule())
                                .accessibilityIdentifier("seasonal-movie-new-badge")
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).accessibilityIdentifier("albums-seasonal-movie")
            }
            if seasonalMovies.isEmpty && SeasonalMovieRelease.isAvailable {
                Label("季節のムービーは、いろいろな日の写真が2か月分たまるとできます。", systemImage: "film")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            NavigationLink(NSLocalizedString("これまでの", comment: "") + Self.reflectionsTitle, value: MemoriesRoute.reflectionsArchive)
                .font(.subheadline).frame(minHeight: 44)
        }
        .accessibilityIdentifier("memories-summaries-section")
    }

    /// Before the first summary exists, say what will appear and when, so the
    /// best part of the album is not a surprise (A2).
    private var reflectionPlaceholder: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ふりかえり").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                Text("猫の写真が1枚でも、翌月の1日にその月の作品がとどきます。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if SeasonalMovieRelease.isAvailable {
                    Text("いろいろな日の写真が2か月分たまると、季節のムービーができます。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if summaryNeedsPlus {
                    HStack(spacing: 6) {
                        plusMark
                        Text(SeasonalMovieRelease.isAvailable ? NSLocalizedString("月の作品と季節のムービーは、Plusで見られます。", comment: "") : NSLocalizedString("月の作品は、Plusで見られます。", comment: ""))
                    }
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("memories-summaries-upcoming")
    }

    /// 11/22: names the movie only while it ships (SeasonalMovieRelease).
    static let reflectionsTitle = SeasonalMovieRelease.isAvailable ? NSLocalizedString("月の作品・季節のムービー", comment: "") : NSLocalizedString("月の作品", comment: "")

    private var plusMark: some View {
        Text("Plus").font(.caption2.bold())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
            .accessibilityLabel("Plusで見られます")
            .accessibilityIdentifier("albums-plus-mark")
    }
    func periodArchive(showsMovies: Bool) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if showsMovies {
                    ForEach(seasonalMovies) { movie in movieLink(movie, isLatest: movie.id == seasonalMovies.first?.id, showsCover: false) }
                } else {
                    ForEach(months) { month in monthLink(month, isLatest: month.id == months.first?.id, showsCover: false) }
                }
            }.padding(16)
        }
        .navigationTitle(showsMovies ? NSLocalizedString("ムービー", comment: "") : NSLocalizedString("月の作品", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
    }
    private var featuredPhotoRecommendation: AlbumRecommendationItem? {
        let selected = (featuredRecommendations + proposedRecommendations).first {
            switch $0 {
            case .highlight, .month: true
            case .memo, .movie: false
            }
        }
        // The legacy mixed carousel can suppress a photo collection when a
        // memo mentions its photo. The single cover still opens an existing
        // selected collection; it never builds a different set of photos.
        return selected ?? recommendedHighlights.first.map(AlbumRecommendationItem.highlight)
        ?? (hasPeriodCollections ? months.first.map(AlbumRecommendationItem.month) : nil)
    }
    private var featuredShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = featuredPhotoRecommendation {
                Text("今日のおすすめ")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                recommendationLink(item)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("albums-pickup-cover")
    }
    @ViewBuilder private func recommendationLink(_ item: AlbumRecommendationItem) -> some View {
        switch item {
        case .highlight(let highlight): highlightLink(highlight, featured: true)
        case .month(let month): monthLink(month, isLatest: month.id == months.first?.id)
        case .movie(let movie): movieLink(movie, isLatest: movie.id == seasonalMovies.first?.id)
        case let .memo(record, photo): memoLink(record, photo: photo)
        }
    }
    private func memoLink(_ record: PhotoMemoryNoteRecord, photo: PhotoPresentation) -> some View {
        let date = photo.creationDate.map { $0.formatted(.dateTime.year().month().day()) }
        return NavigationLink(value: MemoriesRoute.memoryNote(record.id)) {
            AlbumOverviewCard(identifier: photo.localIdentifier, catBoundingBox: photo.catBoundingBox,
                title: record.note.text, subtitle: [NSLocalizedString("メモ", comment: ""), date].compactMap { $0 }.joined(separator: " · "),
                isMovie: false, isNew: false, networkAccessAllowed: true, isCompact: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: NSLocalizedString("メモ、%@", comment: ""), "\(record.note.text)"))
        .accessibilityHint("写真とメモを開きます")
        .accessibilityIdentifier("albums-memo-featured")
    }
    private var highlightArchive: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if !hasPickupArchive { ContentUnavailableView("おすすめはまだありません", systemImage: "photo.stack") }
            ForEach(highlights) { highlightLink($0, featured: false) }
            if hasPeriodCollections {
                ForEach(months) { monthLink($0, isLatest: $0.id == months.first?.id, showsCover: false) }
                ForEach(seasonalMovies) { movieLink($0, isLatest: $0.id == seasonalMovies.first?.id, showsCover: false) }
            }
        }
    }
    private var reflectionArchive: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if !hasPeriodCollections { ContentUnavailableView(SeasonalMovieRelease.isAvailable ? NSLocalizedString("月の作品・ムービーはありません", comment: "") : NSLocalizedString("月の作品はありません", comment: ""), systemImage: "photo.stack") }
            if hasPeriodCollections {
                ForEach(months) { monthLink($0, isLatest: $0.id == months.first?.id, showsCover: false) }
                ForEach(seasonalMovies) { movieLink($0, isLatest: $0.id == seasonalMovies.first?.id, showsCover: false) }
            }
        }
    }
    private func highlightLink(_ highlight: AlbumHighlightPresentation, featured: Bool) -> some View {
        let route: MemoriesRoute = catIdentifier.map { .catHighlight($0, highlight) } ?? .highlight(highlight)
        let period = highlight.coverPhoto.creationDate?.formatted(.dateTime.year().month()) ?? ""
        let timeContext = PhotoRediscoveryContext.yearsAgo(
            for: highlight.coverPhoto.creationDate, relativeTo: referenceDate
        )
        let subtitle = [timeContext, period.isEmpty ? nil : period, highlight.subtitle]
            .compactMap { $0 }.joined(separator: " · ")
        return NavigationLink(value: route) {
            if featured {
                AlbumOverviewCard(identifier: highlight.coverPhoto.localIdentifier, catBoundingBox: highlight.coverPhoto.catBoundingBox,
                    title: highlight.sourceAlbumID.title, subtitle: subtitle,
                    isMovie: false, isNew: false, networkAccessAllowed: true,
                    isCompact: false, preservesScene: false)
            } else {
                AlbumNavigationRow(title: highlight.title, subtitle: highlight.subtitle)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(highlight.title)、\(highlight.subtitle)")
        .accessibilityHint("選ばれた写真をめくって見ます")
        .accessibilityIdentifier(featured ? "albums-highlight-featured" : "albums-highlight-\(highlight.id)")
    }
    private func monthLink(_ month: MonthlyWindowPresentation, isLatest: Bool, showsCover: Bool = true, isWide: Bool = false) -> some View {
        let summaryNeedsPlus = self.summaryNeedsPlus(arrival: month.workArrivalDate)
        return NavigationLink(value: MemoriesRoute.monthlyWindow(month)) {
            if showsCover {
                AlbumOverviewCard(identifier: month.coverPhoto?.localIdentifier, catBoundingBox: month.coverPhoto?.catBoundingBox,
                    title: String(format: NSLocalizedString("%@月の作品", comment: ""), "\(month.monthNumber)"), subtitle: String(format: NSLocalizedString("%@年 · %@枚", comment: ""), "\(month.yearNumber)", "\(month.photos.count.formatted())"),
                    isMovie: false, isNew: isLatest && latestMonthlyWindowIsUnread && !summaryNeedsPlus,
                    networkAccessAllowed: true, previewPhotos: month.previewPhotos, isCompact: false, isWide: isWide)
            } else {
                AlbumNavigationRow(title: String(format: NSLocalizedString("%@年%@月", comment: ""), "\(month.yearNumber)", NekoDisplayLocale.monthName(month.monthNumber)), subtitle: NekoDisplayLocale.photoCount(month.photos.count.formatted()),
                    newBadgeIdentifier: isLatest && latestMonthlyWindowIsUnread && !summaryNeedsPlus
                        ? "monthly-window-new-badge" : nil)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(isLatest ? "memories-monthly-window" : "albums-month-\(month.periodIdentifier)")
        .accessibilityLabel(String(format: NSLocalizedString("%@、%@枚", comment: ""), "\(month.accessibilityTitle)", "\(month.photos.count.formatted())"))
    }
    private func movieLink(_ movie: SeasonalMovieArchiveRecord, isLatest: Bool, showsCover: Bool = true) -> some View {
        let presentation = movie.effectivePresentation
        return NavigationLink(value: MemoriesRoute.seasonalMovie(movie.periodID)) {
            if showsCover {
                AlbumOverviewCard(identifier: presentation.coverScene?.localIdentifier, catBoundingBox: presentation.coverScene?.catBoundingBox,
                    title: presentation.periodTitle, subtitle: NSLocalizedString("季節のムービー", comment: ""),
                    isMovie: true, isNew: isLatest && latestSeasonalMovieIsNew,
                    networkAccessAllowed: true, isCompact: true)
            } else {
                AlbumNavigationRow(title: presentation.periodTitle, subtitle: NSLocalizedString("季節のムービー", comment: ""), symbol: "play.fill",
                    newBadgeIdentifier: isLatest && latestSeasonalMovieIsNew ? "seasonal-movie-new-badge" : nil)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(isLatest ? "albums-seasonal-movie" : "albums-movie-\(movie.id)")
        .accessibilityLabel(String(format: NSLocalizedString("%@の季節のムービー、%@場面", comment: ""), "\(presentation.periodTitle)", "\(presentation.scenes.count)"))
        .accessibilityHint("開くと再生します")
    }
}

private struct AlbumFeaturedSnapshot: Codable {
    let day: String
    let identifiers: [String]
}

/// A time cue based only on the photo's date, never inferred age or identity.
private enum PhotoRediscoveryContext {
    static func yearsAgo(for date: Date?, relativeTo now: Date = Date()) -> String? {
        guard let date, date.timeIntervalSinceReferenceDate.isFinite, date <= now else { return nil }
        let calendar = Calendar.nekoGregorian
        let start = calendar.startOfDay(for: date)
        let end = calendar.startOfDay(for: now)
        let years = calendar.dateComponents([.year], from: start, to: end).year ?? 0
        guard years >= 1 else { return nil }
        let original = calendar.dateComponents([.month, .day], from: start)
        let today = calendar.dateComponents([.month, .day], from: end)
        if years == 1, NekoDisplayLocale.usesEnglish {
            return original == today ? NSLocalizedString("1年前のきょう", comment: "") : "1 year ago"
        }
        return original == today ? String(format: NSLocalizedString("%@年前の今日", comment: ""), "\(years)") : String(format: NSLocalizedString("%@年前", comment: ""), "\(years)")
    }
}

private enum AlbumRecommendationItem: Identifiable {
    case memo(PhotoMemoryNoteRecord, PhotoPresentation)
    case highlight(AlbumHighlightPresentation)
    case month(MonthlyWindowPresentation)
    case movie(SeasonalMovieArchiveRecord)

    var id: String {
        switch self {
        case let .memo(record, _): "memo:\(record.id.uuidString)"
        case .highlight(let value): "highlight:\(value.id)"
        case .month(let value): "month:\(value.id)"
        case .movie(let value): "movie:\(value.id)"
        }
    }
    var photoIdentifiers: Set<String> {
        switch self {
        case let .memo(_, photo): [photo.localIdentifier]
        case .highlight(let value): Set(value.photos.map(\.localIdentifier))
        case .month(let value): Set(value.photos.map(\.localIdentifier))
        case .movie(let value): Set(value.effectivePresentation.scenes.map(\.localIdentifier))
        }
    }
    var creationDates: [Date] {
        switch self {
        case let .memo(_, photo): photo.creationDate.map { [$0] } ?? []
        case .highlight(let value): value.photos.compactMap(\.creationDate)
        case .month(let value): value.photos.compactMap(\.creationDate)
        case .movie(let value): value.effectivePresentation.scenes.map(\.creationDate)
        }
    }
}

private struct AlbumOverviewCard: View {
    let identifier: String?
    let catBoundingBox: CGRect?
    let title: String
    let subtitle: String
    let isMovie: Bool
    let isNew: Bool
    var networkAccessAllowed = false
    var previewPhotos: [PhotoPresentation] = []
    var isCompact = false
    var isWide = false
    var preservesScene = false
    @ScaledMetric(relativeTo: .headline) private var minimumCaptionHeight: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color(.tertiarySystemFill)
                .aspectRatio(isWide ? 2.4 : isCompact ? 3.0 / 2.0 : 4.0 / 3.0, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        if !previewPhotos.isEmpty {
                            collage(size: geometry.size)
                        } else if let identifier {
                            PhotoAssetImageView(
                                localIdentifier: identifier, catBoundingBox: catBoundingBox,
                                targetPixelSize: CGSize(width: 960, height: 720),
                                targetAspectRatio: isCompact ? 3.0 / 2.0 : 4.0 / 3.0,
                                showsFullImage: preservesScene,
                                networkAccessAllowed: networkAccessAllowed
                            )
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isMovie {
                        Image(systemName: "play.fill").font(.caption)
                            .foregroundStyle(.white).padding(10)
                            .background(.black.opacity(0.5), in: Circle())
                            .padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.headline).lineLimit(2, reservesSpace: !isWide)
                    if isNew {
                        Text("新着").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.red, in: Capsule())
                            .accessibilityLabel("新着")
                            .accessibilityIdentifier(isMovie ? "seasonal-movie-new-badge" : "monthly-window-new-badge")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: isWide ? 0 : minimumCaptionHeight, alignment: .topLeading)
            .padding(12)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func collage(size: CGSize) -> some View {
        if let first = previewPhotos.first {
            if previewPhotos.count == 1 {
                previewImage(first, size: size)
            } else {
                let mainWidth = max(size.width - 3, 0) * (previewPhotos.count == 2 ? 0.5 : 0.6)
                let sideWidth = max(size.width - mainWidth - 3, 0)
                HStack(spacing: 3) {
                    previewImage(first, size: CGSize(width: mainWidth, height: size.height))
                    if previewPhotos.count == 2 {
                        previewImage(previewPhotos[1], size: CGSize(width: sideWidth, height: size.height))
                    } else {
                        let sideSize = CGSize(width: sideWidth, height: max((size.height - 3) / 2, 0))
                        VStack(spacing: 3) {
                            previewImage(previewPhotos[1], size: sideSize)
                            previewImage(previewPhotos[2], size: sideSize)
                        }
                    }
                }
            }
        }
    }

    private func previewImage(_ photo: PhotoPresentation, size: CGSize) -> some View {
        PhotoAssetImageView(
            localIdentifier: photo.localIdentifier,
            catBoundingBox: preservesScene ? nil : photo.catBoundingBox,
            targetPixelSize: CGSize(width: 720, height: 720),
            targetAspectRatio: size.width / max(size.height, 1),
            showsFullImage: preservesScene,
            networkAccessAllowed: networkAccessAllowed
        )
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}


private struct MemoryPhotoThumbnail: View {
    let photo: PhotoPresentation
    var selectionState: Bool? = nil

    var body: some View {
        PhotoAssetImageView(
            localIdentifier: photo.localIdentifier,
            catBoundingBox: photo.catBoundingBox,
            targetPixelSize: CGSize(width: 360, height: 360),
            targetAspectRatio: 1
        )
        .aspectRatio(1, contentMode: .fit)
        .overlay {
            if selectionState == false {
                Color.black.opacity(0.22)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let isSelected = selectionState {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        Color.white,
                        isSelected ? Color.accentColor : Color.black.opacity(0.45)
                    )
                    .padding(7)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

private func memoryPhotoAccessibilityLabel(_ photo: PhotoPresentation) -> String {
    if let likedAt = photo.likedAt {
        let date = likedAt.formatted(.dateTime.year().month().day())
        return String(format: NSLocalizedString("%@にお気に入りへ追加した猫の写真", comment: ""), "\(date)")
    }
    return NSLocalizedString("お気に入りへ追加した猫の写真", comment: "")
}

struct SavedMemoriesGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.photoLibraryPageIsCurrent) private var isCurrentPhotoLibraryPage

    private enum CreationOutput: Equatable {
        case pdf
#if DEBUG || INTERNAL_PRESENTATION
        case bookPreview
#endif

        var maximumPhotoCount: Int {
            switch self {
            case .pdf: PhotoBookPolicy.maximumPhotosPerExport
#if DEBUG || INTERNAL_PRESENTATION
            case .bookPreview: BookDemandValidationPolicy.requiredPhotoCount
#endif
            }
        }
    }

    let photos: [PhotoPresentation]
    let receivedPhotoIdentifiers: Set<String>
    let ownCatPhotoIdentifiers: Set<String>
    let receivedPhotoSourceLabels: [String: String]
    /// The cat chosen on the 写真 tab (nil: all cats), named in the empty state (11/7).
    let catFilterName: String?
    @State private var originFilter: FavoritePhotoOrigin = .all

    private var visiblePhotos: [PhotoPresentation] {
        photos.filter { originFilter.includes(isReceived: receivedPhotoIdentifiers.contains($0.localIdentifier), hasOwnCat: ownCatPhotoIdentifiers.contains($0.localIdentifier)) }
    }

    private func originCount(_ origin: FavoritePhotoOrigin) -> Int {
        photos.filter { origin.includes(isReceived: receivedPhotoIdentifiers.contains($0.localIdentifier), hasOwnCat: ownCatPhotoIdentifiers.contains($0.localIdentifier)) }.count
    }

    /// Origins with something in them. More origins can come without the row growing.
    private var offeredOrigins: [FavoritePhotoOrigin] {
        FavoritePhotoOrigin.allCases.filter { $0 == .all || originCount($0) > 0 }
    }

    /// The heading row: what this is, how many, and (when there is a choice)
    /// where the photos came from, as one menu at the right.
    private var originPicker: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("お気に入り")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Text(NekoDisplayLocale.photoCount(visiblePhotos.count.formatted()))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if offeredOrigins.count > 1 {
                Menu {
                    ForEach(offeredOrigins, id: \.rawValue) { origin in
                        Button {
                            originFilter = origin
                        } label: {
                            if originFilter == origin {
                                Label("\(origin.title)  \(originCount(origin))", systemImage: "checkmark")
                            } else {
                                Text("\(origin.title)  \(originCount(origin))")
                            }
                        }
                        .accessibilityAddTraits(originFilter == origin ? .isSelected : [])
                        .accessibilityIdentifier("favorites-origin-\(origin.rawValue)")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(originFilter.title)
                        Image(systemName: "chevron.down").font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                }
                .disabled(isExportingPhotoBook)
                .accessibilityLabel(String(format: NSLocalizedString("絞り込み、%@", comment: ""), "\(originFilter.title)"))
                .accessibilityIdentifier("favorites-origin-menu")
            }
        }
        .padding(.horizontal, 16).padding(.top, 6)
    }
    let isDedicatedPhotoBookFlow: Bool
    let isEmbedded: Bool
    let readingPositionKey: String?
    let unavailableSavedPhotoCount: Int
    let hasPhotoAccess: Bool
    /// The way to grant access, from the place that knows how (nil: no button).
    let requestPhotoAccess: (() -> Void)?
    let savedStateReadFailed: Bool
    let exportPhotoBook: ([String]) async throws -> PhotoBookPDFExport

    @State private var creationOutput: CreationOutput?
    @State private var selectedExportIdentifiers: Set<String>
    @State private var isExportingPhotoBook = false
    @State private var photoBookExport: LikedPhotoBookExportFile?
    @State private var photoBookExportDirectory: URL?
    @State private var photoBookErrorMessage: String?
    /// 11/21: photos that could not be read in time (iCloud) can be tried again.
    @State private var photoBookErrorCanRetry = false
    /// 11/20: photos the PDF could not include, said once the share sheet
    /// closes, with the scan's own sentence.
    @State private var pendingPhotoBookOmittedCount = 0
    @State private var photoBookOmittedNotice: String?
    @State private var photoBookExportTask: Task<Void, Never>?
#if DEBUG || INTERNAL_PRESENTATION
    @State private var bookDemandPreview: BookDemandPreviewSelection?
#endif

    init(
        photos: [PhotoPresentation],
        startsInExportMode: Bool,
        isEmbedded: Bool = false,
        readingPositionKey: String? = nil,
        unavailableSavedPhotoCount: Int = 0,
        hasPhotoAccess: Bool = true,
        requestPhotoAccess: (() -> Void)? = nil,
        savedStateReadFailed: Bool = false,
        receivedPhotoIdentifiers: Set<String> = [],
        ownCatPhotoIdentifiers: Set<String> = [],
        receivedPhotoSourceLabels: [String: String] = [:],
        catFilterName: String? = nil,
        exportPhotoBook: @escaping ([String]) async throws -> PhotoBookPDFExport
    ) {
        self.photos = photos
        self.catFilterName = catFilterName
        self.receivedPhotoIdentifiers = receivedPhotoIdentifiers
        self.ownCatPhotoIdentifiers = ownCatPhotoIdentifiers
        self.receivedPhotoSourceLabels = receivedPhotoSourceLabels
        self.isDedicatedPhotoBookFlow = startsInExportMode
        self.isEmbedded = isEmbedded
        self.readingPositionKey = readingPositionKey
        self.unavailableSavedPhotoCount = max(0, unavailableSavedPhotoCount)
        self.hasPhotoAccess = hasPhotoAccess
        self.requestPhotoAccess = requestPhotoAccess
        self.savedStateReadFailed = savedStateReadFailed
        self.exportPhotoBook = exportPhotoBook
        _creationOutput = State(initialValue: startsInExportMode ? .pdf : nil)
        _selectedExportIdentifiers = State(initialValue: Set<String>())
    }

    private var isSelectingForExport: Bool {
        creationOutput != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // With nothing to show, the heading stays above the empty state.
            if hasPhotoAccess && !isDedicatedPhotoBookFlow && visiblePhotos.isEmpty { originPicker }
            ZStack {
            if !hasPhotoAccess || visiblePhotos.isEmpty {
                emptyGalleryState
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        // The heading scrolls with the photos, as on the 「すべて」 tab.
                        if !isDedicatedPhotoBookFlow {
                            originPicker.padding(.bottom, 6)
                        }
                        if savedStateReadFailed || unavailableSavedPhotoCount > 0 {
                            unavailableSavedPhotosBanner
                        }
                        ForEach(Array(PhotoLibraryGridRow.rows(visiblePhotos).enumerated()), id: \.element.id) { index, row in
                            PhotoLibraryGridRowView(row: row, spacing: 2) { photo in
                                gridItem(photo)
                                    .accessibilityIdentifier("saved-memory-photo-\(photo.localIdentifier)")
                            }
                            .id(row.id)
                            .photoLibraryReadingRow(row.id, index: index, isGrid: true)
                        }
                    }
                }
                .restoringPhotoLibraryPosition(section: isEmbedded ? (readingPositionKey ?? "favorites") + "." + originFilter.rawValue : nil,
                    firstRow: visiblePhotos.first?.localIdentifier,
                    normalize: { PhotoLibraryGridRow.identifier(containing: $0, in: visiblePhotos) })
            }
        }
        }
        .navigationTitle(isSelectingForExport ? NSLocalizedString("写真を選ぶ", comment: "") : isEmbedded ? NSLocalizedString("写真", comment: "") : NSLocalizedString("お気に入り", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("saved-memories-gallery")
        .accessibilityValue(galleryAccessibilityValue)
        .toolbar {
            // The public PDF entry was removed (10/31); test builds keep 本のイメージ.
            if isCurrentPhotoLibraryPage && hasPhotoAccess && !photos.isEmpty
                && (InternalBuildPresentationAvailability.isAvailable || isSelectingForExport) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selectionToggleTitle) {
                        toggleExportMode()
                    }
                    .disabled(isExportingPhotoBook)
                    .accessibilityIdentifier("saved-memories-selection-toggle")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hasPhotoAccess && isSelectingForExport {
                exportActionBar
            }
        }
        .sheet(item: $photoBookExport, onDismiss: cleanupPhotoBookExport) { export in
            LikedPhotoBookActivityView(activityItems: [export.url])
        }
#if DEBUG || INTERNAL_PRESENTATION
        .sheet(item: $bookDemandPreview) { selection in
            NavigationStack {
                BookDemandPreviewView(photos: selection.photos)
            }
        }
#endif
        .alert(
            NSLocalizedString("PDFを作れませんでした", comment: ""),
            isPresented: Binding(
                get: { photoBookErrorMessage != nil },
                set: { isPresented in
                    if !isPresented { photoBookErrorMessage = nil }
                }
            )
        ) {
            if photoBookErrorCanRetry {
                Button("もう一度") {
                    photoBookErrorMessage = nil
                    createPhotoBookPDF()
                }
            }
            Button("閉じる", role: .cancel) {
                photoBookErrorMessage = nil
            }
        } message: {
            Text(photoBookErrorMessage ?? NSLocalizedString("時間をおいて、もう一度お試しください。", comment: ""))
        }
        .alert(
            photoBookOmittedNotice ?? "",
            isPresented: Binding(
                get: { photoBookOmittedNotice != nil },
                set: { if !$0 { photoBookOmittedNotice = nil } }
            )
        ) {
            Button("閉じる", role: .cancel) { photoBookOmittedNotice = nil }
        }
        .onChange(of: originFilter) { _, _ in
            selectedExportIdentifiers.formIntersection(Set(visiblePhotos.map(\.localIdentifier)))
        }
        .onChange(of: Set(photos.map(\.localIdentifier))) { _, available in
            selectedExportIdentifiers.formIntersection(available)
            if available.isEmpty {
                creationOutput = nil
            }
        }
        .onDisappear {
            photoBookExportTask?.cancel()
            photoBookExportTask = nil
        }
    }

    @ViewBuilder
    private var emptyGalleryState: some View {
        if !hasPhotoAccess {
            ContentUnavailableView {
                Label("写真へのアクセスを許可してください", systemImage: "photo")
            } actions: {
                if let requestPhotoAccess {
                    Button("写真へのアクセスを許可", action: requestPhotoAccess)
                        .buttonStyle(.borderedProminent)
                }
            }
            .accessibilityIdentifier("saved-memories-photo-access-unavailable")
        } else if savedStateReadFailed {
            ContentUnavailableView("お気に入りを開けませんでした", systemImage: "exclamationmark.triangle",
                description: Text("少し待ってから、もう一度お試しください。"))
                .accessibilityIdentifier("saved-memories-state-read-failed")
        } else if unavailableSavedPhotoCount > 0 {
            ContentUnavailableView("お気に入りの写真を表示できません", systemImage: "photo",
                description: Text("写真へのアクセスや、元の写真が残っているかを確かめてください。"))
                .accessibilityIdentifier("saved-memories-photos-unavailable")
        } else if !photos.isEmpty {
            ContentUnavailableView("この範囲にはまだありません", systemImage: "bookmark",
                description: Text("上の切り替えで、ほかのお気に入りを見られます。"))
        } else if let catFilterName {
            // 11/7: say it is one cat's favorites, not that there are none.
            ContentUnavailableView(String(format: NSLocalizedString("%@のお気に入りはまだありません", comment: ""), "\(catFilterName)"), systemImage: "bookmark",
                description: Text("上で「すべての猫」にすると、ほかのお気に入りを見られます。"))
                .accessibilityIdentifier("saved-memories-empty")
        } else {
            ContentUnavailableView("まだありません", systemImage: "bookmark",
                description: Text("写真で「お気に入り」を押すと、ここに並びます"))
                .accessibilityIdentifier("saved-memories-empty")
        }
    }

    private var unavailableSavedPhotosBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            if savedStateReadFailed {
                Label("お気に入りの一部を読み込めませんでした", systemImage: "exclamationmark.triangle")
                Text("少し待ってから、もう一度お試しください。")
            } else {
                Label(String(format: NSLocalizedString("表示できないお気に入りが%@枚あります", comment: ""), "\(unavailableSavedPhotoCount.formatted())"), systemImage: "photo")
                Text("写真へのアクセスや、元の写真が残っているかを確かめてください。")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .accessibilityIdentifier("saved-memories-partially-unavailable")
    }

    private func originThumbnail(_ photo: PhotoPresentation, selectionState: Bool? = nil) -> some View {
        MemoryPhotoThumbnail(photo: photo, selectionState: selectionState)
            .overlay(alignment: .bottomLeading) {
                if receivedPhotoIdentifiers.contains(photo.localIdentifier) {
                    Text(receivedPhotoSourceLabels[photo.localIdentifier] ?? NSLocalizedString("まどから", comment: ""))
                        .font(.caption2.weight(.medium)).foregroundStyle(.white)
                        .lineLimit(2).padding(.horizontal, 6).padding(.vertical, 4)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                        .padding(4).padding(.trailing, selectionState == nil ? 0 : 30)
                        .accessibilityIdentifier("favorite-source-\(photo.localIdentifier)")
                }
            }
    }

    private var galleryAccessibilityValue: String {
        guard hasPhotoAccess else { return NSLocalizedString("お気に入り、写真へのアクセスが必要です", comment: "") }
        if savedStateReadFailed { return String(format: NSLocalizedString("お気に入り、表示できる写真%@枚、一部を読み込めませんでした", comment: ""), "\(visiblePhotos.count.formatted())") }
        if unavailableSavedPhotoCount > 0 {
            return String(format: NSLocalizedString("お気に入り、表示できる写真%@枚、表示できない写真%@枚", comment: ""), "\(visiblePhotos.count.formatted())", "\(unavailableSavedPhotoCount.formatted())")
        }
        return String(format: NSLocalizedString("お気に入り、%@枚", comment: ""), "\(visiblePhotos.count.formatted())")
    }

    @ViewBuilder
    private func gridItem(_ photo: PhotoPresentation) -> some View {
        if isSelectingForExport {
            let isSelected = selectedExportIdentifiers.contains(photo.localIdentifier)
            Button {
                toggleExportSelection(photo.localIdentifier)
            } label: {
                originThumbnail(photo, selectionState: isSelected)
            }
            .buttonStyle(.plain)
            .disabled(
                isExportingPhotoBook
                    || (!isSelected
                        && selectedExportIdentifiers.count
                            >= (creationOutput?.maximumPhotoCount ?? 0))
            )
            .accessibilityLabel(memoryPhotoAccessibilityLabel(photo))
            .accessibilityValue(isSelected ? NSLocalizedString("選択中", comment: "") : NSLocalizedString("未選択", comment: ""))
        } else {
            NavigationLink(value: MemoriesRoute.photo(photo.localIdentifier)) {
                originThumbnail(photo)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(memoryPhotoAccessibilityLabel(photo))
            .accessibilityHint("写真を大きく表示します")
        }
    }

    private var creationTitle: String {
#if DEBUG || INTERNAL_PRESENTATION
        if creationOutput == .bookPreview { return "本のイメージ" }
#endif
        return "PDF"
    }

    private var creationGuide: String {
#if DEBUG || INTERNAL_PRESENTATION
        if creationOutput == .bookPreview { return bookDemandSelectionGuide }
#endif
        return NSLocalizedString("1〜30枚を選んで、PDFとして共有します。", comment: "")
    }

    private var exportActionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text(creationTitle)
                    .font(.headline)
                Spacer()
                Text(String(format: NSLocalizedString("%@枚を選択", comment: ""), "\(selectedExportIdentifiers.count.formatted())"))
                    .font(.subheadline.weight(.semibold))
            }

            Text(creationGuide)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if creationOutput == .pdf {
                Button {
                    if isExportingPhotoBook {
                        photoBookExportTask?.cancel()
                    } else {
                        createPhotoBookPDF()
                    }
                } label: {
                    HStack {
                        if isExportingPhotoBook {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text(isExportingPhotoBook ? NSLocalizedString("作成をキャンセル", comment: "") : NSLocalizedString("PDFとして共有", comment: ""))
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedExportIdentifiers.isEmpty && !isExportingPhotoBook)
                .accessibilityIdentifier("photo-book-export")
            }
#if DEBUG || INTERNAL_PRESENTATION
            if creationOutput == .bookPreview {
                Button {
                    openBookDemandPreview()
                } label: {
                    Label("本のイメージを見る", systemImage: "book.closed")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!BookDemandValidationPolicy.canPreview(
                    selectedPhotoCount: selectedExportIdentifiers.count
                ))
                .accessibilityIdentifier("book-demand-preview")
                .accessibilityHint(bookDemandSelectionGuide)
            }
#endif
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }

#if DEBUG || INTERNAL_PRESENTATION
    private var bookDemandSelectionGuide: String {
        let selectedCount = selectedExportIdentifiers.count
        let requiredCount = BookDemandValidationPolicy.requiredPhotoCount
        if photos.count < requiredCount {
            return "本のイメージには20枚必要です。お気に入りにあと\((requiredCount - photos.count).formatted())枚追加してください。"
        }
        if selectedCount < requiredCount {
            return "あと\((requiredCount - selectedCount).formatted())枚で、本のイメージを確認できます"
        }
        return "選んだ20枚は端末の外へ送りません"
    }

    private func openBookDemandPreview() {
        guard InternalBuildPresentationAvailability.isAvailable else { return }
        guard !isExportingPhotoBook else { return }
        guard creationOutput == .bookPreview else { return }
        let selectedPhotos = photos.filter {
            selectedExportIdentifiers.contains($0.localIdentifier)
        }
        guard BookDemandValidationPolicy.canPreview(
            selectedPhotoCount: selectedPhotos.count
        ) else { return }
        bookDemandPreview = BookDemandPreviewSelection(photos: selectedPhotos)
    }

#endif
    private var selectionToggleTitle: String {
#if DEBUG || INTERNAL_PRESENTATION
        return isSelectingForExport ? "キャンセル" : "本のイメージ"
#else
        return NSLocalizedString("キャンセル", comment: "")
#endif
    }

    private func toggleExportMode() {
        guard !isExportingPhotoBook else { return }

        if isSelectingForExport {
            selectedExportIdentifiers.removeAll()
            if isDedicatedPhotoBookFlow {
                dismiss()
            } else {
                creationOutput = nil
            }
            return
        }
#if DEBUG || INTERNAL_PRESENTATION
        if InternalBuildPresentationAvailability.isAvailable {
            beginCreation(.bookPreview)
        }
#endif
    }

    private func beginCreation(_ output: CreationOutput) {
        selectedExportIdentifiers.removeAll()
        creationOutput = output
    }

    private func toggleExportSelection(_ identifier: String) {
        guard !isExportingPhotoBook, let creationOutput else { return }
        if selectedExportIdentifiers.contains(identifier) {
            selectedExportIdentifiers.remove(identifier)
        } else if selectedExportIdentifiers.count < creationOutput.maximumPhotoCount {
            selectedExportIdentifiers.insert(identifier)
        }
    }

    private func createPhotoBookPDF() {
        guard !isExportingPhotoBook, creationOutput == .pdf else { return }
        let identifiers = Array(selectedExportIdentifiers)
        guard !identifiers.isEmpty else { return }
        isExportingPhotoBook = true
        photoBookExportTask = Task {
            defer {
                isExportingPhotoBook = false
                photoBookExportTask = nil
            }
            do {
                let export = try await exportPhotoBook(identifiers)
                let url = export.url
                if Task.isCancelled {
                    try? FileManager.default.removeItem(
                        at: url.deletingLastPathComponent()
                    )
                    return
                }
                photoBookExportDirectory = url.deletingLastPathComponent()
                pendingPhotoBookOmittedCount = export.omittedPhotoCount
                photoBookExport = LikedPhotoBookExportFile(url: url)
            } catch is CancellationError {
                return
            } catch {
                photoBookErrorCanRetry = (error as? PhotoBookPDFExportError) == .photosNotReadable
                if let exportError = error as? PhotoBookPDFExportError {
                    photoBookErrorMessage = exportError.errorDescription
                        ?? NSLocalizedString("写真のPDFを作れませんでした。写真へのアクセスを確かめて、もう一度お試しください。", comment: "")
                } else {
                    photoBookErrorMessage = NSLocalizedString("写真のPDFを作れませんでした。写真へのアクセスとiPhoneの空き容量を確かめて、もう一度お試しください。", comment: "")
                }
            }
        }
    }

    private func cleanupPhotoBookExport() {
        if let photoBookExportDirectory {
            try? FileManager.default.removeItem(at: photoBookExportDirectory)
        }
        photoBookExportDirectory = nil
        photoBookExport = nil
        if pendingPhotoBookOmittedCount > 0 {
            photoBookOmittedNotice = String(format: NSLocalizedString("読み込めなかった写真が%@枚あります。", comment: ""), "\(pendingPhotoBookOmittedCount.formatted())")
        }
        pendingPhotoBookOmittedCount = 0
    }
}

#if DEBUG || INTERNAL_PRESENTATION
private struct BookDemandPreviewSelection: Identifiable {
    let id = UUID()
    let photos: [PhotoPresentation]
}

private struct BookDemandPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("book-demand-interest-v1") private var hasExpressedInterest = false

    let photos: [PhotoPresentation]

    @State private var currentPage = 0
    @State private var showsInterestConfirmation = false
    @State private var copiedFeedbackText = false

    private var feedbackText: String {
        "『ねこの小さな本』を送料込み\(BookDemandValidationPolicy.proposedPriceLabel)なら購入したいです。"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                preview
                pageControls

                VStack(alignment: .leading, spacing: 12) {
                    Text("ねこの小さな本")
                        .font(.title2.bold())
                    Text("お気に入りの写真20枚からつくる、15cm角・24ページの試作です。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Divider()

                    HStack(alignment: .firstTextBaseline) {
                        Text("1冊・送料込みの検証価格")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(BookDemandValidationPolicy.proposedPriceLabel)
                            .font(.title2.bold())
                    }
                }
                .padding(18)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20)
                )

                Button {
                    hasExpressedInterest = true
                    showsInterestConfirmation = true
                } label: {
                    Label(
                        hasExpressedInterest
                            ? "購入希望を確認する"
                            : "この内容なら購入を希望する",
                        systemImage: hasExpressedInterest ? "checkmark.circle.fill" : "hand.tap"
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("book-demand-interest")

                Text("まだ注文ではなく、決済も行いません。写真・氏名・住所は送信されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if hasExpressedInterest {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("このiPhoneにだけ購入希望を記録しました", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                        Text("運営者へ伝えるには、設定のサポートから次の一文だけを送ってください。写真や住所は添付しないでください。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            UIPasteboard.general.string = feedbackText
                            copiedFeedbackText = true
                        } label: {
                            Label(
                                copiedFeedbackText ? "コピーしました" : "フィードバック文をコピー",
                                systemImage: copiedFeedbackText ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("book-demand-feedback-copy")
                    }
                    .padding(16)
                    .background(
                        Color.accentColor.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 18)
                    )
                }
            }
            .padding(16)
        }
        .navigationTitle("本のイメージ")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(.systemGroupedBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("閉じる") { dismiss() }
            }
        }
        .alert("購入希望を端末内に記録しました", isPresented: $showsInterestConfirmation) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text("注文や決済は行われていません。確認に協力する場合は、画面下の案内から連絡用の文をコピーしてください。")
        }
    }

    private var preview: some View {
        TabView(selection: $currentPage) {
            ForEach(Array(photos.enumerated()), id: \.element.localIdentifier) { index, photo in
                ZStack(alignment: .bottomLeading) {
                    NekoPalette.groupedCard
                    PhotoAssetImageView(
                        localIdentifier: photo.localIdentifier,
                        catBoundingBox: photo.catBoundingBox,
                        targetPixelSize: CGSize(width: 1_200, height: 1_200),
                        targetAspectRatio: 1
                    )
                    .aspectRatio(1, contentMode: .fit)

                    LinearGradient(
                        colors: [.clear, .black.opacity(index == 0 ? 0.68 : 0.38)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    if index == 0 {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("ねこの小さな本")
                                .font(.title3.bold())
                            Text("20枚の思い出から")
                                .font(.caption)
                        }
                        .foregroundStyle(.white)
                        .padding(18)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                }
                .padding(.horizontal, 8)
                .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .aspectRatio(1, contentMode: .fit)
        .accessibilityIdentifier("book-demand-page-preview")
    }

    private var pageControls: some View {
        HStack(spacing: 16) {
            Button {
                currentPage = max(currentPage - 1, 0)
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.bordered)
            .disabled(currentPage == 0)
            .accessibilityLabel("前の写真")

            Spacer()

            Text("\((currentPage + 1).formatted()) / \(photos.count.formatted())")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()

            Spacer()

            Button {
                currentPage = min(currentPage + 1, max(photos.count - 1, 0))
            } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.bordered)
            .disabled(currentPage >= photos.count - 1)
            .accessibilityLabel("次の写真")
        }
    }
}

#endif
private struct LikedPhotoBookExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct LikedPhotoBookActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(
            activityItems: activityItems,
            applicationActivities: nil
        )
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}

private struct MemoryPhotoJPEGSharePayload: Identifiable {
    let id = UUID()
    let jpeg: Data
}

private struct MemoryPhotoJPEGActivityView: UIViewControllerRepresentable {
    let payload: MemoryPhotoJPEGSharePayload

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let jpeg = payload.jpeg
        let itemProvider = NSItemProvider()
        itemProvider.suggestedName = "neko-memory.jpg"
        itemProvider.registerDataRepresentation(
            forTypeIdentifier: UTType.jpeg.identifier,
            visibility: .all
        ) { completion in
            completion(jpeg, nil)
            return nil
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: [itemProvider])
        return UIActivityViewController(activityItemsConfiguration: configuration)
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}

struct PhotoRediscoveryDay: Hashable {
    let date: Date
    let scope: CatProfileScopePresentation
    let allowsPhotoExport: Bool
}

enum PhotoRediscoveryRoute: Hashable, Identifiable {
    case album(sourcePhotoIdentifier: String, scope: CatProfileScopePresentation, album: AlbumRoute)
    case day(PhotoRediscoveryDay)
    case dayPhoto(PhotoRediscoveryDay, localIdentifier: String)

    var id: Self { self }
}

struct PhotoRelatedAlbumLink: Identifiable {
    enum Group: String, CaseIterable {
        case theme = "同じテーマ"
        case cat = "この猫"
        case year = "同じ年"
    }

    let group: Group
    let title: String
    let route: AlbumRoute
    let accessibilityIdentifier: String
    var id: AlbumRoute { route }
}

typealias PhotoRelatedAlbums = (String, CatProfileScopePresentation) -> [PhotoRelatedAlbumLink]
typealias OpenPhotoRelatedAlbum = (PhotoRediscoveryRoute) -> Void

private struct PhotoRelatedAlbumsKey: EnvironmentKey {
    static var defaultValue: PhotoRelatedAlbums? { nil }
}

private struct OpenPhotoRelatedAlbumKey: EnvironmentKey {
    static var defaultValue: OpenPhotoRelatedAlbum? { nil }
}

private struct ClosePhotoRelatedAlbumsKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

private struct PhotoRediscoveryEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

private struct PhotoRediscoveryScopeKey: EnvironmentKey {
    static var defaultValue: CatProfileScopePresentation { .everyone }
}

private struct ReceivedPhotoIdentifiersKey: EnvironmentKey {
    static let defaultValue: Set<String> = []
}

extension EnvironmentValues {
    var photoRelatedAlbums: PhotoRelatedAlbums? {
        get { self[PhotoRelatedAlbumsKey.self] }
        set { self[PhotoRelatedAlbumsKey.self] = newValue }
    }

    var openPhotoRelatedAlbum: OpenPhotoRelatedAlbum? {
        get { self[OpenPhotoRelatedAlbumKey.self] }
        set { self[OpenPhotoRelatedAlbumKey.self] = newValue }
    }

    var closePhotoRelatedAlbums: (() -> Void)? {
        get { self[ClosePhotoRelatedAlbumsKey.self] }
        set { self[ClosePhotoRelatedAlbumsKey.self] = newValue }
    }

    var photoRediscoveryEnabled: Bool {
        get { self[PhotoRediscoveryEnabledKey.self] }
        set { self[PhotoRediscoveryEnabledKey.self] = newValue }
    }

    var photoRediscoveryScope: CatProfileScopePresentation {
        get { self[PhotoRediscoveryScopeKey.self] }
        set { self[PhotoRediscoveryScopeKey.self] = newValue }
    }

    /// Photos copied in from a まど (received). Removing one from favorites
    /// says once that the copy in the Photos app stays.
    var receivedPhotoIdentifiers: Set<String> {
        get { self[ReceivedPhotoIdentifiersKey.self] }
        set { self[ReceivedPhotoIdentifiersKey.self] = newValue }
    }
}

struct PhotoRelatedCloseToolbar: ToolbarContent {
    let close: (() -> Void)?

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if let close {
                Button(action: close) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("関連する写真を閉じる")
                .accessibilityIdentifier("photo-related-close")
            }
        }
    }
}

/// The destination shared by widget deep links and in-app photo links.
/// Paging is gesture-only: there is deliberately no "next" button competing
/// with the primary private action, "お気に入りに追加".
struct PhotoBrowserView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.photoRelatedAlbums) private var relatedAlbums
    @Environment(\.openPhotoRelatedAlbum) private var openRelatedAlbum
    @Environment(\.closePhotoRelatedAlbums) private var closeRelatedAlbums
    @Environment(\.photoRediscoveryScope) private var rediscoveryScope
    @Environment(\.photoRediscoveryEnabled) private var rediscoveryEnabled
    @Environment(\.showcaseOpenOne) private var showcaseOpenOne
    @Environment(\.showcaseAddTargets) private var showcaseAddTargets
    @Environment(\.showcaseAddPhoto) private var showcaseAddPhoto
    @Environment(\.receivedPhotoIdentifiers) private var receivedPhotoIdentifiers
    @State private var pendingReceivedRemoval: String?
    /// Counts only taps that add a favorite, so paging to a photo that is
    /// already a favorite neither bounces nor vibrates (11/11).
    @State private var favoriteAddedTaps = 0

    private static let imageTargetPixelSize = CGSize(width: 1600, height: 1600)
    private static let preheatRadius = 2

    let photos: [PhotoPresentation]
    let libraryPhotos: [PhotoPresentation]
    let initialPhoto: PhotoPresentation
    let widgetShownAt: Date?
    let showsWidgetTiming: Bool
    let setMemorySaved: (String, Bool) -> Void
    let navigationTitleText: String
    let fromCloudyWidget: Bool
    let showsDateAsTitle: Bool
    let legacyBirthday: Date?
    let exportMemoryPhoto: ((String) async throws -> MemoryPhotoJPEGExport)?
    let excludedCatCandidateIdentifiers: Set<String>
    let excludeFromCatCandidates: ([String]) -> Void
    let restoreCatCandidates: ([String]) -> Void
    let profiles: [CatProfilePresentation]
    let assignmentsByPhotoIdentifier: [String: Set<String>]
    let replaceProfileAssignments: ([String: Set<String>]) async -> Bool
    private let browserPhotos: [PhotoPresentation]
    private let dayCollectionDate: Date?
    private let rediscoveryStore: PersonalRediscoveryStore?
    private let browserPhotoIdentifiers: [String]
    private let browserPhotoByIdentifier: [String: PhotoPresentation]
    private let browserIndexByIdentifier: [String: Int]

    @StateObject private var performanceProbe: PhotoBrowserPerformanceProbe
    @State private var showcasePhotoToAdd: String?
    @State private var isAddingToShowcase = false
    @State private var showcaseAddFailed = false
    @State private var showcaseNoticeID: UUID?
    @State private var selectedPhotoIdentifier: String
    @State private var confirmedMemorySavedStates: [String: Bool] = [:]
    @State private var preheatedPhotoIdentifiers: Set<String> = []
    @State private var pendingExclusionIdentifier: String?
    @State private var showsExclusionConfirmation = false
    @State private var showsAssignmentSheet = false
    @State private var isExportingMemoryPhoto = false
    @State private var memoryPhotoExportTask: Task<Void, Never>?
    @State private var memoryPhotoSharePayload: MemoryPhotoJPEGSharePayload?
    @State private var memoryPhotoExportErrorMessage: String?
    @State private var groupDelivery: GroupDeliveryRequest?
    /// A まど photo kept with 「お気に入りに追加」: who sent it and their
    /// ひとこと, read once per opened photo and shown read-only (11/9).
    @State private var groupFavoriteSource: GroupFavoriteSource?
    @State private var showsWidgetInformation = false
    @StateObject private var personalNote: PhotoMemoryNotePresentation
    @State private var personalNotePhoto: PhotoPresentation?

    init(
        photos: [PhotoPresentation],
        libraryPhotos: [PhotoPresentation],
        initialPhoto: PhotoPresentation,
        widgetShownAt: Date?,
        showsWidgetTiming: Bool,
        setMemorySaved: @escaping (String, Bool) -> Void,
        exportMemoryPhoto: ((String) async throws -> MemoryPhotoJPEGExport)? = nil,
        excludedCatCandidateIdentifiers: Set<String>,
        excludeFromCatCandidates: @escaping ([String]) -> Void,
        restoreCatCandidates: @escaping ([String]) -> Void,
        profiles: [CatProfilePresentation],
        assignmentsByPhotoIdentifier: [String: Set<String>],
        replaceProfileAssignments: @escaping ([String: Set<String>]) async -> Bool,
        dayCollectionDate: Date? = nil,
        rediscoveryStore: PersonalRediscoveryStore? = nil,
        memoryNoteStore: PhotoMemoryNoteStore = .shared,
        navigationTitle: String? = nil,
        fromCloudyWidget: Bool = false,
        legacyBirthday: Date? = nil
    ) {
        let constructionStartedAtUptime = ProcessInfo.processInfo.systemUptime
        let browserPhotos = Self.makeBrowserPhotos(
            photos: photos,
            initialPhoto: initialPhoto
        )
        let pagePreparationMilliseconds = Int(
            ((ProcessInfo.processInfo.systemUptime - constructionStartedAtUptime) * 1_000)
                .rounded()
        )

        self.fromCloudyWidget = fromCloudyWidget
        self.showsDateAsTitle = navigationTitle == nil && !fromCloudyWidget
        self.navigationTitleText = navigationTitle ?? (fromCloudyWidget ? NSLocalizedString("この1枚", comment: "") : NSLocalizedString("写真", comment: ""))
        self.legacyBirthday = legacyBirthday
        self.photos = photos
        self.libraryPhotos = libraryPhotos
        self.initialPhoto = initialPhoto
        self.widgetShownAt = widgetShownAt
        self.showsWidgetTiming = showsWidgetTiming
        self.setMemorySaved = setMemorySaved
        self.exportMemoryPhoto = exportMemoryPhoto
        self.excludedCatCandidateIdentifiers = excludedCatCandidateIdentifiers
        self.excludeFromCatCandidates = excludeFromCatCandidates
        self.restoreCatCandidates = restoreCatCandidates
        self.profiles = profiles
        self.assignmentsByPhotoIdentifier = assignmentsByPhotoIdentifier
        self.replaceProfileAssignments = replaceProfileAssignments
        self.dayCollectionDate = dayCollectionDate
        self.rediscoveryStore = rediscoveryStore
        self.browserPhotos = browserPhotos
        browserPhotoIdentifiers = browserPhotos.map(\.localIdentifier)
        // 11/21: makeBrowserPhotos already drops repeated IDs; never trap on user data.
        browserPhotoByIdentifier = Dictionary(
            browserPhotos.map { ($0.localIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        browserIndexByIdentifier = Dictionary(
            browserPhotos.enumerated().map { ($0.element.localIdentifier, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        _performanceProbe = StateObject(
            wrappedValue: PhotoBrowserPerformanceProbe(
                constructionStartedAtUptime: constructionStartedAtUptime,
                pagePreparationMilliseconds: pagePreparationMilliseconds
            )
        )
        _selectedPhotoIdentifier = State(initialValue: initialPhoto.localIdentifier)
        _personalNote = StateObject(wrappedValue: PhotoMemoryNotePresentation(store: memoryNoteStore))
    }

    private var browserContent: some View {
        PhotoDetailLayout {
            VStack(spacing: 8) {
                if let selectedPhoto {
                    // 11/12 (review 16): a plain photo's date is the title; other
                    // titles (「この1枚」…) keep the date under them.
                    if !showsDateAsTitle {
                        photoDate(selectedPhoto).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                    }
                    if fromCloudyWidget, let age = cloudyPhotoAge(selectedPhoto) {
                        Text(age).font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                            .accessibilityIdentifier("cloudy-photo-age")
                    }
                }
            PhotoBrowserPager(
                photos: browserPhotos,
                selectedPhotoIdentifier: $selectedPhotoIdentifier,
                imageTargetPixelSize: Self.imageTargetPixelSize,
                performanceProbe: performanceProbe
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                if false {
                    Text(pagePositionText)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.48), in: Capsule())
                        .padding(12)
                }
            }

            }
            // One shape, always: the layout clamps the footer's height, and the
            // footer scrolls when its content is taller. (A ViewThatFits here
            // flipped between its two shapes under the clamped height and the
            // bottom inset, and the layout never settled: the screen froze.)
            ScrollView { browserFooter }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("photo-browser-actions-scroll")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            // The one main action, always in view (not below the fold).
            if let selectedPhoto, GroupWindowClientProvider.ui != nil {
                Button {
                    groupDelivery = GroupDeliveryRequest(localIdentifier: selectedPhoto.localIdentifier)
                } label: {
                    Label("まどに届ける", systemImage: "paperplane.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                // 11/22: always the main action, also before the first まど
                // (the grey one read as switched off; the sheet offers to make one).
                .buttonStyle(.borderedProminent)
                .disabled(isExportingMemoryPhoto)
                .accessibilityHint("届け先のまどを選んでから、写真とひとことを確認します")
                .accessibilityIdentifier("photo-browser-deliver-group")
                .padding(.horizontal, 16).padding(.vertical, 10)
                // 11/12 (review 16): one band with the actions above it, no step between.
                .background(Self.controlsBand)
            }
        }
    }

    private var browserFooter: some View {
        VStack(spacing: 8) {
            if let selectedPhoto {
                if let source = groupFavoriteSource, source.localIdentifier == selectedPhoto.localIdentifier {
                    groupFavoriteSourceView(source)
                }
                quickActions(selectedPhoto)
                if fromCloudyWidget, let date = selectedPhoto.creationDate,
                   photos(onSameDayAs: date).count > 1 {
                    sameDayLink(for: selectedPhoto, date: date, dateText: NSLocalizedString("同じ日の写真", comment: ""))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cloudy-photo-same-day")
                }
                if let note = personalNote.note(for: selectedPhoto.localIdentifier) {
                    // 11/26: the excerpt is read here only; 「メモ」 above is
                    // the one way in (one place per action).
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "note.text")
                            .accessibilityHidden(true)
                        Text(note.text)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("メモ")
                    .accessibilityValue(note.text)
                    .accessibilityIdentifier("photo-memory-note-excerpt")
                }
                if personalNote.state(for: selectedPhoto.localIdentifier) == .failed {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("メモを読み込めませんでした。")
                            .font(.subheadline)
                        Button("もう一度読み込む", systemImage: "arrow.clockwise") {
                            let identifier = selectedPhoto.localIdentifier
                            Task { await personalNote.load(for: identifier) }
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("photo-memory-note-read-retry")
                    }
                    .accessibilityIdentifier("photo-memory-note-read-error")
                }

            }

            if isExportingMemoryPhoto {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("写真を準備しています…")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Button("キャンセル", role: .cancel) {
                        cancelMemoryPhotoExport()
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityElement(children: .contain)
            }
        }
        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 8 : 16)
        .padding(.vertical, 8)
        .background(Self.controlsBand)
    }

    /// The one colour under the photo, for the actions and the deliver button
    /// (the viewer is always dark: this resolves to the dark gray).
    private static let controlsBand = Color(uiColor: .secondarySystemBackground)

    /// The plain viewer's title is the photo's date (「写真」 said nothing).


    /// The date in the title's place, and the years-ago context under it.
    /// Keeps the identifier and spoken date the row under the bar had.
    /// 11/22: no 「1 / 8」 under the date (swiping says there are more);
    /// VoiceOver still hears the position, in the date's hint.
    @ViewBuilder
    private func titleDate(_ photo: PhotoPresentation) -> some View {
        let spokenDate = photo.creationDate?.formatted(.dateTime.year().month().day()) ?? NSLocalizedString("撮影日不明", comment: "")
        let context = PhotoRediscoveryContext.yearsAgo(for: photo.creationDate)
        let position = browserPhotos.count > 1 ? pagePositionText : nil
        VStack(spacing: 0) {
            Text(spokenDate)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // 11/14: the day once, as the value (it was the label too).
                .accessibilityLabel("撮影日")
                .accessibilityValue(spokenDate)
                .accessibilityHint([context, position].compactMap { $0 }.joined(separator: "、"))
                .accessibilityIdentifier("photo-browser-date")
            if let context {
                // Read as the date's hint.
                Text(context)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
    }

    /// 「○○から」 and, under it, the sender's ひとこと: read-only, never
    /// edited here and never copied into this iPhone's memo (11/9).
    private func groupFavoriteSourceView(_ source: GroupFavoriteSource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(source.senderLabel)
                .font(.subheadline.weight(.semibold))
            if let caption = source.caption {
                Text(caption)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("photo-browser-group-source")
    }

    /// The two things people do with a photo, as icons under it:
    /// お気に入り and メモ. Everything rarer stays in 「…」.
    private func quickActions(_ photo: PhotoPresentation) -> some View {
        let saved = confirmedMemorySavedStates[photo.localIdentifier] ?? photo.isLiked
        let noteState = personalNote.state(for: photo.localIdentifier)
        return HStack(spacing: 0) {
            quickAction(saved ? "bookmark.fill" : "bookmark", NSLocalizedString("お気に入り", comment: ""), tinted: saved,
                        identifier: "photo-browser-bookmark") {
                // The requested state, never a toggle of a stale display.
                if !saved {
                    favoriteAddedTaps += 1
                    setMemorySaved(photo.localIdentifier, true)
                } else if receivedPhotoIdentifiers.contains(photo.localIdentifier) {
                    pendingReceivedRemoval = photo.localIdentifier
                } else {
                    setMemorySaved(photo.localIdentifier, false)
                }
            }
            .accessibilityLabel(saved ? NSLocalizedString("お気に入りから外す", comment: "") : NSLocalizedString("お気に入りに追加", comment: ""))
            .accessibilityHint("自分のお気に入りです。相手には共有されません")
            .accessibilityIdentifier("photo-browser-memory-saved-state")
            .disabled(isExportingMemoryPhoto)
            // The same answer as the まど heart: the symbol bounces and a
            // light tap is felt, only when a favorite is added.
            .symbolEffect(.bounce, value: favoriteAddedTaps)
            .sensoryFeedback(.impact(weight: .light), trigger: favoriteAddedTaps)

            quickAction("square.and.pencil", NSLocalizedString("メモ", comment: ""), tinted: personalNote.note(for: photo.localIdentifier) != nil,
                        identifier: "photo-memory-note-open") {
                personalNotePhoto = photo
            }
            .accessibilityLabel(noteState.actionTitle(hasNote: personalNote.note(for: photo.localIdentifier) != nil))
            .accessibilityHint("自分だけのメモです。相手には送られません")
            .disabled(isExportingMemoryPhoto || noteState.isLoading)

            // 11/22: 「写真を書き出す」 moved into 「…」. Sending to family is
            // 「まどに届ける」 right below, and the photo is already in the
            // Photos app; two send buttons side by side made people choose.
        }
        .accessibilityElement(children: .contain)
    }

    private func quickAction(_ systemImage: String, _ title: String, tinted: Bool,
                             identifier: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage).font(.title3)
                Text(title).font(.footnote)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            // 11/7: readable size and full contrast on black; the accent still marks "on".
            .foregroundStyle(tinted ? Color.accentColor : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func photoDate(_ photo: PhotoPresentation) -> some View {
        if let creationDate = photo.creationDate {
            let spokenDate = creationDate.formatted(.dateTime.year().month().day())
            let dateText = dynamicTypeSize.isAccessibilitySize
                ? creationDate.formatted(date: .numeric, time: .omitted) : spokenDate
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                photoDateLabel(dateText, photo: photo, showsCollectionIcon: false)
                if browserPhotos.count > 1 {
                    Text(pagePositionText)
                        .font(.subheadline.monospacedDigit())
                        .accessibilityIdentifier("photo-browser-position")
                }
            }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("撮影日")
                .accessibilityValue(spokenDate)
                .accessibilityHint(PhotoRediscoveryContext.yearsAgo(for: photo.creationDate) ?? "")
                .accessibilityIdentifier("photo-browser-date")
        } else {
            Text("撮影日不明")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func sameDayLink(for photo: PhotoPresentation, date: Date, dateText: String) -> some View {
        if closeRelatedAlbums != nil {
            // Only the independent exploration sheet registers these routes.
            // Outside it, preserve item/destination-based navigation and Back.
            NavigationLink(value: PhotoRediscoveryRoute.day(PhotoRediscoveryDay(
                date: date, scope: rediscoveryScope, allowsPhotoExport: exportMemoryPhoto != nil
            ))) {
                sameDayLinkLabel(photo: photo, dateText: dateText)
            }
        } else {
            NavigationLink {
                dayPhotosView(for: date)
            } label: {
                sameDayLinkLabel(photo: photo, dateText: dateText)
            }
        }
    }

    private func sameDayLinkLabel(photo: PhotoPresentation, dateText: String) -> some View {
        Label("同じ日の猫写真", systemImage: "photo.stack")
    }

    private func photoDateLabel(_ dateText: String, photo: PhotoPresentation,
                                showsCollectionIcon: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !dynamicTypeSize.isAccessibilitySize,
               let context = PhotoRediscoveryContext.yearsAgo(for: photo.creationDate) {
                Text(context).font(.caption).foregroundStyle(.secondary)
            }
            if showsCollectionIcon {
                Label(dateText, systemImage: "photo.stack").font(.subheadline)
            } else {
                Text(dateText).font(.subheadline)
            }
        }
    }

    private var browserNavigation: some View {
        browserContent
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if showsDateAsTitle, let selectedPhoto {
                // The bar keeps 「写真」 as its name (back buttons, VoiceOver
                // rotor); the date is what is drawn in its place.
                ToolbarItem(placement: .principal) { titleDate(selectedPhoto) }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                // お気に入り・メモ are under the photo. 「…」 holds the rest.
                Menu {
                    // 「この1枚」 has the same link under the photo; one door (11/8).
                    if rediscoveryEnabled, !fromCloudyWidget,
                       let photo = selectedPhoto, let date = photo.creationDate,
                       dayCollectionDate.map({ Calendar.current.isDate($0, inSameDayAs: date) }) != true {
                        sameDayLink(for: photo, date: date, dateText: NSLocalizedString("同じ日の写真", comment: ""))
                            .accessibilityIdentifier("photo-browser-same-day")
                    }
                    Menu {
                        relatedAlbumsMenu
                    } label: {
                        // 11/7: these are photo groups (the 写真 tab's themes, the cat,
                        // the year), not the アルバム tab's works; named as the list it opens.
                        Label("関連する写真", systemImage: "rectangle.stack")
                    }
                    .disabled((relatedAlbums?(selectedPhotoIdentifier, rediscoveryScope) ?? []).isEmpty)
                    if exportMemoryPhoto != nil {
                        // The public page (privacy 12) names this action 「写真を書き出す」.
                        Button {
                            beginMemoryPhotoExport(selectedPhotoIdentifier)
                        } label: {
                            Label("写真を書き出す", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityHint("位置情報などを除いた画像を共有します")
                        .accessibilityIdentifier("photo-browser-export")
                        .disabled(isExportingMemoryPhoto)
                    }
                    // 「見せる写真に追加」 is done from 写真を見せる's own picker, not here.
                    // Saving is 自動保存 only (10/31): no one-photo copy from here.
                    Divider()
                    if showsWidgetTiming {
                        Button {
                            showsWidgetInformation = true
                        } label: {
                            Label("ウィジェットの表示について", systemImage: "info.circle")
                        }
                        Divider()
                    }
                    if !profiles.isEmpty,
                       !excludedCatCandidateIdentifiers.contains(selectedPhotoIdentifier) {
                        Button {
                            showsAssignmentSheet = true
                        } label: {
                            Label("写っている猫を選ぶ", systemImage: "cat")
                        }
                    }
                    if excludedCatCandidateIdentifiers.contains(selectedPhotoIdentifier) {
                        Button {
                            restoreCatCandidates([selectedPhotoIdentifier])
                        } label: {
                            Label("猫の写真に戻す", systemImage: "arrow.uturn.backward.circle")
                        }
                    } else {
                        // 11/7: destructive, the same as in the album grid.
                        Button(role: .destructive) {
                            pendingExclusionIdentifier = selectedPhotoIdentifier
                            showsExclusionConfirmation = true
                        } label: {
                            Label("猫の写真から外す", systemImage: "eye.slash")
                        }
                    }
                } label: {
                    Label("写真メニュー", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("photo-browser-related")
                .accessibilityLabel("写真のその他の操作")
            }
        }
    }

    @ViewBuilder
    private var relatedAlbumsMenu: some View {
        let links = relatedAlbums?(selectedPhotoIdentifier, rediscoveryScope) ?? []
        if let openRelatedAlbum, !links.isEmpty {
            Group {
                ForEach(PhotoRelatedAlbumLink.Group.allCases, id: \.self) { group in
                    let groupLinks = links.filter { $0.group == group }
                    if !groupLinks.isEmpty {
                        Section(NSLocalizedString(group.rawValue, comment: "")) {
                            ForEach(groupLinks) { link in
                                Button {
                                    openRelatedAlbum(.album(
                                        sourcePhotoIdentifier: selectedPhotoIdentifier,
                                        scope: rediscoveryScope, album: link.route
                                    ))
                                } label: {
                                    Text(link.title)
                                }
                                .accessibilityIdentifier(link.accessibilityIdentifier)
                                .accessibilityLabel(String(format: NSLocalizedString("%@、%@", comment: ""), NSLocalizedString(group.rawValue, comment: ""), link.title))
                                .accessibilityHint("関連する写真の一覧を開きます。閉じると元の写真に戻ります")
                            }
                        }
                    }
                }
            }
        }
    }

    private func memoryNoteContext(for photo: PhotoPresentation) -> PhotoMemoryNoteContext {
        let assigned = assignmentsByPhotoIdentifier[photo.localIdentifier] ?? []
        let cats = profiles.compactMap { profile -> PhotoMemoryNoteCat? in
            guard assigned.contains(profile.identifier), let id = UUID(uuidString: profile.identifier) else { return nil }
            return PhotoMemoryNoteCat(id: id, name: profile.displayName)
        }
        return PhotoMemoryNoteContext(capturedAt: photo.creationDate, cats: cats)
    }

    private var browserDialogs: some View {
        browserNavigation
        .overlay(alignment: .bottom) {
            if let noticeID = showcaseNoticeID {
                Label("見せる写真に追加しました", systemImage: "checkmark")
                    .font(.subheadline).foregroundStyle(.white).padding(12)
                    .background(.black.opacity(0.85), in: Capsule()).padding(.bottom, 100)
                    .accessibilityIdentifier("photo-browser-showcase-added")
                    .id(noticeID)
                    // 11/14: it goes in three seconds, so VoiceOver reads it as it shows.
                    .onAppear { AccessibilityNotification.Announcement(NSLocalizedString("見せる写真に追加しました", comment: "")).post() }
                    .task {
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { showcaseNoticeID = nil }
                    }
            }
        }
        .confirmationDialog("追加先を選ぶ", isPresented: Binding(
            get: { showcasePhotoToAdd != nil }, set: { if !$0 { showcasePhotoToAdd = nil } }
        )) {
            if let identifier = showcasePhotoToAdd {
                ForEach(showcaseAddTargets) { target in
                    Button(target.title) {
                        showcasePhotoToAdd = nil
                        addToShowcase(identifier, scopeID: target.id)
                    }
                }
            }
        }
        .alert("写真を追加できませんでした", isPresented: $showcaseAddFailed) {
            Button("閉じる", role: .cancel) {}
        }
        .sheet(item: $personalNotePhoto) { photo in
            PhotoMemoryNoteEditor(photo: photo, store: personalNote.store,
                context: memoryNoteContext(for: photo)) {
                Task { await personalNote.load(for: selectedPhotoIdentifier) }
            }
            .environment(\.dynamicTypeSize, dynamicTypeSize)
        }
        .alert("ウィジェットの表示について", isPresented: $showsWidgetInformation) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(widgetTimingMessage)
        }
        .confirmationDialog(
            NSLocalizedString("猫の写真から外しますか？", comment: ""),
            isPresented: $showsExclusionConfirmation,
            titleVisibility: .visible
        ) {
            Button("猫の写真から外す", role: .destructive) {
                guard let identifier = pendingExclusionIdentifier else { return }
                pendingExclusionIdentifier = nil
                excludeFromCatCandidates([identifier])
            }
            Button("キャンセル", role: .cancel) {
                pendingExclusionIdentifier = nil
            }
        } message: {
            Text("写真アプリの写真は消えません。設定の「写真の表示と整理」→「出さない写真」から戻せます。")
        }
        .sheet(isPresented: $showsAssignmentSheet) {
            CatPhotoAssignmentSheet(
                photoIdentifiers: [selectedPhotoIdentifier],
                profiles: profiles,
                initialAssignmentsByPhotoIdentifier: [
                    selectedPhotoIdentifier:
                        assignmentsByPhotoIdentifier[selectedPhotoIdentifier] ?? []
                ],
                save: replaceProfileAssignments
            )
        }
        .sheet(item: $memoryPhotoSharePayload, onDismiss: clearMemoryPhotoSharePayload) {
            payload in
            MemoryPhotoJPEGActivityView(payload: payload)
        }
    }

    var body: some View {
        browserDialogs
        .confirmationDialog("お気に入りから外しますか？", isPresented: Binding(
            get: { pendingReceivedRemoval != nil }, set: { if !$0 { pendingReceivedRemoval = nil } }),
            titleVisibility: .visible) {
            Button("お気に入りから外す", role: .destructive) {
                if let identifier = pendingReceivedRemoval { setMemorySaved(identifier, false) }
                pendingReceivedRemoval = nil
            }
            Button("キャンセル", role: .cancel) { pendingReceivedRemoval = nil }
        } message: {
            Text("写真アプリへコピーした写真は残ります。")
        }
        .task(id: selectedPhotoIdentifier) {
            CloudyWindowStore.shared.noteViewed(photoID: selectedPhotoIdentifier)
            await personalNote.load(for: selectedPhotoIdentifier)
        }
        .task(id: selectedPhotoIdentifier) {
            // Only photos copied in from a まど are looked up, once each time
            // one is opened; other photos read nothing.
            let identifier = selectedPhotoIdentifier
            guard receivedPhotoIdentifiers.contains(identifier) else { groupFavoriteSource = nil; return }
            if groupFavoriteSource?.localIdentifier == identifier { return }
            let source = await GroupFavoriteSource.load(localIdentifier: identifier)
            guard !Task.isCancelled, identifier == selectedPhotoIdentifier else { return }
            groupFavoriteSource = source
        }
        .sheet(item: $groupDelivery) { request in
            if let client = GroupWindowClientProvider.ui {
                GroupLibraryDeliverySheet(client: client, localIdentifier: request.localIdentifier)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .confirmedMemorySavedStateChanged)) { notification in
            guard let change = notification.object as? ConfirmedMemorySavedState,
                  browserPhotoByIdentifier[change.localIdentifier] != nil else { return }
            confirmedMemorySavedStates[change.localIdentifier] = change.isSaved
        }
        .alert(
            NSLocalizedString("写真を書き出せませんでした", comment: ""),
            isPresented: Binding(
                get: { memoryPhotoExportErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        memoryPhotoExportErrorMessage = nil
                    }
                }
            )
        ) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(memoryPhotoExportErrorMessage ?? NSLocalizedString("もう一度お試しください。", comment: ""))
        }
        .onAppear {
            performanceProbe.recordContainerAppearance()
            updatePhotoPreheating()
        }
        .onChange(of: selectedPhotoIdentifier) { _, _ in
            cancelMemoryPhotoExport()
            updatePhotoPreheating()
        }
        .onChange(of: browserPhotoIdentifiers) { _, identifiers in
            if !identifiers.contains(selectedPhotoIdentifier),
               let first = identifiers.first {
                selectedPhotoIdentifier = first
            }
            updatePhotoPreheating()
        }
        .onDisappear {
            cancelMemoryPhotoExport()
            clearMemoryPhotoSharePayload()
            PhotoAssetImagePipeline.stopCachingFullImages(
                localIdentifiers: Array(preheatedPhotoIdentifiers),
                targetPixelSize: Self.imageTargetPixelSize
            )
            preheatedPhotoIdentifiers.removeAll()
        }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            performanceProbe.writeInitialWindowLog(
                pageCount: browserPhotos.count,
                requestedPagePosition: browserPhotos.firstIndex(where: {
                    $0.localIdentifier == initialPhoto.localIdentifier
                }).map { $0 + 1 } ?? -1,
                settledPagePosition: browserPhotos.firstIndex(where: {
                    $0.localIdentifier == selectedPhotoIdentifier
                }).map { $0 + 1 } ?? -1,
                explicitlyPreheatedPageCount: preheatedPhotoIdentifiers.count
            )
        }
    }


    private func cloudyPhotoAge(_ photo: PhotoPresentation) -> String? {
        guard let date = photo.creationDate else { return nil }
        func ageText(since birthday: Date) -> String? {
            guard date >= birthday else { return nil }
            let components = CloudyWindowStore.calendar.dateComponents([.year, .month], from: birthday, to: date)
            let years = components.year ?? 0, months = components.month ?? 0
            return years == 0 ? String(format: NSLocalizedString("生後%@か月ごろ", comment: ""), NekoDisplayLocale.usesEnglish ? NekoDisplayLocale.monthCount(months) : String(months)) : String(format: NSLocalizedString("%@歳ごろ", comment: ""), "\(years)")
        }
        if profiles.isEmpty, let legacyBirthday { return ageText(since: legacyBirthday) }
        let assigned = assignmentsByPhotoIdentifier[photo.localIdentifier] ?? []
        let values = profiles.filter { assigned.contains($0.identifier) }.compactMap { profile -> String? in
            let birthday = profile.lifeDates.birthday
                ?? (profile.lifeReference?.kind == .birthday ? profile.lifeReference : nil)
            guard let birthday, let age = ageText(since: birthday.date) else { return nil }
            return String(format: NSLocalizedString("%@・%@", comment: ""), "\(profile.displayName)", "\(age)")
        }
        return values.isEmpty ? nil : values.joined(separator: "　")
    }

    private func addToShowcase(_ identifier: String, scopeID: String) {
        guard let showcaseAddPhoto, !isAddingToShowcase else { return }
        isAddingToShowcase = true
        Task { @MainActor in
            defer { isAddingToShowcase = false }
            do {
                try await showcaseAddPhoto(identifier, scopeID)
                showcaseNoticeID = UUID()
            } catch { showcaseAddFailed = true }
        }
    }

    private func beginMemoryPhotoExport(_ localIdentifier: String) {
        guard let exportMemoryPhoto, !isExportingMemoryPhoto else { return }

        memoryPhotoExportTask?.cancel()
        memoryPhotoExportErrorMessage = nil
        isExportingMemoryPhoto = true
        memoryPhotoExportTask = Task { @MainActor in
            defer {
                isExportingMemoryPhoto = false
                memoryPhotoExportTask = nil
            }

            do {
                let export = try await exportMemoryPhoto(localIdentifier)
                try Task.checkCancellation()
                memoryPhotoSharePayload = MemoryPhotoJPEGSharePayload(jpeg: export.jpeg)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if let exportError = error as? MemoryPhotoJPEGExportError {
                    memoryPhotoExportErrorMessage = exportError.errorDescription
                        ?? NSLocalizedString("写真を準備できませんでした。もう一度お試しください。", comment: "")
                } else {
                    memoryPhotoExportErrorMessage =
                        NSLocalizedString("写真を準備できませんでした。もう一度お試しください。", comment: "")
                }
            }
        }
    }

    private func cancelMemoryPhotoExport() {
        memoryPhotoExportTask?.cancel()
    }

    private func clearMemoryPhotoSharePayload() {
        memoryPhotoSharePayload = nil
    }

    private static func makeBrowserPhotos(
        photos: [PhotoPresentation],
        initialPhoto: PhotoPresentation
    ) -> [PhotoPresentation] {
        var seenIdentifiers = Set<String>()
        var ordered: [PhotoPresentation] = []
        ordered.reserveCapacity(photos.count + 1)
        for photo in photos {
            if seenIdentifiers.insert(photo.localIdentifier).inserted {
                ordered.append(photo)
            }
        }
        if seenIdentifiers.insert(initialPhoto.localIdentifier).inserted {
            ordered.append(initialPhoto)
        }
        // The caller owns the collection's meaning: Memories passes
        // newest-saved first, while curated albums pass their own deliberate
        // order. Re-sorting everything by capture date here broke that
        // context as soon as a person opened the detail pager.
        return ordered
    }

    private var selectedPhoto: PhotoPresentation? {
        browserPhotoByIdentifier[selectedPhotoIdentifier]
    }

    /// Preheat the current photo and two neighbours on either side. The lazy
    /// native pager remains responsible for page lifetime; PhotoKit only keeps
    /// this small display-sized cache window ready for the next native swipe.
    private var nearbyPhotoIdentifiers: Set<String> {
        let orderedPhotos = browserPhotos
        guard let selectedIndex = browserIndexByIdentifier[selectedPhotoIdentifier] else {
            return Set(orderedPhotos.prefix(1).map(\.localIdentifier))
        }
        let lowerBound = max(selectedIndex - Self.preheatRadius, orderedPhotos.startIndex)
        let upperBound = min(
            selectedIndex + Self.preheatRadius,
            orderedPhotos.index(before: orderedPhotos.endIndex)
        )
        return Set(orderedPhotos[lowerBound...upperBound].map(\.localIdentifier))
    }

    private func updatePhotoPreheating() {
        let nextIdentifiers = nearbyPhotoIdentifiers
        let identifiersToStop = preheatedPhotoIdentifiers.subtracting(nextIdentifiers)
        let identifiersToStart = nextIdentifiers.subtracting(preheatedPhotoIdentifiers)

        PhotoAssetImagePipeline.stopCachingFullImages(
            localIdentifiers: Array(identifiersToStop),
            targetPixelSize: Self.imageTargetPixelSize
        )
        PhotoAssetImagePipeline.startCachingFullImages(
            localIdentifiers: Array(identifiersToStart),
            targetPixelSize: Self.imageTargetPixelSize
        )
        preheatedPhotoIdentifiers = nextIdentifiers
    }

    private var pagePositionText: String {
        guard let selectedIndex = browserIndexByIdentifier[selectedPhotoIdentifier] else {
            return ""
        }
        return "\((selectedIndex + 1).formatted()) / \(browserPhotos.count.formatted())"
    }

    private func photos(onSameDayAs date: Date) -> [PhotoPresentation] {
        libraryPhotos
            .filter { photo in
                guard !excludedCatCandidateIdentifiers.contains(photo.localIdentifier),
                      let creationDate = photo.creationDate else { return false }
                return Calendar.current.isDate(creationDate, inSameDayAs: date)
            }
            .sorted {
                ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast)
            }
    }

    private func dayPhotosView(for date: Date) -> some View {
        let dayPhotos = photos(onSameDayAs: date)
        return DayPhotosView(date: date, photos: dayPhotos) { photo in
            PhotoBrowserView(
                photos: dayPhotos,
                libraryPhotos: libraryPhotos,
                initialPhoto: photo,
                widgetShownAt: nil,
                showsWidgetTiming: false,
                setMemorySaved: setMemorySaved,
                exportMemoryPhoto: exportMemoryPhoto,
                excludedCatCandidateIdentifiers: excludedCatCandidateIdentifiers,
                excludeFromCatCandidates: excludeFromCatCandidates,
                restoreCatCandidates: restoreCatCandidates,
                profiles: profiles,
                assignmentsByPhotoIdentifier: assignmentsByPhotoIdentifier,
                replaceProfileAssignments: replaceProfileAssignments,
                dayCollectionDate: date
            )
        }
    }

    private var widgetTimingMessage: String {
        var lines = [NSLocalizedString("ウィジェットの写真は時間とともに変わります", comment: "")]
        if let widgetShownAt {
            lines.append(lastChangedText(since: widgetShownAt, now: .now))
        }
        lines.append(NSLocalizedString("切り替わる時刻は目安で、iPhoneの都合で前後します", comment: ""))
        return lines.joined(separator: "\n")
    }

    private func lastChangedText(since date: Date, now: Date) -> String {
        let elapsedMinutes = max(Int(now.timeIntervalSince(date) / 60), 0)
        if elapsedMinutes <= 1 {
            return NSLocalizedString("最後に変わったのは約1分前", comment: "")
        }
        return String(format: NSLocalizedString("最後に変わったのは約%@分前", comment: ""), "\(elapsedMinutes.formatted())")
    }
}

/// UIKit's page controller keeps only the visible page and its neighbours.
/// SwiftUI's `LazyHStack + scrollPosition` still constructed every preceding
/// page when opening a photo near the end of a large library (375 pages for a
/// single device tap in diagnostics). This bounded adapter makes initial cost
/// independent of the selected photo's position.
private struct PhotoBrowserPager: UIViewControllerRepresentable {
    let photos: [PhotoPresentation]
    @Binding var selectedPhotoIdentifier: String
    let imageTargetPixelSize: CGSize
    let performanceProbe: PhotoBrowserPerformanceProbe

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal
        )
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .black
        context.coordinator.update(parent: self, controller: controller)
        return controller
    }

    func updateUIViewController(
        _ uiViewController: UIPageViewController,
        context: Context
    ) {
        context.coordinator.update(parent: self, controller: uiViewController)
    }

    static func dismantleUIViewController(
        _ uiViewController: UIPageViewController,
        coordinator: Coordinator
    ) {
        uiViewController.dataSource = nil
        uiViewController.delegate = nil
        coordinator.removeAllControllers()
    }

    @MainActor
    final class Coordinator: NSObject,
        UIPageViewControllerDataSource,
        UIPageViewControllerDelegate {
        private var parent: PhotoBrowserPager
        private var photoByIdentifier: [String: PhotoPresentation] = [:]
        private var indexByIdentifier: [String: Int] = [:]
        private var identifiersByController: [ObjectIdentifier: String] = [:]
        private weak var pageController: UIPageViewController?
        private var zoomedPhotoIdentifier: String?

        init(parent: PhotoBrowserPager) {
            self.parent = parent
            super.init()
        }

        func update(
            parent: PhotoBrowserPager,
            controller: UIPageViewController
        ) {
            let previousIndex = indexByIdentifier[self.parent.selectedPhotoIdentifier]
            self.parent = parent
            pageController = controller
            if zoomedPhotoIdentifier != parent.selectedPhotoIdentifier {
                zoomedPhotoIdentifier = nil
                setPagingEnabled(true)
            }
            // 11/21: never trap on user data; a repeated ID keeps its first page.
            photoByIdentifier = Dictionary(
                parent.photos.map { ($0.localIdentifier, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            indexByIdentifier = Dictionary(
                parent.photos.enumerated().map { ($0.element.localIdentifier, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )

            guard !parent.photos.isEmpty else {
                controller.setViewControllers([], direction: .forward, animated: false)
                identifiersByController.removeAll()
                return
            }

            let requestedIdentifier = photoByIdentifier[parent.selectedPhotoIdentifier] == nil
                ? parent.photos[0].localIdentifier
                : parent.selectedPhotoIdentifier
            if requestedIdentifier != parent.selectedPhotoIdentifier {
                parent.selectedPhotoIdentifier = requestedIdentifier
            }

            if let visible = controller.viewControllers?.first,
               identifier(for: visible) == requestedIdentifier {
                refresh(visible, identifier: requestedIdentifier)
                return
            }

            guard let requestedController = makeController(
                identifier: requestedIdentifier
            ) else { return }
            let requestedIndex = indexByIdentifier[requestedIdentifier] ?? 0
            let direction: UIPageViewController.NavigationDirection =
                requestedIndex >= (previousIndex ?? requestedIndex) ? .forward : .reverse
            controller.setViewControllers(
                [requestedController],
                direction: direction,
                animated: false
            )
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            adjacentController(to: viewController, offset: -1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            adjacentController(to: viewController, offset: 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            guard completed,
                  let visible = pageViewController.viewControllers?.first,
                  let identifier = identifier(for: visible) else { return }
            parent.selectedPhotoIdentifier = identifier
        }

        func removeAllControllers() {
            setPagingEnabled(true)
            identifiersByController.removeAll()
            pageController = nil
            zoomedPhotoIdentifier = nil
        }

        private func photoZoomChanged(_ isZoomed: Bool, identifier: String) {
            // An offscreen neighbour can finish loading or disappear later;
            // only the currently selected photo may suspend horizontal paging.
            guard identifier == parent.selectedPhotoIdentifier else { return }
            zoomedPhotoIdentifier = isZoomed ? identifier : nil
            setPagingEnabled(!isZoomed)
        }

        private func setPagingEnabled(_ enabled: Bool) {
            pageController?.view.subviews.compactMap { $0 as? UIScrollView }
                .forEach { $0.isScrollEnabled = enabled }
        }

        private func adjacentController(
            to controller: UIViewController,
            offset: Int
        ) -> UIViewController? {
            guard let identifier = identifier(for: controller),
                  let index = indexByIdentifier[identifier] else { return nil }
            let targetIndex = index + offset
            guard parent.photos.indices.contains(targetIndex) else { return nil }
            return makeController(
                identifier: parent.photos[targetIndex].localIdentifier
            )
        }

        private func makeController(identifier: String) -> UIViewController? {
            guard let photo = photoByIdentifier[identifier] else { return nil }
            let controller = UIHostingController(
                rootView: PhotoBrowserPage(
                    photo: photo,
                    imageTargetPixelSize: parent.imageTargetPixelSize,
                    performanceProbe: parent.performanceProbe,
                    onZoomChange: { [weak self] isZoomed in
                        self?.photoZoomChanged(isZoomed, identifier: identifier)
                    }
                )
            )
            controller.view.backgroundColor = .black
            identifiersByController[ObjectIdentifier(controller)] = identifier
            return controller
        }

        private func identifier(for controller: UIViewController) -> String? {
            identifiersByController[ObjectIdentifier(controller)]
        }

        private func refresh(
            _ controller: UIViewController,
            identifier: String
        ) {
            guard let photo = photoByIdentifier[identifier],
                  let hostingController = controller as? UIHostingController<PhotoBrowserPage>
            else { return }
            guard hostingController.rootView.photo != photo else { return }
            hostingController.rootView = PhotoBrowserPage(
                photo: photo,
                imageTargetPixelSize: parent.imageTargetPixelSize,
                performanceProbe: parent.performanceProbe,
                onZoomChange: { [weak self] isZoomed in
                    self?.photoZoomChanged(isZoomed, identifier: identifier)
                }
            )
        }
    }
}

@MainActor
private struct PhotoBrowserPage: View {
    let photo: PhotoPresentation
    let imageTargetPixelSize: CGSize
    let performanceProbe: PhotoBrowserPerformanceProbe
    let onZoomChange: (Bool) -> Void

    init(
        photo: PhotoPresentation,
        imageTargetPixelSize: CGSize,
        performanceProbe: PhotoBrowserPerformanceProbe,
        onZoomChange: @escaping (Bool) -> Void
    ) {
        self.photo = photo
        self.imageTargetPixelSize = imageTargetPixelSize
        self.performanceProbe = performanceProbe
        self.onZoomChange = onZoomChange
        performanceProbe.recordConstructedPage(localIdentifier: photo.localIdentifier)
    }

    var body: some View {
        PhotoAssetImageView(
            localIdentifier: photo.localIdentifier,
            targetPixelSize: imageTargetPixelSize,
            targetAspectRatio: 1,
            showsFullImage: true,
            allowsZoom: true,
            onZoomChange: onZoomChange
        )
    }
}

/// One summary entry per browser presentation is enough to verify on a real
/// device that a large library remains lazy. Avoiding per-page file writes keeps
/// the probe from changing the behavior it is measuring.
@MainActor
private final class PhotoBrowserPerformanceProbe: ObservableObject {
    private let constructionStartedAtUptime: TimeInterval
    private let pagePreparationMilliseconds: Int
    private var containerAppearanceMilliseconds: Int?
    private var constructedPhotoIdentifiers: Set<String> = []
    private var didWriteInitialWindowLog = false

    init(
        constructionStartedAtUptime: TimeInterval,
        pagePreparationMilliseconds: Int
    ) {
        self.constructionStartedAtUptime = constructionStartedAtUptime
        self.pagePreparationMilliseconds = pagePreparationMilliseconds
    }

    func recordContainerAppearance() {
        guard containerAppearanceMilliseconds == nil else { return }
        containerAppearanceMilliseconds = Int(
            ((ProcessInfo.processInfo.systemUptime - constructionStartedAtUptime) * 1_000)
                .rounded()
        )
    }

    func recordConstructedPage(localIdentifier: String) {
        guard !didWriteInitialWindowLog else { return }
        constructedPhotoIdentifiers.insert(localIdentifier)
    }

    func writeInitialWindowLog(
        pageCount: Int,
        requestedPagePosition: Int,
        settledPagePosition: Int,
        explicitlyPreheatedPageCount: Int
    ) {
        guard !didWriteInitialWindowLog else { return }
        didWriteInitialWindowLog = true
        let constructedPageCount = constructedPhotoIdentifiers.count
        constructedPhotoIdentifiers.removeAll(keepingCapacity: false)
        SharedLog.app.info(
            "photo-browser",
            "Initial lazy paging window measured",
            metadata: [
                "pager": "bounded-native-paging",
                "page_count": String(pageCount),
                "requested_page_position": String(requestedPagePosition),
                "settled_page_position": String(settledPagePosition),
                "page_model_prepare_ms": String(pagePreparationMilliseconds),
                "construction_to_appear_ms": String(containerAppearanceMilliseconds ?? -1),
                "constructed_pages_500ms": String(constructedPageCount),
                "explicit_preheat_pages": String(explicitlyPreheatedPageCount)
            ]
        )
    }
}

struct DayPhotosView: View {
    let date: Date
    let photos: [PhotoPresentation]
    let navigationContext: PhotoRediscoveryDay?
    let photoDestination: ((PhotoPresentation) -> PhotoBrowserView)?

    init(date: Date, photos: [PhotoPresentation], navigationContext: PhotoRediscoveryDay? = nil,
         photoDestination: ((PhotoPresentation) -> PhotoBrowserView)? = nil) {
        self.date = date
        self.photos = photos
        self.navigationContext = navigationContext
        self.photoDestination = photoDestination
    }

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 2),
        count: 3
    )

    var body: some View {
        ScrollView {
            if photos.isEmpty {
                ContentUnavailableView(
                    NSLocalizedString("この日の写真を表示できません", comment: ""),
                    systemImage: "photo.stack",
                    description: Text("写真へのアクセスや、使う写真を確かめてください。")
                )
                .frame(maxWidth: .infinity, minHeight: 420)
            } else {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(photos) { photo in
                        photoLink(photo)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("day-photos-photo-\(photo.localIdentifier)")
                        .accessibilityLabel(
                            photo.creationDate.map {
                                String(format: NSLocalizedString("%@に撮影した写真", comment: ""), "\($0.formatted(.dateTime.hour().minute()))")
                            } ?? NSLocalizedString("撮影時刻不明の写真", comment: "")
                        )
                        .accessibilityHint("写真を大きく表示します")
                    }
                }
            }
        }
        .navigationTitle(date.formatted(.dateTime.year().month().day()))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func photoLink(_ photo: PhotoPresentation) -> some View {
        if let navigationContext {
            NavigationLink(value: PhotoRediscoveryRoute.dayPhoto(
                navigationContext, localIdentifier: photo.localIdentifier
            )) {
                thumbnail(photo)
            }
        } else if let photoDestination {
            NavigationLink {
                photoDestination(photo)
            } label: {
                thumbnail(photo)
            }
        }
    }

    private func thumbnail(_ photo: PhotoPresentation) -> some View {
        PhotoAssetImageView(
            localIdentifier: photo.localIdentifier,
            catBoundingBox: photo.catBoundingBox,
            targetPixelSize: CGSize(width: 360, height: 360),
            targetAspectRatio: 1
        )
        .aspectRatio(1, contentMode: .fit)
    }
}

/// A まど photo kept with 「お気に入りに追加」, as the photo screen shows it:
/// 「○○から」 and the sender's ひとこと. Read-only; the ひとこと stays the
/// sender's words and is never copied into this iPhone's memo (11/9).
struct GroupFavoriteSource: Equatable {
    let localIdentifier: String
    let senderLabel: String
    /// Nil when there is none, or the photo is hidden or was reported here.
    let caption: String?

    /// Nil when the Photos item is not a kept まど photo, or that photo was
    /// removed here or is from a person hidden here. The kept photo is the
    /// one whose `favoriteLocalIdentifier` is this item.
    @MainActor
    static func load(localIdentifier: String) async -> GroupFavoriteSource? {
        guard let kept = await GroupWindowLocalPhotoStore.shared.favoriteEntry(localIdentifier: localIdentifier)
        else { return nil }
        let entry = kept.entry
        let label = GroupDisplayName.from(entry.senderDisplayName)
        // A report that cannot be read counts as reported: no words shown.
        let service = GroupSafety.shared.service
        let reportedHere = (try? await service.locallyReportedPhotoIDs(windowID: kept.windowID))?
            .contains(entry.id) ?? true
        let records = await service.reports(windowID: kept.windowID)
        let reported = reportedHere || records.contains { $0.photoID == entry.id }
        let words = entry.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let shows = !entry.isHidden && !reported && !words.isEmpty
        return GroupFavoriteSource(localIdentifier: localIdentifier, senderLabel: label,
                                   caption: shows ? words : nil)
    }
}

/// A photo waiting to be delivered to a group window from its detail screen.
struct GroupDeliveryRequest: Identifiable {
    let id = UUID()
    let localIdentifier: String
    /// The ひとこと the sheet starts with: a memo page's words, else empty.
    var initialCaption = ""
}
