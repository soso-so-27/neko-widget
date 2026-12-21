import Foundation
import Combine
import SwiftUI
import CryptoKit
import StoreKit
import AuthenticationServices
import ImageIO
import UIKit
import Photos
import Network

/// PhotoKit local identifiers differ on every iPhone; iCloud Photos
/// identifiers (PHCloudIdentifier) name the same photo on each iPhone of the
/// same library. Used for memos, photo decisions, liked photos and albums.
enum AppRecordPhotoIdentity {
    private actor Cache {
        var values: [String: String] = [:]
        var loaded = false
        var changed = false
        /// Local to cloud, kept on this iPhone only (never in the OS backup, never
        /// uploaded): a later save still names a decided photo while Photos access
        /// is off, so a save never drops a decision because one lookup failed.
        static var url: URL { AppRecordDataset.control.appendingPathComponent("photo-cloud-identifiers.json") }
        static let maximum = 200_000
        func load() {
            guard !loaded else { return }
            guard FileManager.default.fileExists(atPath: Self.url.path) else { loaded = true; return }
            // Unreadable now (iPhone locked): read again later, never overwrite it.
            guard let data = try? ToolBackupFiles.read(Self.url, maximum: 64 * 1024 * 1024),
                  let stored = try? JSONDecoder().decode([String: String].self, from: data) else { return }
            loaded = true
            values.merge(stored) { current, _ in current }
        }
        func read(_ keys: [String]) -> [String: String] {
            load()
            var result: [String: String] = [:]
            for key in keys { if let value = values[key] { result[key] = value } }
            return result
        }
        func save(_ added: [String: String]) {
            load()
            guard !added.isEmpty else { return }
            if values.count + added.count > Self.maximum { values.removeAll() }
            values.merge(added) { _, new in new }
            changed = true
        }
        func persist() {
            guard changed, loaded, let data = try? JSONEncoder().encode(values) else { return }
            changed = false
            try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
#if os(iOS)
            guard (try? data.write(to: Self.url, options: [.atomic, .completeFileProtection])) != nil else { return }
#else
            guard (try? data.write(to: Self.url, options: .atomic)) != nil else { return }
#endif
            var file = Self.url
            var resource = URLResourceValues()
            resource.isExcludedFromBackup = true
            try? file.setResourceValues(resource)
        }
    }
    private static let cache = Cache()
    private static var readable: Bool {
        [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }
    static func cloud(_ localIDs: [String]) async -> [String: String] {
        let known = await cache.read(localIDs)
        let missing = Array(Set(localIDs.filter { known[$0] == nil }))
        if missing.isEmpty { return known }
        let added: [String: String] = await Task.detached(priority: .utility) {
            guard !missing.isEmpty, AppRecordPhotoIdentity.readable else { return [:] }
            var result: [String: String] = [:]
            // Bounded batches keep one PhotoKit call small on a large library.
            for start in stride(from: 0, to: missing.count, by: 2_000) {
                let batch = Array(missing[start..<min(missing.count, start + 2_000)])
                let values = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: batch)
                for local in batch {
                    guard let mapping = values[local], case let .success(cloud) = mapping,
                          !cloud.stringValue.isEmpty, cloud.stringValue.utf8.count <= 4096 else { continue }
                    result[local] = cloud.stringValue
                }
            }
            return result
        }.value
        await cache.save(added)
        await cache.persist()
        return known.merging(added) { _, new in new }
    }
    /// Only identifiers of photos that are in this library now. A photo not
    /// here yet (iCloud Photos still syncing, Limited access) is left out and
    /// stays waiting with its caller.
    static func local(_ cloudIDs: [String]) async -> [String: String] {
        await mapped(cloudIDs) { locals in
            var present = Set<String>()
            PHAsset.fetchAssets(withLocalIdentifiers: locals, options: nil).enumerateObjects { asset, _, _ in
                present.insert(asset.localIdentifier)
            }
            return present
        }
    }
    /// The same for a cat's linked album.
    static func localAlbums(_ cloudIDs: [String]) async -> [String: String] {
        await mapped(cloudIDs) { locals in
            var present = Set<String>()
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: locals, options: nil).enumerateObjects { album, _, _ in
                present.insert(album.localIdentifier)
            }
            return present
        }
    }
    static func cloudAlbums(_ localIDs: [String]) async -> [String: String] {
        let wanted = Array(Set(localIDs))
        return await Task.detached(priority: .utility) {
            guard !wanted.isEmpty, AppRecordPhotoIdentity.readable else { return [:] }
            let values = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: wanted)
            var result: [String: String] = [:]
            for local in wanted {
                guard let mapping = values[local], case let .success(cloud) = mapping,
                      !cloud.stringValue.isEmpty, cloud.stringValue.utf8.count <= 4096 else { continue }
                result[local] = cloud.stringValue
            }
            return result
        }.value
    }
    private static func mapped(_ input: [String], present: @escaping @Sendable ([String]) -> Set<String>) async -> [String: String] {
        let cloudIDs = Array(Set(input.filter { !$0.isEmpty && $0.utf8.count <= 4096 }))
        return await Task.detached(priority: .utility) {
            guard !cloudIDs.isEmpty, AppRecordPhotoIdentity.readable else { return [:] }
            var result: [String: String] = [:]
            for start in stride(from: 0, to: cloudIDs.count, by: 2_000) {
                let batch = Array(cloudIDs[start..<min(cloudIDs.count, start + 2_000)])
                let identifiers = batch.map(PHCloudIdentifier.init(stringValue:))
                let values = PHPhotoLibrary.shared().localIdentifierMappings(for: identifiers)
                var candidates: [String: String] = [:]
                for (cloud, identifier) in zip(batch, identifiers) {
                    guard let mapping = values[identifier], case let .success(local) = mapping, !local.isEmpty else { continue }
                    candidates[cloud] = local
                }
                guard !candidates.isEmpty else { continue }
                let here = present(Array(Set(candidates.values)))
                for (cloud, local) in candidates where here.contains(local) { result[cloud] = local }
            }
            return result
        }.value
    }
}

extension Notification.Name {
    static let appRecordsCommitted = Notification.Name("neko.app-records.committed.v1")
    static let appRecordDatasetChanged = Notification.Name("neko.app-records.dataset.v1")
    static let appRecordEditingFinished = Notification.Name("neko.app-records.editing-finished.v1")
    /// Posted on the main thread each time the iPhone is unlocked. Stores that
    /// could not read their records while it was locked read them again.
    static let appRecordsReadableAgain = Notification.Name("neko.app-records.readable-again.v1")
    /// 11/21: the 保存 account was signed out of, or its deletion was asked
    /// for. Automatic saving on this iPhone turns off; nothing is deleted.
    static let appRecordAccountEnded = Notification.Name("neko.app-records.account-ended.v1")
}

enum AppRecordEditingError: Error { case inProgress }

/// A settings mismatch is not a corrupt tool record. Keep all bytes untouched.
enum AppRecordBindingError: String, LocalizedError {
    case destination = "P01", format = "P02", consent = "P03", rebinding = "P04", busy = "P05"
    var errorDescription: String? {
        switch self {
        // 11/24: never shown as P01. Settings for another save server read as
        // not started, and starting again replaces them (`enable()`).
        case .destination:
            NSLocalizedString("自動保存を始められませんでした。記録は消えていません。", comment: "")
        case .rebinding, .busy:
            String(format: NSLocalizedString("自動保存を始められませんでした。記録は消えていません。続くときは、設定の「お問い合わせ」から%@とお伝えください。", comment: ""), "\(rawValue)")
        case .format, .consent:
            String(format: NSLocalizedString("自動保存の設定を確かめられませんでした。記録は消えていません。設定の「お問い合わせ」から、%@とお伝えください。", comment: ""), "\(rawValue)")
        }
    }
}


/// A recoverable metadata-only transaction. The live dataset is never a target.
/// The pending marker is published only after the previous bytes and plan exist.
enum AppRecordRebinding {
    struct Marker: Codable { let id: UUID; let planHash: Data; var pending: Bool }
    struct Plan: Codable { let previous: [String: Data]; let next: [String: Data] }
    static let names: Set<String> = ["binding.json", "owner.json", "active.json"]
    static func bytes(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let value = try Data(contentsOf: url)
        guard value.count <= 65_536 else { throw AppRecordBindingError.rebinding }
        return value
    }
    static func write(_ bytes: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
#if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.deletingLastPathComponent().path)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
#else
        try bytes.write(to: url, options: .atomic)
#endif
    }
    static func recover(at control: URL) throws {
        let markerURL = control.appendingPathComponent("rebind.json")
        guard let raw = try bytes(markerURL) else { return }
        var marker = try JSONDecoder().decode(Marker.self, from: raw)
        guard marker.pending else { return }
        let folder = control.appendingPathComponent("previous-settings/" + marker.id.uuidString)
        let planBytes = try Data(contentsOf: folder.appendingPathComponent("plan.json"))
        guard planBytes.count <= 262_144, Data(SHA256.hash(data: planBytes)) == marker.planHash else { throw AppRecordBindingError.rebinding }
        let plan = try JSONDecoder().decode(Plan.self, from: planBytes)
        guard Set(plan.previous.keys).isSubset(of: names), Set(plan.next.keys).isSubset(of: names),
              plan.previous["binding.json"] != nil, plan.next["binding.json"] != nil,
              plan.next["owner.json"] != nil,
              (plan.previous["active.json"] == nil) == (plan.next["active.json"] == nil) else { throw AppRecordBindingError.rebinding }
        for name in names {
            let current = try bytes(control.appendingPathComponent(name))
            guard current == plan.previous[name] || current == plan.next[name],
                  try bytes(folder.appendingPathComponent(name)) == plan.previous[name] else { throw AppRecordBindingError.rebinding }
        }
        for (name, next) in plan.next {
            let url = control.appendingPathComponent(name)
            if try bytes(url) != next { try write(next, to: url) }
        }
        for (name, next) in plan.next {
            guard try bytes(control.appendingPathComponent(name)) == next else { throw AppRecordBindingError.rebinding }
        }
        marker.pending = false
        try write(JSONEncoder().encode(marker), to: markerURL)
    }
    static func begin(at control: URL, previous: [String: Data], next: [String: Data], fence: () throws -> Void) throws {
        try recover(at: control)
        guard Set(previous.keys).isSubset(of: names), Set(next.keys).isSubset(of: names) else { throw AppRecordBindingError.rebinding }
        for name in names {
            guard try bytes(control.appendingPathComponent(name)) == previous[name] else { throw AppRecordBindingError.rebinding }
        }
        let planBytes = try JSONEncoder().encode(Plan(previous: previous, next: next))
        let marker = Marker(id: UUID(), planHash: Data(SHA256.hash(data: planBytes)), pending: true)
        let folder = control.appendingPathComponent("previous-settings/" + marker.id.uuidString)
        for (name, raw) in previous { try write(raw, to: folder.appendingPathComponent(name)) }
        try write(planBytes, to: folder.appendingPathComponent("plan.json"))
        try fence()
        try write(JSONEncoder().encode(marker), to: control.appendingPathComponent("rebind.json"))
        try recover(at: control)
    }
}

/// 11/20: automatic-save settings this build cannot use. Only the explicit
/// start replaces them, and only after their bytes are kept aside. A higher
/// format version or a consent this build cannot place as older came from a
/// newer build: refused, never rewritten.
enum AppRecordUnusableBinding: Equatable {
    case newerFormat, newerConsent, unreadable
    /// The same settings with only `consent` replaced; other keys kept.
    case olderConsent(Data)
    static func mayRepair(_ error: Error) -> Bool {
        if let failure = error as? AppRecordBindingError { return failure == .consent || failure == .format }
        return error is DecodingError
    }
    /// nil: nothing here to repair (the settings decode with today's consent).
    static func classify(_ raw: Data, currentConsent: String, decodes: (Data) -> Bool) -> Self? {
        guard let object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return .unreadable }
        let version = (object["version"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0 }
        if let version, version.doubleValue > 1 { return .newerFormat }
        guard let version, version.doubleValue == 1, let consent = object["consent"] as? String else { return .unreadable }
        if consent == currentConsent { return decodes(raw) ? nil : .unreadable }
        guard let stored = consentNumber(consent), let current = consentNumber(currentConsent),
              stored < current else { return .newerConsent }
        var next = object; next["consent"] = currentConsent
        guard let repaired = try? JSONSerialization.data(withJSONObject: next, options: [.sortedKeys]),
              decodes(repaired) else { return .unreadable }
        return .olderConsent(repaired)
    }
    /// "app-records-automatic-v1" → 1. Anything else cannot be placed.
    static func consentNumber(_ value: String) -> Int? {
        guard let marker = value.range(of: "-v", options: .backwards),
              value[..<marker.lowerBound] == "app-records-automatic",
              let number = Int(value[marker.upperBound...]), number > 0 else { return nil }
        return number
    }
    /// A fresh folder per copy beside the rebinding history; never read back
    /// automatically, never overwritten.
    static func setAside(_ raw: Data, in control: URL) throws {
        let url = control.appendingPathComponent("previous-settings/unusable-" + UUID().uuidString, isDirectory: true)
            .appendingPathComponent("binding.json")
        try AppRecordRebinding.write(raw, to: url)
        guard try Data(contentsOf: url) == raw else { throw AppRecordBindingError.rebinding }
    }
}

/// These leases outlive hidden editors and nested presentations. They protect
/// memory-only drafts, which a fingerprint of committed files cannot detect.
final class AppRecordEditingLease: ObservableObject, @unchecked Sendable {
    private let id = UUID()
    private static var editors = Set<UUID>()
    func acquire() {
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        Self.editors.insert(id)
    }
    func release() {
        AppRecordDataset.writeLock.lock()
        let finished = Self.editors.remove(id) != nil && Self.editors.isEmpty
        AppRecordDataset.writeLock.unlock()
        if finished { NotificationCenter.default.post(name: .appRecordEditingFinished, object: nil) }
    }
    static func whileIdle<T>(_ work: () throws -> T) throws -> T {
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        try requireIdle()
        return try work()
    }
    static func requireIdle() throws {
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        guard editors.isEmpty else { throw AppRecordEditingError.inProgress }
    }
    deinit { release() }
}

/// File work has an explicit executor; cancellation follows the save task.
/// Never hold the dataset lock across an await or a PhotoKit callback.
enum AppRecordBackground {
    static func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility, operation: work)
        return try await withTaskCancellationHandler(operation: { try await task.value },
                                                     onCancel: { task.cancel() })
    }
    static func fingerprint() async throws -> String {
        try await run {
            try Task.checkCancellation()
            return try AppRecordEditingLease.whileIdle { try AppRecordDataset.fingerprint() }
        }
    }
}

private struct AppRecordEditingModifier: ViewModifier {
    @StateObject private var lease = AppRecordEditingLease()
    @State private var visible = false
    let retainWhileHidden: Bool
    func body(content: Content) -> some View {
        content
            .onAppear { visible = true; lease.acquire() }
            .onDisappear { visible = false; if !retainWhileHidden { lease.release() } }
            .onChange(of: retainWhileHidden) { _, retain in
                if !visible { if retain { lease.acquire() } else { lease.release() } }
            }
    }
}

extension View {
    func appRecordEditing(retainWhileHidden: Bool) -> some View {
        modifier(AppRecordEditingModifier(retainWhileHidden: retainWhileHidden))
    }
}

/// One pointer publishes a fully validated dataset. Prior roots are retained;
/// a stale screen cannot write into the dataset that has just been replaced.
enum AppRecordDataset {
    // Shared by every live store commit and final dataset publication. An
    // actor's executor alone does not serialize the other persistence actors.
    static let writeLock = NSRecursiveLock()
    struct Pointer: Codable, Equatable, Sendable {
        let version: Int
        let datasetID: UUID
        let owner: String
        let origin: String
        var manifests: [String]? = nil
        var sourceReceipt: Data? = nil
    }
    #if DEBUG
    private static var fixtureSupport: URL? = {
        // `--isolated-app-records`: a UI harness (e.g. the ツール hub with no
        // cats) that must start from empty tool records, whatever earlier UI
        // tests on the same Simulator left in Application Support.
        guard CommandLine.arguments.contains("--app-records-ui-fixture")
                || CommandLine.arguments.contains("--isolated-app-records") else { return nil }
        let name = "app-records-fixture-" + UUID().uuidString
        if CommandLine.arguments.contains("--app-records-journal-probe") {
            // Exercise an actual Application Support directory through a valid
            // base-relative URL. All files still belong to this isolated fixture.
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return URL(string: name + "/", relativeTo: support)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    }()
    @MainActor static func nextFixtureDevice() throws {
        guard fixtureSupport != nil else { throw ToolBackupError.invalid }
        fixtureSupport = FileManager.default.temporaryDirectory.appendingPathComponent("app-records-fixture-" + UUID().uuidString, isDirectory: true)
    }
    #endif
    static var support: URL {
#if DEBUG
        if let fixtureSupport { return fixtureSupport }
#endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    static var control: URL { support.appendingPathComponent("AppRecordPersistence", isDirectory: true) }
    static var datasets: URL { support.appendingPathComponent("AppRecordDatasets", isDirectory: true) }
    private static var pointerURL: URL { control.appendingPathComponent("active.json") }
    static func pointer() throws -> Pointer? {
        writeLock.lock(); defer { writeLock.unlock() }
        try AppRecordRebinding.recover(at: control)
        guard FileManager.default.fileExists(atPath: pointerURL.path) else { return nil }
        let value = try JSONDecoder().decode(Pointer.self, from: ToolBackupFiles.read(pointerURL, maximum: 8192))
        guard value.version == 1, !value.owner.isEmpty,
              URL(string: value.origin)?.scheme == "https" else { throw ToolBackupError.invalid }
        return value
    }
    static func root() throws -> URL {
        writeLock.lock(); defer { writeLock.unlock() }
        guard let pointer = try pointer() else { return support }
        let root = datasets.appendingPathComponent(pointer.datasetID.uuidString, isDirectory: true)
        let receipt = try JSONDecoder().decode(Pointer.self, from: ToolBackupFiles.read(root.appendingPathComponent("dataset.json"), maximum: 4096))
        let expected = try pointer.sourceReceipt.map { try JSONDecoder().decode(Pointer.self, from: $0) } ?? pointer
        guard receipt == expected, expected.version == 1, expected.sourceReceipt == nil,
              !expected.owner.isEmpty, URL(string: expected.origin)?.scheme == "https",
              expected.datasetID == pointer.datasetID,
              expected.manifests == pointer.manifests else { throw ToolBackupError.invalid }
        for path in receipt.manifests ?? [] {
            guard knownManifestPaths.contains(path), FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) else { throw ToolBackupError.invalid }
        }
        return root
    }
    // A launch while the iPhone is locked (prewarm, background) cannot read
    // `.completeFileProtection` files: root() fails and stores fall back to
    // `unavailable/`, or read nothing. A shared store made then is keyed apart
    // and made again after unlock; one made unlocked is kept (11/18).
    private static let protectedDataLock = NSLock()
    private static var protectedDataUnavailable = false
    private static var protectedDataObservers: [NSObjectProtocol] = []
    @MainActor static func trackProtectedData() {
        guard protectedDataObservers.isEmpty else { return }
        setProtectedDataUnavailable(!UIApplication.shared.isProtectedDataAvailable)
        let center = NotificationCenter.default
        protectedDataObservers = [
            center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                               object: nil, queue: .main) { _ in setProtectedDataUnavailable(true) },
            center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                               object: nil, queue: .main) { _ in
                setProtectedDataUnavailable(false)
                center.post(name: .appRecordsReadableAgain, object: nil)
            }
        ]
    }
    private static func setProtectedDataUnavailable(_ value: Bool) {
        protectedDataLock.lock(); defer { protectedDataLock.unlock() }
        protectedDataUnavailable = value
    }
    /// Cache key for a shared store of `root`.
    static func sharedStoreKey(_ root: URL) -> String {
        protectedDataLock.lock(); defer { protectedDataLock.unlock() }
        return root.standardizedFileURL.path + (protectedDataUnavailable ? "#locked" : "")
    }
    static var knownManifestPaths: Set<String> {
        Set(ToolBackupIndex.manifests.map { $0.key + "/" + $0.value })
    }
    static func liveIdentityPolicy(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        return parent.hasPrefix(datasets.standardizedFileURL.path + "/")
            || parent == support.appendingPathComponent("CatIdentity").standardizedFileURL.path
    }
    static func requirePreviouslyPresentManifest(_ path: String, at url: URL) throws {
        // Bind additions since publication to this exact dataset. An old
        // binding must never impose its previous inventory on a new root.
        _ = try root()
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let binding = control.appendingPathComponent("binding.json")
        guard FileManager.default.fileExists(atPath: binding.path) else { return }
        let object = try JSONSerialization.jsonObject(with: ToolBackupFiles.read(binding, maximum: 8192)) as? [String: Any]
        let storedID = (object?["requiredDatasetID"] as? String).flatMap(UUID.init(uuidString:))
        guard storedID == (try pointer()?.datasetID) else { return }
        if (object?["requiredManifests"] as? [String] ?? []).contains(path) { throw ToolBackupError.invalid }
    }
    static func presentManifestPaths() throws -> [String] {
        try ToolBackupIndex.manifests.compactMap { tool, manifest in
            let url = tool == "CatIdentity" ? identityURL() : directory(tool).appendingPathComponent(manifest)
            guard let url else { throw ToolBackupError.invalid }
            return FileManager.default.fileExists(atPath: url.path) ? tool + "/" + manifest : nil
        }.sorted()
    }
    /// A corrupt pointer must not silently fall back to a fresh empty dataset.
    static func directory(_ name: String) -> URL {
        do {
            let selected = try root().appendingPathComponent(name, isDirectory: true)
            // Existing datasets predate CatCare. Until the first new capture,
            // keep using that original store without copying or deleting it.
            if name == "CatCare", !FileManager.default.fileExists(atPath: selected.appendingPathComponent("state.json").path) {
                let original = support.appendingPathComponent(name, isDirectory: true)
                if FileManager.default.fileExists(atPath: original.appendingPathComponent("state.json").path) { return original }
            }
            return selected
        }
        catch { return control.appendingPathComponent("unavailable/" + name, isDirectory: true) }
    }
    static func identityURL() -> URL? {
        do {
#if DEBUG
            if fixtureSupport != nil { return try root().appendingPathComponent("CatIdentity/state.json") }
#endif
            if try pointer() != nil { return try root().appendingPathComponent("CatIdentity/state.json") }
            return SharedContainer.containerURL?.appendingPathComponent(CatHouseholdIdentityStore.filename)
        } catch { return control.appendingPathComponent("unavailable/CatIdentity/state.json") }
    }
    static func requireWritable(_ url: URL) throws {
        let root = try root().standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        let legacy = support.standardizedFileURL.path + "/"
        let managed = ToolBackupIndex.manifests.keys.contains { path.hasPrefix(legacy + $0 + "/") }
            || path.hasPrefix(datasets.path + "/")
            || path.hasPrefix(control.appendingPathComponent("unavailable").path + "/")
        let retainedCare = directory("CatCare").standardizedFileURL.path + "/"
        if managed && !path.hasPrefix(root) && !path.hasPrefix(retainedCare) { throw ToolBackupError.changed }
        if url.lastPathComponent == CatHouseholdIdentityStore.filename,
           let active = try pointer(), active.version == 1 { throw ToolBackupError.changed }
    }
    static func requireScope(owner: String, origin: String) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try AppRecordRebinding.recover(at: control)
        if let pointer = try pointer() {
            guard pointer.owner == owner, pointer.origin == origin else { throw ManagedPreservationError.staleSession }
        }
        let claim = control.appendingPathComponent("owner.json")
        if FileManager.default.fileExists(atPath: claim.path) {
            let receipt = try JSONDecoder().decode(Pointer.self, from: ToolBackupFiles.read(claim, maximum: 4096))
            guard receipt.owner == owner, receipt.origin == origin else { throw ManagedPreservationError.staleSession }
        }
    }
    static func claim(owner: String, origin: String) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try requireScope(owner: owner, origin: origin)
        let url = control.appendingPathComponent("owner.json")
        if !FileManager.default.fileExists(atPath: url.path) {
            try writeBackedUp(JSONEncoder().encode(Pointer(version: 1, datasetID: UUID(), owner: owner, origin: origin)), to: url)
        }
    }
    /// Live records and their owner/pointer remain eligible for the owner's OS
    /// backup. Private transfer staging uses ToolBackupFiles.protect instead.
    static func writeBackedUp(_ bytes: Data, to url: URL) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try requireWritable(url)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: parent.path)
        var directory = parent; var values = URLResourceValues(); values.isExcludedFromBackup = false
        try directory.setResourceValues(values)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
    }
    static func committed(_ url: URL) {
        NotificationCenter.default.post(name: .appRecordsCommitted, object: url)
    }
    static func fingerprint() throws -> String {
        writeLock.lock(); defer { writeLock.unlock() }
        _ = try root()
        try FamilyNotebookBackup.refresh()
        var digest = SHA256()
        for (tool, manifest) in ToolBackupIndex.manifests.sorted(by: { $0.key < $1.key }) {
            let url = tool == "CatIdentity" ? identityURL() : directory(tool).appendingPathComponent(manifest)
            digest.update(data: Data((tool + "/" + manifest + "\n").utf8))
            if let url, FileManager.default.fileExists(atPath: url.path) {
                digest.update(data: try AppRecordJSON.read(url))
            } else if let url {
                try requirePreviouslyPresentManifest(tool + "/" + manifest, at: url)
            }
            digest.update(data: Data([0]))
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Only missing/valid empty stores count as empty. Unknown schemas and
    /// unreadable manifests never authorize replacing local records.
    static func isEmpty() throws -> Bool {
        _ = try root()
        try FamilyNotebookBackup.refresh()
        for (tool, manifest) in ToolBackupIndex.manifests {
            let url = tool == "CatIdentity" ? identityURL() : directory(tool).appendingPathComponent(manifest)
            guard let url else { throw ToolBackupError.invalid }
            guard FileManager.default.fileExists(atPath: url.path) else {
                try requireMissingManifestIsEmpty(tool, at: url)
                continue
            }
            let data = try AppRecordJSON.read(url)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                // The legacy Showcase array is recognized, but is not empty.
                throw ToolBackupError.invalid
            }
            switch tool {
            case "CatCare":
                let state = try CatCareDecoding.backupState(data)
                if !state.cats.isEmpty || state.household != CatCareHousehold() { return false }
            case "FamilyNotebook":
                if !(try FamilyNotebookBackup.decode(data)).copies.isEmpty { return false }
            case "CatIdentity":
                let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                let state = try decoder.decode(CatHouseholdIdentityState.self, from: data)
                guard (1...CatHouseholdIdentityState.currentSchemaVersion).contains(state.schemaVersion) else { throw ToolBackupError.invalid }
                if !state.profiles.isEmpty || !state.memberships.isEmpty || !state.globalExcludedAssets.isEmpty
                    || state.portablePhotoLinks != nil || state.farewellDays != nil { return false }
                if let legacy = state.legacyUnscoped,
                   legacy.lifeReference != nil || legacy.sourceAlbumIdentifier != nil
                    || !(legacy.lastKnownSourceAssetIdentifiers ?? []).isEmpty || !legacy.legacyExcludedAssetIdentifiers.isEmpty { return false }
            case "PhotoMemoryNotes":
                guard let schema = object["schemaVersion"] as? Int, (2...4).contains(schema),
                      let notes = object["notes"] as? [String: Any] else { throw ToolBackupError.invalid }
                if !notes.isEmpty || !(object["archiveBindings"] as? [String: Any] ?? [:]).isEmpty { return false }
            case "CareHandoff", "EvacuationPreparation":
                // Even an empty plan may contain owner-authored contacts or lists.
                return false
            case "VeterinaryVisits":
                guard let schema = object["schema"] as? Int, [1,2].contains(schema), let visits = object["visits"] as? [Any] else { throw ToolBackupError.invalid }
                if !visits.isEmpty || !(object["detachedPhotos"] as? [Any] ?? []).isEmpty
                    || !(object["retiredPhotoFiles"] as? [Any] ?? []).isEmpty { return false }
            case "ShowcasePhotos":
                guard let entries = object["entries"] as? [Any] else { throw ToolBackupError.invalid }
                if !entries.isEmpty || !(object["scopes"] as? [String: Any] ?? [:]).isEmpty { return false }
            default: if !object.isEmpty { return false }
            }
        }
        return true
    }
    static func requireMissingManifestIsEmpty(_ tool: String, at url: URL) throws {
        guard tool != "CatIdentity" else { return }
        let directory = url.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: directory.path),
           try !FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty { throw ToolBackupError.invalid }
    }
    @MainActor static func activate(_ saved: ToolBackupFiles.Saved, origin: String,
                                    expectedFingerprint: String, validateSession: @escaping ManagedPreservationClient.LocalSessionFence) async throws {
        try AppRecordEditingLease.requireIdle()
        guard try await AppRecordBackground.fingerprint() == expectedFingerprint else { throw ToolBackupError.changed }
        try requireScope(owner: saved.owner, origin: origin)
        let localIdentity: CatHouseholdIdentityState?
        if let url = identityURL(), FileManager.default.fileExists(atPath: url.path) {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            localIdentity = try decoder.decode(CatHouseholdIdentityState.self, from: AppRecordJSON.read(url))
        } else { localIdentity = nil }
        let source = try ToolBackupFiles.restoredSource(saved.id, owner: saved.owner)
        try await ToolBackupValidation.validate(saved.index, at: source)
        var receipt = Pointer(version: 1, datasetID: UUID(), owner: saved.owner, origin: origin,
                              manifests: saved.index.files.map(\.path).filter { knownManifestPaths.contains($0) }.sorted())
        let destination = datasets.appendingPathComponent(receipt.datasetID.uuidString, isDirectory: true)
        try ToolBackupFiles.protect(destination)
        // All referenced bytes are verified before any live store sees this root.
        for file in saved.index.files {
            let data = try ToolBackupFiles.read(source.appendingPathComponent(file.path), maximum: 20 * 1024 * 1024)
            guard ToolBackupIndex.hash(data) == file.sha256 else { throw ToolBackupError.invalid }
            try ToolBackupFiles.write(data, to: destination.appendingPathComponent(file.path))
        }
        // An old backup predates these tools. Preserve this phone's copies
        // instead of turning their absence in the old format into deletion.
        for tool in ["CatCare","FamilyNotebook"] {
            let target = destination.appendingPathComponent(tool + "/state.json")
            if !FileManager.default.fileExists(atPath: target.path) {
                let current = directory(tool).appendingPathComponent("state.json")
                if FileManager.default.fileExists(atPath: current.path) {
                    let data = try AppRecordJSON.read(current)
                    try ToolBackupFiles.write(data, to: target)
                    for name in try ToolBackupFiles.manifestPhotoNames(tool: tool, data: data) {
                        let source = ToolBackupFiles.sourcePhotoURL(tool: tool, directory: current.deletingLastPathComponent(), name: name)
                        try ToolBackupFiles.write(ToolBackupFiles.read(source, maximum: 20 * 1024 * 1024),
                            to: destination.appendingPathComponent(tool + "/" + name))
                    }
                    receipt.manifests?.append(tool + "/state.json")
                }
            } else if tool == "CatCare" {
                let local = directory(tool).appendingPathComponent("state.json")
                let ownDevice = FileManager.default.fileExists(atPath: local.path)
                    ? try CatCareDecoding.backupState(AppRecordJSON.read(local)).deviceID : UUID().uuidString.lowercased()
                try AppRecordJSON.write(CatCareDecoding.portable(AppRecordJSON.read(target), deviceID: ownDevice), to: target)
            } else {
                let local = directory(tool).appendingPathComponent("state.json")
                let existing = FileManager.default.fileExists(atPath: local.path) ? try AppRecordJSON.read(local) : nil
                try AppRecordJSON.write(FamilyNotebookBackup.restored(AppRecordJSON.read(target), keeping: existing), to: target)
            }
        }
        let notesURL = destination.appendingPathComponent("PhotoMemoryNotes/state.json")
        if FileManager.default.fileExists(atPath: notesURL.path) {
            let remote = try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: AppRecordJSON.read(notesURL))
            let current = directory("PhotoMemoryNotes").appendingPathComponent("state.json")
            let local = FileManager.default.fileExists(atPath: current.path)
                ? try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: AppRecordJSON.read(current)) : nil
            let cloudIDs = Array(Set(remote.notes.values.compactMap(\.photoCloudIdentifier))).filter { !$0.isEmpty && $0.utf8.count <= 4096 }
            let resolved = await AppRecordPhotoIdentity.local(cloudIDs)
            let linked = PhotoMemoryNoteRelink.apply(remote, local: local, resolved: resolved)
            try AppRecordJSON.write(JSONEncoder().encode(linked), to: notesURL)
        }
        receipt.manifests?.sort()
        let identity = destination.appendingPathComponent("CatIdentity/state.json")
        if FileManager.default.fileExists(atPath: identity.path) {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let remote = try decoder.decode(CatHouseholdIdentityState.self, from: AppRecordJSON.read(identity))
            // 11/20: saved photo decisions are applied where their photos are
            // here; the rest wait in the record and are tried again later.
            let carried = try preservingLocalPhotoLinks(remote, local: localIdentity)
            let merged = await AppRecordPhotoLinks.resolving(carried)
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
            try ToolBackupFiles.write(encoder.encode(merged), to: identity)
        }
        // Restore creates these folders privately; publish them as live data
        // only after validation, preserving OS backup for future offline edits.
        for tool in Set((receipt.manifests ?? []).map { String($0.split(separator: "/")[0]) }) {
            var directory = destination.appendingPathComponent(tool); var values = URLResourceValues()
            values.isExcludedFromBackup = false; try directory.setResourceValues(values)
        }
        try ToolBackupFiles.write(JSONEncoder().encode(receipt), to: destination.appendingPathComponent("dataset.json"))
        var workingRoot = destination; var backup = URLResourceValues(); backup.isExcludedFromBackup = false
        try workingRoot.setResourceValues(backup)
        let publication = receipt
        try await AppRecordBackground.run {
            try validateSession {
                try publish(publication, expectedFingerprint: expectedFingerprint)
            }
        }
        NotificationCenter.default.post(name: .appRecordDatasetChanged, object: receipt.datasetID)
    }
    /// PhotoKit relationships are device-local and are never uploaded. A
    /// remote name/date update must not erase this phone's existing curation.
    /// Carry links only by the exact profile UUID; names are not identities.
    /// 11/20: the saved decisions (`portablePhotoLinks`) and 旅立った日 come
    /// along; this phone's own links stay and win (see CatPortablePhotoLinks).
    static func preservingLocalPhotoLinks(_ remote: CatHouseholdIdentityState,
                                          local: CatHouseholdIdentityState?) throws -> CatHouseholdIdentityState {
        var portable = remote
        for i in portable.profiles.indices {
            portable.profiles[i].keyPhotoLocalIdentifier = nil
            portable.profiles[i].photoAlbumLink = nil
        }
        portable.memberships = []; portable.globalExcludedAssets = []
        portable.legacyUnscoped?.sourceAlbumIdentifier = nil
        portable.legacyUnscoped?.lastKnownSourceAssetIdentifiers = nil
        portable.legacyUnscoped?.legacyExcludedAssetIdentifiers = []
        portable.legacyUnscoped?.importedCurationMutationRevision = -1
        guard let local else { return portable.normalized() }
        guard (1...CatHouseholdIdentityState.currentSchemaVersion).contains(local.schemaVersion),
              Set(local.profiles.map(\.id)).count == local.profiles.count else { throw ToolBackupError.invalid }
        var result = portable
        let profiles = Dictionary(uniqueKeysWithValues: local.profiles.map { ($0.id, $0) })
        let ids = Set(remote.profiles.map(\.id))
        // Decisions still waiting here from an earlier restore stay too.
        result.portablePhotoLinks = CatPortablePhotoLinks.merged(remote.portablePhotoLinks, local.portablePhotoLinks, profileIDs: ids)
        // A day recorded only on this phone is not lost by restoring.
        let days = (local.farewellDays ?? [:]).merging(remote.farewellDays ?? [:]) { _, saved in saved }
        result.farewellDays = days.isEmpty ? nil : days
        for i in result.profiles.indices {
            guard let own = profiles[result.profiles[i].id] else { continue }
            result.profiles[i].keyPhotoLocalIdentifier = own.keyPhotoLocalIdentifier
            result.profiles[i].photoAlbumLink = own.photoAlbumLink
        }
        result.memberships = local.memberships.filter { ids.contains($0.profileID) }
        result.globalExcludedAssets = local.globalExcludedAssets
        result.exclusionSetAside = local.exclusionSetAside  // 11/20: local links, like the exclusions
        if let own = local.legacyUnscoped {
            if result.legacyUnscoped == nil {
                var photoLinks = own; photoLinks.lifeReference = nil; result.legacyUnscoped = photoLinks
            } else {
                result.legacyUnscoped?.sourceAlbumIdentifier = own.sourceAlbumIdentifier
                result.legacyUnscoped?.lastKnownSourceAssetIdentifiers = own.lastKnownSourceAssetIdentifiers
                result.legacyUnscoped?.legacyExcludedAssetIdentifiers = own.legacyExcludedAssetIdentifiers
                result.legacyUnscoped?.importedCurationMutationRevision = own.importedCurationMutationRevision
            }
        }
        return result.normalized()
    }
    private static func publish(_ receipt: Pointer, expectedFingerprint: String) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        try AppRecordEditingLease.requireIdle()
        guard try fingerprint() == expectedFingerprint else { throw ToolBackupError.changed }
        try requireScope(owner: receipt.owner, origin: receipt.origin)
        // No suspension between the last local fence and pointer publication.
        try writeBackedUp(JSONEncoder().encode(receipt), to: pointerURL)
    }
}

/// A small, ordinary encrypted record is the compare-and-swap head. Only its
/// acknowledged revision publishes a completed immutable snapshot to devices.
struct AppRecordHead: Codable, Equatable, Sendable {
    let kind: String
    let snapshotID: UUID
    let indexHash: String
    var retiring: [UUID]? = nil
    static func id(origin: String, owner: String) -> UUID {
        let hash = ToolBackupIndex.hash(Data(("app-records-v1\n" + origin + "\n" + owner).utf8))
        let value = Array(hash.prefix(32))
        return UUID(uuidString: String(value[0..<8]) + "-" + String(value[8..<12]) + "-" + String(value[12..<16]) + "-" + String(value[16..<20]) + "-" + String(value[20..<32]))!
    }
    static func decode(_ document: ManagedPreservationDocument) throws -> Self {
        guard document.toolBackup == nil, document.photoFile == nil,
              let data = document.text.data(using: .utf8) else { throw ToolBackupError.invalid }
        let head = try JSONDecoder().decode(Self.self, from: data)
        guard head.kind == "app-records-v1", head.indexHash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw ToolBackupError.invalid }
        let retiring = head.retiring ?? []
        guard retiring.count <= 6, Set(retiring).count == retiring.count, !retiring.contains(head.snapshotID) else { throw ToolBackupError.invalid }
        return head
    }
}

/// Owns the actual save, independently of the timer or a disappearing view's Task.
/// A background grant can only finish work that has already started.
/// A pause invalidates outstanding asynchronous work before it can publish.
/// The lock makes the final check atomic with the dataset pointer swap.
final class AppRecordSaveIntent: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var generation: UInt64 = 0
    func ticket() -> UInt64 { lock.lock(); defer { lock.unlock() }; return generation }
    func invalidate() { lock.lock(); defer { lock.unlock() }; generation &+= 1 }
    func require(_ ticket: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        guard ticket == generation else { throw CancellationError() }
    }
    func fence(_ ticket: UInt64, _ base: @escaping ManagedPreservationClient.LocalSessionFence) -> ManagedPreservationClient.LocalSessionFence {
        { [self] publish in
            lock.lock(); defer { lock.unlock() }
            try require(ticket); try base(publish)
        }
    }
}

@MainActor
final class AppRecordSaveLifetime {
    typealias Begin = (@escaping @MainActor @Sendable () -> Void) -> Int?
    private let begin: Begin
    private let end: (Int) -> Void
    private var foreground = true
    private var operation: (id: UUID, task: Task<Void, Never>)?
    private var lease: (id: UUID, handle: Int?)?

    init(begin: @escaping Begin, end: @escaping (Int) -> Void) {
        self.begin = begin; self.end = end
    }

    func setForeground(_ value: Bool) {
        guard foreground != value else { return }
        foreground = value
        if value { endLease(); return }
        beginBackgroundLease()
    }
    private func beginBackgroundLease() {
        guard lease == nil, let operation, !operation.task.isCancelled else { return }
        let leaseID = UUID()
        lease = (leaseID, nil)
        let handle = begin { [weak self] in
            guard let self, self.lease?.id == leaseID else { return }
            self.operation?.task.cancel()
            self.endLease()
        }
        // Also tolerate expiry delivered synchronously by the grant provider.
        guard lease?.id == leaseID else { if let handle { end(handle) }; return }
        guard let handle else { lease = nil; operation.task.cancel(); return }
        lease = (leaseID, handle)
    }

    func run(startsInBackground: Bool = false, _ work: @escaping @MainActor () async -> Void) async {
        while let previous = operation {
            let interrupted = previous.task.isCancelled
            await previous.task.value
            // Foreground entry waits for cancelled I/O to unwind before retrying.
            // An ordinary overlapping caller only joins the existing save.
            if !interrupted { return }
        }
        guard foreground || startsInBackground, !Task.isCancelled else { return }
        let id = UUID()
        let task = Task { [self] in
            await work()
            if operation?.id == id { operation = nil; endLease() }
        }
        operation = (id, task)
        if !foreground { beginBackgroundLease() }
        await task.value
    }

    private func endLease() {
        let handle = lease?.handle
        lease = nil
        if let handle { end(handle) }
    }
}

// UIKit adapter; the lifetime state machine above is also exercised without UIKit.
extension AppRecordSaveLifetime {
    static func system() -> AppRecordSaveLifetime {
        AppRecordSaveLifetime(begin: { expiration in
            let identifier = UIApplication.shared.beginBackgroundTask(withName: "Finish automatic save", expirationHandler: expiration)
            return identifier == .invalid ? nil : identifier.rawValue
        }, end: { UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: $0)) })
    }
}

/// 11/20: an automatic save that keeps failing for a reason that normally
/// passes (no connection, a busy or odd server reply) reads as 「保存中…」 only
/// while that is believable. It is retried exactly as before; this only says
/// when the failure is shown as the person's to look at (the dot and the
/// usual failure words). A failure while this iPhone has no network never
/// counts, and the latest failure must have been online, so a phone that is
/// simply offline is never nagged.
///
/// - Online failures for 6 hours (and at least 5 of them): longer than a
///   server maintenance, a train ride or patchy Wi-Fi, short enough that a
///   save that cannot work is not hidden for days.
/// - The server answering in a form the app cannot use (`invalidResponse`)
///   5 times in a row over 30 minutes: not a connection problem, and it does
///   not pass by waiting in the same way.
struct AppRecordFailureStreak: Equatable, Sendable {
    static let onlineSpan: TimeInterval = 6 * 60 * 60
    static let onlineFailureCount = 5
    static let serverAnswerSpan: TimeInterval = 30 * 60
    static let serverAnswerCount = 5

    private(set) var firstOnlineFailureAt: Date?
    private(set) var onlineFailures = 0
    private(set) var firstServerAnswerAt: Date?
    private(set) var serverAnswers = 0
    private(set) var lastWasOnline = false

    /// `online`: this iPhone had a network when it failed, or the server
    /// answered. `serverAnswered`: the reply came but could not be used.
    mutating func record(online: Bool, serverAnswered: Bool, at now: Date) {
        guard online || serverAnswered else {
            lastWasOnline = false
            firstServerAnswerAt = nil; serverAnswers = 0
            return
        }
        lastWasOnline = true
        if firstOnlineFailureAt == nil { firstOnlineFailureAt = now }
        onlineFailures += 1
        if serverAnswered {
            if firstServerAnswerAt == nil { firstServerAnswerAt = now }
            serverAnswers += 1
        } else {
            firstServerAnswerAt = nil; serverAnswers = 0
        }
    }

    func needsAttention(now: Date) -> Bool {
        guard lastWasOnline else { return false }
        if let first = firstOnlineFailureAt, onlineFailures >= Self.onlineFailureCount,
           now.timeIntervalSince(first) >= Self.onlineSpan { return true }
        if let first = firstServerAnswerAt, serverAnswers >= Self.serverAnswerCount,
           now.timeIntervalSince(first) >= Self.serverAnswerSpan { return true }
        return false
    }
}

/// Whether this iPhone has a network path right now: read locally from the
/// system, never by contacting anything. Unknown counts as offline.
final class AppRecordNetworkPath: @unchecked Sendable {
    static let shared = AppRecordNetworkPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var satisfied = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock(); self.satisfied = path.status == .satisfied; self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "app-records.network-path", qos: .utility))
    }

    var isOnline: Bool { lock.lock(); defer { lock.unlock() }; return satisfied }
}

@MainActor
final class AppRecordPersistence: ObservableObject {
    static let shared = AppRecordPersistence()
    struct Binding: Codable, Equatable, Sendable {
        let version: Int
        let origin: String
        let owner: String
        let consent: String
        var enabled: Bool
        var revision: Int?
        var snapshotID: UUID?
        var fingerprint: String?
        var pending: UUID?
        var pendingFingerprint: String?
        var pendingBase: Int?
        var pendingPrevious: UUID?
        var retiring: [UUID]?
        var requiredManifests: [String]? = nil
        var requiredDatasetID: UUID? = nil
        var filteredNotebookSnapshotID: UUID? = nil
        /// 11/21: what the last published save had to leave out ("Tool" or
        /// "Tool/photo.jpg"), so the screen never says 保存済み for it and a
        /// later pass tries it again. Optional: older settings read as nil.
        var unsaved: [String]? = nil
        /// The same for the prepared, not yet published capture.
        var pendingUnsaved: [String]? = nil

        var needsNotebookBackupUpdate: Bool {
            snapshotID != nil && filteredNotebookSnapshotID != snapshotID
        }
    }
    nonisolated static let consentVersion = "app-records-automatic-v1"
    @Published private(set) var title = NSLocalizedString("自動保存はオフです", comment: "") { didSet { failing = false; retriesByItself = false; intakePaused = false } }
    /// 11/16: the save server has paused new saves for everyone (S08:
    /// PRESERVATION_INTAKE_PAUSED and its kind). Not about Plus, nothing the
    /// person can do; the loop goes on by itself and continues once it opens.
    @Published private(set) var intakePaused = false
    static let intakePausedTitle = NSLocalizedString("いまは新しく保存できません", comment: "")
    static let intakePausedDetail = NSLocalizedString("保存の受付を一時的に止めています。保存した記録は開けます。受付が戻ると、自動で続けます。", comment: "")
    static let intakePausedRowValue = NSLocalizedString("受付を停止中", comment: "")
    /// 11/21: a published save that had to leave something out. Never 保存済み.
    static let partlySavedTitle = NSLocalizedString("一部を保存できませんでした", comment: "")
    static func partlySavedDetail(_ count: Int) -> String { String(format: NSLocalizedString("%@件のほかは、保存しました。", comment: ""), "\(count)") }
    /// The saved state for the person: 保存済み only when nothing was left out.
    private func showSaved(_ value: Binding) {
        if let unsaved = value.unsaved, !unsaved.isEmpty {
            title = Self.partlySavedTitle; detail = Self.partlySavedDetail(unsaved.count)
        } else { title = NSLocalizedString("保存済み", comment: ""); detail = nil }
    }
    /// Whether the last pass published a save (whole, or all but what it names).
    var isSaved: Bool { title == NSLocalizedString("保存済み", comment: "") || title == Self.partlySavedTitle }
    /// The last attempt failed and nothing has been saved since.
    @Published private(set) var failing = false
    /// The failure was the connection, so the next attempt comes without anyone pressing anything.
    @Published private(set) var retriesByItself = false
    /// Plus has ended for the linked account, so nothing new is saved until it resumes.
    @Published private(set) var planEnded = false
    /// 11/24 (F2): the 自動保存 screen was opened after Plus ended; the gear's
    /// mark then goes. Cleared when saving is allowed again.
    static let planEndSeenKey = "autoSave.planEndSeen.v1"
    /// 11/24: when a save last reached the save server, for 設定's 「オン・今日 8:02」.
    /// Written once per published save (never while scrolling); read once at launch.
    static let lastSavedKey = "autoSave.lastSavedAt.v1"
    @Published private(set) var lastSavedAt: Date? = UserDefaults.standard.object(forKey: AppRecordPersistence.lastSavedKey) as? Date
    private func noteSaved(now: Date = Date()) {
        lastSavedAt = now
        UserDefaults.standard.set(now, forKey: Self.lastSavedKey)
    }
    private func forgetPlanEndSeen() {
        guard UserDefaults.standard.bool(forKey: Self.planEndSeenKey) else { return }
        UserDefaults.standard.removeObject(forKey: Self.planEndSeenKey)
    }
    @Published private(set) var detail: String?
    @Published private(set) var enabled = false
    /// 11/20: the auto-save settings on this iPhone are there but cannot be
    /// used (P01/P02/P03); waiting or unlocking does not change that, so the
    /// gear's dot shows with the error's own guidance. The binding is never
    /// deleted or made again here.
    @Published private(set) var settingsUnusable: AppRecordBindingError?
    @Published private(set) var busy = false
    @Published private(set) var conflict = false
    @Published private(set) var datasetGeneration = UUID()
    private let configuration: ManagedPreservationConfiguration
    private let client: ManagedPreservationClient
    private let bindingURL: URL
    private var loop: Task<Void, Never>?
    private let saveLifetime = AppRecordSaveLifetime.system()
    private let saveIntent = AppRecordSaveIntent()
    private var active = false
    private var observer: NSObjectProtocol?
    private var datasetObserver: NSObjectProtocol?
    private var editingObserver: NSObjectProtocol?
    private var readableObserver: NSObjectProtocol?
    private var accountObserver: NSObjectProtocol?
    private var requested = true
    private var waitingForEditor = false
    private var nextAttempt = Date.distantPast
    private var transientFailures = 0
    /// 11/20: how long the failures that retry by themselves have gone on.
    private var failureStreak = AppRecordFailureStreak()
    /// 1115v-4: passes in a row that ended on RATE_LIMITED having sent nothing.
    private var rateLimitedQuietPasses = 0
    /// Whether the pass being reported let any call through the gate.
    private var lastPassProgressed = false
    private var firstEditAt: Date?
    private var saveAfter = Date.distantPast
    /// 11/21: an unchanged dataset tries what a save left out again once per
    /// launch, then at most every six hours (any record change tries at once).
    private var unsavedRetryAt = Date.distantPast
    private var cleanupTask: Task<Void, Never>?
    private var cleanupYield = false
    private var cleanupRequiredForCapacity = false
    private var cleanupForeground = true
    private var cleanupNextAttempt = Date.distantPast
    private var cleanupPending = false
    private struct IndexKey: Equatable {
        let owner: String; let origin: String; let dataset: UUID?
        let revision: Int; let snapshot: UUID; let hash: String
    }
    private var cachedIndex: (key: IndexKey, index: ToolBackupIndex)?
    private var cachedMembership: (value: ManagedPreservationMembership, checkpoint: ManagedPreservationClient.SessionCheckpoint, date: Date)?
    private func saveMembership(_ checkpoint: ManagedPreservationClient.SessionCheckpoint) async throws -> ManagedPreservationMembership {
        if let cachedMembership {
            let age = Date().timeIntervalSince(cachedMembership.date)
            if age >= 0, age <= 10, cachedMembership.value.canSave {
                do {
                    try await client.requireSessionCheckpoint(cachedMembership.checkpoint)
                    try await client.requireSessionCheckpoint(checkpoint)
                    return cachedMembership.value
                } catch { self.cachedMembership = nil }
            }
        }
        let value = try await client.membership()
        try await client.requireSessionCheckpoint(checkpoint)
        cachedMembership = value.canSave ? (value, checkpoint, Date()) : nil
        noteLinkedPlus(value)
        return value
    }

    /// 11/25: when the save server last said this person's linked Plus is
    /// active (a pilot's access is not Plus). Memory only, never written to
    /// disk; cleared by a stop for Plus or another account's dataset. 設定's
    /// Plus section reads it so it does not say 「購入を確かめられません」
    /// while 自動保存 is saving with that same Plus. Display only.
    @Published private(set) var linkedPlusSeenAt: Date?
    private func noteLinkedPlus(_ value: ManagedPreservationMembership) {
        let plus = value.linked && value.access == nil && (value.status == .active || value.status == .grace)
        linkedPlusSeenAt = plus ? Date() : nil
    }
    private var linkedPlusReadAt: Date?
    private var linkedPlusFailedAt: Date?
    private var linkedPlusReading = false
    /// One observing read of the save server's Plus answer, at most every 10
    /// minutes after a successful one, only while 自動保存 is on. Errors leave
    /// the last answer as it was, except a stop for Plus. 11/25: read at launch
    /// and foreground too; a failed read is retried after a minute (the 10 minutes
    /// start only on success), and one read at a time.
    func refreshLinkedPlus() async {
        guard configuration.isEnabled, enabled, !linkedPlusReading else { return }
        if let linkedPlusReadAt, Date().timeIntervalSince(linkedPlusReadAt) < 600 { return }
        // A failed read waits a minute, not 10: 設定's row re-asks on each change.
        if let linkedPlusFailedAt, Date().timeIntervalSince(linkedPlusFailedAt) < 60 { return }
        let generation = datasetGeneration
        linkedPlusReading = true
        defer { linkedPlusReading = false }
        do {
            let value = try await client.membership(observingOnly: true)
            guard generation == datasetGeneration else { return }
            noteLinkedPlus(value)
            linkedPlusReadAt = Date(); linkedPlusFailedAt = nil
        } catch {
            linkedPlusFailedAt = Date()
            let stop = error as? ManagedPreservationError
            if stop == .membershipRequired || stop == .accessUnconfirmed { linkedPlusSeenAt = nil }
        }
    }

    private func committed(now: Date = Date()) {
        requested = true
        cleanupYield = true
        if firstEditAt == nil { firstEditAt = now }
        saveAfter = min(now.addingTimeInterval(2), firstEditAt!.addingTimeInterval(5))
    }
    private func flushEdits() { firstEditAt = nil; saveAfter = .distantPast }
    private struct AcceptedSave {
        let binding: Binding
        let fence: ManagedPreservationClient.LocalSessionFence
    }

    /// Capture only after the remote head and the durable local ACK agree.
    /// The catch path must not renew credentials or do network work.
    private func acceptedSave(_ value: Binding,
                              checkpoint: ManagedPreservationClient.SessionCheckpoint) async throws -> AcceptedSave? {
        guard value.revision != nil, value.snapshotID != nil, value.fingerprint != nil,
              value.pending == nil else { return nil }
        let fence = try await client.localSessionFence(checkpoint)
        guard let current = try binding(), current.owner == value.owner, current.origin == value.origin,
              current.revision == value.revision, current.snapshotID == value.snapshotID,
              current.fingerprint == value.fingerprint, current.pending == nil else { return nil }
        return AcceptedSave(binding: current, fence: fence)
    }

    private func stillSaved(_ accepted: AcceptedSave?) async -> Bool {
        guard let accepted else { return false }
        return await (try? AppRecordBackground.run { [self] in
            try accepted.fence {
                AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
                try AppRecordEditingLease.requireIdle()
                let saved = accepted.binding
                try AppRecordDataset.requireScope(owner: saved.owner, origin: saved.origin)
                guard let current = try binding(), current.enabled,
                      current.owner == saved.owner, current.origin == saved.origin,
                      current.revision == saved.revision, current.snapshotID == saved.snapshotID,
                      current.fingerprint == saved.fingerprint, current.pending == nil,
                      current.requiredDatasetID == saved.requiredDatasetID,
                      try AppRecordDataset.pointer()?.datasetID == saved.requiredDatasetID,
                      try AppRecordDataset.fingerprint() == saved.fingerprint else { throw ToolBackupError.changed }
            }
            return true
        }) ?? false
    }

    private func reportSyncFailure(_ error: Error, cleanup: Bool, accepted: AcceptedSave?, intent requestedIntent: UInt64? = nil) async {
        let intent = requestedIntent ?? saveIntent.ticket()
        let saved = await stillSaved(accepted)
        guard (try? saveIntent.require(intent)) != nil else { return }
        guard enabled else { title = NSLocalizedString("自動保存はオフです", comment: ""); detail = nil; return }
        // A cleanup failure is not an upload failure. Keep its retry scheduled,
        // including when the last retirement ID was already durably removed.
        requested = true
        if cleanup, saved, let accepted {
            showSaved(accepted.binding)
            nextAttempt = Task.isCancelled ? .distantPast : Date().addingTimeInterval(60)
        } else if error is CancellationError || Task.isCancelled {
            // Leaving the app stops a save; it is not a failure, and the next open goes on with it.
            // A request cut off by the switch can fail as a network error after the
            // person is back; counting it as a failure would hold the retry for a minute.
            title = NSLocalizedString("保存の途中です", comment: "")
            detail = NSLocalizedString("アプリを開くと、自動で続けます。", comment: "")
            nextAttempt = .distantPast
        } else {
            report(error)
            if cleanup, error is ToolBackupError || error is ToolBackupJournalError {
                detail = NSLocalizedString("保存を待っています。少しすると自動で続けます。", comment: "")
            }
        }
    }

    init(configuration: ManagedPreservationConfiguration = .current, client: ManagedPreservationClient? = nil,
         bindingURL: URL = AppRecordDataset.control.appendingPathComponent("binding.json")) {
        self.configuration = configuration
        self.client = client ?? ManagedPreservationClient(configuration: configuration)
        self.bindingURL = bindingURL
        observer = NotificationCenter.default.addObserver(forName: .appRecordsCommitted, object: nil, queue: nil) { [weak self] _ in
            // Mark only. Comparison belongs to the debounced background save.
            Task { @MainActor in self?.committed() }
        }
        datasetObserver = NotificationCenter.default.addObserver(forName: .appRecordDatasetChanged, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in
                self?.datasetGeneration = UUID(); self?.cachedIndex = nil; self?.cachedMembership = nil
                self?.linkedPlusSeenAt = nil; self?.linkedPlusReadAt = nil; self?.linkedPlusFailedAt = nil
            }
        }
        editingObserver = NotificationCenter.default.addObserver(forName: .appRecordEditingFinished, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in
                self?.committed()
                self?.nextAttempt = .distantPast
            }
        }
        readableObserver = NotificationCenter.default.addObserver(forName: .appRecordsReadableAgain, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.loadBindingIfUnread() }
        }
        accountObserver = NotificationCenter.default.addObserver(forName: .appRecordAccountEnded, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.accountEnded() }
        }
        loadBindingIfUnread()
    }
    /// binding.json is `.complete`: a launch while locked cannot read it. Read
    /// it again after unlock instead of keeping 「読み込めません」 (11/18).
    private func loadBindingIfUnread() {
        guard !bindingRead else { return }
        do {
            enabled = try binding()?.enabled == true
            bindingRead = true
            if detail == Self.bindingUnreadableDetail || detail == settingsUnusable?.errorDescription { detail = nil }
            settingsUnusable = nil
        } catch AppRecordBindingError.destination {
            // 11/24: settings for another save server (an earlier test build)
            // are not this build's start: shown as off, with no code and no
            // dot. Starting (`enable()`) sets them aside and binds again.
            bindingRead = true
            if detail == Self.bindingUnreadableDetail { detail = nil }
            settingsUnusable = nil
        } catch let error as AppRecordBindingError where Self.needsPersonForSettings(error) {
            settingsUnusable = error
            detail = error.errorDescription
        } catch { detail = Self.bindingUnreadableDetail }
    }
    /// A format or consent mismatch stays until someone looks at it
    /// (お問い合わせ); a busy or interrupted switch settles by itself, and a
    /// destination mismatch reads as not started (11/24).
    nonisolated static func needsPersonForSettings(_ error: AppRecordBindingError) -> Bool {
        [.format, .consent].contains(error)
    }
    private static let bindingUnreadableDetail = NSLocalizedString("自動保存の設定を読み込めません。このiPhoneの記録は残っています。", comment: "")
    private var bindingRead = false
    /// 11/23: saving was started on this iPhone (on now, or stopped with its
    /// settings kept). An unreadable settings file counts as started; 11/24:
    /// settings this build cannot use (P01–P03) do not, as nothing was saved with them here.
    func hasStartedHere() -> Bool {
        do { return try binding() != nil }
        catch is AppRecordBindingError { return false }
        catch { return true }
    }
    nonisolated private func binding() throws -> Binding? {
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        try AppRecordRebinding.recover(at: bindingURL.deletingLastPathComponent())
        guard FileManager.default.fileExists(atPath: bindingURL.path) else { return nil }
        let value = try JSONDecoder().decode(Binding.self, from: ToolBackupFiles.read(bindingURL, maximum: 8192))
        guard value.version == 1 else { throw AppRecordBindingError.format }
        guard value.consent == Self.consentVersion else { throw AppRecordBindingError.consent }
        guard value.origin == configuration.origin?.absoluteString else { throw AppRecordBindingError.destination }
        return value
    }
    private func write(_ value: Binding, intent: UInt64? = nil) throws {
        if let intent { try saveIntent.require(intent) }
        var secured = value
        let present = try AppRecordDataset.presentManifestPaths()
        // Within one dataset this is monotonic; pausing cannot forget a lost
        // file. A validated root switch starts that new root's own inventory.
        let datasetID = try AppRecordDataset.pointer()?.datasetID
        let existing = try binding()
        guard existing == nil || existing?.owner == value.owner else { throw ManagedPreservationError.staleSession }
        let previous = existing?.requiredDatasetID == datasetID ? existing?.requiredManifests ?? [] : []
        let proposed = value.requiredDatasetID == datasetID ? value.requiredManifests ?? [] : []
        secured.requiredManifests = Array(Set(previous + proposed + present)).sorted()
        secured.requiredDatasetID = datasetID
        try AppRecordDataset.writeBackedUp(JSONEncoder().encode(secured), to: bindingURL)
        enabled = value.enabled
    }
    /// Only disposable transport payloads of an acknowledged automatic upload
    /// are released. Live roots, previous roots, receipts and restored copies
    /// are outside this file list and remain intact.
    private func releaseUploadedPayload(_ id: UUID?, owner: String) {
        guard let id else { return }
        let folder = ToolBackupFiles.directory(id)
        let receipt = folder.appendingPathComponent("uploaded.json")
        guard let bytes = try? ToolBackupFiles.read(receipt, maximum: ToolBackupIndex.maximumReceiptBytes),
              let saved = try? JSONDecoder().decode(ToolBackupFiles.Saved.self, from: bytes),
              saved.id == id, saved.owner == owner, saved.index.version >= 3,
              (try? saved.index.validate()) != nil else { return }
        for file in saved.index.files {
            let url = folder.appendingPathComponent(file.path)
            if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
        }
    }
    private func collectParts(_ value: Binding,
                              checkpoint: ManagedPreservationClient.SessionCheckpoint, yielding: Bool = false) async throws {
        var after: UUID?
        for _ in 0..<4 {
            if yielding { try await cleanupBoundary(value, checkpoint: checkpoint) }
            try await require(value, checkpoint)
            let candidates = try await client.toolCleanupCandidates(after: after, checkpoint: checkpoint)
            if candidates.items.isEmpty && candidates.nextCursor == nil { return }
            for item in candidates.items {
                if yielding { try await cleanupBoundary(value, checkpoint: checkpoint) }
                try await require(value, checkpoint)
                do { try await client.deleteToolCleanupCandidate(item, checkpoint: checkpoint) }
                catch ManagedPreservationError.notFound { }
                catch ManagedPreservationError.toolPartReferenced { continue }
            }
            after = candidates.nextCursor
        }
        requested = true
    }
    func setActive(_ value: Bool) {
        active = value
        cleanupForeground = value
        if !value { cleanupYield = true; flushEdits() }
        saveLifetime.setForeground(value)
        if !value {
            loop?.cancel(); loop = nil
            if requested, enabled { Task { [weak self] in await SharingPersonAction.automatic { await self?.synchronize(background: true) } } }
            return
        }
        guard loop == nil, configuration.isEnabled else { return }
        requested = true
        nextAttempt = .distantPast; cleanupNextAttempt = .distantPast
        loop = Task { [weak self] in await SharingPersonAction.automatic {
            while !Task.isCancelled {
                guard let self, self.active else { return }
                await self.synchronize()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        } }
    }
    private func yieldCleanup() async {
        if let cleanupTask {
            if !cleanupRequiredForCapacity { cleanupYield = true }
            await cleanupTask.value
        }
    }
    /// Called only by the explicit start button, never by the background loop.
    private func rebind(origin: String, checkpoint: ManagedPreservationClient.SessionCheckpoint,
                        fence: ManagedPreservationClient.LocalSessionFence) throws {
        try fence {
            AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
            try AppRecordEditingLease.requireIdle()
            let control = AppRecordDataset.control
            guard bindingURL.standardizedFileURL == control.appendingPathComponent("binding.json").standardizedFileURL else { throw AppRecordBindingError.rebinding }
            try AppRecordRebinding.recover(at: control)
            var previous: [String: Data] = [:]
            for name in AppRecordRebinding.names { previous[name] = try AppRecordRebinding.bytes(control.appendingPathComponent(name)) }
            guard let raw = previous["binding.json"] else { throw AppRecordBindingError.rebinding }
            let old = try JSONDecoder().decode(Binding.self, from: raw)
            guard old.version == 1, old.consent == Self.consentVersion, !old.owner.isEmpty,
                  URL(string: old.origin)?.scheme == "https",
                  old.origin != origin || old.owner != checkpoint.ownerID else { throw AppRecordBindingError.rebinding }
            try AppRecordDataset.requireScope(owner: old.owner, origin: old.origin)
            let root = try AppRecordDataset.root()
            let pointer = try AppRecordDataset.pointer()
            let present = try AppRecordDataset.presentManifestPaths()
            if old.requiredDatasetID == pointer?.datasetID {
                guard Set(old.requiredManifests ?? []).isSubset(of: Set(present)) else { throw ToolBackupError.invalid }
            }
            // Read only: fingerprint() refreshes the notebook's local backup.
            // The normal capture/validation still runs before any remote save.
            for path in present {
                let parts = path.split(separator: "/").map(String.init)
                let url = parts[0] == "CatIdentity" ? AppRecordDataset.identityURL() : AppRecordDataset.directory(parts[0]).appendingPathComponent(parts[1])
                guard let url else { throw ToolBackupError.invalid }
                _ = try AppRecordJSON.read(url)
            }
            var next: [String: Data] = [:]
            if let pointer {
                let receipt = try ToolBackupFiles.read(root.appendingPathComponent("dataset.json"), maximum: 4096)
                let active = AppRecordDataset.Pointer(version: 1, datasetID: pointer.datasetID,
                    owner: checkpoint.ownerID, origin: origin, manifests: pointer.manifests, sourceReceipt: receipt)
                next["active.json"] = try JSONEncoder().encode(active)
            }
            if let claim = previous["owner.json"] {
                let oldClaim = try JSONDecoder().decode(AppRecordDataset.Pointer.self, from: claim)
                guard oldClaim.version == 1, oldClaim.owner == old.owner, oldClaim.origin == old.origin else { throw AppRecordBindingError.rebinding }
            }
            next["owner.json"] = try JSONEncoder().encode(AppRecordDataset.Pointer(version: 1,
                datasetID: pointer?.datasetID ?? UUID(), owner: checkpoint.ownerID, origin: origin))
            var value = Binding(version: 1, origin: origin, owner: checkpoint.ownerID, consent: Self.consentVersion, enabled: true)
            value.requiredDatasetID = pointer?.datasetID
            value.requiredManifests = present
            next["binding.json"] = try JSONEncoder().encode(value)
            try AppRecordRebinding.begin(at: control, previous: previous, next: next, fence: {})
            try AppRecordDataset.requireScope(owner: checkpoint.ownerID, origin: origin)
            guard try AppRecordDataset.root() == root else { throw AppRecordBindingError.rebinding }
            enabled = true
        }
    }
    /// 11/20: the explicit start only. Settings that are corrupt or carry an
    /// older consent are copied to previous-settings/ before they are
    /// replaced; settings written by a newer build are never touched.
    nonisolated private func setAsideUnusableBinding(_ failure: Error) throws {
        AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
        let control = bindingURL.deletingLastPathComponent()
        try AppRecordRebinding.recover(at: control)
        let raw = try ToolBackupFiles.read(bindingURL, maximum: 8192)
        let found = AppRecordUnusableBinding.classify(raw, currentConsent: Self.consentVersion,
            decodes: { (try? JSONDecoder().decode(Binding.self, from: $0)) != nil })
        switch found {
        case nil: throw failure
        case .newerFormat?: throw AppRecordBindingError.format
        case .newerConsent?: throw AppRecordBindingError.consent
        case .unreadable?:
            try AppRecordUnusableBinding.setAside(raw, in: control)
            try FileManager.default.removeItem(at: bindingURL)
        case .olderConsent(let repaired)?:
            try AppRecordUnusableBinding.setAside(raw, in: control)
            try AppRecordDataset.writeBackedUp(repaired, to: bindingURL)
        }
    }
    func enable() async {
        let intent = saveIntent.ticket()
        await yieldCleanup()
        guard (try? saveIntent.require(intent)) != nil else { return }
        guard !busy else { report(AppRecordBindingError.busy); return }
        guard let origin = configuration.origin?.absoluteString else { report(AppRecordBindingError.rebinding); return }
        busy = true
        title = NSLocalizedString("保存の準備中…", comment: ""); detail = nil
        do {
            var previous: Binding?
            var changingDestination = false
            do { previous = try binding() }
            catch AppRecordBindingError.destination { changingDestination = true }
            catch let failure where AppRecordUnusableBinding.mayRepair(failure) {
                // 11/20: only this button, with today's consent on screen,
                // replaces settings this build cannot use. Their bytes are
                // kept aside first; settings from a newer build stay refused.
                try setAsideUnusableBinding(failure)
                do { previous = try binding() }
                catch AppRecordBindingError.destination { changingDestination = true }
            }
            // Explicit start may use the newly authenticated Apple account.
            // Automatic/background work remains fenced to the previous owner.
            let checkpoint = try await client.prepareSession()
            let fence = saveIntent.fence(intent, try await client.localSessionFence(checkpoint))
            if changingDestination || (previous != nil && previous?.owner != checkpoint.ownerID) {
                try rebind(origin: origin, checkpoint: checkpoint, fence: fence)
            } else {
                try fence {
                    AppRecordDataset.writeLock.lock(); defer { AppRecordDataset.writeLock.unlock() }
                    try AppRecordDataset.requireScope(owner: checkpoint.ownerID, origin: origin)
                    try AppRecordDataset.claim(owner: checkpoint.ownerID, origin: origin)
                    if var value = previous {
                        guard value.owner == checkpoint.ownerID else { throw ManagedPreservationError.staleSession }
                        value.enabled = true; try write(value)
                    } else {
                        try write(Binding(version: 1, origin: origin, owner: checkpoint.ownerID,
                            consent: Self.consentVersion, enabled: true))
                    }
                }
            }
            cachedIndex = nil; cachedMembership = nil
            requested = true; conflict = false; nextAttempt = .distantPast; flushEdits()
            UsageCounter.shared.count(.autosaveStarted)  // Usage (11/7): saving is bound and on
            busy = false
            await synchronize()
        } catch {
            busy = false
            guard (try? saveIntent.require(intent)) != nil else { return }
            report(error)
            if !(error is AppRecordBindingError) { detail = (detail ?? NSLocalizedString("保存を始められませんでした。", comment: "")) + "（P04）" }
        }
    }
    func pause() {
        saveIntent.invalidate()
        enabled = false; requested = false; conflict = false
        title = NSLocalizedString("自動保存はオフです", comment: ""); detail = nil
        cleanupYield = true; cachedIndex = nil; cachedMembership = nil
        planEnded = false; waitingForEditor = false; flushEdits()
        do {
            guard var value = try binding() else { return }
            value.enabled = false; try write(value)
            title = NSLocalizedString("自動保存はオフです", comment: "")
        } catch { report(error) }
    }
    /// 11/21: signed out of, or deleting, the 保存 account. Saving cannot go
    /// on without it and its 「やめる」 button is gone with the sign-in, so it
    /// turns off here the same way as that button: the settings keep their
    /// owner and history, saved and local records stay, and signing in again
    /// shows 「保存を始める」. Turning off cannot fail into a retry loop: the
    /// in-memory state is off even if the settings cannot be written now.
    func accountEnded() {
        guard enabled else { return }
        pause()
        if (try? binding())?.enabled == true {
            // The settings could not be written now: still off in this run,
            // with no error shown for a save nobody can resume here.
            enabled = false; requested = false
            title = NSLocalizedString("自動保存はオフです", comment: ""); detail = nil
        }
    }
    func retry() async { flushEdits(); requested = true; conflict = false; nextAttempt = .distantPast; await synchronize() }
    func resolveConflict(useRemote: Bool) async {
        let intent = saveIntent.ticket()
        await yieldCleanup()
        guard (try? saveIntent.require(intent)) != nil else { return }
        guard !busy else { return }
        busy = true
        do {
            guard var value = try binding(), value.enabled else { throw ManagedPreservationError.consentRequired }
            let checkpoint = try await client.prepareSession(expectedOwner: value.owner)
            try await require(value, checkpoint)
            let headID = AppRecordHead.id(origin: value.origin, owner: value.owner)
            guard let remote = try await remoteHead(headID) else {
                // 11/20: nothing on the server to choose. Either answer keeps
                // this iPhone's records and starts a new head from them.
                try await forgetMissingRemote(&value, headID: headID, checkpoint: checkpoint, intent: intent)
                try saveIntent.require(intent)
                conflict = false; requested = true; nextAttempt = .distantPast; flushEdits()
                title = NSLocalizedString("保存の準備中…", comment: ""); detail = nil
                busy = false
                if enabled, (try? saveIntent.require(intent)) != nil { await synchronize() }
                return
            }
            let fingerprint = try await AppRecordBackground.fingerprint()
            // Retain a complete remote copy even when choosing this device.
            let record = try await index(remote.1)
            let restored = try await ToolBackupTransfer.restoreWithSession(record, client: client) { _, _ in }
            let saved = restored.saved
            let restoredCheckpoint = restored.checkpoint
            try await require(value, restoredCheckpoint)
            guard try await remoteHead(headID)?.0.revision == remote.0.revision else { throw ManagedPreservationError.conflict }
            if useRemote {
                let fence = saveIntent.fence(intent, try await client.localSessionFence(restoredCheckpoint))
                try await AppRecordDataset.activate(saved, origin: value.origin, expectedFingerprint: fingerprint, validateSession: fence)
                try saveIntent.require(intent)
                value.fingerprint = try await AppRecordBackground.fingerprint()
                value.pending = nil; value.pendingFingerprint = nil; value.pendingBase = nil
                value.unsaved = nil; value.pendingUnsaved = nil
            } else {
                guard try await AppRecordBackground.fingerprint() == fingerprint else { throw ToolBackupError.changed }
                // An earlier immutable snapshot may already have been retired
                // by another device. Rebase through a newly validated ID.
                value.pending = nil; value.pendingFingerprint = nil; value.pendingBase = nil; value.pendingPrevious = nil
                value.fingerprint = nil; value.pendingUnsaved = nil
            }
            value.revision = remote.0.revision; value.snapshotID = remote.1.snapshotID
            value.filteredNotebookSnapshotID = saved.index.containsFamilyNotebookProjections ? nil : saved.id
            try await require(value, restoredCheckpoint); try write(value, intent: intent)
            try saveIntent.require(intent)
            conflict = false; requested = true; nextAttempt = .distantPast; flushEdits()
            title = NSLocalizedString("保存の準備中…", comment: ""); detail = nil
        } catch {
            if (try? saveIntent.require(intent)) != nil { report(error) }
        }
        busy = false
        if enabled, !conflict, (try? saveIntent.require(intent)) != nil { await synchronize() }
    }
    private func require(_ value: Binding, _ checkpoint: ManagedPreservationClient.SessionCheckpoint) async throws {
        try Task.checkCancellation()
        try await client.requireSessionCheckpoint(checkpoint)
        try AppRecordDataset.requireScope(owner: value.owner, origin: value.origin)
        guard enabled, checkpoint.ownerID == value.owner, let current = try binding(),
              current.owner == value.owner, current.origin == value.origin, current.enabled,
              current.consent == value.consent else { throw ManagedPreservationError.staleSession }
    }
    private func remoteHead(_ id: UUID) async throws -> (ManagedPreservationRecord, AppRecordHead)? {
        do {
            let snapshot = try await client.detail(id)
            return (snapshot.record, try AppRecordHead.decode(snapshot.document))
        } catch ManagedPreservationError.notFound { return nil }
    }
    /// 11/20: the server answered "no such head" (404/410) while this iPhone
    /// remembers a saved revision: its copy was erased or never came back.
    /// That is not a conflict — this iPhone holds the only copy — so the
    /// next save starts a new head from it. Asked a second time first, so a
    /// single odd answer never counts. Nothing local is restored, removed or
    /// rewritten here: an absent remote never stands for "deleted everything".
    private func forgetMissingRemote(_ value: inout Binding, headID: UUID,
                                     checkpoint: ManagedPreservationClient.SessionCheckpoint, intent: UInt64) async throws {
        try await require(value, checkpoint)
        guard try await remoteHead(headID) == nil else { throw ToolBackupError.changed }
        try saveIntent.require(intent)
        try await require(value, checkpoint)
        value = Self.startingNewRemote(value)
        try write(value, intent: intent)
    }
    /// Forgets only what described the vanished head. A prepared capture
    /// keeps its old base, so it is abandoned and prepared again.
    nonisolated static func startingNewRemote(_ value: Binding) -> Binding {
        var next = value
        next.revision = nil; next.snapshotID = nil; next.fingerprint = nil
        next.filteredNotebookSnapshotID = nil; next.pendingPrevious = nil
        return next
    }
    private func index(_ head: AppRecordHead) async throws -> ManagedPreservationRecord {
        struct Header: Decodable { let version: Int }
        let record = try await client.detail(head.snapshotID).record
        guard record.revision == 1, let part = record.document.toolBackup,
              part.kind == "index", part.sha256 == head.indexHash,
              let bytes = Data(base64Encoded: part.payload), ToolBackupIndex.hash(bytes) == head.indexHash,
              [3, 4].contains(try JSONDecoder().decode(Header.self, from: bytes).version) else { throw ToolBackupError.invalid }
        if try JSONDecoder().decode(Header.self, from: bytes).version == 4 {
            guard try ToolBackupTree.decode(part).prefix.isEmpty else { throw ToolBackupError.invalid }
        }
        return record
    }
    private func indexKey(_ value: Binding, revision: Int, head: AppRecordHead) throws -> IndexKey {
        IndexKey(owner: value.owner, origin: value.origin, dataset: try AppRecordDataset.pointer()?.datasetID,
                 revision: revision, snapshot: head.snapshotID, hash: head.indexHash)
    }
    private func decodedIndex(_ remote: (ManagedPreservationRecord, AppRecordHead), value: Binding,
                              checkpoint: ManagedPreservationClient.SessionCheckpoint) async throws -> ToolBackupIndex {
        try await require(value, checkpoint)
        let key = try indexKey(value, revision: remote.0.revision, head: remote.1)
        if let cachedIndex, cachedIndex.key == key { return cachedIndex.index }
        let record = try await index(remote.1)
        let decoded = try await ToolBackupTransfer.loadIndex(record, client: client)
        try await require(value, checkpoint)
        guard key == (try indexKey(value, revision: remote.0.revision, head: remote.1)) else { throw ToolBackupError.changed }
        cachedIndex = (key, decoded)
        return decoded
    }
    private func cleanupBoundary(_ value: Binding, checkpoint: ManagedPreservationClient.SessionCheckpoint) async throws {
        guard cleanupForeground, (!cleanupYield || cleanupRequiredForCapacity), !busy else { throw CancellationError() }
        try await require(value, checkpoint)
        guard let current = try binding(), current.revision == value.revision,
              current.snapshotID == value.snapshotID, current.pending == nil else { throw CancellationError() }
    }
    private func enqueueCleanup(_ initial: Binding, remote: (ManagedPreservationRecord, AppRecordHead)?,
                                checkpoint: ManagedPreservationClient.SessionCheckpoint,
                                retainedIndex: ToolBackupIndex? = nil, requiredForCapacity: Bool = false) {
        guard cleanupTask == nil, cleanupForeground, Date() >= cleanupNextAttempt else { return }
        cleanupYield = false; cleanupPending = true
        cleanupRequiredForCapacity = requiredForCapacity
        let intent = saveIntent.ticket()
        // 1115v-4: tidying is the app's own work, even after a tap.
        cleanupTask = Task { [weak self] in await SharingPersonAction.automatic {
            await Task.yield()
            guard let self else { return }
            await self.runCleanup(initial, remote: remote, checkpoint: checkpoint, retainedIndex: retainedIndex, intent: intent)
            self.cleanupTask = nil
            self.cleanupRequiredForCapacity = false
        } }
    }
    private func runCleanup(_ initial: Binding, remote: (ManagedPreservationRecord, AppRecordHead)?,
                            checkpoint: ManagedPreservationClient.SessionCheckpoint,
                            retainedIndex: ToolBackupIndex?, intent: UInt64) async {
        var value = initial
        do {
            try saveIntent.require(intent)
            try await cleanupBoundary(value, checkpoint: checkpoint)
            let retained: Set<UUID>
            if let retainedIndex { retained = retainedIndex.recordIDs }
            else if !(value.retiring ?? []).isEmpty, let remote {
                let decoded = try await decodedIndex(remote, value: value, checkpoint: checkpoint)
                retained = decoded.recordIDs
            } else { retained = [] }
            for retiring in value.retiring ?? [] where retiring != value.snapshotID {
                try await cleanupBoundary(value, checkpoint: checkpoint)
                do {
                    let pending = try ToolBackupFiles.pendingDeletions(owner: value.owner).first { $0.id == retiring }
                    let old: ToolBackupIndex
                    if let pending { old = pending.index }
                    else {
                        let snapshot = try await client.detail(retiring).record
                        guard let part = snapshot.document.toolBackup, let bytes = Data(base64Encoded: part.payload) else { throw ToolBackupError.invalid }
                        old = try await ToolBackupTransfer.loadIndex(snapshot, client: client)
                    }
                    guard old.version >= 3 else { throw ToolBackupError.invalid }
                    let cleanupBinding = value
                    try await ToolBackupTransfer.delete(old, client: client, retaining: retained, continueCleanup: { [weak self] in
                        guard let self else { throw CancellationError() }
                        try await self.cleanupBoundary(cleanupBinding, checkpoint: checkpoint)
                    }) { _, _ in }
                } catch ManagedPreservationError.notFound { }
                try await require(value, checkpoint)
                value.retiring?.removeAll { $0 == retiring }; try write(value, intent: intent)
                if cleanupRequiredForCapacity, (value.retiring ?? []).count < 6 { return }
            }
            try await collectParts(value, checkpoint: checkpoint, yielding: true)
            try saveIntent.require(intent)
            cleanupNextAttempt = .distantPast; cleanupPending = false
        } catch is CancellationError {
            // Yield only at completed request boundaries; journals stay durable.
        } catch {
            guard (try? saveIntent.require(intent)) != nil else { return }
            cachedIndex = nil
            cleanupNextAttempt = Date().addingTimeInterval(60)
            // Cleanup never changes the save's title/error or its retry deadline.
        }
    }

    private func synchronize(background: Bool = false) async {
        guard Date() >= saveAfter, Date() >= nextAttempt else { return }
        if cleanupTask != nil, !requested { return }
        await saveLifetime.run(startsInBackground: background) { [self] in
            // The bounded background grant must also cover waiting for an
            // in-flight cleanup request to reach its safe yield boundary.
            await yieldCleanup()
            guard !Task.isCancelled else { return }
            await synchronizeOnce()
        }
    }
    /// The binding when there is work to do; nil when this second has none.
    /// Runs before `busy` is taken, with no await, so an idle second of the
    /// loop publishes nothing. A thrown error is handled after `busy`.
    private func bindingWithWork() throws -> Binding? {
        guard let value = try binding(), value.enabled else { title = NSLocalizedString("自動保存はオフです", comment: ""); return nil }
        try AppRecordDataset.requireScope(owner: value.owner, origin: value.origin)
        // Every live store commit and foreground entry requests work. An
        // idle timer must not reassemble years of notes every eight seconds.
        guard requested || cleanupPending || value.pending != nil || !(value.retiring ?? []).isEmpty || waitingForEditor else { return nil }
        if !requested, Date() < cleanupNextAttempt { return nil }
        return value
    }
    private func synchronizeOnce() async {
        let intent = saveIntent.ticket()
        guard enabled, active || requested, !busy, !conflict, Date() >= nextAttempt else { return }
        let starting = Result { try bindingWithWork() }
        if case .success(nil) = starting { return }
        busy = true
        defer { busy = false }
        var phase = NSLocalizedString("保存設定を確認", comment: "")
        var accepted: AcceptedSave?
        var cleanup = false
        // 1115v-4: whether this pass moved anything, for a RATE_LIMITED end.
        let admittedAtStart = await client.admittedCalls()
        do {
            guard var value = try starting.get() else { return }
            try AppRecordEditingLease.requireIdle()
            let currentFingerprint = try await AppRecordBackground.fingerprint()
            try saveIntent.require(intent)
            flushEdits()
            if waitingForEditor, currentFingerprint == value.fingerprint {
                // A long editing session must not poll the server every eight
                // seconds merely because a previously seen restore is waiting.
                try AppRecordEditingLease.requireIdle()
                waitingForEditor = false
            }
            // No network polling for an unchanged dataset. Foreground entry and
            // commits request one check; conflict detection also occurs at CAS.
            guard Self.needsAuthenticatedWork(value, fingerprint: currentFingerprint, requested: requested || cleanupPending) else { return }
            // Only actual work/foreground checks may renew access. An unchanged
            // eight-second timer must not extend device idle expiry or call Apple.
            let checkpoint = try await client.prepareSession(expectedOwner: value.owner)
            try saveIntent.require(intent)
            try await require(value, checkpoint)
            try saveIntent.require(intent)
            // An unchanged saved dataset must still clear a previously ended plan
            // after fresh server confirmation, before the saved fast return.
            // 11/21: settings that never saved (a new iPhone) go on to look for
            // a saved copy first: reading it back needs no Plus (the server
            // asks for Plus only to save). Nothing is sent before the same
            // membership check further down.
            if planEnded, value.revision != nil || value.pending != nil {
                let resumed = try await saveMembership(checkpoint)
                try saveIntent.require(intent)
                try await require(value, checkpoint)
                try saveIntent.require(intent)
                guard resumed.canSave else { throw ManagedPreservationError.membershipRequired }
                planEnded = false; forgetPlanEndSeen()
            }
            releaseUploadedPayload(value.snapshotID, owner: value.owner)
            var pendingCapture: ToolBackupFiles.Saved?
            if let pending = value.pending {
                let receipt = ToolBackupFiles.directory(pending).appendingPathComponent("pending.json")
                if FileManager.default.fileExists(atPath: receipt.path) {
                    let saved = try JSONDecoder().decode(ToolBackupFiles.Saved.self,
                        from: ToolBackupFiles.read(receipt, maximum: ToolBackupIndex.maximumReceiptBytes))
                    guard saved.id == pending, saved.owner == value.owner else { throw ToolBackupError.invalid }
                    try saved.index.validate()
                    pendingCapture = saved
                }
            }
            let replacePendingNotebook = pendingCapture.map {
                $0.index.containsFamilyNotebookProjections && $0.filteredFamilyNotebook != true
            } ?? false
            // 11/16: a snapshot prepared by an earlier version can hold a photo
            // the server refuses (INVALID_JPEG). Resuming it would stop every
            // later save, so it is abandoned and prepared again from the live
            // records, where such a photo goes as a plain copy.
            let replacePendingPhoto = pendingCapture.map(AppRecordCapture.holdsRefusedPhoto) ?? false
            if let pending = value.pending, !replacePendingNotebook, !replacePendingPhoto {
                phase = NSLocalizedString("中断した送信を再開", comment: "")
                try await ToolBackupTransfer.resumeMetadataBatchIfNeeded(snapshotID: pending, owner: value.owner,
                    client: client, checkpoint: checkpoint)
                try await require(value, checkpoint)
                try saveIntent.require(intent)
            }
            let headID = AppRecordHead.id(origin: value.origin, owner: value.owner)
            requested = false
            let remote = try await remoteHead(headID)
            try saveIntent.require(intent)
            try await require(value, checkpoint)
            try saveIntent.require(intent)
            if remote == nil, value.revision != nil {
                // 11/20: no head on the server, yet this iPhone remembers one.
                // Not a disagreement: this iPhone holds the only copy.
                try await forgetMissingRemote(&value, headID: headID, checkpoint: checkpoint, intent: intent)
                try saveIntent.require(intent)
            }
            if remote?.0.revision != value.revision, let retiring = remote?.1.retiring {
                value.retiring = Array(Set((value.retiring ?? []) + retiring)); try write(value, intent: intent)
            }
            if remote?.0.revision != value.revision {
                if let pending = value.pending, remote?.1.snapshotID == pending {
                    // An acknowledged head whose response was lost is success,
                    // never a second snapshot or a blind overwrite.
                    value.revision = remote?.0.revision; value.snapshotID = pending
                    if let capture = pendingCapture, !replacePendingNotebook {
                        value.filteredNotebookSnapshotID = capture.id
                    }
                    value.fingerprint = value.pendingFingerprint; value.pending = nil
                    value.unsaved = pendingCapture?.skipped ?? value.pendingUnsaved; value.pendingUnsaved = nil
                    if let previous = value.pendingPrevious { value.retiring = Array(Set((value.retiring ?? []) + [previous])) }
                    value.pendingPrevious = nil
                    value.pendingFingerprint = nil; value.pendingBase = nil; try write(value, intent: intent)
                    releaseUploadedPayload(pending, owner: value.owner)
                } else if value.pending != nil || !(value.unsaved ?? []).isEmpty || !(value.pendingUnsaved ?? []).isEmpty {
                    // Local manifests still include items a partial save left out.
                    // Protect them before checking for an empty dataset or matching
                    // fingerprint. Our own accepted upload was handled above.
                    try AppRecordEditingLease.requireIdle()
                    throw ManagedPreservationError.conflict
                } else if let remote, try AppRecordDataset.isEmpty() || value.fingerprint == currentFingerprint {
                    try AppRecordEditingLease.requireIdle()
                    title = NSLocalizedString("記録を復元しています…", comment: "")
                    let record = try await index(remote.1)
                    try saveIntent.require(intent)
                    let restored = try await ToolBackupTransfer.restoreWithSession(record, client: client) { _, _ in }
                    try saveIntent.require(intent)
                    let saved = restored.saved
                    try await require(value, restored.checkpoint)
                    try saveIntent.require(intent)
                    guard try await remoteHead(headID)?.0.revision == remote.0.revision else { throw ManagedPreservationError.conflict }
                    try saveIntent.require(intent)
                    let fence = saveIntent.fence(intent, try await client.localSessionFence(restored.checkpoint))
                    try saveIntent.require(intent)
                    try await AppRecordDataset.activate(saved, origin: value.origin, expectedFingerprint: currentFingerprint, validateSession: fence)
                    try saveIntent.require(intent)
                    value.revision = remote.0.revision; value.snapshotID = saved.id
                    value.filteredNotebookSnapshotID = saved.filteredFamilyNotebook == true || !saved.index.containsFamilyNotebookProjections ? saved.id : nil
                    value.fingerprint = try await AppRecordBackground.fingerprint(); value.pending = nil
                    try saveIntent.require(intent)
                    value.unsaved = nil; value.pendingUnsaved = nil
                    value.pendingFingerprint = nil; value.pendingBase = nil; try write(value, intent: intent)
                    title = NSLocalizedString("復元しました", comment: ""); detail = NSLocalizedString("いつもの画面で記録を使えます。", comment: ""); return
                } else { throw ManagedPreservationError.conflict }
            }
            if remote?.0.revision == value.revision, remote?.1.snapshotID == value.snapshotID {
                accepted = try await acceptedSave(value, checkpoint: checkpoint)
                try saveIntent.require(intent)
            }
            // 11/21: what the last save left out is tried again (see unsavedRetryAt).
            let retriesUnsaved = !(value.unsaved ?? []).isEmpty && Date() >= unsavedRetryAt
            if value.fingerprint == currentFingerprint, value.pending == nil, !value.needsNotebookBackupUpdate, !retriesUnsaved {
                guard await stillSaved(accepted) else { throw ToolBackupError.changed }
                try saveIntent.require(intent)
                showSaved(value); transientFailures = 0; rateLimitedQuietPasses = 0; failureStreak = AppRecordFailureStreak()
                enqueueCleanup(value, remote: remote, checkpoint: checkpoint)
                return
            }
            // A seventh outstanding retirement cannot be published. Keep the
            // existing six-entry bound and make room before preparing any PUT.
            if (value.retiring ?? []).count >= 6 {
                enqueueCleanup(value, remote: remote, checkpoint: checkpoint, requiredForCapacity: true)
                requested = true
                // 11/21: the change is not saved yet; never leave 保存済み on
                // screen. A running cleanup holds the next pass by itself
                // (synchronize waits for it); one that failed waits for its
                // own retry instead of a full pass every second.
                title = NSLocalizedString("保存待ちの変更があります", comment: ""); detail = nil
                if cleanupTask == nil { nextAttempt = max(Date().addingTimeInterval(5), cleanupNextAttempt) }
                return
            }
            cleanup = false
            let membership = try await saveMembership(checkpoint)
            try saveIntent.require(intent)
            try await require(value, checkpoint)
            try saveIntent.require(intent)
            guard membership.canSave else { throw ManagedPreservationError.membershipRequired }
            planEnded = false; forgetPlanEndSeen()
            let usage = try await client.saveUsage()
            try saveIntent.require(intent)
            let support = usage.value.toolSnapshots
            guard (support?.maximumIndexVersion ?? 0) >= 3 else { throw ManagedPreservationError.servicePaused }
            let previous: ToolBackupIndex?
            if let remote {
                previous = try await decodedIndex(remote, value: value, checkpoint: checkpoint)
                try saveIntent.require(intent)
            } else { previous = nil }
            if let previous, !previous.containsFamilyNotebookProjections, value.needsNotebookBackupUpdate,
               value.fingerprint == currentFingerprint, value.pending == nil, !retriesUnsaved {
                guard await stillSaved(accepted) else { throw ToolBackupError.changed }
                try saveIntent.require(intent)
                value.filteredNotebookSnapshotID = previous.snapshotID
                try write(value, intent: intent)
                showSaved(value); noteSaved(); transientFailures = 0; rateLimitedQuietPasses = 0; failureStreak = AppRecordFailureStreak()
                enqueueCleanup(value, remote: remote, checkpoint: checkpoint)
                return
            }
            accepted = nil
            let saved: ToolBackupFiles.Saved
            // 11/20: a capture prepared against a head the server no longer
            // has is prepared again too (see forgetMissingRemote).
            let pendingOnMissingHead = value.pending != nil && value.pendingBase != value.revision && value.revision == nil
            if let pending = value.pending, pendingCapture == nil || replacePendingNotebook || replacePendingPhoto || pendingOnMissingHead {
                // OS backup deliberately excludes transport staging. A head
                // accepted before its reply was lost was reconciled above;
                // otherwise recapture current live records under a fresh ID.
                phase = NSLocalizedString("欠落した転送を整理", comment: "")
                try await require(value, checkpoint)
                try saveIntent.require(intent)
                guard try await AppRecordBackground.fingerprint() == currentFingerprint else { throw ToolBackupError.changed }
                try saveIntent.require(intent)
                do { try await client.abandonToolSnapshot(pending, checkpoint: checkpoint) }
                catch ManagedPreservationError.notFound where pendingOnMissingHead { }
                try saveIntent.require(intent)
                try await require(value, checkpoint)
                try saveIntent.require(intent)
                value.pending = nil; value.pendingFingerprint = nil; value.pendingBase = nil; value.pendingPrevious = nil
                try write(value, intent: intent)
                pendingCapture = nil
                try await collectParts(value, checkpoint: checkpoint)
                try saveIntent.require(intent)
            }
            if value.pending != nil, let capture = pendingCapture {
                saved = capture
                guard saved.owner == value.owner, value.pendingBase == value.revision else { throw ManagedPreservationError.conflict }
            } else {
                phase = NSLocalizedString("端末の記録から送信を準備", comment: "")
                title = NSLocalizedString("保存の準備中…", comment: "")
                saved = try await AppRecordCapture.prepare(owner: value.owner, origin: value.origin, previous: previous, indexVersion: (support?.maximumIndexVersion ?? 0) >= 4 ? 4 : 3)
                try saveIntent.require(intent)
                guard try await AppRecordBackground.fingerprint() == currentFingerprint else { throw ToolBackupError.changed }
                try saveIntent.require(intent)
                value.pending = saved.id; value.pendingFingerprint = currentFingerprint; value.pendingBase = value.revision
                value.pendingPrevious = remote?.1.snapshotID; value.pendingUnsaved = saved.skipped
                try await require(value, checkpoint); try write(value, intent: intent)
                try saveIntent.require(intent)
            }
            title = NSLocalizedString("保存中…", comment: "")
            detail = NSLocalizedString("アプリを閉じても、次に開いたときに続きます。", comment: "")
            phase = NSLocalizedString("準備した記録を送信", comment: "")
            do {
                try await ToolBackupTransfer.upload(saved, client: client, confirmedUsage: usage) { _, _ in }
                try saveIntent.require(intent)
            } catch ManagedPreservationError.snapshotAbandoned {
                try await require(value, checkpoint)
                try saveIntent.require(intent)
                value.pending = nil; value.pendingFingerprint = nil; value.pendingBase = nil; value.pendingPrevious = nil
                try write(value, intent: intent)
                throw ToolBackupError.changed
            }
            try await require(value, checkpoint)
            try saveIntent.require(intent)
            let indexBytes = try ToolBackupFiles.read(ToolBackupFiles.directory(saved.id).appendingPathComponent("index-wire.json"), maximum: ToolBackupIndex.maximumIndexBytes)
            let retiring = Array(Set((value.retiring ?? []) + (value.pendingPrevious.map { [$0] } ?? []))).sorted { $0.uuidString < $1.uuidString }
            guard retiring.count <= 6 else { throw ManagedPreservationError.servicePaused }
            let head = AppRecordHead(kind: "app-records-v1", snapshotID: saved.id, indexHash: ToolBackupIndex.hash(indexBytes), retiring: retiring.isEmpty ? nil : retiring)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let document = ManagedPreservationDocument(formatVersion: 1,
                text: String(decoding: try encoder.encode(head), as: UTF8.self), capturedAt: nil,
                writtenAt: saved.index.createdAt, updatedAt: saved.index.createdAt, catNames: [], photoFile: nil)
            let revision = try await client.put(.init(recordID: headID, document: document, jpegData: nil),
                expectedRevision: value.pendingBase, consent: true, checkpoint: checkpoint)
            try saveIntent.require(intent)
            try await require(value, checkpoint)
            try saveIntent.require(intent)
            value.revision = revision; value.snapshotID = saved.id; value.fingerprint = value.pendingFingerprint
            value.filteredNotebookSnapshotID = saved.id
            value.unsaved = saved.skipped ?? value.pendingUnsaved; value.pendingUnsaved = nil
            if !(value.unsaved ?? []).isEmpty { unsavedRetryAt = Date().addingTimeInterval(6 * 3600) }
            if let previous = value.pendingPrevious { value.retiring = Array(Set((value.retiring ?? []) + [previous])) }
            value.pendingPrevious = nil
            value.pending = nil; value.pendingFingerprint = nil; value.pendingBase = nil; try write(value, intent: intent)
            // The publication is complete before any old snapshot is removed.
            accepted = try await acceptedSave(value, checkpoint: checkpoint)
            try saveIntent.require(intent)
            releaseUploadedPayload(saved.id, owner: value.owner)
            let isSaved = await stillSaved(accepted)
            try saveIntent.require(intent)
            if isSaved { showSaved(value); noteSaved() } else { title = NSLocalizedString("保存待ちの変更があります", comment: ""); detail = nil }
            transientFailures = 0; rateLimitedQuietPasses = 0; failureStreak = AppRecordFailureStreak()
            if !isSaved { requested = true }
            // The already validated immutable index belongs to this exact CAS.
            cachedIndex = (try indexKey(value, revision: revision, head: head), saved.index)
            enqueueCleanup(value, remote: nil, checkpoint: checkpoint, retainedIndex: saved.index)
        } catch AppRecordEditingError.inProgress {
            guard (try? saveIntent.require(intent)) != nil else { return }
            waitingForEditor = true
            title = NSLocalizedString("入力が終わるのを待っています", comment: "")
            detail = NSLocalizedString("入力を終えると、自動保存を続けます。", comment: "")
            requested = true; nextAttempt = Date().addingTimeInterval(8)
        } catch ToolBackupError.changed {
            guard (try? saveIntent.require(intent)) != nil else { return }
            title = NSLocalizedString("保存待ちの変更があります", comment: ""); requested = true; nextAttempt = .distantPast
            detail = NSLocalizedString("保存の途中で記録が変わりました。自動で続きを保存します。", comment: "")
#if DEBUG
            if CommandLine.arguments.contains("--app-records-ui-fixture") { detail = "再試行工程: " + phase }
#endif
        }
          catch {
            guard (try? saveIntent.require(intent)) != nil else { return }
            let admittedNow = await client.admittedCalls()
            lastPassProgressed = admittedAtStart.map { start in admittedNow.map { $0 > start } ?? false } ?? false
            await reportSyncFailure(error, cleanup: cleanup, accepted: accepted, intent: intent)
            lastPassProgressed = false
        }
    }
    static func needsAuthenticatedWork(_ value: Binding, fingerprint: String, requested: Bool) -> Bool {
        requested || fingerprint != value.fingerprint || value.pending != nil || value.needsNotebookBackupUpdate
            || !(value.retiring ?? []).isEmpty
    }
    private func report(_ error: Error) {
        if error is AppRecordEditingError {
            title = NSLocalizedString("入力が終わるのを待っています", comment: "")
            detail = NSLocalizedString("入力を終えてから、もう一度復元してください。", comment: "")
            requested = true; nextAttempt = .distantPast; return
        }
        cachedIndex = nil; cachedMembership = nil
        let transient = Self.isConnectionFailure(error)
        if error as? ManagedPreservationError == .rateLimited {
            // 1115v-4: the server's minute (or this iPhone's gate) is full.
            // Moved something: again as soon as the gate opens. Nothing
            // moved: 10, 20, 40, then 60 s, never before the gate opens.
            rateLimitedQuietPasses = lastPassProgressed ? 0 : rateLimitedQuietPasses + 1
            nextAttempt = PreservationRetrySchedule.next(now: Date(), progressed: lastPassProgressed,
                quietPasses: rateLimitedQuietPasses, opensAt: PreservationCallBudget.shared.nextAutomatic())
        } else if transient {
            transientFailures += 1
            nextAttempt = Date().addingTimeInterval(transientFailures == 1 ? 5 : transientFailures == 2 ? 15 : 60)
        } else { nextAttempt = Date().addingTimeInterval(60) }
        if let failure = error as? ManagedPreservationError,
           [.membershipRequired, .servicePaused, .capacityReached, .authenticationRequired, .staleSession].contains(failure) {
            nextAttempt = Date().addingTimeInterval(300)
        }
        if error as? ManagedPreservationError == .conflict {
            conflict = true; title = NSLocalizedString("ほかのiPhoneの記録と内容が違います", comment: "")
            detail = NSLocalizedString("どちらの記録も残っています。下から、使う方を選んでください。", comment: "")
        } else {
            title = NSLocalizedString("まだ保存していない変更があります", comment: "")
            detail = Self.failureDetail(error)
        }
        failing = true
        if transient {
            let answered = error as? ManagedPreservationError == .invalidResponse
            let online = AppRecordNetworkPath.shared.isOnline || answered
                || error as? ManagedPreservationError == .rateLimited
            failureStreak.record(online: online, serverAnswered: answered, at: Date())
        }
        // 11/20: still retried as before; after a long online failure it is shown.
        retriesByItself = transient && !failureStreak.needsAttention(now: Date())
        if error as? ManagedPreservationError == .membershipRequired { planEnded = true }
        let stop = error as? ManagedPreservationError
        stoppedForPlus = stop == .membershipRequired || stop == .accessUnconfirmed
        if stoppedForPlus { linkedPlusSeenAt = nil }
        intakePaused = stop == .servicePaused
    }

    private static func isConnectionFailure(_ error: Error) -> Bool {
        if error is URLError { return true }
        guard let failure = error as? ManagedPreservationError else { return false }
        return [.unavailable, .interrupted, .invalidResponse, .uploadTimedOut, .rateLimited].contains(failure)
    }

    /// Three states for the person: saved, saving, or something only they can resolve.
    /// Steps inside a save and failures that retry by themselves all read as saving.
    var shownTitle: String {
        if failing && intakePaused { return Self.intakePausedTitle }
        if failing { return retriesByItself ? NSLocalizedString("保存中…", comment: "") : title }
        return [NSLocalizedString("保存待ちの変更があります", comment: ""), NSLocalizedString("保存の準備中…", comment: ""), NSLocalizedString("保存の途中です", comment: "")].contains(title) ? NSLocalizedString("保存中…", comment: "") : title
    }
    var shownDetail: String? {
        if failing && intakePaused { return Self.intakePausedDetail }
        if failing && retriesByItself { return NSLocalizedString("通信が戻ると、自動で続けます。", comment: "") }
        // 11/26 (98d→98e): 「保存中…」 is the status line alone, so turning
        // 「保存済み」 moves nothing below it.
        if shownTitle == NSLocalizedString("保存中…", comment: "") { return nil }
        // Tidying older saves is the app's own work, not something to read about.
        return title == NSLocalizedString("保存済み", comment: "") ? nil : detail
    }
    /// An intake pause is not the person's to resolve: no ［もう一度試す］, no dot.
    var needsAttention: Bool { (failing && !retriesByItself && !intakePaused) || conflict }
    var showsIntakePaused: Bool { enabled && failing && intakePaused && !conflict }

    /// The account screen learns about the plan before a save is tried.
    func notePlanEnded(_ ended: Bool) { planEnded = ended }

    /// The last pass stopped because the server did not see Plus.
    private var stoppedForPlus = false

    /// 11/16: this iPhone's Plus was confirmed again by the billing server
    /// (after a cancellation was undone, or Plus started again). Saving that
    /// stopped for want of Plus goes again by itself at the next pass of the
    /// loop: an automatic call through the preservation gate, never a tap's.
    /// Nothing happens for any other stop (an intake pause, a full storage).
    func noteServerConfirmedPlus() {
        guard enabled, failing || planEnded, stoppedForPlus || planEnded else { return }
        requested = true; nextAttempt = .distantPast
    }

    /// The shared wording points at a list to reload; automatic saving retries by itself.
    private static func failureDetail(_ error: Error) -> String {
        switch error as? ManagedPreservationError {
        case .unavailable?, .interrupted?, .invalidResponse?:
            NSLocalizedString("通信できなかったため、まだ保存できていません。少しすると自動でやり直します。", comment: "")
        default:
            (error as? LocalizedError)?.errorDescription ?? NSLocalizedString("保存できませんでした。このiPhoneの記録は残っています。", comment: "")
        }
    }

    func appleCredentialRevoked() async {
        // Preserve owner-bound consent, pending bytes and all normal records.
        do { guard try await client.appleAuthorizationDidChange() else { return } }
        catch { return /* Unknown status or a newer login must remain intact. */ }
        requested = true; nextAttempt = .distantPast
        title = NSLocalizedString("まだ保存していない変更があります", comment: "")
        detail = ManagedPreservationError.authenticationRequired.errorDescription
        failing = true
    }
#if DEBUG
    func finishCleanupForFixture() async { await cleanupTask?.value }
    func allowCleanupForFixture(_ allowed: Bool) { cleanupForeground = allowed; cleanupNextAttempt = .distantPast }
    var retirementCountForFixture: Int { (try? binding()?.retiring?.count) ?? 0 }
    var cleanupFinishedForFixture: Bool {
        cleanupTask == nil && ((try? binding()?.retiring?.isEmpty) ?? true)
    }
    func verifySchedulingForFixture() throws {
        let now = Date(timeIntervalSince1970: 1000)
        firstEditAt = nil
        committed(now: now)
        guard saveAfter == now.addingTimeInterval(2) else { throw ToolBackupError.storage }
        for i in 1...5 { committed(now: now.addingTimeInterval(Double(i))) }
        guard saveAfter == now.addingTimeInterval(5) else { throw ToolBackupError.storage }
        flushEdits()
        transientFailures = 0
        for seconds in [5.0, 15.0, 60.0, 60.0] {
            let began = Date()
            report(URLError(.networkConnectionLost))
            guard (seconds - 0.1...seconds + 1).contains(nextAttempt.timeIntervalSince(began)) else { throw ToolBackupError.storage }
        }
        for error in [ManagedPreservationError.membershipRequired, .servicePaused, .capacityReached, .authenticationRequired, .staleSession] {
            let began = Date(); report(error)
            guard (299.9...301).contains(nextAttempt.timeIntervalSince(began)) else { throw ToolBackupError.storage }
            // 11/16: the intake pause (S08) is its own state: its words, no
            // ［もう一度試す］; every other stop keeps 「まだ保存していない変更があります」.
            if error == .servicePaused {
                guard intakePaused, !needsAttention, shownTitle == Self.intakePausedTitle,
                      shownDetail == Self.intakePausedDetail else { throw ToolBackupError.storage }
            } else {
                guard !intakePaused, needsAttention, shownTitle == NSLocalizedString("まだ保存していない変更があります", comment: ""),
                      shownDetail != Self.intakePausedDetail else { throw ToolBackupError.storage }
            }
        }
        transientFailures = 0; nextAttempt = .distantPast; planEnded = false
    }
    func stopLoopForFixture() {
        precondition(CommandLine.arguments.contains("--app-records-ui-fixture") && !busy)
        loop?.cancel(); loop = nil
    }
    func verifyInterruptedFailureClassification() async throws {
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await reportSyncFailure(URLError(.networkConnectionLost), cleanup: false, accepted: nil)
            return title == NSLocalizedString("保存の途中です", comment: "") && !failing && nextAttempt == .distantPast
        }
        guard await cancelled.value else { throw ToolBackupError.storage }
        await reportSyncFailure(URLError(.networkConnectionLost), cleanup: false, accepted: nil)
        guard failing, nextAttempt > Date() else { throw ToolBackupError.storage }
        nextAttempt = .distantPast
    }
    func verifyAcceptedSaveFences() async throws {
        guard let value = try binding() else { throw ToolBackupError.storage }
        let checkpoint = try await client.prepareSession(expectedOwner: value.owner)
        guard let accepted = try await acceptedSave(value, checkpoint: checkpoint), await stillSaved(accepted) else { throw ToolBackupError.storage }
        let original = try ToolBackupFiles.read(bindingURL, maximum: 8192)
        defer { try? AppRecordDataset.writeBackedUp(original, to: bindingURL) }
        for mutation in 0..<5 {
            var changed = value
            switch mutation {
            case 0: changed.enabled = false
            case 1: changed.pending = UUID()
            case 2:
                changed = Binding(version: value.version, origin: value.origin, owner: UUID().uuidString.lowercased(),
                    consent: value.consent, enabled: value.enabled, revision: value.revision,
                    snapshotID: value.snapshotID, fingerprint: value.fingerprint,
                    requiredManifests: value.requiredManifests, requiredDatasetID: value.requiredDatasetID)
            case 3: changed.snapshotID = UUID()
            default: changed.requiredDatasetID = UUID()
            }
            try AppRecordDataset.writeBackedUp(JSONEncoder().encode(changed), to: bindingURL)
            guard !(await stillSaved(accepted)) else { throw ToolBackupError.storage }
        }
        try AppRecordDataset.writeBackedUp(original, to: bindingURL)
        let note = AppRecordDataset.directory("CareHandoff").appendingPathComponent("plan.json")
        let bytes = try Data(contentsOf: note)
        try AppRecordDataset.writeBackedUp(bytes + Data("\n".utf8), to: note)
        let changedWasSaved = await stillSaved(accepted)
        try AppRecordDataset.writeBackedUp(bytes, to: note)
        guard !changedWasSaved, await stillSaved(accepted) else { throw ToolBackupError.storage }
        let store = ManagedPreservationSessionStore(origin: value.origin)
        guard let credential = try store.load() else { throw ToolBackupError.storage }
        let replacement = ManagedPreservationSessionStore.Credential(token: String(repeating: "r", count: 43),
            ownerId: credential.ownerId, expiresAt: credential.expiresAt)
        guard try store.save(replacement, replacing: credential) else { throw ToolBackupError.storage }
        let replacedWasSaved = await stillSaved(accepted)
        guard try store.save(credential, replacing: replacement), !replacedWasSaved else { throw ToolBackupError.storage }
    }

    func verifyCleanupAcknowledgedState() throws {
        guard let value = try binding(), value.pending == nil,
              value.fingerprint == (try AppRecordDataset.fingerprint()),
              !(value.retiring ?? []).isEmpty, !busy, title == NSLocalizedString("保存済み", comment: ""), !failing else { throw ToolBackupError.storage }
    }

    func verifyCommittedEditIsPending() async throws {
        let fingerprint = try await AppRecordBackground.fingerprint()
        guard requested, let value = try binding(), value.fingerprint != fingerprint else {
            throw ToolBackupError.storage
        }
    }

    func verifyCommittedEditWasSaved() async throws {
        let fingerprint = try await AppRecordBackground.fingerprint()
        guard let value = try binding(), value.pending == nil,
              value.fingerprint == fingerprint, title == NSLocalizedString("保存済み", comment: "") else {
            throw ToolBackupError.storage
        }
    }

    func verifyEditingPublicationFences() async throws {
        guard let value = try binding(), let remote = try await remoteHead(AppRecordHead.id(origin: value.origin, owner: value.owner)) else { throw ToolBackupError.invalid }
        let record = try await index(remote.1)
        let saved = try await ToolBackupTransfer.restore(record, client: client) { _, _ in }
        let before = try AppRecordDataset.pointer(), fingerprint = try AppRecordDataset.fingerprint()
        let lease = AppRecordEditingLease()
        lease.acquire()
        do {
            try await AppRecordDataset.activate(saved, origin: value.origin, expectedFingerprint: fingerprint, validateSession: { try $0() })
            throw ToolBackupError.storage
        } catch AppRecordEditingError.inProgress { }
        lease.release()
        // Opening an editor while validation/network work is suspended must
        // also be refused at the synchronous pointer publication boundary.
        do {
            try await AppRecordDataset.activate(saved, origin: value.origin, expectedFingerprint: fingerprint, validateSession: { publish in
                lease.acquire(); defer { lease.release() }; try publish()
            })
            throw ToolBackupError.storage
        } catch AppRecordEditingError.inProgress { }
        guard try AppRecordDataset.pointer() == before, try AppRecordDataset.fingerprint() == fingerprint else { throw ToolBackupError.storage }
    }
    func verifyMissingStagingRecovery() async throws {
        guard CommandLine.arguments.contains("--app-records-ui-fixture"), var value = try binding() else { throw ToolBackupError.invalid }
        let originalBinding = try ToolBackupFiles.read(bindingURL, maximum: 8192)
        let missing = "VeterinaryVisits/state.json"
        var probe = value
        probe.requiredManifests = Array(Set((value.requiredManifests ?? []) + [missing]))
        probe.requiredDatasetID = try AppRecordDataset.pointer()?.datasetID
        try AppRecordDataset.writeBackedUp(JSONEncoder().encode(probe), to: bindingURL)
        do { _ = try AppRecordDataset.fingerprint(); throw ToolBackupError.storage }
        catch ToolBackupError.invalid { }
        pause()
        try write(value) // An older in-flight value cannot erase the durable requirement.
        do { _ = try AppRecordDataset.fingerprint(); throw ToolBackupError.storage }
        catch ToolBackupError.invalid { }
        probe.requiredDatasetID = UUID() // Another dataset's inventory is irrelevant.
        try AppRecordDataset.writeBackedUp(JSONEncoder().encode(probe), to: bindingURL)
        _ = try AppRecordDataset.fingerprint()
        try AppRecordDataset.writeBackedUp(originalBinding, to: bindingURL)
        enabled = value.enabled
        let priorID = value.snapshotID
        value.pending = UUID(); value.pendingFingerprint = try AppRecordDataset.fingerprint()
        value.pendingBase = value.revision; value.pendingPrevious = value.snapshotID
        try write(value)
        // The production foreground loop retries a changed capture or an
        // abandoned batch. Exercise that finite protocol, then require a new
        // durable acknowledgement instead of an instantaneous UI label.
        var accepted: Binding?
        for _ in 0..<3 {
            await retry()
            let current = try binding()
            if current?.pending == nil, current?.snapshotID != priorID,
               current?.fingerprint == (try AppRecordDataset.fingerprint()) { accepted = current; break }
            guard title == NSLocalizedString("保存待ちの変更があります", comment: "") else { throw ToolBackupError.storage }
        }
        guard let accepted, let id = accepted.snapshotID else { throw ToolBackupError.storage }
        let uploaded = try JSONDecoder().decode(ToolBackupFiles.Saved.self, from: ToolBackupFiles.read(
            ToolBackupFiles.directory(id).appendingPathComponent("uploaded.json"), maximum: ToolBackupIndex.maximumReceiptBytes))
        guard uploaded.index.files.allSatisfy({ !FileManager.default.fileExists(atPath: ToolBackupFiles.directory(id).appendingPathComponent($0.path).path) }) else { throw ToolBackupError.storage }
    }
#endif
}

/// 11/24 (A1): what 自動保存 keeps, said the same way wherever it is named.
enum AutoSaveWording {
    static let contents = NSLocalizedString("この子のこととメモ", comment: "")
}

/// 11/24: when the 自動保存 screen's rows show, apart from the view.
enum AppRecordSettingsRules {
    /// D1: 「Plusを始めると、保存が始まります。」 only while saving is on and
    /// waits for Plus; never when the server already lets this account save
    /// without a Plus link (the pilot access), next to 「保存済み」.
    static func waitsForPlus(enabled: Bool, plusEnded: Bool, membership: ManagedPreservationMembership?,
                             hasPlusHere: Bool, entitlementChecking: Bool) -> Bool {
        guard let membership else { return false }
        return enabled && !plusEnded && !membership.linked && membership.canSave != true
            && !hasPlusHere && !entitlementChecking
    }

    /// B1: the way without Plus, only to someone without Plus who is not
    /// saving here. 11/24: and only once the Plus screen was closed without
    /// buying, small and below; before that the one way is Apple's button.
    static func offersProfileTransfer(hasPlusHere: Bool, enabled: Bool, plusDeclined: Bool) -> Bool {
        !hasPlusHere && !enabled && plusDeclined
    }

    /// 11/24: a Plus link that cannot go on by waiting or trying again; the
    /// screen says it as its state, with お問い合わせ as its one button.
    enum LinkStop: Equatable { case usedElsewhere, plusUnconfirmed }
    static func linkStop(_ failure: ManagedPreservationError?) -> LinkStop? {
        switch failure {
        case .membershipLinkConflict?: .usedElsewhere
        case .billingIdentityUnavailable?, .accessUnconfirmed?: .plusUnconfirmed
        default: nil
        }
    }

    /// 11/24: after the Apple sign-in (or a purchase from this screen) the
    /// screen goes on by itself: link this iPhone's Plus, start saving (which
    /// also brings back what this account saved), or open the Plus screen once.
    enum StartStep: Equatable { case wait, link, enable, offerPlus, stop }
    static func startStep(membership: ManagedPreservationMembership?, enabled: Bool, hasPlusHere: Bool,
                          plusChecking: Bool, offersPlus: Bool, plusOffered: Bool) -> StartStep {
        guard let membership else { return .wait }
        if !membership.linked, hasPlusHere { return .link }
        // Plus that ended still lets this account's saved copy come back (11/21).
        if membership.canSave || (membership.linked && !enabled) { return .enable }
        // Saving on with Plus ended: the screen's own 「Plusを再開する」 says it.
        if membership.linked { return .stop }
        if plusChecking { return .wait }
        return offersPlus && !plusOffered ? .offerPlus : .stop
    }

    /// 11/24: 自動保存 before saving is on: one state, one sentence, one button.
    enum OffAction: Equatable { case signIn, start, plus, contact, none }
    struct OffState: Equatable {
        let title: String
        let line: String?
        let action: OffAction
    }
    static let startLine = String(format: NSLocalizedString("%@を自動で保存して、新しいiPhoneに戻せます。", comment: ""), "\(AutoSaveWording.contents)")
    static func offState(signedIn: Bool, working: Bool, linkStop: LinkStop?, needsPlus: Bool) -> OffState {
        let off = NSLocalizedString("自動保存はオフです", comment: "")
        switch linkStop {
        case .usedElsewhere?: return OffState(title: NSLocalizedString("このPlusはほかの保存で使われています", comment: ""),
                                              line: NSLocalizedString("購入し直さずに、お問い合わせください。", comment: ""), action: .contact)
        case .plusUnconfirmed?: return OffState(title: NSLocalizedString("Plusを確かめられません", comment: ""),
                                                line: NSLocalizedString("購入し直さずに、お問い合わせください。", comment: ""), action: .contact)
        case nil: break
        }
        if working { return OffState(title: NSLocalizedString("保存を始めています…", comment: ""), line: nil, action: .none) }
        if !signedIn { return OffState(title: off, line: startLine, action: .signIn) }
        if needsPlus { return OffState(title: off, line: NSLocalizedString("保存にはPlusが必要です。", comment: ""), action: .plus) }
        return OffState(title: off, line: startLine, action: .start)
    }
}

#if DEBUG
/// 11/24 (autosave flow): the UI fixtures' `--autosave-state-<name>`, and
/// whether this iPhone has Plus there. The capture build sells nothing, so
/// the fixture stands in for the purchase store and the Plus sheet.
enum AutoSaveFixturePlus {
    static var state: String? {
        guard CommandLine.arguments.contains("--app-records-ui-fixture") else { return nil }
        return CommandLine.arguments.first { $0.hasPrefix("--autosave-state-") }
            .map { String($0.dropFirst("--autosave-state-".count)) }
    }
    /// nil: the live purchase store decides.
    static var plusHere: Bool? {
        switch state ?? "" {
        case "signed-out-plus", "link-conflict": true
        case "p01", "signed-out-no-plus", "linked-after-purchase": false
        default: nil
        }
    }
}
#endif

/// 自動保存: the one place for saving (10/31). Starting is one Apple sign-in
/// (11/24: the screen's one button); then the app goes on by itself:
/// restoring what this account saved, linking this iPhone's Plus and
/// starting to save, or opening the Plus screen when there is no Plus.
/// Ordinary tool editing never presents a separate upload operation.
@MainActor
struct AppRecordSettingsView: View {
    @StateObject private var authentication: ManagedPreservationCoordinator
    @ObservedObject private var persistence: AppRecordPersistence
    @ObservedObject private var purchases = PlusPurchaseStore.productionShared
    @StateObject private var exporter = RecordExportController()
    @Environment(\.scenePhase) private var scenePhase
    /// The person started (Apple sign-in, 「保存を始める」, or Plus bought or
    /// restored here): the screen goes on until saving is on or it stops.
    @State private var starting = false
    /// 11/24: the Plus screen opened by itself once for this start; closing
    /// it does not bring it back by itself.
    @State private var plusOffered = false
    /// 11/24: the Plus screen was closed without buying (the way without Plus shows then).
    @State private var plusDeclined = false
    @State private var confirmsLocal = false
    @State private var confirmsPause = false
    @State private var confirmsRemote = false
    @State private var showsPlusOffer = false
    /// 11/23: saving was started on this iPhone once (its settings are kept
    /// after stopping), read when the screen opens and when saving turns on or off.
    @State private var startedHere = false
    /// The record choice that was confirmed, so only that button says so (11/6).
    @State private var running: String?
    /// 11/24 (F2): the gear's mark after Plus ended goes once this screen was opened.
    @AppStorage(AppRecordPersistence.planEndSeenKey) private var planEndSeen = false
    /// Opened from 「自動保存も始めますか？」→「保存を始める」 right after buying
    /// Plus: that tap was the start, so saving starts here without another (11/7).
    private let startsOnOpen: Bool
    /// 設定's one row for moving to a new iPhone also holds the profile file,
    /// the way without Plus (11/7: it was a second row in 設定).
    private let profileTransfer: (actions: CatProfilesViewActions, hasProfiles: Bool)?
#if DEBUG || INTERNAL_PRESENTATION
    @AppStorage(ManagedPreservationView.QuotaTrial.key)
    private var quotaTrial: ManagedPreservationView.QuotaTrial = .real
#endif
    init(configuration: ManagedPreservationConfiguration = .current, client: ManagedPreservationClient? = nil,
         persistence: AppRecordPersistence = .shared, startsOnOpen: Bool = false,
         profileTransfer: (actions: CatProfilesViewActions, hasProfiles: Bool)? = nil) {
        _authentication = StateObject(wrappedValue: ManagedPreservationCoordinator(configuration: configuration, client: client, purpose: .account))
        self.persistence = persistence
        self.startsOnOpen = startsOnOpen
        self.profileTransfer = profileTransfer
    }

    private var displayedQuota: ManagedPreservationUsage.ProductQuota? {
#if DEBUG || INTERNAL_PRESENTATION
        ManagedPreservationView.shownQuota(authentication.usage?.productQuota, trial: quotaTrial)
#else
        ManagedPreservationView.shownQuota(authentication.usage?.productQuota)
#endif
    }

#if DEBUG
    /// 11/24 (autosave flow): the UI fixtures' Plus; a purchase there gives it.
    @State private var fixturePlusHere: Bool? = AutoSaveFixturePlus.plusHere
#endif
    private var hasPlusHere: Bool {
#if DEBUG
        if let fixturePlusHere { return fixturePlusHere }
#endif
        return purchases.entitlementState.permitsPersonalPlus
    }
    private var offerModel: MembershipOfferModel {
#if DEBUG
        if fixturePlusHere != nil { return .preview(purchaseResult: .completed) }
#endif
        return .live()
    }
    /// 11/23: 「保存したものを書き出す」 and 「自動保存のアカウント」 are for
    /// someone who started saving (here, or with this account's Plus) or
    /// whose Plus ended with records kept; before that they open nothing.
    /// 11/24: settings this build cannot use (P01) are not a start here.
    private var hasSavedSomething: Bool {
        persistence.enabled || startedHere || plusEnded || authentication.membership?.linked == true
            || (authentication.usage?.productQuota?.usage?.records.saved ?? 0) > 0
    }
    /// Buying is offered only where it can happen; a member is never asked,
    /// and nothing is offered while launch is still checking (11/5).
    private var offersPlus: Bool {
#if DEBUG
        if fixturePlusHere != nil { return !hasPlusHere }
#endif
        return PlusOfferAvailability.isConfigured && !hasPlusHere && purchases.entitlementState != .checking
    }
    private var plusEnded: Bool {
        guard let membership = authentication.membership else { return false }
        return membership.linked && !membership.canSave
    }
    private var linkStop: AppRecordSettingsRules.LinkStop? {
        AppRecordSettingsRules.linkStop(authentication.linkFailure)
    }
    /// Signed in without Plus here, and this account cannot save or restore without it.
    private var needsPlus: Bool {
        guard let membership = authentication.membership else { return false }
        return !hasPlusHere && !membership.canSave && !membership.linked
    }
    /// Between the person's start and saving being on (the sign-in, the
    /// Plus check, the link): one 「保存を始めています…」.
    private var working: Bool {
        (starting || persistence.busy) && !persistence.enabled && (authentication.isSignedIn || authentication.isBusy)
    }
    private var supportURL: URL? {
#if DEBUG
        // The capture build has no public links; the fixture stands in for one.
        if AutoSaveFixturePlus.state != nil {
            return AppPublicLinksConfiguration.current.supportURL ?? URL(string: "https://nekonomado.com/support/")
        }
#endif
        return AppPublicLinksConfiguration.current.supportURL
    }
    /// Saving is on and waits only for Plus. 11/24 (D1): never while the
    /// server already lets this account save without a Plus link.
    private var waitsForPlus: Bool {
        AppRecordSettingsRules.waitsForPlus(enabled: persistence.enabled, plusEnded: plusEnded,
                                            membership: authentication.membership, hasPlusHere: hasPlusHere,
                                            entitlementChecking: purchases.entitlementState == .checking)
    }

    var body: some View {
        List {
            // While exporting, the rest of the screen waits; only stopping is offered.
            if authentication.exportAuthenticationNeeded {
                PreservationExportSignInSection(coordinator: authentication, exporter: exporter)
            } else if exporter.preparing {
                PreservationExportProgressSection(coordinator: authentication) {
                    exporter.cancelPreparation(); authentication.cancelExportReauthentication()
                }
            } else {
                settingsSections
            }
        }
        .navigationTitle("自動保存")
        // 11/12 (review 22): a page inside 設定, titled like its neighbours,
        // so the title no longer sits on the first card.
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $exporter.payload) { payload in
            RecordExportActivity(payload: payload) { exporter.finishSharing(payload, failed: $0) }
                .onDisappear { exporter.finishSharing(payload) }
        }
        .sheet(isPresented: $showsPlusOffer, onDismiss: {
            // Closed without Plus (× or a swipe): the way without Plus shows below.
            plusDeclined = !starting
            NotificationCenter.default.post(name: .membershipAccessRefreshRequested, object: nil)
            authentication.checkMembership()
        }) {
            MembershipOfferSheet(model: offerModel, context: .preservation) { result in
                // 11/24 (P2): bought or restored here, saving starts without
                // another tap: the membership read after closing goes on.
                if result == .completed { authentication.clearLinkFailure(); starting = true }
#if DEBUG
                if result == .completed, fixturePlusHere != nil { fixturePlusHere = true }
#endif
                showsPlusOffer = false
            }
        }
        .onChange(of: hasPlusHere) { _, _ in linkPlusIfStarting() }
        .onChange(of: purchases.entitlementState == .checking) { _, _ in linkPlusIfStarting() }
        .onChange(of: persistence.enabled, initial: true) { _, _ in startedHere = persistence.hasStartedHere() }
        .task {
            authentication.start(observingOnly: true)
            // The same start as the 「保存を始める」 button; signed out, it goes on after sign-in.
            if startsOnOpen, !persistence.enabled { start() }
        }
        .onDisappear {
            AppIdleTimer.setPreventSleep(false, for: "preservation-export")
            exporter.cancelPreparation(); authentication.stop()
        }
        // This screen's sign-in reads membership only; the quota is one more read.
        .onChange(of: authentication.isSignedIn, initial: true) { _, signedIn in
            guard signedIn else {
                if !authentication.exportAuthenticationNeeded { exporter.invalidate() }
                return
            }
            // Signing in again to continue an export must not start other reads.
            guard !exporter.preparing else { return }
            linkPlusIfStarting()
        }
        .onChange(of: persistence.title) { _, _ in
            guard persistence.isSaved, !exporter.preparing else { return }
            authentication.refreshUsage()
        }
        .onChange(of: authentication.membership?.linked) { _, _ in linkPlusIfStarting() }
        .onChange(of: authentication.isBusy) { _, busy in if !busy { linkPlusIfStarting() } }
        .onChange(of: authentication.membership?.canSave) { previous, canSave in
            linkPlusIfStarting()
            if canSave == true, persistence.enabled, previous == false || persistence.planEnded {
                Task { await persistence.retry() }
            }
        }
        .onChange(of: plusEnded) { _, ended in persistence.notePlanEnded(ended) }
        // 11/24 (F2): written once when the stop is seen here, never while scrolling.
        .onChange(of: persistence.planEnded, initial: true) { _, ended in
            if ended && !planEndSeen { planEndSeen = true }
        }
        .onChange(of: exporter.preparing) { _, preparing in
            AppIdleTimer.setPreventSleep(preparing && scenePhase == .active, for: "preservation-export")
            if !preparing { authentication.cancelExportReauthentication() }
        }
        .onChange(of: scenePhase) { _, phase in
            AppIdleTimer.setPreventSleep(phase == .active && exporter.preparing, for: "preservation-export")
            if phase == .background { exporter.cancelPreparation(); authentication.cancelExportReauthentication() }
            if phase == .active { exporter.retryCleanup() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)
            .receive(on: DispatchQueue.main)) { _ in exporter.invalidate() }
        .confirmationDialog("このiPhoneの記録で保存を続けますか？", isPresented: $confirmsLocal, titleVisibility: .visible) {
            // 11/21: the other saved copy is deleted from the save server; say so and mark it red.
            Button("このiPhoneの記録を使う", role: .destructive) {
                running = "このiPhoneの記録を使う"
                Task { await SharingPersonAction.run { await persistence.resolveConflict(useRemote: false) } }
            }
        } message: { Text("ほかのiPhoneで保存した記録は削除され、元に戻せません。") }
        .confirmationDialog("ほかのiPhoneで保存した記録に切り替えますか？", isPresented: $confirmsRemote, titleVisibility: .visible) {
            // 11/7: this iPhone's records are replaced; say so and mark it red.
            Button("ほかのiPhoneの記録を使う", role: .destructive) {
                running = "ほかのiPhoneの記録を使う"
                Task { await SharingPersonAction.run { await persistence.resolveConflict(useRemote: true) } }
            }
        } message: { Text("このiPhoneのいまの記録は、ほかのiPhoneで保存した記録に置き換わります。このiPhoneの記録は元に戻せません。") }
        .onChange(of: persistence.busy) { _, busy in if !busy { running = nil } }
    }

    /// One status, one action. How it works is in the privacy policy, not on this screen.
    ///
    /// 11/8 (349): the screen reads top to bottom as
    ///   1. 状態 — the status, one sentence, and the one thing to do now
    ///      (start, retry, choose which records, or Plus);
    ///   2. 保存されているもの — space used, records, and taking them out;
    ///   3. 自動保存のアカウント;
    ///   4. the way without Plus (cat profiles only);
    ///   5. stopping on this iPhone, last.
    /// Before, start / stop / export / account were mixed in one box and the
    /// stop row sat far from the status it changes.
    @ViewBuilder private var settingsSections: some View {
        // 11/24 (D4): while the account is being deleted, only that is said.
        if authentication.accountDeletionState == nil {
        Section {
            // Plus ending outranks any retry message: nothing new is saved until it comes back.
            if plusEnded && hasPlusHere {
                // This iPhone has Plus; the saving side has not caught up yet (11/5).
                // A member is not told to restore a purchase: the same check, named
                // for what it does here (11/7).
                Label("Plusを確認しています", systemImage: "arrow.clockwise.icloud")
                    .accessibilityIdentifier("app-record-save-status")
                Button { authentication.restoreMembership() } label: {
                    WorkingLabel(title: NSLocalizedString("Plusをもう一度確かめる", comment: ""), workingTitle: NSLocalizedString("確認しています…", comment: ""), working: authentication.membershipRestoring)
                }
                    .disabled(authentication.membershipRestoring)
                    .accessibilityIdentifier("app-record-membership-restore")
            } else if plusEnded {
                Label(persistence.title == NSLocalizedString("復元しました", comment: "") ? NSLocalizedString("復元しました", comment: "") : NSLocalizedString("止まっています", comment: ""), systemImage: "icloud.slash")
                    .accessibilityIdentifier("app-record-save-status")
                // 11/24 (B5): the date is not read on this screen (its reads
                // never renew the sign-in); アカウント shows it on request.
                Text("Plusが終わったため、新しい保存は止まっています。保存したものは12か月のあいだ書き出せます。")
                if offersPlus { plusOfferButton }
            } else if !persistence.enabled {
                offSection
            } else {
                Label(persistence.shownTitle, systemImage: statusSymbol)
                    .accessibilityIdentifier("app-record-save-status")
                if let detail = persistence.shownDetail { Text(detail).font(.footnote) }
                // The one thing to do now sits with the status it changes.
                if authentication.isSignedIn {
                    savingActions
                    // 11/24 (F1): the way to Plus is this box's main button, not a box of its own.
                    if waitsForPlus {
                        Text("Plusを始めると、保存が始まります。")
                        if offersPlus { plusOfferButton }
                    }
                }
            }
        } footer: {
            // 11/24: the one line the start's consent needs, under Apple's button.
            if !persistence.enabled, !authentication.isSignedIn, !working, linkStop == nil,
               authentication.preparedSignIn != nil {
                Text("Plusは、このApple Accountの保存に使います。")
            }
        }
        }
        // The state already says why a link stopped; no second line in red.
        if let error = authentication.errorMessage, linkStop == nil { Section { Text(error).foregroundStyle(.red) } }
        if authentication.accountDeletionState != nil {
            Section { Text("アカウントを消しているため、使えません。") }
        } else if !authentication.isSignedIn, persistence.enabled {
            if authentication.preparedSignIn != nil {
                // 11/24 (D2): saving was on and the sign-in ended: only signing in again.
                Section { appleButton } header: { Text("もう一度サインイン") }
            } else {
                Section { signInPreparation }
            }
        }
        // What is kept: how much, and taking it out. Shown while signed in,
        // also after stopping here (the saved records stay). 11/23: only to
        // someone who started saving or has something saved.
        if authentication.isSignedIn && authentication.accountDeletionState == nil && hasSavedSomething {
            Section {
                // Space and records only while saving here (off: not read, by design).
                if persistence.enabled, let quota = displayedQuota { ProductQuotaSummary(quota: quota) }
                Button("保存したものを書き出す") { authentication.exportAllCopies(using: exporter) }
                    .disabled(!authentication.canExportAllCopies || exporter.payload != nil)
                    .accessibilityIdentifier("app-record-export")
                if PreservationExportFailureText.isShown(exporter) { PreservationExportFailureText(exporter: exporter) }
            } header: { Text("保存されているもの") }
        }
        if (authentication.isSignedIn && hasSavedSomething) || authentication.accountDeletionState != nil {
            // Deleting is under 設定 → 「アカウントとデータを消す」 (11/7).
            Section {
                NavigationLink(NSLocalizedString("自動保存のアカウント", comment: "")) { ManagedPreservationView() }
                    .accessibilityIdentifier("app-record-account")
            }
        }
        // 11/24: the way without Plus, small and below, only after the Plus
        // screen was closed without buying.
        if let profileTransfer, authentication.accountDeletionState == nil,
           AppRecordSettingsRules.offersProfileTransfer(hasPlusHere: hasPlusHere, enabled: persistence.enabled,
                                                        plusDeclined: plusDeclined) {
            Section {
                NavigationLink {
                    CatProfileTransferView(actions: profileTransfer.actions, hasProfiles: profileTransfer.hasProfiles)
                } label: {
                    Label("Plusなしで猫の名前と日付だけ移す", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline)
                }
                .accessibilityIdentifier("app-record-cat-profile-transfer")
            }
        }
        // Stopping on this iPhone, last and quiet: the saved records stay.
        if persistence.enabled, authentication.isSignedIn, authentication.accountDeletionState == nil {
            Section {
                Button("このiPhoneで自動保存をやめる") { confirmsPause = true }
                    .accessibilityIdentifier("app-record-pause")
                    .confirmationDialog("このiPhoneで自動保存をやめますか？", isPresented: $confirmsPause,
                                        titleVisibility: .visible) {
                        Button("自動保存をやめる", role: .destructive) { persistence.pause() }
                    } message: { Text("保存した記録と、このiPhoneの記録は残ります。新しい変更は保存されなくなります。") }
            }
        }
    }

    /// 11/24: off — one state, one sentence, one button (Apple's sign-in,
    /// start, Plus, or お問い合わせ). How it works is in the policy.
    @ViewBuilder private var offSection: some View {
        if authentication.isSignedIn, authentication.membership == nil, !authentication.membershipLoading,
           !authentication.isBusy, let message = authentication.membershipMessage {
            // 11/24 (D3): the Plus check failed; say so instead of a start that could do nothing.
            Label("自動保存はオフです", systemImage: "icloud.slash")
                .accessibilityIdentifier("app-record-save-status")
            Text(message).font(.footnote)
            Button("もう一度試す") { authentication.checkMembership() }
                .accessibilityIdentifier("app-record-membership-retry")
        } else {
            let state = AppRecordSettingsRules.offState(signedIn: authentication.isSignedIn, working: working,
                                                        linkStop: linkStop, needsPlus: needsPlus)
            Label(state.title, systemImage: state.action == .none ? "icloud" : "icloud.slash")
                .accessibilityIdentifier("app-record-save-status")
            if let line = state.line { Text(line) }
            switch state.action {
            case .signIn:
                if authentication.preparedSignIn != nil { appleButton } else { signInPreparation }
            case .start:
                if authentication.membership == nil
                    || (authentication.membership?.canSave != true && purchases.entitlementState == .checking) {
                    // 11/24 (D3): not while Plus is still being checked.
                    mainButton(NSLocalizedString("確認しています…", comment: "")) { }
                        .disabled(true)
                        .accessibilityIdentifier("app-record-membership-checking")
                } else {
                    // 11/12 (review 22): the one thing to do here, as the main button.
                    mainButton(NSLocalizedString("保存を始める", comment: "")) { start() }
                        .disabled(persistence.busy || authentication.isBusy)
                        .accessibilityIdentifier("app-record-enable")
                }
            case .plus:
                if offersPlus { plusOfferButton }
            case .contact:
                // 11/24: the contact page itself, from here (not 設定's row).
                if let supportURL {
                    Link(destination: supportURL) {
                        Text("お問い合わせ").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("app-record-contact")
                }
            case .none:
                ProgressView().frame(maxWidth: .infinity)
                    .accessibilityIdentifier("app-record-starting")
            }
        }
    }

    private func mainButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
            .buttonStyle(.borderedProminent)
    }

    /// Signed out and Apple's button not ready yet: preparing, or one retry.
    @ViewBuilder private var signInPreparation: some View {
        if authentication.isBusy { ProgressView("準備しています…") }
        else {
            // Explicit verification may renew access; opening the
            // screen or receiving a read error must not do so.
            Button("もう一度試す") { authentication.start() }
                .disabled(persistence.busy)
                .accessibilityIdentifier("app-record-check-session")
        }
    }

    @ViewBuilder private var appleButton: some View {
        if let challenge = authentication.preparedSignIn {
            SignInWithAppleButton(.continue) { request in
                request.requestedScopes = [.email]; request.nonce = challenge.nonce; request.state = challenge.state
            } onCompletion: { result in
                if case .success = result { starting = true; plusOffered = false; plusDeclined = false }
                authentication.completeSignIn(result)
            }
            .id(challenge.state)
            .disabled(authentication.isBusy)
            .frame(height: 48).accessibilityIdentifier("app-record-signin")
        }
    }

    /// On: which records to keep when two iPhones saved, or one retry for a
    /// failure the person is looking at. Saving retries by itself otherwise.
    @ViewBuilder private var savingActions: some View {
        if persistence.conflict {
            Text("ほかのiPhoneでも保存しています。どちらの記録を使うか選んでください。")
            Button { confirmsLocal = true } label: {
                WorkingLabel(title: NSLocalizedString("このiPhoneの記録を使う", comment: ""), workingTitle: NSLocalizedString("切り替えています…", comment: ""),
                             working: running == "このiPhoneの記録を使う")
            }
            .disabled(persistence.busy)
            Button { confirmsRemote = true } label: {
                WorkingLabel(title: NSLocalizedString("ほかのiPhoneの記録を使う", comment: ""), workingTitle: NSLocalizedString("切り替えています…", comment: ""),
                             working: running == "ほかのiPhoneの記録を使う")
            }
            .disabled(persistence.busy)
        }
        if persistence.needsAttention && !persistence.conflict && !plusEnded {
            Button("もう一度試す") { Task { await SharingPersonAction.run { await persistence.retry() } } }
                .disabled(persistence.busy)
                .accessibilityIdentifier("app-record-retry")
        }
    }

    private var statusSymbol: String {
        guard persistence.enabled else { return "icloud.slash" }
        if persistence.needsAttention { return "exclamationmark.icloud" }
        if persistence.showsIntakePaused { return "icloud.slash" }
        // The check only once everything is in; while saving or after an interruption, a plain cloud.
        return persistence.title == NSLocalizedString("保存済み", comment: "") ? "checkmark.icloud" : "icloud"
    }

    /// 11/24 (F1): the screen's one Plus button, as its main button.
    private var plusOfferButton: some View {
        mainButton(plusEnded ? NSLocalizedString("Plusを再開する", comment: "") : NSLocalizedString("Plusを始める", comment: "")) { showsPlusOffer = true }
            .accessibilityIdentifier("plus-offer-entry-preservation")
    }

    /// 「保存を始める」: a new try, also after a link that stopped for a moment.
    private func start() {
        authentication.clearLinkFailure()
        starting = true
        linkPlusIfStarting()
    }

    /// Goes on from the person's start until saving is on: links this
    /// iPhone's Plus (the consent is the line under Apple's button), starts
    /// saving, or opens the Plus screen once when there is no Plus. A link
    /// that stopped ends the start; it is never tried again by itself (P3).
    private func linkPlusIfStarting() {
        guard starting, authentication.isSignedIn, !authentication.isBusy else { return }
        guard authentication.linkFailure == nil else { starting = false; return }
        switch AppRecordSettingsRules.startStep(membership: authentication.membership, enabled: persistence.enabled,
                                                hasPlusHere: hasPlusHere,
                                                plusChecking: purchases.entitlementState == .checking,
                                                offersPlus: offersPlus, plusOffered: plusOffered) {
        case .wait: return
        case .link: authentication.connectMembership(consent: true)
        case .enable:
            starting = false
            // 1115v-4: after the person's start (or the Plus they just bought).
            Task { await SharingPersonAction.run { await persistence.enable() } }
        case .offerPlus:
            // 11/24: signed in without Plus: the Plus screen opens by itself, once.
            starting = false; plusOffered = true; showsPlusOffer = true
        case .stop:
            starting = false
        }
    }
}

@MainActor
struct AppRecordProductionRoot: View {
    @ObservedObject private var persistence = AppRecordPersistence.shared
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ProductionAppRootView().id(persistence.datasetGeneration)
            .onAppear { persistence.setActive(scenePhase == .active) }
            .onChange(of: scenePhase) { _, value in persistence.setActive(value == .active) }
            .onDisappear { persistence.setActive(false) }
            .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)
                .receive(on: DispatchQueue.main)) { _ in
                    Task { await persistence.appleCredentialRevoked() }
                }
    }
}

enum AppRecordCapture {
    /// A staged, not yet acknowledged photo of a prepared snapshot that the
    /// server's JPEG rule refuses. Sent photos are already accepted.
    static func holdsRefusedPhoto(_ saved: ToolBackupFiles.Saved) -> Bool {
        let folder = ToolBackupFiles.directory(saved.id)
        return saved.index.files.contains { file in
            guard file.path.hasSuffix(".jpg"), file.sourceSnapshotID == nil || file.sourceSnapshotID == saved.id else { return false }
            let url = folder.appendingPathComponent(file.path)
            guard FileManager.default.fileExists(atPath: url.path),
                  let bytes = try? ToolBackupFiles.read(url, maximum: 20 * 1024 * 1024) else { return false }
            return !PreservationJPEGEnvelope.accepts(bytes)
        }
    }
    static func prepare(owner: String, origin: String, previous: ToolBackupIndex?, indexVersion: Int = 3) async throws -> ToolBackupFiles.Saved {
        try await AppRecordBackground.run {
            try await prepareInBackground(owner: owner, origin: origin, previous: previous, indexVersion: indexVersion)
        }
    }
    private static func prepareInBackground(owner: String, origin: String, previous: ToolBackupIndex?, indexVersion: Int) async throws -> ToolBackupFiles.Saved {
        precondition(!Thread.isMainThread)
        try Task.checkCancellation()
        try AppRecordEditingLease.requireIdle()
        guard indexVersion >= (previous?.version ?? 3) else { throw ManagedPreservationError.servicePaused }
        try AppRecordEditingLease.whileIdle {
            try AppRecordDataset.requireScope(owner: owner, origin: origin)
        }
        let source = AppRecordDataset.control.appendingPathComponent("preparing/" + UUID().uuidString, isDirectory: true)
        try ToolBackupFiles.protect(source)
        defer { try? FileManager.default.removeItem(at: source) }
        let previouslyStoredPhotos = Set(previous?.files.filter { $0.path.hasSuffix(".jpg") }.map(\.path) ?? [])
        // 11/21: a record or photo that cannot be read no longer stops every
        // later save. It is left out only when no saved copy has it (so no
        // saved data can be retired with it), the rest is saved, the screen
        // says so, and the next pass tries it again.
        let previouslyStoredTools = Set(previous?.files.compactMap { $0.path.split(separator: "/").first.map(String.init) } ?? [])
        var skipped: [String] = []
        var preparedAny = false
        for (tool, manifest) in ToolBackupIndex.automaticSaveManifests {
          do {
            let record: (URL, Data)? = try AppRecordEditingLease.whileIdle {
                try Task.checkCancellation()
                let live = tool == "CatIdentity" ? AppRecordDataset.identityURL() : AppRecordDataset.directory(tool).appendingPathComponent(manifest)
                guard let live else { throw ToolBackupError.invalid }
                guard FileManager.default.fileExists(atPath: live.path) else {
                    try AppRecordDataset.requireMissingManifestIsEmpty(tool, at: live)
                    return nil
                }
                return (live, try AppRecordJSON.read(live))
            }
            guard let (live, originalBytes) = record else { continue }
            var bytes = originalBytes
            if tool == "CatIdentity" {
                let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
                var state = try decoder.decode(CatHouseholdIdentityState.self, from: bytes)
                guard (1...CatHouseholdIdentityState.currentSchemaVersion).contains(state.schemaVersion) else { throw ToolBackupError.invalid }
                // PhotoKit identifiers are local links, not portable identities.
                // 11/20: the decisions travel by iCloud Photos identity instead.
                let portable = try await AppRecordPhotoLinks.portable(state)
                for i in state.profiles.indices { state.profiles[i].keyPhotoLocalIdentifier = nil; state.profiles[i].photoAlbumLink = nil }
                state.memberships = []; state.globalExcludedAssets = []
                state.legacyUnscoped?.sourceAlbumIdentifier = nil
                state.legacyUnscoped?.lastKnownSourceAssetIdentifiers = nil
                state.legacyUnscoped?.legacyExcludedAssetIdentifiers = []
                state.portablePhotoLinks = portable
                state = state.normalized()
                let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
                bytes = try encoder.encode(state)
                // One record file holds at most 8 MB. Never cut decisions to fit.
                guard bytes.count <= AppRecordPhotoLinks.maximumIdentityBytes else { throw ToolBackupError.capacity }
            } else if tool == "PhotoMemoryNotes" {
                var state = try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: bytes)
                guard (2...4).contains(state.schemaVersion) else { throw ToolBackupError.invalid }
                var portable: [String: PhotoMemoryNote] = [:]
                let cloudIDs = await AppRecordPhotoIdentity.cloud(state.notes.filter { !$0.key.hasPrefix("saved:") && $0.value.photoCloudIdentifier == nil }.map(\.key))
                for (identifier, input) in state.notes {
                    var note = input
                    if note.photoCloudIdentifier == nil { note.photoCloudIdentifier = cloudIDs[identifier] }
                    let id = note.id
                    let name = id.uuidString + ".jpg"
                    if indexVersion == 4, previouslyStoredPhotos.contains(tool + "/" + name) {
                        // A missing local cache cannot authorize replacing the
                        // immutable saved copy with a newly edited PhotoKit asset.
                        note.photoFile = name; portable["saved:" + id.uuidString] = note; continue
                    }
                    let cache = live.deletingLastPathComponent().appendingPathComponent(name)
                    if !FileManager.default.fileExists(atPath: cache.path), !identifier.hasPrefix("saved:") {
                        do {
                            let photo = try await PhotoLibraryJPEGExporter().export(localIdentifier: identifier)
                            try AppRecordEditingLease.whileIdle {
                                try Task.checkCancellation()
                                guard try AppRecordJSON.read(live) == originalBytes else { throw ToolBackupError.changed }
                                try AppRecordDataset.writeBackedUp(photo.jpeg, to: cache)
                            }
                        } catch is MemoryPhotoJPEGExportError { /* Text survives an unavailable original. */ }
                    }
                    if FileManager.default.fileExists(atPath: cache.path) { note.photoFile = name }
                    portable["saved:" + id.uuidString] = note
                }
                state.notes = portable
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                bytes = try encoder.encode(state)
            } else if tool == "CatCare" {
                bytes = try CatCareDecoding.personalBackup(bytes)
            } else if tool == "CareHandoff" {
                bytes = try CareHandoffPlan.personalBackup(bytes)
            } else if tool == "VeterinaryVisits" {
                bytes = try VeterinaryVisitStore.personalBackup(bytes)
            } else if tool == "ShowcasePhotos" {
                let object = try JSONSerialization.jsonObject(with: bytes)
                var state = object as? [String: Any] ?? ["entries": object, "scopes": [:]]
                guard var entries = state["entries"] as? [[String: Any]] else { throw ToolBackupError.invalid }
                // 11/23: a photo deleted in the Photos app does not travel to
                // the next iPhone. Only with full access is a missing photo
                // known to be deleted (limited access hides some); copies
                // restored from another iPhone have no photo here and stay.
                if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized {
                    let linked = entries.compactMap { entry -> String? in
                        guard entry["isRestoredCopy"] as? Bool != true else { return nil }
                        return entry["photoIdentifier"] as? String
                    }
                    var present = Set<String>()
                    if !linked.isEmpty {
                        PHAsset.fetchAssets(withLocalIdentifiers: linked, options: nil)
                            .enumerateObjects { asset, _, _ in present.insert(asset.localIdentifier) }
                    }
                    entries.removeAll { entry in
                        guard entry["isRestoredCopy"] as? Bool != true,
                              let id = entry["photoIdentifier"] as? String else { return false }
                        return !present.contains(id)
                    }
                }
                for i in entries.indices { entries[i]["isRestoredCopy"] = true }
                state["entries"] = entries
                bytes = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
            }
            var brokenPhotos = Set<String>()
            for name in try ToolBackupFiles.manifestPhotoNames(tool: tool, data: bytes) {
                try ToolBackupIndex.validatePath(tool + "/" + name)
                if indexVersion == 4, previouslyStoredPhotos.contains(tool + "/" + name) { continue }
                let photo: Data
                do {
                    photo = try AppRecordEditingLease.whileIdle {
                        try Task.checkCancellation()
                        return try ToolBackupFiles.read(ToolBackupFiles.sourcePhotoURL(tool: tool, directory: live.deletingLastPathComponent(), name: name), maximum: 20 * 1024 * 1024)
                    }
                } catch let failure where isBrokenItem(failure) && !previouslyStoredPhotos.contains(tool + "/" + name) {
                    brokenPhotos.insert(name); continue
                }
                // The server's JPEG rule: a photo that cannot be sent even as
                // a plain copy is left out the same way (capture would stop).
                if !previouslyStoredPhotos.contains(tool + "/" + name),
                   !PreservationJPEGEnvelope.accepts(photo), PreservationJPEGEnvelope.conforming(photo) == nil {
                    brokenPhotos.insert(name); continue
                }
                try ToolBackupFiles.write(photo, to: source.appendingPathComponent(tool + "/" + name))
            }
            if !brokenPhotos.isEmpty {
                // Only the saved copy loses the reference; the record on this
                // iPhone keeps naming the photo and is read again next time.
                bytes = try droppingPhotos(brokenPhotos, from: bytes)
                guard try ToolBackupFiles.manifestPhotoNames(tool: tool, data: bytes).isDisjoint(with: brokenPhotos) else { throw ToolBackupError.invalid }
            }
            let destination = source.appendingPathComponent(tool + "/" + manifest)
            try ToolBackupFiles.protect(destination.deletingLastPathComponent())
            if indexVersion == 4 && ["PhotoMemoryNotes", "VeterinaryVisits", "CatCare"].contains(tool) {
                try AppRecordJSON.write(bytes, to: destination, options: [.atomic, .completeFileProtection])
            } else { try ToolBackupFiles.write(bytes, to: destination) }
            skipped += brokenPhotos.sorted().map { tool + "/" + $0 }
            preparedAny = true
          } catch let failure where isBrokenItem(failure) && !previouslyStoredTools.contains(tool) {
            // Never in a saved copy: leave the whole record out of this one.
            try? FileManager.default.removeItem(at: source.appendingPathComponent(tool, isDirectory: true))
            guard !FileManager.default.fileExists(atPath: source.appendingPathComponent(tool, isDirectory: true).path) else { throw failure }
            skipped.append(tool)
          }
        }
        if !preparedAny && previous?.containsFamilyNotebook == true {
            // Older snapshots can contain only a shared notebook. Publish an
            // empty manifest so its previous head can retire through the same CAS.
            let destination = source.appendingPathComponent("FamilyNotebook/state.json")
            try ToolBackupFiles.protect(destination.deletingLastPathComponent())
            try ToolBackupFiles.write(FamilyNotebookBackup.encode(.init(copies: [])), to: destination)
        }
        let reusable = previous?.files.map { file -> ToolBackupIndex.File in
            var value = file; value.sourceSnapshotID = file.sourceSnapshotID ?? previous!.snapshotID; return value
        } ?? []
        try Task.checkCancellation()
        try AppRecordEditingLease.requireIdle()
        var saved = try ToolBackupFiles.capture(owner: owner, source: source, reusablePhotos: reusable, indexVersion: indexVersion,
                                               previousIndex: previous, consumePreparedPhotos: true)
        if let previous, indexVersion == 3 {
            var index = saved.index; index.previousIndexID = previous.snapshotID
            saved = ToolBackupFiles.Saved(owner: saved.owner, index: index)
            try ToolBackupFiles.write(JSONEncoder().encode(index), to: ToolBackupFiles.directory(saved.id).appendingPathComponent("index-wire.json"))
        }
        try await ToolBackupValidation.validate(saved.index, at: ToolBackupFiles.directory(saved.id), authenticatedPhotos: reusable)
        saved.filteredFamilyNotebook = true
        saved.skipped = skipped.isEmpty ? nil : skipped.sorted()
        try ToolBackupFiles.write(JSONEncoder().encode(saved), to: ToolBackupFiles.directory(saved.id).appendingPathComponent("pending.json"))
        return saved
    }
    /// A failure that waiting does not change: the item itself is unreadable.
    /// Cancellation, editing, a change under the capture, locked files, a
    /// full disk and anything from the network are not; they stop the pass.
    static func isBrokenItem(_ failure: Error) -> Bool {
        if failure is CancellationError || failure is AppRecordEditingError || failure is URLError
            || failure is ManagedPreservationError { return false }
        if let tool = failure as? ToolBackupError { return [.invalid, .capacity].contains(tool) }
        let ns = failure as NSError
        if ns.domain == NSCocoaErrorDomain {
            return [NSFileReadNoSuchFileError, NSFileNoSuchFileError, NSFileReadCorruptFileError,
                    NSFileReadInapplicableStringEncodingError, NSPropertyListReadCorruptError].contains(ns.code)
                || failure is DecodingError
        }
        if ns.domain == NSPOSIXErrorDomain { return ns.code == Int(ENOENT) }
        return failure is DecodingError
    }
    /// The saved copy of a record without the named photos. An object that is
    /// only a photo reference (a "fileName" or "imageFileName" holding one of
    /// them, e.g. a cat's face photo or a kept photo) and a detached photo go
    /// as a whole; any other field naming one becomes null. Nothing else changes.
    static func droppingPhotos(_ names: Set<String>, from bytes: Data) throws -> Data {
        func holds(_ value: Any) -> Bool {
            if let text = value as? String { return names.contains(text) }
            if let object = value as? [String: Any] { return object.values.contains(where: holds) }
            if let array = value as? [Any] { return array.contains(where: holds) }
            return false
        }
        /// Nil: the value goes (left out of an array, null in an object).
        func strip(_ value: Any, key: String) -> Any? {
            if let object = value as? [String: Any] {
                if object.contains(where: { field, inner in
                    guard ["fileName", "imageFileName"].contains(field), let text = inner as? String else { return false }
                    return names.contains(text)
                }) {
                    return nil
                }
                var result: [String: Any] = [:]
                for (field, inner) in object {
                    if let text = inner as? String, names.contains(text) { result[field] = NSNull(); continue }
                    result[field] = strip(inner, key: field) ?? NSNull()
                }
                return result
            }
            if let array = value as? [Any] {
                return array.compactMap { element -> Any? in
                    if key == "detachedPhotos", holds(element) { return nil }
                    if let text = element as? String, names.contains(text) { return nil }
                    return strip(element, key: key)
                }
            }
            return value
        }
        let object = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
        return try JSONSerialization.data(withJSONObject: strip(object, key: "") ?? NSNull(), options: [.sortedKeys, .fragmentsAllowed])
    }
}

struct AppRecordSavedPhoto: View {
    let url: URL
    var maximumPixelSize = 512
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .task(id: url) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize] as CFDictionary) else { image = nil; return }
            image = UIImage(cgImage: thumbnail)
        }
    }
}

#if DEBUG
/// Isolated synthetic transport. The real D1/S3 reference graph is checked by
/// backend integration tests; this fixture drives the normal iPhone stores/UI.
private actor AppRecordFixtureServer {
    /// As PreservationService/src/storage.ts says it: every tool it keeps. Without
    /// it a save that holds 「この子のこと」 (CatCare) stops as paused (11/9).
    static let supportedTools = ToolBackupIndex.manifests.keys.sorted()
    private var measuredRoutes: [String: Int] = [:]
    private var routesAtHead: [String: Int] = [:]
    private var headWrites = 0
    private var routeOrder: [String] = []
    private var heldHead: CheckedContinuation<Void, Never>?
    private var holdHead = false
    func holdNextHead() { holdHead = true }
    func headIsWaiting() -> Bool { heldHead != nil }
    func releaseHead() { let waiter = heldHead; heldHead = nil; waiter?.resume() }
    private var holdDeletion = false
    private var deletionWaiter: CheckedContinuation<Void, Never>?
    func resetMeasuredRoutes() { measuredRoutes = [:]; routesAtHead = [:]; headWrites = 0; routeOrder = [] }
    func savedMeasurement() -> ([String: Int], Int, [String]) { (routesAtHead, headWrites, routeOrder) }
    func holdNextDeletion() { holdDeletion = true }
    func deletionIsWaiting() -> Bool { deletionWaiter != nil }
    func releaseDeletion() { let waiter = deletionWaiter; deletionWaiter = nil; waiter?.resume() }
    func measuredRequestCounts() -> [String: Int] { measuredRoutes }
    func useUninterruptedMetadataBatches() { metadataBatchMode = true; interruptMetadataPart = false }
    private var productUsageFixture = false
    func enableProductUsageFixture() { productUsageFixture = true }
    private var accountReadsUnavailable = false
    func simulateAccountReadFailure() { accountReadsUnavailable = true }
    private var rejectVisibleInventory = false
    func simulateArchiveListingConflict() { rejectVisibleInventory = true }
    /// 11/24 (autosave flow): an account whose Plus is not linked yet. The
    /// link either succeeds or answers MEMBERSHIP_LINK_CONFLICT (409).
    private var membershipLinked = true
    private var linkConflict = false
    private var linkParties: (owner: String, billing: String, audience: String)?
    func useUnlinkedMembership(owner: String, billingAccountID: String, audience: String, conflict: Bool) {
        membershipLinked = false; linkConflict = conflict
        linkParties = (owner, billingAccountID, audience)
    }
    private var maximumIndexVersion = 4
    func useIndexVersion(_ version: Int) { maximumIndexVersion = version }
    private var metadataBatchMode = false
    private var interruptMetadataPart = false
    private var metadataPartsUntilInterruption = 0
    private var metadataUncovered = false
    private var metadataManifest: [UUID: String] = [:]
    private var metadataBatchID: UUID?
    private var metadataBodies: [UUID: String] = [:]
    private var metadataFinishPending = false
    private var metadataPublications = 0
    private var metadataReplays = 0
    private var metadataRecoveries = 0
    func useMetadataBatches() {
        metadataBatchMode = true; interruptMetadataPart = true; metadataPartsUntilInterruption = 1
    }
    func metadataCounts() -> (publications: Int, replays: Int, uncovered: Bool) {
        (metadataPublications, metadataReplays, metadataUncovered)
    }
    var records: [UUID: [String: Any]] = [:]
    var deleted = Set<UUID>()
    var claimed = Set<UUID>()
    var abandoned = Set<UUID>()
    var requests = 0
    var photoPuts = 0
    private var indexReads: [UUID: Int] = [:]
    private var indexRateLimitCountdown: Int?
    private var indexRateLimitResponses = 0
    private var generation = 0
    private var selectedPageSizes: [Int] = []
    private var payloadReads = 0
    func restoreReads() -> (pages: [Int], individualPayloads: Int) { (selectedPageSizes, payloadReads) }
    func indexReadCounts() -> [UUID: Int] { indexReads }
    func rateLimitIndexOnce(after successfulReads: Int) { indexRateLimitCountdown = successfulReads }
    func indexRateLimits() -> Int { indexRateLimitResponses }
    private var cancelNextDeletion = false
    private var cancelNextHead = false
    private var interruptCommittedPhotos = false
    private var photoPutRequests = 0
    func interruptEveryCommittedPhoto() { interruptCommittedPhotos = true }
    func photoRequestCount() -> Int { photoPutRequests }
    private var cleanupCommit: (@Sendable () throws -> Void)?
    func cancelDeletionOnce() { cancelNextDeletion = true }
    func cancelHeadOnce() { cancelNextHead = true }
    func commitDuringCleanup(_ commit: @escaping @Sendable () throws -> Void) { cleanupCommit = commit }
    func counts() -> (Int, Int) { (requests, photoPuts) }
    func advanceHeadRevision() throws {
        guard let id = records.first(where: { _, row in
            guard let doc = row["document"] as? [String: Any], let text = doc["text"] as? String,
                  let bytes = text.data(using: .utf8), let head = try? JSONDecoder().decode(AppRecordHead.self, from: bytes) else { return false }
            return head.kind == "app-records-v1"
        })?.key, var row = records[id], let revision = row["revision"] as? Int else { throw ToolBackupError.invalid }
        row["revision"] = revision + 1; records[id] = row; generation += 1
    }
    func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests += 1
        guard let url = request.url, url.host?.hasSuffix(".app-record-fixture.invalid") == true else { throw ToolBackupError.invalid }
        let route = "/" + url.pathComponents.dropFirst().map { UUID(uuidString: $0) == nil ? $0 : "{id}" }.joined(separator: "/")
        let routeLabel = (request.httpMethod ?? "GET") + " " + route
        measuredRoutes[routeLabel, default: 0] += 1
        routeOrder.append(routeLabel)
        if request.httpMethod == "DELETE", holdDeletion {
            holdDeletion = false
            await withCheckedContinuation { deletionWaiter = $0 }
        }
        func response(_ json: [String: Any], _ code: Int = 200) throws -> (Data, URLResponse) {
            (try JSONSerialization.data(withJSONObject: json), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!)
        }
        func failure(_ code: String, _ status: Int) throws -> (Data, URLResponse) { try response(["error": ["code": code]], status) }
        if request.httpMethod == "DELETE", url.path == "/v1/auth/session" {
            return (Data(), HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!)
        }
        if accountReadsUnavailable, ["/v1/membership", "/v1/usage"].contains(url.path) {
            return try failure("SESSION_INVALID", 401)
        }
        if url.path == "/v1/tool-metadata-batches/recovery" {
            guard metadataBatchMode, metadataBatchID != nil else { return try failure("TOOL_METADATA_BATCH_NOT_FOUND", 404) }
            metadataUncovered = false; metadataRecoveries += 1
            return try response(["status": "inventory-ready"])
        }
        if metadataBatchMode, url.path == "/v1/tool-metadata-batches" {
            guard let body = request.httpBody,
                  let input = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let rawID = input["batchId"] as? String, let id = UUID(uuidString: rawID),
                  let entries = input["items"] as? [[String: String]], (1...16).contains(entries.count) else { throw ToolBackupError.invalid }
            var manifest: [UUID: String] = [:]
            for entry in entries {
                guard let raw = entry["recordId"], raw == raw.lowercased(), let record = UUID(uuidString: raw),
                      let hash = entry["bodySHA256"], hash.count == 64, manifest[record] == nil else { throw ToolBackupError.invalid }
                manifest[record] = hash
            }
            if metadataBatchID == id {
                guard metadataManifest == manifest else { throw ToolBackupError.invalid }
            } else {
                guard !metadataUncovered else { throw ToolBackupError.invalid }
                metadataBatchID = id; metadataManifest = manifest; metadataFinishPending = false
            }
            return try response(["batchId": rawID, "status": "open"])
        }
        if metadataBatchMode, url.path.hasPrefix("/v1/tool-metadata-batches/") {
            let path = url.pathComponents
            guard path.count >= 5, let batch = UUID(uuidString: path[3]), batch == metadataBatchID else { throw ToolBackupError.invalid }
            if path[4] == "finish" {
                guard metadataManifest.allSatisfy({ metadataBodies[$0.key] == $0.value }) else { throw ToolBackupError.invalid }
                if !metadataFinishPending {
                    metadataFinishPending = true
                    return try response(["batchId": batch.uuidString.lowercased(), "status": "pending"])
                }
                metadataUncovered = false; metadataPublications += 1
                return try response(["batchId": batch.uuidString.lowercased(), "status": "parts-ready"])
            }
            guard path.count == 6, path[4] == "parts", let id = UUID(uuidString: path[5]),
                  let body = request.httpBody, metadataManifest[id] == ToolBackupIndex.hash(body),
                  let input = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  input["photoBase64"] is NSNull, input["expectedRevision"] is NSNull,
                  let document = input["document"] as? [String: Any], document["toolBackup"] != nil else { throw ToolBackupError.invalid }
            if let old = records[id] {
                guard NSDictionary(dictionary: old["document"] as! [String: Any]).isEqual(to: document) else { throw ToolBackupError.invalid }
                metadataReplays += 1
            } else {
                records[id] = ["recordId": id.uuidString.lowercased(), "revision": 1, "document": document,
                    "photoBase64": NSNull(), "photoSHA256": NSNull()]
                generation += 1
            }
            metadataBodies[id] = ToolBackupIndex.hash(body); metadataUncovered = true
            if interruptMetadataPart {
                if metadataPartsUntilInterruption == 0 { interruptMetadataPart = false; throw CancellationError() }
                metadataPartsUntilInterruption -= 1
            }
            return try response(["batchId": batch.uuidString.lowercased(), "recordId": id.uuidString.lowercased(), "revision": 1, "status": "part-staged"])
        }
        if metadataUncovered { return try failure("SESSION_INVALID", 401) }
        func references(_ record: [String: Any]) -> Set<UUID> {
            guard let document = record["document"] as? [String: Any] else { return [] }
            if let text = document["text"] as? String, let data = text.data(using: .utf8),
               let head = try? JSONDecoder().decode(AppRecordHead.self, from: data) { return [head.snapshotID] }
            guard let part = document["toolBackup"] as? [String: Any], part["kind"] as? String == "index",
                  let payload = part["payload"] as? String, let data = Data(base64Encoded: payload) else { return [] }
            if let node = try? JSONDecoder().decode(ToolBackupTree.Node.self, from: data), node.version == 4 {
                return Set((node.files ?? []).flatMap(\.records) + (node.children ?? []).map(\.snapshotID))
            }
            return Set((try? JSONDecoder().decode(ToolBackupIndex.self, from: data).files.flatMap(\.records)) ?? [])
        }
        func referenced(_ id: UUID) -> Bool { records.values.contains { references($0).contains(id) } }
        if url.path == "/v1/tool-cleanup" {
            if let commit = cleanupCommit { cleanupCommit = nil; try commit() }
            let items = claimed.compactMap { id -> [String: Any]? in
                guard let record = records[id], !referenced(id), let document = record["document"] as? [String: Any],
                      let part = document["toolBackup"] as? [String: Any], let kind = part["kind"] as? String else { return nil }
                if kind != "index", let source = part["snapshotId"] as? String, let snapshot = UUID(uuidString: source), records[snapshot] != nil { return nil }
                return ["recordId": id.uuidString.lowercased(), "kind": kind]
            }
            return try response(["items": Array(items.prefix(50)), "hasMore": items.count > 50])
        }
        if request.httpMethod == "POST", url.path.hasPrefix("/v1/tool-snapshots/"),
           let id = UUID(uuidString: url.pathComponents.dropLast().last ?? "") {
            guard !referenced(id) else { return try failure("REVISION_CONFLICT", 409) }
            abandoned.insert(id)
            for (partID, record) in records {
                guard let document = record["document"] as? [String: Any], let part = document["toolBackup"] as? [String: Any],
                      let source = part["snapshotId"] as? String, UUID(uuidString: source) == id, !referenced(partID) else { continue }
                claimed.insert(partID)
            }
            return try response(["snapshotId": id.uuidString.lowercased()])
        }
        // Signed out: the Apple button needs a prepared challenge (never exchanged here).
        if request.httpMethod == "POST", url.path == "/v1/auth/challenges" {
            return try response(["challengeId": "fixture-challenge", "challengeProof": "fixture-proof",
                                 "nonce": "fixture-nonce",
                                 "expiresAt": try ManagedPreservationWire.string(Date().addingTimeInterval(300))])
        }
        if request.httpMethod == "POST", url.path == "/v1/membership/challenges" {
            guard let parties = linkParties else { throw ToolBackupError.invalid }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let value = ManagedPreservationLinkChallenge(version: 1, purpose: "preservation-membership-link",
                audience: parties.audience,
                challengeId: BillingProtocolCodec.base64URLEncode(Data((0..<32).map { _ in UInt8.random(in: 0...255) })),
                ownerId: parties.owner, billingAccountId: parties.billing, issuedAt: now, expiresAt: now + 300_000)
            let body = try value.signingBody(owner: parties.owner, billing: parties.billing, audience: parties.audience)
            return try response(["challenge": JSONSerialization.jsonObject(with: JSONEncoder().encode(value)),
                                 "signingPath": BillingProtocolV1.preservationMembershipLinkPath,
                                 "signingBody": String(decoding: body, as: UTF8.self)])
        }
        if request.httpMethod == "POST", url.path == "/v1/membership/link" {
            if linkConflict { return try failure("MEMBERSHIP_LINK_CONFLICT", 409) }
            membershipLinked = true
            return try response(["linked": true])
        }
        if url.path == "/v1/membership" {
            return try response(membershipLinked ? ["linked": true, "status": "active"] : ["linked": false, "status": "unknown"])
        }
        if url.path == "/v1/notice-contact" { return try response(["version": 1, "email": "synthetic@example.invalid", "source": "apple"]) }
        if url.path == "/v1/retention" { return try response(["version": 1, "status": "active", "dueAt": NSNull(), "paused": false]) }
        if url.path == "/v1/usage" {
            if productUsageFixture {
                let used = headWrites > 0 ? 4096 : 0
                let saved = headWrites > 0 ? 3 : 0
                return try response(["version": 1, "accounting": "encrypted-records-v1",
                    "toolSnapshots": ["maximumIndexVersion": 4, "strictPartDeletion": true, "metadataBatchVersion": 1,
                                      "supportedTools": Self.supportedTools],
                    "storage": ["usedBytes": used, "reservedBytes": 0, "limitBytes": 3000000000, "availableBytes": 3000000000-used, "overLimit": false],
                    "records": ["saved": saved, "pending": 0, "maximumRecords": 3000, "creationLimitReached": false],
                    "productQuota": ["configurationStatus": "valid", "accountingStatus": "ready", "enforcementStatus": "enabled",
                        "policy": ["version": 2, "byteUnit": "decimal", "recordUnit": "visible-records-v1",
                            "plus": ["limitBytes": 3000000000, "maximumRecords": 3000, "includesAppleFamily": false],
                            "trial": ["limitBytes": 100000000, "maximumRecords": 3000, "durationDays": 14],
                            "familyParticipationRequiresPersonalStoragePurchase": false],
                        "usage": ["version": 1, "accounting": "committed-visible-records-v1", "tier": "plus",
                            "storage": ["usedBytes": used, "limitBytes": 3000000000, "availableBytes": 3000000000-used, "overLimit": false],
                            "records": ["saved": saved, "maximumRecords": 3000, "available": 3000-saved, "overLimit": false]]]])
            }
            return try response(["version": 1, "accounting": "encrypted-records-v1",
                "toolSnapshots": ["maximumIndexVersion": maximumIndexVersion, "strictPartDeletion": true, "metadataBatchVersion": metadataBatchMode ? 1 : 0,
                                  "supportedTools": Self.supportedTools],
                "storage": ["usedBytes": 0, "reservedBytes": 0, "limitBytes": 100000000,
                    "availableBytes": 100000000, "overLimit": false],
                "records": ["saved": records.count, "pending": 0, "maximumRecords": 200, "creationLimitReached": false]])
        }
        if url.path == "/v1/records" {
            if rejectVisibleInventory,
               URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "view" && $0.value == "visible" }) == true {
                return try failure("ARCHIVE_CHANGED", 409)
            }
            let items = records.values.sorted { ($0["recordId"] as! String) < ($1["recordId"] as! String) }
            return try response(["items": items, "nextCursor": NSNull(), "generation": requests])
        }
        if request.httpMethod == "GET", url.path == "/v1/export-page" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let selection = query.first(where: { $0.name == "ids" })?.value else { throw ToolBackupError.invalid }
            let ids = selection.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            guard !ids.isEmpty, ids.count <= 50, Set(ids).count == ids.count,
                  ids.allSatisfy({ records[$0] != nil }) else { throw ToolBackupError.invalid }
            if let expected = query.first(where: { $0.name == "generation" })?.value, expected != String(generation) {
                return try failure("ARCHIVE_CHANGED", 409)
            }
            selectedPageSizes.append(ids.count)
            var lines: [[String: Any]] = [["version": 1, "type": "header", "generation": generation, "totalRecords": ids.count]]
            for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
                var row = records[id]!; row["type"] = "record"; lines.append(row)
            }
            lines.append(["type": "complete", "generation": generation, "recordCount": ids.count, "nextCursor": NSNull()])
            var bytes = Data()
            for line in lines { bytes.append(try JSONSerialization.data(withJSONObject: line)); bytes.append(10) }
            return (bytes, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/x-ndjson"])!)
        }
        guard let id = UUID(uuidString: url.lastPathComponent) else { throw ToolBackupError.invalid }
        if request.httpMethod == "PUT" {
            guard !deleted.contains(id), let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any],
                  let document = body["document"] as? [String: Any] else { return try failure("REVISION_CONFLICT", 409) }
            if let part = document["toolBackup"] as? [String: Any], let source = part["snapshotId"] as? String,
               let snapshot = UUID(uuidString: source), abandoned.contains(snapshot) { return try failure("TOOL_SNAPSHOT_ABANDONED", 409) }
            let expected = body["expectedRevision"] as? Int
            if body["photoBase64"] is String { photoPutRequests += 1 }
            if document["text"] is String, document["toolBackup"] == nil, cancelNextHead {
                cancelNextHead = false; throw CancellationError()
            }
            let old = records[id]
            if let old, expected == nil {
                guard NSDictionary(dictionary: old["document"] as! [String: Any]).isEqual(to: document) else { return try failure("REVISION_CONFLICT", 409) }
                return try response(["recordId": id.uuidString.lowercased(), "revision": old["revision"]!])
            }
            guard (old?["revision"] as? Int) == expected else { return try failure("REVISION_CONFLICT", 409) }
            let revision = (expected ?? 0) + 1
            let photo = (body["photoBase64"] as? String).flatMap { Data(base64Encoded: $0) }
            if photo != nil { photoPuts += 1 }
            records[id] = ["recordId": id.uuidString.lowercased(), "revision": revision, "document": document,
                "photoBase64": body["photoBase64"] ?? NSNull(), "photoSHA256": photo.map { ToolBackupIndex.hash($0) as Any } ?? NSNull()]
            generation += 1
            if document["toolBackup"] == nil {
                routesAtHead = measuredRoutes; headWrites += 1
                if holdHead {
                    holdHead = false
                    await withCheckedContinuation { heldHead = $0 }
                }
            }
            if photo != nil, interruptCommittedPhotos { throw CancellationError() }
            return try response(["recordId": id.uuidString.lowercased(), "revision": revision])
        }
        if request.httpMethod == "DELETE" {
            if cancelNextDeletion { cancelNextDeletion = false; throw CancellationError() }
            guard let old = records[id] else { return try failure("RECORD_NOT_FOUND", 404) }
            guard !referenced(id) else { return try failure("TOOL_PART_REFERENCED", 409) }
            records.removeValue(forKey: id); deleted.insert(id)
            generation += 1
            for partID in references(old) where !referenced(partID) { claimed.insert(partID) }
            return try response(["recordId": id.uuidString.lowercased(), "revision": (old["revision"] as! Int) + 1])
        }
        guard let record = records[id] else { return try failure("RECORD_NOT_FOUND", 404) }
        if let document = record["document"] as? [String: Any],
           let part = document["toolBackup"] as? [String: Any], part["kind"] as? String == "index" {
            indexReads[id, default: 0] += 1
            if let remaining = indexRateLimitCountdown {
                if remaining == 0 {
                    indexRateLimitCountdown = nil; indexRateLimitResponses += 1
                    return try failure("RATE_LIMITED", 429)
                }
                indexRateLimitCountdown = remaining - 1
            }
        } else if let document = record["document"] as? [String: Any], document["toolBackup"] != nil { payloadReads += 1 }
        return try response(record)
    }
}

@MainActor
private final class AppRecordFixture {
    let configuration: ManagedPreservationConfiguration
    let server: AppRecordFixtureServer
    var persistence: AppRecordPersistence
    let profiles: [CatProfile]
    init(configuration: ManagedPreservationConfiguration, server: AppRecordFixtureServer, profiles: [CatProfile]) {
        self.configuration = configuration; self.server = server; self.profiles = profiles
        persistence = AppRecordPersistence(configuration: configuration, client: ManagedPreservationClient(configuration: configuration,
            requestOverride: { request, _ in try await server.request(request) }))
    }
    /// 11/24 (autosave flow): this iPhone's Plus purchase identity, for the
    /// fixtures that link Plus. Synthetic; never a Keychain item.
    var billing: BillingCredential?
    let installation = UUID()
    func authenticationClient() -> ManagedPreservationClient {
        guard let billing else {
            return ManagedPreservationClient(configuration: configuration, requestOverride: { request, _ in try await self.server.request(request) })
        }
        let installation = installation
        return ManagedPreservationClient(configuration: configuration,
            billingIdentity: .init(credential: { billing }, installation: { installation }),
            requestOverride: { request, _ in try await self.server.request(request) })
    }
    /// 11/24 (autosave flow): signed in, with Plus not linked yet; the link
    /// succeeds, or answers MEMBERSHIP_LINK_CONFLICT when `conflict`.
    func useUnlinkedPlus(conflict: Bool) async throws {
        let store = ManagedPreservationSessionStore(origin: configuration.origin!.absoluteString)
        guard let owner = try store.load()?.ownerId, let audience = configuration.membershipAudience else { throw ToolBackupError.invalid }
        let value = try BillingCredential.pending(installationMarker: installation).registering(.init(
            billingAccountID: UUID().uuidString.lowercased(), billingKeyID: BillingProtocolCodec.randomNonce(),
            createdAt: Int(Date().timeIntervalSince1970)))
        billing = value
        await server.useUnlinkedMembership(owner: owner, billingAccountID: value.billingAccountID!,
                                           audience: audience, conflict: conflict)
    }
    /// 11/24 (autosave flow): the same records on an iPhone that is not
    /// signed in to 自動保存 (a new origin has no saved sign-in). With
    /// `staleSettings`, its 自動保存 settings name another destination (P01).
    func signedOutCopy(staleSettings: Bool) throws -> AppRecordFixture {
        if staleSettings {
            let old = AppRecordPersistence.Binding(version: 1, origin: configuration.origin!.absoluteString,
                owner: UUID().uuidString.lowercased(), consent: AppRecordPersistence.consentVersion, enabled: true)
            try AppRecordRebinding.write(JSONEncoder().encode(old), to: AppRecordDataset.control.appendingPathComponent("binding.json"))
        }
        let origin = URL(string: "https://" + UUID().uuidString.lowercased() + ".app-record-fixture.invalid")!
        return AppRecordFixture(configuration: ManagedPreservationConfiguration(isEnabled: true, origin: origin,
                                                                               membershipAudience: configuration.membershipAudience),
                                server: server, profiles: profiles)
    }
    static var preparationPhase = "開始"
    static var measurementSummary = ""
    func installRenewableFixtureCredential(expired: Bool) throws -> ManagedPreservationSessionStore.Credential {
        let store = ManagedPreservationSessionStore(origin: configuration.origin!.absoluteString)
        guard let previous = try store.load() else { throw ToolBackupError.invalid }
        // Real credentials arrive through the millisecond wire format. Do not
        // compare a nanosecond fixture Date with its serialized round-trip.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let value = ManagedPreservationSessionStore.Credential(token: previous.token, ownerId: previous.ownerId,
            expiresAt: now.addingTimeInterval(expired ? -1 : 900),
            deviceGrant: .init(grantId: UUID().uuidString.lowercased(), idleExpiresAt: now.addingTimeInterval(86400), appleUserID: "synthetic-user"),
            devicePrivateKey: P256.Signing.PrivateKey().rawRepresentation)
        guard try store.save(value, replacing: previous) else { throw ToolBackupError.invalid }
        guard try store.load() == value else { throw ToolBackupError.invalid }
        return value
    }
    func verifyDestinationRebind() async throws {
        Self.preparationPhase = "旧保存先の設定を合成"
        try FamilyNotebookBackup.refresh()
        let originalRoot = try AppRecordDataset.root()
        let id = UUID(), oldOwner = UUID().uuidString.lowercased(), oldOrigin = "https://old-preservation.fixture.invalid"
        let root = AppRecordDataset.datasets.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for tool in ToolBackupIndex.manifests.keys {
            let source = originalRoot.appendingPathComponent(tool)
            if FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.copyItem(at: source, to: root.appendingPathComponent(tool))
            }
        }
        let paths = try AppRecordDataset.presentManifestPaths()
        let pointer = AppRecordDataset.Pointer(version: 1, datasetID: id, owner: oldOwner, origin: oldOrigin, manifests: paths)
        let pointerData = try JSONEncoder().encode(pointer)
        try AppRecordRebinding.write(pointerData, to: root.appendingPathComponent("dataset.json"))
        let control = AppRecordDataset.control
        let oldBinding = AppRecordPersistence.Binding(version: 1, origin: oldOrigin, owner: oldOwner,
            consent: AppRecordPersistence.consentVersion, enabled: true, revision: 9,
            requiredManifests: paths, requiredDatasetID: id)
        let old = ["binding.json": try JSONEncoder().encode(oldBinding), "owner.json": pointerData, "active.json": pointerData]
        for (name, raw) in old { try AppRecordRebinding.write(raw, to: control.appendingPathComponent(name)) }
        var records: [URL: Data] = [:]
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])! {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { records[url] = try Data(contentsOf: url) }
        }
        Self.preparationPhase = "本人の保存開始から初回ACKまで"
        await server.useUninterruptedMetadataBatches()
        await persistence.enable()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), persistence.enabled, persistence.detail == nil || !persistence.detail!.contains("P01") else {
            Self.preparationPhase += ": " + persistence.title + " / " + (persistence.detail ?? "")
            throw ToolBackupError.storage
        }
        Self.preparationPhase = "旧設定と記録のバイトを照合"
        let marker = try JSONDecoder().decode(AppRecordRebinding.Marker.self, from: Data(contentsOf: control.appendingPathComponent("rebind.json")))
        guard !marker.pending else { throw ToolBackupError.invalid }
        for (name, raw) in old {
            guard try Data(contentsOf: control.appendingPathComponent("previous-settings/" + marker.id.uuidString + "/" + name)) == raw else { throw ToolBackupError.changed }
        }
        for (url, raw) in records { guard try Data(contentsOf: url) == raw else { throw ToolBackupError.changed } }
        let value = try JSONDecoder().decode(AppRecordPersistence.Binding.self, from: Data(contentsOf: control.appendingPathComponent("binding.json")))
        guard value.origin == configuration.origin!.absoluteString, value.owner != oldOwner,
              value.revision != nil, value.snapshotID != nil, value.pending == nil else { throw ToolBackupError.invalid }
        try AppRecordDataset.requireScope(owner: value.owner, origin: value.origin)
        guard try AppRecordDataset.root() == root else { throw ToolBackupError.changed }
        Self.measurementSummary = "P01→保存済み、旧3設定保持、記録の全バイト一致、同一データセット"
    }
    func verifyEfficientAutomaticSave() async throws {
        await server.useUninterruptedMetadataBatches()
        await persistence.enable()
        await persistence.finishCleanupForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        let repository = try CareHandoffRepository(directory: AppRecordDataset.directory("CareHandoff"))
        var plan = repository.committed
        await server.resetMeasuredRoutes()
        let photos = await server.counts().1
        Self.preparationPhase = "一項目の確定までを計測"
        plan.contact += " 一項目の変更"
        try repository.commit(plan, newPhotos: [:])
        await Task.yield()
        let began = Date()
        await persistence.retry()
        let saveSeconds = Date().timeIntervalSince(began)
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), !persistence.busy else { throw ToolBackupError.storage }
        let atSave = await server.savedMeasurement().0
        await persistence.finishCleanupForFixture()
        let allSeconds = Date().timeIntervalSince(began)
        let all = await server.measuredRequestCounts()
        guard atSave["GET /v1/usage"] == 1, atSave["DELETE /v1/records/{id}"] == nil,
              atSave["GET /v1/records/{id}"] == 1,
              all.values.reduce(0, +) < 19, await server.counts().1 == photos else { throw ToolBackupError.storage }
        func counts(_ routes: [String: Int]) -> String {
            let json = try! JSONSerialization.data(withJSONObject: routes, options: [.sortedKeys])
            return "requests=\(routes.values.reduce(0,+)) PUT=\(routes.filter { $0.key.hasPrefix("PUT ") }.values.reduce(0,+)) routes=\(String(decoding: json, as: UTF8.self))"
        }
        Self.measurementSummary = "AUTOSAVE_EFFICIENCY savedSeconds=\(saveSeconds) \(counts(atSave)); totalSeconds=\(allSeconds) \(counts(all)); photoPUT=0"
        print(Self.measurementSummary)
        // Resuming Plus with no new edits must clear the stopped row without PUTs.
        persistence.notePlanEnded(true)
        let beforeResume = await server.counts()
        await persistence.retry()
        let afterResume = await server.counts()
        guard !persistence.planEnded, persistence.title == NSLocalizedString("保存済み", comment: ""),
              beforeResume.1 == afterResume.1 else { throw ToolBackupError.storage }
        Self.preparationPhase = "片づけ途中でも新しい保存を優先"
        await server.holdNextDeletion()
        plan.contact += " 片づけを待たない変更"
        try repository.commit(plan, newPhotos: [:]); await Task.yield()
        await persistence.retry()
        for _ in 0..<300 {
            if await server.deletionIsWaiting() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard await server.deletionIsWaiting(), !persistence.busy, persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        plan.contact += " 片づけ中の次の変更"
        try repository.commit(plan, newPhotos: [:]); await Task.yield()
        let before = await server.savedMeasurement().1
        let waiting = Task { await persistence.retry() }
        for _ in 0..<10 { await Task.yield() }
        guard await server.savedMeasurement().1 == before else { throw ToolBackupError.storage }
        await server.releaseDeletion()
        await waiting.value
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), !persistence.busy,
              await server.savedMeasurement().1 == before + 1 else { throw ToolBackupError.storage }
        let order = await server.savedMeasurement().2
        let lastHead = order.lastIndex(of: "PUT /v1/records/{id}")!
        let previousHead = order[..<lastHead].lastIndex(of: "PUT /v1/records/{id}")!
        guard order[(previousHead+1)..<lastHead].filter({ $0.hasPrefix("DELETE ") }).count == 1 else { throw ToolBackupError.storage }
        await persistence.finishCleanupForFixture()
        try await persistence.verifyAcceptedSaveFences()
        Self.preparationPhase = "三回の編集を一つにまとめる"
        persistence.setActive(true)
        try await Task.sleep(for: .milliseconds(200))
        await persistence.finishCleanupForFixture()
        await server.resetMeasuredRoutes()
        for i in 0..<3 {
            plan.contact += " 続けて編集\(i)"
            try repository.commit(plan, newPhotos: [:])
            try await Task.sleep(for: .milliseconds(350))
        }
        for _ in 0..<150 {
            if await server.savedMeasurement().1 == 1, !persistence.busy, persistence.title == NSLocalizedString("保存済み", comment: "") { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        persistence.stopLoopForFixture()
        await persistence.finishCleanupForFixture()
        guard await server.savedMeasurement().1 == 1, persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        Self.measurementSummary += "; threeEditsSnapshots=1; cleanupPriority=PASS"
        Self.preparationPhase = "未整理六件の上限を保持"
        persistence.allowCleanupForFixture(false)
        for i in 0..<6 {
            plan.contact += " 未整理\(i)"
            try repository.commit(plan, newPhotos: [:]); await Task.yield()
            await persistence.retry()
            guard persistence.title == NSLocalizedString("保存済み", comment: ""), persistence.retirementCountForFixture == i + 1 else { throw ToolBackupError.storage }
        }
        plan.contact += " 上限で待つ変更"
        try repository.commit(plan, newPhotos: [:]); await Task.yield()
        let cappedHeads = await server.savedMeasurement().1
        await persistence.retry()
        guard await server.savedMeasurement().1 == cappedHeads, persistence.retirementCountForFixture == 6 else { throw ToolBackupError.storage }
        persistence.allowCleanupForFixture(true)
        await persistence.retry()
        await persistence.finishCleanupForFixture()
        guard persistence.retirementCountForFixture == 5 else { throw ToolBackupError.storage }
        await persistence.retry()
        await persistence.finishCleanupForFixture()
        guard await server.savedMeasurement().1 == cappedHeads + 1, persistence.retirementCountForFixture == 0 else { throw ToolBackupError.storage }
        Self.measurementSummary += "; retirementLimit=6 PASS"
        try persistence.verifySchedulingForFixture()
    }
    func verifyResponsiveSaveAndPause(onReady: @MainActor () -> Void) async throws {
        Self.preparationPhase = "編集 lease とバックグラウンド比較"
        guard try await AppRecordBackground.run({ !Thread.isMainThread }) else { throw ToolBackupError.storage }
        let lease = AppRecordEditingLease()
        lease.acquire()
        do {
            _ = try await AppRecordBackground.fingerprint()
            lease.release(); throw ToolBackupError.storage
        } catch AppRecordEditingError.inProgress { }
        lease.release()
        _ = try await AppRecordBackground.fingerprint()
        await server.useUninterruptedMetadataBatches()
        await persistence.enable()
        await persistence.finishCleanupForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        let repository = try CareHandoffRepository(directory: AppRecordDataset.directory("CareHandoff"))
        var plan = repository.committed
        lease.acquire()
        plan.contact += " 編集中は取り込まない"
        try repository.commit(plan, newPhotos: [:])
        let before = await server.counts().0
        await persistence.retry()
        guard await server.counts().0 == before else { lease.release(); throw ToolBackupError.storage }
        lease.release()
        await persistence.retry()
        await persistence.finishCleanupForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        Self.preparationPhase = "head の成功応答を止めて自動保存をやめる"
        plan.contact += " 停止しても端末の記録は残る"
        try repository.commit(plan, newPhotos: [:])
        let manifest = AppRecordDataset.directory("CareHandoff").appendingPathComponent("plan.json")
        let bytes = try Data(contentsOf: manifest)
        await server.holdNextHead()
        let saving = Task { await persistence.retry() }
        for _ in 0..<1000 {
            if await server.headIsWaiting() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard await server.headIsWaiting() else { saving.cancel(); throw ToolBackupError.storage }
        onReady()
        // XCTest stops saving through the real, already-open settings screen.
        for _ in 0..<3000 {
            if !persistence.enabled { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let offImmediately = !persistence.enabled && persistence.title == "自動保存はオフです" && !persistence.needsAttention
        await server.releaseHead()
        await saving.value
        let binding = try JSONDecoder().decode(AppRecordPersistence.Binding.self,
            from: Data(contentsOf: AppRecordDataset.control.appendingPathComponent("binding.json")))
        guard offImmediately, !persistence.enabled, !binding.enabled, !persistence.busy,
              persistence.title == "自動保存はオフです", !persistence.needsAttention,
              try Data(contentsOf: manifest) == bytes else { throw ToolBackupError.storage }
        Self.measurementSummary += "; backgroundComparison=PASS; editingLease=PASS; pauseDuringACK=PASS; localBytesUnchanged=PASS"
    }
    func verifyPartialSaveAndSignOut(checkRemoteRevision: Bool = false) async throws {
        Self.preparationPhase = "写真一枚が読めない状態から保存"
        let notesURL = AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
        let notes = try AppRecordJSON.read(notesURL)
        let snapshot = try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: notes)
        guard let name = snapshot.notes["fixture-local-only"]?.photoFile else { throw ToolBackupError.invalid }
        let damagedPhoto = notesURL.deletingLastPathComponent().appendingPathComponent(name)
        let originalJPEG = try Data(contentsOf: damagedPhoto)
        let badJPEG = Data([0x00, 0x01, 0x02])
        try ToolBackupFiles.write(badJPEG, to: damagedPhoto)
        await server.useIndexVersion(4)
        await persistence.enable()
        if checkRemoteRevision { await persistence.finishCleanupForFixture() }
        guard persistence.title == "一部を保存できませんでした",
              persistence.detail == "1件のほかは、保存しました。",
              try AppRecordJSON.read(notesURL) == notes, try Data(contentsOf: damagedPhoto) == badJPEG else {
            throw ToolBackupError.storage
        }

        Self.preparationPhase = "正常な写真とメモを保存先から読み戻す"
        let client = authenticationClient()
        guard let owner = try await client.sessionOwnerID() else { throw ToolBackupError.invalid }
        let headID = AppRecordHead.id(origin: configuration.origin!.absoluteString, owner: owner)
        let head = try AppRecordHead.decode(await client.detail(headID).document)
        let record = try await client.detail(head.snapshotID).record
        let restored = try await ToolBackupTransfer.restore(record, client: client) { _, _ in }
        let paths = Set(restored.index.files.map(\.path))
        guard paths.contains("PhotoMemoryNotes/state.json"), !paths.contains("PhotoMemoryNotes/" + name),
              paths.contains(where: { $0.hasPrefix("CareHandoff/") && $0.hasSuffix(".jpg") }) else { throw ToolBackupError.storage }

        if checkRemoteRevision {
            // Make the skipped synthetic file readable again without editing its manifest.
            Self.preparationPhase = "local recovery"
            let baseline = try AppRecordDataset.fingerprint()
            try ToolBackupFiles.write(originalJPEG, to: damagedPhoto)
            guard try Data(contentsOf: damagedPhoto) == originalJPEG,
                  try AppRecordJSON.read(notesURL) == notes,
                  try AppRecordDataset.fingerprint() == baseline,
                  let oldNote = snapshot.notes["fixture-local-only"],
                  oldNote.photoFile == name else { throw ToolBackupError.storage }

            // The same test double is used for draft protection. Keep the head
            // payload stable so only its revision differs. No user choice is made.
            Self.preparationPhase = "revision advance"
            guard let readable = try await PhotoMemoryNoteStore.shared.photoURL(for: oldNote.id),
                  try Data(contentsOf: readable) == originalJPEG else { throw ToolBackupError.storage }
            let priorGeneration = persistence.datasetGeneration
            let writesBefore = await server.savedMeasurement().1
            let callsBefore = await server.counts().0
            try await server.advanceHeadRevision()
            await persistence.retry()
            let nowURL = AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
            let current = try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: AppRecordJSON.read(nowURL))
            let matches = current.notes.values.filter { $0.id == oldNote.id }
            let changed = priorGeneration != persistence.datasetGeneration || nowURL != notesURL
            let keptText = matches.count == 1 && matches.first?.text == oldNote.text
            let explicitReference = matches.first?.photoFile == name
            // A missing photoFile may still resolve via the UUID filename. Ask
            // the same store as the memo detail instead of relying on the field.
            let selected = try await PhotoMemoryNoteStore.shared.photoURL(for: oldNote.id)
            let keptBytes = selected.map { (try? Data(contentsOf: $0)) == originalJPEG } ?? false
            let oldBytes = (try? Data(contentsOf: damagedPhoto)) == originalJPEG
            Self.preparationPhase = "partial revision: changed=\(changed) conflict=\(persistence.conflict) text=\(keptText) ref=\(explicitReference) bytes=\(keptBytes) previous=\(oldBytes)"
            let callsAfter = await server.counts().0
            let writesAfter = await server.savedMeasurement().1
            let detail = persistence.detail ?? "-"
            let outcome = Self.preparationPhase
            Self.preparationPhase += " status=\(persistence.title) calls=\(callsAfter - callsBefore) commits=\(writesAfter - writesBefore) busy=\(persistence.busy) enabled=\(persistence.enabled) detail=\(detail)"
            guard !persistence.busy, keptText, keptBytes, persistence.conflict,
                  !changed, oldBytes, writesAfter == writesBefore,
                  try AppRecordJSON.read(notesURL) == notes else { throw ToolBackupError.storage }

            // Re-read the real on-disk binding. The protection cannot depend on
            // in-memory state or on the six-hour retry timer still being set.
            Self.preparationPhase = "reopen before choosing"
            let reopened = AppRecordPersistence(configuration: configuration, client: authenticationClient())
            await reopened.retry()
            let writesReopened = await server.savedMeasurement().1
            Self.preparationPhase = "reopen: \(reopened.title) conflict=\(reopened.conflict) commits=\(writesReopened - writesBefore)"
            guard reopened.conflict, !reopened.busy, writesReopened == writesBefore,
                  AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json") == notesURL,
                  try AppRecordJSON.read(notesURL) == notes,
                  let available = try await PhotoMemoryNoteStore.shared.photoURL(for: oldNote.id),
                  try Data(contentsOf: available) == originalJPEG else { throw ToolBackupError.storage }

            // Only after explicitly choosing this device may the remote head
            // advance. Verify the new saved copy actually includes the JPEG.
            Self.preparationPhase = "explicit local choice"
            await reopened.resolveConflict(useRemote: false)
            await reopened.finishCleanupForFixture()
            let writesChosen = await server.savedMeasurement().1
            Self.preparationPhase = "local choice: \(reopened.title) conflict=\(reopened.conflict) commits=\(writesChosen - writesBefore)"
            guard !reopened.conflict, !reopened.busy, writesChosen == writesBefore + 1,
                  try AppRecordJSON.read(notesURL) == notes,
                  try Data(contentsOf: damagedPhoto) == originalJPEG else { throw ToolBackupError.storage }
            // A new, empty fixture device must be able to open the saved photo.
            // It cannot fall back to the original file or the writer's cache.
            Self.preparationPhase = "open clean test device"
            try AppRecordDataset.nextFixtureDevice()
            let next = AppRecordFixture(configuration: configuration, server: server, profiles: profiles)
            let reader = next.authenticationClient()
            Self.preparationPhase = "read updated head"
            let after = try AppRecordHead.decode(await reader.detail(headID).document)
            guard after.snapshotID != head.snapshotID else { throw ToolBackupError.storage }
            Self.preparationPhase = "read updated index"
            let newRecord = try await reader.detail(after.snapshotID).record
            let chosen = try await ToolBackupTransfer.loadIndex(newRecord, client: reader)
            Self.preparationPhase = "find saved memo JPEG / \(reopened.title) / \(reopened.detail ?? "-")"
            guard chosen.files.contains(where: { $0.path == "PhotoMemoryNotes/" + name }) else {
                throw ToolBackupError.storage
            }
            Self.preparationPhase = "new device restore"
            await next.persistence.enable()
            guard next.persistence.title == NSLocalizedString("復元しました", comment: "") else {
                Self.preparationPhase += " / \(next.persistence.title) / \(next.persistence.detail ?? "-")"
                throw ToolBackupError.storage
            }
            Self.preparationPhase = "compare restored memo"
            let records = try await PhotoMemoryNoteStore.shared.records()
            let restoredNotes = records.filter { $0.id == oldNote.id }
            guard restoredNotes.count == 1, restoredNotes.first?.note.text == oldNote.text,
                  restoredNotes.first?.note.photoFile == name else { throw ToolBackupError.storage }
            Self.preparationPhase = "compare restored JPEG"
            guard let file = try await PhotoMemoryNoteStore.shared.photoURL(for: oldNote.id),
                  file != damagedPhoto, try Data(contentsOf: file) == originalJPEG,
                  try Data(contentsOf: damagedPhoto) == originalJPEG else { throw ToolBackupError.storage }
            Self.preparationPhase = outcome + " reopened=true localChoice=true photoSaved=true coldBytes=true"
            return
        }

        Self.preparationPhase = "サインアウト後は自動保存を再開しない"
        let account = ManagedPreservationCoordinator(configuration: configuration, client: authenticationClient(), purpose: .account)
        account.signOut()
        for _ in 0..<100 {
            if !account.isBusy && !persistence.enabled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !account.isBusy, !persistence.enabled, persistence.title == "自動保存はオフです",
              try await authenticationClient().sessionOwnerID() == nil else { throw ToolBackupError.storage }
        let writes = await server.savedMeasurement().1
        let repository = try CareHandoffRepository(directory: AppRecordDataset.directory("CareHandoff"))
        var plan = repository.committed; plan.contact += " サインアウト後の端末の編集"
        try repository.commit(plan, newPhotos: [:])
        await persistence.retry()
        guard await server.savedMeasurement().1 == writes, !persistence.enabled,
              try AppRecordJSON.read(notesURL) == notes else { throw ToolBackupError.storage }
        let reopened = AppRecordPersistence(configuration: configuration, client: authenticationClient())
        guard !reopened.enabled else { throw ToolBackupError.storage }
    }

    func verifySettingsSessionInterference() async throws {
        Self.preparationPhase = "一項目変更の往復を計測"
        await server.useUninterruptedMetadataBatches()
        await persistence.enable()
        await persistence.finishCleanupForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        await server.resetMeasuredRoutes()
        let photosBefore = await server.counts().1
        let repository = try CareHandoffRepository(directory: AppRecordDataset.directory("CareHandoff"))
        var plan = repository.committed
        plan.contact += " 一項目の変更"
        try repository.commit(plan, newPhotos: [:])
        let began = Date()
        await persistence.retry()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), await server.counts().1 == photosBefore else { throw ToolBackupError.storage }
        let elapsed = Date().timeIntervalSince(began)
        let routes = await server.measuredRequestCounts()
        let routeJSON = try JSONSerialization.data(withJSONObject: routes, options: [.sortedKeys])
        let mutations = routes.filter { $0.key.hasPrefix("PUT ") }.values.reduce(0, +)
        Self.measurementSummary = "AUTOSAVE_SINGLE_EDIT seconds=\(elapsed) total=\(routes.values.reduce(0, +)) mutationPUT=\(mutations) photoPUT=0 routes=\(String(decoding: routeJSON, as: UTF8.self))"
        print(Self.measurementSummary)

        await persistence.finishCleanupForFixture()
        Self.preparationPhase = "保存途中の通常照会401を再現"
        let saveClient = authenticationClient()
        let checkpoint = try await saveClient.captureSessionCheckpoint()
        await server.useMetadataBatches()
        plan.contact += " 中断の再現"
        try repository.commit(plan, newPhotos: [:])
        await persistence.retry()
        guard await server.metadataCounts().uncovered else { throw ToolBackupError.storage }
        let account = ManagedPreservationCoordinator(configuration: configuration, client: authenticationClient(), purpose: .account)
        func settle(_ account: ManagedPreservationCoordinator) async throws {
            for _ in 0..<300 {
                if !account.isBusy && !account.membershipLoading && !account.usageLoading { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw ToolBackupError.storage
        }
        account.start(observingOnly: true)
        try await settle(account)
        account.refreshUsage()
        try await settle(account)
        guard account.isSignedIn, account.preparedSignIn == nil, account.membership == nil,
              account.membershipMessage != nil, account.usage == nil, account.usageMessage != nil else { throw ToolBackupError.storage }
        try await saveClient.requireSessionCheckpoint(checkpoint)
        account.stop()
        await persistence.retry()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), !(await server.metadataCounts().uncovered) else { throw ToolBackupError.storage }

        await persistence.finishCleanupForFixture()
        Self.preparationPhase = "更新可能な認証も照会では変更しない"
        let store = ManagedPreservationSessionStore(origin: configuration.origin!.absoluteString)
        let renewable = try installRenewableFixtureCredential(expired: false)
        let renewableSaveClient = authenticationClient()
        let renewableCheckpoint = try await renewableSaveClient.captureSessionCheckpoint()
        await server.simulateAccountReadFailure()
        account.start(observingOnly: true)
        try await settle(account)
        account.refreshUsage()
        try await settle(account)
        guard account.isSignedIn, account.preparedSignIn == nil, try store.load() == renewable else { throw ToolBackupError.storage }
        try await renewableSaveClient.requireSessionCheckpoint(renewableCheckpoint)
        account.stop()

        Self.preparationPhase = "期限切れの確認中はサインアウトと区別"
        let expired = try installRenewableFixtureCredential(expired: true)
        let before = await server.counts().0
        account.start(observingOnly: true)
        try await settle(account)
        guard !account.isSignedIn, account.preparedSignIn == nil, account.errorMessage != nil,
              try store.load() == expired, await server.counts().0 == before else { throw ToolBackupError.storage }
        account.stop()

        Self.preparationPhase = "初回の期限切れは一度だけ静かに再確認"
        _ = try installRenewableFixtureCredential(expired: true)
        let renewForFixture = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(100))
            return try self.installRenewableFixtureCredential(expired: false)
        }
        account.start(observingOnly: true)
        try await settle(account)
        let renewedForFixture = try await renewForFixture.value
        guard account.isSignedIn, account.errorMessage == nil, account.preparedSignIn == nil,
              try store.load() == renewedForFixture else { throw ToolBackupError.storage }
        account.stop()

        Self.preparationPhase = "照会中の本当のowner切替は拒否"
        let previous = try installRenewableFixtureCredential(expired: false)
        let replacement = ManagedPreservationSessionStore.Credential(token: String(repeating: "z", count: 43),
            ownerId: UUID().uuidString.lowercased(),
            expiresAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 900))
        let racing = ManagedPreservationClient(configuration: configuration, requestOverride: { request, _ in
            guard request.url?.path == "/v1/membership", try store.save(replacement, replacing: previous) else { throw ToolBackupError.storage }
            return (Data("{\"linked\":true,\"status\":\"active\"}".utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        })
        guard try await racing.observeSessionIfAvailable() else { throw ToolBackupError.storage }
        do { _ = try await racing.membership(observingOnly: true); throw ToolBackupError.storage }
        catch ManagedPreservationError.staleSession { }
        guard try store.load() == replacement else { throw ToolBackupError.storage }
        // Ordinary authenticated work still handles a genuine rejection using
        // its original strict path. The observation option is not a new grant.
        do { _ = try await authenticationClient().membership(); throw ToolBackupError.storage }
        catch ManagedPreservationError.authenticationRequired { }
        guard try store.load() == nil else { throw ToolBackupError.storage }
        print("AUTOSAVE_INTERFERENCE fixed: legacy/renewable credential and save checkpoint preserved, upload resumed; expired observation does not renew; actual owner change rejected")
    }
    func verifyRepeatedPhotoInterruption() async throws {
        Self.preparationPhase = "45MBの合成写真を準備"
        let files = FileManager.default.enumerator(at: AppRecordDataset.support,
            includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "jpg" }
        guard files.count == 4 else { throw ToolBackupError.invalid }
        let target = 45 * 1024 * 1024 / files.count
        for (number, file) in files.enumerated() {
            let original = try Data(contentsOf: file)
            guard original.suffix(2) == Data([0xff, 0xd9]) else { throw ToolBackupError.invalid }
            var jpeg = Data(original.dropLast(2))
            // Valid JPEG comment segments enlarge transport payload, not pixels.
            while jpeg.count < target {
                let count = min(60_000, target - jpeg.count)
                let length = count + 2
                jpeg.append(contentsOf: [0xff, 0xfe, UInt8(length >> 8), UInt8(length & 255)])
                jpeg.append(Data(repeating: UInt8(number + 1), count: count))
            }
            jpeg.append(contentsOf: [0xff, 0xd9])
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw ToolBackupError.invalid }
            try AppRecordDataset.writeBackedUp(jpeg, to: file)
        }
        await server.interruptEveryCommittedPhoto()
        await persistence.enable()
        let client = authenticationClient()
        guard let owner = try await client.sessionOwnerID(), let first = try ToolBackupFiles.pending(owner: owner) else {
            throw ToolBackupError.storage
        }
        for completed in 1...files.count {
            Self.preparationPhase = "写真\(completed)枚目の中断後に再開"
            guard persistence.title == NSLocalizedString("保存の途中です", comment: ""), !persistence.failing,
                  await server.counts().1 == completed,
                  try ToolBackupFiles.pending(owner: owner)?.id == first.id else { throw ToolBackupError.storage }
            // Recreate client and coordinator: only durable receipts survive.
            persistence = AppRecordPersistence(configuration: configuration, client: authenticationClient())
            persistence.setActive(true)
            for _ in 0..<1500 {
                if !persistence.busy, [NSLocalizedString("保存の途中です", comment: ""), NSLocalizedString("保存済み", comment: "")].contains(persistence.title) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            // Simulate the app ending, not moving to the background: since 11/1
            // setActive(false) starts a background save, which then raced the
            // next coordinator for the same photo and failed at the third one.
            guard !persistence.busy else { throw ToolBackupError.storage }
            persistence.stopLoopForFixture()
        }
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), try ToolBackupFiles.pending(owner: owner) == nil,
              await server.photoRequestCount() == files.count else { throw ToolBackupError.storage }
        let head = try AppRecordHead.decode(await client.detail(AppRecordHead.id(
            origin: configuration.origin!.absoluteString, owner: owner)).document)
        guard head.snapshotID == first.id else { throw ToolBackupError.storage }
        let folder = ToolBackupFiles.directory(first.id)
        guard first.index.files.allSatisfy({ !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.path).path) }),
              files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { throw ToolBackupError.storage }
        print("PASS: 45 MiB photos, four lost acknowledgements, durable resume, no photo PUT replay, staging released, originals retained")
    }
    func verifyMetadataBatchResume() async throws {
        Self.preparationPhase = "集約保存を中断"
        await server.useMetadataBatches()
        await persistence.enable()
        let client = authenticationClient()
        guard let owner = try await client.sessionOwnerID(), let pending = try ToolBackupFiles.pending(owner: owner),
              persistence.title != NSLocalizedString("保存済み", comment: ""), await server.metadataCounts().uncovered else { throw ToolBackupError.storage }
        let journal = ToolBackupFiles.directory(pending.id).appendingPathComponent("metadata-batch.json")
        let batch = try JSONDecoder().decode(ManagedPreservationClient.MetadataBatch.self,
            from: ToolBackupFiles.read(journal, maximum: 12 * 1024 * 1024))
        guard batch.staged?.count == 1 else { throw ToolBackupError.storage }
        guard try ToolBackupFiles.sent(pending).isDisjoint(with: Set(batch.items.map(\.recordID))) else { throw ToolBackupError.storage }
        Self.preparationPhase = "未ACKの送信を通常の同期から再開"
        await persistence.retry()
        let counts = await server.metadataCounts()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), counts.publications > 0, counts.replays == 1, !counts.uncovered,
              !FileManager.default.fileExists(atPath: journal.path) else { throw ToolBackupError.storage }
        Self.preparationPhase = "集約保存のheadと復元を照合"
        let headID = AppRecordHead.id(origin: configuration.origin!.absoluteString, owner: owner)
        let head = try AppRecordHead.decode(await client.detail(headID).document)
        let record = try await client.detail(head.snapshotID).record
        let restored = try await ToolBackupTransfer.restore(record, client: client) { _, _ in }
        guard restored.index.version == 4, restored.index.files.contains(where: { $0.path == "CareHandoff/plan.json" }),
              restored.index.files.contains(where: { $0.path.hasSuffix(".jpg") }) else { throw ToolBackupError.invalid }
        Self.preparationPhase = "端末移行による作業ファイル欠落を検査"
        let noteURL = AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
        var notes = try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: AppRecordJSON.read(noteURL))
        guard let key = notes.notes.keys.first, let previous = notes.notes[key] else { throw ToolBackupError.invalid }
        var note = PhotoMemoryNote(id: previous.id, text: previous.text + " 集約保存の再構築", updatedAt: .now,
            revision: UUID().uuidString, writtenAt: previous.writtenAt, context: previous.context, weight: previous.weight)
        note.photoFile = previous.photoFile
        notes.notes[key] = note
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try AppRecordJSON.write(encoder.encode(notes), to: noteURL, options: [.atomic, .completeFileProtection])
        await server.useMetadataBatches()
        await persistence.retry()
        guard await server.metadataCounts().uncovered, let missing = try ToolBackupFiles.pending(owner: owner) else { throw ToolBackupError.storage }
        let staging = ToolBackupFiles.directory(missing.id)
        // Only this isolated DEBUG fixture's excluded transport files disappear;
        // the live notes/photos and last published head remain present.
        try FileManager.default.removeItem(at: staging.appendingPathComponent("metadata-batch.json"))
        try FileManager.default.removeItem(at: staging.appendingPathComponent("pending.json"))
        await persistence.retry()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), !(await server.metadataCounts().uncovered) else { throw ToolBackupError.storage }
        let rebuiltHead = try AppRecordHead.decode(await client.detail(headID).document)
        guard rebuiltHead.snapshotID != head.snapshotID,
              try AppRecordJSON.read(noteURL) == encoder.encode(notes) else { throw ToolBackupError.invalid }
    }
    func verifyPartitionedMigrationAndRestore() async throws {
        Self.preparationPhase = "旧形式を保存"
        await server.useIndexVersion(3)
        await persistence.enable()
        await persistence.finishCleanupForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        let client = authenticationClient()
        guard let owner = try await client.sessionOwnerID() else { throw ToolBackupError.invalid }
        let headID = AppRecordHead.id(origin: configuration.origin!.absoluteString, owner: owner)
        let oldHead = try AppRecordHead.decode(await client.detail(headID).document)
        let oldIndex = try await ToolBackupTransfer.loadIndex(client.detail(oldHead.snapshotID).record, client: client)
        guard oldIndex.version == 3 else { throw ToolBackupError.invalid }
        let oldFolder = ToolBackupFiles.directory(oldIndex.snapshotID)
        let restoredMarker = oldFolder.appendingPathComponent("contents/restored.json")
        let oldReceipt = try ToolBackupFiles.read(oldFolder.appendingPathComponent("uploaded.json"), maximum: ToolBackupIndex.maximumReceiptBytes)
        try ToolBackupFiles.write(oldReceipt, to: restoredMarker)
        let restoredPayload = oldFolder.appendingPathComponent("contents/preserve-fixture.bin")
        try ToolBackupFiles.write(Data("original restored bytes".utf8), to: restoredPayload)
        let url = AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
        var state = try JSONDecoder().decode(PhotoMemoryNoteSnapshot.self, from: AppRecordJSON.read(url))
        guard let oldNote = state.notes.values.first, let name = oldNote.photoFile else { throw ToolBackupError.invalid }
        let photo = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(name))
        // Previous immutable photo must survive a missing local PhotoKit cache.
        try FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent(name))
        for i in 0..<400 {
            let id = UUID()
            var note = PhotoMemoryNote(id: id, text: String(repeating: "猫", count: 100) + "\(i)", updatedAt: .now, revision: UUID().uuidString)
            if i < 130 {
                note.photoFile = id.uuidString + ".jpg"
                try ToolBackupFiles.write(photo, to: url.deletingLastPathComponent().appendingPathComponent(note.photoFile!))
            }
            state.notes["saved:" + id.uuidString] = note
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try AppRecordJSON.write(encoder.encode(state), to: url, options: [.atomic, .completeFileProtection])
        Self.preparationPhase = "小分けの形式へ移行"
        await server.useIndexVersion(4)
        await persistence.retry()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        await persistence.finishCleanupForFixture()
        try verifyRetiredMetadata(oldIndex.snapshotID)
        guard try Data(contentsOf: restoredMarker) == oldReceipt,
              try Data(contentsOf: restoredPayload) == Data("original restored bytes".utf8) else { throw ToolBackupError.invalid }
        let head = try AppRecordHead.decode(await client.detail(headID).document)
        let beforeWarmRead = await server.indexReadCounts()
        let index = try await ToolBackupTransfer.loadIndex(client.detail(head.snapshotID).record, client: client)
        let afterWarmRead = await server.indexReadCounts()
        guard index.version == 4, (index.nodes?.count ?? 0) > 1,
              afterWarmRead[head.snapshotID, default: 0] == beforeWarmRead[head.snapshotID, default: 0] + 1,
              afterWarmRead.filter({ $0.key != head.snapshotID }) == beforeWarmRead.filter({ $0.key != head.snapshotID }),
              index.files.contains(where: { $0.path.hasSuffix(".json") && $0.path != "PhotoMemoryNotes/state.json" && $0.path.hasPrefix("PhotoMemoryNotes/") }),
              index.files.first(where: { $0.path == "PhotoMemoryNotes/" + name }) == oldIndex.files.first(where: { $0.path == "PhotoMemoryNotes/" + name }).map({ file in
                  var value = file; value.sourceSnapshotID = value.sourceSnapshotID ?? oldIndex.snapshotID; return value
              }) else { throw ToolBackupError.invalid }
        Self.preparationPhase = "変更がない写真の再送を確認"
        let (_, before) = await server.counts()
        let selected = state.notes.first(where: { $0.key.hasPrefix("saved:") })!
        _ = try await PhotoMemoryNoteStore.shared.save(text: "編集した記録", for: selected.key, expectedRevision: selected.value.revision)
        await persistence.retry()
        let (_, after) = await server.counts()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), before == after else { throw ToolBackupError.storage }
        await persistence.finishCleanupForFixture()
        try verifyRetiredMetadata(index.snapshotID)
        let expected = try await PhotoMemoryNoteStore.shared.records()
        let original = try AppRecordJSON.read(url)
        Self.preparationPhase = "新しい端末で復元"
        persistence.setActive(false)
        try AppRecordDataset.nextFixtureDevice()
        let next = AppRecordFixture(configuration: configuration, server: server, profiles: profiles)
        // The new device has neither the upload receipt nor restored contents.
        // Interrupt the production 429 wait, then reuse only verified metadata
        // from the same owner and freshly fetched root on the next attempt.
        let nextClient = next.authenticationClient()
        let latestHead = try AppRecordHead.decode(await nextClient.detail(headID).document)
        let rootRecord = try await nextClient.detail(latestHead.snapshotID).record
        let coldBefore = await server.indexReadCounts()
        await server.rateLimitIndexOnce(after: 3)
        Self.preparationPhase = "一覧の通信待ちを中断"
        let interrupted = Task { try await ToolBackupTransfer.loadIndex(rootRecord, client: nextClient) }
        for _ in 0..<100 {
            if await server.indexRateLimits() == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard await server.indexRateLimits() == 1 else {
            interrupted.cancel(); throw ToolBackupError.invalid
        }
        interrupted.cancel()
        do { _ = try await interrupted.value; throw ToolBackupError.invalid }
        catch is CancellationError { }
        let interruptedReads = await server.indexReadCounts()
        let readIDs = interruptedReads.keys.filter { interruptedReads[$0, default: 0] > coldBefore[$0, default: 0] }
        guard readIDs.count == 4 else { throw ToolBackupError.invalid }
        Self.preparationPhase = "一覧を続きから再開して通信制限を待つ"
        let freshRoot = try await nextClient.detail(latestHead.snapshotID).record
        await server.rateLimitIndexOnce(after: 2)
        let resumed = try await ToolBackupTransfer.loadIndex(freshRoot, client: nextClient)
        let resumedReads = await server.indexReadCounts()
        // Three successful reads survive cancellation. The failed fourth read
        // is fetched again; the second 429 is retried by the real 60s policy.
        guard await server.indexRateLimits() == 2,
              readIDs.filter({ resumedReads[$0] == interruptedReads[$0] }).count == 3,
              resumed.version == 4, resumed.snapshotID == latestHead.snapshotID else { throw ToolBackupError.invalid }
        Self.preparationPhase = "壊れた一覧の一部分だけを再取得"
        let damagedID = readIDs.first!
        let damagedReceipt = ToolBackupFiles.root.appendingPathComponent("index-node-cache-v4/" + damagedID.uuidString + ".json")
        try ToolBackupFiles.write(Data("broken fixture receipt".utf8), to: damagedReceipt)
        let repaired = try await ToolBackupTransfer.loadIndex(nextClient.detail(latestHead.snapshotID).record, client: nextClient)
        let repairedReads = await server.indexReadCounts()
        guard repaired == resumed,
              repairedReads[damagedID, default: 0] == resumedReads[damagedID, default: 0] + 1,
              repairedReads[latestHead.snapshotID, default: 0] == resumedReads[latestHead.snapshotID, default: 0] + 1,
              repairedReads.filter({ $0.key != damagedID && $0.key != latestHead.snapshotID }) == resumedReads.filter({ $0.key != damagedID && $0.key != latestHead.snapshotID }) else { throw ToolBackupError.invalid }
        Self.preparationPhase = "検証済みの一覧から新しい端末へ復元"
        // Retain the interrupted/resumed metadata assertions above, then drive
        // a genuinely cold paged restore rather than hiding it behind that cache.
        for part in repaired.nodes ?? [] where part.snapshotId != latestHead.snapshotID.uuidString.lowercased() {
            let cache = ToolBackupFiles.root.appendingPathComponent("index-node-cache-v4/" + part.snapshotId.uppercased() + ".json")
            if FileManager.default.fileExists(atPath: cache.path) { try FileManager.default.removeItem(at: cache) }
        }
        let readsBefore = await server.restoreReads()
        await next.persistence.enable()
        guard next.persistence.title == NSLocalizedString("復元しました", comment: "") else {
            Self.preparationPhase += " / \(next.persistence.title) / \(next.persistence.detail ?? "説明なし")"
            throw ToolBackupError.storage
        }
        let readsAfter = await server.restoreReads()
        let pages = Array(readsAfter.pages.dropFirst(readsBefore.pages.count))
        guard pages.count > 2, pages.allSatisfy({ (1...50).contains($0) }),
              pages.count < repaired.recordIDs.count / 10,
              readsAfter.individualPayloads == readsBefore.individualPayloads else { throw ToolBackupError.invalid }
        let restored = try await PhotoMemoryNoteStore.shared.records()
        let actual = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0.note) })
        guard actual.count == expected.count, expected.allSatisfy({ actual[$0.id] == $0.note }),
              try AppRecordJSON.read(url) == original else { throw ToolBackupError.invalid }
        for record in restored where record.note.photoFile != nil {
            guard let file = try await PhotoMemoryNoteStore.shared.photoURL(for: record.id),
                  try Data(contentsOf: file) == photo else { throw ToolBackupError.invalid }
        }
    }
    private func verifyRetiredMetadata(_ id: UUID) throws {
        let folder = ToolBackupFiles.directory(id)
        for name in ["pending.json", "uploaded.json", "index-wire.json", "sent.json", "attempt.json"] {
            guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) else { throw ToolBackupError.storage }
        }
        let sent = folder.appendingPathComponent("sent-v4")
        if FileManager.default.fileExists(atPath: sent.path) {
            guard try FileManager.default.contentsOfDirectory(atPath: sent.path).isEmpty else { throw ToolBackupError.storage }
        }
    }
    func verifyCleanupFailureAndAutomaticResume() async throws {
        Self.preparationPhase = "初回保存"
        await persistence.enable()
        await persistence.finishCleanupForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
        Self.preparationPhase = "保存完了の境界"
        try await persistence.verifyAcceptedSaveFences()
        try await persistence.verifyInterruptedFailureClassification()
        let repository = try CareHandoffRepository(directory: AppRecordDataset.directory("CareHandoff"))
        let url = AppRecordDataset.directory("CareHandoff").appendingPathComponent("plan.json")
        var plan = try JSONDecoder().decode(CareHandoffPlan.self, from: Data(contentsOf: url))
        await server.cancelDeletionOnce()
        Self.preparationPhase = "保存完了後の中断"
        plan.contact += " 整理中断後も保存完了"
        try repository.commit(plan, newPhotos: [:])
        await persistence.retry()
        await persistence.finishCleanupForFixture()
        try persistence.verifyCleanupAcknowledgedState()
        guard let owner = try await authenticationClient().sessionOwnerID(),
              !(try ToolBackupFiles.pendingDeletions(owner: owner)).isEmpty else { throw ToolBackupError.storage }
        // Foreground resume drives the production loop; no recheck button.
        persistence.setActive(true)
        Self.preparationPhase = "整理の自動再開"
        for _ in 0..<100 {
            if !persistence.busy, persistence.cleanupFinishedForFixture, persistence.title == NSLocalizedString("保存済み", comment: ""), persistence.detail == nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        persistence.stopLoopForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), persistence.detail == nil,
              try ToolBackupFiles.pendingDeletions(owner: owner).isEmpty else { throw ToolBackupError.storage }
        await server.cancelHeadOnce()
        Self.preparationPhase = "保存完了前の中断"
        plan.contact += " 送信中断"
        try repository.commit(plan, newPhotos: [:])
        await persistence.retry()
        guard persistence.title == NSLocalizedString("保存の途中です", comment: ""),
              persistence.detail == "アプリを開くと、自動で続けます。" else { throw ToolBackupError.storage }
        persistence.setActive(true)
        Self.preparationPhase = "送信の自動再開"
        for _ in 0..<100 {
            if !persistence.busy, persistence.cleanupFinishedForFixture, persistence.title == NSLocalizedString("保存済み", comment: ""), persistence.detail == nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        persistence.stopLoopForFixture()
        guard persistence.title == NSLocalizedString("保存済み", comment: ""), persistence.detail == nil else { throw ToolBackupError.storage }
        plan.contact += " 整理と同時に編集"
        Self.preparationPhase = "整理中の新しい編集"
        let editedBytes = try JSONEncoder().encode(plan)
        await server.commitDuringCleanup {
            try AppRecordDataset.writeBackedUp(editedBytes, to: url)
            AppRecordDataset.committed(url)
        }
        await persistence.retry()
        await persistence.finishCleanupForFixture()
        await Task.yield()
        // Commit notifications only schedule work; comparison and presentation
        // happen on the next sync, not synchronously in the notification.
        try await persistence.verifyCommittedEditIsPending()
        guard try Data(contentsOf: url) == editedBytes else { throw ToolBackupError.storage }
        Self.preparationPhase = "整理中の編集を次の同期で保存"
        await persistence.retry()
        try await persistence.verifyCommittedEditWasSaved()
        guard try Data(contentsOf: url) == editedBytes else { throw ToolBackupError.storage }
    }
    static func verifyDeletionJournalRoundTrip() throws {
        let bytes = Data("{}".utf8)
        let owner = "deletion-journal-fixture-owner"
        let index = ToolBackupIndex(version: 3, snapshotID: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_792_262_900.1234567),
            files: [.init(path: "CareHandoff/plan.json", bytes: bytes.count,
                          sha256: ToolBackupIndex.hash(bytes), records: [UUID()])])
        let saved = ToolBackupFiles.Saved(owner: owner, index: index)
        let journal = try ToolBackupFiles.deletionJournal(index, owner: owner)
        try ToolBackupFiles.write(JSONEncoder().encode(saved), to: journal)
        defer { try? FileManager.default.removeItem(at: journal) }
        let listed = try FileManager.default.contentsOfDirectory(at: ToolBackupFiles.root,
            includingPropertiesForKeys: nil).first { $0.lastPathComponent == journal.lastPathComponent }
        let decoded = try JSONDecoder().decode(ToolBackupFiles.Saved.self,
            from: ToolBackupFiles.read(journal, maximum: ToolBackupIndex.maximumReceiptBytes))
        let recomputed = try ToolBackupFiles.deletionJournal(decoded.index, owner: decoded.owner)
        preparationPhase = "基底付きURLと列挙されたURLの照合"
        guard let listed, listed != recomputed,
              listed.standardizedFileURL.path == recomputed.standardizedFileURL.path,
              try ToolBackupFiles.read(listed, maximum: ToolBackupIndex.maximumReceiptBytes) == ToolBackupFiles.read(recomputed, maximum: ToolBackupIndex.maximumReceiptBytes)
        else { throw ToolBackupError.storage }
        let relative = URL(string: journal.lastPathComponent, relativeTo: ToolBackupFiles.root)!
        let absolute = URL(fileURLWithPath: relative.path)
        guard relative != absolute, relative.standardizedFileURL.path == absolute.standardizedFileURL.path,
              try ToolBackupFiles.read(relative, maximum: ToolBackupIndex.maximumReceiptBytes) == ToolBackupFiles.read(absolute, maximum: ToolBackupIndex.maximumReceiptBytes)
        else { throw ToolBackupError.storage }
        preparationPhase = "urlEqual=\(listed == journal) pathEqual=\(listed.standardizedFileURL.path == journal.standardizedFileURL.path) indexEqual=\(decoded.index == index) hashEqual=\(recomputed.lastPathComponent == journal.lastPathComponent)"
        print("APP_RECORD_JOURNAL_PROBE \(preparationPhase)")
        guard try ToolBackupFiles.pendingDeletions(owner: owner).contains(where: { $0.id == index.snapshotID }) else {
            throw ToolBackupError.invalid
        }
        guard try ToolBackupFiles.pendingDeletions(owner: "another-owner").isEmpty else { throw ToolBackupError.storage }
        try ToolBackupFiles.write(Data("not-json".utf8), to: journal)
        do { _ = try ToolBackupFiles.pendingDeletions(owner: owner); throw ToolBackupError.storage }
        catch ToolBackupJournalError.decode { }
        let altered = ToolBackupFiles.Saved(owner: "altered-owner", index: index)
        try ToolBackupFiles.write(JSONEncoder().encode(altered), to: journal)
        do { _ = try ToolBackupFiles.pendingDeletions(owner: owner); throw ToolBackupError.storage }
        catch ToolBackupJournalError.identity { }
        let changedIndex = ToolBackupIndex(version: index.version, snapshotID: UUID(), createdAt: index.createdAt, files: index.files)
        try ToolBackupFiles.write(JSONEncoder().encode(ToolBackupFiles.Saved(owner: owner, index: changedIndex)), to: journal)
        do { _ = try ToolBackupFiles.pendingDeletions(owner: owner); throw ToolBackupError.storage }
        catch ToolBackupJournalError.identity { }
        guard FileManager.default.fileExists(atPath: journal.path) else { throw ToolBackupError.storage }
        // Restore the exact synthetic bytes; no malformed journal is ignored.
        try ToolBackupFiles.write(JSONEncoder().encode(saved), to: journal)
        guard try ToolBackupFiles.pendingDeletions(owner: owner).count == 1 else { throw ToolBackupError.storage }
        let wrongName = ToolBackupFiles.root.appendingPathComponent("deleting-" + String(repeating: "0", count: 64) + ".json")
        let wrongBytes = try JSONEncoder().encode(saved)
        try ToolBackupFiles.write(wrongBytes, to: wrongName)
        defer { try? FileManager.default.removeItem(at: wrongName) }
        do { _ = try ToolBackupFiles.pendingDeletions(owner: owner); throw ToolBackupError.storage }
        catch ToolBackupJournalError.identity { }
        guard try ToolBackupFiles.read(wrongName, maximum: ToolBackupIndex.maximumReceiptBytes) == wrongBytes
        else { throw ToolBackupError.storage }
        try FileManager.default.removeItem(at: wrongName)
        try FileManager.default.createSymbolicLink(at: wrongName, withDestinationURL: journal)
        do { _ = try ToolBackupFiles.pendingDeletions(owner: owner); throw ToolBackupError.storage }
        catch ToolBackupJournalError.read { }
        try FileManager.default.removeItem(at: wrongName)
        try FileManager.default.createDirectory(at: wrongName, withIntermediateDirectories: false)
        do { _ = try ToolBackupFiles.pendingDeletions(owner: owner); throw ToolBackupError.storage }
        catch ToolBackupJournalError.read { }
        try FileManager.default.removeItem(at: wrongName)
        guard try ToolBackupFiles.pendingDeletions(owner: owner).count == 1 else { throw ToolBackupError.storage }
        try verifyDeletionJournalIdentityInputs(index: index, owner: owner)
        journalIdentityProbe = "sameFileDifferentURL=true legacyJournalMatch=\(listed == recomputed) " + journalIdentityProbe
    }
    static var journalIdentityProbe = ""
    private static func verifyDeletionJournalIdentityInputs(index: ToolBackupIndex, owner: String) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var mismatches = 0
        // Exercise Date's actual Foundation encode/decode path, including adjacent
        // representable values rather than only the previous fixed timestamp.
        let epoch = Date(timeIntervalSince1970: 1_792_262_900).timeIntervalSinceReferenceDate
        for offset in 0..<4096 {
            let date = Date(timeIntervalSinceReferenceDate: Double(bitPattern: epoch.bitPattern + UInt64(offset)))
            let sample = ToolBackupIndex(version: 3, snapshotID: index.snapshotID, createdAt: date, files: index.files)
            let original = try encoder.encode(sample)
            let decoded = try JSONDecoder().decode(ToolBackupFiles.Saved.self,
                from: JSONEncoder().encode(ToolBackupFiles.Saved(owner: owner, index: sample)))
            if try encoder.encode(decoded.index) != original { mismatches += 1 }
        }
        var observations: [String] = ["dateMismatch=\(mismatches)/4096"]
        let roots = [FileManager.default.temporaryDirectory,
                     FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]]
        for (number, parent) in roots.enumerated() {
            let directory = parent.appendingPathComponent("journal probe 猫-" + UUID().uuidString, isDirectory: true)
            try ToolBackupFiles.protect(directory)
            defer { try? FileManager.default.removeItem(at: directory) }
            let expected = directory.appendingPathComponent("deleting-synthetic.json")
            try ToolBackupFiles.write(Data("{}".utf8), to: expected)
            let listed = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            guard listed.count == 1, let actual = listed.first else { throw ToolBackupError.storage }
            observations.append("root\(number):url=\(actual == expected),path=\(actual.standardizedFileURL.path == expected.standardizedFileURL.path),resolved=\(actual.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path)")
        }
        journalIdentityProbe = observations.joined(separator: " ")
    }
    static func make() async throws -> AppRecordFixture {
        let cacheURL = AppRecordDataset.support.appendingPathComponent("cache-read-probe.json")
        let small = Data("{}".utf8), large = Data("{\"pending\":\"longer replacement\"}".utf8)
        try ToolBackupFiles.write(small, to: cacheURL)
        guard try ToolBackupFiles.read(cacheURL, maximum: 4096) == small else { throw ToolBackupError.storage }
        try ToolBackupFiles.write(large, to: cacheURL)
        var cached = cacheURL
        cached.setTemporaryResourceValue(small.count, forKey: .fileSizeKey)
        guard try ToolBackupFiles.read(cached, maximum: 4096) == large else { throw ToolBackupError.storage }
        try ToolBackupFiles.write(small, to: cacheURL)
        guard try ToolBackupFiles.read(cacheURL, maximum: 4096) == small else { throw ToolBackupError.storage }
        try FileManager.default.removeItem(at: cacheURL)
        // Unknown or incomplete stores never authorize replacing a device.
        preparationPhase = "空でない・不正なデータの保護"
        let vetURL = AppRecordDataset.directory("VeterinaryVisits").appendingPathComponent("state.json")
        try ToolBackupFiles.write(Data("{\"schema\":99,\"visits\":[]}".utf8), to: vetURL)
        do { _ = try AppRecordDataset.isEmpty(); throw ToolBackupError.storage }
        catch ToolBackupError.invalid { }
        try FileManager.default.removeItem(at: vetURL.deletingLastPathComponent())
        preparationPhase = "猫情報の保護"
        let identityEncoder = JSONEncoder(); identityEncoder.dateEncodingStrategy = .iso8601
        let legacy = CatHouseholdIdentityState.legacyUnscoped(lifeReference: nil, curation: .empty)
        var unknown = legacy; unknown.schemaVersion = 99
        try ToolBackupFiles.write(identityEncoder.encode(unknown), to: AppRecordDataset.identityURL()!)
        do { _ = try AppRecordDataset.isEmpty(); throw ToolBackupError.storage }
        catch ToolBackupError.invalid { }
        var withDate = legacy
        withDate.legacyUnscoped?.lifeReference = CatLifeReference(kind: .birthday, date: CatLifeDate(date: Date())!)
        try ToolBackupFiles.write(identityEncoder.encode(withDate), to: AppRecordDataset.identityURL()!)
        guard try !AppRecordDataset.isEmpty() else { throw ToolBackupError.storage }
        try FileManager.default.removeItem(at: AppRecordDataset.identityURL()!)
        preparationPhase = "検査用認証"
        let origin = URL(string: "https://" + UUID().uuidString.lowercased() + ".app-record-fixture.invalid")!
        let configuration = ManagedPreservationConfiguration(isEnabled: true, origin: origin, membershipAudience: "app-record.fixture")
        let credential = ManagedPreservationSessionStore.Credential(token: String(repeating: "t", count: 43), ownerId: UUID().uuidString.lowercased(),
            expiresAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 3600))
        guard try ManagedPreservationSessionStore(origin: origin.absoluteString).save(credential, replacing: nil) else { throw ToolBackupError.invalid }
        preparationPhase = "同名別猫の端末写真の保護"
        let state = CatHouseholdIdentityState(mode: .profiled, profiles: [CatProfile(displayName: "同じ名前"), CatProfile(displayName: "同じ名前")], memberships: [], globalExcludedAssets: [], legacyUnscoped: nil).normalized()
        let profiles = state.profiles
        var local = state
        local.profiles[0].keyPhotoLocalIdentifier = "local-first-cat"
        local.profiles[0].photoAlbumLink = CatProfilePhotoAlbumLink(localIdentifier: "local-album", lastKnownAssetLocalIdentifiers: ["local-first-cat"])
        local.memberships = [CatAssetProfileMembership(assetLocalIdentifier: "local-first-cat", profileID: profiles[0].id, decision: .included)]
        local = local.normalized()
        var remote = state
        remote.profiles[0].displayName = "保存先で変えた名前"
        remote.profiles.append(CatProfile(displayName: profiles[0].displayName))
        for i in remote.profiles.indices {
            remote.profiles[i].keyPhotoLocalIdentifier = "foreign-device-photo"
            remote.profiles[i].photoAlbumLink = CatProfilePhotoAlbumLink(localIdentifier: "foreign-device-album", lastKnownAssetLocalIdentifiers: [])
        }
        remote = remote.normalized()
        let merged = try AppRecordDataset.preservingLocalPhotoLinks(remote, local: local)
        let withoutLocal = try AppRecordDataset.preservingLocalPhotoLinks(remote, local: nil)
        guard merged.profiles.first(where: { $0.id == profiles[0].id })?.displayName == "保存先で変えた名前",
              merged.profiles.first(where: { $0.id == profiles[0].id })?.keyPhotoLocalIdentifier == "local-first-cat",
              merged.profiles.first(where: { $0.id == profiles[0].id })?.photoAlbumLink == local.profiles[0].photoAlbumLink,
              merged.profiles.filter({ $0.id != profiles[0].id }).allSatisfy({ $0.keyPhotoLocalIdentifier == nil }),
              merged.memberships == local.memberships,
              withoutLocal.profiles.allSatisfy({ $0.keyPhotoLocalIdentifier == nil && $0.photoAlbumLink == nil }),
              withoutLocal.memberships.isEmpty else { throw ToolBackupError.storage }
        preparationPhase = "猫情報の準備"
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try ToolBackupFiles.write(encoder.encode(state), to: AppRecordDataset.identityURL()!)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.systemOrange.setFill(); context.cgContext.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }.jpegData(compressionQuality: 0.9)!
        preparationPhase = "うちの子の写真の準備"
        let showcaseDirectory = AppRecordDataset.directory("ShowcasePhotos")
        let showcaseName = UUID().uuidString + ".jpg"
        let showcase = ShowcasePhotoStore.Entry(scopeID: "", photoIdentifier: "fixture-owned-showcase",
                                                imageFileName: showcaseName, isPinned: true, isRestoredCopy: true)
        try AppRecordDataset.writeBackedUp(JSONEncoder().encode([showcase]), to: showcaseDirectory.appendingPathComponent("selected.json"))
        try AppRecordDataset.writeBackedUp(image, to: showcaseDirectory.appendingPathComponent(showcaseName))
        preparationPhase = "預けるときの準備"
        var plan = CareHandoffPlan()
        var photos: [String: Data] = [:]
        for profile in profiles {
            var cat = CareCat(); cat.name = profile.displayName; cat.profileID = profile.id.uuidString
            let name = UUID().uuidString + ".jpg"; cat.photoName = name; photos[name] = image
            plan.cats.append(cat)
        }
        plan.contact = "保存の検査用"
        try CareHandoffRepository(directory: AppRecordDataset.directory("CareHandoff")).commit(plan, newPhotos: photos)
        preparationPhase = "写真メモの準備"
        let noteStore = PhotoMemoryNoteStore.shared
        guard let note = try await noteStore.save(text: "保存した写真メモ", for: "fixture-local-only", expectedRevision: nil) else { throw ToolBackupError.invalid }
        let noteURL = AppRecordDataset.directory("PhotoMemoryNotes").appendingPathComponent("state.json")
        var noteState = try JSONSerialization.jsonObject(with: Data(contentsOf: noteURL)) as! [String: Any]
        var notes = noteState["notes"] as! [String: [String: Any]]
        notes["fixture-local-only"]!["photoFile"] = note.id.uuidString + ".jpg"; noteState["notes"] = notes
        try ToolBackupFiles.write(JSONSerialization.data(withJSONObject: noteState), to: noteURL)
        try ToolBackupFiles.write(image, to: noteURL.deletingLastPathComponent().appendingPathComponent(note.id.uuidString + ".jpg"))
        return AppRecordFixture(configuration: configuration, server: AppRecordFixtureServer(), profiles: profiles)
    }
}

@MainActor
struct AppRecordPersistenceFixtureView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var backgroundProbe = AppRecordSaveLifetime.system()
    @State private var fixture: AppRecordFixture?
    @State private var result = ""
    @State private var counts = ""
    @State private var switching = false
    var body: some View {
        Group {
            if let fixture { AppRecordFixtureContent(fixture: fixture, result: result, counts: counts, switchDevice: { Task { await secondDevice() } }) }
            else {
                VStack {
                    Text(result.isEmpty ? "自動保存の検査を準備中…" : result)
                    if !AppRecordFixture.measurementSummary.isEmpty {
                        Text(AppRecordFixture.measurementSummary).accessibilityIdentifier("autosave-measurements")
                    }
                    if !AppRecordFixture.journalIdentityProbe.isEmpty {
                        Text(AppRecordFixture.journalIdentityProbe).accessibilityIdentifier("journal-identity-probe")
                    }
                }
            }
        }
        .disabled(switching)
        .onChange(of: scenePhase) { _, phase in
            if CommandLine.arguments.contains("--app-records-background-probe") {
                backgroundProbe.setForeground(phase == .active)
            }
        }
        .task {
            if CommandLine.arguments.contains("--app-records-rebind-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyDestinationRebind()
                    result = "保存先を切り替えて保存済みまで確認しました"
                } catch { result = "保存先切り替えの検査失敗: " + AppRecordFixture.preparationPhase }
                return
            }
            if CommandLine.arguments.contains("--app-records-efficiency-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyEfficientAutomaticSave()
                    fixture = probe
                    try await probe.verifyResponsiveSaveAndPause { result = "保存中の停止を確認できます" }
                    result = "保存の回数・片づけの分離・編集の集約を確認しました"
                } catch { result = "効率の検査失敗: " + AppRecordFixture.preparationPhase }
                return
            }
            if CommandLine.arguments.contains("--app-records-partial-revision-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyPartialSaveAndSignOut(checkRemoteRevision: true)
                    result = "partial-revision OK: \(AppRecordFixture.preparationPhase)"
                } catch { result = "partial-revision FAIL: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-partial-signout-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyPartialSaveAndSignOut()
                    result = "写真の一部を保存し、サインアウトで自動保存を止めました"
                } catch { result = "一部保存とサインアウトの検査失敗: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-session-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifySettingsSessionInterference()
                    result = "自動保存の照会干渉と一項目の計測を確認しました"
                } catch { result = "照会干渉の検査失敗: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-background-probe") {
                await backgroundProbe.run {
                    result = "background probe ready"
                    do {
                        try await Task.sleep(for: .seconds(8))
                        result = UIApplication.shared.applicationState == .background
                            ? "background probe completed in background" : "background probe missed background"
                    } catch { result = "background probe cancelled" }
                }
                return
            }
            if CommandLine.arguments.contains("--app-records-photo-interruption-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyRepeatedPhotoInterruption()
                    result = "45MBの中断再開と写真の再送なしを確認しました"
                } catch { result = "中断再開の検査に失敗: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-metadata-batch-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyMetadataBatchResume()
                    result = "集約保存・中断再開・復元を確認しました"
                } catch { result = "集約保存の検査に失敗: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-capacity-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyPartitionedMigrationAndRestore()
                    result = "容量対応・旧形式の移行・写真とメモの復元を確認しました"
                } catch { result = "容量の検査に失敗: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-cleanup-probe") {
                do {
                    let probe = try await AppRecordFixture.make()
                    try await probe.verifyCleanupFailureAndAutomaticResume()
                    result = "保存完了・中断の区別と自動再開を確認しました"
                } catch { result = "整理の再開検査に失敗: \(AppRecordFixture.preparationPhase)" }
                return
            }
            if CommandLine.arguments.contains("--app-records-journal-probe") {
                do {
                    try AppRecordFixture.verifyDeletionJournalRoundTrip()
                    result = "途中の整理記録を読み直しました"
                } catch { result = "途中の整理記録を読み直せませんでした: \(AppRecordFixture.preparationPhase)" }
                return
            }
            do {
                let prepared = try await AppRecordFixture.make()
                if CommandLine.arguments.contains("--app-records-opening-usage-ui") {
                    await prepared.server.enableProductUsageFixture()
                    await prepared.server.useUninterruptedMetadataBatches()
                    fixture = prepared
                    return
                }
                if CommandLine.arguments.contains("--app-records-observation-ui") {
                    await prepared.persistence.enable()
                    guard prepared.persistence.title == NSLocalizedString("保存済み", comment: "") else { throw ToolBackupError.storage }
                    await prepared.server.simulateAccountReadFailure()
                    _ = try prepared.installRenewableFixtureCredential(expired: CommandLine.arguments.contains("--app-records-expired-session"))
                    fixture = prepared
                    return
                }
                // 11/24 (autosave flow): the screens before saving starts.
                if let state = AutoSaveFixturePlus.state {
                    switch state {
                    case "p01", "signed-out-no-plus", "signed-out-plus":
                        let signedOut = try prepared.signedOutCopy(staleSettings: state == "p01")
                        fixture = signedOut
                        return
                    case "link-conflict", "linked-after-purchase":
                        try await prepared.useUnlinkedPlus(conflict: state == "link-conflict")
                    default: break
                    }
                }
                if CommandLine.arguments.contains("--app-records-settings-conflict") {
                    await prepared.server.simulateArchiveListingConflict()
                }
                fixture = prepared; prepared.persistence.setActive(true)
            }
            catch { result = "検査準備失敗: \(AppRecordFixture.preparationPhase)" }
            while !Task.isCancelled {
                if let fixture { let (_, photos) = await fixture.server.counts(); counts = "写真の送信 \(photos)回" }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
    private func secondDevice() async {
        guard let previous = fixture else { return }
        switching = true; defer { switching = false }
        previous.persistence.setActive(false)
        let oldRoot = AppRecordDataset.support
        var phase = "元記録を読む"
        var target: AppRecordFixture?
        do {
            let old = try Data(contentsOf: oldRoot.appendingPathComponent("CareHandoff/plan.json"))
            phase = "新端末へ切替"
            try AppRecordDataset.nextFixtureDevice()
            let next = AppRecordFixture(configuration: previous.configuration, server: previous.server, profiles: previous.profiles)
            target = next
            phase = "復元を実行"
            await next.persistence.enable()
            phase = "通常ストアの件数を照合"
            guard try Data(contentsOf: oldRoot.appendingPathComponent("CareHandoff/plan.json")) == old,
                  CareHandoffStore.shared.plan.cats.count == 2,
                  try await PhotoMemoryNoteStore.shared.records().count == 1 else { throw ToolBackupError.invalid }
            let records = try await PhotoMemoryNoteStore.shared.records()
            phase = "復元した添付写真を照合"
            guard let first = records.first, let photo = try await PhotoMemoryNoteStore.shared.photoURL(for: first.id),
                  FileManager.default.fileExists(atPath: photo.path) else { throw ToolBackupError.invalid }
            phase = "猫情報のバックアップと旧日付を照合"
            let identityURL = AppRecordDataset.identityURL()!
            let originalIdentity = try ToolBackupFiles.read(identityURL, maximum: 8 * 1024 * 1024)
            let reference = CatLifeReference(kind: .birthday, date: CatLifeDate(date: Date(timeIntervalSince1970: 1_000_000_000))!)
            let legacy = CatHouseholdIdentityState.legacyUnscoped(lifeReference: reference, curation: .empty)
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            try AppRecordDataset.writeBackedUp(encoder.encode(legacy), to: identityURL)
            let identityStore = try CatHouseholdIdentityStore(stateURL: identityURL)
            for old in [nil, CatLifeReference(kind: .birthday, date: CatLifeDate(date: .now)!)] {
                let loaded = try await identityStore.loadOrMigrate(legacyLifeReference: old, legacyCuration: .empty)
                guard loaded.legacyUnscoped?.lifeReference == reference else { throw ToolBackupError.storage }
            }
            var freshIdentity = identityURL; freshIdentity.removeAllCachedResourceValues()
            guard try freshIdentity.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == false else { throw ToolBackupError.storage }
            try FileManager.default.removeItem(at: identityURL)
            do { _ = try AppRecordDataset.fingerprint(); throw ToolBackupError.storage }
            catch ToolBackupError.invalid { }
            do { _ = try await identityStore.load(); throw ToolBackupError.storage }
            catch ToolBackupError.invalid { }
            try originalIdentity.write(to: identityURL, options: [.atomic, .completeFileProtection])
            phase = "転送準備の欠落から再開"
            try await next.persistence.verifyMissingStagingRecovery()
            // The save just checked can leave its older snapshot being tidied;
            // the fence check reads the archive, so let that finish first
            // (run 42556129520 stopped here with a conflict, most likely that).
            await next.persistence.finishCleanupForFixture()
            phase = "入力中の復元・公開直前の保護"
            try await next.persistence.verifyEditingPublicationFences()
            fixture = next; next.persistence.setActive(true)
            result = "自動復元・通常画面・元記録保全を確認"
        } catch {
            // Keep the failing fixture stage visible without raw error details:
            // only the error's type and, for preservation, its fixed support code.
            let code = (error as? ManagedPreservationError).map { " " + $0.preservationSupportCode } ?? ""
            let kind = "\(type(of: error))" + code
            result = "自動復元の検査失敗: \(phase) / \(target?.persistence.title ?? "") / \(target?.persistence.detail ?? "") / \(kind)"
        }
    }
}

private enum AppRecordFixtureRoute: Hashable { case settings, care }
private enum AppRecordFixturePresentation: String, Identifiable {
    case draft, tools
    var id: String { rawValue }
}

@MainActor
private struct AppRecordFixtureContent: View {
    let fixture: AppRecordFixture
    let result: String
    let counts: String
    let switchDevice: () -> Void
    @State private var path = NavigationPath()
    // The next save check may replace the restore title between XCTest polls.
    // Retain that event only for a new dataset in the draft protection fixture.
    @State private var draftStartGeneration: UUID?
    @State private var draftRestoreTitle: String?
    @State private var presentation: AppRecordFixturePresentation?
    @ObservedObject private var persistence: AppRecordPersistence
    init(fixture: AppRecordFixture, result: String, counts: String, switchDevice: @escaping () -> Void) {
        self.fixture = fixture; self.result = result; self.counts = counts; self.switchDevice = switchDevice
        persistence = fixture.persistence
    }
    var body: some View {
        NavigationStack(path: $path) {
            List {
                Text(persistence.title).accessibilityIdentifier("app-record-fixture-status")
                if let baseline = draftStartGeneration, baseline != persistence.datasetGeneration,
                   let draftRestoreTitle {
                    Text(draftRestoreTitle).accessibilityIdentifier("draft-restore-completed")
                }
                // Why a save is waiting, so a failed UI check can say it.
                if let detail = persistence.detail {
                    Text(detail).accessibilityIdentifier("app-record-fixture-detail")
                }
                Text(counts).accessibilityIdentifier("app-record-fixture-photo-count")
                if !result.isEmpty { Text(result).accessibilityIdentifier("app-record-fixture-result") }
                if !AppRecordFixture.measurementSummary.isEmpty {
                    Text(AppRecordFixture.measurementSummary).lineLimit(1).accessibilityIdentifier("autosave-measurements")
                }
                NavigationLink("保存・復元", value: AppRecordFixtureRoute.settings)
                    .accessibilityIdentifier("review-backup-entry")
                NavigationLink("預けるとき", value: AppRecordFixtureRoute.care)
                NavigationLink("写真メモ", value: MemoriesRoute.memoryNotes)
                Button("入力中の復元を検査") {
                    draftStartGeneration = persistence.datasetGeneration
                    draftRestoreTitle = nil
                    presentation = .draft
                }
                    .accessibilityIdentifier("app-record-open-draft")
                Button("通常のツール画面") { presentation = .tools }
                    .accessibilityIdentifier("app-record-open-tools")
                Button("別端末での自動復元を検査", action: switchDevice).disabled(persistence.busy || persistence.title != NSLocalizedString("保存済み", comment: ""))
            }.navigationTitle("自動保存の検査")
                .navigationDestination(for: AppRecordFixtureRoute.self) { route in
                    switch route {
                    case .settings: AppRecordSettingsView(configuration: fixture.configuration, client: fixture.authenticationClient(), persistence: persistence)
                    case .care: CareHandoffView(profiles: [], unregisteredPhotos: [], store: .shared, reuseStore: .shared)
                    }
                }
                .navigationDestination(for: MemoriesRoute.self) { route in
                    switch route {
                    case .memoryNotes: PhotoMemoryNotesListView(photos: [], store: .shared, openPhotos: {})
                    case let .memoryNote(id): PhotoMemoryNoteDetailView(recordID: id, photos: [], store: .shared)
                    case let .memoryNotePhoto(id):
                        PhotoMemoryNotePhotoDestination(recordID: id, photos: [], store: .shared) { _ in Text("元写真なし") }
                    default: Text("検査対象外")
                    }
                }
        }.id(persistence.datasetGeneration)
            .onReceive(persistence.$title) { title in
                if draftStartGeneration != nil, title == NSLocalizedString("復元しました", comment: "") {
                    draftRestoreTitle = title
                }
            }
            .fullScreenCover(item: $presentation) { screen in
                switch screen {
                case .draft: NavigationStack { AppRecordDraftProtectionFixture(fixture: fixture) }
                case .tools: AppStoreScreenshotFixtureRootView(photoAccess: false)
                }
            }
    }
}

@MainActor
private struct AppRecordDraftProtectionFixture: View {
    let fixture: AppRecordFixture
    @ObservedObject private var persistence: AppRecordPersistence
    @State private var record: PhotoMemoryNoteRecord?
    init(fixture: AppRecordFixture) { self.fixture = fixture; persistence = fixture.persistence }
    var body: some View {
        Group {
            if let record {
                PhotoMemoryNoteEditor(record: record, photo: nil, store: .shared, onSaved: {})
                    .safeAreaInset(edge: .bottom) {
                        VStack {
                            Text(persistence.title).accessibilityIdentifier("draft-protection-status")
                            Button("別端末の変更を受信") {
                                Task {
                                    do { try await fixture.server.advanceHeadRevision(); await persistence.retry() }
                                    catch { }
                                }
                            }
                        }.padding(8).background(.regularMaterial)
                    }
            } else { ProgressView() }
        }
        .task { record = try? await PhotoMemoryNoteStore.shared.records().first }
    }
}
#endif
