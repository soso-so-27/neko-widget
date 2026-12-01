import SwiftUI

// MARK: - The parts of a tool page made as a list of rows, as in 設定 (11/12)
//
// 病院で見せる was the first page made this way; every tool page made as a
// list of rows uses these same parts, so the rows, the pages they open and
// the menus in the bar look and work the same on each.

/// A row like 設定's, used by every tool page made as a list of rows: an
/// icon, the name, and what is written now at the side, one line. Gray when
/// what it says is not filled in, the text colour when something is, red when
/// the page it opens has something to fix. A NavigationLink around it adds
/// the chevron. At the largest text sizes LabeledContent puts the value under
/// the name.
/// 11/22: an empty row shows nothing at the side, only its chevron (the
/// gray 「未記入」 on every row made the pages look busy); VoiceOver still
/// hears the word, so an empty row is known to be empty.
struct ToolValueRow: View {
    let title: String
    let systemImage: String
    let value: String
    var filled = false
    /// In red: the row whose page has something to fix.
    var problem = false

    /// The value shown at the side; nil for an empty row.
    private var shown: String? {
        ToolEmptyValue.isEmptyMarker(value, filled: filled, problem: problem) ? nil : value
    }

    var body: some View {
        let side = shown
        LabeledContent {
            if let side {
                Text(side)
                    .foregroundStyle(problem ? Color.red : (filled ? Color.primary : Color.secondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } label: {
            Label {
                Text(title).foregroundStyle(Color.primary)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(Color.accentColor)
            }
        }
        .modifier(ToolEmptyValueSpoken(word: side == nil ? value : nil))
    }
}

/// The word an empty row no longer shows, for VoiceOver only (11/22).
struct ToolEmptyValueSpoken: ViewModifier {
    let word: String?

    func body(content: Content) -> some View {
        if let word { content.accessibilityValue(NSLocalizedString(word, comment: "")) } else { content }
    }
}

/// The top of a tool page (11/22): the bar's title says what the page is,
/// so no sentence says what it makes. The cat's name is shown only where it
/// tells cats apart: two or more cats, and no cat menu in the bar to name
/// it. With one cat there is nothing to tell apart. `detail` is a state the
/// page is in (病院's 「診察済み」); nothing at all leaves no row.
struct ToolCatNameHeader: View {
    let name: String?
    var detail: String? = nil

    /// The name is shown with two or more cats, while the bar has no menu.
    static func showsName(catCount: Int, menuInBar: Bool) -> Bool {
        catCount >= 2 && !menuInBar
    }

    var body: some View {
        if name != nil || detail != nil {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    if let name { Label(name, systemImage: "cat").font(.headline) }
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }
        }
    }
}

/// A choice in a row (11/22), as in 「この子のこと」: the icon and the name,
/// the chosen answer at the side with ⌃⌄, and a menu of the answers. Nothing
/// chosen yet shows only ⌃⌄, so the row still looks like it can be tapped;
/// VoiceOver hears 「未記入」. The first choice is "not chosen yet".
struct ToolChoiceRow<Value: Hashable>: View {
    let title: String
    let systemImage: String
    @Binding var selection: Value
    /// Each answer and its words.
    let choices: [(Value, String)]

    private var chosen: Bool { selection != choices.first?.0 }
    private var current: String { choices.first { $0.0 == selection }?.1 ?? "" }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(choices.indices, id: \.self) { index in
                    Text(choices[index].1).tag(choices[index].0)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Label {
                    Text(title).foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 8)
                if chosen {
                    Text(current).foregroundStyle(Color.primary).lineLimit(1)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(chosen ? current : ToolEmptyValue.unset)
    }
}

/// The words a row shows when nothing is there yet (11/12, round 2), the
/// same in every tool and in 「この子のこと」:
/// - 「未記入」: something the owner writes (a text, a record, a list of places);
/// - `unset`: a date or a choice that is set rather than written. 11/20: also
///   「未記入」 (it was 「未設定」; the owner could not tell the two apart), so
///   one word means "nothing yet" everywhere; the name stays for its uses;
/// - 「なし」: a count of things added (photos, records) and an explicit
///   「none」 answer (持病なし, 首輪なし).
/// An answer the owner chose (「なし」, 「わからない」) is in the text colour;
/// the words above are gray.
/// 11/22: a row no longer shows these words when nothing is there (only its
/// chevron); they stay as what VoiceOver hears (`isEmptyMarker`).
enum ToolEmptyValue {
    static let unwritten = NSLocalizedString("未記入", comment: "")
    static let unset = unwritten
    static let none = NSLocalizedString("なし", comment: "")

    /// True when a row's value only says nothing is there yet: 「未記入」, or
    /// 「なし」 for nothing added. A chosen 「なし」 (首輪なし) is filled, so it stays.
    static func isEmptyMarker(_ value: String, filled: Bool, problem: Bool) -> Bool {
        !filled && !problem && (value == unwritten || value == none || value == "未記入" || value == "なし")
    }
}

/// The chevron of a row that opens something: a NavigationLink draws its
/// own; a row that is a Button (it opens a sheet) adds this one, so every
/// row that can be tapped shows the same mark (11/12, round 2).
struct ToolChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// A ToolValueRow that opens a sheet or a form instead of a page: the same
/// row, with the same chevron as a NavigationLink row.
struct ToolSheetRow: View {
    let row: ToolValueRow
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                row
                ToolChevron()
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}

/// How long a written text is, under its field at the trailing side, the
/// same on every page that has one (11/12, round 2). Over the limit it turns
/// red and says so in two words; the row on the page turns red too.
struct ToolFieldCounter: View {
    let count: Int
    let limit: Int

    var body: some View {
        let over = count > limit
        if FieldCount.isShown(count, limit: limit) {
            Text(verbatim: over ? String(format: NSLocalizedString("長すぎます　%@ / %@", comment: ""), "\(count)", "\(limit)") : "\(count) / \(limit)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(over ? Color.red : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel(over ? String(format: NSLocalizedString("%@文字を超えています、%@文字", comment: ""), "\(limit)", "\(count)") : String(format: NSLocalizedString("%@文字、%@文字まで", comment: ""), "\(count)", "\(limit)"))
        }
    }
}

/// 11/23: a field's 「0 / 500文字」 only once the text is past 8 of 10 of
/// its limit (and when over it), the same rule under every field. Before
/// that the number is one more thing to read under an empty box.
enum FieldCount {
    static func isShown(_ count: Int, limit: Int) -> Bool { count * 10 > limit * 8 }
}

/// The one sentence a full list says where its add button was (11/14), the
/// same wording everywhere: 「体重は500件までです。」. Cats are counted in 匹,
/// photos in 枚.
enum AppLimitCopy {
    static func items(_ name: String, _ limit: Int, unit: String = "件") -> String {
        if Bundle.main.localizations.contains("en"), Bundle.main.preferredLocalizations.first == "en" {
            return String(format: NSLocalizedString("%@の上限は%@です。", comment: ""), NSLocalizedString(name, comment: ""), limit.formatted())
        }
        return String(format: NSLocalizedString("%@は%@%@までです。", comment: ""), name, limit.formatted(), unit)
    }
    static let catProfiles = String(format: NSLocalizedString("猫は%@匹まで登録できます。", comment: ""), "\(CatProfileLimit.maximumLiving)")
    static let catProfilesImported = String(format: NSLocalizedString("%@匹まで読み込みました。", comment: ""), "\(CatProfileLimit.maximumLiving)")
    static let catsInTool = items("猫", CatProfileLimit.maximumLiving, unit: "匹")
}

/// The sentence of AppLimitCopy, in the footnote style the tools use.
struct LimitNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("limit-note")
    }
}

/// A telephone number field (11/14): digits, spaces, ＋, －, ( and ) only,
/// at most 20, with the phone keyboard. A value saved before is shown as it
/// is; only what is typed or pasted now is filtered.
enum PhoneNumberInput {
    static func binding(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { new in
            text.wrappedValue = TextInputGate.accept(new, previous: text.wrappedValue,
                                                     limit: CatCareLimits.phoneCharacters,
                                                     allow: CatCareLimits.isPhoneCharacter)
        })
    }
}

/// A name field: control, zero-width and bidi characters and line breaks are
/// taken out as they are typed or pasted (11/14). The length rule of each
/// field stays as it was; a cat's name uses CatNameText instead.
enum VisibleTextInput {
    static func binding(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { new in
            text.wrappedValue = VisibleText.cleaned(new)
        })
    }

    static func catName(_ text: Binding<String>) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { new in
            text.wrappedValue = CatNameText.accept(new, previous: text.wrappedValue)
        })
    }
}

/// The page a row opens, used by every tool page made as a list of rows:
/// the row's name as its title, the controls for that one topic, in the
/// tool's frame, with the same way to put the keyboard away. A page to
/// write in puts the cursor in its field once it has slid in; `leave` runs
/// when the page is left, so what is pending can be saved.
struct ToolPushedPage<Content: View>: View {
    let title: String
    let focusesField: Bool
    let leave: () -> Void
    let content: (FocusState<Bool>.Binding) -> Content
    @FocusState private var focused: Bool

    init(title: String, focusesField: Bool = false, leave: @escaping () -> Void = {},
         @ViewBuilder content: @escaping (FocusState<Bool>.Binding) -> Content) {
        self.title = title
        self.focusesField = focusesField
        self.leave = leave
        self.content = content
    }

    var body: some View {
        Form { content($focused) }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            // The same way to put the keyboard away as on the page.
            .toolBottomBar { EmptyView() }
            .toolChrome()
            .task {
                guard focusesField else { return }
                try? await Task.sleep(for: .milliseconds(450))
                focused = true
            }
            .onDisappear { leave() }
    }
}

/// The cat switcher in the navigation bar, used by every tool page made as
/// a list of rows (in place of the row of faces): the chosen cat's name and
/// a chevron; the menu lists the cats and calls `select`, which switches
/// the page in place. A cat whose farewell day is recorded is listed only
/// while it is the chosen one. With one cat there is nothing to choose, so
/// the menu stays away.
struct ToolCatMenu: View {
    let cats: [ToolStripCat]
    let selectedID: String?
    /// What the bar shows: the chosen cat's name.
    let title: String
    let identifier: String
    let select: (ToolStripCat) -> Void
    @AppStorage(CatFarewell.key) private var farewellJSON = ""

    init(cats: [ToolStripCat], selectedID: String?, title: String, identifier: String,
         select: @escaping (ToolStripCat) -> Void) {
        self.cats = cats
        self.selectedID = selectedID
        self.title = title
        self.identifier = identifier
        self.select = select
    }

    private var shown: [ToolStripCat] {
        cats.filter { $0.id == selectedID || !$0.isDeparted(farewellJSON) }
    }

    var body: some View {
        let cats = shown
        if cats.count > 1 {
            Menu {
                ForEach(cats) { cat in item(cat) }
            } label: {
                HStack(spacing: 4) {
                    Text(title).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
            }
            .accessibilityIdentifier(identifier)
        }
    }

    private func item(_ cat: ToolStripCat) -> some View {
        let chosen = cat.id == selectedID
        return Button { select(cat) } label: {
            if chosen { Label(cat.name, systemImage: "checkmark") } else { Text(cat.name) }
        }
        .accessibilityIdentifier(cat.accessibilityIdentifier)
    }
}

/// 「…」 in the navigation bar, used by every tool page made as a list of
/// rows and by 「この子のこと」: what is not part of writing the page, such as
/// deleting it, sits here as one destructive item, out of the way; a page
/// may put one more action above it (`extra`, 病院's 「新しい診察メモを始める」).
struct ToolMoreMenu<Extra: View>: View {
    let destructiveTitle: String
    let itemIdentifier: String
    let menuIdentifier: String
    let action: () -> Void
    let extra: Extra

    init(destructiveTitle: String, itemIdentifier: String, menuIdentifier: String,
         action: @escaping () -> Void, @ViewBuilder extra: () -> Extra) {
        self.destructiveTitle = destructiveTitle
        self.itemIdentifier = itemIdentifier
        self.menuIdentifier = menuIdentifier
        self.action = action
        self.extra = extra()
    }

    var body: some View {
        Menu {
            extra
            Button(destructiveTitle, role: .destructive) { action() }
                .accessibilityIdentifier(itemIdentifier)
        } label: {
            Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("その他")
        .accessibilityIdentifier(menuIdentifier)
    }
}

extension ToolMoreMenu where Extra == EmptyView {
    init(destructiveTitle: String, itemIdentifier: String, menuIdentifier: String,
         action: @escaping () -> Void) {
        self.init(destructiveTitle: destructiveTitle, itemIdentifier: itemIdentifier,
                  menuIdentifier: menuIdentifier, action: action) { EmptyView() }
    }
}
