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
    var identityForSignIn: AuthIdentity?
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
        let identity = identityForSignIn ?? AuthIdentity(id: UUID(), email: email, displayName: "Ann")
        cachedIdentity = identity
        send(.signedIn, identity)
        return identity
    }

    func signInWithApple(idToken: String, nonce: String) async throws -> AuthIdentity { throw TestFailure() }

    /// What the next request answers. Nil means it works.
    var requestError: Error?
    var identityForLink: AuthIdentity?
    private(set) var emailsSent: [String] = []
    private(set) var passwords: [String] = []

    func signUp(email: String, password: String, displayName: String) async throws -> AuthIdentity? {
        if let requestError { throw requestError }
        return nil
    }

    func resendConfirmation(email: String) async throws {
        if let requestError { throw requestError }
        emailsSent.append(email)
    }

    func sendPasswordReset(email: String) async throws {
        if let requestError { throw requestError }
        emailsSent.append(email)
    }

    func signIn(withLink url: URL) async throws -> AuthIdentity {
        if let requestError { throw requestError }
        guard let identityForLink else { throw TestFailure() }
        cachedIdentity = identityForLink
        send(.signedIn, identityForLink)
        return identityForLink
    }

    func setPassword(_ password: String) async throws {
        if let requestError { throw requestError }
        passwords.append(password)
    }

    var deletionErrors: [Error] = []
    private(set) var deletionCodes: [String?] = []

    func deleteAccount(appleAuthorizationCode: String?) async throws {
        deletionCodes.append(appleAuthorizationCode)
        if !deletionErrors.isEmpty { throw deletionErrors.removeFirst() }
    }

    func signOut(onlyThisDevice: Bool) async throws {
        signOutScopes.append(onlyThisDevice)
        // Like the SDK: the stored session goes first, then the server is told.
        cachedIdentity = nil
        send(.signedOut)
        if isOffline { throw URLError(.notConnectedToInternet) }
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
    let profileBackend = FakeProfileBackend()
    let defaults: UserDefaults
    private(set) var wipedAccounts: [DeletedAccount] = []
    var deletedAccounts: DeletedAccountStore { DeletedAccountStore(defaults: defaults) }

    init(cached: AuthIdentity? = nil) throws {
        backend = FakeAuthBackend(cached: cached)
        defaults = try TestSupport.makeDefaults()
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
            profiles: ProfileService(backend: profileBackend, defaults: defaults),
            sessionManager: SessionManager(keychain: store, now: { [unowned self] in self.now }),
            loginAttemptTracker: LoginAttemptTracker(keychain: store),
            auditLogger: audit,
            accountLink: AccountLink(defaults: defaults),
            deletedAccounts: deletedAccounts
        )
        auth.attach(modelContext: container.mainContext)
        auth.wipeLocalData = { [unowned self] in self.wipedAccounts.append($0) }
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
        XCTAssertEqual(fixture.backend.signOutScopes, [true])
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
        XCTAssertEqual(fixture.backend.signOutScopes, [true], "A forgotten tablet must not sign the phone out")
    }

    // MARK: - Links from account emails (US-249, US-297)

    private struct ServerError: Error { let errorCode: String }

    @MainActor
    func testSignUpThatNeedsConfirmingSaysSo() async throws {
        let fixture = try AuthFixture()
        let new = try await fixture.auth.signUp(email: "new@example.com", password: "Longenough1!", displayName: "New")
        XCTAssertEqual(new, .confirmationRequired)
        XCTAssertFalse(fixture.auth.isAuthenticated)

        // The same answer, or anyone could find out who has an account.
        fixture.backend.requestError = ServerError(errorCode: "user_already_exists")
        let existing = try await fixture.auth.signUp(email: "ann@example.com", password: "Longenough1!", displayName: "Ann")
        XCTAssertEqual(existing, new)
        XCTAssertNil(fixture.auth.errorMessage)
    }

    @MainActor
    func testConfirmationLinkSignsIn() async throws {
        let fixture = try AuthFixture()
        _ = try await fixture.auth.signUp(email: "ann@example.com", password: "Longenough1!", displayName: "Ann")
        fixture.relaunch()
        fixture.backend.identityForLink = ann

        let link = try XCTUnwrap(URL(string: "lociate://auth-callback?code=abc"))
        XCTAssertTrue(AccountLink.isCallback(link))
        let outcome = await fixture.auth.handleAccountLink(link)

        XCTAssertEqual(outcome, .confirmed)
        XCTAssertEqual(fixture.auth.accountState, .signedIn(ann.id))
    }

    /// Nothing in the link says it is for a new password, so the app has to remember.
    @MainActor
    func testPasswordLinkAsksForANewPassword() async throws {
        let fixture = try AuthFixture()
        _ = try await fixture.auth.signUp(email: "ann@example.com", password: "Longenough1!", displayName: "Ann")
        try await fixture.auth.resetPassword(email: "ann@example.com")
        fixture.relaunch()
        fixture.backend.identityForLink = ann
        let link = try XCTUnwrap(URL(string: "lociate://auth-callback?code=abc"))

        let outcome = await fixture.auth.handleAccountLink(link)
        XCTAssertEqual(outcome, .newPassword)

        do {
            try await fixture.auth.setPassword("short")
            XCTFail("Seven characters or fewer should be refused")
        } catch {
            XCTAssertEqual(fixture.auth.errorMessage, AuthError.passwordTooShort.localizedDescription)
        }
        try await fixture.auth.setPassword("Muchbetter2!")
        XCTAssertEqual(fixture.backend.passwords, ["Muchbetter2!"])
        XCTAssertNil(fixture.auth.errorMessage)
    }

    @MainActor
    func testALinkThatDoesNotWorkSaysWhy() async throws {
        let fixture = try AuthFixture()
        try await fixture.auth.resetPassword(email: "ann@example.com")
        let link = try XCTUnwrap(URL(string: "lociate://auth-callback?error_code=otp_expired"))
        var messages: Set<String> = []
        for error in [ServerError(errorCode: "otp_expired"), URLError(.notConnectedToInternet)] as [Error] {
            fixture.backend.requestError = error
            guard case .failed(let message) = await fixture.auth.handleAccountLink(link) else {
                return XCTFail("The link should have failed")
            }
            messages.insert(message)
        }
        XCTAssertEqual(messages.count, 2)
        XCTAssertFalse(fixture.auth.isAuthenticated)

        // Offline, the link is still good: it has to work on the second try.
        fixture.backend.requestError = nil
        fixture.backend.identityForLink = ann
        let outcome = await fixture.auth.handleAccountLink(link)
        XCTAssertEqual(outcome, .newPassword)
    }

    @MainActor
    func testResetShowsOnlyWhatTheUserCanFix() async throws {
        let fixture = try AuthFixture()

        // Would give away that the address has no account.
        fixture.backend.requestError = ServerError(errorCode: "user_not_found")
        try await fixture.auth.resetPassword(email: "nobody@example.com")
        XCTAssertNil(fixture.auth.errorMessage)

        for error in [URLError(.notConnectedToInternet), ServerError(errorCode: "over_email_send_rate_limit")] as [Error] {
            fixture.backend.requestError = error
            do {
                try await fixture.auth.resetPassword(email: "ann@example.com")
                XCTFail("This should be reported")
            } catch {
                XCTAssertNotNil(fixture.auth.errorMessage)
            }
        }

        fixture.backend.requestError = nil
        try await fixture.auth.resendConfirmation(email: "ann@example.com")
        XCTAssertNil(fixture.auth.errorMessage, "An old problem is cleared")
        XCTAssertEqual(fixture.backend.emailsSent, ["ann@example.com"])
    }

    @MainActor
    func testUnconfirmedSignInIsNotAWrongPassword() async throws {
        let fixture = try AuthFixture()
        fixture.backend.signInError = ServerError(errorCode: "email_not_confirmed")
        for _ in 0..<12 {
            do {
                try await fixture.auth.signIn(email: "ann@example.com", password: "Longenough1!")
                XCTFail("Sign-in should have failed")
            } catch AuthError.emailNotConfirmed {
                XCTAssertEqual(fixture.auth.errorMessage, AuthError.emailNotConfirmed.localizedDescription)
            }
        }
        XCTAssertFalse(fixture.auth.loginAttemptTracker.isLockedOut)
    }

    @MainActor
    func testInvalidAddressIsExplained() async throws {
        let fixture = try AuthFixture()
        do {
            try await fixture.auth.signIn(email: "ann", password: "x")
            XCTFail("Sign-in should have failed")
        } catch {
            XCTAssertEqual(fixture.auth.errorMessage, AuthError.invalidEmail.localizedDescription)
        }
    }

    // MARK: - Account deletion

    /// US-292: a failed deletion used to erase the phone and leave the account.
    @MainActor
    func testFailedDeletionChangesNothingHere() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        let failures: [(Error, AccountDeletionError)] = [
            (URLError(.notConnectedToInternet), .offline),
            (SyncRejection(code: "reauth_required"), .signInRequired),
            (SyncRejection(code: "internal_error", message: "Reference 42"), .failed("Reference 42")),
        ]
        for (error, expected) in failures {
            fixture.backend.deletionErrors = [error]
            do {
                try await fixture.auth.deleteAccount()
                XCTFail("Deletion should have failed")
            } catch {
                XCTAssertEqual(error as? AccountDeletionError, expected)
            }
            XCTAssertEqual(fixture.auth.accountState, .signedIn(ann.id))
            XCTAssertNotNil(fixture.auth.currentUser)
        }
        XCTAssertTrue(fixture.wipedAccounts.isEmpty)
        XCTAssertTrue(fixture.deletedAccounts.all.isEmpty)
        XCTAssertEqual(fixture.push.deletedCount, 0)
    }

    @MainActor
    func testDeletionAfterSigningInAgain() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        fixture.backend.deletionErrors = [SyncRejection(code: "reauth_required")]
        try? await fixture.auth.deleteAccount()

        XCTAssertTrue(fixture.auth.canReauthenticateWithPassword)
        XCTAssertFalse(fixture.auth.canReauthenticateWithApple)
        fixture.backend.identityForSignIn = ann
        try await fixture.auth.reauthenticate(password: "correct horse")
        try await fixture.auth.deleteAccount(appleAuthorizationCode: "code")

        XCTAssertEqual(fixture.backend.deletionCodes, [nil, "code"])
        XCTAssertEqual(fixture.wipedAccounts.map(\.authId), [ann.id])
        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertEqual(fixture.backend.signOutScopes, [true])
        XCTAssertEqual(fixture.push.deletedCount, 1)
        XCTAssertNil(fixture.auth.currentUser)
    }

    @MainActor
    func testNewDisplayNameReachesTheServer() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        try await fixture.auth.setDisplayName("  Ann B ")
        XCTAssertEqual(fixture.auth.currentUser?.displayName, "Ann B")
        XCTAssertEqual(fixture.profileBackend.updates, [ProfileUpdate(displayName: "Ann B")])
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
        XCTAssertEqual(fixture.backend.signOutScopes, [true], "The user's other devices stay signed in")
        XCTAssertNil(fixture.auth.sessionNotice, "The user asked for this, so nothing to explain")
    }

    @MainActor
    func testSigningOutEverywhereEndsEverySession() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        try await fixture.auth.signOutEverywhere()

        XCTAssertEqual(fixture.backend.signOutScopes, [false])
        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertNil(fixture.auth.sessionNotice)
    }

    @MainActor
    func testSigningOutEverywhereOfflineSaysThatOtherDevicesStaySignedIn() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        fixture.backend.isOffline = true
        try await fixture.auth.signOutEverywhere()

        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertNotNil(fixture.auth.sessionNotice)
    }

    @MainActor
    func testOfflineSignOutEndsTheSessionOnThisDevice() async throws {
        let fixture = try AuthFixture(cached: ann)
        await fixture.auth.restoreSession()
        fixture.backend.isOffline = true
        try await fixture.auth.signOut()

        XCTAssertEqual(fixture.backend.signOutScopes, [true])
        XCTAssertNil(fixture.auth.sessionNotice)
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
        let container = fixture.container
        let context = container.mainContext
        let documents = try TestSupport.makeDirectory()
        let oldAudio = documents.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: oldAudio, withIntermediateDirectories: true)
        let recordings = [documents, oldAudio].map { $0.appendingPathComponent("a.m4a") }
        for url in recordings { try Data("audio".utf8).write(to: url) }

        context.insert(Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a"))
        context.insert(Household(name: "Smith", ownerId: UUID(), inviteCode: "", inviteExpiresAt: .distantPast))
        context.insert(HouseholdMember(householdId: UUID(), userId: UUID(), displayName: "Ann", role: .owner))
        try context.save()
        fixture.audit.log(event: .biometricUnlock)
        let widget = try TestSupport.makeDefaults()
        widget.set(1.5, forKey: "widget_last_latitude")
        fixture.defaults.set(true, forKey: "loci_edited_transcription_x")
        fixture.defaults.set(true, forKey: "quiet_choice")
        let keyID = KeychainItemID(service: nil, account: KeychainService.audioEncryptionKey)
        fixture.keychain.items[keyID] = .init(data: Data([1]), accessibility: .afterFirstUnlock)

        fixture.auth.wipeLocalData = { account in
            LocalDataWiper(
                container: container,
                documentsDirectory: documents,
                temporaryDirectory: documents,
                defaults: fixture.defaults,
                widgetDefaults: widget,
                keychain: KeychainItemStore(backend: fixture.keychain)
            ).wipe(account)
        }
        try await fixture.auth.deleteAccount()

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UserProfile>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Locus>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Household>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<HouseholdMember>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AuditLogEntry>()), 0)
        for url in recordings {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertNil(fixture.keychain.items[keyID])
        XCTAssertNil(widget.object(forKey: "widget_last_latitude"))
        XCTAssertNil(fixture.defaults.object(forKey: "loci_edited_transcription_x"))
        XCTAssertNotNil(fixture.defaults.object(forKey: "quiet_choice"))
        XCTAssertEqual(fixture.auth.accountState, .signedOut)
        XCTAssertEqual(fixture.push.deletedCount, 1)
    }

    /// The wipe tells accounts apart by the server's id, which nobody can ask for afterwards.
    @MainActor
    func testADeletedAccountIsOnTheListWithItsIdBeforeAnythingIsRemoved() async throws {
        let fixture = try AuthFixture(cached: ann)
        let userId = UUID()
        fixture.profileBackend.profile = RemoteProfile(
            id: userId, displayName: "Ann", subscriptionTier: "free", digestEnabled: true, timezone: "UTC"
        )
        await fixture.auth.restoreSession()
        var listed: [DeletedAccount] = []
        fixture.auth.wipeLocalData = { _ in listed = fixture.deletedAccounts.all }
        try await fixture.auth.deleteAccount()

        XCTAssertEqual(listed.map(\.authId), [ann.id])
        XCTAssertEqual(listed.first?.userId, userId)
        XCTAssertEqual(listed.first?.emailDigest, SecurityAuditLogger.digest(ofEmail: "ann@example.com"))
        XCTAssertEqual(fixture.deletedAccounts.all, listed, "It leaves the list once everything is gone")
        fixture.deletedAccounts.remove(authId: ann.id)
        XCTAssertTrue(fixture.deletedAccounts.all.isEmpty)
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
