"""Static album layout contracts. Native verifier and SwiftUI require Apple tools."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]

def read(name):
    return (ROOT / name).read_text(encoding="utf-8")

def block(source, start, end):
    begin = source.index(start)
    return source[begin:source.index(end, begin)]

class AlbumShelfLayoutTests(unittest.TestCase):
    def test_one_selected_photo_collection_and_no_memo_or_movie_hero(self):
        source = read("NekoWidget/Views/LikedPhotosView.swift")
        hero = block(source, "private var featuredPhotoRecommendation:", "@ViewBuilder private func recommendationLink")
        self.assertIn("case .highlight, .month: true", hero)
        self.assertIn("case .memo, .movie: false", hero)
        self.assertIn("recommendedHighlights.first.map(AlbumRecommendationItem.highlight)", hero)
        self.assertIn("hasPeriodCollections ? months.first.map(AlbumRecommendationItem.month)", hero)
        self.assertNotIn("ForEach", hero)
        self.assertNotIn("ScrollView(.horizontal)", hero)
        self.assertIn('accessibilityIdentifier("albums-pickup-cover")', hero)
        self.assertIn("featuredContent: hasPeriodCollections || featuredPhotoRecommendation == nil ? nil : AnyView(featuredShelf)", source)

    def test_all_secondary_themes_keep_routes_and_february_22_is_in_date_archive(self):
        source = read("NekoWidget/Views/LikedPhotosView.swift")
        explore = block(source, "private func timeAlbums", "private func albumLink")
        self.assertIn("AlbumShelfLayoutPolicy.secondaryThemes(in: sections)", explore)
        self.assertIn("ForEach(secondary)", explore)
        self.assertIn("NavigationLink(value: route(for: album.id))", explore)
        self.assertIn("AlbumShelfLayoutPolicy.dateAlbums(in: sections)", explore)
        self.assertIn('AlbumNavigationRow(title: NSLocalizedString("日付から探す", comment: "")', explore)
        self.assertIn('periodShelf(dates, title: NSLocalizedString("日付", comment: ""), compact: true)', explore)
        self.assertIn('periodShelf(lifePeriods, title: NSLocalizedString("年齢・暮らした時期", comment: ""), compact: true)', explore)
        self.assertIn("!periods.isEmpty || !dates.isEmpty", explore)
        self.assertIn("if hasPeriodCollections { reflectionShelf }", source)
        routes = read("NekoWidget/Views/MainTabView.swift")
        self.assertIn("case .memoryNotes:", routes)
        self.assertIn("PhotoMemoryNotesListView(photos: memoryNotePhotos", routes)
        self.assertIn("PhotoMemoryNoteDetailView(recordID: identifier", routes)

    def test_compact_jackets_use_short_months_and_full_accessibility_titles(self):
        source = read("NekoWidget/Views/AlbumPrototypeView.swift")
        self.assertIn("calendar.shortMonthSymbols[month - 1]", source)
        self.assertIn("return compact ? AlbumPrototype.shelfMonthTitle(month)", source)
        self.assertIn("AlbumPrototype.coverTitle(year: year, month: month)", source)
        self.assertIn("Text(verbatim: AlbumPrototype.shelfMonthTitle(month))", source)
        self.assertIn(".accessibilityLabel(book.accessibilityTitle", source)
        self.assertIn('NSLocalizedString("%@月、", comment: ""), AlbumPrototype.monthName(next.month)', source)
        self.assertIn('lettersAreFinal ? next.status : NSLocalizedString("準備中", comment: "")', source)
        self.assertIn('NSLocalizedString("%@月1日にお届け", comment: ""), AlbumPrototype.monthName(arrivalMonth)', source)

    def test_secondary_disclosure_identifier_belongs_only_to_label(self):
        source = read("NekoWidget/Views/LikedPhotosView.swift")
        disclosure = block(source, "DisclosureGroup {", "var yearArchive:")
        content, label = disclosure.split("} label: {", 1)
        self.assertIn('accessibilityIdentifier("album-secondary-\\(album.id.logKey)")', content)
        self.assertNotIn('accessibilityIdentifier("albums-other-themes")', content)
        self.assertIn('accessibilityIdentifier("albums-other-themes")', label)
        tests = read("NekoWidgetUITests/PhotoPermissionUITests.swift")
        largest = block(tests, "func testAlbumCoversAndFavoritesRemainReachableWithLargestText()", "private func assertHighlightPhotos")
        self.assertIn('otherThemes.tap()', largest)
        self.assertIn('reveal(entry, in: app, scrollsDown: true)', largest)
        self.assertIn('reflectionsArchiveEntry(in: app)', largest)
        self.assertIn('element("album-secondary-close_up", in: app)', largest)
        self.assertIn('expectedRoute: "album:close_up"', largest)

    def test_theme_photos_use_existing_pipeline_and_accessibility_layout(self):
        source = read("NekoWidget/Views/LikedPhotosView.swift")
        card = block(source, "private struct AlbumThemeEntry:", "private struct AlbumCatalogEntry:")
        self.assertIn("AlbumOverviewCard(identifier: album.coverPhoto.localIdentifier", card)
        overview = block(source, "private struct AlbumOverviewCard:", "private struct MemoryPhotoThumbnail:")
        self.assertIn("PhotoAssetImageView(", overview)
        self.assertIn("localIdentifier: identifier, catBoundingBox: catBoundingBox", overview)
        self.assertIn("Text(subtitle)", overview)
        self.assertIn("album.coverPhoto.localIdentifier", card)
        self.assertIn("subtitle: album.countLabel", card)
        self.assertIn("dynamicTypeSize.isAccessibilitySize ? 1 : 2", source)
        native = read("ci/verify-album-grouping.swift")
        self.assertIn("try verifyAlbumShelfPreservesSparseAndSecondaryCollections()", native)
        self.assertIn("Set(reached) == Set(input.flatMap", native)

if __name__ == "__main__":
    unittest.main()
