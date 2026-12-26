import Foundation

/// A note that should have a region, reduced to what choosing regions needs.
struct GeofenceTarget: Equatable, Sendable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    /// When the note last changed on this phone or arrived by sync.
    let changedAt: Date
}

/// A region as iOS holds it.
struct GeofenceRegion: Equatable, Sendable {
    let identifier: String
    let latitude: Double
    let longitude: Double
    let radius: Double

    /// Whether `other` covers the same circle, allowing for rounding.
    func isSamePlace(as other: GeofenceRegion) -> Bool {
        abs(radius - other.radius) < 1 && HaversineDistance.distance(
            lat1: latitude, lon1: longitude,
            lat2: other.latitude, lon2: other.longitude
        ) < 1
    }
}

/// Works out which regions to register. iOS allows an app 20, so only the nearest notes
/// get one. No CoreLocation here, so the rules can be tested anywhere.
struct GeofencePlan: Equatable, Sendable {
    /// Where the phone was, and when. Also remembered from one refresh to the next.
    struct Place: Codable, Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        var accuracy: Double
        var date: Date

        func distance(to target: GeofenceTarget) -> Double {
            HaversineDistance.distance(
                lat1: latitude, lon1: longitude,
                lat2: target.latitude, lon2: target.longitude
            )
        }

        func distance(to other: Place) -> Double {
            HaversineDistance.distance(
                lat1: latitude, lon1: longitude,
                lat2: other.latitude, lon2: other.longitude
            )
        }
    }

    struct Addition: Equatable, Sendable {
        let region: GeofenceRegion
        /// True suppresses the alert iOS would otherwise send at once. Nil when the
        /// phone's location is unknown.
        let assumeInside: Bool?
    }

    var removals: [String] = []
    var additions: [Addition] = []

    /// - Parameters:
    ///   - place: Where the phone is now, if known.
    ///   - previous: Where it was at the last refresh, if there was one.
    static func make(
        targets: [GeofenceTarget],
        monitored: [String: GeofenceRegion],
        place: Place?,
        previous: Place?,
        radius: Double,
        limit: Int
    ) -> GeofencePlan {
        let chosen = choose(from: targets, monitored: monitored, place: place, limit: limit)

        var plan = GeofencePlan()
        var kept: Set<String> = []
        for target in chosen {
            let region = GeofenceRegion(
                identifier: target.id.uuidString,
                latitude: target.latitude,
                longitude: target.longitude,
                radius: radius
            )
            if let current = monitored[region.identifier], current.isSamePlace(as: region) {
                kept.insert(region.identifier)
                continue
            }
            plan.additions.append(Addition(
                region: region,
                assumeInside: place.map {
                    shouldAssumeInside(target, place: $0, previous: previous, radius: radius)
                }
            ))
        }
        // Includes the old circle of a note that moved.
        plan.removals = monitored.keys.filter { !kept.contains($0) }.sorted()
        return plan
    }

    private static func choose(
        from targets: [GeofenceTarget],
        monitored: [String: GeofenceRegion],
        place: Place?,
        limit: Int
    ) -> [GeofenceTarget] {
        if let place {
            let byDistance = targets
                .map { (target: $0, distance: place.distance(to: $0)) }
                .sorted { $0.distance < $1.distance }
            return byDistance.prefix(limit).map(\.target)
        }
        // Without a location, keep what is registered: it was nearest when last known.
        let registered = targets.filter { monitored[$0.id.uuidString] != nil }
        let others = targets
            .filter { monitored[$0.id.uuidString] == nil }
            .sorted { $0.changedAt > $1.changedAt }
        return Array((registered + others).prefix(limit))
    }

    /// Whether the user was already at this place, as opposed to having just arrived.
    ///
    /// A note recorded here must not alert at once. But with more than 20 notes, a region
    /// may only be registered when the user is already inside it, and that is an arrival.
    private static func shouldAssumeInside(
        _ target: GeofenceTarget,
        place: Place,
        previous: Place?,
        radius: Double
    ) -> Bool {
        guard place.distance(to: target) <= radius + min(max(place.accuracy, 0), radius) else { return false }
        guard let previous, target.changedAt <= previous.date else { return true }
        return previous.distance(to: target) <= radius
    }
}
