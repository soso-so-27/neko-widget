import Foundation
import WidgetKit

enum FamilyWidgetHeartStatus: Equatable, Sendable {
    case hidden
    case ready
    case pending
    case serverAccepted
}

/// Timeline entries carry image references and bounded optional text, never
/// decoded images. WidgetKit may render
/// every future entry while accepting a timeline, so the provider also bounds
/// each timeline to two entries instead of relying on lazy view evaluation.
struct GroupWindowPhotoReference: Equatable, Sendable {
    let windowID: String
    let photoID: String
    /// 「ママから・12月8日」 for Medium and Large; Small uses `senderName` only.
    let senderLine: String?
    let senderName: String?
    let caption: String?
    /// The app omits the sender on this iPhone's own photos.
    var isOwn: Bool { senderLine == nil }
}

struct NekoWidgetEntry: TimelineEntry {
    let date: Date
    let localIdentifier: String?
    let cacheFilename: String?
    let imageVariant: WidgetImageVariant?
    let photoSourceIdentifier: String
    let familySourceDigest: String?
    let usesFamilySpecificImage: Bool
    let windowDisplayName: String
    let isLiked: Bool
    let isLikeInteractionEnabled: Bool
    let isBookmarked: Bool
    let isBookmarkInteractionEnabled: Bool
    let familyHeartStatus: FamilyWidgetHeartStatus
    let familyActionsRequireApp: Bool
    let emptyStateReason: WidgetEmptyStateReason
    var familyCaption: String? = nil
    var officialPhoto: OfficialCatPhoto? = nil
    var personalRediscoveryAction: PersonalRediscoveryAction = .unavailable
    var personalSelectionPaused: Bool = false
    var cloudyWindowSelection: CloudyWindowSelection? = nil
    /// The group window photo this entry shows, for its heart button.
    var groupWindowPhoto: GroupWindowPhotoReference? = nil
    /// This iPhone's photos and the cloudy windows: why nothing is shown,
    /// as far as the extension knows (11/14).
    var personalStuckState: WidgetStuckState? = nil
    /// 1/2: the 猫おみくじ slip this entry shows (the id only; the view cuts
    /// the picture). Nil for every other source.
    var omikujiSlipID: String? = nil
    /// 1/2: the kept slips cannot be read now (before the first unlock after
    /// a restart): the Widget shows the slip's plain ground, not a window
    /// that ended.
    var omikujiIsUnreadable: Bool = false

    /// 猫おみくじ's entry: the newest slip; the plain ground while the slips
    /// cannot be read; or the face of a window that ended.
    static func omikuji(at date: Date, imageVariant: WidgetImageVariant?,
                        kept: OmikujiInlet.Kept = OmikujiInlet.kept()) -> NekoWidgetEntry {
        var entry = empty(at: date, imageVariant: imageVariant,
                          photoSourceIdentifier: OmikujiInlet.widgetSourceID,
                          windowDisplayName: NSLocalizedString("猫おみくじ", comment: ""),
                          emptyStateReason: kept == .nothing ? .sourceUnavailable : .waiting)
        switch kept {
        case let .newest(slip): entry.omikujiSlipID = slip.rawValue
        case .unreadable: entry.omikujiIsUnreadable = true
        case .nothing: break
        }
        return entry
    }

    /// 猫おみくじ has its own face for this entry (a slip, or the plain ground).
    var showsOmikujiFace: Bool {
        photoSourceIdentifier == OmikujiInlet.widgetSourceID && (omikujiSlipID != nil || omikujiIsUnreadable)
    }

    static func empty(
        at date: Date,
        imageVariant: WidgetImageVariant? = nil,
        photoSourceIdentifier: String = WidgetPhotoSource.personalLibraryID,
        windowDisplayName: String = PrivateWindowDisplayName.fallback,
        emptyStateReason: WidgetEmptyStateReason = .waiting
    ) -> NekoWidgetEntry {
        NekoWidgetEntry(
            date: date,
            localIdentifier: nil,
            cacheFilename: nil,
            imageVariant: imageVariant,
            photoSourceIdentifier: photoSourceIdentifier,
            familySourceDigest: nil,
            usesFamilySpecificImage: false,
            windowDisplayName: windowDisplayName,
            isLiked: false,
            isLikeInteractionEnabled: false,
            isBookmarked: false,
            isBookmarkInteractionEnabled: false,
            familyHeartStatus: .hidden,
            familyActionsRequireApp: false,
            emptyStateReason: emptyStateReason
        )
    }

    /// An empty personal or cloudy entry that says why (11/14). A deleted
    /// cat keeps `.sourceUnavailable`, so a tap still opens the photo tab.
    static func stuck(
        _ state: WidgetStuckState,
        at date: Date,
        imageVariant: WidgetImageVariant?,
        photoSourceIdentifier: String = WidgetPhotoSource.personalLibraryID
    ) -> NekoWidgetEntry {
        var entry = empty(at: date, imageVariant: imageVariant,
                          photoSourceIdentifier: photoSourceIdentifier,
                          emptyStateReason: state == .catRemoved ? .sourceUnavailable : .needsApp)
        entry.personalStuckState = state
        return entry
    }

    var photoURL: URL? {
        if photoSourceIdentifier == OmikujiInlet.widgetSourceID {
            return omikujiSlipID == nil ? nil : OmikujiLink.latestURL
        }
        if let cloudyWindowSelection, cloudyWindowSelection.revealedAt == nil { return nil }
        if let selection = cloudyWindowSelection, selection.albumPeriod != nil {
            return CloudyWindowAlbumRoute(selectionID: selection.id).url
        }
        if let groupWindowID = GroupWidgetCache.windowID(fromSourceID: photoSourceIdentifier) {
            // 11/7: with the shown photo, so the app opens that photo.
            return GroupWidgetCache.openURL(windowID: groupWindowID, photoID: groupWindowPhoto?.photoID)
        }
        if let windowID = PublicWindowDefinition.windowID(from: photoSourceIdentifier) {
            return OfficialWindowRoute(windowID: windowID, photoID: officialPhoto?.id).url
        }
        if WidgetPhotoSource.isFamilyWindowSourceID(photoSourceIdentifier) {
            guard emptyStateReason != .sourceUnavailable else { return nil }
            guard let localWindowID = WidgetPhotoSource.localWindowID(
                from: photoSourceIdentifier
            )
            else {
                // A persisted Build-40 Widget can render its legacy cache
                // before the upgraded host has created the window catalog.
                // Keep the non-action photo tap useful; exact memory actions
                // remain hidden until a stable local window ID is available.
                return DeepLink.familyWindow()
            }
            if let familySourceDigest,
               let exactPhotoURL = DeepLink.familyWindowPhoto(
                   localWindowID: localWindowID,
                   sourceDigest: familySourceDigest
               ) {
                return exactPhotoURL
            }
            return DeepLink.familyWindow(localWindowID: localWindowID)
        }
        // This iPhone's photos and the cloudy windows: with nothing to open
        // (preparing, unavailable, or the cat was deleted), the photo tab (E3).
        guard emptyStateReason != .sourceUnavailable else { return PhotosTabRoute.url }
        guard let localIdentifier else { return PhotosTabRoute.url }
        return DeepLink.photo(localIdentifier: localIdentifier, shownAt: date)
    }

    /// A received photo's explicit “思い出に残す” route. Keep this separate
    /// from `photoURL`: tapping the photo itself opens that photo without
    /// starting an action, while the bookmark control asks for memory-save
    /// confirmation for the same exact window/photo pair.
    var memoryActionURL: URL? {
        guard WidgetPhotoSource.isFamilyWindowSourceID(photoSourceIdentifier),
              let localWindowID = WidgetPhotoSource.localWindowID(
                from: photoSourceIdentifier
              ),
              let familySourceDigest
        else { return nil }
        return DeepLink.familyWindow(
            localWindowID: localWindowID,
            sourceDigest: familySourceDigest
        )
    }
}
