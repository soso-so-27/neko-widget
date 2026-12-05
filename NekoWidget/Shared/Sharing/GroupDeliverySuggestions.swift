import Foundation
#if os(iOS)
import ImageIO
import Intents
import UIKit
#endif

/// IDs are navigation hints only. Both entry points ask the verified client again before sending.
enum GroupDeliverySuggestions {
    private static let lastKey = "group-delivery.last-window"
    private static let datePrefix = "group-delivery.sent."
    private static let donatedPrefix = "group-delivery.suggestion."

    private static var defaults: UserDefaults? {
#if os(iOS)
        UserDefaults(suiteName: SharedContainer.appGroupIdentifier)
#else
        nil
#endif
    }

#if DEBUG && MADO_SHARE_CAPTURE && targetEnvironment(simulator)
    static func seedCapture(_ rooms: [GroupWindow]) throws {
        defaults?.set(try JSONEncoder().encode(rooms), forKey: "capture-only.windows")
    }
#endif

    static var lastWindowID: String? { defaults?.string(forKey: lastKey) }
    static func lastDelivery(in id: String) -> Date? { defaults?.object(forKey: datePrefix + id) as? Date }

    static func canDeliver(_ window: GroupWindow) -> Bool {
        window.state == .active && window.deliveryStatus == .active && !window.hasUnknownDelivery
            && window.members.contains { $0.id == window.myParticipantID && $0.state == .active }
    }

    static func initialWindow(in windows: [GroupWindow], requested: String?, previous: String?) -> GroupWindow? {
        // A stale suggestion must never redirect a photo to a different window.
        let id = requested ?? (windows.count == 1 ? windows[0].id : previous)
        return windows.first { $0.id == id && canDeliver($0) }
    }

    static func rememberDelivery(to id: String, at date: Date) {
        defaults?.set(id, forKey: lastKey)
        if date > (lastDelivery(in: id) ?? .distantPast) {
            defaults?.set(date, forKey: datePrefix + id)
        }
    }

    static func obsoleteIDs(known: Set<String>, windows: [GroupWindow], unreadable: Set<String>) -> Set<String> {
        known.subtracting(windows.filter(canDeliver).map(\.id)).subtracting(unreadable)
    }

    private static var donatedIDs: Set<String> {
        Set((defaults?.dictionaryRepresentation().keys.compactMap {
            $0.hasPrefix(donatedPrefix) ? String($0.dropFirst(donatedPrefix.count)) : nil
        }) ?? [])
    }

    static func reconcile(_ windows: [GroupWindow], unreadable: Set<String>) {
        for id in obsoleteIDs(known: donatedIDs, windows: windows, unreadable: unreadable) { remove(id) }
    }

    static func remove(_ id: String, completion: (@Sendable (Error?) -> Void)? = nil) {
#if os(iOS)
        // Keep the marker until SiriKit acknowledges deletion so the next verified list can retry.
        guard defaults?.object(forKey: donatedPrefix + id) != nil else { completion?(nil); return }
        let removing = "removed/" + UUID().uuidString
        defaults?.set(removing, forKey: donatedPrefix + id)
        INInteraction.delete(with: id) { error in
            if error == nil, defaults?.string(forKey: donatedPrefix + id) == removing {
                defaults?.removeObject(forKey: donatedPrefix + id)
            }
            completion?(error)
        }
#else
        completion?(nil)
#endif
    }

    static func left(_ id: String, completion: (@Sendable (Error?) -> Void)? = nil) {
        remove(id, completion: completion)
        defaults?.removeObject(forKey: datePrefix + id)
        if lastWindowID == id { defaults?.removeObject(forKey: lastKey) }
    }

    static func clear() {
        for id in donatedIDs { remove(id) }
        defaults?.removeObject(forKey: lastKey)
        for key in defaults?.dictionaryRepresentation().keys.filter({ $0.hasPrefix(datePrefix) }) ?? [] {
            defaults?.removeObject(forKey: key)
        }
    }

    @MainActor static func donate(_ window: GroupWindow, completion: (@Sendable (Error?) -> Void)? = nil) {
#if os(iOS)
        guard canDeliver(window) else { return }
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText,
            content: nil, speakableGroupName: INSpeakableString(spokenPhrase: window.name),
            conversationIdentifier: window.id, serviceName: nil, sender: nil, attachments: nil)
        // Only the small cover already shown on the window card, never the shared attachment or its caption.
        let cover = GroupWidgetCache.entry(windowID: window.id)
        if let cover, !cover.isPaused, let url = GroupWidgetCache.imageURL(for: cover),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 144
           ] as CFDictionary) {
            let rect = CGRect(x: 0, y: 0, width: 64, height: 64)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let data = UIGraphicsImageRenderer(size: rect.size, format: format).pngData { _ in
                UIBezierPath(ovalIn: rect).addClip()
                let scale = max(rect.width / CGFloat(cg.width), rect.height / CGFloat(cg.height))
                let width = CGFloat(cg.width) * scale, height = CGFloat(cg.height) * scale
                UIImage(cgImage: cg).draw(in: CGRect(x: (rect.width-width)/2, y: (rect.height-height)/2,
                                                     width: width, height: height))
            }
            intent.setImage(INImage(imageData: data), forParameterNamed: \.speakableGroupName)
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.groupIdentifier = window.id
        interaction.direction = .outgoing
        // Keep only this window's current suggestion image. A later moderation decision can then
        // withdraw the exact cover SiriKit has, including when the host and extension alternate.
        let previous = defaults?.string(forKey: donatedPrefix + window.id)?.components(separatedBy: "/").first
        let identifier = interaction.identifier
        defaults?.set(identifier + "/" + (cover?.photoID ?? ""), forKey: donatedPrefix + window.id)
        if let previous, UUID(uuidString: previous) != nil {
            INInteraction.delete(with: [previous], completion: nil)
        }
        interaction.donate { error in
            let current = defaults?.string(forKey: donatedPrefix + window.id)
            if error == nil, current == nil || current?.hasPrefix("removed/") == true {
                INInteraction.delete(with: [identifier], completion: nil)
            }
            completion?(error)
        }
#endif
    }

    static func donatedCover(in id: String) -> String? {
        guard let marker = defaults?.string(forKey: donatedPrefix + id),
              let slash = marker.firstIndex(of: "/"), !marker.hasPrefix("removed/") else { return nil }
        let photoID = String(marker[marker.index(after: slash)...])
        return photoID.isEmpty ? nil : photoID
    }
}
