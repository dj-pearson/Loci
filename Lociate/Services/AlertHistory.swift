import Foundation

/// Which notes alerted recently, and which are waiting for quiet hours to end. Kept in
/// UserDefaults because iOS often ends the app between two alerts. Holds ids and times
/// only, never what a note says.
struct AlertHistory {
    /// Pacing up and down at the edge of a region should not alert each time.
    static let repeatInterval: TimeInterval = 60 * 60

    private enum Keys {
        static let alertedAt = "loci_alerted_at"
        static let deferred = "loci_deferred_alerts"
    }

    struct Deferred: Codable, Equatable {
        var locusIds: [UUID]
        var deliverAt: Date
    }

    let defaults: UserDefaults

    func alertedRecently(_ id: UUID, now: Date) -> Bool {
        guard let date = alertedAt[id.uuidString] else { return false }
        // A date in the future means the clock was changed, so it proves nothing.
        return date <= now && now.timeIntervalSince(date) < Self.repeatInterval
    }

    func recordAlert(_ id: UUID, now: Date) {
        var dates = alertedAt.filter { now.timeIntervalSince($0.value) < Self.repeatInterval }
        dates[id.uuidString] = now
        defaults.set(dates, forKey: Keys.alertedAt)
    }

    /// Forgets every note but these.
    func forgetAll(except ids: Set<UUID>) {
        let dates = alertedAt.filter { UUID(uuidString: $0.key).map(ids.contains) ?? false }
        if dates.isEmpty {
            defaults.removeObject(forKey: Keys.alertedAt)
        } else {
            defaults.set(dates, forKey: Keys.alertedAt)
        }

        var waiting = deferred(now: .distantPast)
        waiting?.locusIds.removeAll { !ids.contains($0) }
        setDeferred(waiting?.locusIds.isEmpty == false ? waiting : nil)
    }

    private var alertedAt: [String: Date] {
        defaults.dictionary(forKey: Keys.alertedAt) as? [String: Date] ?? [:]
    }

    /// Alerts still waiting at `now`. Ones whose time has passed were delivered by iOS.
    func deferred(now: Date) -> Deferred? {
        guard let data = defaults.data(forKey: Keys.deferred),
              let stored = try? JSONDecoder().decode(Deferred.self, from: data),
              stored.deliverAt > now else { return nil }
        return stored
    }

    func setDeferred(_ deferred: Deferred?) {
        let data = deferred.flatMap { try? JSONEncoder().encode($0) }
        guard let data else {
            defaults.removeObject(forKey: Keys.deferred)
            return
        }
        defaults.set(data, forKey: Keys.deferred)
    }
}
