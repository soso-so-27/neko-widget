import SwiftUI
import UniformTypeIdentifiers

private struct CatProfileTransferDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              data.count <= CatProfileTransfer.maximumBytes else {
            throw CatProfileTransferError.invalidFile
        }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct CatProfileTransferView: View {
    let actions: CatProfilesViewActions
    let hasProfiles: Bool
    @State private var document: CatProfileTransferDocument?
    @State private var showsExporter = false
    @State private var showsImporter = false
    @State private var preview: CatProfileImportPreview?
    @State private var isImporting = false
    @State private var notice: String?
    @State private var pendingNotice: String?
    @State private var selectedPhotos: [UUID: String] = [:]
    @State private var visibleCandidates: Set<String> = []

    var body: some View {
        Form {
            Section {
                Text("猫の名前・日付と、どの写真がどの子かを別のiPhoneへ引き継げます（写真そのものは含みません）。")
            }
            Section("このiPhoneから") {
                Button("引き継ぎファイルを保存") {
                    do {
                        document = CatProfileTransferDocument(data: try actions.exportProfileDates())
                        showsExporter = true
                    } catch { show(error) }
                }
                .disabled(!hasProfiles)
                .accessibilityIdentifier("cat-profile-transfer-export")
            }
            Section("このiPhoneへ") {
                Button("引き継ぎファイルを読み込む") { showsImporter = true }
                    .accessibilityIdentifier("cat-profile-transfer-import")
            }
        }
        .navigationTitle("プロフィールの引き継ぎ")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $showsExporter, document: document,
                      contentType: .json, defaultFilename: NSLocalizedString("ねこのプロフィール", comment: "")) { result in
            document = nil
            switch result {
            case .success: notice = NSLocalizedString("引き継ぎファイルを保存しました。", comment: "")
            case let .failure(error): show(error)
            }
        }
        .onChange(of: showsExporter) { _, showing in
            if !showing { document = nil }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: CatProfileTransfer.maximumBytes + 1) ?? Data()
                selectedPhotos = [:]
                visibleCandidates = []
                preview = try actions.previewProfileImport(data)
            } catch { show(error) }
        }
        .sheet(item: $preview, onDismiss: {
            notice = pendingNotice
            pendingNotice = nil
        }) { item in
            NavigationStack {
                List {
                    Section {
                        if !item.plan.added.isEmpty {
                            Text("この内容をこのiPhoneに登録します。")
                        } else if item.plan.leftOut.isEmpty {
                            Text("名前と日付はもう入っています。")
                        }
                        // 11/14: a file with more than 10 cats brings the first 10.
                        if item.wasLimited { LimitNote(AppLimitCopy.catProfilesImported) }
                    }
                    // 11/21: only the cats this file adds (a cat already here
                    // is not changed, one over the limit does not come).
                    ForEach(item.plan.added) { profile in
                        Section(profile.name) {
                            Text(dateText(NSLocalizedString("誕生日", comment: ""), profile.dates.birthday, approximate: profile.dates.birthdayIsApproximate))
                            Text(dateText(NSLocalizedString("迎えた日", comment: ""), profile.dates.adoptionDay, approximate: profile.dates.adoptionDayIsApproximate))
                            if let kind = profile.primaryKind {
                                Text(String(format: NSLocalizedString("成長アルバムで使う日：%@", comment: ""), "\(kind == .birthday ? NSLocalizedString("誕生日", comment: "") : NSLocalizedString("迎えた日", comment: ""))"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !(item.transfer.photos ?? []).isEmpty {
                        Section("引き継ぐ写真を選ぶ") {
                            Text("同じ写真か見比べて選んでください。")
                            Text(String(format: NSLocalizedString("%@枚を選択／%@枚", comment: ""), "\(selectedPhotos.count)", "\((item.transfer.photos ?? []).count)"))
                        }
                        ForEach(item.transfer.photos ?? []) { photo in
                            transferPhotoSection(photo, candidates: item.photoCandidates[photo.id] ?? [],
                                                 profiles: item.transfer.profiles)
                        }
                    }
                    Section {
                        if !item.isUnchanged || !selectedPhotos.isEmpty {
                            Button("この内容を引き継ぐ") {
                                guard !isImporting else { return }
                                isImporting = true
                                var confirmed = item
                                confirmed.selectedPhotoIdentifiers = selectedPhotos
                                Task { @MainActor in
                                    switch await actions.importProfileDates(confirmed) {
                                    case let .success(changed):
                                        pendingNotice = Self.resultNotice(changed: changed, addsCats: !item.plan.added.isEmpty,
                                                                          choosesPhotos: !confirmed.selectedPhotoIdentifiers.isEmpty)
                                            + (item.wasLimited ? AppLimitCopy.catProfilesImported : "")
                                    case let .failure(error):
                                        pendingNotice = (error is NekoWidgetError
                                            ? AppViewModel.userFacingMessage(for: error)
                                            : (error as? LocalizedError)?.errorDescription)
                                            ?? NSLocalizedString("引き継ぎを完了できませんでした。ファイルを選び直してください。", comment: "")
                                    }
                                    isImporting = false
                                    preview = nil
                                }
                            }
                            .disabled(isImporting)
                            .accessibilityIdentifier("cat-profile-transfer-apply")
                        }
                        if isImporting { ProgressView("引き継いでいます") }
                    }
                }
                .navigationTitle("引き継ぐ内容")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(item.isUnchanged ? NSLocalizedString("閉じる", comment: "") : NSLocalizedString("キャンセル", comment: "")) { preview = nil }
                            .disabled(isImporting)
                    }
                }
                .interactiveDismissDisabled(isImporting)
            }
        }
        .alert("プロフィールの引き継ぎ", isPresented: Binding(
            get: { notice != nil }, set: { if !$0 { notice = nil } }
        )) {
            Button("閉じる", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }

    /// 11/21: says only what this import changed (it said 「名前と日付」
    /// when only photos came in).
    static func resultNotice(changed: Bool, addsCats: Bool, choosesPhotos: Bool) -> String {
        guard changed else { return NSLocalizedString("今の内容と同じだったので、変わったところはありません。", comment: "") }
        switch (addsCats, choosesPhotos) {
        case (true, true): return NSLocalizedString("猫の名前と日付、選んだ写真がどの子かを引き継ぎました。", comment: "")
        case (true, false): return NSLocalizedString("猫の名前と日付を引き継ぎました。", comment: "")
        default: return NSLocalizedString("選んだ写真がどの子かを引き継ぎました。", comment: "")
        }
    }

    private func dateText(_ title: String, _ date: CatLifeDate?, approximate: Bool) -> String {
        guard let date else { return "\(title)：\(ToolEmptyValue.unset)" }
        return String(format: NSLocalizedString("%@：%@年%@月%@日%@", comment: ""), "\(title)", "\(date.year)", "\(date.month)", "\(date.day)", "\(approximate ? NSLocalizedString("ごろ", comment: "") : "")")
    }

    private func transferPhotoSection(_ photo: CatProfileTransfer.Photo,
                                      candidates: [CatProfileTransferCandidate],
                                      profiles: [CatProfileTransfer.Entry]) -> some View {
        Section {
            Text(photo.metadata.creationDate.formatted(date: .abbreviated, time: .shortened))
            if candidates.isEmpty {
                Text("同じ写真が見つかりません。写真へのアクセスを確かめて、もう一度ファイルを読み込んでください。")
                    .foregroundStyle(.secondary)
            } else {
                if candidates.count > 1 { Text("候補が複数あります。") }
                ForEach(Array(candidates.enumerated()), id: \.element.id) { indexed in
                    let candidate = indexed.element
                    let number = indexed.offset + 1
                    NavigationLink(String(format: NSLocalizedString("候補%@の写真を大きく見る", comment: ""), "\(number)")) {
                        PhotoAssetImageView(localIdentifier: candidate.localIdentifier,
                            targetPixelSize: CGSize(width: 1600, height: 1600),
                            showsFullImage: true, allowsZoom: true, networkAccessAllowed: false)
                            .navigationTitle("候補の写真")
                    }
                    Button {
                        if selectedPhotos[photo.id] == candidate.localIdentifier {
                            selectedPhotos.removeValue(forKey: photo.id)
                        } else {
                            // A duplicate metadata row cannot claim the same local photo twice.
                            selectedPhotos = selectedPhotos.filter { $0.value != candidate.localIdentifier }
                            selectedPhotos[photo.id] = candidate.localIdentifier
                        }
                    } label: {
                        HStack {
                            PhotoAssetImageView(localIdentifier: candidate.localIdentifier,
                                targetPixelSize: CGSize(width: 360, height: 360), targetAspectRatio: 1,
                                networkAccessAllowed: false, onLoadResult: { loaded in
                                    if loaded { visibleCandidates.insert(candidate.localIdentifier) }
                                    else { visibleCandidates.remove(candidate.localIdentifier) }
                                })
                                .frame(width: 80, height: 80)
                            Label(selectedPhotos[photo.id] == candidate.localIdentifier ? NSLocalizedString("選択済み", comment: "") : NSLocalizedString("この写真を選ぶ", comment: ""),
                                  systemImage: selectedPhotos[photo.id] == candidate.localIdentifier ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    .disabled(isImporting || !visibleCandidates.contains(candidate.localIdentifier))
                    .accessibilityLabel(String(format: NSLocalizedString("候補%@を選ぶ", comment: ""), "\(number)"))
                    .accessibilityValue(selectedPhotos[photo.id] == candidate.localIdentifier ? NSLocalizedString("選択済み", comment: "") : NSLocalizedString("未選択", comment: ""))
                    .accessibilityAddTraits(selectedPhotos[photo.id] == candidate.localIdentifier ? .isSelected : [])
                    .accessibilityIdentifier("cat-profile-transfer-photo-\(photo.id.uuidString)-candidate-\(number)")
                }
            }
        } header: {
            Text(profiles.filter { photo.profileIDs.contains($0.id) }.map(\.name).joined(separator: NSLocalizedString("・", comment: "")))
        }
    }

    private func show(_ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled else { return }
        notice = (error as? CatProfileTransferError)?.errorDescription
            ?? NSLocalizedString("ファイルを開くか保存できませんでした。もう一度お試しください。", comment: "")
    }
}
