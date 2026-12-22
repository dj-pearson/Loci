import Observation
import XCTest

@testable import Lociate

/// US-275: these were computed from UserDefaults, which `@Observable` cannot see, so
/// finishing onboarding left a blank screen until the next launch.
final class ObservedSettingsTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        var isSet = false
    }

    @MainActor
    private func assertObserved(
        _ read: () -> Void,
        change: () -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let didChange = Flag()
        withObservationTracking(read) { didChange.isSet = true }
        change()
        XCTAssertTrue(didChange.isSet, "The change was not observed", file: file, line: line)
    }

    @MainActor
    func testFinishingOnboardingIsObservedAndRemembered() throws {
        let defaults = try TestSupport.makeDefaults()
        let model = OnboardingViewModel(defaults: defaults)
        XCTAssertFalse(model.hasCompletedOnboarding)

        assertObserved({ _ = model.hasCompletedOnboarding }, change: {
            // Every step to the end, as the user would.
            for _ in OnboardingStep.allCases { model.advance() }
        })

        XCTAssertTrue(model.hasCompletedOnboarding)
        XCTAssertTrue(OnboardingViewModel(defaults: defaults).hasCompletedOnboarding)
    }

    @MainActor
    func testNotificationSettingsAreObservedAndRemembered() throws {
        let defaults = try TestSupport.makeDefaults()
        let model = SettingsViewModel(defaults: defaults)
        assertObserved({ _ = model.notificationsEnabled }, change: { model.notificationsEnabled = true })
        assertObserved({ _ = model.quietHoursStart }, change: { model.quietHoursStart = Date(timeIntervalSince1970: 0) })

        // NotificationService reads this key directly.
        XCTAssertTrue(defaults.bool(forKey: "loci_notifications_enabled"))
        XCTAssertEqual(SettingsViewModel(defaults: defaults).quietHoursStart, Date(timeIntervalSince1970: 0))
    }

    @MainActor
    func testBiometricLockIsObservedAndRemembered() throws {
        let defaults = try TestSupport.makeDefaults()
        let service = BiometricLockService(defaults: defaults)
        assertObserved({ _ = service.isBiometricLockEnabled }, change: { service.isBiometricLockEnabled = true })
        XCTAssertTrue(BiometricLockService(defaults: defaults).isBiometricLockEnabled)
    }

    @MainActor
    func testAnalyticsOptOutIsObservedAndDropsEvents() throws {
        let defaults = try TestSupport.makeDefaults()
        var tracked: [AnalyticsEvent] = []
        let analytics = AnalyticsService(defaults: defaults) { event, _ in tracked.append(event) }
        analytics.trackAppLaunch()
        assertObserved({ _ = analytics.isOptedOut }, change: { analytics.isOptedOut = true })
        analytics.trackAppLaunch()

        XCTAssertEqual(tracked, [.appLaunch])
        XCTAssertTrue(AnalyticsService(defaults: defaults).isOptedOut)
    }

    // MARK: - Analytics identity (US-278)

    @MainActor
    func testUserSetBeforeConfigureIsRememberedAsAHash() throws {
        let analytics = AnalyticsService(defaults: try TestSupport.makeDefaults())
        let id = UUID().uuidString
        analytics.setUser(id: id)
        let hash = try XCTUnwrap(analytics.userHash)
        XCTAssertEqual(hash.count, 64)
        XCTAssertFalse(hash.contains(id.lowercased()))

        analytics.clearUser()
        XCTAssertNil(analytics.userHash)
    }
}
