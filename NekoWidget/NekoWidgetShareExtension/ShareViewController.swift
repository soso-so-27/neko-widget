import UIKit
import SwiftUI
import Intents
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private var operation: Task<Void, Never>?
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
#if !(DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator))
        guard !SharingAPIConfiguration.current.isDisabledRelease else {
            extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            return
        }
#endif
        startPreparation()
    }

    private func startPreparation() {
        // 11/21m: a photo still coming from iCloud can be stopped here.
        let loading = UIHostingController(rootView: VStack(spacing: 20) {
            ProgressView("読み込んでいます")
            Button("キャンセル") { [weak self] in self?.cancel() }
        }.padding())
        install(loading)
        operation = Task { await prepare() }
    }
    deinit { operation?.cancel() }

    private func prepare() async {
        do {
            // Never read Photos/provider contents in an off or pairing-only build.
#if !(DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator))
            guard GroupShareConfiguration.current != nil else {
                throw GroupClientError.unavailable
            }
#endif
            let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
                .flatMap { $0.attachments ?? [] }
                .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
            guard providers.count == 1, let provider = providers.first else {
                showError(NSLocalizedString("写真は1枚だけ選んでください。", comment: ""))
                return
            }
            let photo: MomentShareIngressPhoto
            do {
                photo = try await MomentShareIngressService().prepare(from: provider)
            } catch is CancellationError {
                return
            } catch let error as SuspensionSafeFileLock.ActivityError {
                throw error
            } catch {
                // 11/21m: the photo itself could not be read (an iCloud
                // download that failed, an unreadable file): say so, not
                // that a delivery is uncertain. Nothing was sent.
                guard !Task.isCancelled else { return }
                showError(GroupShareComposerModel.message(for: MomentSharingError.invalidPayload))
                return
            }
            try Task.checkCancellation()
#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
            let service: any GroupShareServing = CaptureDestinations()
#else
            let service = try GroupShareService.live()
            try await service.checkPhoto(photo.canonicalJPEG)
#endif
            let model = GroupShareComposerModel(jpeg: photo.canonicalJPEG,
                service: service,
                requestedWindowID: (extensionContext?.intent as? INSendMessageIntent)?.conversationIdentifier, onEmpty: { GroupShareCreateRequest.record() })
            install(UIHostingController(rootView: GroupShareComposer(model: model,
                cancel: { [weak self] in self?.cancel() },
                finish: { [weak self] in self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil) })))
        } catch is CancellationError {
            return
        } catch {
            if ClientUpgradeRequirement.shared.isRequired {
                install(UIHostingController(rootView: ClientUpgradeRequiredView()))
            } else if error is SuspensionSafeFileLock.ActivityError {
                showError(GroupShareComposerModel.loadFailureMessage, allowsRetry: true)
            } else {
                showError(GroupShareComposerModel.message(for: error))
            }
        }
    }

    private func install(_ child: UIViewController) {
        for old in children {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        child.didMove(toParent: self)
    }
    private func showError(_ text: String, allowsRetry: Bool = false) {
        install(UIHostingController(rootView: VStack(spacing: 20) {
            Text(text)
            if allowsRetry {
                Button("もう一度試す") { [weak self] in self?.startPreparation() }
            }
            Button("閉じる") { [weak self] in self?.cancel() }
        }.padding()))
    }
    private func cancel() {
        operation?.cancel()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}

#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
private struct CaptureDestinations: GroupShareServing {
    func destinations() async throws -> [GroupWindow] {
        guard let data = UserDefaults(suiteName: SharedContainer.appGroupIdentifier)?.data(forKey: "capture-only.windows")
        else { throw GroupClientError.unavailable }
        return try JSONDecoder().decode([GroupWindow].self, from: data)
    }
    func send(jpeg: Data, caption: String?, windowID: String, operationID: UUID) async throws {
        guard try await destinations().contains(where: { $0.id == windowID }) else { throw GroupClientError.notMember }
    }
}
#endif
