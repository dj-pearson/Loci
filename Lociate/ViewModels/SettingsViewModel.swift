import Foundation
import SwiftData

@MainActor
@Observable
final class SettingsViewModel {
    // MARK: - User Preferences

    // Stored properties that write through to UserDefaults. `@Observable` does not track
    // a property computed from UserDefaults, so rows that depend on one never refresh.
    //
    // Account state is deliberately absent: `AuthService` and `SubscriptionService` own
    // it, and a second copy here is how Settings came to show "Sign In" to signed-in users.

    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Keys.notificationsEnabled) }
    }

    var quietHoursStart: Date {
        didSet { defaults.set(quietHoursStart, forKey: Keys.quietHoursStart) }
    }

    var quietHoursEnd: Date {
        didSet { defaults.set(quietHoursEnd, forKey: Keys.quietHoursEnd) }
    }

    var lastSyncTimestamp: Date? {
        didSet { defaults.set(lastSyncTimestamp, forKey: Keys.lastSyncTimestamp) }
    }

    private enum Keys {
        static let notificationsEnabled = "loci_notifications_enabled"
        static let quietHoursStart = "loci_quiet_hours_start"
        static let quietHoursEnd = "loci_quiet_hours_end"
        static let lastSyncTimestamp = "loci_last_sync_timestamp"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        notificationsEnabled = defaults.bool(forKey: Keys.notificationsEnabled)
        quietHoursStart = defaults.object(forKey: Keys.quietHoursStart) as? Date ?? Self.todayAt(hour: 22)
        quietHoursEnd = defaults.object(forKey: Keys.quietHoursEnd) as? Date ?? Self.todayAt(hour: 7)
        lastSyncTimestamp = defaults.object(forKey: Keys.lastSyncTimestamp) as? Date
    }

    /// Today's date at `hour`:00 local time.
    ///
    /// Only the time-of-day is ever read from these values — the date part is
    /// discarded by the quiet-hours comparison — so falling back to midnight on the
    /// (unreachable) nil is harmless and avoids a force unwrap.
    private static func todayAt(hour: Int) -> Date {
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: Date())
        components.hour = hour
        components.minute = 0
        return calendar.date(from: components) ?? calendar.startOfDay(for: Date())
    }

    // MARK: - Storage

    var storageUsed: Int64 {
        let documentsURL = URL.documentsDirectory
        let fileManager = FileManager.default

        guard let enumerator = fileManager.enumerator(
            at: documentsURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var totalSize: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == AppConstants.Audio.fileExtension else { continue }
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalSize += Int64(size)
            }
        }
        return totalSize
    }

    /// Returns the device's available free space in bytes, or nil if unavailable.
    var deviceFreeSpace: Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage else {
            return nil
        }
        return capacity
    }

    /// Whether device storage is critically low (< 100 MB).
    var isStorageLow: Bool {
        guard let free = deviceFreeSpace else { return false }
        return free < AppConstants.lowStorageThresholdBytes
    }

    // MARK: - Actions

    /// Deletes audio files for all archived loci.
    func deleteArchivedAudio(modelContext: ModelContext) -> Int {
        let archivedPredicate = #Predicate<Locus> { $0.isArchived && $0.deletedAt == nil }
        let descriptor = FetchDescriptor<Locus>(predicate: archivedPredicate)
        guard let archivedLoci = try? modelContext.fetch(descriptor) else { return 0 }

        var deletedCount = 0

        for locus in archivedLoci {
            guard let fileURL = LocusRepository.audioURL(for: locus.audioFileURL),
                  FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            if (try? FileManager.default.removeItem(at: fileURL)) != nil {
                deletedCount += 1
            }
        }

        return deletedCount
    }

    /// Deletes recordings that no note refers to and that are at least a day old.
    /// Throws without deleting anything if the notes cannot be read.
    func clearCache(modelContext: ModelContext) throws -> Int {
        try StoreFiles.deleteOrphanedRecordings(
            in: URL.documentsDirectory,
            fileExtension: AppConstants.Audio.fileExtension
        ) {
            let loci = try modelContext.fetch(FetchDescriptor<Locus>())
            return Set(loci.map { ($0.audioFileURL as NSString).lastPathComponent })
        }
    }

    /// Runs `clearCache` and says what happened, for an alert.
    func clearCacheMessage(modelContext: ModelContext) -> String {
        do {
            let count = try clearCache(modelContext: modelContext)
            return String(localized: "\(count) audio file(s) deleted.")
        } catch {
            return String(localized: "Your notes could not be read, so nothing was deleted.")
        }
    }
}
