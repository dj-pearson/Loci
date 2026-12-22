import XCTest

@testable import Lociate

/// US-298. The window that covers the app needs a device; what decides whether the app is
/// locked does not.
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
