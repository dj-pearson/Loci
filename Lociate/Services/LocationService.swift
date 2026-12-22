import CoreLocation
import Foundation

extension Notification.Name {
    static let locationDidUpdate = Notification.Name("LocationDidUpdate")
}

/// What `RecordViewModel` needs to know about where the phone is.
@MainActor
protocol LocationProviding: AnyObject {
    /// The last known place, however old or rough. Good enough to name, not to pin a note.
    var currentLocation: CLLocation? { get }
    /// A fix recent and accurate enough to pin a note to, or nil.
    var pinnableFix: CLLocation? { get }
    var isAuthorized: Bool { get }
    /// GPS runs only between these two calls.
    func startPreciseUpdates()
    func stopPreciseUpdates()
}

extension LocationProviding {
    /// Waits for a pinnable fix, but no longer than `timeout`.
    func waitForPinnableFix(upTo timeout: Duration) async -> CLLocation? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let fix = pinnableFix { return fix }
            guard isAuthorized, ContinuousClock.now < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// Created on the main thread, which is the thread CoreLocation then calls back on.
@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate, LocationProviding {
    // MARK: - Properties

    private(set) var currentLocation: CLLocation?
    private(set) var authorizationStatus: CLAuthorizationStatus
    private(set) var locationError: LocationError?
    private(set) var isMonitoringSignificantChanges = false

    var isAuthorizedAlways: Bool {
        authorizationStatus == .authorizedAlways
    }

    var isAuthorizedWhenInUse: Bool {
        authorizationStatus == .authorizedWhenInUse
    }

    var isAuthorized: Bool {
        isAuthorizedAlways || isAuthorizedWhenInUse
    }

    var isDenied: Bool {
        authorizationStatus == .denied
    }

    var isRestricted: Bool {
        authorizationStatus == .restricted
    }

    /// Whether the Always prompt has been used up. iOS shows it once; after that only the
    /// Settings app can grant Always.
    private(set) var hasAskedForAlways: Bool {
        didSet { defaults.set(hasAskedForAlways, forKey: Self.hasAskedForAlwaysKey) }
    }

    /// What would bring location access closer to what alerts need.
    var accessStep: LocationAccessStep {
        LocationAccessStep(status: authorizationStatus, hasAskedForAlways: hasAskedForAlways)
    }

    /// Fixes received since `startPreciseUpdates()`.
    @ObservationIgnored private var recentFixes: [CLLocation] = []
    @ObservationIgnored private var wantsPreciseUpdates = false

    private static let hasAskedForAlwaysKey = "loci_asked_for_always_location"
    /// The key in NSLocationTemporaryUsageDescriptionDictionary.
    private static let preciseLocationPurpose = "PinNote"

    private let locationManager: CLLocationManager
    private let defaults: UserDefaults

    // MARK: - Initialization

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasAskedForAlways = defaults.bool(forKey: Self.hasAskedForAlwaysKey)
        locationManager = CLLocationManager()
        authorizationStatus = locationManager.authorizationStatus
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false

        if isAuthorized {
            // The place iOS remembers, so regions can be chosen before the first update.
            currentLocation = locationManager.location
            startMonitoringSignificantLocationChanges()
        }
    }

    // MARK: - Permission Requests

    func requestWhenInUsePermission() {
        guard authorizationStatus == .notDetermined else { return }
        locationManager.requestWhenInUseAuthorization()
    }

    /// Asks for Always, which iOS only offers once While Using has been granted.
    ///
    /// There may be no callback: if the user keeps While Using, or allowed location only
    /// once, the status does not change. Never wait for one.
    func requestAlwaysPermission() {
        guard authorizationStatus == .authorizedWhenInUse else { return }
        hasAskedForAlways = true
        locationManager.requestAlwaysAuthorization()
    }

    // MARK: - Precise Updates

    var pinnableFix: CLLocation? {
        // Fixes from before the updates started count too, if they are good enough.
        let candidates = recentFixes + [currentLocation].compactMap { $0 }
        return LocationFix.bestIndex(in: candidates.map(LocationFix.init(location:)), now: Date())
            .map { candidates[$0] }
    }

    func startPreciseUpdates() {
        guard !wantsPreciseUpdates else { return }
        wantsPreciseUpdates = true
        recentFixes = []
        beginPreciseUpdatesIfAllowed()
    }

    func stopPreciseUpdates() {
        guard wantsPreciseUpdates else { return }
        wantsPreciseUpdates = false
        recentFixes = []
        locationManager.stopUpdatingLocation()
    }

    private func beginPreciseUpdatesIfAllowed() {
        guard wantsPreciseUpdates else { return }
        guard isAuthorized else {
            // Does nothing if the user has already answered.
            requestWhenInUsePermission()
            return
        }
        if locationManager.accuracyAuthorization == .reducedAccuracy {
            // Approximate location is off by kilometres. If the user refuses, no fix will
            // be accurate enough and they place the pin themselves.
            locationManager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: Self.preciseLocationPurpose)
        }
        locationManager.startUpdatingLocation()
    }

    // MARK: - Location Tracking

    func startMonitoringSignificantLocationChanges() {
        guard isAuthorized, !isMonitoringSignificantChanges else { return }
        locationManager.startMonitoringSignificantLocationChanges()
        isMonitoringSignificantChanges = true
    }

    func stopMonitoringSignificantLocationChanges() {
        guard isMonitoringSignificantChanges else { return }
        locationManager.stopMonitoringSignificantLocationChanges()
        isMonitoringSignificantChanges = false
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            authorizationDidChange(to: status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            locationsDidArrive(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let clError = error as? CLError else { return }
        MainActor.assumeIsolated {
            locationDidFail(with: clError)
        }
    }

    private func authorizationDidChange(to status: CLAuthorizationStatus) {
        authorizationStatus = status

        switch status {
        case .denied:
            locationError = .denied
            stopMonitoringSignificantLocationChanges()
        case .restricted:
            locationError = .restricted
            stopMonitoringSignificantLocationChanges()
        case .authorizedWhenInUse, .authorizedAlways:
            locationError = nil
            startMonitoringSignificantLocationChanges()
            beginPreciseUpdatesIfAllowed()
        case .notDetermined:
            locationError = nil
        @unknown default:
            locationError = nil
        }
    }

    private func locationsDidArrive(_ locations: [CLLocation]) {
        // A negative accuracy means the coordinate is not valid.
        let valid = locations.filter { $0.horizontalAccuracy >= 0 }
        guard let latest = valid.last else { return }
        if wantsPreciseUpdates {
            let oldest = Date().addingTimeInterval(-LocationFix.maximumAge)
            recentFixes = (recentFixes + valid).filter { $0.timestamp >= oldest }
        }
        locationDidChange(to: latest)
    }

    private func locationDidChange(to location: CLLocation) {
        currentLocation = location

        // Persist latest location to App Group for widget access
        let defaults = UserDefaults(suiteName: "group.app.lociate.ios")
        defaults?.set(location.coordinate.latitude, forKey: "widget_last_latitude")
        defaults?.set(location.coordinate.longitude, forKey: "widget_last_longitude")

        NotificationCenter.default.post(
            name: .locationDidUpdate,
            object: self,
            userInfo: ["location": location]
        )
    }

    private func locationDidFail(with error: CLError) {
        switch error.code {
        case .denied:
            locationError = .denied
        case .locationUnknown:
            locationError = .locationUnavailable
        default:
            locationError = .unknown(error.localizedDescription)
        }
    }

    // MARK: - Error Types

    enum LocationError: Equatable {
        case denied
        case restricted
        case locationUnavailable
        case unknown(String)

        var localizedDescription: String {
            switch self {
            case .denied:
                String(localized: "Location access has been denied. Please enable it in Settings to use Lociate.")
            case .restricted:
                String(localized: "Location access is restricted on this device.")
            case .locationUnavailable:
                String(localized: "Unable to determine your location. Please try again.")
            case .unknown(let message):
                message
            }
        }
    }
}

/// The next thing to offer a user whose location access falls short of Always.
enum LocationAccessStep: Equatable {
    case askWhenInUse
    case askAlways
    /// iOS will not show a prompt again.
    case openSettings
    /// Blocked by Screen Time or a profile. The user cannot change it here.
    case restricted
    case complete

    init(status: CLAuthorizationStatus, hasAskedForAlways: Bool) {
        switch status {
        case .notDetermined:
            self = .askWhenInUse
        case .authorizedWhenInUse:
            self = hasAskedForAlways ? .openSettings : .askAlways
        case .authorizedAlways:
            self = .complete
        case .restricted:
            self = .restricted
        case .denied:
            self = .openSettings
        @unknown default:
            self = .openSettings
        }
    }
}

extension LocationFix {
    init(location: CLLocation) {
        self.init(accuracy: location.horizontalAccuracy, date: location.timestamp)
    }
}
