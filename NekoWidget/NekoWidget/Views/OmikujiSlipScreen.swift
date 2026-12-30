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

@MainActor
enum OmikujiSlipReceiver {
    /// The picture to show for this link, or nil when there is none: the way
    /// in is off, the slip could not be fetched, or no slip is kept yet.
    static func receive(_ link: OmikujiLink) async -> UIImage? {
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
        guard let data = try? Data(contentsOf: store.imageURL(for: shown)) else { return nil }
        return UIImage(data: data)
    }
}

/// The slip, alone on the screen. When there is nothing to show it closes
/// itself without a message.
@MainActor
struct OmikujiSlipScreen: View {
    let link: OmikujiLink
    let close: () -> Void
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(.systemBackground).ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(.horizontal, 20)
                    .padding(.vertical, 56)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("猫おみくじ")
                    .accessibilityIdentifier("omikuji-slip-image")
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
            image = received
        }
    }
}
