import CryptoKit
import SwiftUI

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

/// The edit button is outside the curl. Holding a Live Photo still plays it.
/// Only a full reader constructs this view; the Plus sample and share card keep
/// their own independent selection.
struct EditableBook<Leaf: BookLeaf, Content: View>: View {
    let photos: [PhotoPresentation]
    let leaves: [Leaf]
    @Binding var index: Int
    let ink: Color
    let content: ([Leaf]) -> Content
    @AppStorage private var stored: Data
    @State private var editing = false
    @State private var saveFailed = false

    init(period: String, photos: [PhotoPresentation], leaves: [Leaf], index: Binding<Int>,
         ink: Color, @ViewBuilder content: @escaping ([Leaf]) -> Content) {
        self.photos = photos
        self.leaves = leaves
        self._index = index
        self.ink = ink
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
        content(edition)
            .overlay(alignment: .topLeading) {
                if !current.isEmpty {
                    Button("編集") { editing = true }
                        .font(.body.weight(.medium))
                        .foregroundStyle(ink)
                        .frame(minWidth: 52, minHeight: 44)
                        .padding(.leading, 8)
                        .accessibilityLabel("このページの写真を編集")
                        .accessibilityIdentifier("book-edit")
                }
            }
            .sheet(isPresented: $editing) {
                if let first = current.first, let month = BookPrintSelection.month(first),
                   let chapter = selection(month, saved: preferences?[month]) {
                    BookPrintEditor(initial: chapter, page: current.map(\.id)) { draft in
                        guard var orders = preferences,
                              selection(month, saved: orders[month]) == chapter else {
                            saveFailed = true
                            return
                        }
                        orders[month] = draft.tokens
                        guard let data = try? JSONEncoder().encode(orders) else { saveFailed = true; return }
                        stored = data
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
}

private struct BookPrintEditor: View {
    @Environment(\.dismiss) private var dismiss
    let initial: BookPrintSelection
    let page: [String]
    let save: (BookPrintSelection) -> Void
    @State private var draft: BookPrintSelection
    @State private var slot: Int

    init(initial: BookPrintSelection, page: [String], save: @escaping (BookPrintSelection) -> Void) {
        self.initial = initial
        self.page = page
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
                            .accessibilityLabel("このページの写真、\(MonthlyBookView.date(draft.prints[i]) ?? "")")
                            .accessibilityAddTraits(i == slot ? .isSelected : [])
                        }
                    }
                    .frame(maxWidth: .infinity)
                    Text("この本の本文だけを変更します。元の写真や巻末の一覧は変わりません。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if draft.candidates.count > 1 {
                        Text("同じ月の写真").font(.headline)
                        Text("本に載っている写真を選ぶと、2枚の位置が入れ替わります。")
                            .font(.footnote).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], spacing: 6) {
                            ForEach(draft.candidates) { photo in
                                let selected = draft.prints[slot].id == photo.id
                                let used = draft.prints.contains { $0.id == photo.id }
                                Button { draft.choose(photo.id, at: slot) } label: {
                                    tile(photo, selected: selected)
                                        .overlay(alignment: .bottomTrailing) {
                                            if used {
                                                Image(systemName: selected ? "checkmark.circle.fill" : "book.closed.fill")
                                                    .font(.footnote).foregroundStyle(.white)
                                                    .padding(6).background(.black.opacity(0.62), in: Circle()).padding(5)
                                            }
                                        }
                                }
                                .accessibilityLabel("\(MonthlyBookView.date(photo) ?? "猫の写真")\(used ? "、掲載中" : "")")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .accessibilityIdentifier(selected ? "book-selected-print" : "book-other-print")
                            }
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
                    Button("完了") { save(draft) }.disabled(draft == initial)
                        .accessibilityIdentifier("book-save-prints")
                }
            }
            .onChange(of: initial) { _, _ in dismiss() }
        }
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
