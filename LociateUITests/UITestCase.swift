import XCTest

/// Launches Lociate on one of its sample screens (see `DemoMode` in the app, Debug only):
/// sample notes around a fixed place, onboarding done, and a plan set without RevenueCat.
@MainActor
class UITestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// - Parameters:
    ///   - screen: a `DemoMode.Screen`, such as "map" or "detail".
    ///   - tier: the plan the app believes the user has: free, premium or family.
    func launch(_ screen: String, tier: String = "family", dark: Bool = false) {
        app.terminate()
        app.launchArguments = [
            "-demo", screen,
            "-loci_has_completed_onboarding", "YES",
            "-loci_last_known_tier", tier,
            "-demo-dark", dark ? "YES" : "NO",
        ]
        app.launch()
        allowSystemAlerts()
    }

    /// The simulator is given location permission beforehand, but a new one can still ask.
    func allowSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 1) else { return }
            for label in ["Allow While Using App", "Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                break
            }
        }
    }

    /// The first element of `type` whose label contains `text`. A narrower type is quicker.
    func element(_ type: XCUIElement.ElementType = .any, containing text: String) -> XCUIElement {
        app.descendants(matching: type).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func waitFor(_ element: XCUIElement, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element) never appeared", file: file, line: line)
    }

    /// Taps once it's there and can take the tap.
    func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let target = element.firstMatch
        waitFor(target, file: file, line: line)
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: target)
        // A cold simulator on a CI runner can take well over 5 s to lay out the tab bar.
        if XCTWaiter().wait(for: [hittable], timeout: 20) == .completed {
            target.tap()
        } else {
            // Still not hittable (its activation point is reported as invalid while the
            // window settles), so tap the middle of its frame.
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    /// The screen once it has stopped moving: two pictures in a row that match, so a sheet
    /// has finished sliding and the map has drawn its tiles. Something that never stops (a
    /// level meter) gives the last of `attempts` pictures.
    func settledScreenshot(attempts: Int = 8, interval: TimeInterval = 0.5) -> XCUIScreenshot {
        var last = XCUIScreen.main.screenshot()
        for _ in 1..<attempts {
            RunLoop.current.run(until: .now.addingTimeInterval(interval))
            let next = XCUIScreen.main.screenshot()
            if next.pngRepresentation == last.pngRepresentation { return next }
            last = next
        }
        return last
    }
}
