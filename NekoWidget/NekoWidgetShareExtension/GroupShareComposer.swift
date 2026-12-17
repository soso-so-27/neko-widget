#if !NEKO_HOST_APP || (DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator))
import SwiftUI
#if os(iOS)
import UIKit
import ImageIO
#endif

/// UI receives verified destinations and canonical JPEGs, never credentials.
protocol GroupShareServing: Sendable {
    func destinations() async throws -> [GroupWindow]
    func send(jpeg: Data, caption: String?, windowID: String, operationID: UUID) async throws
}

@MainActor
final class GroupShareComposerModel: ObservableObject {
    @Published private(set) var windows: [GroupWindow] = []
    @Published private(set) var selected: GroupWindow?
    @Published private(set) var upgradeRequired = false
    @Published private(set) var loading = true
    @Published private(set) var sending = false
    @Published private(set) var delivered = false
    @Published private(set) var message: String?
    @Published var caption = ""
    let jpeg: Data
    private let service: any GroupShareServing
    private let requestedWindowID: String?
    private var choseInitialWindow = false
    private let onEmpty: () -> Void
    // Retained across a retry so an uncertain response cannot duplicate a photo.
    private var operationID = UUID()
    private var attemptedCaption: String?
    private var attemptedWindowID: String?
    /// An earlier try of this operation may have reached the relay.
    private var resultUnknown = false
    static let loadFailureMessage = NSLocalizedString("まどを読み込めませんでした。ねこのまどを開いて、もう一度お試しください。", comment: "")

    init(jpeg: Data, service: any GroupShareServing, requestedWindowID: String? = nil, onEmpty: @escaping () -> Void = {}) {
        self.requestedWindowID = requestedWindowID
        self.jpeg = jpeg
        self.service = service
        self.onEmpty = onEmpty
    }

    static func canDeliver(_ window: GroupWindow) -> Bool {
        GroupDeliverySuggestions.canDeliver(window)
    }

    func load() async {
        loading = true
        message = nil
        do {
            let values = try await service.destinations()
            try Task.checkCancellation()
            windows = values.filter { $0.state != .closed }
            if !choseInitialWindow {
                selected = GroupDeliverySuggestions.initialWindow(in: windows, requested: requestedWindowID,
                                                                 previous: GroupDeliverySuggestions.lastWindowID)
                choseInitialWindow = true
            }
            if windows.isEmpty { onEmpty() }
        } catch is CancellationError {
            return
        } catch {
            message = Self.loadFailureMessage
        }
        upgradeRequired = ClientUpgradeRequirement.shared.isRequired
        loading = false
    }

    func select(_ window: GroupWindow) {
        guard !sending, attemptedWindowID == nil, Self.canDeliver(window),
              windows.contains(where: { $0.id == window.id }) else { return }
        selected = window
        message = nil
    }

    func back() {
        guard !sending, attemptedWindowID == nil else { return }
        selected = nil
        message = nil
    }

    var canEdit: Bool { !sending && attemptedWindowID == nil }
    /// The list itself could not be read (no window chosen yet).
    var listFailed: Bool { !loading && selected == nil && message != nil }
    var captionError: String? { GroupPhotoCaption.validationMessage(for: caption) }

    func send() async {
        guard let selected, !sending, !delivered, Self.canDeliver(selected), captionError == nil else { return }
        sending = true
        message = nil
        do {
            let normalized = try GroupPhotoCaption.normalized(caption)
            if attemptedWindowID == nil {
                attemptedWindowID = selected.id
                attemptedCaption = normalized
            }
            guard attemptedWindowID == selected.id, attemptedCaption == normalized else {
                throw GroupClientError.idempotencyConflict
            }
            try await service.send(jpeg: jpeg, caption: normalized, windowID: selected.id, operationID: operationID)
            GroupDeliverySuggestions.rememberDelivery(to: selected.id, at: Date())
            GroupDeliverySuggestions.donate(selected)
            delivered = true
        } catch {
            if error as? GroupClientError == .notMember || error is GroupSubscriptionError {
                GroupDeliverySuggestions.remove(selected.id)
            }
            message = Self.message(for: error)
            // 11/21m: a clear refusal (the window, the photo or today's limit)
            // means nothing was delivered: another window can be chosen, or
            // the person goes back. An unknown result keeps the same window,
            // caption and operation, so a retry can never send it twice.
            if Self.isRefusal(error), !resultUnknown {
                attemptedWindowID = nil
                attemptedCaption = nil
                operationID = UUID()
            } else if !Self.isRefusal(error) {
                resultUnknown = true
            }
        }
        upgradeRequired = ClientUpgradeRequirement.shared.isRequired
        sending = false
    }

    /// The relay or this iPhone refused before anything was delivered.
    static func isRefusal(_ error: Error) -> Bool {
        switch error {
        case is ClientUpgradeRequiredError: return true
        case MomentSharingError.invalidPayload, MomentSharingError.payloadTooLarge,
             MomentSharingError.sensitiveContent, MomentSharingError.moderationUnavailable: return true
        case GroupSubscriptionError.windowPaused, GroupSubscriptionError.ownerPlusRequired: return true
        case GroupClientError.notMember, GroupClientError.authenticationRequired,
             GroupClientError.staleEpoch, GroupClientError.rotationPending, GroupClientError.dailyLimit: return true
        default: return false
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case is ClientUpgradeRequiredError: return ClientUpgradeRequirement.message
        case MomentSharingError.invalidPayload, MomentSharingError.payloadTooLarge:
            return NSLocalizedString("この写真は読み込めませんでした。別の写真を選んでください。", comment: "")
        case GroupSubscriptionError.windowPaused, GroupSubscriptionError.ownerPlusRequired:
            return NSLocalizedString("このまどは止まっています。アプリでまどを確かめてください。", comment: "")
        case GroupClientError.notMember, GroupClientError.authenticationRequired,
             GroupClientError.staleEpoch, GroupClientError.rotationPending:
            return NSLocalizedString("このまどには届けられません。アプリでまどを確かめてください。", comment: "")
        case GroupClientError.dailyLimit:
            // 11/14: the same words as the app (GroupWindowPresentation).
            return GroupQuotaClock.notice("写真の送信上限に達しました。")
        case MomentSharingError.sensitiveContent:
            return NSLocalizedString("センシティブな内容が含まれている可能性があります。別の写真を選んでください。", comment: "")
        case MomentSharingError.moderationUnavailable:
            return NSLocalizedString("写真を確かめられませんでした。少し待ってから、もう一度お試しください。", comment: "")
        case GroupClientError.offline:
            // 11/22 (1122n): the same words as the app for no connection. The
            // same operation is kept, so trying again never sends it twice.
            return NSLocalizedString("接続できません。電波のあるところで、もう一度お試しください。", comment: "")
        default:
            return NSLocalizedString("届けられたか確認できませんでした。少し待ってから、もう一度お試しください。", comment: "")
        }
    }
}

#if os(iOS)
struct GroupShareComposer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: GroupShareComposerModel
    let cancel: () -> Void
    let finish: () -> Void

    var body: some View {
        Group {
            if model.upgradeRequired { ClientUpgradeRequiredView() }
            else { composer }
        }
        .task { await model.load() }
        // 11/21m: a list that could not be read (the iPhone was locked, the
        // app had not handed it over yet) is read again when the share sheet
        // comes back to the front, not only after 「もう一度試す」.
        .onReceive(NotificationCenter.default.publisher(for: .NSExtensionHostDidBecomeActive)) { _ in
            if model.listFailed { Task { await model.load() } }
        }
    }

    private var composer: some View {
        NavigationStack {
            Group {
                if model.delivered {
                    Label("届けました", systemImage: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("届けました")
                        .accessibilityIdentifier("group-share-delivered")
                        .task {
                            announce(NSLocalizedString("届けました", comment: ""))
                            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                            finish()
                        }
                } else if model.loading {
                    ProgressView("読み込んでいます")
                } else if let selected = model.selected {
                    Form {
                        Button { model.back() } label: {
                            HStack {
                                Text(selected.name).font(.headline)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(.primary)
                        .disabled(!model.canEdit)
                        .accessibilityIdentifier("group-share-destination")
                        if let image = UIImage(data: model.jpeg) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .opacity(model.sending ? 0.5 : 1)
                                .accessibilityLabel("選んだ写真")
                        }
                        TextField("ひとこと", text: $model.caption, axis: .vertical)
                            .lineLimit(1...3).disabled(!model.canEdit)
                            .foregroundStyle(model.canEdit ? Color.primary : Color.secondary)
                            .accessibilityIdentifier("group-share-caption")
                        // Who sees it, right at the field, as in the app (11/9).
                        Text(GroupPhotoCaption.visibilityFooter)
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("group-share-caption-footer")
                        if let error = model.captionError { Text(error).foregroundStyle(.secondary) }
                        if let message = model.message {
                            Text(message).foregroundStyle(.primary)
                                .accessibilityIdentifier("group-share-failure")
                                .onAppear { announce(message) }
                        }
                        if model.sending {
                            HStack {
                                if reduceMotion {
                                    Image(systemName: "hourglass").accessibilityHidden(true)
                                } else {
                                    ProgressView().accessibilityHidden(true)
                                }
                                Text("届けています")
                            }
                            .font(.headline)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("group-share-sending")
                            .onAppear { announce(NSLocalizedString("届けています", comment: "")) }
                        } else {
                            Button("届ける") { Task { await model.send() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.captionError != nil)
                                .accessibilityIdentifier("group-share-send")
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("戻る") { model.back() }.disabled(!model.canEdit)
                        }
                    }
                } else if let message = model.message {
                    VStack(spacing: 16) {
                        Text(message)
                        Button("もう一度試す") { Task { await model.load() } }
                    }.padding()
                } else if model.windows.isEmpty {
                    Text("まどがまだありません。ねこのまどを開いて、まどを作ってください。")
                        .accessibilityIdentifier("group-share-empty").padding()
                } else {
                    List(model.windows) { window in
                        Button { model.select(window) } label: {
                            HStack(spacing: 12) {
                                thumbnail(window.id)
                                Text(window.name).foregroundStyle(.primary)
                                Spacer()
                                if !GroupShareComposerModel.canDeliver(window) {
                                    Text("止まっています").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(!GroupShareComposerModel.canDeliver(window))
                        .opacity(GroupShareComposerModel.canDeliver(window) ? 1 : 0.45)
                        .accessibilityIdentifier("group-share-window-\(window.id)")
                    }
                }
            }
            .navigationTitle("まどに届ける")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("キャンセル", action: cancel).disabled(model.sending || model.delivered)
                }
            }
        }
    }

    private func announce(_ text: String) {
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: text)
        }
    }

    @ViewBuilder private func thumbnail(_ windowID: String) -> some View {
        if let entry = GroupWidgetCache.entry(windowID: windowID),
           let url = GroupWidgetCache.imageURL(for: entry),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 156
           ] as CFDictionary) {
            Image(uiImage: UIImage(cgImage: thumbnail)).resizable().scaledToFill()
                .frame(width: 52, height: 52).clipped().cornerRadius(8)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "photo").frame(width: 52, height: 52)
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}
#endif

#if NEKO_HOST_APP && DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
/// The real share view and its initial-selection logic, hosted on a disposable simulator.
struct GroupShareComposerCapture: View {
    private actor FixtureService: GroupShareServing {
        private var firstAttempt = true
        private var waiting: CheckedContinuation<Void, Never>?
        private var interrupted = false

        func interrupt() {
            interrupted = true
            waiting?.resume()
            waiting = nil
        }

        func destinations() async throws -> [GroupWindow] {
            try await GroupWindowScreenFixture.shared.windows()
        }

        func send(jpeg: Data, caption: String?, windowID: String, operationID: UUID) async throws {
            if CommandLine.arguments.contains("--capture-share-retry") {
                if !firstAttempt { return }
                firstAttempt = false
                if !interrupted {
                    await withCheckedContinuation { waiting = $0 }
                }
            }
            throw GroupClientError.offline
        }
    }

    @StateObject private var model: GroupShareComposerModel
    @State private var service: FixtureService

    init() {
        if CommandLine.arguments.contains("--two-windows") {
            GroupDeliverySuggestions.rememberDelivery(to: "fixture-friends", at: .now)
        } else {
            GroupDeliverySuggestions.left("fixture-window")
            GroupDeliverySuggestions.left("fixture-friends")
        }
        let jpeg = AppStoreScreenshotFixture.image(for: "app-store-screenshot-fixture-7")?.jpegData(compressionQuality: 0.9)
        let service = FixtureService()
        _service = State(initialValue: service)
        _model = StateObject(wrappedValue: GroupShareComposerModel(jpeg: jpeg ?? Data(), service: service))
    }

    var body: some View {
        GroupShareComposer(model: model, cancel: {}, finish: {})
            // Only the capture host has this gesture. XCTest releases the pending
            // fixture response once it has observed and photographed the real view.
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                guard model.sending else { return }
                Task { await service.interrupt() }
            })
    }
}
#endif
#endif
