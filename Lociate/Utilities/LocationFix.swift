import Foundation

/// Decides whether a location is good enough to pin a note to. A note's region is 100 m
/// wide, so a fix from before the user walked here, or one that could be a few streets
/// out, would leave the note outside its own region.
struct LocationFix: Equatable, Sendable {
    static let maximumAge: TimeInterval = 30
    static let maximumError: Double = 65

    /// Radius of uncertainty in metres. Negative means the location is not valid.
    var accuracy: Double
    var date: Date

    func isPinnable(now: Date) -> Bool {
        // A little into the future is clock drift between GPS and the phone.
        let age = now.timeIntervalSince(date)
        return accuracy >= 0 && accuracy <= Self.maximumError && age <= Self.maximumAge && age > -5
    }

    /// The pinnable fix likely to be closest to where the user is at `now`. An older fix
    /// has to be that much more accurate to win, since the user may have walked on.
    static func bestIndex(in fixes: [LocationFix], now: Date) -> Int? {
        fixes.indices
            .filter { fixes[$0].isPinnable(now: now) }
            .min { fixes[$0].expectedError(now: now) < fixes[$1].expectedError(now: now) }
    }

    private func expectedError(now: Date) -> Double {
        let walkingSpeed = 1.4
        return accuracy + max(0, now.timeIntervalSince(date)) * walkingSpeed
    }
}
