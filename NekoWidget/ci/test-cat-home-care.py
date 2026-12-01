"""Source contracts for the 「この子」 page's 「これからのこと」 (approved 11/14,
「猫を大切にできるページ」).

The page is only what helps take care of the cat: the hero, the five round
buttons, one card with 誕生日, ワクチン, 病院, 体重 in this order, each only
when something is written for it (11/14: never 未設定・未記入・なし on the
page), and 「この子のこと」 always as its last row with no count
(11/14: was a box of its own; the card is that row alone for a departed cat
or one with nothing to show). The name on the photo is the cat menu, so the
name is not shown twice.
The photos, 「1年前のきょう」 and the list of past records left the page.
Every value is read from what is already in memory; nothing is stored and no
schedule is worked out. Native behaviour of the words and boundaries:
NekoWidgetTests CatHomeCareTests.
"""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


HOME = read("NekoWidget/Views/CatHomeView.swift")
VIEW = read("NekoWidget/Views/CatHomeCareView.swift")
CORE = read("NekoWidget/Views/CatHomeCareCore.swift")
MAIN = read("NekoWidget/Views/MainTabView.swift")
VET = read("NekoWidget/Views/VeterinaryVisitView.swift")
FIXTURE = read("NekoWidget/App/AppStoreScreenshotFixture.swift")
REVIEW = read("NekoWidgetUITests/ReviewScreenshotUITests.swift")
STORE_SHOTS = read("NekoWidgetUITests/AppStoreScreenshotUITests.swift")
COLLECT = read("ci/collect-review-screenshots.py")
QUICK = read("ci/run-quick-ios-checks.sh")
PROJECT = read("NekoWidget.xcodeproj/project.pbxproj")
TESTS = read("NekoWidgetTests/CatHomeCareTests.swift")


def block(source, marker):
    if source.count(marker) != 1:
        raise AssertionError(f"Expected one {marker!r}")
    start = source.index(marker)
    depth = 0
    for index in range(source.index("{", start), len(source)):
        depth += (source[index] == "{") - (source[index] == "}")
        if depth == 0:
            return source[start:index + 1]
    raise AssertionError(f"Unclosed {marker!r}")


class PageOrder(unittest.TestCase):
    def test_card_sits_under_the_buttons_with_the_about_row_inside(self):
        page = block(HOME, "private struct CatHomePage: View {")
        order = ["CatHomeToolBar(", "if searching { CatHomeSearchingLine(cat: cat) }",
                 "CatHomeCareCard(rows: care, links: careLinks, showsWeight: !facts.departed)"]
        self.assertEqual([page.index(item) for item in order], sorted(page.index(item) for item in order))
        # 11/14: no box of its own under the card; the card is there for
        # every cat (a departed cat's card is 「この子のこと」 alone).
        self.assertNotIn("CatHomeAboutCard", HOME)
        self.assertNotIn("if let care { CatHomeCareCard(", page)
        self.assertIn("if let cat = self.cats.first(where: { $0.id == route.catID }) { carePage(cat) }", HOME)
        self.assertLess(page.index("if !facts.departed {"), page.index("CatHomeToolBar("))
        self.assertIn(".padding(.bottom, 32)", page)
        # The top controls still scroll with the hero.
        self.assertIn("CatHomeSettingsBar { actions.openSettings() }.padding(.top, metrics.topInset)", page)

    def test_departed_cats_have_no_card(self):
        care = block(HOME, "private func care(for cat: CatHomeCat, record: CatCareRecord?, facts: CatHomeFacts)")
        self.assertIn("guard !facts.departed else { return nil }", care)
        self.assertIn("vetMemos: states.vetMemos(for: cat, record: record)", care)

    def test_removed_blocks_are_gone(self):
        for source in (HOME, VIEW, CORE):
            for gone in ("CatHomeRecords", "CatHomeYearsAgo", "CatHomePhotoStrip", "CatHomeBirthdayCard",
                         "yearsAgo", "PhotoMemoryNoteStore", "profilePhotos", "もっと見る", "さいきんの写真",
                         "1年前のきょう", "birthdaySoonDays", "progressText"):
                self.assertNotIn(gone, source, gone)
        for identifier in ('"cat-home-birthday"', '"cat-home-years-ago"', '"cat-home-photos"', '"cat-home-records"',
                           '"cat-home-records-more"', '"cat-home-photos-all"'):
            self.assertNotIn(identifier, HOME + VIEW + REVIEW)
        tools = block(HOME, "struct CatHomeTools {")
        for gone in ("showPhotos", "memoPhoto", "vetMemo"):
            self.assertNotIn(gone, tools)
        self.assertNotIn("openPhotoLibrary(for:", MAIN)
        self.assertNotIn("VeterinaryPastVisitSheet", MAIN + VET)


class Card(unittest.TestCase):
    def test_only_rows_with_data_in_this_order_with_identifiers(self):
        entries = block(VIEW, "private var entries: [Entry] {")
        order = ['id: "birthday", title: NSLocalizedString("誕生日", comment: "")', 'id: "vaccine", title: NSLocalizedString("ワクチン", comment: "")',
                 'id: "vet", title: NSLocalizedString("病院", comment: "")', 'id: "weight", title: NSLocalizedString("体重", comment: "")']
        self.assertEqual([entries.index(item) for item in order], sorted(entries.index(item) for item in order))
        card = block(VIEW, "struct CatHomeCareCard: View {")
        # 11/14: no heading. With real data most rows read 「前回…」.
        self.assertNotIn('Text("これからのこと")', card)
        self.assertNotIn('.isHeader', card)
        self.assertIn('.accessibilityIdentifier("cat-home-care")', card)
        self.assertIn('.accessibilityIdentifier("cat-home-care-" + entry.id)', card)
        self.assertIn("guard let rows else { return [] }", block(VIEW, "private var entries: [Entry] {"))
        for row in ("birthday", "vaccination", "vet", "weight"):
            self.assertIn(f"if let value = rows.{row} {{", entries)
        # この子のこと always, after the rows.
        about = 'NavigationLink(value: links.about) { CatHomeCareRow(title: NSLocalizedString("この子のこと", comment: ""), value: nil) }'
        self.assertLess(card.index("ForEach(Array(shown.enumerated())"), card.index(about))

    def test_no_empty_wording_on_the_page(self):
        # Not in code (the comments say why they are gone).
        for word in ("ToolEmptyValue", '"未設定"', '"未記入"', '"なし"'):
            self.assertNotIn(word, CORE + VIEW, word)
        for name in ("birthday(_ birthday: CatCareDay?, today: CatCareDay) -> Value? {",
                     "vaccination(_ vaccinations: [CatCareVaccination], today: CatCareDay) -> Value? {",
                     "vet(_ memos: [VetMemo], today: CatCareDay, calendar: Calendar = .nekoGregorian) -> Value? {",
                     "weight(_ weights: [CatCareWeight], today: CatCareDay) -> Value? {"):
            self.assertIn("static func " + name, CORE)
        make = block(VIEW, "static func make(hasProfile: Bool, record: CatCareRecord?, birthday: CatCareDay?,")
        self.assertIn("return rows == CatHomeCareRows() ? nil : rows", make)

    def test_rows_are_settings_rows_without_icons(self):
        row = block(VIEW, "private struct CatHomeCareRow: View {")
        self.assertIn("ToolChevron()", row)
        self.assertNotIn("Image(systemName:", row)
        self.assertIn("typeSize.isAccessibilitySize", row)
        self.assertIn("case .quiet: Color.secondary", row)
        self.assertIn("case .soon: Color.primary", row)
        self.assertIn("case .unfinished: Color.orange", row)

    def test_each_row_opens_where_it_is_written(self):
        link = block(VIEW, "@ViewBuilder private func link(_ entry: Entry) -> some View {")
        self.assertIn("Button { editsDates = true } label: { row }", link)
        self.assertIn("NavigationLink(value: CatHomeRoute(tool: .vet, catID: links.cat.id)) { row }", link)
        self.assertIn('CatHomeCareListPage(kind: entry.id == "weight" ? .weight : .vaccination, catID: catID)', link)
        self.assertIn("NavigationLink(value: links.about) { row }", link)
        card = block(VIEW, "struct CatHomeCareCard: View {")
        self.assertIn("CatProfileLifeReferenceEditor(profile: profile, save: links.saveLifeDates)", card)
        self.assertIn("pageActions.saveLifeDates = actions.updateLifeDates", HOME)
        self.assertIn("saveLifeDates: { await pageActions.saveLifeDates($0, $1) }", HOME)
        # 11/14: 「この子のこと」 opens by value, built from the current state.
        self.assertIn("var about: CatHomeAboutRoute { CatHomeAboutRoute(catID: cat.id) }", VIEW)
        self.assertIn(".navigationDestination(for: CatHomeAboutRoute.self) { route in", HOME)
        self.assertNotIn("carePage: AnyView", HOME + VIEW)

    def test_the_vet_row_opens_the_next_day_and_the_button_the_memo(self):
        # 11/23: the round 病院 button opens 病院で見せる; the row is the day,
        # so it opens 「次に行く日」 (「書きかけ」 still opens the memo).
        link = block(VIEW, "@ViewBuilder private func link(_ entry: Entry) -> some View {")
        self.assertIn("if entry.value.tone == .unfinished {", link)
        self.assertIn("VeterinaryNextVisitPage(catKeys:", link)
        self.assertLess(link.index("CatHomeRoute(tool: .vet"), link.index("VeterinaryNextVisitPage("))
        page = block(VET, "struct VeterinaryNextVisitPage: View {")
        self.assertIn('ToolPushedPage(title: NSLocalizedString("次に行く日", comment: ""), leave: { flushSave() })', page)
        self.assertIn('Toggle("次に行く日を記録", isOn: $hasNextVisit)', page)
        self.assertIn('DatePicker(NSLocalizedString("次に行く日", comment: ""), selection: $nextVisitDay, displayedComponents: .date)', page)
        # Saved as a finished memo's 「診察のあと」 is.
        self.assertIn("store.saveResults(draft, expectedRevision: draft.revision, base: base)", page)
        # The memo the row reads (CatHomeCareCore.vet): finished ones only.
        self.assertIn("let finished = visits.filter { $0.completedAt != nil }", page)

    def test_the_weight_row_is_there_before_the_first_weight(self):
        # 11/23: 体重 alone shows with nothing written, its value empty, and
        # opens the weight form; every other row stays out until written.
        card = block(VIEW, "struct CatHomeCareCard: View {")
        self.assertIn("if showsWeight && rows?.weight == nil {", card)
        self.assertIn('Button { addsWeight = true } label: { CatHomeCareRow(title: NSLocalizedString("体重", comment: ""), value: nil) }', card)
        self.assertIn('.accessibilityIdentifier("cat-home-care-weight")', card)
        self.assertIn("CatCareListEntrySheet(editor: CatCareListEditor(kind: .weight), catID: links.catID, saving: { result in", card)
        # Saved the one way every page saves (CatCareStore.applyEntry), the record made first.
        self.assertIn("CatCareStore.shared.applyEntry(result, for: links.subject)", card)
        # Not for a departed cat.
        self.assertIn("showsWeight: !facts.departed", HOME)

    def test_which_cats_get_which_rows(self):
        make = block(VIEW, "static func make(hasProfile: Bool, record: CatCareRecord?, birthday: CatCareDay?,")
        self.assertIn("guard hasProfile || record != nil else {", make)
        self.assertIn("return vet.map { CatHomeCareRows(vet: $0) }", make)

    def test_the_vet_state_has_one_place(self):
        button = block(HOME, "private struct CatHomeToolButton: View {")
        self.assertNotIn(".fill(state.color)", button)
        self.assertIn('.accessibilityLabel(state.map { "\\(tool.title)、\\($0.text)" } ?? tool.title)', button)
        bar = block(HOME, "private struct CatHomeToolBar: View {")
        self.assertIn('if tool == .vet && vetUnfinished { return (text: NSLocalizedString("書きかけ", comment: ""), color: Color.orange) }', bar)

    def test_about_row_is_the_cards_last_row_with_no_count(self):
        card = block(VIEW, "struct CatHomeCareCard: View {")
        about = 'NavigationLink(value: links.about) { CatHomeCareRow(title: NSLocalizedString("この子のこと", comment: ""), value: nil) }'
        self.assertIn(about, card)
        # After the four rows, a divider only when there are rows above it.
        self.assertLess(card.index("ForEach(Array(shown.enumerated())"), card.index(about))
        self.assertIn("if !shown.isEmpty { Divider().padding(.leading, 16) }", card)
        self.assertIn('.accessibilityIdentifier(links.cat.profile != nil ? "tools-cat-\\(links.cat.id)"', card)
        self.assertIn(': "tools-family-cat-\\(links.cat.id)")', card)
        self.assertNotIn("あと", card)
        # The same row as the others: the same weight, no value.
        row = block(VIEW, "private struct CatHomeCareRow: View {")
        self.assertIn("let value: CatHomeCareCore.Value?", row)
        self.assertIn('.accessibilityLabel(value.map { "\\(title)、\\($0.text)" } ?? title)', row)
        self.assertNotIn(".headline", row)


class NameIsTheCatMenu(unittest.TestCase):
    """11/14: the big name on the photo opens the cat menu; no capsule."""

    def test_the_top_bar_is_settings_only(self):
        bar = block(HOME, "private struct CatHomeSettingsBar: View {")
        self.assertNotIn("Menu", bar)
        self.assertNotIn("Capsule", HOME)
        self.assertIn('.accessibilityIdentifier("tools-settings-button")', bar)
        self.assertNotIn("current: nil", HOME)

    def test_the_name_is_the_menu(self):
        # 11/14 (owner, on device): a Menu whose label was the big name showed
        # the system's lifted rectangle around it when tapped. The name is now
        # plain text and the menu is a small round chevron button after it,
        # so the system highlight is a small circle.
        hero = block(HOME, "private struct CatHomeHero: View {")
        menu = block(hero, "private func menuButton(_ cats: [CatHomeMenuCat]) -> some View {")
        self.assertIn("return Menu {", menu)
        self.assertIn("} label: {", menu)
        self.assertIn('Image(systemName: "chevron.down")', menu)
        self.assertIn("let circle = min(menuCircle, 40)", menu)
        self.assertIn("let target = max(circle, 44)", menu)
        self.assertIn(".background(CatHomeGlass.dark, in: Circle())", menu)
        self.assertIn(".contentShape(Circle())", menu)
        self.assertIn(".contentShape(.contextMenuPreview, Circle().inset(by: (target - circle) / 2))", menu)
        self.assertNotIn("Rectangle()", menu)
        self.assertNotIn("Text(cat.name)", menu)
        self.assertNotIn("Text(item.name)\n", menu.split("} label: {")[-1])
        self.assertIn(".menuStyle(.button)", menu)
        self.assertIn(".buttonStyle(.plain)", menu)
        self.assertIn(".menuIndicator(.hidden)", menu)
        self.assertIn('.accessibilityLabel("猫を切り替える")', menu)
        self.assertIn(".accessibilityValue(cat.name)", menu)
        self.assertIn('.accessibilityIdentifier("tools-cat-menu")', menu)
        self.assertIn("@ScaledMetric(relativeTo: .body) private var menuCircle: CGFloat = 30", hero)
        # The name is drawn once, as plain text the photo's summary reads.
        self.assertEqual(hero.count("Text(name)"), 1)
        self.assertNotIn("Text(cat.name)", hero)
        name = block(hero, "private func nameText(_ name: String, fit: CatHomeHeroLayout.NameFit, maxWidth: CGFloat) -> some View {")
        self.assertIn(".font(.system(size: CGFloat(fit.size), weight: .heavy))", name)
        self.assertIn(".accessibilityHidden(true)", name)
        self.assertNotIn("Menu", name)
        self.assertNotIn("nameMenu", HOME)

    def test_the_chevron_sits_on_the_middle_of_the_name(self):
        # Centred on the glyphs of the name's last line, not on its baseline.
        hero = block(HOME, "private struct CatHomeHero: View {")
        row = block(hero, "private func nameRow(_ fit: CatHomeHeroLayout.NameFit, maxWidth: CGFloat) -> some View {")
        self.assertIn("let gap = max((size * 0.12).rounded(), 6)", row)
        self.assertIn("HStack(alignment: .lastTextBaseline, spacing: gap) {", row)
        # Two lines: just after the end of the last line (measured with TextKit).
        self.assertIn("ZStack(alignment: Alignment(horizontal: .leading, vertical: .lastTextBaseline)) {", row)
        self.assertIn("let lines = nameLines(size: size, maxWidth: maxWidth)", row)
        self.assertIn("nameText(lines.text, fit: fit, maxWidth: maxWidth)", row)
        self.assertIn(".alignmentGuide(.leading) { _ in -(lines.lastWidth + gap) }", row)
        self.assertEqual(row.count("centred(menuButton(menuCats), size: size)"), 2)
        # 11/14: fewer than five cats: the name alone, no button.
        self.assertIn("if let menuCats { centred(menuButton(menuCats), size: size) }", row)
        self.assertIn("} else if let menuCats {", row)
        self.assertEqual(row.count("nameText(cat.name, fit: fit, maxWidth: maxWidth)"), 2)
        centred = block(hero, "private func centred<Content: View>(_ content: Content, size: CGFloat) -> some View {")
        self.assertIn(".alignmentGuide(.lastTextBaseline) { dimensions in", centred)
        self.assertIn("dimensions[VerticalAlignment.center] + size * CGFloat(CatHomeHeroLayout.glyphCentre)", centred)
        # The drawn lines are TextKit's lines (an explicit break), so the
        # button's place matches the text as drawn.
        last = block(hero, "private func nameLines(size: CGFloat, maxWidth: CGFloat) -> (text: String, lastWidth: CGFloat) {")
        self.assertIn("let lines = lineFragments(size: size, maxWidth: maxWidth)", last)
        # 11/14: the same TextKit lines decide the two-line floor in nameFit.
        lines = block(hero, "private func lineFragments(size: CGFloat, maxWidth: CGFloat) -> [(range: NSRange, width: CGFloat)] {")
        self.assertIn("paragraph.lineBreakStrategy = .standard", lines)
        self.assertIn("container.lineFragmentPadding = 0", lines)
        self.assertIn("CGSize(width: max(maxWidth - 4, 1), height: .greatestFiniteMagnitude)", lines)
        self.assertIn('return (first + "\\n" + rest, last)', last)
        self.assertNotIn("firstTextBaseline", hero)
        self.assertIn("static let glyphCentre = 0.36", CORE)

    def test_names_of_any_length_fit_the_ladder(self):
        # 11/14: at most 62% of the photo's width; 56 → 48 → 40 → 34 (scaled
        # by Dynamic Type up to 1.5×), then two lines at the smallest.
        hero = block(HOME, "private struct CatHomeHero: View {")
        words = block(hero, "private var words: some View {")
        self.assertIn("(metrics.width * CGFloat(CatHomeHeroLayout.nameWidthShare)).rounded(.down)", words)
        self.assertIn("let fit = nameFit(maxWidth: nameWidth)", words)
        fit = block(hero, "private func nameFit(maxWidth: CGFloat) -> CatHomeHeroLayout.NameFit {")
        self.assertIn("CatHomeHeroLayout.nameFit(scale: Double(scale), maxWidth: Double(maxWidth), width: {", fit)
        # 11/14: a 20-character name takes two lines at the two-line floor
        # (22) instead of ending in 「…」; the lines are TextKit's own.
        self.assertIn("lineFragments(size: CGFloat(size), maxWidth: maxWidth).count", fit)
        self.assertIn("static let twoLineFloor: Double = 22", CORE)
        # iPhone SE: the ladder does not grow with the text size (45_home_text_ax3).
        self.assertIn("metrics.heroHeight < CatHomeHeroLayout.shortHero ? min(nameSize / 56, 1) : nameSize / 56", fit)
        self.assertIn("static let shortHero: CGFloat = 320", CORE)
        self.assertIn("UIFont.systemFont(ofSize: CGFloat(size), weight: .heavy)", fit)
        name = block(hero, "private func nameText(_ name: String, fit: CatHomeHeroLayout.NameFit, maxWidth: CGFloat) -> some View {")
        self.assertIn("text.lineLimit(1).fixedSize()", name)
        self.assertIn("text.lineLimit(2)", name)
        self.assertIn(".frame(width: maxWidth, alignment: .leading)", name)
        self.assertNotIn("minimumScaleFactor(0.5)", hero)
        for pinned in ("static let nameLadder: [Double] = [56, 48, 40, 34]", "static let nameScaleCap = 1.5",
                       "static let nameWidthShare = 0.62", "return NameFit(size: size, lines: 1)",
                       "let smallest = sizes.last ?? nameLadder[nameLadder.count - 1]",
                       "guard let lines, lines(smallest) > 2 else { return NameFit(size: smallest, lines: 2) }"):
            self.assertIn(pinned, CORE)
        # The line wraps to two lines before it shrinks, never below 0.85.
        self.assertIn(".lineLimit(typeSize.isAccessibilitySize ? 3 : 2)", words)
        self.assertIn(".minimumScaleFactor(0.85)", words)
        self.assertIn(".fixedSize(horizontal: false, vertical: true)", words)
        self.assertIn("func testNameLadderKeepsShortNamesAtFiftySix()", TESTS)
        self.assertIn("func testNameLadderScalesWithTextSizeUpToTheCap()", TESTS)

    def test_dots_cap_at_seven(self):
        hero = block(HOME, "private struct CatHomeHero: View {")
        words = block(hero, "private var words: some View {")
        self.assertIn("CatHomePageDots(count: pageCount, current: pageIndex, names: pageNames, go: go)", words)
        self.assertIn("static let maxDots = 7", CORE)
        self.assertIn("ForEach(CatHomeHeroLayout.dots(count: count, current: current), id: \\.index) { dot in", HOME)
        self.assertIn("func testPageDotsCapAtSevenWithShrinkingEnds()", TESTS)

    def test_pages_move_exactly_with_the_finger(self):
        # 11/14 (owner: 「指についてくる感じが弱い」): plain paging. No scale,
        # corners, opacity or offset while moving, so the page under the
        # finger moves exactly with it; Reduce Motion also drops the menu's
        # animated jump.
        pager = block(HOME, "private func pager(_ cats: [CatHomeCat], current: CatHomeCat, metrics: CatHomeMetrics) -> some View {")
        for gone in (".scrollTransition", ".scaleEffect", ".opacity(", ".blur(", ".offset(", "rotation", ".modifier("):
            self.assertNotIn(gone, pager.replace(".modifier(CatHomeSettledPage", "").replace(".modifier(CatHomeFrameProbeModifier", ""))
        for gone in ("CatHomeCardWhileMoving", "CatHomeCardCorners", "CatHomeOldCorners", "shrink:", "noCard", "oldCorners"):
            self.assertNotIn(gone, HOME)
        self.assertEqual(pager.count(".containerRelativeFrame(.horizontal)"), 2)
        self.assertIn(".scrollTargetBehavior(.paging)", pager)
        self.assertIn(".scrollPosition(id: $pageID)", pager)
        # 11/14: with a cat there are always two pages (the add page).
        self.assertNotIn(".scrollDisabled(", pager)
        self.assertIn("@Environment(\.accessibilityReduceMotion) private var reduceMotion", HOME)
        self.assertIn("withAnimation(reduceMotion ? nil : .snappy) { pageID = id }", HOME)

    def test_swipe_moves_only_sideways_with_neighbours_ready(self):
        # 11/14 (build 373: swiping between cats felt rough). A page that fits
        # the screen does not bounce up and down, so a slanted swipe stays
        # sideways; up to 12 cats every page is built up front, so the next
        # cat's photo is drawn before the swipe; more cats stay lazy.
        for marker in ("private struct CatHomePage: View {", "private struct CatHomeNoCatPage: View {"):
            page = block(HOME, marker)
            self.assertIn(".scrollBounceBehavior(.basedOnSize, axes: .vertical)", page)
        pager = block(HOME, "private func pager(_ cats: [CatHomeCat], current: CatHomeCat, metrics: CatHomeMetrics) -> some View {")
        self.assertIn("static let eagerPages = 12", HOME)
        self.assertIn("if cats.count <= Self.eagerPages {", pager)
        self.assertIn("HStack(spacing: 0) { pages() }", pager)
        self.assertIn("LazyHStack(spacing: 0) { pages() }", pager)
        self.assertEqual(pager.count(".scrollTargetLayout()"), 2)
        self.assertLess(pager.index("if cats.count <= Self.eagerPages {"), pager.index("LazyHStack("))
        # Off-screen pages stay out of VoiceOver and UI tests; no per-page
        # refresh (the tools refresh once, when the tab appears).
        self.assertIn(".accessibilityHidden(onAddPage || cat.id != current.id)", pager)
        self.assertIn(".accessibilityHidden(!onAddPage)", pager)
        self.assertNotIn(".task", pager)
        self.assertNotIn(".onAppear", block(HOME, "private struct CatHomePage: View {"))
        self.assertEqual(HOME.count(".onAppear { Task { await states.refresh() } }"), 1)

    def test_moving_pages_do_no_work_per_frame(self):
        # 11/14 (owner: 「カクカクする」「指についてくる感じが弱い」). The pages
        # are Equatable values (no AnyView, no fresh closures to compare), so
        # a pageID change mid-swipe does not draw them again; the round
        # buttons have a fixed fill, not a material.
        pager = block(HOME, "private func pager(_ cats: [CatHomeCat], current: CatHomeCat, metrics: CatHomeMetrics) -> some View {")
        self.assertIn("page(cat, index: index, cats: cats, metrics: metrics).equatable()", pager)
        page = block(HOME, "private struct CatHomePage: View {")
        self.assertNotIn("AnyView", page)
        self.assertIn("let actions: CatHomePageActions", page)
        eq = block(HOME, "extension CatHomePage: Equatable {")
        self.assertIn("if CatHomeSpeedSwitch.rebuildsPages { return false }", eq)
        self.assertIn("lhs.actions === rhs.actions", eq)
        self.assertIn("extension CatHomeFacts: Equatable {}", HOME)
        self.assertIn("extension CatHomeMetrics: Equatable {}", HOME)
        self.assertIn("final class CatHomePageActions {", HOME)
        self.assertIn("let _ = updatePageActions()", HOME)
        self.assertEqual(HOME.count(".ultraThinMaterial"), 2)
        glass = block(HOME, "enum CatHomeGlass {")
        self.assertIn("CatHomeSpeedSwitch.oldMaterials ? AnyShapeStyle(.ultraThinMaterial)", glass)
        # The name's shadow stays live: rasterising it measured no better in
        # the speed sweep (11/14) and risked the name's baseline.
        self.assertNotIn(".drawingGroup()", HOME)
        # Nothing holds the drag back.
        for gesture in ("DragGesture", "simultaneousGesture", "highPriorityGesture", "onTapGesture"):
            self.assertNotIn(gesture, HOME)
        # The DEBUG switches are off in Release.
        switch = block(HOME, "enum CatHomeSpeedSwitch {")
        self.assertIn("#else", switch)
        self.assertEqual(switch.count("= false"), 2)

    def test_a_cat_is_added_on_the_last_page_only(self):
        # 11/14 (owner): one place to add a cat, a page after the last cat:
        # the no-cat page's のわ and button with its own sentence, without the
        # household tools; 設定 stays. Its dot is a small 「＋」.
        pager = block(HOME, "private func pager(_ cats: [CatHomeCat], current: CatHomeCat, metrics: CatHomeMetrics) -> some View {")
        self.assertIn('static let addPageID = "cat-home-add-page"', HOME)
        self.assertLess(pager.index("ForEach(Array(cats.enumerated())"), pager.index(".id(Self.addPageID)"))
        self.assertIn('sentence: NSLocalizedString("猫を増やすときは、ここから。", comment: ""), householdTools: false,', pager)
        self.assertIn("previous: { pageActions.turn(cats.count, -1) }) { pageActions.add() }", pager)
        self.assertIn("openSettings: { pageActions.openSettings() }", pager)
        empty = block(HOME, "private struct CatHomeNoCatPage: View {")
        self.assertIn('var sentence = NSLocalizedString("名前と写真を入れると、この子のページができます。", comment: "")', empty)
        self.assertIn("var householdTools = true", empty)
        self.assertIn("if householdTools {", empty)
        self.assertIn('.accessibilityIdentifier("cat-home-add")', empty)
        # 11/15: both starts go through startAdding(), which offers the
        # family notebook's cats first when some are not on this iPhone.
        self.assertIn("pageActions.add = { startAdding() }", HOME)
        self.assertIn("openSettings: openSettings) {\n                        startAdding()\n                    }", HOME.replace("\r\n", "\n"))
        start = block(HOME, "private func startAdding() {")
        self.assertIn("if familyNotebook.unlinkedFamilyCats.isEmpty { addsCat = true } else { choosesFamilyCat = true }", start)
        # The other two: 「新しい子を追加」 in that choice, and registering a family cat here.
        self.assertEqual(HOME.count("addsCat = true"), 3)
        self.assertIn('Button("新しい子を追加") { registeringFamilyCat = nil; addsCat = true }', HOME)
        self.assertIn("pageCount: cats.count + 1,", HOME)
        dots = block(HOME, "private struct CatHomePageDots: View {")
        self.assertIn("if dot.index == count - 1 {", dots)
        self.assertIn('Image(systemName: "plus")', dots)
        # Never remembered; on the add page the tools stay with the last cat.
        task = HOME.split(".task(id: pageID) {", 1)[1].split("// MARK: Cats", 1)[0]
        self.assertIn("guard let pageID, pageID != Self.addPageID, pageID != storedCatID else { return }", task)
        current = block(HOME, "private func currentCat(in cats: [CatHomeCat]) -> CatHomeCat? {")
        self.assertIn("if chosen == Self.addPageID { return cats.last }", current)

    def test_a_settled_page_change_ticks_once(self):
        pager = block(HOME, "private func pager(_ cats: [CatHomeCat], current: CatHomeCat, metrics: CatHomeMetrics) -> some View {")
        # 11/14: once the pages rest (iOS 18 scroll phase), not mid-swipe.
        self.assertIn(".sensoryFeedback(.selection, trigger: settledPageID) { old, new in", pager)
        self.assertIn(".modifier(CatHomeSettledPage(pageID: pageID, settled: $settledPageID))", pager)
        settled = block(HOME, "private struct CatHomeSettledPage: ViewModifier {")
        self.assertIn("if #available(iOS 18, *) {", settled)
        self.assertIn("moving = phase != .idle", settled)
        self.assertIn("if !moving, settled != pageID { settled = pageID }", settled)
        self.assertIn("old != nil && new != nil && old != new", pager)
        # The page is still kept once the pages rest.
        self.assertIn("try? await Task.sleep(for: .milliseconds(700))", HOME)

    def test_the_summary_is_read_once_and_the_menu_on_its_own(self):
        hero = block(HOME, "private struct CatHomeHero: View {")
        body = block(hero, "var body: some View {")
        self.assertIn("ZStack(alignment: .bottomLeading) {", body)
        self.assertLess(body.index("photoLayer"), body.index("words"))
        self.assertLess(body.index(".accessibilityElement(children: .ignore)"), body.index("words"))
        # 11/14: with more cats, 「3匹中1匹目」 and 「次の子」「前の子」.
        self.assertIn(".accessibilityLabel(CatHomePageAccess.spoken(facts.spoken, index: pageIndex, "
                      "catCount: pageCount - 1))", body)
        self.assertIn("CatHomePageAccess.actions(index: pageIndex, catCount: pageCount - 1)", body)
        self.assertIn(".accessibilityAddTraits(.isHeader)", body)
        self.assertEqual(body.count(".accessibilityElement("), 1)
        words = block(hero, "private var words: some View {")
        # 11/22 (1122o): the line only; the page dots are buttons now.
        self.assertEqual(words.count(".accessibilityHidden(true)"), 1)

    def test_the_items_are_the_same(self):
        items = block(HOME, "private func menuButton(_ cats: [CatHomeMenuCat]) -> some View {")
        self.assertIn("ForEach(cats) { item in", items)
        self.assertIn("Button { choose(item.id) } label: {", items)
        self.assertIn('.accessibilityIdentifier("tools-cat-menu-\\(item.id)")', items)
        self.assertIn('Label(item.name, systemImage: "checkmark")', items)
        # 11/14: the cats only; a cat is added on the last page.
        for gone in ("addsCat", "この子を追加", "tools-cat-profiles", "Divider()"):
            self.assertNotIn(gone, items)
        self.assertNotIn("tools-cat-profiles", HOME)
        # The button only from five cats.
        self.assertIn("static let menuMinimumCats = 5", HOME)
        self.assertIn("menuCats: cats.count >= Self.menuMinimumCats\n"
                      "                               ? cats.map { CatHomeMenuCat(id: $0.id, name: $0.name) } : nil,", HOME)
        self.assertEqual(HOME.count("let menuCats: [CatHomeMenuCat]?"), 2)


class Words(unittest.TestCase):
    def test_values_use_real_data_only(self):
        for word in ('"きょう"', '"次は %@月ごろ", comment: ""), NekoDisplayLocale.monthName(due.month)) : String(format: NSLocalizedString("次は %@年%@月ごろ",', '""), "\\(due.year)", NekoDisplayLocale.monthName(due.month))',
                     '"前回 "', '"書きかけ"', '"次は "',
                     '"\\(birthday.month)", "\\(birthday.day)", "\\(days)")'):
            self.assertIn(word, CORE, word)
        self.assertIn("static let soonDays = 7", CORE)
        self.assertIn("static let vaccinationGraceDays = 60", CORE)
        # Never a worked-out schedule from the last vaccination.
        vaccination = block(CORE, "static func vaccination(_ vaccinations: [CatCareVaccination], today: CatCareDay) -> Value? {")
        self.assertNotIn("givenOn.year + 1", vaccination)
        self.assertNotIn("byAdding: .year", CORE)

    def test_hero_line_on_the_day(self):
        self.assertIn('"きょうで%@歳", comment: ""), "\\(years)")', CORE)
        self.assertIn('"きょうは誕生日"', CORE)
        self.assertIn('"うちに来て %@年", comment: ""), "\\(years)")', CORE)
        facts = block(HOME, "struct CatHomeFacts {")
        self.assertIn("CatHomeCareCore.heroDayLine(", facts)
        # The farewell line comes first and returns before the day's words.
        self.assertLess(facts.index('line: NSLocalizedString("旅立った日　", comment: "") + day'), facts.index("CatHomeCareCore.heroDayLine("))

    def test_nothing_new_is_stored_and_no_screen_code_in_core(self):
        for source in (VIEW, CORE):
            for stored in ("@AppStorage", "UserDefaults", "FileManager", "write("):
                self.assertNotIn(stored, source, stored)
        self.assertNotIn("import SwiftUI", CORE)


class Loading(unittest.TestCase):
    def test_vet_memos_come_from_the_tool_states_after_drawing(self):
        states = block(HOME, "final class CatHomeToolStates: ObservableObject {")
        self.assertIn("await Task.yield()", states)
        self.assertIn("try? await VeterinaryVisitStore.shared.visits()", states)
        self.assertIn("CatHomeCareCore.VetMemo($0)", states)
        self.assertIn('.filter { $0.contains("/VeterinaryVisits") }', states)
        self.assertIn(".onAppear { Task { await states.refresh() } }", HOME)
        self.assertNotIn("PhotoAssetImageView", VIEW)


class Registration(unittest.TestCase):
    def test_files_are_in_the_app_and_test_targets(self):
        for name, build, ref in (("CatHomeCareView.swift", "7A11120E0000000000000001", "7A11120E0000000000000002"),
                                 ("CatHomeCareCore.swift", "7A11120F0000000000000001", "7A11120F0000000000000002")):
            self.assertEqual(PROJECT.count(f"/* {name} in Sources */"), 2, name)
            self.assertEqual(PROJECT.count(f"path = {name};"), 1, name)
            self.assertIn(f"\t\t{build} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};",
                          PROJECT)
            self.assertEqual(PROJECT.count(f"\t\t\t\t{ref} /* {name} */,\n"), 1, name)
        self.assertNotIn("CatHomeRecords", PROJECT)
        self.assertEqual(PROJECT.count("path = CatHomeCareTests.swift;"), 1)
        self.assertIn("C1E0A7E00000000000000001 /* CatHomeCareTests.swift in Sources */ = "
                      "{ isa = PBXBuildFile; fileRef = C1E0A7E00000000000000002; };", PROJECT)
        for test in ("testBirthdayCountsDaysAndTurnsTextColourWithinSevenDays", "testFebruary29BirthdayIsMarch1InOtherYears",
                     "testVaccinationNextDueAndItsTextColourWindow", "testVetNextVisitDayWithinSevenDaysAndOnTheDay",
                     "testWeightNewestWithItsDay", "testHeroLineFebruary29", "testRowsForEachKindOfCat"):
            self.assertIn(f"func {test}()", TESTS)
        self.assertIn("python3 ci/test-cat-home-care.py", QUICK)


class Captures(unittest.TestCase):
    def test_review_captures_and_fixture(self):
        self.assertNotIn("10e_cat_home_records", REVIEW + COLLECT)
        self.assertIn('"--app-store-screenshot-cat-care", "--cat-home-care-fixture"', REVIEW)
        self.assertIn('["cat-home-care-vet"]', REVIEW)
        # Only the explicit encrypted owner capture of this page gets the care fixture.
        owner_capture = block(STORE_SHOTS, "private func launchOwnerCapture(_ screen: String) throws -> XCUIApplication {")
        self.assertIn('if screen == "konoko" { app.launchArguments.append("--cat-home-care-fixture") }', owner_capture)
        self.assertEqual(STORE_SHOTS.count('"--cat-home-care-fixture"'), 1)
        seed = block(FIXTURE, "static func seedCatHomeCareIfRequested() async {")
        self.assertIn("guard showsCatHomeCare,", seed)
        self.assertIn("!visits.contains(where: { $0.catID == catID })", seed)
        self.assertNotIn("PhotoMemoryNoteStore", seed)
        self.assertIn("await AppStoreScreenshotFixture.seedCatHomeCareIfRequested()", FIXTURE)

    def test_stress_captures_are_synthetic_and_debug_only(self):
        # 11/14: the この子 page under stress for the designer, light, dark and SE.
        test = block(REVIEW, "func test14CatHomeStress() {")
        for name in ("40_home_name_1", "40_home_name_30", "41_home_menu_open", "41b_home_add_page",
                     "42_home_cats_8", "43_home_photo_bright", "43_home_photo_portrait_small",
                     "44_home_rows_long_values", "44_home_searching", "44_home_departed",
                     "45_home_text_ax3", "46_home_mid_swipe"):
            self.assertIn(f'shot("{name}", app)', test)
            self.assertIn(f'"{name}"', COLLECT)
        self.assertIn("STRESS_SCREENS", COLLECT.split("SE_SCREENS = (", 1)[1].split("EXPECTED", 1)[0])
        stress = FIXTURE.split("enum CatHomeStress {", 1)[1]
        self.assertTrue(FIXTURE.startswith("#if DEBUG"))
        self.assertTrue(FIXTURE.rstrip().endswith("#endif"))
        self.assertIn("CommandLine.arguments.contains(AppStoreScreenshotFixture.launchArgument)", stress)
        # Code-drawn cats only; one ID range per scenario.
        self.assertIn("makeCatIllustration(variant:", stress)
        self.assertNotIn("OwnerStoreCaptureFixture", stress)
        self.assertIn('String(format: "C47E%04X-0000-4000-8000-%012X", scenario & 0xFFFF, index)', stress)
        self.assertIn("await AppStoreScreenshotFixture.CatHomeStress.seedIfRequested()", FIXTURE)


if __name__ == "__main__":
    unittest.main()
