import Foundation
import SwiftData

/// Connects notes, regions and alerts for the life of the app.
///
/// Nothing here may depend on a view. When the user walks into a region iOS can start the
/// app in the background with no scene at all, and the alert has to come from that launch.
@MainActor
final class ProximityCoordinator {
    private let geofences: GeofenceManager
    private let notifications: NotificationService
    private var modelContext: ModelContext?
    private var observers: [any NSObjectProtocol] = []

    init(
        geofences: GeofenceManager,
        notifications: NotificationService,
        placeProvider: @escaping () -> GeofencePlan.Place?
    ) {
        self.geofences = geofences
        self.notifications = notifications

        geofences.placeProvider = placeProvider
        geofences.lociProvider = { [weak self] in self?.geofenceTargets() }
        geofences.onGeofenceEntry = { [weak self] id in self?.userEnteredRegion(of: id) }
        notifications.alertProvider = { [weak self] id in self?.activeLocus(id).map { LocusAlert(locus: $0, isMine: !$0.isReadOnly) } }
        notifications.onArchive = { [weak self] id in await self?.archive(id) }

        for name in [Notification.Name.lociDidChange, .alertSettingsDidChange] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDeferredAlerts()
                }
            })
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Gives access to the notes. Called at launch, and again if the store had to be reset.
    func attach(_ container: ModelContainer) {
        modelContext = container.mainContext
        geofences.requestRefresh()
    }

    func start() {
        geofences.start()
    }

    /// Account deletion, after the notes are gone. Notes that stay keep their regions.
    func forgetDeletedNotes() async {
        notifications.forgetDeletedNotes()
        await geofences.forgetDeletedNotes()
    }

    // MARK: - Notes

    private func geofenceTargets() -> [GeofenceTarget]? {
        let descriptor = FetchDescriptor<Locus>(predicate: #Predicate { !$0.isArchived && $0.deletedAt == nil })
        guard let loci = try? modelContext?.fetch(descriptor) else { return nil }
        return loci.map {
            GeofenceTarget(id: $0.id, latitude: $0.latitude, longitude: $0.longitude, changedAt: $0.updatedAt)
        }
    }

    private func activeLocus(_ id: UUID) -> Locus? {
        var descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate { $0.id == id && !$0.isArchived && $0.deletedAt == nil }
        )
        descriptor.fetchLimit = 1
        return try? modelContext?.fetch(descriptor).first
    }

    // MARK: - Events

    private func userEnteredRegion(of id: UUID) {
        guard let locus = activeLocus(id) else { return }
        AnalyticsService.shared.trackGeofenceTriggered()
        notifications.scheduleGeofenceNotification(for: LocusAlert(locus: locus, isMine: !locus.isReadOnly))
    }

    private func archive(_ id: UUID) async {
        guard let modelContext, let locus = activeLocus(id) else { return }
        // A failure has been rolled back and reported by the repository. The note is
        // still there, which is the safe outcome with no screen to show an error on.
        try? LocusRepository(modelContext: modelContext).setArchived(true, for: [locus])
        await geofences.refresh()
    }

    private func refreshDeferredAlerts() {
        // Before the notes are open every lookup fails, which would cancel the alert.
        guard modelContext != nil else { return }
        notifications.refreshDeferredAlerts()
    }
}
