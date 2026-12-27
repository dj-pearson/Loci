import UserNotifications
import XCTest

@testable import Lociate

/// US-281: quiet hours, and what happens to the alerts they hold back.
final class AlertDeliveryTests: XCTestCase {
    private func today(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date(timeIntervalSince1970: 1_750_000_000))
            ?? Date()
    }

    private func alert(_ name: String = "Cafe", id: UUID = UUID()) -> LocusAlert {
        let locus = Locus(latitude: 1, longitude: 2, locationName: name, audioFileURL: "a.m4a", transcription: "Milk")
        locus.id = id
        return LocusAlert(locus: locus, isMine: true)
    }

    // MARK: - Hours

    func testHoursAcrossMidnight() {
        let hours = QuietHours(startMinute: 22 * 60, endMinute: 7 * 60)
        XCTAssertTrue(hours.contains(today(22)))
        XCTAssertTrue(hours.contains(today(0, 30)))
        XCTAssertTrue(hours.contains(today(6, 59)))
        XCTAssertFalse(hours.contains(today(7)))
        XCTAssertFalse(hours.contains(today(21, 59)))
        XCTAssertEqual(hours.end(after: today(3)), today(7))
        XCTAssertEqual(hours.end(after: today(23)), Calendar.current.date(byAdding: .day, value: 1, to: today(7)))
    }

    func testHoursWithinADay() {
        let hours = QuietHours(startMinute: 9 * 60, endMinute: 17 * 60)
        XCTAssertTrue(hours.contains(today(12)))
        XCTAssertFalse(hours.contains(today(8, 59)))
        XCTAssertFalse(hours.contains(today(17)))
    }

    // MARK: - Fresh install

    @MainActor
    func testFreshInstallAlertsAtOnceDuringTheDay() throws {
        let alerts = FakeAlertCenter()
        let service = NotificationService(
            alertCenter: alerts, defaults: try TestSupport.makeDefaults(), now: { self.today(12) }
        )
        service.scheduleGeofenceNotification(for: alert())
        XCTAssertEqual(alerts.immediate.count, 1)
    }

    @MainActor
    func testHoursShownInSettingsAreEnforcedWithoutBeingTouched() throws {
        let defaults = try TestSupport.makeDefaults()
        let model = SettingsViewModel(defaults: defaults)
        XCTAssertTrue(model.quietHoursEnabled)
        let shown = QuietHours(start: model.quietHoursStart, end: model.quietHoursEnd)
        XCTAssertEqual(AlertSettings(defaults: defaults).quietHours, shown)

        for hour in [23, 2] {
            let alerts = FakeAlertCenter()
            let service = NotificationService(alertCenter: alerts, defaults: defaults, now: { self.today(hour) })
            service.scheduleGeofenceNotification(for: alert())
            XCTAssertTrue(alerts.immediate.isEmpty, "Alerted at \(hour)")
            XCTAssertEqual(alerts.pending.count, 1)
        }
    }

    @MainActor
    func testAlertsOffMeansNoAlert() throws {
        let defaults = try TestSupport.makeDefaults()
        AlertSettings(defaults: defaults).isEnabled = false
        let alerts = FakeAlertCenter()
        NotificationService(alertCenter: alerts, defaults: defaults, now: { self.today(12) })
            .scheduleGeofenceNotification(for: alert())
        XCTAssertTrue(alerts.added.isEmpty)
    }

    // MARK: - Held back alerts

    @MainActor
    func testHeldBackAlertsSurviveARelaunchAndShareOneDelivery() throws {
        let defaults = try TestSupport.makeDefaults()
        let cafe = alert("Cafe")
        let park = alert("Park")
        let known = [cafe.locusId: cafe, park.locusId: park]

        let first = FakeAlertCenter()
        NotificationService(alertCenter: first, defaults: defaults, now: { self.today(1) })
            .scheduleGeofenceNotification(for: cafe)
        // iOS holds this one, so it is delivered even if the app never runs again.
        let trigger = try XCTUnwrap(first.pending.values.first?.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.hour, 7)
        XCTAssertEqual(trigger.dateComponents.minute, 0)

        // A new process.
        let second = FakeAlertCenter()
        let service = NotificationService(alertCenter: second, defaults: defaults, now: { self.today(2) })
        service.alertProvider = { known[$0] }
        service.scheduleGeofenceNotification(for: park)

        XCTAssertEqual(second.pending.keys.first, first.pending.keys.first, "It has to replace the first request")
        let body = try XCTUnwrap(second.pending.values.first?.content.body)
        XCTAssertTrue(body.contains("Cafe") && body.contains("Park"), body)
    }

    @MainActor
    func testHeldBackAlertIsDroppedWhenItsNoteIsGone() throws {
        let alerts = FakeAlertCenter()
        let service = NotificationService(
            alertCenter: alerts, defaults: try TestSupport.makeDefaults(), now: { self.today(1) }
        )
        service.scheduleGeofenceNotification(for: alert())
        service.alertProvider = { _ in nil }
        service.refreshDeferredAlerts()
        XCTAssertTrue(alerts.pending.isEmpty)
    }

    @MainActor
    func testTurningQuietHoursOffDeliversSoon() throws {
        let defaults = try TestSupport.makeDefaults()
        let alerts = FakeAlertCenter()
        let service = NotificationService(alertCenter: alerts, defaults: defaults, now: { self.today(1) })
        let cafe = alert()
        service.alertProvider = { _ in cafe }
        service.scheduleGeofenceNotification(for: cafe)

        AlertSettings(defaults: defaults).quietHoursEnabled = false
        service.refreshDeferredAlerts()

        let trigger = try XCTUnwrap(alerts.pending.values.first?.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.hour, 1)
        XCTAssertEqual(trigger.dateComponents.minute, 1)
    }

    // MARK: - Arrivals

    private func alert(_ name: String, saying text: String) -> LocusAlert {
        let locus = Locus(latitude: 1, longitude: 2, locationName: name, audioFileURL: "a.m4a", transcription: text)
        return LocusAlert(locus: locus, isMine: true)
    }

    @MainActor
    func testNotesEnteredTogetherShowOneAlertAndOneSummary() throws {
        let alerts = FakeAlertCenter()
        var clock = today(12)
        let service = NotificationService(
            alertCenter: alerts, defaults: try TestSupport.makeDefaults(), now: { clock }
        )
        let notes = (1...5).map { alert("Market", saying: "Note \($0)") }
        let known = Dictionary(uniqueKeysWithValues: notes.map { ($0.locusId, $0) })
        service.alertProvider = { known[$0] }

        for note in notes {
            service.scheduleGeofenceNotification(for: note)
            clock.addTimeInterval(2)
        }

        XCTAssertEqual(alerts.immediate.count, 1, "Only the first note may alert at once")
        XCTAssertEqual(alerts.immediate.first?.content.body, "Note 1")
        XCTAssertEqual(alerts.pending.count, 1, "The rest share one summary")
        let summary = try XCTUnwrap(alerts.pending[NotificationService.arrivalSummaryRequestIdentifier])
        let trigger = try XCTUnwrap(summary.trigger as? UNTimeIntervalNotificationTrigger)
        // Added at 12:00:08, so it waits for the rest of the 30 seconds from 12:00:00.
        XCTAssertEqual(trigger.timeInterval, AlertHistory.arrivalWindow - 8, accuracy: 0.001)
        // One place, so it quotes the notes, and no more than the limit.
        let quoted = summary.content.body.components(separatedBy: "\n")
        XCTAssertEqual(quoted, ["Note 2", "Note 3", "Note 4"])
        XCTAssertNotEqual(summary.content.title, String(localized: "Notes you passed during quiet hours"))

        for request in alerts.added {
            XCTAssertEqual(request.content.threadIdentifier, NotificationService.proximityThreadIdentifier)
        }
    }

    @MainActor
    func testASecondNoteInTheWindowWaitsAsItself() throws {
        let alerts = FakeAlertCenter()
        var clock = today(12)
        let service = NotificationService(
            alertCenter: alerts, defaults: try TestSupport.makeDefaults(), now: { clock }
        )
        service.scheduleGeofenceNotification(for: alert("Cafe", saying: "Milk"))
        clock.addTimeInterval(10)
        let park = alert("Park", saying: "Bench")
        service.scheduleGeofenceNotification(for: park)

        XCTAssertEqual(alerts.immediate.count, 1)
        let waiting = try XCTUnwrap(alerts.pending[NotificationService.arrivalSummaryRequestIdentifier])
        XCTAssertEqual(waiting.content.userInfo["locusId"] as? String, park.locusId.uuidString)
        XCTAssertEqual(waiting.content.body, "Bench")
    }

    @MainActor
    func testEntriesAfterTheWindowAreANewArrival() throws {
        let alerts = FakeAlertCenter()
        var clock = today(12)
        let service = NotificationService(
            alertCenter: alerts, defaults: try TestSupport.makeDefaults(), now: { clock }
        )
        service.scheduleGeofenceNotification(for: alert("Cafe", saying: "Milk"))
        clock.addTimeInterval(AlertHistory.arrivalWindow)
        service.scheduleGeofenceNotification(for: alert("Park", saying: "Bench"))

        XCTAssertEqual(alerts.immediate.count, 2)
        XCTAssertTrue(alerts.pending.isEmpty)
    }

    @MainActor
    func testArrivalSummarySurvivesARelaunch() throws {
        let defaults = try TestSupport.makeDefaults()
        let cafe = alert("Cafe", saying: "Milk")
        let park = alert("Park", saying: "Bench")
        let shop = alert("Shop", saying: "Bread")
        let known = [park.locusId: park]

        NotificationService(alertCenter: FakeAlertCenter(), defaults: defaults, now: { self.today(12) })
            .scheduleGeofenceNotification(for: cafe)
        NotificationService(alertCenter: FakeAlertCenter(), defaults: defaults, now: { self.today(12) + 5 })
            .scheduleGeofenceNotification(for: park)

        // iOS ended the app in between. The new process finds the arrival in the defaults.
        let alerts = FakeAlertCenter()
        let service = NotificationService(alertCenter: alerts, defaults: defaults, now: { self.today(12) + 9 })
        service.alertProvider = { known[$0] }
        service.scheduleGeofenceNotification(for: shop)

        XCTAssertTrue(alerts.immediate.isEmpty)
        let body = try XCTUnwrap(alerts.pending[NotificationService.arrivalSummaryRequestIdentifier]?.content.body)
        XCTAssertTrue(body.contains("Park") && body.contains("Shop"), body)
        XCTAssertFalse(body.contains("Cafe"), "The first note has alerted already")
    }

    @MainActor
    func testQuietHoursStillHoldBackAnArrival() throws {
        let alerts = FakeAlertCenter()
        let service = NotificationService(
            alertCenter: alerts, defaults: try TestSupport.makeDefaults(), now: { self.today(23) }
        )
        let cafe = alert("Cafe", saying: "Milk")
        let park = alert("Park", saying: "Bench")
        let known = [cafe.locusId: cafe, park.locusId: park]
        service.alertProvider = { known[$0] }
        service.scheduleGeofenceNotification(for: cafe)
        service.scheduleGeofenceNotification(for: park)

        XCTAssertTrue(alerts.immediate.isEmpty)
        XCTAssertNil(alerts.pending[NotificationService.arrivalSummaryRequestIdentifier])
        XCTAssertEqual(alerts.pending.count, 1)
        XCTAssertEqual(alerts.pending.values.first?.content.threadIdentifier, NotificationService.proximityThreadIdentifier)
    }

    // MARK: - Content

    func testSharedNoteKeepsItsPlaceName() {
        let locus = Locus(
            latitude: 1, longitude: 2, locationName: "Corner Shop", audioFileURL: "a.m4a", transcription: "Milk"
        )
        locus.isShared = true
        locus.createdByName = "Sam"
        let alert = LocusAlert(locus: locus, isMine: false)
        XCTAssertTrue(alert.title.contains("Sam"))
        XCTAssertTrue(alert.subtitle.contains("Corner Shop"))
    }

    func testNoteWithoutTranscriptionStillHasABody() {
        XCTAssertFalse(LocusAlert(locus: Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a"), isMine: true).body.isEmpty)
    }
}
