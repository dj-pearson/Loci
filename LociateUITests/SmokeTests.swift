import XCTest

/// The app starts past onboarding, shows its notes on the map and in the list, and opens one.
@MainActor
final class SmokeTests: UITestCase {
    func testOpensANoteFromTheList() {
        launch("map")
        waitFor(app.descendants(matching: .any)["Voice notes map"], timeout: 60)
        XCTAssertFalse(app.buttons["Get Started"].exists, "Onboarding should be skipped")

        tap(app.tabBars.buttons["List"])
        let row = element(.button, containing: "Level 3, row F")
        tap(row)

        waitFor(element(.button, containing: "Play recording"))
        XCTAssertTrue(element(.staticText, containing: "Harbour Street Car Park").exists)
    }
}
