import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct WebRecordRequest: Identifiable {
    let id = UUID()
    let file: URL?
}

struct WebRecordButton: View {
    @State private var isOpen = false
    var body: some View {
        Button { isOpen = true } label: {
            Label("Webで作った記録", systemImage: "doc.text")
                .font(.subheadline).frame(minHeight: 44)
        }
        .accessibilityIdentifier("cat-web-records")
        .sheet(isPresented: $isOpen) { WebRecordsView(request: nil) }
    }
}

@MainActor
struct WebRecordsView: View {
    let request: WebRecordRequest?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toolProfileActions) private var actions
    @Environment(\.toolProfilesPresentation) private var profiles
    @State private var listing = WebRecordLibrary.Listing()
    @State private var record: WebCatRecord?
    @State private var pending = false
    @State private var loading = false
    @State private var selecting = false
    @State private var copying = false
    @State private var removing = false
    @State private var addingProfile = false
    @State private var addedProfile = false
    @State private var notice = ""
    @State private var didStart = false
    private let library = WebRecordLibrary.shared

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView() }
                if !notice.isEmpty { Text(verbatim: notice).accessibilityIdentifier("web-record-notice") }
                if let record { details(record) } else if !loading { entries }
            }
            .navigationTitle(pending ? Text("保存する内容") : Text("Webで作った記録"))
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
            .fileImporter(isPresented: $selecting,
                allowedContentTypes: [UTType(exportedAs: "jp.nekowidget.web-record", conformingTo: .json)]) { result in
                switch result {
                case .success(let url): receive(url)
                case .failure: notice = NSLocalizedString("引き継ぎファイルを開けませんでした。", comment: "")
                }
            }
            .confirmationDialog("この記録をこのiPhoneから削除しますか？", isPresented: $removing, titleVisibility: .visible) {
                Button("削除", role: .destructive) { if let record { remove(record) } }
                Button("キャンセル", role: .cancel) {}
            }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            if let url = request?.file { receive(url) }
            else { showList() }
        }
    }

    @ViewBuilder private var entries: some View {
        Section {
            Button { selecting = true } label: {
                Label("引き継ぎファイルを開く", systemImage: "folder")
            }.accessibilityIdentifier("web-record-import")
        } footer: {
            Text("Webの仕上がりで「この子の記録に残す」を選び、保存したファイルを開きます。")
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
        if pending {
            Section {
                Button("このiPhoneに保存") { save(item) }
                    .disabled(loading).accessibilityIdentifier("web-record-save")
            } footer: {
                Text("この記録は家族の手帳や自動保存には入りません。元のファイルは残ります。")
            }
        } else {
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
    }

    private func showList() {
        record = nil
        pending = false
        notice = ""
        loading = true
        addedProfile = false
        Task {
            do { listing = try await library.list() }
            catch { listing = .init(); notice = NSLocalizedString("記録を読み込めませんでした。", comment: "") }
            loading = false
        }
    }

    private func receive(_ url: URL) {
        guard !loading else { return }
        loading = true
        notice = ""
        Task {
            defer { loading = false }
            do {
                let incoming = try await Task.detached(priority: .userInitiated) { try WebCatRecord.read(url) }.value
                record = incoming
                pending = true
            } catch { notice = NSLocalizedString("引き継ぎファイルを開けませんでした。", comment: "") }
        }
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

    private func save(_ item: WebCatRecord) {
        guard pending, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                try await library.add(item)
                pending = false
                notice = NSLocalizedString("「この子」の「Webで作った記録」に保存しました。", comment: "")
            } catch WebCatRecord.Problem.duplicate {
                notice = NSLocalizedString("同じ番号の記録があるため、上書きしませんでした。一覧から確認できます。", comment: "")
            } catch {
                notice = NSLocalizedString("保存できませんでした。元のファイルは残っています。", comment: "")
            }
        }
    }

    private func remove(_ item: WebCatRecord) {
        guard !pending, !loading else { return }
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
