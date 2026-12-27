import Foundation

/// File-level operations on the note store and its recordings. Foundation only, so the
/// rules that decide what gets deleted can be tested without a device.
enum StoreFiles {
    /// SQLite keeps recent writes in sidecar files. They belong to one database file and
    /// must always move with it.
    private static let sidecarSuffixes = ["", "-wal", "-shm"]

    /// Renames a store that would not open, so a fresh one can be created in its place.
    /// Nothing is deleted. If any rename fails, the ones already done are undone.
    ///
    /// - Returns: The new location, or nil if there was no store file.
    @discardableResult
    static func setAside(storeAt url: URL, label: String) throws -> URL? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return nil }

        let baseName = url.deletingPathExtension().lastPathComponent
        let target = url.deletingLastPathComponent()
            .appendingPathComponent("\(baseName)-damaged-\(label)")
            .appendingPathExtension(url.pathExtension)

        var moved: [(from: URL, to: URL)] = []
        do {
            for suffix in sidecarSuffixes {
                let source = URL(fileURLWithPath: url.path + suffix)
                let destination = URL(fileURLWithPath: target.path + suffix)
                guard fileManager.fileExists(atPath: source.path) else { continue }
                try fileManager.moveItem(at: source, to: destination)
                moved.append((source, destination))
            }
        } catch {
            for move in moved.reversed() {
                try? fileManager.moveItem(at: move.to, to: move.from)
            }
            throw error
        }
        return target
    }

    /// Deletes every store `setAside` has renamed. Only for account deletion.
    static func deleteStoresSetAside(nextTo url: URL) {
        let prefix = "\(url.deletingPathExtension().lastPathComponent)-damaged-"
        let files = (try? FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil
        )) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Deletes recordings that no note refers to.
    ///
    /// `knownFileNames` is evaluated first and is allowed to throw: if the notes cannot
    /// be read, every recording would look like an orphan, so nothing is deleted. Files
    /// newer than `minimumAge` are kept as well, because a recording exists on disk
    /// before the note that owns it is saved.
    ///
    /// - Returns: How many files were deleted.
    static func deleteOrphanedRecordings(
        in directory: URL,
        fileExtensions: Set<String>,
        minimumAge: TimeInterval = 24 * 60 * 60,
        now: Date = Date(),
        knownFileNames: () throws -> Set<String>
    ) throws -> Int {
        let known = try knownFileNames()
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )

        var deletedCount = 0
        for file in contents where fileExtensions.contains(file.pathExtension) {
            guard !known.contains(file.lastPathComponent) else { continue }
            // An unreadable date counts as "too new": keeping a stray file is harmless.
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate,
                now.timeIntervalSince(modified) >= minimumAge else { continue }
            try FileManager.default.removeItem(at: file)
            deletedCount += 1
        }
        return deletedCount
    }
}
