import Foundation
import SwiftUI

/// Keeps 「この子のこと」 on this iPhone. The live dataset pointer also
/// selects restored records, without rewriting cat-recognition or tool data.
@MainActor
final class CatCareStore: ObservableObject {
    static let shared = CatCareStore()

    @Published private(set) var state: CatCareState?
    @Published private(set) var loadError: String?
    /// Cats in the file this version could not read. While any exist, the
    /// store does not save, so their data is never overwritten.
    @Published private(set) var unreadableCatCount = 0

    private let directoryOverride: URL?
    private var loadedURL: URL?
    private var datasetObserver: NSObjectProtocol?
    private var readableObserver: NSObjectProtocol?
    private var fileURL: URL? {
        if let directoryOverride { return directoryOverride.appendingPathComponent("state.json") }
        #if os(iOS)
        return AppRecordDataset.directory("CatCare").appendingPathComponent("state.json")
        #else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CatCare/state.json")
        #endif
    }

    init(directory: URL? = nil) {
        directoryOverride = directory
        reload()
        #if os(iOS)
        if directory == nil {
            // Queue nil: a queue makes the poster wait for the main thread (11/16).
            datasetObserver = NotificationCenter.default.addObserver(forName: .appRecordDatasetChanged, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.reload() }
            }
            // A read while the iPhone was locked failed (11/18): read again
            // after unlock. A loaded state is left as it is.
            readableObserver = NotificationCenter.default.addObserver(forName: .appRecordsReadableAgain, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.loadError != nil || self.loadedURL != self.fileURL else { return }
                    self.reload()
                }
            }
        }
        #endif
    }

    var canSave: Bool { state != nil && loadError == nil && unreadableCatCount == 0 }

    func reload() {
        guard let fileURL else {
            loadError = NSLocalizedString("「この子のこと」を開けませんでした。アプリを開き直してください。", comment: "")
            return
        }
        loadedURL = fileURL
        #if os(iOS)
        do { try AppRecordDataset.requirePreviouslyPresentManifest("CatCare/state.json", at: fileURL) }
        catch { state = nil; loadError = NSLocalizedString("「この子のこと」を開けませんでした。書いた内容は消えていません。", comment: ""); return }
        #endif
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            state = CatCareState()
            loadError = nil
            unreadableCatCount = 0
            return
        }
        do {
            let result = try CatCareDecoding.decode(AppRecordJSON.read(fileURL))
            state = result.state
            unreadableCatCount = result.unreadableCatCount
            loadError = nil
        } catch {
            state = nil
            loadError = NSLocalizedString("「この子のこと」を開けませんでした。App Storeでアプリを最新にしてください。書いた内容は消えていません。", comment: "")
        }
    }

    /// Applies a change and saves it. Refuses when another writer saved first
    /// (the revision on disk moved) or when part of the file is unreadable.
    /// Told after every save (what it was, what it is now). Test builds use
    /// it to hand changes to the family notebook; nothing else listens.
    var didSave: (@MainActor (CatCareState, CatCareState) -> Void)?
    /// A real shared record must reach its durable local notebook first. On
    /// failure keep the old tool file; the caller's edit remains on screen.
    var willSave: (@MainActor (CatCareState, CatCareState) throws -> Void)?

    @discardableResult
    func update(familyProjection: Bool = false, _ change: (inout CatCareState) -> Void) -> Bool {
        guard loadedURL == fileURL else { reload(); return false }
        guard canSave, var next = state, let fileURL else { return false }
        let previous = next
        let expected = next.mutationRevision
        change(&next)
        guard next != state else { return true }
        do {
            #if os(iOS)
            AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
            try AppRecordDataset.requireWritable(fileURL)
            #endif
            let previousBytes = FileManager.default.fileExists(atPath: fileURL.path) ? try AppRecordJSON.read(fileURL) : nil
            if let previousBytes {
                let onDisk = try CatCareDecoding.decode(previousBytes)
                guard onDisk.state.mutationRevision == expected else {
                    reload()
                    return false
                }
            }
            next.mutationRevision = expected + 1
            next.updatedAt = Date()
            var bytes = try FamilyNotebookRecordOrigin.recording(CatCareDecoding.encode(next), over: previousBytes,
                                                                  tool: "CatCare", family: familyProjection)
            if familyProjection {
                let projected = next
                next.reconnectVaccinationProofs()
                if next != projected {
                    bytes = try FamilyNotebookRecordOrigin.recording(CatCareDecoding.encode(next), over: bytes,
                                                                      tool: "CatCare", family: false)
                }
            }
            try willSave?(previous, next)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
#if os(iOS)
            try AppRecordJSON.write(bytes, to: fileURL,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
#else
            try bytes.write(to: fileURL, options: .atomic)
#endif
            state = next
            #if os(iOS)
            AppRecordDataset.committed(fileURL)
            #endif
            didSave?(previous, next)
            // 11/21: a photo no saved copy names any more (picked again or
            // removed here) leaves this iPhone with the change. Not on the
            // family's writing: what it names can come and go.
            if !familyProjection {
                removePhotoFiles(Self.usedPhotoNames(previous).subtracting(Self.usedPhotoNames(next)))
            }
            return true
        } catch {
            reload()
            return false
        }
    }

    // MARK: - Filling empty fields from the existing tools

    /// Reads what the tools already know and fills only empty fields. Safe to
    /// call every time 「この子のこと」 opens; the result does not change after
    /// the first run unless a tool gained new information.
    func importFromTools() {
        // Read on the main actor; default arguments would be evaluated outside it.
        importFromTools(care: CareHandoffStore.shared.personalPlanForImport, evacuation: EvacuationStore.shared.plan,
                        preparedness: CatPreparednessStore.shared.records)
        adoptToolPhotos()
        if !sweptLeftoverPhotos { sweptLeftoverPhotos = true; removeLeftoverPhotos() }
    }

    /// Once per launch (removeLeftoverPhotos).
    private var sweptLeftoverPhotos = false

    /// 11/9: 見分ける写真 are chosen here only. A photo a tool kept before
    /// (迷子 → 避難 → 預ける, the first that has one) is copied in once, for a
    /// face or body never set here. The tool's file and record stay as they are.
    func adoptToolPhotos() {
        let lost = LostCatDraftStore.shared, evacuation = EvacuationStore.shared, care = CareHandoffStore.shared
        let sources = CatCareToolPhotos.all(
            lost: lost.drafts,
            evacuation: evacuation.loadError == nil ? evacuation.plan : EvacuationPlan(),
            care: care.loadError == nil ? care.plan : CareHandoffPlan())
        adoptToolPhotos(sources) { source, file in
            let url: URL? = switch source.tool {
            case "LostCat": lost.imageURL(file)
            case "Evacuation": evacuation.imageURL(file)
            case "CareHandoff": care.imageURL(file)
            default: nil
            }
            return url.flatMap { try? Data(contentsOf: $0) }
        }
    }

    func adoptToolPhotos(_ sources: [CatCareToolPhotos], data: (CatCareToolPhotos, String) -> Data?) {
        guard canSave, let current = state else { return }
        let adoptions = CatCareIdentifyingPhotos.adoptions(sources, state: current)
        guard !adoptions.isEmpty else { return }
        var copies: [(CatCareIdentifyingPhotos.Adoption, CatCarePhotoRef)] = []
        for adoption in adoptions {
            guard let source = sources.first(where: { $0.tool == adoption.tool
                    && (adoption.role == .face ? $0.face : $0.body) == adoption.file }),
                  let bytes = data(source, adoption.file), !bytes.isEmpty,
                  let ref = savePhoto(bytes, sourceAssetID: nil, origin: .importedFromTool) else { continue }
            copies.append((adoption, ref))
        }
        guard !copies.isEmpty else { return }
        update { state in
            let now = Date()
            for (adoption, ref) in copies { CatCareIdentifyingPhotos.apply(adoption, ref: ref, to: &state, now: now) }
        }
    }

    func importFromTools(
        care: CareHandoffPlan,
        evacuation: EvacuationPlan,
        preparedness: [String: CatPreparednessRecord]
    ) {
        let sources = Self.sources(care: care, evacuation: evacuation, preparedness: preparedness)
        update { state in
            let now = Date()
            // An earlier version copied 預けるとき's medicine note into the allergy.
            for index in state.cats.indices where state.cats[index].allergy?.editedBy == "import:CareHandoff" {
                state.cats[index].allergy = nil
            }
            for household in sources.household { CatCareImport.apply(household, to: &state, now: now) }
            for cat in sources.cats { CatCareImport.apply(cat, to: &state, now: now) }
        }
    }

    /// Adds weights written in photo memos. Each memo adds at most one weight,
    /// ever; a weight the owner deleted here is not brought back.
    /// 11/21: `cleared` are memos read with no weight any more; the weight
    /// such a memo brought, or one whose memo now names another cat, goes
    /// (CatCareMemoWeights.stale), unless it was changed here.
    func importWeights(_ weights: [CatCareMemoWeight], cleared: Set<String> = []) {
        guard let cats = state?.cats else { return }
        let sources = CatCareMemoWeights.sources(weights, cats: cats)
        let stale = CatCareMemoWeights.stale(weights, cleared: cleared, cats: cats)
        guard !sources.isEmpty || !stale.isEmpty else { return }
        update { state in
            let now = Date()
            for item in stale {
                guard let index = state.liveIndex(catID: item.catID) else { continue }
                state.cats[index].weights.markDeleted(item.weightID, at: now, by: "import:PhotoMemo")
            }
            for source in sources { CatCareImport.apply(source, to: &state, now: now) }
        }
    }

    nonisolated static func sources(
        care: CareHandoffPlan,
        evacuation: EvacuationPlan,
        preparedness: [String: CatPreparednessRecord]
    ) -> (cats: [CatCareImportSource], household: [CatCareHouseholdImportSource]) {
        var cats: [CatCareImportSource] = []
        for cat in care.cats {
            // Same cat ID rule as the tools themselves.
            let catID = cat.toolCatID ?? cat.id
            // The free-text medicine note is not copied: it has no right field here.
            // The tool keeps showing it until 「この子のこと」 has medicines or an allergy.
            cats.append(CatCareImportSource(
                tool: "CareHandoff", catID: catID, profileID: cat.profileID.flatMap(UUID.init(uuidString:)),
                name: cat.name,
                water: cat.water, litter: cat.toilet, temperament: cat.handling,
                meals: cat.meals.map { (time: $0.time, food: $0.food, amount: $0.amount) }
            ))
        }
        for cat in evacuation.cats {
            let catID = cat.toolCatID ?? cat.id
            cats.append(CatCareImportSource(
                tool: "Evacuation", catID: catID, profileID: cat.profileID.flatMap(UUID.init(uuidString:)),
                name: cat.name, marks: cat.features,
                conditions: cat.medicalStatus == .recorded ? cat.medicalDetails : nil,
                temperament: cat.handling
            ))
        }
        // 迷子のとき is not read: its old records are superseded by the flyer
        // drafts, and its advice is for people who find the cat, not care.
        _ = preparedness
        let household = [
            CatCareHouseholdImportSource(
                tool: "CareHandoff", ownerContact: care.contact, backupContact: care.backupContact,
                vet: care.veterinarian.isEmpty ? nil : CatCareVet(name: care.veterinarian)),
            CatCareHouseholdImportSource(
                tool: "Evacuation", ownerContact: evacuation.contact, meetingPlace: evacuation.familyMeetingMemo),
        ]
        return (cats, household)
    }

    // MARK: - Photos (vaccination proof, face and body)

    /// Keeps an app-owned copy so the photo survives Photos deletions.
    func savePhoto(_ jpeg: Data, sourceAssetID: String?, origin: CatCarePhotoRef.Origin) -> CatCarePhotoRef? {
        guard loadedURL == fileURL, let directory = fileURL?.deletingLastPathComponent()
        else { return nil }
        let name = UUID().uuidString.lowercased() + ".jpg"
        do {
            #if os(iOS)
            AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
            try AppRecordDataset.requireWritable(directory.appendingPathComponent(name))
            #endif
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
#if os(iOS)
            try jpeg.write(to: directory.appendingPathComponent(name),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
#else
            try jpeg.write(to: directory.appendingPathComponent(name), options: .atomic)
#endif
            return CatCarePhotoRef(fileName: name, sourceAssetID: sourceAssetID, origin: origin)
        } catch {
            return nil
        }
    }

    /// 11/21: every photo the records name, deleted cats and entries
    /// included: 保存 reads each named photo (CatCareDecoding.backupPhotoNames),
    /// so a file goes only when nothing names it any more.
    static func usedPhotoNames(_ state: CatCareState?) -> Set<String> {
        Set((state?.cats ?? []).flatMap { cat in
            [cat.facePhoto?.value?.fileName, cat.bodyPhoto?.value?.fileName].compactMap { $0 }
                + cat.vaccinations.compactMap { $0.proof?.fileName }
                + (cat.detachedVaccinations ?? []).compactMap { $0.proof?.fileName }
        })
    }

    /// 11/21: a photo picked on a sheet that was then closed or picked again.
    /// Removed only when no record names it.
    func discardPhoto(_ ref: CatCarePhotoRef?) {
        guard let ref else { return }
        removePhotoFiles([ref.fileName])
    }

    /// 11/21: copies left by older builds (re-picked or removed photos). Only
    /// a day after they were written, so a photo picked on a sheet still
    /// open, or one a restore is bringing back, is never touched.
    func removeLeftoverPhotos(now: Date = Date()) {
        guard canSave, loadedURL == fileURL, let directory = fileURL?.deletingLastPathComponent() else { return }
        let manager = FileManager.default
        var leftover: Set<String> = []
        for folder in [directory, directory.appendingPathComponent("photos", isDirectory: true)] {
            let names = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasSuffix(".jpg") && UUID(uuidString: String(name.dropLast(4))) != nil {
                let written = (try? manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.modificationDate] as? Date
                if let written, now.timeIntervalSince(written) > 24 * 60 * 60 { leftover.insert(name) }
            }
        }
        removePhotoFiles(leftover)
    }

    /// Every photo the saved file names: what is shown, and this person's own
    /// copy under the family's writing (what 保存 carries). nil when either
    /// cannot be read; then nothing is removed.
    private func savedPhotoNames() -> Set<String>? {
        guard canSave, loadedURL == fileURL, let fileURL,
              let bytes = try? AppRecordJSON.read(fileURL),
              let shown = try? CatCareDecoding.backupPhotoNames(bytes),
              let personal = try? CatCareDecoding.backupPhotoNames(CatCareDecoding.personalBackup(bytes)) else { return nil }
        return shown.union(personal).union(Self.usedPhotoNames(state))
    }

    private func removePhotoFiles(_ names: Set<String>) {
        guard !names.isEmpty, let directory = fileURL?.deletingLastPathComponent(),
              let named = savedPhotoNames() else { return }
        for name in names where !named.contains(name) && !name.contains("/") && name.hasSuffix(".jpg") {
            for url in [directory.appendingPathComponent(name),
                        directory.appendingPathComponent("photos", isDirectory: true).appendingPathComponent(name)]
            where FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func photoURL(_ ref: CatCarePhotoRef) -> URL? {
        guard !ref.fileName.contains("/"), ref.fileName.hasSuffix(".jpg") else { return nil }
        if let flat = fileURL?.deletingLastPathComponent().appendingPathComponent(ref.fileName),
           FileManager.default.fileExists(atPath: flat.path) { return flat }
        return fileURL?.deletingLastPathComponent()
            .appendingPathComponent("photos", isDirectory: true)
            .appendingPathComponent(ref.fileName)
    }

    /// Explicit user edits, including clear, are durably journaled before the
    /// profile projection. Initial unset values never use this entry point.
    func setAdoptionDay(profileID: UUID, name: String, dates: CatProfileLifeDates) -> Bool {
        let value = dates.adoptionDay.flatMap { date in
            CatCareDay(year: date.year, month: date.month, day: date.day).map {
                CatCareAdoptionDay(day: $0, isApproximate: dates.adoptionDayIsApproximate)
            }
        }
        guard dates.adoptionDay == nil || value != nil,
              (state?.cats.filter { $0.profileID == profileID && $0.deletedAt == nil }.count ?? 0) <= 1 else { return false }
        return update { state in
            let matches = state.cats.indices.filter { state.cats[$0].profileID == profileID && state.cats[$0].deletedAt == nil }
            if let index = matches.first {
                state.cats[index].adoptionDay = .init(value: value, editedAt: Date(), editedBy: "local:Profile")
            } else {
                var record = CatCareRecord(catID: UUID(), profileID: profileID)
                record.name = .init(value: name, editedAt: Date(), editedBy: "local:Profile")
                record.adoptionDay = .init(value: value, editedAt: Date(), editedBy: "local:Profile")
                state.cats.append(record)
            }
        }
    }

    /// The birthday lives in the cat profile; this keeps a copy that follows
    /// it (set, changed or cleared there), so every tool can say the age.
    func importBirthdays(_ profiles: [CatProfilePresentation]) {
        guard let current = state else { return }
        let items = profiles.compactMap { profile -> (UUID, String, CatCareDay?)? in
            guard let id = UUID(uuidString: profile.identifier) else { return nil }
            guard let birthday = profile.lifeDates.birthday else { return (id, profile.displayName, nil) }
            // 11/20: a birthday this app cannot hold as a day (an old 和暦/仏暦
            // year read as 西暦, year 8) is not "cleared": the copy is kept.
            guard let day = CatCareDay(date: birthday.date) else { return nil }
            return (id, profile.displayName, day)
        }
        let needed = items.filter { id, _, day in
            let record = current.cats.first { $0.profileID == id && $0.deletedAt == nil }
            let stored = record?.birthday?.value ?? nil
            if record == nil { return day != nil }
            return stored != day
        }
        guard !needed.isEmpty else { return }
        update { state in
            let now = Date()
            for (id, name, day) in needed {
                if let index = state.cats.firstIndex(where: { $0.profileID == id && $0.deletedAt == nil }) {
                    state.cats[index].birthday = .init(value: day, editedAt: now, editedBy: "import:Profile")
                } else if let day {
                    var record = CatCareRecord(catID: UUID(), profileID: id)
                    record.name = .init(value: name, editedAt: now, editedBy: "import:Profile")
                    record.birthday = .init(value: day, editedAt: now, editedBy: "import:Profile")
                    state.cats.append(record)
                }
            }
        }
    }

    /// The record for a tool's cat that has no cat profile (a guest cat), so
    /// it can have 「この子のこと」 too. Found by the shared tool ID first.
    func ensureRecord(toolCatID: UUID, profileIdentifier: String?, name: String) -> CatCareRecord? {
        let profileID = profileIdentifier.flatMap(UUID.init(uuidString:))
        if let found = state?.record(catID: toolCatID) ?? profileID.flatMap({ state?.record(profileID: $0) }) {
            return found
        }
        var created: CatCareRecord?
        // 11/21: a record that was not written is not handed out.
        guard update({ state in
            // 11/21: never a second record with a deleted one's ID (保存
            // refused the file every time): liveRecordIndex is the one way.
            let index = state.liveRecordIndex(catID: toolCatID, profileID: profileID)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                state.cats[index].name = .init(value: CatCareLimits.clippedText(trimmed, limit: CatCareLimits.storedNameCharacters),
                                               editedAt: Date(), editedBy: state.deviceID)
            }
            created = state.cats[index]
        }) else { return nil }
        return created
    }

    // MARK: - The household, edited from a tool too (one place for it)

    func householdText(_ key: WritableKeyPath<CatCareHousehold, CatCareStamped<String>?>) -> String {
        state?.household[keyPath: key]?.value ?? ""
    }

    func setHouseholdText(_ value: String, _ key: WritableKeyPath<CatCareHousehold, CatCareStamped<String>?>) {
        let text = CatCareLimits.clippedText(value)
        guard householdText(key) != text else { return }
        update { state in
            state.household[keyPath: key] = .init(value: text, editedAt: Date(), editedBy: state.deviceID)
        }
    }

    var vet: CatCareVet { state?.household.vet?.value ?? CatCareVet() }

    func setVet(name: String? = nil, phone: String? = nil) {
        var next = vet
        if let name { next.name = CatCareLimits.clippedText(name) }
        if let phone { next.phone = CatCareLimits.clippedText(phone) }
        guard next != vet else { return }
        update { state in
            state.household.vet = .init(value: next, editedAt: Date(), editedBy: state.deviceID)
        }
    }

    func ensureRecord(profileID: UUID, name: String?) -> CatCareRecord? {
        if let found = state?.record(profileID: profileID) {
            return found
        }
        var created: CatCareRecord?
        // 11/21: a record that was not written is not handed out.
        guard update({ state in
            var record = CatCareRecord(catID: UUID(), profileID: profileID)
            if let name, !name.isEmpty {
                record.name = .init(value: name, editedAt: Date(), editedBy: state.deviceID)
            }
            state.cats.append(record)
            created = record
        }) else { return nil }
        return created
    }

    nonisolated private static func allergy(status: String, text: String) -> CatCareAllergy? {
        switch status {
        case "none": CatCareAllergy(status: .none, text: "")
        case "recorded": CatCareAllergy(status: .recorded, text: text)
        default: nil
        }
    }
}
