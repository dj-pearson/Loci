import Foundation
import SwiftData
import XCTest

@testable import Lociate

@MainActor
private final class FakeAuthBackend: AuthBackend {
    let events: AsyncStream<(event: AuthBackendEvent, identity: AuthIdentity?)>
    private let continuation: AsyncStream<(event: AuthBackendEvent, identity: AuthIdentity?)>.Continuation

    var cachedIdentity: AuthIdentity?
    var isSessionStoreLocked = false
    var validationError: Error?
    var signInError: Error?
    var isOffline = false
    private(set) var signOutScopes: [Bool] = []

    init(cached: AuthIdentity? = nil) {
        cachedIdentity = cached
        (events, continuation) = AsyncStream.makeStream(
            of: (event: AuthBackendEvent, identity: AuthIdentity?).self
        )
    }

    func send(_ event: AuthBackendEvent, _ identity: AuthIdentity? = nil) {
        continuation.yield((event: event, identity: identity))
    }

    /// Runs while the server is being asked, like a user tapping something meanwhile.
    var duringValidation: (@MainActor () async -> Void)?

    func validateSession() async throws -> AuthIdentity {
        let identity = cachedIdentity
        if let duringValidation {
            await duringValidation()
            if let identity { return identity }
        }
        if let validationError { throw validationError }
        guard let cachedIdentity else { throw TestFailure() }
        return cachedIdentity
    }

    func signIn(email: String, password: String) async throws -> AuthIdentity {
        if let signInError { throw signInError }
        let identity = AuthIdentity(id: UUID(), email: email, displayName: "Ann")
        cachedIdentity = identity
        send(.signedIn, identity)
        return identity
    }

    func signInWithApple(idToken: String, nonce: String) async throws -> AuthIdentity { throw TestFailure() }
    func signUp(email: String, password: String, displayName: String) async throws -> AuthIdentity? { nil }
    func sendPasswordReset(email: String) async throws {}
    func deleteAccount() async throws {}

    func signOut(onlyThisDevice: Bool) async throws {
        signOutScopes.append(onlyThisDevice)
        if isOffline && !onlyThisDevice { throw URLError(.notConnectedToInternet) }
        cachedIdentity = nil
        send(.signedOut)
    }
}

@MainActor
private final class SpyPushTokens: PushTokenSyncing {
    private(set) var signInCount = 0
    private(set) var signOutCount = 0
    private(set) var deletedCount = 0

    func handleSignIn() async { signInCount += 1 }
    func handleSignOut() async { signOutCount += 1 }
    func handleAccountDeleted() { deletedCount += 1 }
}

/// Everything one test needs, wired together the way the app does it.
@MainActor
private final class AuthFixture {
    let backend: FakeAuthBackend
    let push = SpyPushTokens()
    let keychain = FakeKeychain()
    let audit = SecurityAuditLogger()
    let container: ModelContainer
    var now = Date()
    private(set) var auth: AuthService!

    init(cached: AuthIdentity? = nil) throws {
        backend = FakeAuthBackend(cached: cached)
        container = try TestSupport.makeContainer()
        audit.attach(modelContext: container.mainContext)
        relaunch()
    }

    /// A new service over the same storage, as after a cold launch.
    func relaunch() {
        let store = KeychainItemStore(backend: keychain)
        auth = AuthService(
            backend: backend,
            pushTokens: push,
            sessionManager: SessionManager(keychain: store, now: { [unowned self] in self.now }),
            loginAttemptTracker: LoginAttemptTracker(keychain: store),
            auditLogger: audit
        )
        auth.attach(modelContext: container.mainContext)
    }

    func summary() -> AccountSummary {
        AccountSummary(auth: auth, tier: .free)
    }

    func loggedEvents() -> [String] {
        audit.recentEntries(modelContext: container.mainContext).map(\.eventType)
    }
}

/// US-273: nothing handled the stored session at launch, and Settings kept its own copy
/// of the account that was never filled in.
final class AuthServiceTests: XCTestCase {
    private let ann = AuthIdentity(id: UUID(), email: "ann@example.com", displayName: "Ann")

    // MARK: - Restore

    @MainActor
    func testInitialSessionRestoresTheAccount() async throws {
        let fixture = try AuthFixture(cached: ann)
        XCTAssertEqual(fixture.auth.accountState, .unknown)

        fixture.backend.send(.initialSession, ann)
        try await TestSupport.wait(for: { fixture.auth.isAuthenticated })

        XCTAssertEqual(fixture.auth.accountState, .signedIn(ann.id))
        XCTAssertEqual(fixture.auth.currentUser?.displayName, "Ann")
    }

    @MainActor
    func testInitialSessionWithNothingStoredIsSignedOut() async throws {
        let fixture = try AuthFixture()
        fixture.backend.send(.initialSession)
        try await TestSupport.wait(for: { fixture.auth.accountState == .signedOut })
        XCTAssertNil(fixture.auth.sessionNotice)
    }

    @MainActor
    func testOfflineRestoreStaysSignedInHoweverOften() async throws {
        let fixture = try AuthFixture(cached: ann)
        fixture.backend.validationError = URLError(.notConnectedToInternet)
        for _ in 0..<5 {
            await fixture.auth.restoreSession()
            XCTAssertTrue(fixture.auth.isAuthenticated)
            fixture.relaunch()
        }
        XCTAssertTrue(fixture.backend.signOutScopes.isEmpty)
    }

    @MainActor
    func testRejectedRefreshTokenSignsOutAndSaysWhy() async throws {
        struct APIError: Error { let errorCode = "refresh_token_not_found" }
        let fixture = try AuthFixture(cached: ann)
        fixture.backend.validationError = APIError()

        await fixture.auth.restoreSession()

        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertNotNil(fixture.auth.sessionNotice)
        XCTAssertNil(fixture.auth.currentUser)
        XCTAssertEqual(fixture.push.signOutCount, 1)
    }

    @MainActor
    func testSigningOutDuringRestoreStaysSignedOut() async throws {
        let fixture = try AuthFixture(cached: ann)
        fixture.backend.duringValidation = { try? await fixture.auth.signOut() }
        await fixture.auth.restoreSession()
        XCTAssertEqual(fixture.auth.accountState, .signedOut)
    }

    @MainActor
    func testLockedPhoneIsNotSignedOut() async throws {
        let fixture = try AuthFixture()
        fixture.backend.isSessionStoreLocked = true
        await fixture.auth.restoreSession()
        XCTAssertEqual(fixture.auth.accountState, .unknown)

        // Unlocked and opened.
        fixture.backend.isSessionStoreLocked = false
        fixture.backend.cachedIdentity = ann
        await fixture.auth.handleForeground()
        XCTAssertEqual(fixture.auth.accountState, .signedIn(ann.id))
    }

    // MARK: - Inactivity

    @MainActor
    func testDailyUseNeverExpires() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.handleForeground()
        for _ in 0..<30 {
            fixture.now.addTimeInterval(24 * 60 * 60)
            await fixture.auth.handleForeground()
            XCTAssertTrue(fixture.auth.isAuthenticated)
        }
    }

    @MainActor
    func testLongInactivityExpiresTheSession() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.handleForeground()
        fixture.now.addTimeInterval(TimeInterval(AppConstants.sessionInactivityTimeoutDays + 1) * 86_400)
        await fixture.auth.handleForeground()

        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertEqual(fixture.auth.sessionNotice, SessionManager.ExpiryReason.inactivity.message)
    }

    // MARK: - Settings

    @MainActor
    func testSettingsFollowTheService() async throws {
        let fixture = try AuthFixture()
        await fixture.auth.restoreSession()
        XCTAssertFalse(fixture.summary().isSignedIn)

        try await fixture.auth.signIn(email: "ann@example.com", password: "correct horse")
        XCTAssertEqual(fixture.summary().isSignedIn, fixture.auth.isAuthenticated)
        XCTAssertTrue(fixture.summary().isSignedIn)
        XCTAssertEqual(fixture.summary().displayName, "Ann")
        XCTAssertEqual(fixture.summary().email, "ann@example.com")

        try await fixture.auth.signOut()
        XCTAssertFalse(fixture.summary().isSignedIn)
        XCTAssertNil(fixture.summary().email)
    }

    // MARK: - Sign out

    @MainActor
    func testSignOutEndsTheSessionAndClearsThePushToken() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        try await fixture.auth.signOut()

        XCTAssertNil(fixture.backend.cachedIdentity)
        XCTAssertEqual(fixture.push.signOutCount, 1)
        XCTAssertEqual(fixture.backend.signOutScopes, [false])
        XCTAssertNil(fixture.auth.sessionNotice, "The user asked for this, so nothing to explain")
    }

    @MainActor
    func testOfflineSignOutEndsTheSessionOnThisDevice() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        fixture.backend.isOffline = true
        try await fixture.auth.signOut()

        XCTAssertEqual(fixture.backend.signOutScopes, [false, true])
        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertNil(fixture.backend.cachedIdentity)
    }

    @MainActor
    func testLateSignedOutEventDoesNotUndoANewSignIn() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()

        // The event is stale: a session is stored.
        fixture.backend.send(.signedOut)
        fixture.backend.send(.userUpdated, AuthIdentity(id: ann.id, email: "new@example.com"))
        try await TestSupport.wait(for: { fixture.auth.supabaseEmail == "new@example.com" })
        XCTAssertTrue(fixture.auth.isAuthenticated)
    }

    @MainActor
    func testSignInHandsThePushTokenToTheAccount() async throws {
        let fixture = try AuthFixture()
        try await fixture.auth.signIn(email: "ann@example.com", password: "correct horse")
        try await TestSupport.wait(for: { fixture.push.signInCount == 1 })
    }

    @MainActor
    func testDeletingTheAccountRemovesTheLocalProfile() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        try await fixture.auth.deleteAccount(modelContext: fixture.container.mainContext)

        XCTAssertEqual(try fixture.container.mainContext.fetchCount(FetchDescriptor<UserProfile>()), 0)
        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertEqual(fixture.push.deletedCount, 1)
    }

    // MARK: - Security log (US-278)

    @MainActor
    func testSignInFailureAndSignOutAreLogged() async throws {
        let fixture = try AuthFixture()
        fixture.backend.signInError = TestFailure()
        try? await fixture.auth.signIn(email: "ann@example.com", password: "wrong")
        fixture.backend.signInError = nil
        try await fixture.auth.signIn(email: "ann@example.com", password: "correct horse")
        try await fixture.auth.signOut()

        let events = fixture.loggedEvents()
        for expected in [SecurityAuditEvent.signInFailure, .signInSuccess, .signOut] {
            XCTAssertTrue(events.contains(expected.rawValue), "\(expected) is missing from \(events)")
        }
    }

    @MainActor
    func testEventsBeforeTheStoreOpensAreKept() throws {
        let logger = SecurityAuditLogger()
        logger.log(event: .biometricUnlock)
        let container = try TestSupport.makeContainer()
        logger.attach(modelContext: container.mainContext)
        XCTAssertEqual(logger.recentEntries(modelContext: container.mainContext).count, 1)
    }

    // MARK: - Classifying refresh failures

    func testOnlyExplicitRejectionsEndASession() {
        struct Named: Error, CustomStringConvertible { let description: String }

        for text in ["refresh_token_not_found", "Invalid Refresh Token: Already Used", "sessionMissing", "user_banned"] {
            XCTAssertTrue(AuthFailureClassifier.isSessionEnded(Named(description: text)), text)
        }
        for text in ["500 Internal Server Error", "over_request_rate_limit", "unexpected_failure"] {
            XCTAssertFalse(AuthFailureClassifier.isSessionEnded(Named(description: text)), text)
        }
        XCTAssertFalse(AuthFailureClassifier.isSessionEnded(URLError(.timedOut)))
    }

    // MARK: - Lockout (US-278)

    @MainActor
    func testAddressesWithTheSameEndingHaveSeparateLockouts() {
        let tracker = LoginAttemptTracker(keychain: KeychainItemStore(backend: FakeKeychain()))
        for _ in 0..<3 {
            tracker.recordFailure(email: "ann.smith@gmail.com")
        }
        XCTAssertNotNil(tracker.checkAllowed(email: " Ann.Smith@gmail.com "))
        XCTAssertNil(tracker.checkAllowed(email: "bob.smith@gmail.com"))
    }
}
