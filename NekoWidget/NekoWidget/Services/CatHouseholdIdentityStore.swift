import Darwin
import Foundation

enum CatHouseholdIdentityStoreError: LocalizedError {
    case unsupportedSchema(Int)
    case missingState
    case lockUnavailable(Int32)
    case cannotCreateTemporaryFile(Int32)
    case atomicCommitFailed(Int32)
    case securityAttributesUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema:
            NSLocalizedString("猫の名前と日付を読み込めません。App Storeでアプリを最新にしてください。", comment: "")
        case .missingState:
            NSLocalizedString("猫の名前と日付がまだありません。", comment: "")
        case .lockUnavailable, .cannotCreateTemporaryFile, .atomicCommitFailed,
             .securityAttributesUnavailable:
            NSLocalizedString("猫の名前と日付を保存できませんでした。もう一度お試しください。", comment: "")
        }
    }
}

/// Atomic identity snapshots in the legacy App Group or the active app dataset.
actor CatHouseholdIdentityStore {
    static let filename = "cat-household-identity.json"

    private let stateURL: URL
    private let lockURL: URL

    init(
        stateURL: URL? = CatHouseholdIdentityStore.defaultStateURL()
    ) throws {
        guard let stateURL else {
            throw NekoWidgetError.appGroupUnavailable(SharedContainer.appGroupIdentifier)
        }
        self.stateURL = stateURL
        self.lockURL = stateURL
            .deletingPathExtension()
            .appendingPathExtension("lock")
    }

    nonisolated static func defaultStateURL() -> URL? {
#if os(iOS)
        return AppRecordDataset.identityURL()
#else
        return SharedContainer.containerURL?.appendingPathComponent(filename)
#endif
    }

    /// Returns nil before the first migration. Unsupported newer state is
    /// rejected rather than normalized down to a schema this build understands.
    func load() throws -> CatHouseholdIdentityState? {
        try snapshot().map(decode)
    }

    /// Creates or reconciles the compatibility state without modifying the
    /// Build 13 settings or curation files. Repeating the same call is a true
    /// no-op: it does not rewrite the file or advance the revision.
    func loadOrMigrate(
        legacyLifeReference: CatLifeReference?,
        legacyCuration: CatCandidateCurationState,
        at date: Date = .now
    ) throws -> CatHouseholdIdentityState {
        try updating { current in
            guard let current else {
                let initial = CatHouseholdIdentityState.legacyUnscoped(
                    lifeReference: legacyLifeReference,
                    curation: legacyCuration,
                    at: date
                )
                return (initial, true)
            }

            let reconciled = current.reconcilingLegacyUnscoped(
                lifeReference: usesLiveDataset ? current.legacyUnscoped?.lifeReference : legacyLifeReference,
                curation: legacyCuration,
                at: date
            )
            guard reconciled != current else { return (current, false) }
            let committed = try CatHouseholdIdentityRevisionPolicy.committing(
                reconciled,
                replacing: current,
                expectedMutationRevision: current.mutationRevision,
                at: date
            )
            return (committed, true)
        }
    }

    /// Compare-and-swap commit. The caller mutates a loaded value without
    /// changing its revision, then supplies that revision here. The store reads
    /// the original bytes again at commit and rejects a stale caller.
    func save(
        _ proposed: CatHouseholdIdentityState,
        expectedMutationRevision: Int,
        at date: Date = .now
    ) throws -> CatHouseholdIdentityState {
        try updating { current in
            guard proposed.schemaVersion >= 1,
                  proposed.schemaVersion <= CatHouseholdIdentityState.currentSchemaVersion else {
                throw CatHouseholdIdentityStoreError.unsupportedSchema(
                    proposed.schemaVersion
                )
            }
            guard let current else {
                throw CatHouseholdIdentityStoreError.missingState
            }
            let committed = try CatHouseholdIdentityRevisionPolicy.committing(
                proposed,
                replacing: current,
                expectedMutationRevision: expectedMutationRevision,
                at: date
            )
            return (committed, true)
        }
    }

    nonisolated static func hasRequiredFileSecurity(at url: URL) -> Bool {
        CatHouseholdIdentityProtectedFile.hasRequiredSecurity(at: url)
    }

    /// A writer finishes and protects a temporary inode before renaming it.
    /// Reading through an open file sees one complete generation. Only legacy
    /// files missing attributes need the writer lock for repair.
    private func snapshot() throws -> Data? {
#if os(iOS)
        try AppRecordDataset.requirePreviouslyPresentManifest("CatIdentity/state.json", at: stateURL)
#endif
        guard let bytes = try readBytes() else { return nil }
        if !Self.hasRequiredFileSecurity(at: stateURL) {
            try withExclusiveLock {
                try SuspensionSafeFileLock.checkExpiration()
                try CatHouseholdIdentityProtectedFile.enforceSecurity(on: stateURL)
            }
        }
        return bytes
    }

    private func readBytes() throws -> Data? {
        do { return try Data(contentsOf: stateURL) }
        catch where SharingFileReadFailureClassifier.disposition(error) == .missing { return nil }
    }

    private func decode(_ bytes: Data) throws -> CatHouseholdIdentityState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            CatHouseholdIdentityState.self,
            from: bytes
        )
        guard decoded.schemaVersion >= 1,
              decoded.schemaVersion <= CatHouseholdIdentityState.currentSchemaVersion else {
            throw CatHouseholdIdentityStoreError.unsupportedSchema(decoded.schemaVersion)
        }
        // 11/20: a plain load never writes. Normalization is applied in
        // memory; the next real commit stores it. A file read by an older
        // build keeps its bytes (and anything this build cannot see).
        return decoded.normalized()
    }

    private var usesLiveDataset: Bool {
#if os(iOS)
        AppRecordDataset.liveIdentityPolicy(stateURL)
#else
        false
#endif
    }

    /// Decode, normalize and encode outside the flock. Older writers still
    /// use this same lock and rename, so compare their exact bytes at commit.
    private func updating(
        _ edit: (CatHouseholdIdentityState?) throws -> (state: CatHouseholdIdentityState, changed: Bool)
    ) throws -> CatHouseholdIdentityState {
        for _ in 0..<3 {
            let original = try snapshot()
            let result = try edit(original.map(decode))
            guard result.changed else { return result.state }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(result.state)
            let committed = try commit(data, replacing: original)
            if committed {
                NotificationCenter.default.post(name: Notification.Name("neko.app-records.committed.v1"), object: stateURL)
                return result.state
            }
        }
        throw CatHouseholdIdentityStoreError.lockUnavailable(EAGAIN)
    }

    private func commit(_ data: Data, replacing original: Data?) throws -> Bool {
        try withExclusiveLock {
#if os(iOS)
            AppRecordDataset.writeLock.lock()
            defer { AppRecordDataset.writeLock.unlock() }
            try AppRecordDataset.requireWritable(stateURL)
#endif
            guard try readBytes() == original else { return false }
            try SuspensionSafeFileLock.checkExpiration()
            try CatHouseholdIdentityProtectedFile.write(data, to: stateURL)
            return true
        }
    }

    private func withExclusiveLock<Value>(
        _ operation: () throws -> Value
    ) throws -> Value {
        let directory = lockURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let descriptor = Darwin.open(
            lockURL.path,
            O_CREAT | O_RDWR,
            S_IRUSR | S_IWUSR
        )
        guard descriptor >= 0 else {
            throw CatHouseholdIdentityStoreError.lockUnavailable(Darwin.errno)
        }
        defer { Darwin.close(descriptor) }
        return try SuspensionSafeFileLock.withExclusive(descriptor, failure: CatHouseholdIdentityStoreError.lockUnavailable) {
            try CatHouseholdIdentityProtectedFile.enforceSecurity(on: lockURL)
            return try operation()
        }
    }
}

/// Crash-safe writer for local identity metadata. Security attributes are
/// validated on the temporary inode before the one atomic rename commit point.
private enum CatHouseholdIdentityProtectedFile {
    private static let temporaryPrefix = ".cat-household-identity-secure-"

    static func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        cleanupStaleTemporaryFiles(in: directory)

        let temporary = directory.appendingPathComponent(
            temporaryPrefix + UUID().uuidString,
            isDirectory: false
        )
        do {
            let descriptor = Darwin.open(
                temporary.path,
                O_CREAT | O_EXCL | O_WRONLY,
                S_IRUSR | S_IWUSR
            )
            guard descriptor >= 0 else {
                throw CatHouseholdIdentityStoreError.cannotCreateTemporaryFile(
                    Darwin.errno
                )
            }
            Darwin.close(descriptor)
            try enforceSecurity(on: temporary)

            let handle = try FileHandle(forWritingTo: temporary)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }

            let renameResult = temporary.path.withCString { source in
                url.path.withCString { destination in
                    Darwin.rename(source, destination)
                }
            }
            guard renameResult == 0 else {
                throw CatHouseholdIdentityStoreError.atomicCommitFailed(Darwin.errno)
            }

            // The inode was secured and synchronized before rename. Directory
            // fsync is best-effort after the commit and cannot make it ambiguous.
            let directoryDescriptor = Darwin.open(directory.path, O_RDONLY)
            if directoryDescriptor >= 0 {
                _ = Darwin.fsync(directoryDescriptor)
                Darwin.close(directoryDescriptor)
            }
#if DEBUG
            if !hasRequiredSecurity(at: url) {
                assertionFailure("Cat identity file lost its prevalidated attributes")
            }
#endif
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
    }

    static func enforceSecurity(on url: URL) throws {
#if os(iOS) || os(tvOS) || os(watchOS)
#if targetEnvironment(simulator)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
#else
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
#endif
#endif
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = excludedFromBackup(url)
        try mutableURL.setResourceValues(values)
        guard hasRequiredSecurity(at: url) else {
            throw CatHouseholdIdentityStoreError.securityAttributesUnavailable
        }
    }

    static func hasRequiredSecurity(at url: URL) -> Bool {
        var fresh = url; fresh.removeAllCachedResourceValues()
        guard let resourceValues = try? fresh.resourceValues(
            forKeys: [.isExcludedFromBackupKey]
        ), resourceValues.isExcludedFromBackup == excludedFromBackup(url) else { return false }
#if os(iOS) || os(tvOS) || os(watchOS)
#if targetEnvironment(simulator)
        return true
#else
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path
        ) else { return false }
        return (attributes[.protectionKey] as? FileProtectionType)
            == .completeUntilFirstUserAuthentication
#endif
#else
        return true
#endif
    }

    private static func excludedFromBackup(_ url: URL) -> Bool {
#if os(iOS)
        !AppRecordDataset.liveIdentityPolicy(url)
#else
        true
#endif
    }

    private static func cleanupStaleTemporaryFiles(in directory: URL) {
        let cutoff = Date().addingTimeInterval(-60 * 60)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        ) else { return }
        for file in files where file.lastPathComponent.hasPrefix(temporaryPrefix) {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            if let modifiedAt = values?.contentModificationDate, modifiedAt < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
