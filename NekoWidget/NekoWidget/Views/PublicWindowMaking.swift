import CoreImage
import ImageIO
import PhotosUI
import Security
import SwiftUI
import UIKit
import WidgetKit

/// 12/29 (みんなに公開するまど): making a window that anybody with its link can
/// receive, and posting photos to it. The person makes it in the app, alone;
/// nothing is handed to us and nothing is set up by us.
enum PublicWindowMaking {
    /// 12/30: the service is deployed, so builds that know where it is
    /// offer this. Test runs still ask for it by argument, so the screens
    /// that do not expect it stay as they were.
    static var isOn: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--public-window-making")
        #else
        return OfficialWindowConfiguration.feedURL != nil
        #endif
    }

    static let nameLimit = 30
    static let subtitleLimit = 60
    static let captionLimit = 100
    static let placeLimit = 200

    /// 12/30: the link to the public place the maker runs (a shop's page,
    /// an Instagram account). We look at it once before the window can
    /// post. A bare address gets https in front; nothing else is changed.
    static func place(_ text: String) -> String? {
        var address = trimmed(text)
        if !address.contains("://") { address = "https://" + address }
        guard address.utf8.count <= placeLimit, !address.contains(where: \.isWhitespace),
              let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil,
              let host = parts.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return address
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Up to three lines, as the service takes them.
    static func isCaption(_ text: String) -> Bool {
        !text.isEmpty && text.count <= captionLimit && text.filter { $0 == "\n" }.count <= 2
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0.value != 10 }
    }

    /// A photo as it leaves this iPhone: at most 2048 pixels a side, and
    /// with every attached record (place, device, time) taken out.
    static func prepared(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return try? MomentCanonicalPreviewBuilder.build(image: UIImage(cgImage: image)).jpeg
    }
}

/// 12/29 (3/3): how a window reaches people. The link is the window's page,
/// and the QR code is that same link, for a counter or a printed card.
enum PublicWindowShare {
    static func url(for windowID: String) -> URL? {
        PublicWindowRegistry.isMadeByPerson(windowID) ? OfficialWindowRoute.pageURL(windowID: windowID) : nil
    }

    /// Black on white, whole modules only, so it scans when printed small.
    static func qr(_ url: URL, side: CGFloat = 720) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(url.absoluteString.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage, code.extent.width > 0 else { return nil }
        let scale = max(1, (side / code.extent.width).rounded(.down))
        let scaled = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// The key that lets its maker post to a window. It is kept in the Keychain
/// and travels with iCloud Keychain, so a new iPhone can still post to the
/// window; the service keeps only a digest of it.
enum PublicWindowOwnerStore {
    private static let service = "jp.nekowidget.public-window.owner.v1"

    private static func item(_ windowID: String?) -> [String: Any] {
        var attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                         kSecAttrService as String: service,
                                         kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
        if let windowID { attributes[kSecAttrAccount as String] = windowID }
        return attributes
    }

    static func key(for windowID: String) -> String? {
        guard PublicWindowRegistry.isMadeByPerson(windowID) else { return nil }
        var query = item(windowID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data,
              let key = String(data: data, encoding: .utf8), key.utf8.count == 43 else { return nil }
        return key
    }

    static func isOwner(_ windowID: String) -> Bool { key(for: windowID) != nil }

    static func save(_ key: String, for windowID: String) throws {
        guard PublicWindowRegistry.isMadeByPerson(windowID), key.utf8.count == 43 else {
            throw PublicWindowMakerError.refused
        }
        var query = item(windowID)
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = Data(key.utf8)
        query[kSecAttrSynchronizable as String] = true
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw PublicWindowMakerError.refused }
        markListed(windowID)
    }

    /// 12/31: the maker closed the window. Its key goes from this iPhone and,
    /// through iCloud Keychain, from the maker's other ones, so a new window
    /// can be made. A key that is already gone is not a failure.
    static func remove(_ windowID: String) throws {
        guard PublicWindowRegistry.isMadeByPerson(windowID) else { throw PublicWindowMakerError.refused }
        let status = SecItemDelete(item(windowID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PublicWindowMakerError.refused }
    }

    /// Windows this iPhone has already put in its list once. A key that
    /// arrives for any other window came from the maker's earlier iPhone.
    private static let listedKey = "publicWindow.ownedListed.v1"

    static func markListed(_ windowID: String) {
        var listed = UserDefaults.standard.stringArray(forKey: listedKey) ?? []
        guard !listed.contains(windowID) else { return }
        listed.append(windowID)
        UserDefaults.standard.set(listed, forKey: listedKey)
    }

    static func arrivedWindowIDs() -> [String] {
        let listed = Set(UserDefaults.standard.stringArray(forKey: listedKey) ?? [])
        return ownedWindowIDs().filter { !listed.contains($0) }
    }

    static func ownedWindowIDs() -> [String] {
        var query = item(nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let rows = items as? [[String: Any]] else { return [] }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
            .filter { PublicWindowRegistry.isMadeByPerson($0) }.sorted()
    }
}

/// 12/30: on the iPhone that made a window (it holds the window's key), the
/// window is the maker's own: what they post is not an arrival, and the
/// maker is not one of the people who receive it.
enum PublicWindowOwnership {
    static func ownedIDs() -> Set<String> {
        PublicWindowMaking.isOn ? Set(PublicWindowOwnerStore.ownedWindowIDs()) : []
    }

    /// Only windows people made can be owned; build-owned windows and
    /// windows received from somebody else count arrivals as before.
    static func countsArrivals(_ windowID: String, owned: Set<String>) -> Bool {
        !(PublicWindowRegistry.isMadeByPerson(windowID) && owned.contains(windowID))
    }

    /// The service's number, without this iPhone while the service still
    /// counts it (it was counted before 12/30, until its leave is sent).
    static func receiversShown(_ count: Int, thisIPhoneIsCounted: Bool) -> Int {
        max(0, count - (thisIPhoneIsCounted ? 1 : 0))
    }
}

enum PublicWindowMakerError: Error {
    case notConfigured, tryTomorrow, dailyLimit, paused, pending, refused, unreachable

    static func text(_ error: Error) -> String {
        switch error as? PublicWindowMakerError {
        case .tryTomorrow?:
            return NSLocalizedString("きょうは、新しいまどを作れる数に達しました。あした、もう一度お試しください。", comment: "")
        case .dailyLimit?:
            return NSLocalizedString("きょう出せるのは3枚までです。あした、また出せます。", comment: "")
        case .paused?:
            return NSLocalizedString("このまどは、いま止まっています。", comment: "")
        case .pending?:
            return NSLocalizedString("申し込みを確認しています。確認が済むと、写真を出せるようになります。", comment: "")
        case .unreachable?:
            return NSLocalizedString("つながりませんでした。電波のよいところで、もう一度お試しください。", comment: "")
        default:
            return NSLocalizedString("うまくいきませんでした。時間をおいて、もう一度お試しください。", comment: "")
        }
    }
}

private final class PublicWindowNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // The service is on the origin this build names. Follow nothing else.
        completionHandler(nil)
    }
}

/// What the maker's iPhone asks of the service, on the configured origin only.
enum PublicWindowMakerClient {
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    private static func endpoint(_ parts: [String]) -> URL? {
        guard var url = OfficialWindowConfiguration.feedURL?.deletingLastPathComponent() else { return nil }
        for part in ["v1", "windows"] + parts { url.appendPathComponent(part) }
        return url
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: PublicWindowNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let answer: (Data, URLResponse)
        do {
            answer = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PublicWindowMakerError.unreachable
        }
        guard let http = answer.1 as? HTTPURLResponse, http.url == request.url else {
            throw PublicWindowMakerError.refused
        }
        return (answer.0, http.statusCode)
    }

    private static func call(_ url: URL, _ method: String, key: String? = nil) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        if let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }

    /// Applies for the window and keeps its key on this iPhone. The name,
    /// the line and the link to the maker's public place are all that is sent.
    static func create(name: String, subtitle: String, place: String) async throws -> ReceivedPublicWindow {
        guard let url = endpoint([]) else { throw PublicWindowMakerError.notConfigured }
        var request = call(url, "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["name": name, "subtitle": subtitle, "link": place])
        let (data, status) = try await send(request)
        if status == 429 { throw PublicWindowMakerError.tryTomorrow }
        struct Made: Decodable {
            let windowID: String
            let ownerKey: String
        }
        guard status == 201, let made = try? JSONDecoder().decode(Made.self, from: data),
              let window = ReceivedPublicWindow(id: made.windowID, name: name, subtitle: subtitle) else {
            throw PublicWindowMakerError.refused
        }
        try PublicWindowOwnerStore.save(made.ownerKey, for: made.windowID)
        return window
    }

    static func post(_ jpeg: Data, to windowID: String, catName: String, caption: String?) async throws {
        guard let key = PublicWindowOwnerStore.key(for: windowID),
              let url = endpoint([windowID, "photos"]) else { throw PublicWindowMakerError.notConfigured }
        var meta = ["catName": catName]
        if let caption { meta["caption"] = caption }
        guard let json = String(data: try JSONEncoder().encode(meta), encoding: .utf8),
              let header = json.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw PublicWindowMakerError.refused
        }
        var request = call(url, "POST", key: key)
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(header, forHTTPHeaderField: "X-Photo-Meta")
        request.httpBody = jpeg
        let (data, status) = try await send(request)
        struct Refusal: Decodable { let error: String }
        switch status {
        case 201: return
        case 429: throw PublicWindowMakerError.dailyLimit
        case 409:
            let code = (try? JSONDecoder().decode(Refusal.self, from: data))?.error
            throw code == "window_pending" ? PublicWindowMakerError.pending : PublicWindowMakerError.paused
        default: throw PublicWindowMakerError.refused
        }
    }

    static func withdraw(_ photoID: String, from windowID: String) async throws {
        guard let key = PublicWindowOwnerStore.key(for: windowID), OfficialWindowCatalog.isIdentifier(photoID),
              let url = endpoint([windowID, "photos", photoID]) else { throw PublicWindowMakerError.notConfigured }
        let (_, status) = try await send(call(url, "DELETE", key: key))
        // 404: already taken back.
        guard status == 200 || status == 404 else { throw PublicWindowMakerError.refused }
    }

    /// 12/31: the maker closes the window for good: the service deletes its
    /// photos and stops serving it, and this iPhone lets go of its key.
    /// The key is kept unless the service says the window is closed, so a
    /// window is never left open with nobody able to post to or close it.
    static func close(_ windowID: String) async throws {
        guard let key = PublicWindowOwnerStore.key(for: windowID), let url = endpoint([windowID]),
              let catalog = OfficialWindowConfiguration.publicEndpoint(windowID, baseFeedURL: OfficialWindowConfiguration.feedURL)
        else { throw PublicWindowMakerError.notConfigured }
        let (_, status) = try await send(call(url, "DELETE", key: key))
        if status == 404 {
            // Already closed (an earlier answer was lost, or it was closed on
            // another iPhone)? Only if the window itself no longer answers.
            let card = catalog.deletingLastPathComponent().appendingPathComponent("window.json")
            guard try await send(call(card, "GET")).1 == 404 else { throw PublicWindowMakerError.refused }
        } else if status != 200 {
            throw PublicWindowMakerError.refused
        }
        try PublicWindowOwnerStore.remove(windowID)
    }

    /// How many iPhones receive the window (a number only; nobody is
    /// named), and whether its application is still being looked at.
    /// On a new iPhone the keys arrive through iCloud Keychain, but the list
    /// of windows does not. This puts each such window back in the list, once;
    /// after that the maker can take it out of the list like anyone else.
    static func restoreArrived() async -> Bool {
        var restored = false
        for windowID in PublicWindowOwnerStore.arrivedWindowIDs() {
            guard let catalog = OfficialWindowConfiguration.publicEndpoint(windowID, baseFeedURL: OfficialWindowConfiguration.feedURL)
            else { continue }
            let url = catalog.deletingLastPathComponent().appendingPathComponent("window.json")
            struct Card: Decodable {
                let windowID: String
                let name: String
                let subtitle: String
            }
            guard let answer = try? await send(call(url, "GET")) else { continue }
            if answer.1 == 404 {
                // The window is gone; there is nothing to bring back.
                PublicWindowOwnerStore.markListed(windowID)
                continue
            }
            guard answer.1 == 200, let card = try? JSONDecoder().decode(Card.self, from: answer.0), card.windowID == windowID,
                  let window = ReceivedPublicWindow(id: windowID, name: card.name, subtitle: card.subtitle) else { continue }
            let definition = PublicWindowRegistry.definition(window, baseFeedURL: OfficialWindowConfiguration.feedURL)
            guard (try? OfficialWindowStore.forWindow(definition).setSubscribed(true)) != nil else { continue }
            PublicWindowOwnerStore.markListed(windowID)
            restored = true
        }
        return restored
    }

    static func state(of windowID: String) async -> (receivers: Int, pending: Bool)? {
        guard let catalog = OfficialWindowConfiguration.publicEndpoint(windowID, baseFeedURL: OfficialWindowConfiguration.feedURL)
        else { return nil }
        let url = catalog.deletingLastPathComponent().appendingPathComponent("window.json")
        struct Card: Decodable {
            let receivers: Int
            let pending: Bool?
        }
        guard let answer = try? await send(call(url, "GET")), answer.1 == 200,
              let card = try? JSONDecoder().decode(Card.self, from: answer.0), card.receivers >= 0 else { return nil }
        return (card.receivers, card.pending ?? false)
    }
}

/// 「みんなに公開するまどを作る」: a name, one line and a link to the maker's
/// public place. That is an application; the window posts once we have looked.
struct PublicWindowCreateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var subtitle = ""
    @State private var place = ""
    @State private var isMaking = false
    @State private var message: String?
    @State private var chosePublic = false
    /// 1/2: the まど tab's ＋ opens the two kinds and goes on to the family
    /// screen itself; without this the choice only relabelled the ＋.
    var onFamily: (() -> Void)? = nil

    private var canMake: Bool {
        !isMaking && ReceivedPublicWindow.isLine(PublicWindowMaking.trimmed(name), limit: PublicWindowMaking.nameLimit)
            && ReceivedPublicWindow.isLine(PublicWindowMaking.trimmed(subtitle), limit: PublicWindowMaking.subtitleLimit)
            && PublicWindowMaking.place(place) != nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if chosePublic { form } else { kinds }
            }
            .navigationTitle(chosePublic ? LocalizedStringKey("みんなに公開するまど") : LocalizedStringKey("まどを作る"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
        }
    }

    /// 12/29: the two kinds side by side before anything is made, so a
    /// family does not open its photos to everyone by mistake.
    private var kinds: some View {
        Form {
            Section {
                Button {
                    dismiss()
                    if let onFamily { onFamily() } else { GroupWindowOpenInbox.shared.showCreateFromShare() }
                } label: {
                    kind("家族や友だちと", "招待した人だけが見られます。", "person.2")
                }
                .accessibilityIdentifier("public-window-kind-family")
                Button { chosePublic = true } label: {
                    kind("みんなに公開", "リンクを知っている人なら誰でも受け取れます。写真を出せるのは、作った人だけです。", "globe")
                }
                .accessibilityIdentifier("public-window-kind-public")
            } header: {
                Text("どちらのまどを作りますか？")
            } footer: {
                Text("家族や家の中が写った写真は、「家族や友だちと」のまどに出してください。")
            }
        }
    }

    private func kind(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var form: some View {
        Form {
            Section {
                TextField("まどの名前", text: $name)
                    .accessibilityIdentifier("public-window-create-name")
                TextField("ひとこと", text: $subtitle)
                    .accessibilityIdentifier("public-window-create-subtitle")
            } footer: {
                Text("名前は30文字まで、ひとことは60文字までです。")
            }
            Section {
                TextField("公開している場所のリンク", text: $place)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("public-window-create-place")
            } footer: {
                Text("お店のページや Instagram など、あなたが公開している場所のリンクを1つ入れてください。確認が済むと、写真を出せるようになります。")
            }
            Section {
                Text("このまどは、リンクを知っている人なら誰でも受け取れます。家族だけで見たいときは、家族のまどを作ってください。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("public-window-create-message")
                }
            }
            Section {
                Button { make() } label: {
                    Text("申し込む").frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(!canMake)
                .accessibilityIdentifier("public-window-create-confirm")
            } footer: {
                // 12/31: the same agreement as making a family window (1.2):
                // said before the press, with the standards one tap away.
                GroupWindowStandardsAgreement(action: NSLocalizedString("申し込む", comment: ""))
            }
        }
    }

    private func make() {
        isMaking = true
        message = nil
        let newName = PublicWindowMaking.trimmed(name), newLine = PublicWindowMaking.trimmed(subtitle)
        guard let newPlace = PublicWindowMaking.place(place) else {
            isMaking = false
            return
        }
        Task {
            do {
                let window = try await PublicWindowMakerClient.create(name: newName, subtitle: newLine, place: newPlace)
                let definition = PublicWindowRegistry.definition(window, baseFeedURL: OfficialWindowConfiguration.feedURL)
                // The maker sees the window as everyone else does.
                try OfficialWindowStore.forWindow(definition).setSubscribed(true)
                WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget")
                NotificationCenter.default.post(name: .officialWindowPresentationDidChange, object: nil)
                dismiss()
            } catch {
                message = PublicWindowMakerError.text(error)
            }
            isMaking = false
        }
    }
}

/// On the window's own screen, for the iPhone that made it: how many people
/// receive it, 「写真を出す」, and taking a photo back.
struct PublicWindowMakerPanel: View {
    let windowID: String
    let photos: [OfficialCatPhoto]
    let changed: () -> Void
    @State private var isOwner = false
    @State private var receivers: Int?
    @State private var isPending = false
    @State private var showsPost = false
    @State private var showsQR = false
    @State private var withdrawing: OfficialCatPhoto?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isOwner {
                Text("あなたが作ったまどです").font(.subheadline.weight(.semibold))
                if isPending {
                    // 12/30: applied, not yet looked at. Nothing to post to or share yet.
                    Text("申し込みを確認しています。確認が済むと、写真を出せるようになります。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("public-window-pending")
                } else {
                if let receivers {
                    Text(String(format: NSLocalizedString("受け取っている人：%lld人", comment: ""), receivers))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("public-window-receivers")
                }
                Button { showsPost = true } label: {
                    Label("写真を出す", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("public-window-post")
                if let url = PublicWindowShare.url(for: windowID) {
                    ShareLink(item: url) {
                        Label("このまどのリンクを送る", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("public-window-share-link")
                    Button { showsQR = true } label: {
                        Label("QR コードを見せる", systemImage: "qrcode").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("public-window-share-qr")
                }
                if !photos.isEmpty {
                    Menu {
                        ForEach(photos) { photo in
                            Button(photo.catName + " " + photo.publishedAt.formatted(date: .abbreviated, time: .shortened),
                                   role: .destructive) { withdrawing = photo }
                        }
                    } label: {
                        Label("出した写真を取り消す", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("public-window-withdraw")
                }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .task(id: photos.count) {
            isOwner = PublicWindowOwnerStore.isOwner(windowID)
            guard isOwner else { return }
            if let state = await PublicWindowMakerClient.state(of: windowID) {
                receivers = PublicWindowOwnership.receiversShown(
                    state.receivers, thisIPhoneIsCounted: PublicWindowAttendance.isCounted(windowID))
                isPending = state.pending
            }
        }
        .sheet(isPresented: $showsPost) {
            PublicWindowPostView(windowID: windowID) {
                showsPost = false
                changed()
            }
        }
        .sheet(isPresented: $showsQR) {
            if let url = PublicWindowShare.url(for: windowID) { PublicWindowQRView(url: url) }
        }
        .confirmationDialog("この写真を取り消しますか？",
                            isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }),
                            titleVisibility: .visible) {
            Button("写真を取り消す", role: .destructive) {
                if let photo = withdrawing { withdraw(photo) }
            }
        } message: {
            Text("受け取っている人のまどからも、順に消えます。")
        }
    }

    private func withdraw(_ photo: OfficialCatPhoto) {
        message = nil
        Task {
            do {
                try await PublicWindowMakerClient.withdraw(photo.id, from: windowID)
                changed()
            } catch {
                message = PublicWindowMakerError.text(error)
            }
        }
    }
}

/// 「QR コードを見せる」: held up to another phone, or sent as an image to print.
struct PublicWindowQRView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var code: UIImage?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let code {
                    Image(uiImage: code).interpolation(.none).resizable().scaledToFit()
                        .padding(16)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: 320)
                        .accessibilityLabel("QR コード")
                        .accessibilityIdentifier("public-window-qr-image")
                    Text("iPhone のカメラで読み取ると、このまどを開けます。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    ShareLink(item: Image(uiImage: code),
                              preview: SharePreview(NSLocalizedString("このまどの QR コード", comment: ""),
                                                    image: Image(uiImage: code))) {
                        Label("QR コードを画像で送る", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("public-window-qr-share")
                } else {
                    ProgressView()
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("このまどの QR コード")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .task { code = PublicWindowShare.qr(url) }
        }
    }
}

/// 1/2: on the まど list, over the card of a window this iPhone made: how many
/// people receive it, and 「写真を出す」 without opening the window first. Both
/// wait for the server's answer, so a window still being looked at shows neither.
struct PublicWindowOwnCardActions: View {
    let windowID: String
    let windowName: String
    let changed: () -> Void
    @State private var receivers: Int?
    @State private var canPost = false
    @State private var showsPost = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let receivers {
                Label(String(format: NSLocalizedString("%lld人", comment: ""), receivers), systemImage: "person.2.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(format: NSLocalizedString("受け取っている人：%lld人", comment: ""), receivers))
                    .accessibilityIdentifier("own-public-card-receivers")
                    .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            if canPost {
                Button { showsPost = true } label: {
                    Label("写真を出す", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                        .overlay { Capsule().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75) }
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(windowName + "、" + NSLocalizedString("写真を出す", comment: ""))
                .accessibilityIdentifier("own-public-card-post")
            }
        }
        .task(id: windowID) { await read() }
        .sheet(isPresented: $showsPost) {
            PublicWindowPostView(windowID: windowID) {
                showsPost = false
                changed()
                Task { await read() }
            }
        }
    }

    private func read() async {
        guard let state = await PublicWindowMakerClient.state(of: windowID) else { return }
        canPost = !state.pending
        receivers = state.pending ? nil : PublicWindowOwnership.receiversShown(
            state.receivers, thisIPhoneIsCounted: PublicWindowAttendance.isCounted(windowID))
    }
}

/// 「写真を出す」: one photo, the cat's name, and a line if the maker wants one.
struct PublicWindowPostView: View {
    let windowID: String
    let posted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var jpeg: Data?
    @State private var catName = ""
    @State private var caption = ""
    @State private var isWorking = false
    @State private var message: String?

    private var canPost: Bool {
        let line = PublicWindowMaking.trimmed(caption)
        return jpeg != nil && !isWorking
            && ReceivedPublicWindow.isLine(PublicWindowMaking.trimmed(catName), limit: PublicWindowMaking.nameLimit)
            && (line.isEmpty || PublicWindowMaking.isCaption(line))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotosPicker(selection: $item, matching: .images) {
                        Label(jpeg == nil ? NSLocalizedString("写真を選ぶ", comment: "")
                              : NSLocalizedString("別の写真を選ぶ", comment: ""), systemImage: "photo")
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("public-window-post-pick")
                    if let jpeg, let image = UIImage(data: jpeg) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                    }
                }
                Section {
                    TextField("猫の名前", text: $catName)
                        .accessibilityIdentifier("public-window-post-cat")
                    TextField("ひとこと（なくてもよい）", text: $caption, axis: .vertical).lineLimit(1...3)
                        .accessibilityIdentifier("public-window-post-caption")
                }
                Section {
                    Text("出した写真は、このまどを受け取っている人みんなに届きます。位置などの付帯データは外して送ります。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("public-window-post-message")
                    }
                }
                Section {
                    Button { post() } label: {
                        Text("出す").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(!canPost)
                    .accessibilityIdentifier("public-window-post-confirm")
                }
            }
            .navigationTitle("写真を出す")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
            .onChange(of: item) { _, picked in
                Task { await prepare(picked) }
            }
        }
    }

    private func prepare(_ picked: PhotosPickerItem?) async {
        jpeg = nil
        message = nil
        guard let picked else { return }
        isWorking = true
        defer { isWorking = false }
        guard let data = try? await picked.loadTransferable(type: Data.self) else {
            message = NSLocalizedString("この写真は読み込めませんでした。別の写真を選んでください。", comment: "")
            return
        }
        let prepared = await Task.detached(priority: .userInitiated) { PublicWindowMaking.prepared(data) }.value
        guard let prepared else {
            message = NSLocalizedString("この写真は読み込めませんでした。別の写真を選んでください。", comment: "")
            return
        }
        // The same check a family window makes before a photo leaves.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try prepared.write(to: file, options: [.atomic, .completeFileProtection])
            try await MomentModerationService().requireSafeImage(at: file)
        } catch MomentSharingError.sensitiveContent {
            message = NSLocalizedString("センシティブな内容が含まれている可能性があります。別の写真を選んでください。", comment: "")
            return
        } catch {
            message = NSLocalizedString("写真を確かめられませんでした。少し待ってから、もう一度お試しください。", comment: "")
            return
        }
        guard picked == item else { return }
        jpeg = prepared
    }

    private func post() {
        guard let jpeg else { return }
        isWorking = true
        message = nil
        let name = PublicWindowMaking.trimmed(catName), line = PublicWindowMaking.trimmed(caption)
        Task {
            do {
                try await PublicWindowMakerClient.post(jpeg, to: windowID, catName: name, caption: line.isEmpty ? nil : line)
                posted()
            } catch {
                message = PublicWindowMakerError.text(error)
            }
            isWorking = false
        }
    }
}
