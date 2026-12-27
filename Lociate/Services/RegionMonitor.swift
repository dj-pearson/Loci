import CoreLocation
import Foundation
import os.log

/// The part of CLMonitor that `GeofenceManager` uses. A protocol so tests can stand in
/// for it: CLMonitor needs a device, and there may only be one per name.
@MainActor
protocol RegionMonitoring: AnyObject {
    /// Opens the monitor and starts listening. Yields the identifier of each region the
    /// user enters. Called once.
    func entries() async -> AsyncStream<String>
    /// What iOS has registered, including by earlier launches.
    func regions() async -> [String: GeofenceRegion]
    func add(_ region: GeofenceRegion, assumeInside: Bool?) async
    func remove(_ identifier: String) async
}

@MainActor
final class SystemRegionMonitor: RegionMonitoring {
    /// iOS finds the saved regions by this name when it relaunches the app. Changing it
    /// would orphan the ones already registered.
    private static let name = "LociGeofences"

    private let logger = Logger(subsystem: "app.lociate.ios", category: "Geofence")
    private var monitor: CLMonitor?

    func entries() async -> AsyncStream<String> {
        let monitor = await CLMonitor(Self.name)
        self.monitor = monitor
        let logger = logger

        return AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    do {
                        for try await event in await monitor.events where event.state == .satisfied {
                            continuation.yield(event.identifier)
                        }
                    } catch {
                        logger.error("Geofence events failed: \(error.localizedDescription)")
                    }
                    // The stream ended, and without it no alert would ever arrive.
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func regions() async -> [String: GeofenceRegion] {
        guard let monitor else { return [:] }
        var regions: [String: GeofenceRegion] = [:]
        for identifier in await monitor.identifiers {
            let condition = await monitor.record(for: identifier)?.condition
            guard let circle = condition as? CLMonitor.CircularGeographicCondition else {
                // Unreadable, so report a place no note is at. It gets replaced.
                regions[identifier] = GeofenceRegion(identifier: identifier, latitude: 0, longitude: 0, radius: 0)
                continue
            }
            regions[identifier] = GeofenceRegion(
                identifier: identifier,
                latitude: circle.center.latitude,
                longitude: circle.center.longitude,
                radius: circle.radius
            )
        }
        return regions
    }

    func add(_ region: GeofenceRegion, assumeInside: Bool?) async {
        let condition = CLMonitor.CircularGeographicCondition(
            center: CLLocationCoordinate2D(latitude: region.latitude, longitude: region.longitude),
            radius: region.radius
        )
        let state: CLMonitor.Event.State = switch assumeInside {
        case .some(true): .satisfied
        case .some(false): .unsatisfied
        case .none: .unknown
        }
        await monitor?.add(condition, identifier: region.identifier, assuming: state)
    }

    func remove(_ identifier: String) async {
        await monitor?.remove(identifier)
    }
}
