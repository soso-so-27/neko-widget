import Photos
import SwiftUI

enum PhotoAccessGuidance {
    case undecided, denied, restricted

    init(_ status: PHAuthorizationStatus) {
        switch status {
        case .denied: self = .denied
        case .restricted: self = .restricted
        default: self = .undecided
        }
    }

    var title: String {
        switch self {
        case .undecided: NSLocalizedString("猫の写真は、ここから探せます", comment: "")
        case .denied: NSLocalizedString("写真へのアクセスがオフです", comment: "")
        case .restricted: NSLocalizedString("写真へのアクセスが制限されています", comment: "")
        }
    }

    var message: String {
        switch self {
        case .undecided: OnboardingPresentationCopy.purposeBody
        case .denied: NSLocalizedString("設定で許可すると、猫の写真を探せます。", comment: "")
        case .restricted: NSLocalizedString("スクリーンタイムや、このiPhoneの管理設定を確認してください。", comment: "")
        }
    }

    var action: String? {
        switch self {
        case .undecided: OnboardingPresentationCopy.permissionAction
        case .denied: NSLocalizedString("設定を開く", comment: "")
        case .restricted: nil
        }
    }
}

struct PhotoPermissionView: View {
    let status: PHAuthorizationStatus
    let openSettings: () -> Void

    var body: some View {
        // 11/14: as it was when it fits; at the largest text sizes it scrolls
        // instead of running off the screen.
        ViewThatFits(in: .vertical) {
            page
            ScrollView { page }
        }
        .background(Color(.systemBackground))
    }

    private var page: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: status == .restricted ? "lock.fill" : "photo.on.rectangle.angled")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(guidance.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text(guidance.message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            if let action = guidance.action {
                Button(action: openSettings) {
                    Text(action)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("photo-permission-primary")
            }

            Spacer()
        }
        .padding(28)
    }

    private var guidance: PhotoAccessGuidance { PhotoAccessGuidance(status) }
}

struct LimitedAccessBanner: View {
    let chooseMorePhotos: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "photo.badge.checkmark")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("選んだ写真だけを探しています")
                .font(.subheadline.weight(.semibold))

            Spacer(minLength: 4)

            Button("写真を追加で選ぶ", action: chooseMorePhotos)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.1), in: NekoRadius.shape(NekoRadius.card))
        .accessibilityElement(children: .combine)
    }
}
