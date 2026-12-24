import Foundation

struct ClientUpgradeRequiredError: LocalizedError, Sendable {
    var errorDescription: String? { ClientUpgradeRequirement.message }
}

/// A verified response from an existing HTTPS transport stops further service
/// requests for this process. Never clears identity, pending work, or local data.
final class ClientUpgradeRequirement: @unchecked Sendable {
    static let shared = ClientUpgradeRequirement()
    static let message = NSLocalizedString("App Storeでアプリを最新にしてください。", comment: "")
    static let notification = Notification.Name("NekoClientUpgradeRequired")
    private let lock = NSLock()
    private var required = false

    var isRequired: Bool { lock.withLock { required } }

    func checkAllowed() throws {
        if isRequired { throw ClientUpgradeRequiredError() }
    }

    static func requiresUpgrade(status: Int, data: Data) -> Bool {
        struct Body: Decodable {
            struct Detail: Decodable { let code: String }
            let error: Detail
        }
        guard status == 426, data.count <= 16_384,
              let body = try? JSONDecoder().decode(Body.self, from: data) else { return false }
        return body.error.code == "CLIENT_UPGRADE_REQUIRED"
    }

    func checkResponse(status: Int, data: Data) throws {
        guard Self.requiresUpgrade(status: status, data: data) else { return }
        let changed = lock.withLock {
            if required { return false }
            required = true
            return true
        }
        if changed { NotificationCenter.default.post(name: Self.notification, object: nil) }
        throw ClientUpgradeRequiredError()
    }

    static var buildHeader: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !value.isEmpty, value.count <= 9, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return value
    }
}

/// The signed App Store submission build is prepared for the page at release.
enum AppStoreListing {
    static let isPagePublished = Bundle.main.object(forInfoDictionaryKey: "AppStorePagePublished") as? String == "YES"
    static var pageURL: URL? { pageURL(isPublished: isPagePublished) }

    static func pageURL(isPublished: Bool, region: String? = Locale.current.region?.identifier) -> URL? {
        guard isPublished else { return nil }
        return URL(string: region == "JP" ? "https://apps.apple.com/jp/app/id6801962436" : "https://apps.apple.com/app/id6801962436")
    }

    /// 12/25: the store page's own review form, for 設定's row. Apple's page
    /// asks; the app adds no words and gives nothing in return.
    static var reviewURL: URL? { reviewURL(isPublished: isPagePublished) }

    static func reviewURL(isPublished: Bool, region: String? = Locale.current.region?.identifier) -> URL? {
        guard let page = pageURL(isPublished: isPublished, region: region) else { return nil }
        return URL(string: page.absoluteString + "?action=write-review")
    }
    static let recommendMessage = NSLocalizedString("うちの猫の写真が、ホーム画面に。ねこのまど", comment: "")
}

#if os(iOS) && canImport(SwiftUI)
import SwiftUI

struct ClientUpgradeRequiredView: View {
    /// 11/21: in the app the notice closes, so the lost-cat, evacuation and vet
    /// tools and the person's own photos stay reachable; only the server
    /// features keep saying the same sentence where they are entered.
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 24) {
            Text(ClientUpgradeRequirement.message)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("client-upgrade-message")
            if let url = AppStoreListing.pageURL {
                Link("App Store を開く", destination: url)
                    .accessibilityIdentifier("client-upgrade-store")
            }
            if let onClose {
                Button("閉じる", action: onClose)
                    .accessibilityIdentifier("client-upgrade-close")
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}
#endif
