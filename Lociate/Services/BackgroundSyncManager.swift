import BackgroundTasks
import Foundation
import SwiftData

@MainActor
@Observable
final class BackgroundSyncManager {
    static let taskIdentifier = "app.lociate.ios.sync"

    private let container: ModelContainer
    private let syncService: SyncService
    private let audioSyncService: AudioSyncService
    private let authService: AuthService
    private let audioCacheManager: AudioCacheManager

    @ObservationIgnored private var lastSyncTime: Date?
    private let minimumSyncInterval: TimeInterval = 15 * 60 // 15 minutes

    /// - Parameter container: The container the UI uses. Opening a second one on the same
    ///   file would skip the migration plan and hide each side's changes from the other.
    init(
        container: ModelContainer,
        authService: AuthService,
        audioCacheManager: AudioCacheManager? = nil
    ) {
        let store = SyncStoreProvider(container: container)
        self.container = container
        self.syncService = SyncService(store: store)
        self.audioSyncService = AudioSyncService(store: store)
        self.authService = authService
        self.audioCacheManager = audioCacheManager ?? AudioCacheManager()
    }

    // MARK: - Background Task Registration

    func registerBackgroundTask() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.taskIdentifier,
            using: .main
        ) { [weak self] task in
            guard let bgTask = task as? BGAppRefreshTask else { return }
            MainActor.assumeIsolated {
                self?.handleBackgroundRefresh(bgTask)
            }
        }
    }

    func scheduleBackgroundSync() {
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: minimumSyncInterval)

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Background task scheduling may fail in certain conditions
        }
    }

    // MARK: - Sync Triggers

    /// Called when app enters foreground via scenePhase change.
    func syncOnForeground() {
        guard shouldSync() else { return }
        Task {
            await performFullSync()
        }
    }

    /// Called after a new locus is created.
    func syncAfterCreation() {
        guard authService.isAuthenticated else { return }
        Task {
            await syncService.uploadPendingLoci()
            await audioSyncService.uploadPendingAudio()
        }
    }

    // MARK: - Full Sync

    func performFullSync() async {
        guard authService.isAuthenticated else { return }

        // Upload first, then download
        await syncService.uploadPendingLoci()
        await syncService.downloadRemoteLoci()

        // Audio sync after loci are in sync. An upload adds the path to the row, which
        // then has to be pushed as well.
        await audioSyncService.uploadPendingAudio()
        await syncService.uploadPendingLoci()
        await audioSyncService.downloadMissingAudio()

        // Clean up audio cache if over limit
        audioCacheManager.cleanupIfNeeded(modelContext: container.mainContext)

        lastSyncTime = Date()
    }

    // MARK: - Private

    private func shouldSync() -> Bool {
        guard authService.isAuthenticated else { return false }

        if let lastSync = lastSyncTime {
            return Date().timeIntervalSince(lastSync) >= minimumSyncInterval
        }

        return true
    }

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        scheduleBackgroundSync() // Schedule next refresh

        let syncTask = Task {
            await performFullSync()
            task.setTaskCompleted(success: !Task.isCancelled)
        }

        task.expirationHandler = {
            syncTask.cancel()
        }
    }
}
