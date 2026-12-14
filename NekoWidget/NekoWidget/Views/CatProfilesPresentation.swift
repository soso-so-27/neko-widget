import CoreGraphics
import Foundation

enum CatIndividualRecognitionCopy {
    static let unavailable = NSLocalizedString("どの猫が写っているかは、いまは自動では見分けられません。", comment: "")
}

enum CatProfileBoundingBoxSelector {
    static let minimumIntersectionOverUnion = 0.35

    /// Returns a box only when the membership identifies a current cat, or
    /// when the detector itself says the photo contains at most one cat.
    /// A multi-cat photo without a subject remains unclassified.
    static func select(
        from boundingBoxes: [NormalizedRect],
        detectedCatCount: Int,
        subjectBoundingBox: NormalizedRect?
    ) -> NormalizedRect? {
        if let subjectBoundingBox {
            let candidate = boundingBoxes.max {
                intersectionOverUnion($0, subjectBoundingBox)
                    < intersectionOverUnion($1, subjectBoundingBox)
            }
            guard let candidate,
                  intersectionOverUnion(candidate, subjectBoundingBox)
                    >= minimumIntersectionOverUnion else { return nil }
            return candidate
        }
        guard detectedCatCount <= 1, boundingBoxes.count == 1 else {
            return nil
        }
        return boundingBoxes[0]
    }

    private static func intersectionOverUnion(
        _ lhs: NormalizedRect,
        _ rhs: NormalizedRect
    ) -> Double {
        let intersection = lhs.cgRect.intersection(rhs.cgRect)
        guard !intersection.isNull else { return 0 }
        let intersectionArea = Double(intersection.width * intersection.height)
        let union = lhs.area + rhs.area - intersectionArea
        return union > 0 ? intersectionArea / union : 0
    }
}

/// UI-only identifier for the optional household-cat scope. The app always
/// starts in `everyone`; creating profiles is an enhancement, never an
/// onboarding requirement.
enum CatProfileScopePresentation: Hashable, Identifiable {
    case everyone
    case profile(String)

    var id: String {
        switch self {
        case .everyone: "everyone"
        case let .profile(identifier): "profile:\(identifier)"
        }
    }
}

enum CatProfileLifeReferenceKindPresentation: String, CaseIterable, Identifiable {
    case birthday
    case adoptionDay

    var id: Self { self }

    var title: String {
        switch self {
        case .birthday: NSLocalizedString("誕生日", comment: "")
        case .adoptionDay: NSLocalizedString("迎えた日", comment: "")
        }
    }
}

struct CatProfileLifeReferencePresentation: Equatable {
    var kind: CatProfileLifeReferenceKindPresentation
    var date: Date
    var isApproximate: Bool
}

struct CatProfileLifeDatesPresentation: Equatable {
    var birthday: CatProfileLifeReferencePresentation?
    var adoptionDay: CatProfileLifeReferencePresentation?
    var primaryKind: CatProfileLifeReferenceKindPresentation?

    var hasBothDates: Bool { birthday != nil && adoptionDay != nil }
}

struct CatProfilePhotoPresentation: Identifiable, Equatable {
    var localIdentifier: String
    var creationDate: Date?
    var catBoundingBox: CGRect?
    /// A photo can belong to multiple cats. These are explicit assignments.
    var assignedProfileIdentifiers: Set<String>
    var detectedCatCount: Int
    /// 11/14 確かな猫 (CatPickTier) for the app's own cover pick; lists show
    /// every photo regardless.
    var isConfidentCat: Bool

    var id: String { localIdentifier }

    init(
        localIdentifier: String,
        creationDate: Date? = nil,
        catBoundingBox: CGRect? = nil,
        assignedProfileIdentifiers: Set<String> = [],
        detectedCatCount: Int = 1,
        isConfidentCat: Bool = true
    ) {
        self.localIdentifier = localIdentifier
        self.creationDate = creationDate
        self.catBoundingBox = catBoundingBox
        self.assignedProfileIdentifiers = assignedProfileIdentifiers
        self.detectedCatCount = max(1, detectedCatCount)
        self.isConfidentCat = isConfidentCat
    }
}

struct CatProfilePhotoAlbumOptionPresentation: Identifiable, Equatable {
    var identifier: String
    var title: String
    var accessiblePhotoCount: Int

    var id: String { identifier }
}

struct CatProfilePhotoAlbumLinkPresentation: Equatable {
    var identifier: String
    var title: String?
    var accessiblePhotoCount: Int?
    var profilePhotoCount: Int
    var isAvailable: Bool

    var displayTitle: String { title ?? NSLocalizedString("見つからないアルバム", comment: "") }

    init(
        identifier: String,
        title: String?,
        accessiblePhotoCount: Int?,
        profilePhotoCount: Int,
        isAvailable: Bool = true
    ) {
        self.identifier = identifier
        self.title = title
        self.accessiblePhotoCount = accessiblePhotoCount
        self.profilePhotoCount = profilePhotoCount
        self.isAvailable = isAvailable
    }
}

struct CatProfilePresentation: Identifiable, Equatable {
    var identifier: String
    var name: String?
    var coverPhoto: CatProfilePhotoPresentation?
    var confirmedPhotos: [CatProfilePhotoPresentation]
    /// Every current library candidate not already confirmed for this profile.
    /// It intentionally includes photos assigned to another profile so a
    /// two-cat photo can be added from either cat's page.
    var manualCandidatePhotos: [CatProfilePhotoPresentation] = []
    var lifeReference: CatProfileLifeReferencePresentation?
    var photoAlbumLink: CatProfilePhotoAlbumLinkPresentation? = nil
    var lifeDates: CatProfileLifeDatesPresentation = .init()
    var keyPhotoIdentifier: String? = nil
    /// Photos the user said are not this cat (「この子ではない」). The key
    /// photo picker leaves them out of 「ほかの猫の写真」.
    var excludedPhotoIdentifiers: Set<String> = []
    /// 11/13: the household's only cat profile, so every detected cat photo
    /// already counts as this cat's photo (CatHouseholdIdentityState
    /// .effectiveAssetIdentifiers). Its pages do not ask to sort photos.
    var countsEveryDetectedCatPhoto = false

    var id: String { identifier }

    /// 「この子の写真を追加」 is shown unless the single-cat rule already
    /// counts every detected cat photo and nothing is left to add.
    var offersAddingPhotos: Bool {
        !countsEveryDetectedCatPhoto || !otherKeyPhotoCandidates.isEmpty
    }

    /// The key photo picker's 「ほかの猫の写真」: every other detected cat
    /// photo, newest first, without the ones excluded for this cat
    /// (household-wide exclusions are never candidates).
    var otherKeyPhotoCandidates: [CatProfilePhotoPresentation] {
        guard !excludedPhotoIdentifiers.isEmpty else { return manualCandidatePhotos }
        return manualCandidatePhotos.filter { !excludedPhotoIdentifiers.contains($0.localIdentifier) }
    }

    /// Whether the key photo can be chosen at all: any photo of this cat or
    /// any other detected cat photo.
    var hasKeyPhotoChoices: Bool {
        !confirmedPhotos.isEmpty
            || manualCandidatePhotos.contains { !excludedPhotoIdentifiers.contains($0.localIdentifier) }
    }

    var displayName: String {
        guard let normalized = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalized.isEmpty else {
            return NSLocalizedString("名前未設定", comment: "")
        }
        return normalized
    }

    var confirmedPhotoCount: Int { confirmedPhotos.count }
}

struct LegacyExcludedCatPhotoPresentation: Identifiable, Equatable {
    var localIdentifier: String
    var creationDate: Date?
    var id: String { localIdentifier }
}

/// Count-only diagnostics for the active normalized bounding-box posture
/// policy. Feature vectors, profile names, and PhotoKit identifiers never
/// cross this presentation boundary.
struct CatPostureDiagnosticsPresentation: Equatable {
    var targetPhotoCount: Int
    var validBoxPhotoCount: Int
    var classifiedPhotoCount: Int
    var fullyUnclassifiedPhotoCount: Int
    var missingBoxPhotoCount: Int
    var multiAlbumPhotoCount: Int
    var sleepingPhotoCount: Int
    var curledPhotoCount: Int
    var sittingPhotoCount: Int

    init(
        targetPhotoCount: Int = 0,
        validBoxPhotoCount: Int = 0,
        classifiedPhotoCount: Int = 0,
        fullyUnclassifiedPhotoCount: Int = 0,
        missingBoxPhotoCount: Int = 0,
        multiAlbumPhotoCount: Int = 0,
        sleepingPhotoCount: Int = 0,
        curledPhotoCount: Int = 0,
        sittingPhotoCount: Int = 0
    ) {
        self.targetPhotoCount = max(0, targetPhotoCount)
        self.validBoxPhotoCount = max(0, validBoxPhotoCount)
        self.classifiedPhotoCount = max(0, classifiedPhotoCount)
        self.fullyUnclassifiedPhotoCount = max(0, fullyUnclassifiedPhotoCount)
        self.missingBoxPhotoCount = max(0, missingBoxPhotoCount)
        self.multiAlbumPhotoCount = max(0, multiAlbumPhotoCount)
        self.sleepingPhotoCount = max(0, sleepingPhotoCount)
        self.curledPhotoCount = max(0, curledPhotoCount)
        self.sittingPhotoCount = max(0, sittingPhotoCount)
    }

    var state: CatPostureDiagnosticsStatePresentation {
        if targetPhotoCount == 0 { return .noTargets }
        if missingBoxPhotoCount > 0 { return .completedWithMissingBoxes }
        return .completed
    }

    var statusTitle: String {
        switch state {
        case .noTargets: NSLocalizedString("確認する猫候補がありません", comment: "")
        case .completed: NSLocalizedString("姿勢分類は完了しています", comment: "")
        case .completedWithMissingBoxes: NSLocalizedString("姿勢分類は完了しています", comment: "")
        }
    }

    var statusDetail: String {
        switch state {
        case .noTargets:
            NSLocalizedString("猫候補の写真が見つかると、ここに分類状況が表示されます。", comment: "")
        case .completed:
            NSLocalizedString("保存した猫の写真から選んでいます。探し直す必要はありません。", comment: "")
        case .completedWithMissingBoxes:
            String(format: NSLocalizedString("保存済みの検出枠がある写真を分類しました。検出枠のない %@枚だけは対象外です。", comment: ""), "\(missingBoxPhotoCount.formatted())")
        }
    }
}

enum CatPostureDiagnosticsStatePresentation: Equatable {
    case noTargets
    case completed
    case completedWithMissingBoxes
}

enum CatProfileTimeGroupingPresentation: Equatable {
    case calendarYears
    case age(reference: CatProfileLifeReferencePresentation)
    case yearsTogether(reference: CatProfileLifeReferencePresentation)
}

struct CatProfileTimePolicyPresentation: Equatable {
    var grouping: CatProfileTimeGroupingPresentation
    /// Growth comparisons must never mix cats with different life references.
    var showsGrowthComparison: Bool
}

struct CatProfilesPresentation: Equatable {
    var profiles: [CatProfilePresentation]
    var photoAlbumOptions: [CatProfilePhotoAlbumOptionPresentation]
    var unassignedPhotos: [CatProfilePhotoPresentation]
    var legacyExcludedPhotos: [LegacyExcludedCatPhotoPresentation]
    /// Build 13's one household-wide date. It is offered only while creating
    /// the first profile and is never silently copied to every cat.
    var legacyLifeReference: CatProfileLifeReferencePresentation?
    var postureDiagnostics: CatPostureDiagnosticsPresentation

    init(
        profiles: [CatProfilePresentation] = [],
        photoAlbumOptions: [CatProfilePhotoAlbumOptionPresentation] = [],
        unassignedPhotos: [CatProfilePhotoPresentation] = [],
        legacyExcludedPhotos: [LegacyExcludedCatPhotoPresentation] = [],
        legacyLifeReference: CatProfileLifeReferencePresentation? = nil,
        postureDiagnostics: CatPostureDiagnosticsPresentation = .init()
    ) {
        self.profiles = profiles
        self.photoAlbumOptions = photoAlbumOptions
        self.unassignedPhotos = unassignedPhotos
        self.legacyExcludedPhotos = legacyExcludedPhotos
        self.legacyLifeReference = legacyLifeReference
        self.postureDiagnostics = postureDiagnostics
    }

    var availableScopes: [CatProfileScopePresentation] {
        [.everyone] + profiles.map { .profile($0.identifier) }
    }

    /// A new cat may appear in a photo already assigned to another cat. The
    /// picker therefore includes both pools, once per photo, without a top-12
    /// truncation or an assumed single-cat restriction.
    var profileCreationPhotos: [CatProfilePhotoPresentation] {
        var seen = Set<String>()
        return (unassignedPhotos + profiles.flatMap(\.confirmedPhotos))
            .filter { seen.insert($0.localIdentifier).inserted }
            .sorted {
                let lhs = $0.creationDate ?? .distantPast
                let rhs = $1.creationDate ?? .distantPast
                return lhs == rhs ? $0.localIdentifier < $1.localIdentifier : lhs > rhs
            }
    }

    func profile(identifier: String) -> CatProfilePresentation? {
        profiles.first { $0.identifier == identifier }
    }

    /// Album and Widget callers can use this when a saved profile source was
    /// deleted. Falling back to everyone avoids an empty or broken surface.
    func normalizedScope(
        _ proposedScope: CatProfileScopePresentation
    ) -> CatProfileScopePresentation {
        availableScopes.contains(proposedScope) ? proposedScope : .everyone
    }

    /// `everyone` remains calendar-based. Its household comparison is built
    /// separately and makes no individual-cat claim; this policy controls only
    /// the selected profile's explicitly sourced growth comparison.
    func timePolicy(
        for scope: CatProfileScopePresentation
    ) -> CatProfileTimePolicyPresentation {
        guard case let .profile(identifier) = scope,
              let profile = profile(identifier: identifier) else {
            return CatProfileTimePolicyPresentation(
                grouping: .calendarYears,
                showsGrowthComparison: false
            )
        }

        guard let reference = profile.lifeReference else {
            return CatProfileTimePolicyPresentation(
                grouping: .calendarYears,
                showsGrowthComparison: true
            )
        }
        switch reference.kind {
        case .birthday:
            return CatProfileTimePolicyPresentation(
                grouping: .age(reference: reference),
                showsGrowthComparison: true
            )
        case .adoptionDay:
            return CatProfileTimePolicyPresentation(
                grouping: .yearsTogether(reference: reference),
                showsGrowthComparison: true
            )
        }
    }
}

struct CatProfileDraftPresentation: Equatable {
    var name = ""
    var lifeReference: CatProfileLifeReferencePresentation?
    var referencePhotoIdentifier: String?
}

enum CatProfileBatchAssignmentStatePresentation: Equatable {
    case none
    case some
    case all
}

/// Pure batch-edit state used by the assignment sheet. Keeping assignments
/// per photo prevents a mixed selection from silently losing a cat that was
/// assigned to only some of the selected photos.
struct CatPhotoAssignmentBatchPresentation: Equatable {
    let photoIdentifiers: [String]
    private(set) var assignmentsByPhotoIdentifier: [String: Set<String>]

    init(
        photoIdentifiers: [String],
        initialAssignmentsByPhotoIdentifier: [String: Set<String>]
    ) {
        var seen = Set<String>()
        let normalizedIdentifiers = photoIdentifiers.filter { seen.insert($0).inserted }
        self.photoIdentifiers = normalizedIdentifiers
        assignmentsByPhotoIdentifier = Dictionary(
            uniqueKeysWithValues: normalizedIdentifiers.map {
                ($0, initialAssignmentsByPhotoIdentifier[$0] ?? Set<String>())
            }
        )
    }

    func state(
        for profileIdentifier: String
    ) -> CatProfileBatchAssignmentStatePresentation {
        let assignedCount = photoIdentifiers.reduce(into: 0) { count, photoIdentifier in
            if assignmentsByPhotoIdentifier[photoIdentifier]?
                .contains(profileIdentifier) == true {
                count += 1
            }
        }
        if assignedCount == 0 { return .none }
        if assignedCount == photoIdentifiers.count { return .all }
        return .some
    }

    mutating func toggle(profileIdentifier: String) {
        let shouldAssignToAll = state(for: profileIdentifier) != .all
        for photoIdentifier in photoIdentifiers {
            var assignments = assignmentsByPhotoIdentifier[photoIdentifier] ?? []
            if shouldAssignToAll {
                assignments.insert(profileIdentifier)
            } else {
                assignments.remove(profileIdentifier)
            }
            assignmentsByPhotoIdentifier[photoIdentifier] = assignments
        }
    }
}
