import SwiftUI
import AuthenticationServices
import UIKit

/// Shown only in builds that name the hand-off service, so nothing changes until then.
struct WebRecordButton: View {
    @State private var isOpen = false
    var body: some View {
        if WebHandoffClient.shared != nil {
            Button { isOpen = true } label: {
                Label("Webで作った記録", systemImage: "doc.text")
                    .font(.subheadline).frame(minHeight: 44)
            }
            .accessibilityIdentifier("cat-web-records")
            .sheet(isPresented: $isOpen) { WebRecordsView() }
        }
    }
}

@MainActor
struct WebRecordsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toolProfileActions) private var actions
    @Environment(\.toolProfilesPresentation) private var profiles
    @State private var listing = WebRecordLibrary.Listing()
    @State private var record: WebCatRecord?
    @State private var loading = false
    @State private var copying = false
    @State private var removing = false
    @State private var addingProfile = false
    @State private var addedProfile = false
    @State private var notice = ""
    @State private var didStart = false
    /// The server nonce for the next Apple sign-in. One attempt each.
    @State private var nonce: String?
    @State private var preparing = false
    @State private var discarding = false
    private let library = WebRecordLibrary.shared

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView() }
                if !notice.isEmpty { Text(verbatim: notice).accessibilityIdentifier("web-record-notice") }
                if let record { details(record) } else if !loading { entries }
            }
            .navigationTitle(Text("Webで作った記録"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if record != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("一覧") { showList() }.disabled(loading)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }.disabled(loading)
                }
            }
            .interactiveDismissDisabled(loading)
            .confirmationDialog("この記録をこのiPhoneから削除しますか？", isPresented: $removing, titleVisibility: .visible) {
                Button("削除", role: .destructive) { if let record { remove(record) } }
                Button("キャンセル", role: .cancel) {}
            }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            showList()
            prepare()
        }
    }

    @ViewBuilder private var entries: some View {
        if let handoff = WebHandoffClient.shared {
            Section {
                if let nonce {
                    SignInWithAppleButton(.continue) { request in
                        // No name or email is asked for. The server issued the nonce; the token carries it back unchanged.
                        request.requestedScopes = []
                        request.nonce = nonce
                    } onCompletion: { result in finishSignIn(result, nonce: nonce, with: handoff) }
                        .id(nonce)
                        .frame(height: 48)
                        .signInWithAppleButtonStyle(.black)
                        .accessibilityIdentifier("web-record-receive")
                } else if preparing {
                    ProgressView()
                } else {
                    Text("いまは受け取れません。時間をおいてお試しください。")
                    Button("もう一度試す") { prepare() }
                }
            } header: {
                if discarding { Text("あずけたものを消す") } else { Text("Webで作ったものを受け取る") }
            } footer: {
                VStack(alignment: .leading, spacing: 12) {
                    if discarding {
                        Text("Webで使ったApple Accountでサインインすると、あずけたものを受け取らずにすべて消します。")
                    } else {
                        Text("Webで「アプリに残す」を選んだときと同じApple Accountでサインインします。受け取ったものはこのiPhoneに保存し、サーバーからは消します。")
                    }
                    Button { discarding.toggle() } label: {
                        if discarding { Text("受け取りに戻る") } else { Text("受け取らずに消す") }
                    }
                    .accessibilityIdentifier("web-record-discard-mode")
                }
            }
        }
        if !listing.rows.isEmpty {
            Section("このiPhoneに保存した記録") {
                ForEach(listing.rows) { row in
                    Button { open(row.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.name.isEmpty ? row.kind.title : row.name).font(.headline)
                            Text(verbatim: [row.day, row.kind.title].joined(separator: "　"))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.foregroundStyle(.primary)
                    }
                }
            }
        }
        if listing.hasUnreadable { Text("一部の記録を読み込めませんでした。") }
    }

    @ViewBuilder private func details(_ item: WebCatRecord) -> some View {
        Section {
            if !item.name.isEmpty { Text(verbatim: item.name).font(.title2.bold()) }
            Text(verbatim: item.day).foregroundStyle(.secondary)
            if let jpeg = item.jpeg, let picture = UIImage(data: jpeg) {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 300)
                    .accessibilityLabel("添付した写真")
            }
            ForEach(item.lines, id: \.self) { key in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.kind.label(key)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Text(verbatim: item.fields[key] ?? "").textSelection(.enabled)
                }
            }
        } header: { Text(verbatim: item.kind.title) }
        Section {
            Button("新しい記録として作る") { copying = true }
                .sheet(isPresented: $copying) {
                    WebRecordCopy(source: item) { newItem in
                        record = newItem
                        addedProfile = false
                        notice = NSLocalizedString("元の記録を残して保存しました。", comment: "")
                    }
                }
            ShareLink(item: item.text) { Label("文章を共有", systemImage: "square.and.arrow.up") }
            if let jpeg = item.jpeg, let image = UIImage(data: jpeg) {
                ShareLink(item: Image(uiImage: image), preview: SharePreview(Text("添付した写真"), image: Image(uiImage: image))) {
                    Label("写真を共有", systemImage: "photo")
                }
            }
            if !item.name.isEmpty, !addedProfile, let profiles,
               !profiles.profiles.contains(where: { $0.displayName == item.name }) {
                Button("この名前でプロフィールを作る") { addingProfile = true }
                    .addingCatProfile(isStarted: $addingProfile, presentation: profiles, actions: actions,
                                      initialName: item.name) { _ in
                        addedProfile = true
                        notice = NSLocalizedString("プロフィールを作りました。", comment: "")
                    }
            }
        }.disabled(loading)
        Section {
            Button("この記録を削除", role: .destructive) { removing = true }.disabled(loading)
        }
    }

    private func showList(keeping message: String = "") {
        record = nil
        notice = message
        loading = true
        addedProfile = false
        Task {
            do { listing = try await library.list() }
            catch { listing = .init(); notice = NSLocalizedString("記録を読み込めませんでした。", comment: "") }
            loading = false
        }
    }

    /// Asks the server for the nonce the next sign-in must carry.
    private func prepare() {
        guard let handoff = WebHandoffClient.shared, !preparing else { return }
        preparing = true
        nonce = nil
        Task {
            nonce = try? await handoff.nonce()
            preparing = false
        }
    }

    private func finishSignIn(_ result: Result<ASAuthorization, Error>, nonce used: String, with handoff: WebHandoffClient) {
        guard !loading else { return }
        guard case .success(let authorization) = result,
              let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = apple.identityToken, data.count <= 32_768,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            var cancelled = false
            if case .failure(let error) = result { cancelled = (error as? ASAuthorizationError)?.code == .canceled }
            notice = cancelled ? "" : NSLocalizedString("サインインできませんでした。もう一度お試しください。", comment: "")
            prepare()
            return
        }
        let pass = WebHandoffClient.Pass(token: token, nonce: used)
        let discards = discarding
        loading = true
        notice = ""
        Task {
            let message: String
            do {
                if discards {
                    try await handoff.discard(pass)
                    discarding = false
                    message = NSLocalizedString("あずけたものを消しました。", comment: "")
                } else {
                    let outcome = try await handoff.receive(pass, into: library)
                    message = Self.summary(outcome)
                }
            } catch WebHandoffClient.Problem.signIn {
                message = NSLocalizedString("サインインを確かめられませんでした。もう一度お試しください。", comment: "")
            } catch {
                message = NSLocalizedString("いまは受け取れません。時間をおいてお試しください。", comment: "")
            }
            // Whatever reached this iPhone before a failure is in the list.
            showList(keeping: message)
            prepare()
        }
    }

    private static func summary(_ outcome: WebHandoffClient.Outcome) -> String {
        if outcome.saved > 0, outcome.skipped > 0 {
            return String.localizedStringWithFormat(NSLocalizedString("%lld件を受け取りました。一部は受け取れませんでした。", comment: ""), outcome.saved)
        }
        if outcome.saved > 0 {
            return String.localizedStringWithFormat(NSLocalizedString("%lld件を受け取りました。", comment: ""), outcome.saved)
        }
        if outcome.skipped > 0 {
            return NSLocalizedString("受け取れませんでした。Webでもう一度作ってお試しください。", comment: "")
        }
        return NSLocalizedString("受け取るものはありませんでした。Webで使ったApple Accountと同じか確かめてください。", comment: "")
    }

    private func open(_ id: UUID) {
        notice = ""
        loading = true
        Task {
            defer { loading = false }
            do { record = try await library.load(id) }
            catch { notice = NSLocalizedString("記録を読み込めませんでした。", comment: "") }
        }
    }

    private func remove(_ item: WebCatRecord) {
        guard !loading else { return }
        loading = true
        Task {
            do { try await library.remove(item); showList() }
            catch { loading = false; notice = NSLocalizedString("記録を削除できませんでした。", comment: "") }
        }
    }

}

/// Making a new note never mutates the saved one. Bring the previous details,
/// including the photo, back into an editable form for next time.
private struct WebRecordCopy: View {
    let source: WebCatRecord
    let saved: (WebCatRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String]
    @State private var name: String
    @State private var keepPhoto: Bool
    @State private var busy = false
    @State private var failed = false

    init(source: WebCatRecord, saved: @escaping (WebCatRecord) -> Void) {
        self.source = source
        self.saved = saved
        _values = State(initialValue: source.fields)
        _name = State(initialValue: source.name)
        _keepPhoto = State(initialValue: source.jpeg != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if failed { Text("保存できませんでした。入力内容を確認してください。").foregroundStyle(.red) }
                    TextField("猫の名前", text: $name)
                    if source.jpeg != nil { Toggle("写真を引き継ぐ", isOn: $keepPhoto) }
                }
                ForEach(source.kind.keys, id: \.self) { key in
                    Section {
                        TextField("", text: Binding(get: { values[key] ?? "" },
                                                   set: { values[key] = $0 }), axis: .vertical)
                            .accessibilityLabel(Text(verbatim: source.kind.label(key)))
                            .lineLimit(1...8)
                    } header: { Text(verbatim: source.kind.label(key)) }
                }
            }
            .navigationTitle("新しい記録として作る")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled()
        }
    }

    private func save() {
        guard !busy else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let next = WebCatRecord(format: source.format, version: source.version, id: UUID(),
            kind: source.kind, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            day: formatter.string(from: Date()),
            fields: values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            jpeg: keepPhoto ? source.jpeg : nil)
        busy = true
        Task {
            defer { busy = false }
            do {
                try await WebRecordLibrary.shared.add(next)
                saved(next)
                dismiss()
            } catch { failed = true }
        }
    }
}
