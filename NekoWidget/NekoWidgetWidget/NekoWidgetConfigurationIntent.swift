import AppIntents
import Foundation

/// A stable, per-widget photo-source identifier.
///
/// Keep this as an `AppEntity` instead of a closed enum so future sources can
/// come from App Group state or a backend without changing the configuration
/// intent's parameter type. WidgetKit persists the entity ID independently for
/// every widget instance placed on the Home Screen.
struct WidgetPhotoSource: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "表示する写真"
    static let defaultQuery = WidgetPhotoSourceQuery()

    static let personalLibraryID = "personal-library"
    static let officialWindow = WidgetPhotoSource(
        id: OfficialWindowCatalog.sourceID,
        name: NSLocalizedString("どこかの猫", comment: ""),
        detail: NSLocalizedString("運営から届く猫の写真", comment: "")
    )
    static let familyWindowIDPrefix = "family-window:"
    static func publicWindow(_ definition: PublicWindowDefinition) -> WidgetPhotoSource {
        WidgetPhotoSource(id: definition.widgetSourceID,
                          name: definition.displayName, detail: definition.subtitle)
    }
    static let personalLibrary = WidgetPhotoSource(
        id: personalLibraryID,
        name: NSLocalizedString("このiPhoneの猫写真", comment: ""),
        detail: NSLocalizedString("くもりのまど", comment: "")
    )
    static let familyWindowID = "family-window"

    /// 1/2: the newest slip of 猫おみくじ. Listed only while a slip is kept and
    /// the way in is on. A Widget that chose it before the slips went keeps
    /// the same shape as a window that ended: never nil, which WidgetKit
    /// would turn into this iPhone's photos.
    static func omikuji(enabled: Bool = OmikujiInlet.isEnabled,
                        store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> WidgetPhotoSource {
        guard OmikujiInlet.newestSlip(enabled: enabled, store: store) != nil else {
            return WidgetPhotoSource(id: OmikujiInlet.widgetSourceID, name: NSLocalizedString("前のまど", comment: ""),
                                     detail: NSLocalizedString("別のまどを選んでください", comment: ""))
        }
        return WidgetPhotoSource(id: OmikujiInlet.widgetSourceID, name: NSLocalizedString("猫おみくじ", comment: ""),
                                 detail: NSLocalizedString("このまどに届いた最新の一枚", comment: ""))
    }

    static func omikujiSources(enabled: Bool = OmikujiInlet.isEnabled,
                               store: OmikujiSlipStore? = OmikujiSlipStore.shared) -> [WidgetPhotoSource] {
        OmikujiInlet.newestSlip(enabled: enabled, store: store) == nil ? [] : [omikuji(enabled: enabled, store: store)]
    }
    static var familyWindow: WidgetPhotoSource {
        let legacyEntry = PrivateWindowCatalogStore.legacyWidgetEntry()
        return WidgetPhotoSource(
            id: familyWindowID,
            name: legacyEntry?.displayName
                ?? SharedContainer.familyWidgetWindowDisplayName(),
            detail: NSLocalizedString("このまどに届いた最新の一枚", comment: "")
        )
    }

    static func familyWindow(_ entry: PrivateWindowCatalogEntry) -> WidgetPhotoSource {
        WidgetPhotoSource(
            id: familyWindowIDPrefix + entry.localWindowID,
            name: entry.displayName,
            detail: NSLocalizedString("このまどに届いた最新の一枚", comment: "")
        )
    }

    static func isFamilyWindowSourceID(_ id: String) -> Bool {
        id == familyWindowID || localWindowID(from: id) != nil
    }

    /// `family-window` remains the Build 40 compatibility ID and resolves to
    /// the first catalog slot that received Build 40's one legacy directory.
    /// New widget instances persist a concrete local window ID. Neither form
    /// follows the app's mutable active-window selection.
    static func localWindowID(from sourceID: String) -> String? {
        guard sourceID.hasPrefix(familyWindowIDPrefix) else {
            return sourceID == familyWindowID
                ? PrivateWindowCatalogStore.legacyWidgetEntry()?.localWindowID
                : nil
        }
        let value = String(sourceID.dropFirst(familyWindowIDPrefix.count))
        guard let uuid = UUID(uuidString: value),
              uuid.uuidString.lowercased() == value.lowercased()
        else { return nil }
        return value.lowercased()
    }

    static func resolvedSource(id: String) -> WidgetPhotoSource? {
        if id == OmikujiInlet.widgetSourceID { return omikuji() }
        if id.hasPrefix(CloudyWindowStore.profilePrefix) {
            let profileID = String(id.dropFirst(CloudyWindowStore.profilePrefix.count))
            if let profile = CloudyWindowStore.shared.profiles().first(where: { $0.id == profileID }) {
                return WidgetPhotoSource(id: id, name: profile.name, detail: NSLocalizedString("この子のくもりのまど", comment: ""))
            }
            return WidgetPhotoSource(id: id, name: NSLocalizedString("前のまど", comment: ""), detail: NSLocalizedString("別のまどを選んでください", comment: ""))
        }
        if let windowID = PublicWindowDefinition.windowID(from: id) {
            if let definition = OfficialWindowConfiguration.definition(for: windowID) {
                return publicWindow(definition)
            }
            // A retired public source must never become the personal-library default.
            return WidgetPhotoSource(id: id, name: NSLocalizedString("前のまど", comment: ""), detail: NSLocalizedString("別のまどを選んでください", comment: ""))
        }
        if id == personalLibraryID { return .personalLibrary }
        if id == familyWindowID { return .familyWindow }
        if let groupWindowID = GroupWidgetCache.windowID(fromSourceID: id) {
            // Same rule as a removed two-person window: never fall back to
            // this iPhone's personal photos.
            guard let entry = GroupWidgetCache.entry(windowID: groupWindowID) else {
                // 11/20: only a window the app saw go is called ended; a copy
                // not written yet (a reinstall) keeps the group's own detail.
                guard GroupWidgetCache.missingEntry(windowID: groupWindowID) == .ended else {
                    return WidgetPhotoSource(id: id, name: NSLocalizedString("まど", comment: ""), detail: NSLocalizedString("このまどに届いた最新の一枚", comment: ""))
                }
                return WidgetPhotoSource(id: id, name: NSLocalizedString("前のまど", comment: ""), detail: NSLocalizedString("別のまどを選んでください", comment: ""))
            }
            return groupWindow(entry)
        }
        guard let localWindowID = localWindowID(from: id) else { return nil }
        if let entry = PrivateWindowCatalogStore.widgetEntries().first(where: {
            $0.localWindowID == localWindowID
        }) {
            return familyWindow(entry)
        }
        // WidgetKit can ask for an entity after its window was removed. Keep a
        // family-shaped tombstone instead of returning nil: nil is also the
        // new-widget default and would otherwise retarget an existing Widget
        // to this iPhone's personal photos.
        return WidgetPhotoSource(
            id: id,
            name: NSLocalizedString("前のまど", comment: ""),
            detail: NSLocalizedString("別のまどを選んでください", comment: "")
        )
    }

    static func familyWindowExists(for sourceID: String) -> Bool {
        if sourceID == familyWindowID {
            return legacyWidgetEntryExists
        }
        guard let localWindowID = localWindowID(from: sourceID) else { return false }
        return PrivateWindowCatalogStore.widgetEntries().contains {
            $0.localWindowID == localWindowID
        }
    }

    private static var legacyWidgetEntryExists: Bool {
        PrivateWindowCatalogStore.legacyWidgetEntry() != nil
    }

    /// Add future selectable sources here, or replace this with App Group data.
    /// Existing widget instances continue to resolve by their stable `id`.
    /// The windows people share come first, then this iPhone's photos, then
    /// public windows. A new widget still starts on this iPhone's photos
    /// (`defaultResult`), so reordering never changes an existing choice.
    static var availableSources: [WidgetPhotoSource] {
        // Group windows the app has verified and kept on this iPhone.
        var sources: [WidgetPhotoSource] = GroupWidgetCache.entries().map(groupWindow)
        // Builds with group windows on show no two-person window anywhere.
        if familyWindowSourceIsEnabled && !GroupWidgetCache.groupWindowsAreOn {
            let windows = PrivateWindowCatalogStore.widgetEntries()
            if windows.isEmpty {
                if sources.isEmpty { sources.append(.familyWindow) }
            } else {
                sources.append(contentsOf: windows.map(familyWindow))
            }
        }
        sources.append(.personalLibrary)
        sources.append(contentsOf: CloudyWindowStore.shared.profiles().map {
            WidgetPhotoSource(id: CloudyWindowStore.profilePrefix + $0.id, name: $0.name, detail: NSLocalizedString("この子のくもりのまど", comment: ""))
        })
        sources.append(contentsOf: OfficialWindowConfiguration.definitions
            .filter { $0.endpoint != nil }
            .map(publicWindow))
        // 1/2: 猫おみくじ, last, and only once a slip is kept.
        sources.append(contentsOf: omikujiSources())
        return sources
    }

    static func groupWindow(_ entry: GroupWidgetCache.Entry) -> WidgetPhotoSource {
        WidgetPhotoSource(
            id: GroupWidgetCache.sourceID(windowID: entry.windowID),
            name: entry.windowName,
            detail: NSLocalizedString("このまどに届いた最新の一枚", comment: "")
        )
    }

    static var familyWindowSourceIsEnabled: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        return explicitFlag(info["SharingFeatureEnabled"])
            && explicitFlag(info["SharingMediaEnabled"])
    }

    private static func explicitFlag(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return ["1", "true", "yes"].contains(string.lowercased())
        }
        return false
    }

    let id: String
    let name: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(detail)"
        )
    }
}

struct WidgetPhotoSourceQuery: EntityQuery {
    func entities(for identifiers: [WidgetPhotoSource.ID]) async throws -> [WidgetPhotoSource] {
        identifiers.compactMap(WidgetPhotoSource.resolvedSource(id:))
    }

    func suggestedEntities() async throws -> [WidgetPhotoSource] {
        WidgetPhotoSource.availableSources
    }

    func defaultResult() async -> WidgetPhotoSource? {
        .personalLibrary
    }
}

/// Configuration is intentionally separate from `ToggleWidgetLikeIntent`.
/// This intent selects what a widget instance displays; the toggle intent is a
/// private action performed by the paw button on an already-resolved entry.
struct NekoWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "表示する写真を選ぶ"
    static var description = IntentDescription(
        "このiPhoneの猫写真か、まどに届いた写真を選びます。"
    )
    // This intent belongs to WidgetKit's edit UI, not Siri or Shortcuts.
    static var isDiscoverable = false

    // WidgetConfigurationIntent parameters must be optional. WidgetKit uses
    // the query's default result for a newly placed widget; the provider also
    // resolves nil to the one source available in Build 6.
    @Parameter(title: "表示する写真")
    var photoSource: WidgetPhotoSource?

    init() {}

    init(photoSource: WidgetPhotoSource) {
        self.photoSource = photoSource
    }
}
