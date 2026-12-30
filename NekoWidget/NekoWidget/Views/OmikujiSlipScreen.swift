import ImageIO
import Photos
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
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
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

/// 12/31: 設定 → 「アカウントとデータを消す」 takes the kept slips off this
/// iPhone too, and the 猫おみくじ Widget goes back to its empty face.
enum OmikujiSlipRemoval {
    @discardableResult
    static func removeAll(from store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Bool {
        guard let store else { return false }
        let removed = store.removeAll()
        WidgetCenter.shared.reloadTimelines(ofKind: OmikujiInlet.widgetKind)
        return removed
    }
}

/// One kept slip, ready to show.
struct OmikujiReceivedSlip {
    let id: OmikujiSlipID
    let image: UIImage
}

@MainActor
enum OmikujiSlipReceiver {
    /// The slip to show for this link, or nil when there is none: the way
    /// in is off, the slip could not be fetched, or no slip is kept yet.
    static func receive(_ link: OmikujiLink) async -> OmikujiReceivedSlip? {
        guard OmikujiInlet.isEnabled, let store = OmikujiSlipStore.shared else { return nil }
        let shown: OmikujiSlipID
        switch link {
        case .latest:
            guard let latest = store.latest else { return nil }
            shown = latest
        case let .slip(id):
            if store.contains(id) {
                store.moveToFront(id)
            } else {
                guard let data = await OmikujiSlipDownload.jpeg(for: id), store.save(id, jpeg: data) else {
                    return nil
                }
            }
            WidgetCenter.shared.reloadTimelines(ofKind: OmikujiInlet.widgetKind)
            shown = id
        }
        return kept(shown, in: store)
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
        WidgetCenter.shared.reloadTimelines(ofKind: OmikujiInlet.widgetKind)
        return true
    }
}

/// 1/1 (「写真に保存」): the kept slip's own JPEG, added to the photo library.
/// Asks for adding only; nothing in the library is read.
enum OmikujiSlipPhotoSave {
    enum Outcome: Equatable { case saved, notAllowed, failed }

    static func save(_ id: OmikujiSlipID, from store: OmikujiSlipStore? = OmikujiSlipStore.shared) async -> Outcome {
        guard let store, let data = try? Data(contentsOf: store.imageURL(for: id)),
              OmikujiSlipImage.isAcceptable(data) else { return .failed }
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard status == .authorized || status == .limited else { return .notAllowed }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = Date()
                request.addResource(with: .photo, data: data, options: nil)
            } completionHandler: { success, _ in
                continuation.resume(returning: success ? .saved : .failed)
            }
        }
    }
}

/// 1/1: where 設定 shows its 「猫おみくじ」 row: only once a slip is kept.
enum OmikujiSlipShelf {
    static func isShown(enabled: Bool = OmikujiInlet.isEnabled,
                        store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> Bool {
        enabled && store?.latest != nil
    }

    /// A small picture for the list, decoded off the main thread.
    static func thumbnail(for id: OmikujiSlipID, in store: OmikujiSlipStore, maximumPixelSize: Int = 600) async -> UIImage? {
        let url = store.imageURL(for: id)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize] as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}

/// The slip, alone on the screen. When there is nothing to show it closes
/// itself without a message.
@MainActor
struct OmikujiSlipScreen: View {
    let link: OmikujiLink
    let close: () -> Void
    @State private var slip: OmikujiReceivedSlip?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(.systemBackground).ignoresSafeArea()
            if let slip {
                OmikujiSlipPage(slip: slip, topPadding: 56)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            WidgetPhotoCloseButton(close: close)
                .padding(.trailing, 8)
        }
        .task {
            guard let received = await OmikujiSlipReceiver.receive(link) else {
                close()
                return
            }
            slip = received
        }
    }
}

/// 1/1: the slip and its two buttons: 「ホーム画面に置く」 (this slip becomes
/// the Widget's, then the app's own guide for placing a Widget) and
/// 「写真に保存」.
@MainActor
struct OmikujiSlipPage: View {
    private enum SaveState { case idle, saving, saved }

    let slip: OmikujiReceivedSlip
    var topPadding: CGFloat = 12
    @State private var showsWidgetGuide = false
    @State private var saveState = SaveState.idle
    @State private var saveFailure: OmikujiSlipPhotoSave.Outcome?

    var body: some View {
        Image(uiImage: slip.image)
            .resizable()
            .scaledToFit()
            .padding(.horizontal, 20)
            .padding(.top, topPadding)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("猫おみくじ")
            .accessibilityIdentifier("omikuji-slip-image")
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

                    Button(action: save) {
                        Text(saveTitle)
                    }
                    .buttonStyle(GuideSecondaryButtonStyle())
                    .disabled(saveState != .idle)
                    .accessibilityIdentifier("omikuji-slip-save-photo")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color(.systemBackground))
            }
            .sheet(isPresented: $showsWidgetGuide) { OmikujiWidgetGuide() }
            .alert("保存できませんでした", isPresented: Binding(
                get: { saveFailure != nil },
                set: { if !$0 { saveFailure = nil } }
            )) {
                if saveFailure == .notAllowed {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                Button("閉じる", role: .cancel) {}
            }
    }

    private var saveTitle: String {
        switch saveState {
        case .idle: NSLocalizedString("写真に保存", comment: "")
        case .saving: NSLocalizedString("保存しています…", comment: "")
        case .saved: NSLocalizedString("保存しました", comment: "")
        }
    }

    private func save() {
        guard saveState == .idle else { return }
        saveState = .saving
        Task { @MainActor in
            let outcome = await OmikujiSlipPhotoSave.save(slip.id)
            if outcome == .saved {
                saveState = .saved
            } else {
                saveState = .idle
                saveFailure = outcome
            }
        }
    }
}

/// 「ウィジェットの置き方」 for the 猫おみくじ Widget: the same guide as
/// everywhere else, whose last step names this Widget.
struct OmikujiWidgetGuide: View {
    static let lastStep = NSLocalizedString("「ねこのまど」を探し、横にめくって「猫おみくじ」を追加", comment: "")
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WidgetPlacementGuideView(onComplete: { dismiss() }, onSkip: { dismiss() },
                                 closeTitle: NSLocalizedString("閉じる", comment: ""),
                                 countsOpening: false, ownWidgetStep: Self.lastStep)
    }
}

/// 1/1 (設定 → 「猫おみくじ」): the kept slips, newest first. One tap opens a slip.
@MainActor
struct OmikujiSlipListPage: View {
    @State private var ids: [OmikujiSlipID] = []

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                ForEach(ids, id: \.self) { id in
                    NavigationLink {
                        OmikujiKeptSlipPage(id: id)
                    } label: {
                        OmikujiSlipThumbnail(id: id)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("猫おみくじ")
                    .accessibilityIdentifier("omikuji-slip-list-item")
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .onAppear { ids = OmikujiInlet.isEnabled ? (OmikujiSlipStore.shared?.ids() ?? []) : [] }
        .navigationTitle("猫おみくじ")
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
                OmikujiSlipPage(slip: slip)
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
