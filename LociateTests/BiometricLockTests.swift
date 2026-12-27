import SwiftUI
import UIKit
import XCTest

@testable import Lociate

/// US-298. When the app locks, and the window that covers it.
final class BiometricLockTests: XCTestCase {
    @MainActor
    private func makeService(
        isEnabled: Bool = true,
        checkOwner: @escaping BiometricLockService.OwnerCheck = { _ in true }
    ) throws -> BiometricLockService {
        let defaults = try TestSupport.makeDefaults()
        defaults.set(isEnabled, forKey: "loci_biometric_lock_enabled")
        return BiometricLockService(defaults: defaults, checkOwner: checkOwner)
    }

    @MainActor
    func testLockedFromTheFirstFrame() throws {
        XCTAssertTrue(try makeService().isLocked)
        XCTAssertFalse(try makeService(isEnabled: false).isLocked)
    }

    /// Simulators have no Face ID enrolled, like a phone where it was taken away.
    @MainActor
    func testTheLockCanBeTurnedOffWithoutBiometrics() throws {
        let service = try makeService()
        try XCTSkipIf(service.canUseBiometrics(), "This device has biometrics")
        XCTAssertTrue(service.canChangeLock)
        service.isBiometricLockEnabled = false
        XCTAssertFalse(service.canChangeLock)
        service.lockIfNeeded()
        XCTAssertFalse(service.isLocked)
    }

    // MARK: - The window

    /// Sheets and alerts are drawn above everything in the app's own window, and used to
    /// stay readable while the app was locked.
    @MainActor
    func testTheShieldIsAboveAnOpenSheetAndLeavesItOpen() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let app = UIWindow(windowScene: scene)
        app.rootViewController = UIViewController()
        app.makeKeyAndVisible()
        defer { app.isHidden = true }
        let sheet = UIViewController()
        let field = UITextField(frame: CGRect(x: 0, y: 100, width: 200, height: 44))
        field.text = "not saved yet"
        sheet.view.addSubview(field)
        app.rootViewController?.present(sheet, animated: false)

        let lock = try makeService()
        let shield = PrivacyShield()
        let windowsBefore = Set(scene.windows)
        shield.update(phase: .active, lock: lock)

        let cover = try XCTUnwrap(scene.windows.first { !windowsBefore.contains($0) && !$0.isHidden })
        XCTAssertGreaterThan(cover.windowLevel, .alert)
        XCTAssertEqual(cover.frame, app.frame)
        XCTAssertTrue(cover.isKeyWindow, "The keyboard must not reach what is underneath")
        XCTAssertTrue(app.accessibilityElementsHidden, "VoiceOver must not read it either")
        XCTAssertFalse(cover.accessibilityElementsHidden)

        let isUnlocked = try await lock.authenticate()
        XCTAssertTrue(isUnlocked)
        shield.update(phase: .active, lock: lock)
        XCTAssertTrue(cover.isHidden)
        XCTAssertFalse(app.accessibilityElementsHidden)
        XCTAssertTrue(app.isKeyWindow)
        XCTAssertTrue(app.rootViewController?.presentedViewController === sheet)
        XCTAssertEqual(field.text, "not saved yet")
    }

    /// What the app switcher photographs, also without the lock.
    @MainActor
    func testLeavingTheAppCoversItAndReturningDoesNotLockIt() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let lock = try makeService(isEnabled: false)
        let shield = PrivacyShield()
        let windowsBefore = Set(scene.windows)
        func cover() -> UIWindow? {
            scene.windows.first { !windowsBefore.contains($0) && !$0.isHidden }
        }
        shield.update(phase: .active, lock: lock)
        XCTAssertNil(cover())
        shield.update(phase: .inactive, lock: lock)
        XCTAssertNotNil(cover())
        shield.update(phase: .background, lock: lock)
        XCTAssertNotNil(cover())
        shield.update(phase: .active, lock: lock)
        XCTAssertNil(cover())
    }

    // MARK: - When it locks

    @MainActor
    func testUnlockingLastsUntilTheAppIsLeft() async throws {
        let service = try makeService()
        let isUnlocked = try await service.authenticate()
        XCTAssertTrue(isUnlocked)
        service.lockIfNeeded()
        XCTAssertFalse(service.isLocked)

        service.recordBackgroundTransition()
        service.lockIfNeeded()
        XCTAssertTrue(service.isLocked)
    }

    /// The prompt makes the app inactive and active again, which must not lock it or ask
    /// a second time.
    @MainActor
    func testThePromptDoesNotLockTheApp() async throws {
        var service: BiometricLockService?
        var promptCount = 0
        service = try makeService(isEnabled: false) { _ in
            promptCount += 1
            service?.isBiometricLockEnabled = true
            service?.lockIfNeeded()
            let second = try await service?.authenticate()
            XCTAssertEqual(second, false)
            return true
        }
        let isConfirmed = try await XCTUnwrap(service).confirmOwner(reason: "Export")
        XCTAssertTrue(isConfirmed)
        XCTAssertEqual(service?.isLocked, false)
        XCTAssertEqual(service?.isAuthenticating, false)
        XCTAssertEqual(promptCount, 1)
    }

    @MainActor
    func testCancellingKeepsTheAppLocked() async throws {
        let service = try makeService { _ in throw TestFailure() }
        do {
            _ = try await service.authenticate()
            XCTFail("This should have failed")
        } catch {
            XCTAssertTrue(service.isLocked)
        }
    }

    func testFaceIDPromptTextIsRegistered() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String
        XCTAssertFalse((text ?? "").isEmpty, "Without it iOS ends the app when Face ID is asked for")
    }
}
