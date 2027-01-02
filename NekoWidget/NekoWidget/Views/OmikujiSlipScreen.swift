import ImageIO
import SwiftUI
import UIKit
import WidgetKit

/// Fetches one slip from the one fixed address. No cookie, no cache, no
/// redirect; a reply that is not a bounded JPEG is dropped.
enum OmikujiSlipDownload {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 1/2: the wait ends after 15 seconds (it was up to 40) with a way to try again.
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    static func jpeg(for id: OmikujiSlipID) async -> Data? {
        guard let url = OmikujiSlipSource.imageURL(for: id) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: OmikujiNoRedirect())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
                  (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("image/jpeg"),
                  http.expectedContentLength <= Int64(OmikujiSlipImage.maximumByteCount)
            else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > OmikujiSlipImage.maximumByteCount { return nil }
            }
            return OmikujiSlipImage.isAcceptable(data) ? data : nil
        } catch {
            return nil
        }
    }
}

private final class OmikujiNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension Notification.Name {
    /// 1/2: a slip was received, made the newest, or removed.
    static let omikujiSlipsDidChange = Notification.Name("omikujiSlipsDidChange")
}

/// 1/2: after the kept slips change: the photo Widget (a Widget showing
/// 猫みくじ draws the newest slip) and the まど tab's card follow.
enum OmikujiSlipChange {
    static func announce() {
        WidgetCenter.shared.reloadTimelines(ofKind: OmikujiInlet.photoWidgetKind)
        NotificationCenter.default.post(name: .omikujiSlipsDidChange, object: nil)
    }
}

/// 12/31: 設定 → 「アカウントとデータを消す」 takes the kept slips off this
/// iPhone too. 1/2: one slip can be removed from its own screen; after the
/// last one the まど tab's card and the Widget's 「猫みくじ」 choice are gone,
/// and a Widget that showed it asks for another window.
enum OmikujiSlipRemoval {
    @discardableResult
    static func removeAll(from store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Bool {
        guard let store else { return false }
        let removed = store.removeAll()
        OmikujiSlipChange.announce()
        return removed
    }

    /// True when the slip is not kept afterwards (also when it was already
    /// gone). False when it is still there, or the list cannot be read: the
    /// screen stays and says so.
    @discardableResult
    static func remove(_ id: OmikujiSlipID, from store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Bool {
        guard let store else { return false }
        let removed = store.remove(id) || store.readableIDs().map { !$0.contains(id) } == true
        OmikujiSlipChange.announce()
        return removed
    }
}

/// One kept slip, ready to show.
struct OmikujiReceivedSlip {
    let id: OmikujiSlipID
    let image: UIImage
}

/// 1/2: how opening a link ended. `failed` is said on the screen with a way
/// to try again (it closed without a word); `nothing` still closes quietly.
enum OmikujiSlipReceipt {
    case slip(OmikujiReceivedSlip)
    /// The way in is off, or the Widget was tapped with no slip kept.
    case nothing
    /// The slip could not be fetched, was not a slip's sheet, or could not be kept.
    case failed
}

@MainActor
enum OmikujiSlipReceiver {
    /// The slip to show for this link.
    static func receive(_ link: OmikujiLink, enabled: Bool = OmikujiInlet.isEnabled,
                        store: OmikujiSlipStore? = OmikujiSlipStore.shared,
                        fetch: @Sendable (OmikujiSlipID) async -> Data? = OmikujiSlipDownload.jpeg(for:)) async
        -> OmikujiSlipReceipt {
        guard enabled, let store else { return .nothing }
        // Slips kept before only the sheet's own size was taken leave here.
        let tidied = store.removeOtherShapes()
        let shown: OmikujiSlipID
        switch link {
        case .latest:
            guard let latest = store.latest else {
                if tidied { OmikujiSlipChange.announce() }
                return .nothing
            }
            shown = latest
        case let .slip(id):
            if store.contains(id) {
                store.moveToFront(id)
            } else {
                guard let data = await fetch(id), store.save(id, jpeg: data) else {
                    if tidied { OmikujiSlipChange.announce() }
                    return .failed
                }
            }
            OmikujiSlipChange.announce()
            shown = id
        }
        return kept(shown, in: store).map(OmikujiSlipReceipt.slip) ?? .failed
    }

    /// 1/1: a slip already kept, looked at again from 設定. Looking does not
    /// change which slip is the newest (the one the Widget shows).
    static func kept(_ id: OmikujiSlipID, in store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> OmikujiReceivedSlip? {
        guard let store, store.contains(id),
              let data = try? Data(contentsOf: store.imageURL(for: id)),
              let image = UIImage(data: data) else { return nil }
        return OmikujiReceivedSlip(id: id, image: image)
    }

    /// 1/1 (「ホーム画面に置く」): this slip becomes the one the Widget shows.
    @discardableResult
    static func showOnWidget(_ id: OmikujiSlipID, in store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Bool {
        guard let store, store.moveToFront(id) else { return false }
        OmikujiSlipChange.announce()
        return true
    }
}

/// 1/2: 猫みくじ as one of the まど: whether its card is shown (only once
/// a slip is kept), and the pictures for the card and the list.
enum OmikujiSlipShelf {
    static func isShown(enabled: Bool = OmikujiInlet.isEnabled,
                        store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Bool {
        OmikujiInlet.newestSlip(enabled: enabled, store: store) != nil
    }

    /// 1/2, VoiceOver: which slip of the list this is (「30枚中3枚目」), read
    /// after 「猫みくじ」 so the items can be told apart.
    static func position(_ index: Int, of count: Int) -> String {
        String(format: NSLocalizedString("%@枚中%@枚目", comment: ""), "\(count)", "\(index + 1)")
    }

    /// A small picture for the list, decoded off the main thread.
    static func thumbnail(for id: OmikujiSlipID, in store: OmikujiSlipStore, maximumPixelSize: Int = 600) async -> UIImage? {
        let url = store.imageURL(for: id)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            decoded(at: url, maximumPixelSize: maximumPixelSize).map { UIImage(cgImage: $0) }
        }.value
    }

    /// The まど tab card's picture: the photo and the fortune, cut from the
    /// sheet and set side by side.
    static func cover(for id: OmikujiSlipID, in store: OmikujiSlipStore) async -> UIImage? {
        let url = store.imageURL(for: id)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let sheet = decoded(at: url, maximumPixelSize: Int(OmikujiSlipLayout.sheetHeight)) else { return nil }
            return card(from: sheet)
        }.value
    }

    private static func card(from sheet: CGImage) -> UIImage? {
        let size = OmikujiSlipLayout.windowCardSize
        guard let photoPlace = OmikujiSlipLayout.pixelRect(OmikujiSlipLayout.windowCardPhoto,
                                                           pixelWidth: sheet.width, pixelHeight: sheet.height),
              let fortunePlace = OmikujiSlipLayout.pixelRect(OmikujiSlipLayout.windowCardFortune,
                                                             pixelWidth: sheet.width, pixelHeight: sheet.height),
              let photo = sheet.cropping(to: photoPlace), let fortune = sheet.cropping(to: fortunePlace),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        // Both cells are as tall as the card, so top and bottom need no turning.
        context.draw(photo, in: OmikujiSlipLayout.windowCardPhotoCell)
        context.draw(fortune, in: OmikujiSlipLayout.windowCardFortuneCell)
        return context.makeImage().map { UIImage(cgImage: $0) }
    }

    private static func decoded(at url: URL, maximumPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize] as CFDictionary)
    }
}

/// The newest kept slip, for the まど tab's card: read again whenever the
/// slips change, also while the card draws nothing.
@MainActor
final class OmikujiSlipShelfModel: ObservableObject {
    static let shared = OmikujiSlipShelfModel()
    @Published private(set) var newest: OmikujiSlipID?
    private var observer: NSObjectProtocol?

    private init() {
        newest = OmikujiInlet.newestSlip()
        observer = NotificationCenter.default.addObserver(
            forName: .omikujiSlipsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        // 1/2, once per launch: kept files readable while the iPhone is
        // locked, and slips that are not the sheet's own size taken away.
        Task.detached(priority: .utility) {
            guard OmikujiInlet.isEnabled, let store = OmikujiSlipStore.shared else { return }
            store.keepReadableWhileLocked()
            if store.removeOtherShapes() {
                await MainActor.run { OmikujiSlipChange.announce() }
            }
        }
    }

    func reload() {
        let current = OmikujiInlet.newestSlip()
        if current != newest { newest = current }
    }
}

/// 1/2: 猫みくじ in the まど tab, set out as a window's wide card
/// (`OfficialWindowEntryCard`, 16:10, the name over the picture). Drawn only
/// while a slip is kept. It is not counted as a window, has no 「新着」 mark
/// and no membership rule.
@MainActor
struct OmikujiWindowCard: View {
    @ObservedObject private var shelf = OmikujiSlipShelfModel.shared
    @State private var cover: UIImage?

    init() {}

    var body: some View {
        if let newest = shelf.newest {
            // 1/2: its own heading, like the kinds of window above it. Without
            // one the card sat under 「受け取り中」, and it is not a window received.
            VStack(alignment: .leading, spacing: 10) {
                Label("猫みくじ", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .accessibilityIdentifier("window-list-omikuji-heading")
                NavigationLink {
                    OmikujiSlipListPage()
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        Color(uiColor: .secondarySystemGroupedBackground)
                            .aspectRatio(16 / 10, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .overlay {
                                if let cover {
                                    Image(uiImage: cover)
                                        .resizable()
                                        .scaledToFill()
                                }
                            }
                            .clipped()
                            .overlay(alignment: .bottom) {
                                LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 96)
                            }
                        Text("猫みくじ")
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                            .padding(14)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("window-list-omikuji")
                .task(id: newest) {
                    guard let store = OmikujiSlipStore.shared else { return }
                    cover = await OmikujiSlipShelf.cover(for: newest, in: store)
                }
            }
        }
    }
}

/// The slip, alone on the screen. 1/2: when the slip could not be received
/// it says so, with 「もう一度」 and 「閉じる」 (it closed without a word). With
/// nothing to show at all (the way in off, no slip kept) it still closes.
@MainActor
struct OmikujiSlipScreen: View {
    let link: OmikujiLink
    let close: () -> Void
    @State private var slip: OmikujiReceivedSlip?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(.systemBackground).ignoresSafeArea()
            if let slip {
                OmikujiSlipPage(slip: slip, topPadding: 56, removed: close)
            } else if failed {
                VStack(spacing: 20) {
                    Text("うまくいきませんでした。もう一度お試しください。")
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("omikuji-slip-failed")
                    VStack(spacing: 10) {
                        Button {
                            failed = false
                            attempt += 1
                        } label: {
                            Text("もう一度")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .accessibilityIdentifier("omikuji-slip-retry")
                        Button(action: close) {
                            Text("閉じる")
                        }
                        .buttonStyle(GuideSecondaryButtonStyle())
                        .accessibilityIdentifier("omikuji-slip-failed-close")
                    }
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            WidgetPhotoCloseButton(close: close)
                .padding(.trailing, 8)
        }
        .task(id: attempt) {
            switch await OmikujiSlipReceiver.receive(link) {
            case let .slip(received): slip = received
            case .failed: failed = true
            case .nothing: close()
            }
        }
    }
}

/// 1/1: the slip and its two buttons: 「ホーム画面に置く」 (this slip becomes
/// the newest, which is the one a Widget showing 猫みくじ draws; then the
/// same guide as an official window's, naming 猫みくじ in 「表示する写真」) and
/// 「共有」 (the iOS share sheet with the slip as a picture; the app itself
/// asks for no access to the photo library here).
/// 1/2: 「…」 at the top removes this one slip, after asking.
@MainActor
struct OmikujiSlipPage: View {
    let slip: OmikujiReceivedSlip
    var topPadding: CGFloat = 12
    /// Called after this slip was removed: the screen it is on closes.
    let removed: () -> Void
    @State private var showsWidgetGuide = false
    @State private var confirmsRemoval = false
    @State private var removalFailed = false

    var body: some View {
        Image(uiImage: slip.image)
            .resizable()
            .scaledToFit()
            .padding(.horizontal, 20)
            .padding(.top, topPadding)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("猫みくじ")
            .accessibilityIdentifier("omikuji-slip-image")
            .overlay(alignment: .topLeading) {
                Menu {
                    Button(role: .destructive) { confirmsRemoval = true } label: {
                        Label("この札を消す", systemImage: "trash")
                    }
                    .accessibilityIdentifier("omikuji-slip-remove")
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
                .accessibilityLabel("その他")
                .accessibilityIdentifier("omikuji-slip-more")
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button {
                        OmikujiSlipReceiver.showOnWidget(slip.id)
                        showsWidgetGuide = true
                    } label: {
                        Text("ホーム画面に置く")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("omikuji-slip-place-widget")

                    ShareLink(item: Image(uiImage: slip.image),
                              preview: SharePreview(NSLocalizedString("猫みくじ", comment: ""),
                                                    image: Image(uiImage: slip.image))) {
                        Text("共有")
                    }
                    .buttonStyle(GuideSecondaryButtonStyle())
                    .accessibilityIdentifier("omikuji-slip-share")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color(.systemBackground))
            }
            .sheet(isPresented: $showsWidgetGuide) {
                OfficialWindowWidgetGuide(displayName: NSLocalizedString("猫みくじ", comment: ""))
            }
            .confirmationDialog("この札を消す", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    // 1/2: the screen closes only when the slip is gone.
                    if OmikujiSlipRemoval.remove(slip.id) {
                        removed()
                    } else {
                        removalFailed = true
                    }
                }
                .accessibilityIdentifier("omikuji-slip-remove-confirm")
                Button("キャンセル", role: .cancel) {}
            }
            .alert("消せませんでした。もう一度お試しください。", isPresented: $removalFailed) {
                Button("閉じる", role: .cancel) {}
            }
    }
}

/// 1/1: the kept slips, newest first. One tap opens a slip. 1/2: opened from
/// the まど tab's 「猫みくじ」 card (it was a row in 設定).
/// 1/2: the opened slip is the list's own state, not a row's link: when the
/// rows change under it (「この札を消す」 takes its row away, 「ホーム画面に置く」
/// moves it to the front) the slip's screen stays, and after a removal it
/// goes back once, to this list.
@MainActor
struct OmikujiSlipListPage: View {
    @State private var ids: [OmikujiSlipID] = []
    @State private var opened: OmikujiSlipID?

    private func reload() {
        ids = OmikujiInlet.isEnabled ? (OmikujiSlipStore.shared?.ids() ?? []) : []
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                    Button {
                        opened = id
                    } label: {
                        OmikujiSlipThumbnail(id: id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("猫みくじ")
                    .accessibilityValue(OmikujiSlipShelf.position(index, of: ids.count))
                    .accessibilityIdentifier("omikuji-slip-list-item")
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .omikujiSlipsDidChange)) { _ in reload() }
        .navigationDestination(item: $opened) { id in
            OmikujiKeptSlipPage(id: id)
        }
        .navigationTitle("猫みくじ")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("omikuji-slip-list")
    }
}

@MainActor
private struct OmikujiSlipThumbnail: View {
    let id: OmikujiSlipID
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: NekoRadius.photo, style: .continuous)
                .fill(Color(.secondarySystemBackground))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 176)
        .contentShape(Rectangle())
        .task {
            guard image == nil, let store = OmikujiSlipStore.shared else { return }
            image = await OmikujiSlipShelf.thumbnail(for: id, in: store)
        }
    }
}

/// One kept slip, pushed from the list: the system 「戻る」 is its way back.
@MainActor
private struct OmikujiKeptSlipPage: View {
    let id: OmikujiSlipID
    @Environment(\.dismiss) private var dismiss
    @State private var slip: OmikujiReceivedSlip?

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if let slip {
                OmikujiSlipPage(slip: slip, removed: { dismiss() })
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard slip == nil else { return }
            guard let kept = OmikujiSlipReceiver.kept(id) else {
                dismiss()
                return
            }
            slip = kept
        }
    }
}
