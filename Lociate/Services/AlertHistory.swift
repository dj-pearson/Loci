import Foundation

/// Which notes alerted recently, and which are waiting for quiet hours to end. Kept in
/// UserDefaults because iOS often ends the app between two alerts. Holds ids and times
/// only, never what a note says.
struct AlertHistory {
    /// Pacing up and down at the edge of a region should not alert each time.
    static let repeatInterval: TimeInterval = 60 * 60
    /// Region entries this close together are one arrival: walking into a place with
    /// many notes enters all their regions within seconds.
    static let arrivalWindow: TimeInterval = 30

    private enum Keys {
        static let alertedAt = "loci_alerted_at"
        static let deferred = "loci_deferred_alerts"
        static let arrival = "loci_current_arrival"
    }

    /// The arrival in progress. Its first note alerted at once; the rest share one summary
    /// that iOS shows when the window closes, so at most two banners come per arrival.
    struct Arrival: Codable, Equatable {
        var startedAt: Date
        var firstId: UUID
        /// In the order they arrived, without the first.
        var laterIds: [UUID]

        var summaryAt: Date { startedAt.addingTimeInterval(AlertHistory.arrivalWindow) }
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

        var arrival = currentArrival(now: .distantPast)
        arrival?.laterIds.removeAll { !ids.contains($0) }
        setArrival(arrival.flatMap { ids.contains($0.firstId) ? $0 : nil })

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

    /// The arrival `now` still belongs to, if any. A start in the future means the clock
    /// was changed, so it starts a new one.
    func currentArrival(now: Date) -> Arrival? {
        guard let data = defaults.data(forKey: Keys.arrival),
              let stored = try? JSONDecoder().decode(Arrival.self, from: data),
              stored.startedAt <= now, now < stored.summaryAt else { return nil }
        return stored
    }

    func setArrival(_ arrival: Arrival?) {
        guard let data = arrival.flatMap({ try? JSONEncoder().encode($0) }) else {
            defaults.removeObject(forKey: Keys.arrival)
            return
        }
        defaults.set(data, forKey: Keys.arrival)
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
