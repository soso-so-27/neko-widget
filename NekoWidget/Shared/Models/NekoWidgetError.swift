import Foundation

enum NekoWidgetError: LocalizedError, Sendable {
    case appGroupUnavailable(String)
    case photoAccessDenied
    case albumCreationFailed
    case noCatPhotos
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            // 11/22 (1122n): people never see setup words. The group's
            // identifier stays in the case value for logs and tests.
            return NSLocalizedString("うまくいきませんでした。アプリを開き直してください。", comment: "")
        case .photoAccessDenied:
            return NSLocalizedString("写真へのアクセスが許可されていません。", comment: "")
        case .albumCreationFailed:
            return NSLocalizedString("アルバムを作れませんでした。", comment: "")
        case .noCatPhotos:
            return NSLocalizedString("表示できる猫の写真がまだありません。", comment: "")
        case .exportFailed:
            return NSLocalizedString("データを書き出せませんでした。", comment: "")
        }
    }
}
