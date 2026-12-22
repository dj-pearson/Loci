import CoreLocation

// MARK: - CLLocationCoordinate2D Extension

extension CLLocationCoordinate2D {
    /// Returns the Haversine distance in meters to another coordinate.
    func distance(to other: CLLocationCoordinate2D) -> CLLocationDistance {
        HaversineDistance.distance(
            lat1: latitude, lon1: longitude,
            lat2: other.latitude, lon2: other.longitude
        )
    }
}

extension CLLocationDistance {
    /// Meters or miles and rounding as people in the user's region say them.
    var formattedDistance: String {
        formattedDistance(in: .autoupdatingCurrent)
    }

    func formattedDistance(in locale: Locale) -> String {
        Measurement(value: self, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road).locale(locale))
    }
}
