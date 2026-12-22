import XCTest

@testable import Lociate

/// Rules that need nothing but Foundation, so they also run on Linux.
final class PureLogicTests: XCTestCase {
    // MARK: - Passwords

    func testAPasswordHasToMeetEveryMinimum() {
        for weak in ["", "Short1", "nouppercase1", "NOLOWERCASE1", "NoDigitsHere", "Password1"] {
            XCTAssertFalse(PasswordValidator.validate(weak).requirements.meetsMinimum, weak)
            XCTAssertEqual(PasswordValidator.validate(weak).strength, .weak, weak)
        }
    }

    func testStrengthGrowsWithLengthAndSymbols() {
        XCTAssertEqual(PasswordValidator.validate("Harbour7").strength, .fair)
        XCTAssertEqual(PasswordValidator.validate("Harbour7!").strength, .good)
        XCTAssertEqual(PasswordValidator.validate("Harbour7!lights").strength, .strong)
    }

    // MARK: - Text from users

    func testMarkupAndInvisibleCharactersAreRemoved() {
        XCTAssertEqual(InputSanitizer.sanitize("<b>Milk</b> <script>x()</script>and eggs"), "Milk and eggs")
        XCTAssertEqual(InputSanitizer.sanitize("Mi\u{200B}lk\u{0}"), "Milk")
        XCTAssertEqual(InputSanitizer.sanitize("  two   spaces\nand a line  "), "two spaces\nand a line")
    }

    func testNamesAreOneShortLine() {
        XCTAssertEqual(InputSanitizer.sanitizeDisplayName("Sam\nRivera"), "Sam Rivera")
        XCTAssertEqual(InputSanitizer.sanitizeHouseholdName(String(repeating: "a", count: 80)).count, 50)
    }

    // MARK: - Places

    func testTheBestFixIsAccurateAndRecent() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func fix(_ accuracy: Double, secondsAgo: TimeInterval) -> LocationFix {
            LocationFix(accuracy: accuracy, date: now.addingTimeInterval(-secondsAgo))
        }
        XCTAssertEqual(LocationFix.bestIndex(in: [fix(50, secondsAgo: 0), fix(10, secondsAgo: 5)], now: now), 1)
        XCTAssertEqual(
            LocationFix.bestIndex(in: [fix(20, secondsAgo: 0), fix(10, secondsAgo: 25)], now: now), 0,
            "The user may have walked on since the better fix"
        )
        XCTAssertNil(LocationFix.bestIndex(in: [fix(80, secondsAgo: 0), fix(5, secondsAgo: 60), fix(-1, secondsAgo: 0)], now: now))
    }

    // MARK: - Quiet hours

    func testQuietHoursCanSpanMidnight() {
        let hours = QuietHours(startMinute: 22 * 60, endMinute: 7 * 60)
        let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_750_000_000))
        XCTAssertTrue(hours.contains(midnight.addingTimeInterval(3600)))
        XCTAssertFalse(hours.contains(midnight.addingTimeInterval(12 * 3600)))
        XCTAssertTrue(hours.contains(midnight.addingTimeInterval(23 * 3600)))
    }

    // MARK: - Account links

    func testOnlyTheCallbackIsAnAccountLink() throws {
        XCTAssertTrue(AccountLink.isCallback(try XCTUnwrap(URL(string: "lociate://auth-callback#access_token=x"))))
        XCTAssertFalse(AccountLink.isCallback(try XCTUnwrap(URL(string: "lociate://locus/1"))))
        XCTAssertFalse(AccountLink.isCallback(try XCTUnwrap(URL(string: "https://auth-callback"))))
    }
}
