import XCTest

@testable import Lociate

/// US-280: which regions get registered, and which must not alert at once.
final class GeofencePlanTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    /// A place roughly `metres` north of the equator on the prime meridian.
    private func place(_ metres: Double, at date: Date, accuracy: Double = 10) -> GeofencePlan.Place {
        .init(latitude: metres / 111_195, longitude: 0, accuracy: accuracy, date: date)
    }

    private func target(_ metres: Double, id: UUID = UUID(), changedAt: Date? = nil) -> GeofenceTarget {
        GeofenceTarget(id: id, latitude: metres / 111_195, longitude: 0, changedAt: changedAt ?? start)
    }

    private func plan(
        _ targets: [GeofenceTarget],
        monitored: [String: GeofenceRegion] = [:],
        place: GeofencePlan.Place?,
        previous: GeofencePlan.Place? = nil
    ) -> GeofencePlan {
        .make(targets: targets, monitored: monitored, place: place, previous: previous, radius: 100, limit: 20)
    }

    private func region(_ target: GeofenceTarget) -> GeofenceRegion {
        .init(identifier: target.id.uuidString, latitude: target.latitude, longitude: target.longitude, radius: 100)
    }

    func testNearestTwentyAreChosen() {
        let targets = (1...25).map { target(Double($0) * 500) }.shuffled()
        let nearest = targets.sorted { $0.latitude < $1.latitude }.prefix(20).map(\.id.uuidString)

        let additions = plan(targets, place: place(0, at: start)).additions.map(\.region.identifier)

        XCTAssertEqual(Set(additions), Set(nearest))
    }

    func testUnchangedRegionsAreLeftAlone() {
        let kept = target(500)
        let result = plan([kept], monitored: [kept.id.uuidString: region(kept)], place: place(0, at: start))
        XCTAssertEqual(result, GeofencePlan())
    }

    func testMovedNoteIsRemovedAndAddedAgain() {
        let id = UUID()
        let old = target(500, id: id)
        let result = plan([target(900, id: id)], monitored: [id.uuidString: region(old)], place: place(0, at: start))
        XCTAssertEqual(result.removals, [id.uuidString])
        XCTAssertEqual(result.additions.map(\.region.identifier), [id.uuidString])
    }

    func testWithoutALocationRegisteredRegionsAreKept() {
        let targets = (1...25).map { target(Double($0) * 500) }
        let registered = targets.suffix(20)
        let monitored = Dictionary(uniqueKeysWithValues: registered.map { ($0.id.uuidString, region($0)) })
        XCTAssertEqual(plan(targets, monitored: monitored, place: nil), GeofencePlan())
    }

    // MARK: - No alert for a note just made here

    func testNoteMadeHereIsAssumedInside() {
        let now = start.addingTimeInterval(600)
        let result = plan([target(5, changedAt: now)], place: place(0, at: now), previous: place(0, at: start))
        XCTAssertEqual(result.additions.first?.assumeInside, true)
    }

    func testNoteElsewhereIsAssumedOutside() {
        let result = plan([target(5_000)], place: place(0, at: start))
        XCTAssertEqual(result.additions.first?.assumeInside, false)
    }

    /// With more than 20 notes a region may only be registered once the user is there.
    func testArrivingAtANoteThatHadNoRegionStillAlerts() {
        let result = plan(
            [target(5_000)],
            place: place(5_000, at: start.addingTimeInterval(3_600)),
            previous: place(0, at: start.addingTimeInterval(60))
        )
        XCTAssertEqual(result.additions.first?.assumeInside, false)
    }

    func testUnknownLocationAssumesNothing() {
        let result = plan([target(5)], place: nil)
        XCTAssertEqual(result.additions.count, 1)
        XCTAssertNil(result.additions.first?.assumeInside)
    }
}
