import CoreLocation
import Foundation

extension Notification.Name {
    static let locationDidUpdate = Notification.Name("LocationDidUpdate")
}

/// What `RecordViewModel` needs to know about where the phone is.
@MainActor
protocol LocationProviding: AnyObject {
    var currentLocation: CLLocation? { get }
    var isAuthorized: Bool { get }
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

    private let locationManager: CLLocationManager

    // MARK: - Initialization

    override init() {
        locationManager = CLLocationManager()
        authorizationStatus = locationManager.authorizationStatus
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false

        if isAuthorized {
            startMonitoringSignificantLocationChanges()
        }
    }

    // MARK: - Permission Requests

    func requestWhenInUsePermission() {
        guard authorizationStatus == .notDetermined else { return }
        locationManager.requestWhenInUseAuthorization()
    }

    func requestAlwaysPermission() {
        switch authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            locationManager.requestAlwaysAuthorization()
        default:
            break
        }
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
        guard let location = locations.last else { return }
        MainActor.assumeIsolated {
            locationDidChange(to: location)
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
        case .notDetermined:
            locationError = nil
        @unknown default:
            locationError = nil
        }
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
