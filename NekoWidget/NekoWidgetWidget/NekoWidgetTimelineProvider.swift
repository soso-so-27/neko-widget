import AppIntents
import Foundation
import WidgetKit

struct NekoWidgetTimelineProvider: AppIntentTimelineProvider {
    /// WidgetKit renders every future entry when accepting a timeline. Keeping
    /// this bounded prevents Medium and Large's high-resolution canvases from
    /// exceeding the timeline render budget while preserving the 20-photo
    /// manifest as the rotation source.
    private static let maximumTimelineEntryCount = 2

    func placeholder(in context: Context) -> NekoWidgetEntry {
#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE
        return AppStoreWidgetPreviewFixture.entry(
            at: Date(),
            variant: imageVariant(for: context.family)
        )
#endif
        return .empty(at: Date(), imageVariant: imageVariant(for: context.family))
    }

    func snapshot(
        for configuration: NekoWidgetConfigurationIntent,
        in context: Context
    ) async -> NekoWidgetEntry {
        let now = Date()
        let variant = imageVariant(for: context.family)
#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE
        return AppStoreWidgetPreviewFixture.entry(at: now, variant: variant)
#endif
        let source = configuration.photoSource ?? .personalLibrary
        // 1/2: 猫おみくじ, before every other source's rules.
        if source.id == OmikujiInlet.widgetSourceID { return .omikuji(at: now, imageVariant: variant) }
        if let cloudy = cloudyTimeline(sourceID: source.id, now: now, variant: variant) {
            return cloudy.entries.first ?? .empty(at: now, imageVariant: variant)
        }
        if PublicWindowDefinition.windowID(from: source.id) != nil {
            return officialEntry(now: now, variant: variant, sourceID: source.id)
        }
        if let groupWindowID = GroupWidgetCache.windowID(fromSourceID: source.id) {
            return groupEntry(now: now, variant: variant, sourceID: source.id, windowID: groupWindowID)
        }
        if WidgetPhotoSource.isFamilyWindowSourceID(source.id) {
            guard WidgetPhotoSource.familyWindowSourceIsEnabled,
                  WidgetPhotoSource.familyWindowExists(for: source.id) else {
                let localWindowID = WidgetPhotoSource.localWindowID(
                    from: source.id
                )
                return .empty(
                    at: now,
                    imageVariant: variant,
                    photoSourceIdentifier: source.id,
                    windowDisplayName: WidgetManifestReader.familyWindowDisplayName(
                        localWindowID: localWindowID
                    ),
                    emptyStateReason: .sourceUnavailable
                )
            }
            return familySnapshot(
                now: now,
                variant: variant,
                preview: context.isPreview,
                photoSourceIdentifier: source.id
            )
        }
        if source.id == WidgetPhotoSource.personalLibraryID,
           let timeline = personalRediscoveryTimeline(now: now, variant: variant) {
            return timeline.entries.first ?? .empty(at: now, imageVariant: variant)
        }
        let items = sortedItems(availableItems(for: source, variant: variant))
        let likeState = readLikeState()
        let item = normalizedSchedule(
            items,
            now: now,
            preferredLocalIdentifier: recentlyChangedLikeIdentifier(
                in: likeState.records,
                relativeTo: now
            )
        ).entries.first?.item
        guard let item else {
            SharedLog.widget.warning(
                "timeline",
                "Snapshot requested without an available cache item",
                metadata: [
                    "photoSource": source.id,
                    "preview": "\(context.isPreview)"
                ]
            )
            return personalStuckEntry(at: now, variant: variant, sourceID: source.id, unreadable: false)
        }

        SharedLog.widget.debug(
            "timeline",
            "Snapshot entry prepared",
            metadata: [
                "asset": SharedLog.shortHash(item.localIdentifier),
                "availableItems": "\(items.count)",
                "photoSource": source.id,
                "preview": "\(context.isPreview)"
            ]
        )

        return NekoWidgetEntry(
            date: now,
            localIdentifier: item.localIdentifier,
            cacheFilename: item.cacheFilename(for: variant),
            imageVariant: variant,
            photoSourceIdentifier: source.id,
            familySourceDigest: nil,
            usesFamilySpecificImage: item.cacheFilenames != nil,
            windowDisplayName: PrivateWindowDisplayName.fallback,
            isLiked: likeState.records[item.localIdentifier]?.isLiked ?? false,
            isLikeInteractionEnabled: likeState.isInteractionReady,
            isBookmarked: false,
            isBookmarkInteractionEnabled: false,
            familyHeartStatus: .hidden,
            familyActionsRequireApp: false,
            emptyStateReason: .none
        )
    }

    func timeline(
        for configuration: NekoWidgetConfigurationIntent,
        in context: Context
    ) async -> Timeline<NekoWidgetEntry> {
        let now = Date()
        let variant = imageVariant(for: context.family)
#if DEBUG && APP_STORE_SCREENSHOT_WIDGET_FIXTURE
#if CLOUDY_DAY_WORDS_WIDGET_FIXTURE
        // Review-only: one entry per fixed slot, each a different day-words state.
        return Timeline(entries: AppStoreWidgetPreviewFixture.dayWordsEntries(from: now, variant: variant),
                        policy: .atEnd)
#else
        return Timeline(
            entries: [AppStoreWidgetPreviewFixture.entry(at: now, variant: variant)],
            policy: .never
        )
#endif
#endif
        let source = configuration.photoSource ?? .personalLibrary
        // 1/2: 猫おみくじ: one entry; the app reloads the Widget when the slips
        // change. While the slips cannot be read (before the first unlock
        // after a restart) it is built again a little later.
        if source.id == OmikujiInlet.widgetSourceID {
            let entry = NekoWidgetEntry.omikuji(at: now, imageVariant: variant)
            return Timeline(entries: [entry], policy: entry.omikujiIsUnreadable
                ? .after(now.addingTimeInterval(OmikujiInlet.unreadableRetryInterval)) : .never)
        }
        if let cloudy = cloudyTimeline(sourceID: source.id, now: now, variant: variant) { return cloudy }
        if let groupWindowID = GroupWidgetCache.windowID(fromSourceID: source.id) {
            let refresh = now.addingTimeInterval(6 * 60 * 60)
            let midnight = GroupDeliveryDay.calendar.startOfDay(for: now).addingTimeInterval(86_400)
            var entries = [groupEntry(now: now, variant: variant, sourceID: source.id, windowID: groupWindowID)]
            if midnight <= refresh {
                entries.append(groupEntry(now: midnight, variant: variant, sourceID: source.id, windowID: groupWindowID))
            }
            return Timeline(entries: entries, policy: .after(refresh))
        }
        if let windowID = PublicWindowDefinition.windowID(from: source.id) {
            guard let definition = OfficialWindowConfiguration.definition(for: windowID) else {
                return Timeline(entries: [officialEntry(now: now, variant: variant, sourceID: source.id)], policy: .never)
            }
            let store = OfficialWindowStore.forWindow(definition)
            var refreshFailed = false
            if !context.isPreview {
                do { try await OfficialWindowClient.shared.refresh(store: store) } catch { refreshFailed = true }
            }
            let date = Date()
            let entry = officialEntry(now: date, variant: variant, sourceID: source.id, refreshFailed: refreshFailed)
            let state = store.snapshot()
            var entries = [entry]
            // 11/21m: an earlier photo kept while the newest one has not arrived.
            let keptEarlier = entry.officialPhoto.map { !state.widgetPhotos(at: date).contains($0) } ?? false
            if let photo = entry.officialPhoto, let catalog = state.catalog {
                // A terminal empty entry bounds the photo even when iOS delays
                // the next network refresh. Never loop expired public photos.
                // A kept earlier photo is bounded by its own expiry and the
                // catalog's, not by the day it was the newest.
                let expiry = keptEarlier ? min(photo.expiresAt, catalog.validUntil) : catalog.widgetDeadline(for: photo)
                entries.append(.empty(at: expiry, imageVariant: variant,
                                      photoSourceIdentifier: source.id,
                                      windowDisplayName: store.displayName))
            }
            // のわ: the next day's photo is already on disk, so local midnight
            // switches to it without waiting for iOS to refresh the network.
            if let catalog = state.catalog,
               let upcoming = catalog.upcomingWidgetPhoto(after: date) {
                let next = officialEntry(now: upcoming.at, variant: variant, sourceID: source.id)
                if let photo = next.officialPhoto, photo == upcoming.photo {
                    entries.removeAll { $0.date >= upcoming.at }
                    entries.append(next)
                    entries.append(.empty(at: catalog.widgetDeadline(for: photo), imageVariant: variant,
                                          photoSourceIdentifier: source.id,
                                          windowDisplayName: store.displayName))
                }
            }
            var refresh = date.addingTimeInterval(60 * 60)
            // 11/21m: the newest photo is still on its way: ask again sooner.
            if refreshFailed || keptEarlier { refresh = date.addingTimeInterval(15 * 60) }
            if windowID == "black-cats", Version1.isOn {
                let cutover = state.catalog?.nextEdition(after: date) ?? OfficialWindowCatalog.nextBlackCatCutover(after: date)
                refresh = min(refresh, cutover)
                if state.catalog?.upcomingWidgetPhoto(after: date) == nil {
                    // Re-request when tomorrow first fits the 24h prefetch window on a 25h day.
                    let eligible = cutover.addingTimeInterval(-OfficialWindowCatalog.prefetchWindow)
                    let retry = eligible > date ? eligible.addingTimeInterval(5) : date.addingTimeInterval(15 * 60)
                    refresh = min(refresh, retry)
                }
                if let deadline = state.catalog?.validUntil, deadline > date {
                    refresh = min(refresh, deadline)
                }
            }
            return Timeline(entries: entries, policy: .after(refresh))
        }
        if WidgetPhotoSource.isFamilyWindowSourceID(source.id) {
            guard WidgetPhotoSource.familyWindowSourceIsEnabled,
                  WidgetPhotoSource.familyWindowExists(for: source.id) else {
                let localWindowID = WidgetPhotoSource.localWindowID(
                    from: source.id
                )
                return Timeline(
                    entries: [
                        .empty(
                            at: now,
                            imageVariant: variant,
                            photoSourceIdentifier: source.id,
                            windowDisplayName: WidgetManifestReader.familyWindowDisplayName(
                                localWindowID: localWindowID
                            ),
                            emptyStateReason: .sourceUnavailable
                        )
                    ],
                    policy: .never
                )
            }
            return familyTimeline(
                now: now,
                variant: variant,
                preview: context.isPreview,
                photoSourceIdentifier: source.id
            )
        }
        if source.id == WidgetPhotoSource.personalLibraryID,
           let timeline = personalRediscoveryTimeline(now: now, variant: variant) {
            return timeline
        }
        let items = sortedItems(availableItems(for: source, variant: variant))
        let likeState = readLikeState()

        guard !items.isEmpty else {
            // The app explicitly reloads timelines after publishing a manifest.
            // Avoid an immediate reload loop while the shared cache is empty.
            SharedLog.widget.warning(
                "timeline",
                "Timeline requested without available cache items",
                metadata: [
                    "photoSource": source.id,
                    "preview": "\(context.isPreview)"
                ]
            )
            return Timeline(
                entries: [personalStuckEntry(at: now, variant: variant, sourceID: source.id, unreadable: false)],
                policy: .never
            )
        }

        // WidgetKit renders every future entry before accepting the timeline.
        // Keep only two high-resolution canvases resident per request. Anchor
        // their transition and reload dates to the manifest schedule so delayed
        // WidgetKit reloads cannot gradually shift the rotation cadence.
        let schedule = normalizedSchedule(
            items,
            now: now,
            preferredLocalIdentifier: recentlyChangedLikeIdentifier(
                in: likeState.records,
                relativeTo: now
            )
        )
        let scheduledItems = schedule.entries
        let reloadDate = schedule.reloadDate
        let entries = scheduledItems.map { item, date in
            return NekoWidgetEntry(
                date: date,
                localIdentifier: item.localIdentifier,
                cacheFilename: item.cacheFilename(for: variant),
                imageVariant: variant,
                photoSourceIdentifier: source.id,
                familySourceDigest: nil,
                usesFamilySpecificImage: item.cacheFilenames != nil,
                windowDisplayName: PrivateWindowDisplayName.fallback,
                isLiked: likeState.records[item.localIdentifier]?.isLiked ?? false,
                isLikeInteractionEnabled: likeState.isInteractionReady,
                isBookmarked: false,
                isBookmarkInteractionEnabled: false,
                familyHeartStatus: .hidden,
                familyActionsRequireApp: false,
                emptyStateReason: .none
            )
        }

        recordTimelineLease(
            // A family timeline references only its own precomposed canvas.
            // Leasing all three variants tripled retained high-resolution disk
            // usage without protecting any additional live Widget entry.
            filenames: scheduledItems.map { item, _ in
                item.cacheFilename(for: variant)
            },
            variant: variant,
            at: now
        )
        SharedLog.widget.info(
            "timeline",
            "Future timeline prepared",
            metadata: [
                "entries": "\(entries.count)",
                "maximumEntries": "\(Self.maximumTimelineEntryCount)",
                "nextReload": ISO8601DateFormatter().string(from: reloadDate),
                "photoSource": source.id,
                "preview": "\(context.isPreview)",
                "uniqueFiles": "\(Set(entries.compactMap(\.cacheFilename)).count)",
                "variant": variant.rawValue
            ]
        )
        return Timeline(entries: entries, policy: .after(reloadDate))
    }

    /// The shared plan chooses the photo before testing a size's cache. A
    /// missing rendition stays empty at that slot instead of showing the next
    /// photo, and the store secures its lease before returning these entries.
    /// The daily photo is free (11/11), so selection is never stopped here;
    /// `.needsApp` below is reached only without a journal, with a corrupted
    /// journal, or when the photo's rendition is unreadable.
    /// 11/21: how long 「晴らせませんでした」 stays before the tag is back.
    static let revealFailureNoticeDuration: TimeInterval = 60

    private func cloudyTimeline(sourceID: String, now: Date, variant: WidgetImageVariant) -> Timeline<NekoWidgetEntry>? {
        let isProfile = sourceID.hasPrefix(CloudyWindowStore.profilePrefix)
        guard sourceID == WidgetPhotoSource.personalLibraryID || isProfile else { return nil }
        var retry = now.addingTimeInterval(20 * 60)
        let status = CloudyWindowStore.shared.sourceStatus(sourceID)
        switch status {
        case .cloudy:
            break
        case .notCloudy:
            // Read and outside the cloudy window: a cat's own window whose
            // cat was deleted (11/14, A8); the personal photos outside
            // Version1 keep their own timeline.
            return isProfile ? Timeline(entries: [.stuck(.catRemoved, at: now, imageVariant: variant,
                photoSourceIdentifier: sourceID)], policy: .never) : nil
        case .notReady:
            // 11/20: nothing saved yet. Never the clear legacy photo.
            return Timeline(entries: [personalStuckEntry(at: now, variant: variant, sourceID: sourceID,
                unreadable: false)], policy: .after(retry))
        case .unreadable, .grantUnavailable:
            // 11/20: fails closed. A read error (before the first unlock, a
            // lock, a damaged file) is neither the clear legacy photo nor
            // "this cat was removed"; WidgetKit asks again.
            if status == .grantUnavailable { retry = now.addingTimeInterval(5 * 60) }
            return Timeline(entries: [personalStuckEntry(at: now, variant: variant, sourceID: sourceID,
                unreadable: true)], policy: .after(retry))
        }
        // The daily photo is free for everyone (11/11): no membership gate.
        let plan: [CloudyWindowEntry]
        var unreadable = false
        do {
            let result = try CloudyWindowStore.shared.timelineReportingReplacement(scopeID: sourceID, now: now,
                allowsSelection: true, selectionValidUntil: nil)
            plan = result.entries
            // 11/20: another Widget of this window may hold the replaced
            // selection; every timeline is asked again so none keeps it.
            if result.replacedSelection { WidgetCenter.shared.reloadTimelines(ofKind: "NekoWidget") }
        } catch {
            if error is SuspensionSafeFileLock.GrantUnavailable { retry = now.addingTimeInterval(5 * 60) }
            plan = []
            unreadable = true
        }
        let likes = readLikeState()
        let defaults = UserDefaults(suiteName: SharedContainer.appGroupIdentifier)
        var entries: [NekoWidgetEntry] = []
        for planned in plan.prefix(2) {
            // A tag tap that could not be saved says so for that photo (11/14, A2).
            // 11/21: only for a moment; the cloudy photo and its tag come back
            // after it, so the tap can be tried again the same day.
            let revealFailed = planned.isCloudy && CloudyWindowRevealFailure.matches(
                scopeID: sourceID, selectionID: planned.selection.id, in: defaults)
            if revealFailed {
                entries.append(NekoWidgetEntry.stuck(.revealFailed, at: planned.date, imageVariant: variant,
                                                     photoSourceIdentifier: sourceID))
            }
            let date = revealFailed
                ? planned.date.addingTimeInterval(Self.revealFailureNoticeDuration) : planned.date
            var entry = NekoWidgetEntry(date: date, localIdentifier: planned.photo.photoID,
                cacheFilename: (planned.isCloudy ? planned.photo.cloudy : planned.photo.clear).filename(for: variant),
                imageVariant: variant, photoSourceIdentifier: sourceID, familySourceDigest: nil,
                usesFamilySpecificImage: true, windowDisplayName: NSLocalizedString("くもりのまど", comment: ""),
                isLiked: likes.records[planned.photo.photoID]?.isLiked ?? false,
                isLikeInteractionEnabled: false, isBookmarked: false, isBookmarkInteractionEnabled: false,
                familyHeartStatus: .hidden, familyActionsRequireApp: false, emptyStateReason: .none)
            entry.cloudyWindowSelection = planned.selection
            entries.append(entry)
        }
        // 11/20: never only a later entry. Without today's photo (its image
        // is being prepared again), today says so until WidgetKit asks again.
        guard let first = entries.first, first.date <= now else {
            return Timeline(entries: [personalStuckEntry(at: now, variant: variant,
                sourceID: sourceID, unreadable: unreadable)], policy: .after(retry))
        }
        return Timeline(entries: entries, policy: .after(CloudyWindowStore.shared.nextRefresh(after: now)))
    }

    private func personalRediscoveryTimeline(now: Date, variant: WidgetImageVariant) -> Timeline<NekoWidgetEntry>? {
        do {
            // The daily photo is free for everyone (11/11): no membership gate.
            guard let plan = try PersonalRediscoveryStore.shared.issueTimeline(
                now: now, variant: variant, allowsSelection: true,
                selectionValidUntil: nil
            ) else {
                // Only a device that has not adopted the shared plan uses the
                // legacy manifest. Corrupt or invalidated plans fail closed.
                return nil
            }
            let likes = readLikeState()
            let entries = plan.entries.prefix(Self.maximumTimelineEntryCount).map { planned in
                guard let item = planned.item else {
                    return personalStuckEntry(at: planned.date, variant: variant, unreadable: true)
                }
                var entry = NekoWidgetEntry(
                    date: planned.date, localIdentifier: item.localIdentifier,
                    cacheFilename: item.cacheFilename(for: variant), imageVariant: variant,
                    photoSourceIdentifier: WidgetPhotoSource.personalLibraryID,
                    familySourceDigest: nil, usesFamilySpecificImage: item.cacheFilenames != nil,
                    windowDisplayName: PrivateWindowDisplayName.fallback,
                    isLiked: likes.records[item.localIdentifier]?.isLiked ?? false,
                    isLikeInteractionEnabled: likes.isInteractionReady,
                    isBookmarked: false, isBookmarkInteractionEnabled: false,
                    familyHeartStatus: .hidden, familyActionsRequireApp: false,
                    emptyStateReason: .none)
                entry.personalRediscoveryAction = planned.action
                return entry
            }
            return Timeline(entries: entries.isEmpty
                                ? [personalStuckEntry(at: now, variant: variant, unreadable: false)] : entries,
                            policy: .after(plan.reloadDate))
        } catch {
            SharedLog.widget.error("timeline", "Personal photo plan could not be read",
                                   metadata: SharedLog.errorMetadata(error, category: .widgetTimeline))
            let retryMinutes = error is SuspensionSafeFileLock.GrantUnavailable ? 5 : 20
            return Timeline(entries: [personalStuckEntry(at: now, variant: variant, unreadable: true)],
                            policy: .after(now.addingTimeInterval(TimeInterval(retryMinutes * 60))))
        }
    }

    /// This iPhone's photos with nothing to show: the cause the app last
    /// wrote, else "unreadable" or "preparing" (11/14, A1).
    private func personalStuckEntry(at date: Date, variant: WidgetImageVariant,
                                    sourceID: String = WidgetPhotoSource.personalLibraryID,
                                    unreadable: Bool) -> NekoWidgetEntry {
        let status = WidgetLibraryStatus.read(from: UserDefaults(suiteName: SharedContainer.appGroupIdentifier))
        return .stuck(.personal(status: status, unreadable: unreadable), at: date,
                      imageVariant: variant, photoSourceIdentifier: sourceID)
    }

    /// `refreshFailed`: this timeline's network check did not finish (slow or
    /// no connection). 11/21m: then, and when today's photo is listed but its
    /// image has not arrived, the newest photo the current catalog still
    /// allows and that is already on this iPhone stays. Only a catalog that
    /// verifiably lists no photo for now shows the empty state.
    private func officialEntry(now: Date, variant: WidgetImageVariant, sourceID: String,
                               refreshFailed: Bool = false) -> NekoWidgetEntry {
        guard let windowID = PublicWindowDefinition.windowID(from: sourceID),
              let definition = OfficialWindowConfiguration.definition(for: windowID) else {
            return .empty(at: now, imageVariant: variant, photoSourceIdentifier: sourceID,
                          windowDisplayName: NSLocalizedString("前のまど", comment: ""), emptyStateReason: .sourceUnavailable)
        }
        let store = OfficialWindowStore.forWindow(definition)
        let state = store.snapshot()
        var entry = NekoWidgetEntry.empty(
            at: now, imageVariant: variant,
            photoSourceIdentifier: sourceID,
            windowDisplayName: store.displayName,
            emptyStateReason: state.isSubscribed ? .waiting : .needsApp
        )
        // A failed new-image download need not blank a valid older photo that
        // the current catalog still permits. The entry keeps that photo's ID.
        let listed = state.widgetPhotos(at: now)
        var shown = listed.first(where: { store.imageURL(for: $0) != nil })
        if shown == nil, refreshFailed || !listed.isEmpty {
            // Still within the catalog's allowlist and each photo's own
            // expiry (availablePhotos); a withdrawn photo is never shown.
            shown = state.availablePhotos(at: now).first(where: { store.imageURL(for: $0) != nil })
        }
        guard let photo = shown else { return entry }
        entry = NekoWidgetEntry(
            date: now, localIdentifier: nil, cacheFilename: photo.imageFilename,
            imageVariant: variant, photoSourceIdentifier: sourceID,
            familySourceDigest: nil, usesFamilySpecificImage: false,
            windowDisplayName: store.displayName,
            isLiked: false, isLikeInteractionEnabled: false,
            isBookmarked: false, isBookmarkInteractionEnabled: false,
            familyHeartStatus: .hidden, familyActionsRequireApp: false, emptyStateReason: .none
        )
        entry.officialPhoto = photo
        return entry
    }

    private func familySnapshot(
        now: Date,
        variant: WidgetImageVariant,
        preview: Bool,
        photoSourceIdentifier: String
    ) -> NekoWidgetEntry {
        let localWindowID = WidgetPhotoSource.localWindowID(
            from: photoSourceIdentifier
        )
        let windowDisplayName = WidgetManifestReader.familyWindowDisplayName(
            localWindowID: localWindowID
        )
        guard let item = WidgetManifestReader.familyItem(
            for: variant,
            localWindowID: localWindowID,
            now: now
        ) else {
            SharedLog.widget.warning(
                "timeline",
                "Family snapshot requested without a safe cache item",
                metadata: ["preview": "\(preview)"]
            )
            return .empty(
                at: now,
                imageVariant: variant,
                photoSourceIdentifier: photoSourceIdentifier,
                windowDisplayName: windowDisplayName,
                emptyStateReason: WidgetManifestReader.familyEmptyStateReason(
                    localWindowID: localWindowID,
                    now: now
                )
            )
        }
        return familyEntry(
            item: item,
            date: now,
            variant: variant,
            now: now,
            windowDisplayName: windowDisplayName,
            photoSourceIdentifier: photoSourceIdentifier
        )
    }

    private func familyTimeline(
        now: Date,
        variant: WidgetImageVariant,
        preview: Bool,
        photoSourceIdentifier: String
    ) -> Timeline<NekoWidgetEntry> {
        let localWindowID = WidgetPhotoSource.localWindowID(
            from: photoSourceIdentifier
        )
        let windowDisplayName = WidgetManifestReader.familyWindowDisplayName(
            localWindowID: localWindowID
        )
        guard let item = WidgetManifestReader.familyItem(
            for: variant,
            localWindowID: localWindowID,
            now: now
        ) else {
            SharedLog.widget.warning(
                "timeline",
                "Family timeline requested without a safe cache item",
                metadata: ["preview": "\(preview)"]
            )
            return Timeline(
                entries: [
                    .empty(
                        at: now,
                        imageVariant: variant,
                        photoSourceIdentifier: photoSourceIdentifier,
                        windowDisplayName: windowDisplayName,
                        emptyStateReason: WidgetManifestReader.familyEmptyStateReason(
                            localWindowID: localWindowID,
                            now: now
                        )
                    )
                ],
                policy: .never
            )
        }

        let currentEntry = familyEntry(
            item: item,
            date: now,
            variant: variant,
            now: now,
            windowDisplayName: windowDisplayName,
            photoSourceIdentifier: photoSourceIdentifier
        )
        let entries: [NekoWidgetEntry] = [currentEntry, .empty(
            at: item.displayUntil,
            imageVariant: variant,
            photoSourceIdentifier: photoSourceIdentifier,
            windowDisplayName: windowDisplayName
        )]
        let policy: TimelineReloadPolicy
        if currentEntry.familyHeartStatus == .ready,
           let heartExpiresAt = item.validHeartExpiry,
           heartExpiresAt > now,
           heartExpiresAt < item.displayUntil {
            // Keep the exact photo-expiry entry while asking WidgetKit to
            // rebuild once the independent heart action expires.
            policy = .after(heartExpiresAt)
        } else {
            policy = .never
        }
        SharedLog.widget.info(
            "timeline",
            "Family timeline prepared",
            metadata: ["entries": "\(entries.count)", "preview": "\(preview)"]
        )
        return Timeline(entries: entries, policy: policy)
    }

    /// A group window's newest kept photo, with its sender and optional caption.
    /// The heart is sent by the app in the background; there is no bookmark.
    private func groupEntry(now: Date, variant: WidgetImageVariant, sourceID: String,
                            windowID: String) -> NekoWidgetEntry {
        guard let cached = GroupWidgetCache.entry(windowID: windowID) else {
            // 11/20: no copy is not the same as ended. Only a window the app
            // saw go says so; a copy not written yet (a reinstall, a lost
            // copy) is "being prepared", and a tap opens the app at that
            // window. The app reloads this timeline once it writes the copy.
            guard GroupWidgetCache.missingEntry(windowID: windowID) == .ended else {
                return .empty(at: now, imageVariant: variant, photoSourceIdentifier: sourceID,
                              emptyStateReason: .needsApp)
            }
            return .empty(at: now, imageVariant: variant, photoSourceIdentifier: sourceID,
                          windowDisplayName: NSLocalizedString("前のまど", comment: ""), emptyStateReason: .sourceUnavailable)
        }
        guard GroupWidgetCache.imageURL(for: cached) != nil else {
            return .empty(at: now, imageVariant: variant, photoSourceIdentifier: sourceID,
                          windowDisplayName: cached.windowName, emptyStateReason: .waiting)
        }
        return Self.groupPhotoEntry(cached, now: now, variant: variant)
    }

    static func groupPhotoEntry(_ cached: GroupWidgetCache.Entry, now: Date, variant: WidgetImageVariant) -> NekoWidgetEntry {
        let senderName = cached.senderDisplayName.map(GroupDisplayName.from)
        let senderLine = senderName.map { sender in
            guard let sent = cached.capturedAt, GroupDeliveryDay.showsWidgetDate(sent: sent, now: now) else { return sender }
            return sender + NSLocalizedString("・", comment: "") + groupPhotoDay(sent, now: now)
        }
        return NekoWidgetEntry(
            date: now,
            localIdentifier: nil,
            cacheFilename: cached.imageFileName,
            imageVariant: variant,
            photoSourceIdentifier: GroupWidgetCache.sourceID(windowID: cached.windowID),
            familySourceDigest: nil,
            usesFamilySpecificImage: false,
            windowDisplayName: cached.windowName,
            isLiked: false,
            isLikeInteractionEnabled: false,
            isBookmarked: false,
            isBookmarkInteractionEnabled: false,
            familyHeartStatus: cached.myHeartActive == true ? .serverAccepted : .ready,
            familyActionsRequireApp: false,
            emptyStateReason: .none,
            groupWindowPhoto: cached.photoID.map { photoID in
                GroupWindowPhotoReference(windowID: cached.windowID, photoID: photoID,
                                          senderLine: senderLine, senderName: senderName,
                                          caption: cached.widgetCaption)
            }
        )
    }

    /// 「10月19日」, or 「2025年10月19日」 when it is not this year, in 西暦.
    static func groupPhotoDay(_ date: Date, now: Date) -> String {
        let calendar = GroupDeliveryDay.calendar
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = day.year, let month = day.month, let dayOfMonth = day.day else { return "" }
        if NekoDisplayLocale.usesEnglish {
            return NekoDisplayLocale.englishDay(month: month, day: dayOfMonth,
                                              year: year == calendar.component(.year, from: now) ? nil : year)
        }
        let monthDay = String(format: NSLocalizedString("%@月%@日", comment: ""), "\(month)", "\(dayOfMonth)")
        if year == calendar.component(.year, from: now) { return monthDay }
        return String(format: NSLocalizedString("%@年%@月%@日", comment: ""), String(year), String(month), String(dayOfMonth))
    }

    private func familyEntry(
        item: FamilyWidgetManifestItem,
        date: Date,
        variant: WidgetImageVariant,
        now: Date,
        windowDisplayName: String,
        photoSourceIdentifier: String
    ) -> NekoWidgetEntry {
        let interactionState = familyInteractionState(
            for: item,
            now: now,
            photoSourceIdentifier: photoSourceIdentifier
        )
        let heartStatus: FamilyWidgetHeartStatus
        if let phase = interactionState?.pawPhase {
            heartStatus = phase == .sent ? .serverAccepted : .pending
        } else if interactionState?.canQueuePaw == true {
            heartStatus = .ready
        } else {
            heartStatus = .hidden
        }
        return NekoWidgetEntry(
            date: date,
            localIdentifier: nil,
            cacheFilename: item.cacheFilenames.filename(for: variant),
            imageVariant: variant,
            photoSourceIdentifier: photoSourceIdentifier,
            familySourceDigest: item.sourceDigest,
            usesFamilySpecificImage: true,
            windowDisplayName: windowDisplayName,
            isLiked: false,
            isLikeInteractionEnabled: false,
            isBookmarked: interactionState?.isSavedMemory ?? false,
            isBookmarkInteractionEnabled: interactionState != nil,
            familyHeartStatus: heartStatus,
            familyActionsRequireApp: familyWindowIsInactive(
                photoSourceIdentifier: photoSourceIdentifier
            ),
            emptyStateReason: .none,
            familyCaption: item.caption
        )
    }

    private func familyWindowIsInactive(photoSourceIdentifier: String) -> Bool {
        guard let boundWindowID = WidgetPhotoSource.localWindowID(
            from: photoSourceIdentifier
        ),
        PrivateWindowCatalogStore.widgetEntries().contains(where: {
            $0.localWindowID == boundWindowID
        }) else {
            return false
        }
        return PrivateWindowCatalogStore.activeEntry()?.localWindowID != boundWindowID
    }

    private func familyInteractionState(
        for item: FamilyWidgetManifestItem,
        now: Date,
        photoSourceIdentifier: String
    ) -> MomentFamilyWidgetInteractionState? {
        if let boundWindowID = WidgetPhotoSource.localWindowID(
            from: photoSourceIdentifier
        ) {
            // SharingLifecycleGate and MomentSharingStateStore intentionally
            // operate on the active slot. An inactive Widget may keep showing
            // its own cached photo, but all mutations stay hidden until that
            // exact window is active.
            guard boundWindowID
                    == PrivateWindowCatalogStore.activeEntry()?.localWindowID
            else { return nil }
        } else {
            // Before the host app creates the catalog, Build 40's generic ID
            // may still read the one legacy directory. Every other unresolved
            // family identifier fails closed.
            guard photoSourceIdentifier == WidgetPhotoSource.familyWindowID
            else { return nil }
        }
        guard item.hasValidBookmarkTarget, let momentID = item.momentID else {
            return nil
        }
        do {
            let lifecycleToken = try SharingLifecycleGate.issueToken()
            return try MomentSharingStateStore.familyWidgetInteractionState(
                momentID: momentID,
                now: now,
                validating: lifecycleToken
            )
        } catch {
            SharedLog.widget.warning(
                "bookmark",
                "Family Widget bookmark state is unavailable",
                metadata: ["source": SharedLog.shortHash(item.sourceDigest)]
            )
            return nil
        }
    }

    private func availableItems(
        for source: WidgetPhotoSource,
        variant: WidgetImageVariant
    ) -> [WidgetManifestItem] {
        // Fail closed for unknown or retired sources. Never substitute the
        // personal camera roll for another configured source.
        guard source.id == WidgetPhotoSource.personalLibraryID else { return [] }
        return WidgetManifestReader.availableItems(for: variant)
    }

    private func sortedItems(_ items: [WidgetManifestItem]) -> [WidgetManifestItem] {
        PersonalWidgetRotationPolicy.orderedUniqueItems(from: items)
    }

    private func readLikeState() -> SharedLikeStateSnapshot {
        do {
            return try SharedLikeStore.stateSnapshot()
        } catch {
            SharedLog.widget.error(
                "like",
                "Widget like state could not be read",
                metadata: SharedLog.errorMetadata(error, category: .widgetLike)
            )
            return SharedLikeStateSnapshot(records: [:], isInteractionReady: false)
        }
    }

    private func imageVariant(for family: WidgetFamily) -> WidgetImageVariant {
        switch family {
        case .systemMedium:
            return .medium
        case .systemLarge:
            return .large
        default:
            return .small
        }
    }

    private func normalizedSchedule(
        _ items: [WidgetManifestItem],
        now: Date,
        preferredLocalIdentifier: String?
    ) -> (
        entries: [(item: WidgetManifestItem, date: Date)],
        reloadDate: Date
    ) {
        let defaultCadence: TimeInterval = 20 * 60
        guard !items.isEmpty else {
            return (
                entries: [],
                reloadDate: now.addingTimeInterval(
                    TimeInterval(Self.maximumTimelineEntryCount) * defaultCadence
                )
            )
        }

        // A like intent writes its changedAt before asking WidgetKit to reload.
        // Override only the current entry so feedback applies to the photo the
        // user tapped. The next item and all boundaries remain time-based;
        // repeated taps therefore cannot move the long-running cadence.
        let cadence = timelineCadence(in: items)
        let anchor = items[0].scheduledDate
        let elapsed = max(0, now.timeIntervalSince(anchor))
        let elapsedSlots = Int(floor(elapsed / cadence))
        let timeBasedStartIndex = elapsedSlots % items.count
        let preferredItem = preferredLocalIdentifier.flatMap { identifier in
            items.first(where: { $0.localIdentifier == identifier })
        }
        let candidates = (0..<items.count).map { offset in
            let item: WidgetManifestItem
            if offset == 0, let preferredItem {
                item = preferredItem
            } else {
                item = items[(timeBasedStartIndex + offset) % items.count]
            }
            let date: Date
            if offset == 0 {
                date = now
            } else {
                date = anchor.addingTimeInterval(
                    TimeInterval(elapsedSlots + offset) * cadence
                )
            }
            return (item: item, date: date)
        }
        let entries = candidates
            .prefix(Self.maximumTimelineEntryCount)
            .map { $0 }
        let reloadSlot = elapsedSlots + Self.maximumTimelineEntryCount
        let reloadDate = anchor.addingTimeInterval(
            TimeInterval(reloadSlot) * cadence
        )
        return (entries: entries, reloadDate: reloadDate)
    }

    private func timelineCadence(in items: [WidgetManifestItem]) -> TimeInterval {
        guard items.count > 1 else { return 20 * 60 }
        let interval = items[1].scheduledDate.timeIntervalSince(items[0].scheduledDate)
        return max(1, interval)
    }

    private func recentlyChangedLikeIdentifier(
        in records: [String: SharedLikeRecord],
        relativeTo now: Date
    ) -> String? {
        let feedbackWindow: TimeInterval = 2 * 60
        return records.values
            .filter {
                let age = now.timeIntervalSince($0.changedAt)
                return age >= -5 && age <= feedbackWindow
            }
            .max(by: { $0.changedAt < $1.changedAt })?
            .localIdentifier
    }

    private func recordTimelineLease(
        filenames: [String],
        variant: WidgetImageVariant,
        at date: Date
    ) {
        guard let url = SharedContainer.widgetTimelineLeaseURL(for: variant) else { return }
        let uniqueFilenames = Array(Set(filenames)).sorted()
        guard !uniqueFilenames.isEmpty else { return }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(
            WidgetTimelineLease(cacheFilenames: uniqueFilenames, recordedAt: date)
        ) else { return }
        do {
            try data.write(to: url, options: .atomic)
            SharedLog.widget.debug(
                "timeline",
                "Timeline cache lease recorded",
                metadata: [
                    "files": "\(uniqueFilenames.count)",
                    "variant": variant.rawValue
                ]
            )
        } catch {
            SharedLog.widget.error(
                "timeline",
                "Timeline cache lease write failed",
                metadata: SharedLog.errorMetadata(error, category: .widgetTimeline)
            )
        }
    }
}
