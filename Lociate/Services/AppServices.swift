import CoreLocation
import Foundation
import SwiftData

/// Services that must exist for as long as the process does, with or without a screen.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let locationService: LocationService
    let notificationService: NotificationService
    private let proximity: ProximityCoordinator

    private init() {
        let locationService = LocationService()
        let notificationService = NotificationService()
        self.locationService = locationService
        self.notificationService = notificationService
        proximity = ProximityCoordinator(
            geofences: GeofenceManager(monitor: SystemRegionMonitor()),
            notifications: notificationService,
            placeProvider: { locationService.currentLocation.map(GeofencePlan.Place.init(location:)) }
        )
    }

    /// Called once the notes are open.
    func attach(_ container: ModelContainer) {
        proximity.attach(container)
    }

    /// Called from the app delegate when launching, in the foreground or not.
    func start() {
        proximity.start()
    }
}

extension GeofencePlan.Place {
    init(location: CLLocation) {
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            date: location.timestamp
        )
    }
}
