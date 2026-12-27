import XCTest

/// The App Store's screenshots, in the order the store shows them. Taken by
/// scripts/export-screenshots.sh on a 6.9 inch iPhone and a 13 inch iPad and skipped
/// everywhere else: set TEST_RUNNER_LOCIATE_SCREENSHOTS=1 to take them.
///
/// Each screen is one of the app's sample screens, with the same notes and household,
/// pinned around the place the script gives the simulator.
@MainActor
final class StoreScreenshotTests: UITestCase {
    private var count = 0

    override func setUp() async throws {
        // xcodebuild passes TEST_RUNNER_ variables to the tests without the prefix.
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["LOCIATE_SCREENSHOTS"] == "1",
            "Store screenshots are taken by scripts/export-screenshots.sh"
        )
        try await super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    func testStoreScreenshots() {
        launch("map")
        waitFor(app.descendants(matching: .any)["Voice notes map"], timeout: 120)
        // The pins are drawn once the map has its tiles, which a new simulator fetches first.
        // An iPad doesn't always list them for accessibility, so this only waits.
        _ = element(containing: "note at Harbour Street Car Park").waitForExistence(timeout: 20)
        RunLoop.current.run(until: .now.addingTimeInterval(5))
        shoot("map")

        launch("detail")
        waitFor(element(.button, containing: "Play recording"))
        shoot("detail")

        launch("recording", dark: true)
        waitFor(app.buttons["Cancel"])
        // Recording starts a second after the screen opens.
        RunLoop.current.run(until: .now.addingTimeInterval(3))
        shoot("recording", attempts: 2)

        launch("list")
        waitFor(element(.button, containing: "Level 3, row F"))
        shoot("list")

        launch("household")
        waitFor(element(.staticText, containing: "Grandma Ruth"))
        shoot("household")

        launch("paywall", tier: "free")
        waitFor(element(.staticText, containing: "$3.99"))
        shoot("paywall")
    }

    /// Named "01-map" and so on; the script files them by that name.
    private func shoot(_ screen: String, attempts: Int = 8) {
        count += 1
        let attachment = XCTAttachment(screenshot: settledScreenshot(attempts: attempts))
        attachment.name = String(format: "%02d-%@", count, screen)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
