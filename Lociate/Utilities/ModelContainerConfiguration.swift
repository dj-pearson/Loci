import Foundation
import os.log
import SwiftData

enum ModelContainerConfiguration {
    static let appGroupIdentifier = "group.app.lociate.ios"

    private static let logger = Logger(subsystem: "app.lociate.ios", category: "ModelContainer")

    static let schema = Schema(versionedSchema: LociateSchemaV2.self)

    private static let openedVersionKey = "store_schema_version"

    enum StoreError: Error {
        /// The app has not yet opened (and so migrated) the store at this version.
        case notYetOpenedByApp
    }

    /// The app's container. This is the only place that migrates the store.
    static func production() throws -> ModelContainer {
        let container = try makeContainer(configuration: productionConfiguration())
        // US-184: Exclude sensitive local data from iCloud/iTunes backups.
        // Voice notes, transcripts, and household invite codes should not
        // leave the device unless the user explicitly opts in via sync.
        applyBackupExclusionToStorageDirectories()
        UserDefaults(suiteName: appGroupIdentifier)?
            .set(LociateMigrationPlan.currentVersionLabel, forKey: openedVersionKey)
        return container
    }

    /// The widget's container. An extension has little memory and can be killed at any
    /// moment, so it must not run a migration: it waits until the app has opened the
    /// store at the current version.
    static func forWidget() throws -> ModelContainer {
        let openedVersion = UserDefaults(suiteName: appGroupIdentifier)?.string(forKey: openedVersionKey)
        guard openedVersion == LociateMigrationPlan.currentVersionLabel else {
            throw StoreError.notYetOpenedByApp
        }
        return try makeContainer(configuration: productionConfiguration())
    }

    /// Every on-disk container goes through here so they all share one migration plan.
    static func makeContainer(configuration: ModelConfiguration) throws -> ModelContainer {
        try ModelContainer(
            for: schema,
            migrationPlan: LociateMigrationPlan.self,
            configurations: [configuration]
        )
    }

    /// Renames the store so the next `production()` starts empty. Recordings are untouched.
    static func setStoreAside() throws {
        let label = String(Int(Date().timeIntervalSince1970))
        try StoreFiles.setAside(storeAt: productionConfiguration().url, label: label)
    }

    private static func productionConfiguration() -> ModelConfiguration {
        // SwiftData *traps* rather than throwing when the App Group entitlement is
        // missing — "Unable to find App Group Container in Entitlements" — so the
        // `throws` on this function cannot catch it and the enclosing do/catch in
        // LociateApp is no help. Availability has to be probed first.
        //
        // The entitlement is absent from any build that is not signed with it, which
        // is exactly what CODE_SIGNING_ALLOWED=NO produces in CI; that aborted the
        // unit tests before a single one ran.
        let groupIsAvailable = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) != nil

        if groupIsAvailable {
            return ModelConfiguration(
                "Lociate",
                schema: schema,
                isStoredInMemoryOnly: false,
                groupContainer: .identifier(appGroupIdentifier)
            )
        } else {
            // The widget reads this store through the App Group, so falling back to a
            // local one means the widget cannot see the user's loci. That must never
            // happen in a signed build — log it loudly rather than refusing to launch.
            logger.error(
                "App Group \(appGroupIdentifier, privacy: .public) is unavailable; using a local store. The widget will not see this data."
            )
            return ModelConfiguration(
                "Lociate",
                schema: schema,
                isStoredInMemoryOnly: false
            )
        }
    }

    /// US-184: Flags the app's Documents directory (audio files) and App
    /// Group container (SwiftData store) as excluded from device backups.
    /// Idempotent — safe to call on every cold start.
    static func applyBackupExclusionToStorageDirectories() {
        let fileManager = FileManager.default
        var directories: [URL] = []

        directories.append(URL.documentsDirectory)
        if let group = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) {
            directories.append(group)
        }

        for directory in directories {
            var url = directory
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? url.setResourceValues(resourceValues)
        }
    }

    static func preview() throws -> ModelContainer {
        let configuration = ModelConfiguration(
            "LociatePreview",
            schema: schema,
            isStoredInMemoryOnly: true
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
