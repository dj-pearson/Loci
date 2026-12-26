import CoreLocation
import Foundation
import UIKit

extension Notification.Name {
    /// Posted after any change to the saved notes: create, edit, archive, delete or sync.
    static let lociDidChange = Notification.Name("LociDidChange")
}

/// Keeps a region registered around each of the notes nearest the user.
@MainActor
final class GeofenceManager {
    // MARK: - Dependencies

    /// The notes that may alert. Returns nil when they cannot be read, in which case the
    /// regions already registered are left alone.
    var lociProvider: (() -> [GeofenceTarget]?)?

    /// Called with the note's id when the user enters its region.
    var onGeofenceEntry: ((UUID) -> Void)?

    /// Where the phone is, if known.
    var placeProvider: (() -> GeofencePlan.Place?)?

    private let monitor: any RegionMonitoring
    private let defaults: UserDefaults

    // MARK: - State

    private static let lastPlaceKey = "loci_geofence_last_place"
    /// Moving less than this cannot change which notes are nearest in a way that matters.
    private static let significantMove: Double = 50

    private var monitored: [String: GeofenceRegion] = [:]
    private var openTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var needsRefresh = false
    private var observers: [any NSObjectProtocol] = []

    /// Where the phone was at the last refresh. Saved, because it tells an arrival from
    /// having been there all along, and iOS often relaunches the app in between.
    private var lastPlace: GeofencePlan.Place? {
        didSet {
            guard let data = try? JSONEncoder().encode(lastPlace) else { return }
            defaults.set(data, forKey: Self.lastPlaceKey)
        }
    }

    init(monitor: any RegionMonitoring, defaults: UserDefaults = .standard) {
        self.monitor = monitor
        self.defaults = defaults
        lastPlace = defaults.data(forKey: Self.lastPlaceKey)
            .flatMap { try? JSONDecoder().decode(GeofencePlan.Place.self, from: $0) }
    }

    deinit {
        openTask?.cancel()
        eventTask?.cancel()
        refreshTask?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Start

    /// Opens the monitor and listens. Must run on every launch, including the ones iOS
    /// makes in the background to deliver an event, so the providers are set first.
    func start() {
        guard openTask == nil else { return }

        openTask = Task { [weak self, monitor] in
            let entries = await monitor.entries()
            let regions = await monitor.regions()
            guard let self else { return }
            self.monitored = regions
            self.eventTask = Task { [weak self] in
                for await identifier in entries {
                    guard let self else { return }
                    self.handleEntry(identifier)
                }
            }
        }
        observeChanges()
        requestRefresh()
    }

    private func handleEntry(_ identifier: String) {
        guard let id = UUID(uuidString: identifier) else { return }
        onGeofenceEntry?(id)
    }

    private func observeChanges() {
        let center = NotificationCenter.default
        for name in [Notification.Name.lociDidChange, UIApplication.willEnterForegroundNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.requestRefresh()
                }
            })
        }
        observers.append(center.addObserver(forName: .locationDidUpdate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.locationDidUpdate()
            }
        })
    }

    private func locationDidUpdate() {
        if let lastPlace, let place = placeProvider?(), place.distance(to: lastPlace) < Self.significantMove {
            return
        }
        requestRefresh()
    }

    // MARK: - Refresh

    /// Asks for a refresh. Requests made while one is running are served by one more pass,
    /// so two passes never change the regions at the same time.
    ///
    /// Before `start()` this does nothing: there is no monitor yet, and `start()` refreshes.
    func requestRefresh() {
        guard let openTask else { return }
        needsRefresh = true
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            await openTask.value
            while let self, self.needsRefresh, !Task.isCancelled {
                self.needsRefresh = false
                await self.applyPlan()
            }
            self?.refreshTask = nil
        }
    }

    /// Refreshes and waits until the regions are up to date.
    func refresh() async {
        requestRefresh()
        await refreshTask?.value
    }

    /// Account deletion. Takes down the regions of notes that are gone and forgets where the
    /// phone was.
    func forgetDeletedNotes() async {
        await refresh()
        lastPlace = nil
        defaults.removeObject(forKey: Self.lastPlaceKey)
    }

    private func applyPlan() async {
        guard let targets = lociProvider?() else { return }
        let place = placeProvider?()
        let plan = GeofencePlan.make(
            targets: targets,
            monitored: monitored,
            place: place,
            previous: lastPlace,
            radius: AppConstants.geofenceRadius,
            limit: AppConstants.maxGeofences
        )

        // Removals first, to stay within the limit throughout.
        for identifier in plan.removals {
            await monitor.remove(identifier)
            monitored[identifier] = nil
        }
        for addition in plan.additions {
            await monitor.add(addition.region, assumeInside: addition.assumeInside)
            monitored[addition.region.identifier] = addition.region
        }
        if let place {
            // Stamped with the refresh, not the fix, which may be much older: a note made
            // since the fix has still been considered here.
            lastPlace = GeofencePlan.Place(
                latitude: place.latitude,
                longitude: place.longitude,
                accuracy: place.accuracy,
                date: Date()
            )
        }
    }
}
