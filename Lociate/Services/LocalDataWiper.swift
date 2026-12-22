import Foundation
import SwiftData
import WidgetKit

/// Removes the user's data from this phone after their account has been deleted.
///
/// Each step runs even if an earlier one failed: the account is gone, so whatever can be
/// removed should be.
@MainActor
struct LocalDataWiper {
    /// Kept from launch to launch and about the user. Choices about the app, such as
    /// quiet hours, stay.
    private static let defaultsKeys = [
        "loci_recording_drafts",
        "loci_alerted_at",
        "loci_deferred_alerts",
        "loci_geofence_last_place",
    ]
    private static let defaultsPrefixes = ["loci_edited_transcription_", "loci_pending_profile_"]
    private static let widgetKeys = ["widget_last_latitude", "widget_last_longitude", "widget_is_premium"]

    let container: ModelContainer
    var documentsDirectory: URL = .documentsDirectory
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory
    var defaults: UserDefaults = .standard
    var widgetDefaults = UserDefaults(suiteName: ModelContainerConfiguration.appGroupIdentifier)
    var keychain = KeychainService.store

    func wipe() {
        deleteNotes()
        deleteFiles()
        deleteSettings()
        // The recordings it protected are gone, and the next one gets a new key.
        try? keychain.delete(KeychainItemID(service: nil, account: KeychainService.audioEncryptionKey))
        try? keychain.delete(KeychainItemID(service: KeychainService.authService, account: nil))
        // Refreshes geofences and pending alerts. Not a change to sync.
        NotificationCenter.default.post(
            name: .lociDidChange, object: nil, userInfo: [Notification.isFromSyncKey: true]
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func deleteNotes() {
        let context = container.mainContext
        do {
            try deleteAll(Locus.self, in: context)
            try deleteAll(UserProfile.self, in: context)
            try deleteAll(Household.self, in: context)
            try deleteAll(HouseholdMember.self, in: context)
            try deleteAll(AuditLogEntry.self, in: context)
            try context.save()
        } catch {
            context.rollback()
            CrashReportingService.capture(error, context: ["operation": "wipe_store"])
        }
        // Stores that would not open are renamed, and still hold notes.
        for configuration in container.configurations {
            StoreFiles.deleteStoresSetAside(nextTo: configuration.url)
        }
    }

    private func deleteAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) throws {
        for object in try context.fetch(FetchDescriptor<T>()) {
            context.delete(object)
        }
    }

    private func deleteFiles() {
        let fileManager = FileManager.default
        // Earlier versions kept recordings in a folder of their own.
        for directory in [documentsDirectory, documentsDirectory.appendingPathComponent("audio", isDirectory: true)] {
            let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == AppConstants.Audio.fileExtension {
                try? fileManager.removeItem(at: file)
            }
        }
        AudioEncryptionService.cleanupTempFiles()
        let temporary = (try? fileManager.contentsOfDirectory(
            at: temporaryDirectory, includingPropertiesForKeys: nil
        )) ?? []
        for item in temporary where item.lastPathComponent.hasPrefix("loci-export-") {
            try? fileManager.removeItem(at: item)
        }
    }

    private func deleteSettings() {
        for key in defaults.dictionaryRepresentation().keys
        where Self.defaultsKeys.contains(key) || Self.defaultsPrefixes.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
        for key in Self.widgetKeys {
            widgetDefaults?.removeObject(forKey: key)
        }
    }
}
