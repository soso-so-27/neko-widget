import Foundation

enum CatProfileTransferError: LocalizedError {
    case invalidFile, unsupportedVersion, emptyProfiles, existingSettings, changedState, notReady

    var errorDescription: String? {
        switch self {
        case .invalidFile: NSLocalizedString("プロフィールの引き継ぎファイルを読み込めませんでした。", comment: "")
        case .unsupportedVersion: NSLocalizedString("この引き継ぎファイルには新しいバージョンのアプリが必要です。", comment: "")
        case .emptyProfiles: NSLocalizedString("書き出す猫のプロフィールがありません。", comment: "")
        case .existingSettings: NSLocalizedString("このiPhoneにはもう猫のプロフィールや写真の設定があるため、上書きせずに引き継ぎをやめました。", comment: "")
        case .changedState: NSLocalizedString("読み込んでいる間に、猫のプロフィールや写真の設定が変わりました。もう一度ファイルを選んでください。", comment: "")
        case .notReady: NSLocalizedString("プロフィールの読み込みが終わってから、もう一度お試しください。", comment: "")
        }
    }
}

/// A separate, explicit whitelist. Never encode CatProfile or its PhotoKit IDs
/// directly into a portable document.
struct CatProfileTransfer: Codable, Equatable, Sendable {
    static let maximumBytes = 4_194_304
    let format: String
    let version: Int
    let profiles: [Entry]
    /// Portable random keys and metadata only; never PhotoKit identifiers or pixels.
    var photos: [Photo]? = nil
    /// 11/20: 旅立った日 by profile UUID string, as 保存 carries it. Optional:
    /// a file without it reads as before, and older builds skip it.
    var farewellDays: [String: CatFarewellDay]? = nil

    struct Photo: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let metadata: PhotoMetadata
        let profileIDs: [UUID]
    }

    struct PhotoMetadata: Codable, Equatable, Hashable, Sendable {
        let creationDate: Date
        let width: Int
        let height: Int
        let mediaType: Int
        let duration: Double

        init(creationDate: Date, width: Int, height: Int, mediaType: Int, duration: Double) {
            self.creationDate = Date(timeIntervalSince1970: floor(creationDate.timeIntervalSince1970))
            self.width = width
            self.height = height
            self.mediaType = mediaType
            self.duration = duration
        }

        var isValid: Bool {
            creationDate.timeIntervalSince1970.isFinite
                && creationDate.timeIntervalSince1970 == floor(creationDate.timeIntervalSince1970)
                && width > 0 && height > 0
                && width <= 100_000 && height <= 100_000
                && (mediaType == 1 || mediaType == 2) && duration.isFinite && duration >= 0
        }
    }

    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let name: String
        let dates: CatProfileLifeDates
        let primaryKind: CatLifeReferenceKind?

        init(id: UUID, name: String, dates: CatProfileLifeDates,
             primaryKind: CatLifeReferenceKind?) {
            self.id = id
            self.name = name
            self.dates = dates
            self.primaryKind = primaryKind
        }

        init(_ profile: CatProfile) {
            id = profile.id
            name = profile.displayName
            dates = profile.resolvedLifeDates
            primaryKind = profile.lifeReference?.kind
        }

        func profile(at date: Date) -> CatProfile {
            var profile = CatProfile(id: id, displayName: name, createdAt: date, updatedAt: date)
            profile.setLifeDates(dates, preferredPrimaryKind: primaryKind)
            return profile
        }
    }

    init(profiles: [CatProfile]) throws {
        format = "neko-profile-dates"
        version = 1
        self.profiles = profiles.map(Entry.init)
        try validate()
    }

    init(profiles: [CatProfile], photos: [Photo]) throws {
        format = "neko-profile-dates"
        version = 2
        self.profiles = profiles.map(Entry.init)
        self.photos = photos
        try validate()
    }

    private init(format: String, version: Int, profiles: [Entry], photos: [Photo]?) {
        self.format = format
        self.version = version
        self.profiles = profiles
        self.photos = photos
    }

    /// 11/14: a file brings in at most `CatProfileLimit.maximumLiving` cats,
    /// the first ones in the file's order. The file itself is not changed;
    /// its photos that only belong to cats left out are not offered.
    /// 11/21: a cat whose 旅立った日 the file carries is not a living cat and
    /// is always kept (as CatProfileLimit counts).
    func limitedToCatProfileLimit() -> (transfer: Self, wasLimited: Bool) {
        let departed = Set((farewellDays ?? [:]).keys)
        var living = 0
        let kept = profiles.filter { entry in
            if departed.contains(entry.id.uuidString) { return true }
            living += 1
            return living <= CatProfileLimit.maximumLiving
        }
        guard kept.count < profiles.count else { return (self, false) }
        let keptIDs = Set(kept.map(\.id))
        let keptPhotos = photos.map { all in
            all.compactMap { photo -> Photo? in
                let owners = photo.profileIDs.filter { keptIDs.contains($0) }
                return owners.isEmpty ? nil : Photo(id: photo.id, metadata: photo.metadata, profileIDs: owners)
            }
        }
        var limited = Self(format: format, version: version, profiles: kept, photos: keptPhotos)
        limited.farewellDays = farewellDays?.filter { key in kept.contains { $0.id.uuidString == key.key } }
        return (limited, true)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw CatProfileTransferError.invalidFile }
        let value: Self
        do { value = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw CatProfileTransferError.invalidFile }
        try value.validate()
        return try value.withImportedNames()
    }

    /// 11/20: a name read from a file is new input. It gets the same rule as
    /// a typed one (CatNameText.savingInput): invisible and control
    /// characters out, at most 20 characters. The preview shows the result.
    func withImportedNames() throws -> Self {
        var entries = profiles
        for index in entries.indices {
            guard let name = CatNameText.savingInput(entries[index].name) else {
                throw CatProfileTransferError.invalidFile
            }
            entries[index] = Entry(id: entries[index].id, name: name,
                                   dates: entries[index].dates, primaryKind: entries[index].primaryKind)
        }
        var value = Self(format: format, version: version, profiles: entries, photos: photos)
        // 11/21: the file's 旅立った日 come along (they were dropped here, so
        // a departed cat arrived as a living one).
        value.farewellDays = farewellDays
        try value.validate()
        return value
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw CatProfileTransferError.invalidFile }
        return data
    }

    func validate() throws {
        guard format == "neko-profile-dates" else { throw CatProfileTransferError.invalidFile }
        guard version == 1 || version == 2 else { throw CatProfileTransferError.unsupportedVersion }
        let photos = photos ?? []
        let profileIDs = Set(profiles.map(\.id))
        guard (version == 2 || photos.isEmpty), photos.count <= 10_000,
              Set(photos.map(\.id)).count == photos.count,
              photos.allSatisfy({ $0.metadata.isValid && !$0.profileIDs.isEmpty
                  && Set($0.profileIDs).count == $0.profileIDs.count
                  && Set($0.profileIDs).isSubset(of: profileIDs) }) else {
            throw CatProfileTransferError.invalidFile
        }
        guard !profiles.isEmpty else { throw CatProfileTransferError.emptyProfiles }
        let profileKeys = Set(profiles.map(\.id.uuidString))
        guard (farewellDays ?? [:]).allSatisfy({ profileKeys.contains($0.key) && $0.value.isValid }) else {
            throw CatProfileTransferError.invalidFile
        }
        guard profiles.count <= 100, Set(profiles.map(\.id)).count == profiles.count else {
            throw CatProfileTransferError.invalidFile
        }
        for entry in profiles {
            // Names saved by older builds may be up to 80 characters; kept as they are.
            guard !entry.name.isEmpty, entry.name.count <= CatNameText.storedMaximumCharacters,
                  entry.name == entry.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  Self.valid(entry.dates.birthday), Self.valid(entry.dates.adoptionDay),
                  entry.dates == entry.dates.normalized(),
                  entry.primaryKind.map({ entry.dates.reference(for: $0) != nil }) ??
                    (entry.dates.birthday == nil && entry.dates.adoptionDay == nil) else {
                throw CatProfileTransferError.invalidFile
            }
        }
    }

    private static func valid(_ date: CatLifeDate?) -> Bool {
        guard let date else { return true }
        guard (1...9999).contains(date.year), (1...12).contains(date.month),
              (1...31).contains(date.day) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let resolved = date.date(in: calendar, deviceCalendar: calendar),
              let roundTrip = CatLifeDate(date: resolved, calendar: calendar) else { return false }
        return roundTrip == date
    }

    /// 11/21: what reading this file into `current` really does. The
    /// preview, its result message and `applying` all use this one plan, so
    /// the screen never says a cat is added that is not (one already here,
    /// one the living limit leaves out) or a date changes that does not.
    struct ImportPlan: Equatable, Sendable {
        /// Cats that come in, in the file's order.
        var added: [Entry] = []
        /// Cats of the file already here: never changed by it.
        var alreadyHere: [Entry] = []
        /// Cats the living limit (CatProfileLimit) leaves out.
        var leftOut: [Entry] = []
        /// 旅立った日 that come in: only the added cats'.
        var farewellDays: [String: CatFarewellDay] = [:]
    }

    func importPlan(into current: CatHouseholdIdentityState) -> ImportPlan {
        var plan = ImportPlan()
        // 11/21: a household with cats takes the file's other cats beside
        // its own (a cat added before the file was read no longer blocks
        // it). A cat already here is never changed; the living cats stay
        // within CatProfileLimit, the file's order deciding who comes.
        let present = Set(current.profiles.map(\.id))
        let departedInFile = Set((farewellDays ?? [:]).keys)
        let departedHere = Set((current.farewellDays ?? [:]).keys)
        var living = current.profiles.filter { !departedHere.contains($0.id.uuidString) }.count
        for entry in profiles {
            if present.contains(entry.id) { plan.alreadyHere.append(entry); continue }
            if !departedInFile.contains(entry.id.uuidString) {
                guard living < CatProfileLimit.maximumLiving else { plan.leftOut.append(entry); continue }
                living += 1
            }
            plan.added.append(entry)
        }
        let added = Set(plan.added.map(\.id.uuidString))
        plan.farewellDays = (farewellDays ?? [:]).filter { added.contains($0.key) }
        return plan
    }

    func applying(to current: CatHouseholdIdentityState, expectedRevision: Int,
                  legacyCuration: CatCandidateCurationState = .empty,
                  legacyLifeReference: CatLifeReference? = nil,
                  at date: Date = .now) throws -> CatHouseholdIdentityState {
        try validate()
        guard current.mutationRevision == expectedRevision else {
            throw CatProfileTransferError.changedState
        }
        let existing = current.profiles.map(Entry.init)
        if existing.count == profiles.count,
           Set(existing.map(\.id)) == Set(profiles.map(\.id)),
           profiles.allSatisfy({ entry in existing.contains(entry) }) {
            return current // Re-reading the same file never duplicates or clears settings.
        }
        // Settings from before cat profiles are never guessed into cats.
        guard legacyCuration.sourceAlbumIdentifier == nil, legacyCuration.excludedAssets.isEmpty,
              legacyLifeReference == nil,
              current.legacyUnscoped?.lifeReference == nil,
              current.legacyUnscoped?.sourceAlbumIdentifier == nil,
              current.legacyUnscoped?.legacyExcludedAssetIdentifiers.isEmpty != false,
              !current.profiles.isEmpty || (current.memberships.isEmpty && current.globalExcludedAssets.isEmpty) else {
            throw CatProfileTransferError.existingSettings
        }
        let plan = importPlan(into: current)
        var proposed = current
        for entry in plan.added {
            proposed.upsertProfile(entry.profile(at: date), at: date)
        }
        if !plan.farewellDays.isEmpty {
            // Only for cats this file brought; a day recorded here stays.
            proposed.farewellDays = (proposed.farewellDays ?? [:]).merging(plan.farewellDays) { here, _ in here }
            proposed = proposed.normalized()
        }
        return proposed
    }
}

struct CatProfileImportPreview: Identifiable {
    let id = UUID()
    let transfer: CatProfileTransfer
    let expectedIdentityRevision: Int
    let expectedCurationRevision: Int
    let expectedLegacyReference: CatLifeReference?
    let isUnchanged: Bool
    /// The file had more cats than can be added; the first ones are shown.
    var wasLimited = false
    /// 11/21: what the import really does (CatProfileTransfer.importPlan):
    /// the screen lists only the cats it adds.
    var plan = CatProfileTransfer.ImportPlan()
    var photoCandidates: [UUID: [CatProfileTransferCandidate]] = [:]
    /// Empty by default, even when exactly one metadata candidate exists.
    var selectedPhotoIdentifiers: [UUID: String] = [:]
}

struct CatProfileTransferCandidate: Identifiable, Equatable {
    let localIdentifier: String
    let metadata: CatProfileTransfer.PhotoMetadata
    var id: String { localIdentifier }
}

extension CatProfileTransfer {
    /// Selection is explicit. Revalidate against the current permitted library;
    /// metadata matches are candidates, never proof of identity.
    func applyingConfirmedPhotos(to proposed: CatHouseholdIdentityState,
                                 selections: [UUID: String],
                                 candidates: [CatProfileTransferCandidate],
                                 at date: Date = .now) throws -> CatHouseholdIdentityState {
        try validate()
        let entries = photos ?? []
        guard Set(selections.keys).isSubset(of: Set(entries.map(\.id))),
              Set(selections.values).count == selections.count else {
            throw CatProfileTransferError.invalidFile
        }
        var result = proposed
        for photo in entries {
            guard let identifier = selections[photo.id] else { continue }
            let matching = candidates.filter { $0.localIdentifier == identifier && $0.metadata == photo.metadata }
            guard matching.count == 1 else { throw CatProfileTransferError.changedState }
            guard !result.globalExcludedAssets.contains(where: { $0.localIdentifier == identifier }) else {
                throw CatProfileTransferError.existingSettings
            }
            // 11/21: a cat the file had but the household could not take
            // (the living limit) gets no photos; the others still do. The
            // revision check on saving still stops an import over changes.
            for profileID in photo.profileIDs where result.profiles.contains(where: { $0.id == profileID }) {
                let decision = result.membershipDecision(for: identifier, profileID: profileID)
                guard decision != .excluded else { throw CatProfileTransferError.existingSettings }
                if decision == .included { continue }
                result.setManualMembership(assetLocalIdentifier: identifier, profileID: profileID,
                                           decision: .included, at: date)
            }
        }
        return result
    }
}
