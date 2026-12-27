import XCTest

@testable import Lociate

@MainActor
private final class FakeTokenStore: PushTokenStore {
    var isSignedIn = true
    var isOffline = false
    /// The account's phones.
    var phones: Set<String> = []

    func save(_ token: String) async throws {
        if isOffline { throw URLError(.notConnectedToInternet) }
        phones.insert(token)
    }

    func clear(_ token: String) async throws {
        if isOffline { throw URLError(.notConnectedToInternet) }
        phones.remove(token)
    }
}

@MainActor
private final class FakePushDevice: PushRegistering {
    var authorized = true
    private(set) var isRegistered = false

    func isAuthorized() async -> Bool { authorized }
    func register() { isRegistered = true }
    func unregister() { isRegistered = false }
}

/// US-195: pushes are about an account, so they stop when it leaves the phone.
final class PushRegistrationTests: XCTestCase {
    @MainActor
    private func makeService(
        _ store: FakeTokenStore, _ device: FakePushDevice
    ) throws -> PushRegistrationService {
        PushRegistrationService(defaults: try TestSupport.makeDefaults(), store: store, device: device)
    }

    @MainActor
    func testSigningOutClearsTheTokenAndGivesItUp() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        let service = try makeService(store, device)
        service.registerIfAuthorized(isAuthorized: true)
        service.handleRegistration(deviceToken: Data([0xAB, 0x01]))
        try await TestSupport.wait(for: { store.phones == ["ab01"] })

        await service.handleSignOut()

        XCTAssertEqual(store.phones, [])
        XCTAssertFalse(device.isRegistered)
    }

    @MainActor
    func testSigningOutOfflineStillStopsPushesToThisPhone() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        let service = try makeService(store, device)
        service.registerIfAuthorized(isAuthorized: true)
        service.handleRegistration(deviceToken: Data([0xAB]))
        try await TestSupport.wait(for: { store.phones == ["ab"] })

        store.isOffline = true
        await service.handleSignOut()

        XCTAssertEqual(store.phones, ["ab"], "The server could not be told")
        XCTAssertFalse(device.isRegistered, "so the phone has to refuse")
    }

    @MainActor
    func testAnotherDevicesTokenSurvivesTheSignOut() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        let service = try makeService(store, device)
        service.handleRegistration(deviceToken: Data([0xAB]))
        store.phones.insert("other phone")
        try await TestSupport.wait(for: { store.phones.count == 2 })

        await service.handleSignOut()

        XCTAssertEqual(store.phones, ["other phone"])
    }

    @MainActor
    func testASignedOutPhoneRegistersOnlyAfterTheNextSignIn() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        let service = try makeService(store, device)
        store.isSignedIn = false
        service.registerIfAuthorized(isAuthorized: true)
        XCTAssertFalse(device.isRegistered, "Coming to the foreground must not undo the sign-out")

        store.isSignedIn = true
        await service.handleSignIn()
        XCTAssertTrue(device.isRegistered)

        service.handleRegistration(deviceToken: Data([0xCD]))
        try await TestSupport.wait(for: { store.phones == ["cd"] })
    }

    @MainActor
    func testEveryLaunchTellsTheServerAgain() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        let defaults = try TestSupport.makeDefaults()
        let first = PushRegistrationService(defaults: defaults, store: store, device: device)
        first.handleRegistration(deviceToken: Data([0xAB]))
        try await TestSupport.wait(for: { store.phones == ["ab"] })

        store.phones = []
        let second = PushRegistrationService(defaults: defaults, store: store, device: device)
        second.handleRegistration(deviceToken: Data([0xAB]))
        try await TestSupport.wait(for: { store.phones == ["ab"] })
    }

    @MainActor
    func testTurningNotificationsOffGivesTheTokenUp() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        let service = try makeService(store, device)
        service.registerIfAuthorized(isAuthorized: true)
        service.handleRegistration(deviceToken: Data([0xAB]))
        try await TestSupport.wait(for: { store.phones == ["ab"] })

        service.registerIfAuthorized(isAuthorized: false)
        try await TestSupport.wait(for: { store.phones.isEmpty && !device.isRegistered })
    }

    @MainActor
    func testNothingIsRegisteredWithoutPermission() async throws {
        let store = FakeTokenStore(), device = FakePushDevice()
        device.authorized = false
        await (try makeService(store, device)).handleSignIn()
        XCTAssertFalse(device.isRegistered)
    }
}
