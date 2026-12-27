import SwiftData
import UserNotifications
import XCTest

@testable import Lociate

@MainActor
final class FakeRegionMonitor: RegionMonitoring {
    private(set) var current: [String: GeofenceRegion] = [:]
    private(set) var assumptions: [String: Bool?] = [:]
    private(set) var highestCount = 0
    private var continuation: AsyncStream<String>.Continuation?

    init(existing: [GeofenceRegion] = []) {
        current = Dictionary(uniqueKeysWithValues: existing.map { ($0.identifier, $0) })
    }

    func entries() async -> AsyncStream<String> {
        AsyncStream { continuation = $0 }
    }

    func regions() async -> [String: GeofenceRegion] { current }

    func add(_ region: GeofenceRegion, assumeInside: Bool?) async {
        current[region.identifier] = region
        assumptions[region.identifier] = assumeInside
        highestCount = max(highestCount, current.count)
    }

    func remove(_ identifier: String) async {
        current[identifier] = nil
    }

    func enter(_ id: UUID) {
        continuation?.yield(id.uuidString)
    }
}

@MainActor
final class FakeAlertCenter: AlertCenter {
    /// Every request handed over, and the ones still waiting.
    private(set) var added: [UNNotificationRequest] = []
    private(set) var pending: [String: UNNotificationRequest] = [:]

    private(set) var deliveredRemovalCount = 0

    var immediate: [UNNotificationRequest] { added.filter { $0.trigger == nil } }

    func add(_ request: UNNotificationRequest) {
        added.append(request)
        if request.trigger != nil { pending[request.identifier] = request }
    }

    func removePending(identifiers: [String]) {
        identifiers.forEach { pending[$0] = nil }
    }

    func removeDelivered() {
        deliveredRemovalCount += 1
    }

    func removeAll() {
        removeDelivered()
        pending = [:]
    }
}

/// US-280: notes, regions and alerts connected the way AppServices connects them, with no
/// view involved. Only iOS itself is replaced.
final class ProximityTests: XCTestCase {
    @MainActor
    private struct App {
        let container: ModelContainer
        let monitor: FakeRegionMonitor
        let alerts = FakeAlertCenter()
        let geofences: GeofenceManager
        let notifications: NotificationService
        let coordinator: ProximityCoordinator
        var context: ModelContext { container.mainContext }
        var repository: LocusRepository { LocusRepository(modelContext: context) }

        init(defaults: UserDefaults, container: ModelContainer, monitor: FakeRegionMonitor) {
            self.container = container
            self.monitor = monitor
            // Quiet hours have tests of their own, and would make these depend on the time.
            AlertSettings(defaults: defaults).quietHoursEnabled = false
            geofences = GeofenceManager(monitor: monitor, defaults: defaults)
            notifications = NotificationService(alertCenter: alerts, defaults: defaults)
            coordinator = ProximityCoordinator(
                geofences: geofences,
                notifications: notifications,
                placeProvider: { .init(latitude: 0, longitude: 0, accuracy: 10, date: Date()) }
            )
            coordinator.attach(container)
            coordinator.start()
        }
    }

    @MainActor
    private func makeApp(notes: Int = 0, monitor: FakeRegionMonitor? = nil) throws -> App {
        let container = try TestSupport.makeContainer()
        for index in 0..<notes {
            container.mainContext.insert(
                Locus(latitude: Double(index + 1) * 0.01, longitude: 0, audioFileURL: "\(index).m4a")
            )
        }
        try container.mainContext.save()
        return App(
            defaults: try TestSupport.makeDefaults(),
            container: container,
            monitor: monitor ?? FakeRegionMonitor()
        )
    }

    @MainActor
    private func nearestIds(_ app: App) throws -> [String] {
        try app.context.fetch(FetchDescriptor<Locus>())
            .filter { !$0.isArchived && $0.deletedAt == nil }
            .sorted { $0.latitude < $1.latitude }
            .prefix(20)
            .map(\.id.uuidString)
    }

    @MainActor
    func testTwentyFiveNotesRegisterTheNearestTwenty() async throws {
        let app = try makeApp(notes: 25)
        await app.geofences.refresh()

        XCTAssertEqual(Set(app.monitor.current.keys), Set(try nearestIds(app)))
        XCTAssertEqual(app.monitor.highestCount, 20)
    }

    @MainActor
    func testArchiveAndDeleteFreeARegionForTheNextNote() async throws {
        let app = try makeApp(notes: 22)
        await app.geofences.refresh()
        let notes = try app.context.fetch(FetchDescriptor<Locus>()).sorted { $0.latitude < $1.latitude }
        let ids = notes.map(\.id.uuidString)

        try app.repository.setArchived(true, for: [notes[0]])
        try await TestSupport.wait(for: { app.monitor.current[ids[0]] == nil && app.monitor.current[ids[20]] != nil })

        try app.repository.delete([notes[1]])
        try await TestSupport.wait(for: { app.monitor.current[ids[1]] == nil && app.monitor.current[ids[21]] != nil })
        XCTAssertEqual(app.monitor.highestCount, 20)
    }

    @MainActor
    func testRegionsLeftByAnEarlierLaunchAreCleanedUp() async throws {
        let stale = GeofenceRegion(identifier: UUID().uuidString, latitude: 1, longitude: 1, radius: 100)
        let app = try makeApp(notes: 1, monitor: FakeRegionMonitor(existing: [stale]))
        await app.geofences.refresh()
        XCTAssertNil(app.monitor.current[stale.identifier])
        XCTAssertEqual(app.monitor.current.count, 1)
    }

    @MainActor
    func testEnteringARegionSchedulesOneAlert() async throws {
        let app = try makeApp(notes: 1)
        await app.geofences.refresh()
        let note = try XCTUnwrap(try app.context.fetch(FetchDescriptor<Locus>()).first)

        app.monitor.enter(note.id)
        app.monitor.enter(note.id)
        app.monitor.enter(UUID())
        try await TestSupport.wait(for: { !app.alerts.added.isEmpty })
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(app.alerts.added.count, 1)
        XCTAssertNil(app.alerts.added.first?.trigger)
        XCTAssertEqual(app.alerts.added.first?.content.userInfo["locusId"] as? String, note.id.uuidString)
    }

    @MainActor
    func testNoteMadeWhereTheUserStandsIsRegisteredAsAlreadyEntered() async throws {
        let app = try makeApp(notes: 1)
        await app.geofences.refresh()

        let here = Locus(latitude: 0, longitude: 0, audioFileURL: "here.m4a")
        try app.repository.create(here)
        try await TestSupport.wait(for: { app.monitor.current[here.id.uuidString] != nil })

        XCTAssertEqual(app.monitor.assumptions[here.id.uuidString], .some(.some(true)))
    }

    /// US-281: the action arrives on a launch with no screen, so nothing but the
    /// coordinator can handle it.
    @MainActor
    func testArchiveActionArchivesWithoutAnyView() async throws {
        let app = try makeApp(notes: 1)
        await app.geofences.refresh()
        let note = try XCTUnwrap(try app.context.fetch(FetchDescriptor<Locus>()).first)

        await app.notifications.onArchive?(note.id)

        XCTAssertTrue(note.isArchived)
        // Done before the handler returns, because iOS may suspend the app right after.
        XCTAssertTrue(app.monitor.current.isEmpty)
    }
}
