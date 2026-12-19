import Foundation
import SwiftUI
import UIKit
import ImageIO
import UserNotifications

@MainActor
final class EvacuationStore: ObservableObject {
    private static var sharedCache: (String, EvacuationStore)?
    static var shared: EvacuationStore {
        let root = AppRecordDataset.directory("EvacuationPreparation")
        let key = AppRecordDataset.sharedStoreKey(root)
        if let cached = sharedCache, cached.0 == key { return cached.1 }
        let value = EvacuationStore(schedulesNotices: true); sharedCache = (key, value); return value
    }
    /// 11/20: after a restore, the restored plan is read (a new store for the
    /// new records) and its notices follow it, as when the tool opens.
    static func followRestoredPlan() { shared.followNotices() }
    @Published private(set) var plan = EvacuationPlan()
    @Published private(set) var loadError: String?
    @Published private(set) var saveError: String?
    @Published private(set) var pendingPhotoCleanup = false
    /// What each cat's memo shows (11/8, 31): the cat's page sets it, and the
    /// hub's 「〇〇を見せる」 opens the same memo. Kept while the app runs only;
    /// nothing new is saved.
    @Published var disclosures: [UUID: EvacuationDisclosure] = [:]
    func disclosure(for catID: UUID) -> EvacuationDisclosure { disclosures[catID] ?? EvacuationDisclosure() }
    /// 「いま避難する」 (round 2): what was taken on the day. Kept while the app
    /// runs only, apart from the list's own checks; a check there records the
    /// day (EvacuationPlan.recordTaken), nothing else is saved.
    @Published var takenIDs: Set<UUID> = []
    private var repository: EvacuationRepository?
    private let directory: URL
    private let allowsCandidateRefresh: Bool
    /// Only the app's own plan sets notices; fixtures and checks never do.
    private let schedulesNotices: Bool

    init(directory: URL? = nil, allowsCandidateRefresh: Bool = true, schedulesNotices: Bool = false) {
        self.allowsCandidateRefresh = allowsCandidateRefresh
        self.schedulesNotices = schedulesNotices
        self.directory = directory ?? AppRecordDataset.directory("EvacuationPreparation")
        reload()
    }

    /// Notices follow the saved plan: after a load and after every save. A plan
    /// emptied or replaced (a restore) takes its notices with it. Never asks.
    func followNotices() {
        guard schedulesNotices, loadError == nil else { return }
        EvacuationNotice.follow(plan)
    }

    /// 11/20: every save carries this iPhone's 「見直しの時期に知らせる」, so the
    /// saved plan (and 保存) keeps it with the 期限 it is about.
    private func stamp(_ next: inout EvacuationPlan) {
        next.stampCreation()
        if schedulesNotices, let choice = EvacuationNotice.choice { next.noticeChoice = choice }
    }

    /// 11/20: a plan that comes back (a restore from 保存, a reinstall) brings
    /// its choice back too; the notices are then set again by followNotices,
    /// when notifications are allowed. Plans saved before keep the iPhone's.
    private func adoptSavedNoticeChoice() {
        guard schedulesNotices, let saved = plan.savedNoticeChoice,
              saved != EvacuationNotice.choice else { return }
        EvacuationNotice.adopt(saved)
    }

    /// The hub's 「見直しの時期に知らせる」, and the first 期限: the only places that
    /// ask for notifications. False: they are not allowed on this iPhone.
    func turnOnNotices() async -> Bool {
        guard schedulesNotices else { return true }
        let allowed = await EvacuationNotice.turnOn(plan)
        keepNoticeChoice()
        return allowed
    }

    /// A 期限 was set: the first time ever, notices turn on and the app asks.
    /// Once the owner has chosen on the hub, that choice stays.
    func firstExpirySet() async {
        guard schedulesNotices, !EvacuationNotice.wasChosen else { return }
        _ = await EvacuationNotice.turnOn(plan)
        keepNoticeChoice()
    }

    func turnOffNotices() {
        guard schedulesNotices else { return }
        EvacuationNotice.turnOff()
        keepNoticeChoice()
    }

    /// Saves the plan with the new choice (nothing else changes).
    private func keepNoticeChoice() {
        guard plan.noticeChoice != EvacuationNotice.choice else { return }
        update { _ in }
    }

    func reload() {
        // Never discard an unsaved, visible edit on a read retry.
        if saveError != nil { retrySave(); return }
        do {
            let loaded = try EvacuationRepository(directory: directory)
            repository = loaded
            plan = loaded.committed
            loadError = nil
            pendingPhotoCleanup = loaded.pendingPhotoCleanup > 0
            adoptSavedNoticeChoice()
            followNotices()
        } catch {
            repository = nil
            loadError = EvacuationStorageError.unreadable.errorDescription
        }
    }

    /// 11/8: tried again in the background when the tool opens, as 預けるとき does.
    func retryPhotoCleanup() {
        guard pendingPhotoCleanup, let repository else { return }
        repository.retryPhotoCleanup()
        pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
    }

    @discardableResult
    func update(_ change: (inout EvacuationPlan) -> Void) -> Bool {
        guard repository != nil, loadError == nil else { return false }
        var next = plan
        change(&next)
        stamp(&next)
        // Retain the edit in memory even if storage is full. Never claim saved.
        plan = next
        return retrySave()
    }

    @discardableResult
    func retrySave() -> Bool {
        guard let repository else { return false }
        do {
            try repository.commit(plan)
            saveError = nil
            pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
            followNotices()
            return true
        } catch {
            saveError = NSLocalizedString("保存できませんでした。空き容量を確かめて、もう一度お試しください。", comment: "")
            return false
        }
    }

    func editCat(_ id: UUID, change: (inout EvacuationCat) -> Void) {
        update { plan in
            guard let index = plan.cats.firstIndex(where: { $0.id == id }) else { return }
            let before = plan.cats[index]
            change(&plan.cats[index])
            if before.name != plan.cats[index].name { plan.cats[index].prefilledFields?.remove("name") }
            if before.food != plan.cats[index].food { plan.cats[index].prefilledFields?.remove("food") }
            if before.handling != plan.cats[index].handling { plan.cats[index].prefilledFields?.remove("handling") }
            if before.photos != plan.cats[index].photos { plan.cats[index].prefilledFields?.remove("photo") }
            plan.cats[index].updatedAt = Date()
            plan.cats[index].reviewedAt = nil
        }
    }

    @discardableResult
    func linkProfile(_ profileID: String, to id: UUID) -> Bool {
        guard UUID(uuidString: profileID) != nil, loadError == nil, saveError == nil, let repository,
              let index = plan.cats.firstIndex(where: { $0.id == id }) else { return false }
        var next = plan
        next.cats[index].profileID = profileID
        stamp(&next)
        do {
            try repository.commit(next)
            plan = next; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
            followNotices()
            return true
        } catch {
            saveError = NSLocalizedString("猫を選べませんでした。「もう一度保存する」を押してから、選び直してください。", comment: "")
            return false
        }
    }
    /// 11/14: the plan has as many living cats as can exist.
    var isFullOfCats: Bool {
        !CatProfileLimit.canAddToolCat(plan.cats.map(\.profileID), departed: CatFarewell.departedIdentifiers())
            || plan.cats.count >= EvacuationPlan.storedMaximumCats  // what a saved plan may hold
    }
    func addCat(profileID: String? = nil, name: String = "",
                using source: CareHandoffStore? = nil, sourceCatID: UUID? = nil) -> UUID? {
        if let profileID {
            let matches = plan.cats.filter { $0.profileID == profileID }
            if matches.count > 1 { return nil }
            if let found = matches.first { return found.id }
        }
        // 11/14: as many cats as can exist (10 living; a departed cat is not
        // counted). A plan saved with more still opens; only adding stops.
        guard !isFullOfCats, loadError == nil, saveError == nil, let repository else { return nil }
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
        var cat = EvacuationCat()
        cat.profileID = profileID
        cat.name = name
        cat.toolCatID = previous?.toolCatID ?? previous?.id ?? cat.id
        cat.prefilledFields = []
        var photos: [String: Data] = [:]
        do {
            if let previous {
                cat.profileID = previous.profileID
                if name.isEmpty { cat.name = previous.name; cat.prefilledFields?.insert("name") }
                if !previous.reusableFood.isEmpty { cat.food = previous.reusableFood; cat.prefilledFields?.insert("food") }
                if !previous.handling.isEmpty { cat.handling = previous.handling; cat.prefilledFields?.insert("handling") }
                if let photo = previous.photoName {
                    guard let bytes = try source?.photoData(photo) else { throw EvacuationStorageError.photoUnavailable }
                    let name = UUID().uuidString + ".jpg"
                    photos[name] = try Self.normalizedJPEG(bytes)
                    // A general photo is not a claim that face, body or owner are visible.
                    cat.photos["reference"] = name; cat.prefilledFields?.insert("photo")
                }
            }
            var next = plan; next.cats.append(cat)
            next.followCatCount(departed: CatFarewell.departedIdentifiers())
            stamp(&next)
            try repository.commit(next, newPhotos: photos)
            plan = next; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
            followNotices()
            return cat.id
        } catch {
            saveError = NSLocalizedString("この子を追加できませんでした。「もう一度保存する」を押してから、選び直してください。", comment: "")
            return nil
        }
    }
    /// Only unedited candidate text is refreshed when its editor is entered.
    @discardableResult
    func refreshCandidates(_ id: UUID, using source: CareHandoffStore) throws -> Bool {
        guard allowsCandidateRefresh else { return false }
        guard loadError == nil, saveError == nil, let repository,
              source.loadError == nil, source.saveError == nil,
              let index = plan.cats.firstIndex(where: { $0.id == id }) else { return false }
        let before = plan.cats[index]
        // A record explicitly checked by its owner is no longer a draft candidate.
        guard before.reviewedAt == nil else { return false }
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
        if cat.prefilledFields?.contains("food") == true, let food = previous.foodForCandidateRefresh { cat.food = food }
        if cat.prefilledFields?.contains("handling") == true, previous.prefilledFields?.contains("handling") != true {
            cat.handling = previous.handling
        }
        guard cat != before else { return false }
        cat.updatedAt = Date()
        var next = plan; next.cats[index] = cat
        stamp(&next)
        try repository.commit(next)
        plan = next; pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
        followNotices()
        return true
    }
    /// Each cat's current medicines in 「この子のこと」.
    func medicineNames() -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for cat in plan.cats {
            result[cat.id] = (CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)?
                .activeMedications ?? []).map(\.name).filter { !$0.isEmpty }
        }
        return result
    }

    /// When the checklist opens: medicine items follow 「この子のこと」 and the
    /// amounts this app wrote follow the number of cats. Saves only a change.
    func followCatsAndMedicines() {
        guard loadError == nil, saveError == nil else { return }
        var next = plan
        let departed = CatFarewell.departedIdentifiers()
        next.followCatCount(departed: departed)
        next.followMedicines(medicineNames(), departed: departed)
        guard next != plan else { return }
        update { $0 = next }
    }

    /// The owner's contacts and vet from 「この子のこと」, shared by every cat.
    /// Read here and on paper; they are written only in 「この子のこと」.
    func contactLines(includeEmpty: Bool = false) -> [(String, String)] {
        func trimmed(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let household = CatCareStore.shared.state?.household
        let contact = trimmed(plan.contact).isEmpty ? trimmed(household?.ownerContact?.value) : trimmed(plan.contact)
        let backup = trimmed(household?.backupContact?.value)
        let vet = (household?.vet?.value).map { $0.vetStatus == CatCareVetStatus.none ? NekoOutput.label("まだない", comment: "") : [trimmed($0.name), trimmed($0.phone)].filter { !$0.isEmpty }.joined(separator: " ") } ?? ""
        return [(NekoOutput.label("飼い主の連絡先", comment: ""), contact), (NekoOutput.label("つながらないときの連絡先", comment: ""), backup), (NekoOutput.label("かかりつけ病院", comment: ""), vet)]
            .compactMap { line -> (String, String)? in
                if !line.1.isEmpty { return line }
                return includeEmpty ? (line.0, NekoOutput.label("未記入", comment: "")) : nil
            }
    }

    func photoData(_ name: String) throws -> Data {
        guard loadError == nil, saveError == nil, let repository else { throw EvacuationStorageError.unreadable }
        return try Data(contentsOf: repository.photoURL(name))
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

    func replacePhoto(_ data: Data, catID: UUID, role: EvacuationCat.PhotoRole) throws {
        guard let repository, loadError == nil,
              let index = plan.cats.firstIndex(where: { $0.id == catID }) else {
            throw EvacuationStorageError.unreadable
        }
        let jpeg = try Self.normalizedJPEG(data)
        let name = UUID().uuidString + ".jpg"
        var next = plan
        next.cats[index].photos[role.rawValue] = name
        next.cats[index].prefilledFields?.remove("photo")
        next.cats[index].updatedAt = Date()
        next.cats[index].reviewedAt = nil
        stamp(&next)
        // Commit against current edits, not the record captured before PhotoKit awaited.
        try repository.commit(next, newPhotos: [name: jpeg])
        plan = next
        saveError = nil
        pendingPhotoCleanup = repository.pendingPhotoCleanup > 0
        followNotices()
    }

    static func proofImages(for care: CatCareRecord?, includeProofs: Bool,
                            photoURL: (CatCarePhotoRef) -> URL?) throws -> [(String, UIImage)] {
        var attachments: [(String, UIImage)] = []
        if includeProofs {
            for vaccination in care?.activeVaccinations ?? [] {
                // 11/21: a proof restored apart from its row counts too.
                guard let proof = care?.vaccinationProof(vaccination.id) else { continue }
                guard let url = photoURL(proof),
                      let image = UIImage(contentsOfFile: url.path) else { throw EvacuationStorageError.proofUnavailable }
                attachments.append((String(format: NekoOutput.label("%@の証明", comment: ""), "\(vaccination.kind)"), image))
            }
        }
        return attachments
    }

    func shareRecord(catID: UUID, disclosure: EvacuationDisclosure) throws -> EvacuationShareRecord {
        guard loadError == nil, saveError == nil,
              let cat = plan.cats.first(where: { $0.id == catID }) else { throw EvacuationStorageError.unreadable }
        // Everything per cat comes from 「この子のこと」; the toggles choose what shows.
        let care = CatCareSummary.record(toolCatID: cat.toolCatID ?? cat.id, profileIdentifier: cat.profileID)
        // 11/9: the face and body photos of 「この子のこと」 (this tool's older
        // ones until they are set there); the photo with the owner is this tool's.
        var photos: [UIImage] = []
        for role in CatCarePhotoRole.allCases {
            guard let url = CatCareSummary.identifyingPhotoURL(care, role, legacy: imageURL(cat.legacyIdentifyingPhoto(role)))
            else { continue }
            guard let image = UIImage(contentsOfFile: url.path) else { throw EvacuationStorageError.photoUnavailable }
            photos.append(image)
        }
        if disclosure.withOwnerPhoto, let name = cat.photos[EvacuationCat.PhotoRole.withOwner.rawValue] {
            guard let image = image(name) else { throw EvacuationStorageError.photoUnavailable }
            photos.append(image)
        }
        // Shown to others: rows not written are left out, never 「未記入」 (347).
        let fields = CatCareSummary.shown(CatCareSummary.evacuationShareFields(care, legacy: cat,
            household: CatCareStore.shared.state?.household, planContact: plan.contact, disclosure: disclosure))
        let attachments = try Self.proofImages(for: care, includeProofs: disclosure.catCare) {
            CatCareStore.shared.photoURL($0)
        }
        // 11/8: the plan's one 「最後に見直した日」, not a date per cat.
        return EvacuationShareRecord(name: cat.displayName, photos: photos,
            fields: fields, reviewedAt: plan.lastReadyDate,
            includesPrivateInformation: disclosure.medical || disclosure.contact || disclosure.withOwnerPhoto
                || disclosure.catCare,
            attachments: attachments)
    }

    /// One paper copy: what to carry and where it is, where to go, and every cat.
    /// For the owner to keep, so medical notes and contacts are included.
    func bookRecords() throws -> [EvacuationShareRecord] {
        guard loadError == nil, saveError == nil else { throw EvacuationStorageError.unreadable }
        func trimmed(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        // 11/21: a departed cat's items stay in the plan, not on the paper.
        let departed = CatFarewell.departedIdentifiers()
        let needed = plan.activeSupplies(departed: departed)
        let supplies = needed.map { item -> (String, String) in
            let owner = plan.cats.first { $0.id == item.catID }.map { "（\($0.displayName)）" } ?? ""
            let title = (trimmed(item.title).isEmpty ? NekoOutput.label("名前のない持ち物", comment: "") : item.displayTitle) + owner
            let expiry = item.expiryDate().map { NekoOutput.label("期限 ", comment: "") + $0.nekoExportText() } ?? ""
            let detail = [item.displayQuantity, item.location.isEmpty ? NekoOutput.label("置き場所は未記入", comment: "") : item.location, expiry]
                .filter { !$0.isEmpty }.joined(separator: NekoOutput.label("・", comment: ""))
            return ("□ " + title, detail)
        }
        var places: [(String, String)] = plan.destinations.map { place in
            let lines = [
                place.kind.map { NekoOutput.label("種類：", comment: "") + $0.title },
                trimmed(place.address).isEmpty ? nil : NekoOutput.label("住所：", comment: "") + trimmed(place.address),
                trimmed(place.conditions).isEmpty ? nil : NekoOutput.label("受け入れの条件：", comment: "") + place.conditions,
                trimmed(place.telephone).isEmpty ? nil : NekoOutput.label("電話：", comment: "") + place.telephone
            ].compactMap { $0 }
            return (trimmed(place.name).isEmpty ? NekoOutput.label("行き先の候補", comment: "") : place.name, lines.joined(separator: "\n"))
        }
        let household = CatCareStore.shared.state?.household
        let meeting = household?.meetingPlace == nil ? trimmed(plan.familyMeetingMemo) : trimmed(household?.meetingPlace?.value)
        if !meeting.isEmpty { places.append((NekoOutput.label("家族の集合場所と連絡方法", comment: ""), meeting)) }
        places += contactLines()
        var records = [
            // The one 「最後に見直した日」 opens the paper copy (11/8).
            EvacuationShareRecord(name: String(format: NekoOutput.label("持ち出すもの（%@）", comment: ""), "\(needed.count)"), photos: [],
                fields: supplies.isEmpty ? [(NekoOutput.label("持ち物", comment: ""), NekoOutput.label("まだありません", comment: ""))] : supplies, reviewedAt: plan.lastReadyDate,
                includesPrivateInformation: true, heading: NekoOutput.label("避難の備え", comment: "")),
            EvacuationShareRecord(name: NekoOutput.label("行き先と連絡先", comment: ""), photos: [],
                fields: places.isEmpty ? [(NekoOutput.label("行き先", comment: ""), NekoOutput.label("まだありません", comment: ""))] : places, reviewedAt: nil,
                includesPrivateInformation: true, heading: NekoOutput.label("避難の備え", comment: ""), showsReviewDate: false)
        ]
        // The owner's own copy: everything, chip, proofs and the photo with the owner included.
        var disclosure = EvacuationDisclosure()
        disclosure.medical = true
        disclosure.catCare = true
        disclosure.withOwnerPhoto = true
        for cat in plan.livingCats(departed: departed) {
            var record = try shareRecord(catID: cat.id, disclosure: disclosure)
            record.showsReviewDate = false
            records.append(record)
        }
        return records
    }

    private static func normalizedJPEG(_ data: Data) throws -> Data {
        guard data.count <= 40_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0,
              Double(width.intValue) * Double(height.intValue) <= 120_000_000,
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw EvacuationStorageError.photoUnavailable }
        // Render pixels anew. Do not carry source GPS, EXIF, identifiers or orientation tags.
        let image = UIImage(cgImage: cgImage)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalized = UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: image.size))
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        guard let jpeg = normalized.jpegData(compressionQuality: 0.9) else { throw EvacuationStorageError.photoUnavailable }
        return jpeg
    }
}

/// 「見直しの時期に知らせる」 (round 2, 11/9): local notices only, no server. The
/// half-year review and 14 days before each 期限, worked out by
/// EvacuationPlan.notices. Off until the owner turns it on on the hub, or sets
/// a 期限 for the first time; the app asks for notifications only then, never
/// at launch. Text only (no item or cat's name), as AlbumArrivalNotice.
@MainActor
enum EvacuationNotice {
    /// 0: never chosen (off), 1: on, 2: turned off by the owner.
    nonisolated static let settingKey = "evacuation.notices.v1"
    /// The hub's 「閉じる」 on the half-year note; the notice counts as the note does.
    nonisolated static let dismissedKey = "evacuation-review-reminder-dismissed"
    private static var scheduled: [EvacuationScheduledNotice]?
    static func refreshEnvironment(changed: Bool) {
        guard isOn else { return }
        if changed { scheduled = nil }
        if scheduled == nil { EvacuationStore.shared.followNotices() }
    }
    private static var generation = 0

    static var isOn: Bool { UserDefaults.standard.integer(forKey: settingKey) == 1 }
    static var wasChosen: Bool { UserDefaults.standard.integer(forKey: settingKey) != 0 }
    /// 1 or 2 once chosen on this iPhone; nil before.
    static var choice: Int? {
        let value = UserDefaults.standard.integer(forKey: settingKey)
        return [1, 2].contains(value) ? value : nil
    }

    /// 11/20: the choice a restored plan brings back. Never asks: the hub
    /// shows 「通知が許可されていません」 until notifications are allowed.
    static func adopt(_ value: Int) {
        guard [1, 2].contains(value) else { return }
        UserDefaults.standard.set(value, forKey: settingKey)
        scheduled = nil
    }

    /// Asks the first time, then sets the notices. False: not allowed.
    static func turnOn(_ plan: EvacuationPlan) async -> Bool {
        UserDefaults.standard.set(1, forKey: settingKey)
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert])
        }
        scheduled = nil
        follow(plan)
        return await isAllowed(center)
    }

    static func turnOff() {
        UserDefaults.standard.set(2, forKey: settingKey)
        scheduled = []
        let ticket = next()
        Task { await replace(with: [], generation: ticket) }
    }

    /// Replaces what was set before. Does nothing when nothing changed, so a
    /// save on each typed letter costs only the comparison.
    static func follow(_ plan: EvacuationPlan, now: Date = Date()) {
        let dismissed = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: dismissedKey))
        let wanted = isOn ? plan.notices(now: now, dismissedAt: dismissed, departed: CatFarewell.departedIdentifiers()) : []
        guard wanted != scheduled else { return }
        scheduled = wanted
        let ticket = next()
        Task { await replace(with: wanted, generation: ticket) }
    }

    private static func next() -> Int { generation += 1; return generation }

    private static func replace(with wanted: [EvacuationScheduledNotice], generation ticket: Int) async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(EvacuationScheduledNotice.prefix) }
        guard ticket == generation else { return }
        let keep = Set(wanted.map(\.id))
        center.removePendingNotificationRequests(withIdentifiers: old.filter { !keep.contains($0) })
        guard !wanted.isEmpty else { return }
        guard await isAllowed(center) else {
            // Set again once notifications are allowed in the iPhone's settings.
            if ticket == generation { scheduled = nil }
            return
        }
        for notice in wanted {
            guard ticket == generation else { return }
            let content = UNMutableNotificationContent()
            content.title = NSLocalizedString("ねこのまど", comment: "")
            content.body = notice.body
            // 11/21: the day in 西暦 with the calendar named, so a notice also
            // fires on an iPhone set to the 和暦 or 仏暦 calendar.
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = .current
            var parts = gregorian.dateComponents([.year, .month, .day, .hour, .minute], from: notice.date)
            parts.calendar = gregorian
            guard notice.date > Date() else { continue }
            do {
                try await center.add(UNNotificationRequest(identifier: notice.id, content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            } catch {
                if ticket == generation { scheduled = nil }
            }
        }
    }

    static func allowed() async -> Bool { await isAllowed(UNUserNotificationCenter.current()) }

    private static func isAllowed(_ center: UNUserNotificationCenter) async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return [UNAuthorizationStatus.authorized, .provisional, .ephemeral].contains(status)
    }
}
