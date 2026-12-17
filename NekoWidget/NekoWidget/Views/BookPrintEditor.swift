import CryptoKit
import SwiftUI

enum BookMonthOrder {
    static func resolved(_ months: [Int], saved: String) -> [Int] {
        var available = Set(months)
        let preferred = saved.split(separator: ",").compactMap { Int($0) }
        return (preferred + months).filter { available.remove($0) != nil }
    }

    static func moving(_ month: Int, in months: [Int], to destination: Int) -> [Int] {
        guard let index = months.firstIndex(of: month), months.indices.contains(destination) else { return months }
        var result = months
        result.remove(at: index)
        result.insert(month, at: destination)
        return result
    }
}

/// A preference for an ordered set of prints, scoped to one book and one
/// calendar month. Resolve only through the current eligible album photos.
struct BookPrintSelection: Equatable {
    let originals: [PhotoPresentation]
    let candidates: [PhotoPresentation]
    private(set) var prints: [PhotoPresentation]

    static func month(_ photo: PhotoPresentation) -> String? {
        guard let date = photo.creationDate else { return nil }
        let parts = Calendar.nekoGregorian.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month else { return nil }
        return String(format: "%04d-%02d", year, month)
    }

    private static func token(_ id: String) -> String {
        Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
    }

    init?(month: String, body: [PhotoPresentation], photos: [PhotoPresentation], saved: [String]?) {
        guard let date = body.first(where: { Self.month($0) == month })?.creationDate,
              let interval = Calendar.nekoGregorian.dateInterval(of: .month, for: date) else { return nil }
        func sameMonth(_ photo: PhotoPresentation) -> Bool {
            guard let date = photo.creationDate else { return false }
            return interval.start <= date && date < interval.end
        }
        let originals = body.filter(sameMonth)
        var seen = Set<String>()
        let options = photos.filter { sameMonth($0) && seen.insert($0.id).inserted }
        guard originals.allSatisfy({ seen.contains($0.id) }),
              Set(originals.map(\.id)).count == originals.count else { return nil }
        self.originals = originals
        self.candidates = options.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        guard let saved, !saved.isEmpty else { prints = originals; return }
        let byToken = Dictionary(options.map { (Self.token($0.id), $0) }, uniquingKeysWith: { a, _ in a })
        var used = Set<String>()
        // Missing photos never get fetched from a saved ID. Fill only those
        // holes from today's automatic selection, keeping other prints in place.
        let chosen = originals.indices.map { i -> PhotoPresentation? in
            guard saved.indices.contains(i), let photo = byToken[saved[i]], used.insert(photo.id).inserted else { return nil }
            return photo
        }
        var available = originals.filter { !used.contains($0.id) }.makeIterator()
        prints = chosen.compactMap { $0 ?? available.next() }
    }

    var tokens: [String]? { prints == originals ? nil : prints.map { Self.token($0.id) } }

    mutating func choose(_ id: String, at slot: Int) {
        guard prints.indices.contains(slot), let match = candidates.first(where: { $0.id == id }) else { return }
        if let other = prints.firstIndex(where: { $0.id == id }) {
            prints.swapAt(slot, other)
        } else {
            prints[slot] = match
        }
    }

    mutating func reset() { prints = originals }
}

/// The sheet belongs to the reader so it survives a change in page order.
/// Only a full reader constructs this view. The Plus sample has no export.
struct EditableBook<Leaf: BookLeaf, Content: View>: View {
    let title: String
    let page: (Leaf) -> AnyView
    let photos: [PhotoPresentation]
    let leaves: [Leaf]
    @Binding var index: Int
    let months: [Int]
    let paperIdea: ([Leaf]) -> AnnualPaperIdea?
    let reorder: ([Int]) -> Void
    let content: ([Leaf], Binding<Bool>, Binding<Bool>) -> Content
    @AppStorage private var stored: Data
    @State private var exporting = false
    @State private var editing = false
    @State private var saveFailed = false

    init(period: String, title: String, page: @escaping (Leaf) -> AnyView,
         photos: [PhotoPresentation], leaves: [Leaf], index: Binding<Int>,
         months: [Int] = [], paperIdea: @escaping ([Leaf]) -> AnnualPaperIdea? = { _ in nil },
         reorder: @escaping ([Int]) -> Void = { _ in },
         @ViewBuilder content: @escaping ([Leaf], Binding<Bool>, Binding<Bool>) -> Content) {
        self.title = title
        self.page = page
        self.photos = photos
        self.leaves = leaves
        self._index = index
        self.months = months
        self.paperIdea = paperIdea
        self.reorder = reorder
        self.content = content
        self._stored = AppStorage(wrappedValue: Data(), "album.prints.v1." + period)
    }

    private var preferences: [String: [String]]? {
        if stored.isEmpty { return [:] }
        return try? JSONDecoder().decode([String: [String]].self, from: stored)
    }

    private var current: [PhotoPresentation] {
        guard leaves.indices.contains(index), !leaves[index].isSummary else { return [] }
        return leaves[index].prints
    }

    private func selection(_ month: String, saved: [String]?) -> BookPrintSelection? {
        BookPrintSelection(month: month, body: leaves.filter { !$0.isSummary }.flatMap(\.prints),
                           photos: photos, saved: saved)
    }

    private var edition: [Leaf] {
        guard let saved = preferences, !saved.isEmpty else { return leaves }
        var edits: [String: PhotoPresentation] = [:]
        for (month, order) in saved {
            guard let chapter = selection(month, saved: order) else { continue }
            for (original, chosen) in zip(chapter.originals, chapter.prints) { edits[original.id] = chosen }
        }
        return leaves.map { $0.replacing(edits) }
    }

    var body: some View {
        let currentEdition = BookEdition.withHighlights(edition)
        content(currentEdition, $editing, $exporting)
            .sheet(isPresented: $exporting) {
                BookExportSheet(leaves: currentEdition, title: title, page: page,
                                paperIdea: paperIdea(currentEdition))
                    .id(currentEdition)
                    .preferredColorScheme(.light)
                    .foregroundStyle(Color.primary)
                    .tint(Color.accentColor)
            }
            .onChange(of: currentEdition) { _, _ in exporting = false }
            .sheet(isPresented: $editing) {
                editor
                    // The printed page uses dark ink. Match the actual UIKit
                    // sheet and toolbar to that paper, including in dark mode.
                    .preferredColorScheme(.light)
                    .foregroundStyle(Color.primary)
                    .tint(Color.accentColor)
            }
    }

    @ViewBuilder private var editor: some View {
        if let first = current.first, let month = BookPrintSelection.month(first),
           let chapter = selection(month, saved: preferences?[month]) {
            BookPrintEditor(initial: chapter, page: current.map(\.id), months: months,
                            month: Int(month.suffix(2)) ?? 0) { draft, order in
                guard var orders = preferences,
                      order.sorted() == months.sorted(),
                      selection(month, saved: orders[month]) == chapter else {
                    saveFailed = true
                    return
                }
                orders[month] = draft.tokens
                guard let data = try? JSONEncoder().encode(orders) else { saveFailed = true; return }
                stored = data
                if order != months { reorder(order) }
                editing = false
            }
            .id(current.map(\.id))
            .alert("変更を保存できませんでした", isPresented: $saveFailed) {
                Button("閉じる", role: .cancel) {}
            }
        } else {
            ContentUnavailableView("この写真は選べません", systemImage: "photo")
        }
    }
}

private struct BookPrintEditor: View {
    @Environment(\.dismiss) private var dismiss
    let initial: BookPrintSelection
    let page: [String]
    let months: [Int]
    let month: Int
    let save: (BookPrintSelection, [Int]) -> Void
    @State private var order: [Int]
    @State private var draft: BookPrintSelection
    @State private var slot: Int

    init(initial: BookPrintSelection, page: [String], months: [Int], month: Int,
         save: @escaping (BookPrintSelection, [Int]) -> Void) {
        self.initial = initial
        self.page = page
        self.months = months
        self.month = month
        _order = State(initialValue: months)
        self.save = save
        _draft = State(initialValue: initial)
        _slot = State(initialValue: initial.originals.firstIndex { $0.id == page.first } ?? 0)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        ForEach(draft.originals.indices.filter { page.contains(draft.originals[$0].id) }, id: \.self) { i in
                            Button { slot = i } label: {
                                tile(draft.prints[i], selected: i == slot && page.count > 1)
                                    .frame(maxWidth: 154)
                            }
                            .accessibilityLabel(String(format: NSLocalizedString("このページの写真、%@", comment: ""), MonthlyBookView.date(draft.prints[i]) ?? ""))
                            .accessibilityAddTraits(i == slot ? .isSelected : [])
                        }
                    }
                    .frame(maxWidth: .infinity)
                    if order.count > 1, let position = order.firstIndex(of: month) {
                        Menu {
                            ForEach(order.indices, id: \.self) { i in
                                Button {
                                    order = BookMonthOrder.moving(month, in: order, to: i)
                                } label: {
                                    if i == position {
                                        Label(positionLabel(i), systemImage: "checkmark")
                                    } else {
                                        Text(positionLabel(i))
                                    }
                                }
                            }
                            if order != order.sorted() {
                                Button("すべての月を日付順に戻す") { order.sort() }
                            }
                        } label: {
                            HStack {
                                Text(monthPosition).foregroundStyle(.primary)
                                Spacer()
                                Text(positionLabel(position))
                                Image(systemName: "chevron.up.chevron.down").font(.caption)
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("book-month-position")
                        .accessibilityLabel(monthPosition)
                        .accessibilityValue(positionLabel(position))
                    }
                    Text("変更はこの本と書き出しに反映されます。元の写真は変わりません。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if draft.candidates.count > 1 {
                        Text("同じ月の写真").font(.headline)
                        Text("番号はこの月の掲載順です。番号付きの写真を選ぶと、位置が入れ替わります。")
                            .font(.footnote).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], spacing: 6) {
                            ForEach(draft.candidates) { photo in choice(photo) }
                        }
                    } else {
                        Text("この月に選べる写真は今の1枚です。").foregroundStyle(.secondary)
                    }
                    if draft.prints != draft.originals {
                        Button("この月の写真をおまかせに戻す") { draft.reset() }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("book-reset-prints")
                    }
                }
                .padding()
            }
            .navigationTitle("写真を入れ替える")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { save(draft, order) }.disabled(draft == initial && order == months)
                        .accessibilityIdentifier("book-save-prints")
                }
            }
            .onChange(of: initial) { _, _ in dismiss() }
            .onChange(of: months) { _, _ in dismiss() }
        }
    }

    private var monthPosition: String {
        String(format: NSLocalizedString("%@月の位置", comment: ""), AlbumPrototype.monthName(month))
    }

    private func positionLabel(_ index: Int) -> String {
        String(format: NSLocalizedString("%@番目", comment: ""), String(index + 1))
    }

    private func choice(_ photo: PhotoPresentation) -> some View {
        let selected = draft.prints[slot].id == photo.id
        let used = draft.prints.firstIndex { $0.id == photo.id }
        let date = MonthlyBookView.date(photo) ?? NSLocalizedString("猫の写真", comment: "")
        let position = used.map { String(format: NSLocalizedString("、この月の%@枚目", comment: ""), String($0 + 1)) } ?? ""
        return Button { draft.choose(photo.id, at: slot) } label: {
            tile(photo, selected: selected)
                .overlay(alignment: .bottomTrailing) {
                    if let used {
                        Text(verbatim: String(used + 1))
                            .font(.footnote.bold()).foregroundStyle(.white)
                            .frame(minWidth: 25, minHeight: 25)
                            .background(selected ? Color.accentColor : Color.black.opacity(0.7), in: Circle())
                            .padding(5)
                    }
                }
        }
        .accessibilityLabel(date + position)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(selected ? "book-selected-print" : "book-other-print")
    }

    private func tile(_ photo: PhotoPresentation, selected: Bool) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                PhotoAssetImageView(localIdentifier: photo.id, catBoundingBox: photo.catBoundingBox,
                                    targetPixelSize: CGSize(width: 420, height: 420))
                    .id(photo.id)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
    }
}
