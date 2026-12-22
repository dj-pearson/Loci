import CoreLocation
import XCTest

@testable import Lociate

final class LocationAccessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func fix(accuracy: Double, age: TimeInterval) -> LocationFix {
        LocationFix(accuracy: accuracy, date: now.addingTimeInterval(-age))
    }

    // MARK: - US-283: which fixes may pin a note

    func testStaleInaccurateAndInvalidFixesAreRejected() {
        XCTAssertTrue(fix(accuracy: 10, age: 5).isPinnable(now: now))
        XCTAssertTrue(fix(accuracy: 65, age: 30).isPinnable(now: now))
        XCTAssertFalse(fix(accuracy: 10, age: 31).isPinnable(now: now), "stale")
        XCTAssertFalse(fix(accuracy: 66, age: 0).isPinnable(now: now), "inaccurate")
        XCTAssertFalse(fix(accuracy: -1, age: 0).isPinnable(now: now), "invalid")
        XCTAssertFalse(fix(accuracy: 10, age: -60).isPinnable(now: now), "from the future")
    }

    func testBestFixWeighsAccuracyAgainstAge() {
        let fixes = [fix(accuracy: 5, age: 40), fix(accuracy: 60, age: 0), fix(accuracy: 10, age: 10)]
        XCTAssertEqual(LocationFix.bestIndex(in: fixes, now: now), 2)
        XCTAssertNil(LocationFix.bestIndex(in: [fixes[0]], now: now))
        XCTAssertNil(LocationFix.bestIndex(in: [], now: now))
    }

    // MARK: - US-282: what to offer next

    func testAccessSteps() {
        func step(_ status: CLAuthorizationStatus, asked: Bool = false) -> LocationAccessStep {
            LocationAccessStep(status: status, hasAskedForAlways: asked)
        }
        XCTAssertEqual(step(.notDetermined), .askWhenInUse)
        XCTAssertEqual(step(.authorizedWhenInUse), .askAlways)
        XCTAssertEqual(step(.authorizedWhenInUse, asked: true), .openSettings, "iOS asks for Always once")
        XCTAssertEqual(step(.denied), .openSettings)
        XCTAssertEqual(step(.restricted), .restricted)
        XCTAssertEqual(step(.authorizedAlways, asked: true), .complete)
    }
}
