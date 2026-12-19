import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A full book and a single picture share the same edited prints. No other
/// candidate from the library may become a substitute at export time.
enum BookEdition {
    static func highlights<L: BookLeaf>(_ leaves: [L]) -> [PhotoPresentation] {
        let prints = leaves.filter { !$0.isSummary }.flatMap(\.prints)
        guard prints.count > 9 else { return prints }
        // Preserve the user's reading order, including the first and last.
        return (0..<9).map { prints[$0 * (prints.count - 1) / 8] }
    }

    static func withHighlights<L: BookLeaf>(_ leaves: [L]) -> [L] {
        let photos = highlights(leaves)
        return leaves.map { $0.isSummary ? $0.summary(using: photos) : $0 }
    }
}

extension EnvironmentValues {
    @Entry var bookPrintImages: [String: UIImage]? = nil
}

/// A file exists only in memory until the user explicitly invokes ShareLink.
private struct BookPDF: Transferable {
    let data: Data
    let title: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { (file: BookPDF) in file.data }
            .suggestedFileName { file in file.title.replacingOccurrences(of: "/", with: "-") + ".pdf" }
    }
}

@MainActor
enum BookEditionRenderer {
    static let paper = CGSize(width: 390, height: 650)

    static func raster(_ page: AnyView, images: [String: UIImage]) -> UIImage? {
        // Use the reader's actual jacket, print layout, crops and typography.
        // No UIKit page controls, loading states, or live-photo playback.
        let view = page
            .frame(width: paper.width, height: paper.height)
            .environment(\.bookPrintImages, images)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        return renderer.uiImage
    }

    static func pdf<L: BookLeaf>(
        _ leaves: [L], page: (L) -> AnyView,
        load: (String, CGFloat) async -> UIImage?,
        progress: (Int) -> Void
    ) async throws -> Data {
        guard !leaves.isEmpty else { throw PhotoBookPDFExportError.couldNotCreatePDF }
        let output = NSMutableData()
        var box = CGRect(origin: .zero, size: paper)
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw PhotoBookPDFExportError.couldNotCreatePDF }
        do {
            for (i, leaf) in leaves.enumerated() {
                try Task.checkCancellation()
                let size: CGFloat = leaf.isSummary ? 600 : leaf.prints.count > 1 ? 1200 : 1800
                let images = try await photos(leaf.prints, size: size, load: load)
                try Task.checkCancellation()
                try autoreleasepool {
                    // Draw only the flattened print. Never embed the source
                    // resource, its metadata or pixels outside a visible crop.
                    guard let image = raster(page(leaf), images: images),
                          let jpeg = image.jpegData(compressionQuality: 0.90),
                          let provider = CGDataProvider(data: jpeg as CFData),
                          let frame = CGImage(jpegDataProviderSource: provider, decode: nil,
                                              shouldInterpolate: true, intent: .defaultIntent)
                    else { throw PhotoBookPDFExportError.couldNotCreatePDF }
                    context.beginPDFPage(nil)
                    context.draw(frame, in: box)
                    context.endPDFPage()
                }
                progress(i + 1)
                await Task.yield()
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()
        try Task.checkCancellation()
        let result = output as Data
        guard let provider = CGDataProvider(data: result as CFData),
              CGPDFDocument(provider)?.numberOfPages == leaves.count
        else { throw PhotoBookPDFExportError.couldNotCreatePDF }
        return result
    }

    private static func photos(_ prints: [PhotoPresentation], size: CGFloat,
                       load: (String, CGFloat) async -> UIImage?) async throws -> [String: UIImage] {
        var images: [String: UIImage] = [:]
        for photo in prints {
            try Task.checkCancellation()
            guard let image = await load(photo.id, size) else {
                try Task.checkCancellation()
                throw PhotoBookPDFExportError.photosNotReadable
            }
            images[photo.id] = image
        }
        return images
    }

    static func card(_ prints: [PhotoPresentation], load: (String, CGFloat) async -> UIImage?) async throws -> UIImage {
        guard (1...9).contains(prints.count) else { throw PhotoBookPDFExportError.photosNotReadable }
        let columns = prints.count <= 4 ? min(prints.count, 2) : 3
        let rows = (prints.count + columns - 1) / columns
        let images = try await photos(prints, size: 1800 / CGFloat(columns), load: load)
        try Task.checkCancellation()
        // An incomplete last row is centred, never silently rounded down.
        let side = 360 / CGFloat(columns)
        let view = VStack(spacing: 3) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(0..<columns, id: \.self) { column in
                        let i = row * columns + column
                        if prints.indices.contains(i), let image = images[prints[i].id] {
                            BookPrintCrop.preview(image, photo: prints[i], aspect: 1)
                                .frame(width: side, height: side)
                        }
                    }
                }
            }
        }
        .padding(6)
        .background(MonthlyBookView.paper)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 4
        guard let result = renderer.uiImage else { throw PhotoBookPDFExportError.photosNotReadable }
        return result
    }
}

/// Start with the whole cover even when the share button limits the height.
/// PDFKit's continuous mode normally fits the width. Keep manual zoom on later layouts.
private final class BookPreviewPDFView: PDFView {
    private var fittedSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size != fittedSize, size.width > 24, size.height > 24,
              let page = document?.page(at: 0) else { return }
        let rect = page.bounds(for: displayBox)
        guard rect.width > 0, rect.height > 0 else { return }
        let scale = min((size.width - 24) / rect.width, (size.height - 24) / rect.height)
        fittedSize = size
        maxScaleFactor = max(maxScaleFactor, scale * 4)
        minScaleFactor = scale
        scaleFactor = scale
    }
}

private struct BookPDFPreview: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = BookPreviewPDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

struct BookExportSheet<Leaf: BookLeaf>: View {
    let leaves: [Leaf]
    let title: String
    let page: (Leaf) -> AnyView
    let paperIdea: AnnualPaperIdea?

    private var pageSummary: String {
        if leaves.count == 1 { return NSLocalizedString("今の本を、ページ順にそのまま残します。全1ページ。", comment: "") }
        return String(format: NSLocalizedString("今の本を、ページ順にそのまま残します。全%@ページ。", comment: ""), String(leaves.count))
    }

    private var imageTitle: String {
        if highlights.count == 1 { return NSLocalizedString("1枚の画像にする", comment: "") }
        return String(format: NSLocalizedString("写真%@枚を1枚の画像にする", comment: ""), String(highlights.count))
    }

    private enum Format: Hashable { case book, card }
    private enum Output {
        case book(BookPDF, PDFDocument)
        case card(UIImage)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var choice: Format?
    @State private var result: Output?
    @State private var completed = 0
    @State private var failed = false

    private var highlights: [PhotoPresentation] { BookEdition.highlights(leaves) }

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    preview(result)
                } else if failed {
                    ContentUnavailableView {
                        Label("書き出せませんでした", systemImage: "photo")
                    } description: {
                        Text("写真の読み込みとiCloudへの接続を確認してください。写真を省いて書き出すことはありません。")
                    } actions: {
                        Button("もう一度選ぶ") { reset() }
                    }
                } else if let choice {
                    if choice == .book {
                        ProgressView(String(format: NSLocalizedString("本を準備中　%@ / %@ページ", comment: ""), String(completed), String(leaves.count)),
                                     value: Double(completed), total: Double(leaves.count))
                            .padding(30)
                    } else {
                        ProgressView("画像を準備中")
                    }
                } else {
                    List {
                        Section {
                            Button { choice = .book } label: {
                                Label("一冊をPDFにする", systemImage: "book")
                            }
                            .accessibilityIdentifier("book-export-pdf")
                        } footer: {
                            Text(pageSummary)
                        }
                        Section {
                            Button { choice = .card } label: {
                                Label(imageTitle,
                                      systemImage: "square.grid.3x3")
                            }
                            .accessibilityIdentifier("book-export-picture")
                        } footer: {
                            Text("本の中から選んだ写真を、家族に送りやすい画像にします。")
                        }
                        Section {
                            Text("保存・共有の前に仕上がりを確認できます。Live Photosは静止画になります。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if PaperInterest.isAvailable(in: locale.region?.identifier), let paperIdea, let poll = PaperPoll.shared {
                            Section {
                                NavigationLink {
                                    PaperInterestView(idea: paperIdea, poll: poll)
                                } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("紙の本にしたら")
                                            Text("仕上がり案と価格を見る")
                                                .font(.footnote).foregroundStyle(.secondary)
                                        }
                                    } icon: {
                                        Image(systemName: "book.closed")
                                    }
                                }
                                .accessibilityIdentifier("book-paper-interest")
                            }
                        }
                    }
                }
            }
            .navigationTitle(choice == nil ? NSLocalizedString("書き出す", comment: "") : NSLocalizedString("仕上がりを確認", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(choice == nil ? NSLocalizedString("閉じる", comment: "") : NSLocalizedString("戻る", comment: "")) {
                        if choice == nil { dismiss() } else { reset() }
                    }
                }
            }
            .task(id: choice) {
                guard let choice else { return }
                do {
                    let load: (String, CGFloat) async -> UIImage? = { id, side in
                        await StoryPhotoView.load(id, side: side)
                    }
                    switch choice {
                    case .book:
                        let data = try await BookEditionRenderer.pdf(leaves, page: page, load: load) { completed = $0 }
                        try Task.checkCancellation()
                        guard let document = PDFDocument(data: data) else { throw PhotoBookPDFExportError.couldNotCreatePDF }
                        result = .book(BookPDF(data: data, title: title), document)
                    case .card:
                        let image = try await BookEditionRenderer.card(highlights, load: load)
                        try Task.checkCancellation()
                        result = .card(image)
                    }
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        }
    }

    private func reset() {
        choice = nil
        result = nil
        completed = 0
        failed = false
    }

    @ViewBuilder private func preview(_ output: Output) -> some View {
        VStack(spacing: 16) {
            switch output {
            case let .book(file, document):
                BookPDFPreview(document: document)
                ShareLink(item: file, preview: SharePreview(title)) {
                    Label("PDFを保存・共有", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("book-share-pdf")
            case let .card(image):
                Image(uiImage: image).resizable().scaledToFit().padding()
                ShareLink(item: Image(uiImage: image), preview: SharePreview(title, image: Image(uiImage: image))) {
                    Label("画像を保存・共有", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("book-share-picture")
                .simultaneousGesture(TapGesture().onEnded { UsageCounter.shared.count(.nineExported) })
            }
        }
        .buttonStyle(.borderedProminent)
        .padding(.bottom, 16)
    }
}

enum PaperInterest: String, CaseIterable, Codable, Sendable {
    case wouldBuy, lowerPrice, digital

    // Region is a device preference, independent of the app language and account.
    static func isAvailable(in region: String?) -> Bool { region == "JP" }
    static var availableHere: Bool { isAvailable(in: Locale.autoupdatingCurrent.region?.identifier) }

    static let storageKey = "album.paper.a5.20p.5980.v1"
    static let specification = NSLocalizedString("A5縦・本文20ページ・ハードカバー", comment: "")
    static let price = NSLocalizedString("5,980円（税込・送料込み）", comment: "")

    var label: String {
        switch self {
        case .wouldBuy: NSLocalizedString("この価格ならほしい", comment: "")
        case .lowerPrice: NSLocalizedString("もう少し安ければほしい", comment: "")
        case .digital: NSLocalizedString("今はデータだけで十分", comment: "")
        }
    }
}

/// One random retry token per explicit submission. No book or account fields.
struct PaperBallot: Codable, Equatable, Sendable {
    let choice: PaperInterest
    let nonce: UUID
}

/// One offer across all years. Keep an in-flight request alive if the user
/// closes the sheet. Reopening the book never triggers a request.
@MainActor
final class PaperPoll: ObservableObject {
    static let shared: PaperPoll? = {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains(AppStoreScreenshotFixture.launchArgument) {
            guard let fixture = UserDefaults(suiteName: "paper-poll-screenshot") else { return nil }
            fixture.removeObject(forKey: PaperInterest.storageKey)
            return PaperPoll(defaults: fixture) { _ in true }
        }
#endif
        guard UsageCounter.paperEndpoint(from: UsageCounter.endpoint()) != nil else { return nil }
        return PaperPoll(defaults: .standard) { ballot in await UsageCounter.submitPaper(ballot) }
    }()

    enum Phase: Equatable {
        case draft(PaperInterest?)
        case sending(PaperBallot)
        case unconfirmed(PaperBallot)
        case received
    }

    @Published private(set) var phase: Phase
    private let defaults: UserDefaults
    private let send: @MainActor (PaperBallot) async -> Bool
    private static let receipt = "received"

    private let isEligible: () -> Bool

    init(defaults: UserDefaults, isEligible: @escaping () -> Bool = { PaperInterest.availableHere },
         send: @escaping @MainActor (PaperBallot) async -> Bool) {
        self.isEligible = isEligible
        self.defaults = defaults
        self.send = send
        let key = PaperInterest.storageKey
        if let data = defaults.data(forKey: key),
           let pending = try? JSONDecoder().decode(PaperBallot.self, from: data) {
            phase = .unconfirmed(pending)
        } else if defaults.string(forKey: key) == Self.receipt {
            phase = .received
        } else {
            // 456 saved a local selection, never consent to send it.
            phase = .draft(defaults.string(forKey: key).flatMap(PaperInterest.init(rawValue:)))
        }
    }

    func select(_ choice: PaperInterest?) {
        guard isEligible(), case .draft = phase else { return }
        defaults.set(choice?.rawValue, forKey: PaperInterest.storageKey)
        phase = .draft(choice)
    }

    func submit() async {
        guard isEligible() else { return }
        let ballot: PaperBallot
        switch phase {
        case .draft(.some(let choice)):
            ballot = PaperBallot(choice: choice, nonce: UUID())
            guard let data = try? JSONEncoder().encode(ballot) else { return }
            defaults.set(data, forKey: PaperInterest.storageKey)
        case .unconfirmed(let pending):
            ballot = pending
        case .draft(nil), .sending, .received:
            return
        }
        phase = .sending(ballot)
        guard await send(ballot) else {
            phase = .unconfirmed(ballot)
            return
        }
        defaults.set(Self.receipt, forKey: PaperInterest.storageKey)
        phase = .received
    }
}

struct PaperInterestView: View {
    let idea: AnnualPaperIdea
    @ObservedObject var poll: PaperPoll
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                AnnualPaperJacket(idea: idea)
                VStack(spacing: 5) {
                    Text("この一年を、手に取れる一冊に。")
                        .font(.system(.headline, design: .serif))
                    Text(PaperInterest.specification)
                    Text("布の風合いと金色の文字を印刷で表現します。")
                }
                .font(.footnote)
                .multilineTextAlignment(.center)
                VStack(spacing: 4) {
                    Text("想定価格").font(.caption).foregroundStyle(.secondary)
                    Text(PaperInterest.price).font(.headline)
                    Text("アンケートです。注文・決済はありません。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                switch poll.phase {
                case .draft(let answer):
                    VStack(spacing: 8) {
                        ForEach(PaperInterest.allCases, id: \.rawValue) { option in
                            let selected = answer == option
                            Button {
                                poll.select(option)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .accessibilityHidden(true)
                                    Text(option.label).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .frame(minHeight: 48)
                                .background(Color(uiColor: .secondarySystemGroupedBackground),
                                            in: RoundedRectangle(cornerRadius: 13))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("paper-answer-" + option.rawValue)
                        }
                    }
                    Text("選んだ回答をねこのまど運営に匿名で送ります。\n写真や名前は送りません。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    submitButton(NSLocalizedString("回答する", comment: "")).disabled(answer == nil)
                    if answer != nil {
                        Button("選択を取り消す") { poll.select(nil) }
                            .font(.footnote).frame(minHeight: 44)
                            .accessibilityIdentifier("paper-clear-answer")
                    }
                case .sending:
                    ProgressView("回答を送信中…")
                case .unconfirmed(let pending):
                    Text(pending.choice.label).font(.subheadline.bold())
                    Text("回答の受付を確認できませんでした。\n通信環境を確認し、同じ回答でもう一度お試しください。")
                        .font(.footnote).multilineTextAlignment(.center)
                    submitButton(NSLocalizedString("同じ回答を再送する", comment: ""))
                case .received:
                    Label("ご回答ありがとうございます", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .accessibilityIdentifier("paper-received")
                }
            }
            .frame(maxWidth: 480)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("紙の本にしたら")
        .onChange(of: locale.region?.identifier, initial: true) { _, region in
            if !PaperInterest.isAvailable(in: region) { dismiss() }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func submitButton(_ title: String) -> some View {
        Button {
            Task { await poll.submit() }
        } label: {
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("paper-submit")
    }
}
