import Darwin
import Foundation

/// The app and Photos extension share one bounded file in the local log directory.
enum GroupDeliveryFailureLog {
    static var file: URL? {
        SharedContainer.logsDirectoryURL?.appendingPathComponent("group-delivery/failures.json")
    }

    static func read(from url: URL?) -> [GroupDeliveryFailure] {
        guard let url, let entries = try? AtomicJSON.read([GroupDeliveryFailure].self, from: url) else { return [] }
        return Array(entries.suffix(20))
    }

    static func append(_ entry: GroupDeliveryFailure, to url: URL? = file) {
        update(at: url) { url in
            let entries = Array((read(from: url) + [entry]).suffix(20))
            try AtomicJSON.write(entries, to: url)
        }
    }

    static func clear() {
        update(at: file) { try FileManager.default.removeItem(at: $0) }
    }

    private static func update(at url: URL?, _ body: (URL) throws -> Void) {
        guard let url else { return }
        var directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            let fd = open(directory.appendingPathComponent("writer.lock").path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { return }
            defer { close(fd) }
            try SuspensionSafeFileLock.withExclusive(fd, failure: { NSError(domain: NSPOSIXErrorDomain, code: Int($0)) }) {
                try body(url)
            }
        } catch {
            // Diagnostics are best effort and must never change a delivery result.
        }
    }
}
