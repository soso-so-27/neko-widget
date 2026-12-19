import Foundation
import SwiftUI
import UIKit
import ImageIO

@MainActor
final class CareHandoffStore: ObservableObject {
    private static var sharedCache: (String, CareHandoffStore)?
    static var shared: CareHandoffStore {
        let root = AppRecordDataset.directory("CareHandoff")
        let key = AppRecordDataset.sharedStoreKey(root)
        if let cached = sharedCache, cached.0 == key { return cached.1 }
        let value = CareHandoffStore(); sharedCache = (key, value); return value
    }
    @Published private(set) var plan = CareHandoffPlan()
    @Published private(set) var loadError: String?
    @Published private(set) var saveError: String?
    @Published private(set) var pendingPhotoCleanup = false
    private var repository: CareHandoffRepository?
    private let directory: URL
    private let allowsCandidateRefresh: Bool

    var personalPlanForImport: CareHandoffPlan { (try? repository?.personalPlanForImport()) ?? .init() }

    init(directory: URL? = nil, allowsCandidateRefresh: Bool = true) {
        self.allowsCandidateRefresh = allowsCandidateRefresh
        self.directory = directory ?? AppRecordDataset.directory("CareHandoff")
        reload()
    }
    func reload() {
        if saveError != nil { retrySave(); return }
        do {
            let loaded = try CareHandoffRepository(directory: directory)
            repository = loaded; plan = loaded.committed; loadError = nil
            pendingPhotoCleanup = loaded.pendingPhotoCleanup > 0
        } catch { repository = nil; loadError = CareHandoffError.unreadable.errorDescription }
    }
    /// 11/8: copies of photos no longer used are removed again in the
    /// background (each time the tool opens), not by a button on the screen.
    func retryPhotoCleanup() {
        guard pendingPhotoCleanup, let repository else { return }
        repository.retryPhotoCleanup()
        pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
    }
    /// 11/8: remembers what this memo included and when it was made; 11/21:
    /// with the period and the request it handed over (only they expire).
    func recordMade(health: Bool, contacts: Bool, household: (period: String, request: String)?, at date: Date = Date()) {
        update {
            $0.includesHealth = health
            $0.includesContacts = contacts
            guard let household, $0.period == household.period, $0.request == household.request else { return }
            $0.lastMadeAt = date
            $0.madePeriod = household.period
            $0.madeRequest = household.request
        }
    }
    /// 11/8: 14 days after the last memo, the period and the request it
    /// handed over start empty (CareHandoffPlan.clearStaleRequest): never
    /// text typed since, nor a stay still ahead. A shared cat keeps its own.
    func clearStaleRequest(now: Date = Date()) {
        guard plan.requestIsStale(now: now) else { return }
        update { _ = $0.clearStaleRequest(now: now) }
    }
    func receiveFamilyChanges() throws {
        // A failed local save is still an editor's draft; do not replace it.
        guard saveError == nil, loadError == nil, let repository,
              directory.standardizedFileURL == AppRecordDataset.directory("CareHandoff").standardizedFileURL else { return }
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        let projected = try FamilyNotebookToolSharing.handoffReceived(plan)
        var next = projected
        next.reconnectPhotos()
        guard next != plan else { return }
        try repository.commit(projected, familyProjection: true)
        plan = repository.committed; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
    }
    @discardableResult
    func update(_ change: (inout CareHandoffPlan) -> Void) -> Bool {
        guard repository != nil, loadError == nil else { return false }
        var next = plan
        change(&next)
        plan = next
        return retrySave()
    }
    @discardableResult
    func retrySave() -> Bool {
        guard let repository else { return false }
        do {
            try repository.commit(plan)
            saveError = nil; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
            return true
        } catch {
            saveError = NSLocalizedString("保存できませんでした。空き容量やメモの長さを確かめて、もう一度お試しください。", comment: "")
            return false
        }
    }
    func editCat(_ id: UUID, _ change: (inout CareCat) -> Void) {
        update { plan in
            guard let index = plan.cats.firstIndex(where: { $0.id == id }) else { return }
            let before = plan.cats[index]
            change(&plan.cats[index])
            if before.name != plan.cats[index].name { plan.cats[index].prefilledFields?.remove("name") }
            if before.usualFood != plan.cats[index].usualFood || before.meals != plan.cats[index].meals {
                plan.cats[index].prefilledFields?.remove("food")
            }
            if before.usualFood != plan.cats[index].usualFood { plan.cats[index].prefilledUsualFood = false }
            if before.handling != plan.cats[index].handling { plan.cats[index].prefilledFields?.remove("handling") }
            if before.photoName != plan.cats[index].photoName { plan.cats[index].prefilledFields?.remove("photo") }
            plan.cats[index].updatedAt = Date()
        }
    }
    @discardableResult
    func linkProfile(_ profileID: String, to id: UUID) -> Bool {
        guard UUID(uuidString: profileID) != nil, loadError == nil, saveError == nil, let repository,
              let index = plan.cats.firstIndex(where: { $0.id == id }) else { return false }
        var next = plan
        next.cats[index].profileID = profileID
        do {
            try repository.commit(next)
            plan = next; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
            return true
        } catch {
            saveError = NSLocalizedString("猫を選べませんでした。「もう一度保存する」を押してから、選び直してください。", comment: "")
            return false
        }
    }
    /// 11/14: the plan has as many living cats as can exist.
    var isFullOfCats: Bool {
        !CatProfileLimit.canAddToolCat(plan.cats.map(\.profileID), departed: CatFarewell.departedIdentifiers())
            || plan.cats.count >= CareHandoffPlan.storedMaximumCats  // what a saved plan may hold
    }
    func addCat(profileID: String? = nil, name: String = "",
                using source: EvacuationStore? = nil, sourceCatID: UUID? = nil,
                access: MembershipActionAccess) -> UUID? {
        if let profileID {
            let matches = plan.cats.filter { $0.profileID == profileID }
            if matches.count > 1 { return nil }
            if let found = matches.first { return found.id }
        }
        // 11/14: as many cats as can exist (10 living; a departed cat is not
        // counted). A plan saved with more still opens; only adding stops.
        guard !isFullOfCats, loadError == nil, saveError == nil, let repository else { return nil }
        // A selected saved cat, or one unambiguous profile ID. Names are not identity.
        let candidates = source?.loadError == nil && source?.saveError == nil ? source?.plan.cats ?? [] : []
        let matches = candidates.filter { cat in
            if let sourceCatID { return cat.id == sourceCatID && (profileID == nil || cat.profileID == profileID) }
            return profileID != nil && cat.profileID == profileID
        }
        let previous = matches.count == 1 ? matches[0] : nil
        if sourceCatID != nil && previous == nil { return nil }
        if let previous, let found = plan.cats.first(where: {
            ($0.toolCatID ?? $0.id) == (previous.toolCatID ?? previous.id)
                && ($0.profileID == nil || previous.profileID == nil || $0.profileID == previous.profileID)
        }) { return found.id }
        guard access.decision(for: .createCareMemo) == .allowed else { return nil }
        var cat = CareCat(); cat.profileID = profileID; cat.name = name
        cat.toolCatID = previous?.toolCatID ?? previous?.id ?? cat.id
        cat.prefilledFields = []
        var photos: [String: Data] = [:]
        do {
            if let previous {
                cat.profileID = previous.profileID
                if name.isEmpty { cat.name = previous.name; cat.prefilledFields?.insert("name") }
                if !previous.food.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cat.usualFood = previous.food; cat.prefilledFields?.insert("food"); cat.prefilledUsualFood = true
                }
                if !previous.handling.isEmpty { cat.handling = previous.handling; cat.prefilledFields?.insert("handling") }
                // Never silently select a photo explicitly classified as including the owner.
                if let photo = previous.photos["face"] ?? previous.photos["body"] ?? previous.photos["reference"] {
                    guard let bytes = try source?.photoData(photo) else { throw CareHandoffError.photoUnavailable }
                    let name = UUID().uuidString + ".jpg"
                    photos[name] = try Self.normalizedJPEG(bytes)
                    cat.photoName = name; cat.prefilledFields?.insert("photo")
                }
            }
            var next = plan; next.cats.append(cat)
            try access.perform(for: .createCareMemo) { try repository.commit(next, newPhotos: photos) }
            plan = next; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
            return cat.id
        } catch {
            if error is MembershipActionDenied { return nil }
            saveError = NSLocalizedString("この子を追加できませんでした。「もう一度保存する」を押してから、選び直してください。", comment: "")
            return nil
        }
    }
    /// Called once at an explicit editing entry, never by a list or renderer.
    /// Text only; photos, private fields and already edited/legacy values stay put.
    @discardableResult
    func refreshCandidates(_ id: UUID, using source: EvacuationStore) throws -> Bool {
        guard allowsCandidateRefresh else { return false }
        guard loadError == nil, saveError == nil, let repository,
              source.loadError == nil, source.saveError == nil,
              let index = plan.cats.firstIndex(where: { $0.id == id }) else { return false }
        let before = plan.cats[index]
        func matches(_ profile: String?, _ tool: UUID) -> Bool {
            if let a = before.profileID, let b = profile { return a == b }
            return (before.toolCatID ?? before.id) == tool
        }
        guard plan.cats.filter({ matches($0.profileID, $0.toolCatID ?? $0.id) }).count == 1 else { return false }
        let sources = source.plan.cats.filter { matches($0.profileID, $0.toolCatID ?? $0.id) }
        guard sources.count == 1, let previous = sources.first else { return false }
        var cat = before
        if cat.prefilledFields?.contains("name") == true, previous.prefilledFields?.contains("name") != true {
            cat.name = previous.name
        }
        if cat.prefilledFields?.contains("food") == true, previous.prefilledFields?.contains("food") != true {
            cat.usualFood = previous.food
            cat.prefilledUsualFood = true
        }
        if cat.prefilledFields?.contains("handling") == true, previous.prefilledFields?.contains("handling") != true {
            cat.handling = previous.handling
        }
        guard cat != before else { return false }
        cat.updatedAt = Date()
        var next = plan; next.cats[index] = cat
        // Publish only after commit; a failed automatic refresh keeps old values.
        try repository.commit(next)
        plan = next; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
        return true
    }
    func photoData(_ name: String) throws -> Data {
        guard loadError == nil, saveError == nil, let repository else { throw CareHandoffError.unreadable }
        return try Data(contentsOf: repository.photoURL(name))
    }
    func removeDetachedPhoto(_ photo: CareHandoffPlan.DetachedPhoto) {
        update { $0.detachedPhotos?.removeAll { $0 == photo } }
    }
    func image(_ name: String?) -> UIImage? {
        guard let url = imageURL(name) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
    /// Where a kept photo is, for the small picture on screen
    /// (`ToolPhotoThumbnail`). The memo itself reads the full photo.
    func imageURL(_ name: String?) -> URL? {
        guard let name else { return nil }
        return try? repository?.photoURL(name)
    }
    func replacePhoto(_ data: Data, catID: UUID) throws {
        guard let repository, loadError == nil, let index = plan.cats.firstIndex(where: { $0.id == catID })
        else { throw CareHandoffError.unreadable }
        let name = UUID().uuidString + ".jpg"
        let jpeg = try Self.normalizedJPEG(data)
        var next = plan
        next.cats[index].photoName = name; next.cats[index].updatedAt = Date()
        next.cats[index].prefilledFields?.remove("photo")
        next.cats[index].photoRemoved = nil
        try repository.commit(next, newPhotos: [name: jpeg])
        plan = next; saveError = nil; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
    }
    func shareRecord(_ disclosure: CareHandoffDisclosure) throws -> CareHandoffShareRecord {
        guard loadError == nil, saveError == nil else { throw CareHandoffError.unreadable }
        guard !disclosure.catIDs.isEmpty, disclosure.catIDs.isSubset(of: Set(plan.cats.map(\.id)))
        else { throw CareHandoffError.noSelection }
        let household = CatCareStore.shared.state?.household
        let selected = plan.cats.filter { disclosure.catIDs.contains($0.id) }
        let cats = try selected.map { cat in
            // Everyday care and health come from 「この子のこと」, one place for each cat.
            let care = CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
            // 11/9: the face photo of 「この子のこと」 (the memo's own older photo
            // until one is set there); none after 「このメモには載せない」.
            var photo: UIImage?
            if cat.photoRemoved != true,
               let url = CatCareSummary.identifyingPhotoURL(care, .face, legacy: imageURL(cat.photoName)) {
                guard let loaded = UIImage(contentsOfFile: url.path) else { throw CareHandoffError.photoUnavailable }
                photo = loaded
            }
            var fields = disclosure.fields(cat: cat,
                everyday: CatCareSummary.careHandoffLines(care, legacy: cat),
                health: CatCareSummary.careHandoffHealthLines(care, legacy: cat),
                vet: CareHandoffDisclosure.vetFields(plan: plan, household: household, record: care))
            fields = disclosure.requestFields(cat: cat, plan: plan) + fields
            return CareHandoffShareRecord.Cat(name: cat.displayName, photo: photo,
                fields: fields, updatedAt: cat.updatedAt)
        }
        var record = CareHandoffShareRecord(cats: cats,
            commonFields: disclosure.commonFields(plan: plan, household: CatCareStore.shared.state?.household),
            includesHealth: disclosure.health, includesContacts: disclosure.contacts, createdAt: Date())
        // Round 2 (11/8): the PDF ends with 「日ごとのチェック表」 for the period
        // written on the make page; 「薬」 only when a chosen cat's medicine is shown.
        let medicine = disclosure.health && plan.cats.contains { cat in
            disclosure.catIDs.contains(cat.id) && CareCheckTable.hasMedicine(
                CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID))
        }
        if selected.contains(where: { $0.familyContext == nil }) {
            record.householdRequest = (plan.period, plan.request)
        }
        record.checkTable = CareCheckTable(stays: selected.map { cat in
            (name: cat.displayName, period: cat.familyContext?.period ?? plan.period)
        }, medicine: medicine, now: record.createdAt)
        return record
    }
    private static func normalizedJPEG(_ data: Data) throws -> Data {
        guard data.count <= 40_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0,
              Double(width.intValue) * Double(height.intValue) <= 120_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { throw CareHandoffError.photoUnavailable }
        let pixels = UIImage(cgImage: image)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let clean = UIGraphicsImageRenderer(size: pixels.size, format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: pixels.size))
            pixels.draw(in: CGRect(origin: .zero, size: pixels.size))
        }
        guard let jpeg = clean.jpegData(compressionQuality: 0.9) else { throw CareHandoffError.photoUnavailable }
        return jpeg
    }
}
