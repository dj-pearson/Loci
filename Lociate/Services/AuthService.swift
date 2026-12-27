import AuthenticationServices
import Foundation
import SwiftData

/// The APNs token calls a change of account has to make.
@MainActor
protocol PushTokenSyncing: AnyObject {
    func handleSignIn() async
    func handleSignOut() async
    func handleAccountDeleted()
}

/// Owns who is signed in. Views read it from the environment and keep no copy.
@MainActor
@Observable
final class AuthService {
    // MARK: - Published State

    enum AccountState: Equatable {
        /// Not decided yet: launch is still in progress, or the phone is locked and the
        /// stored session cannot be read.
        case unknown
        case signedOut
        /// Carries the auth uid.
        case signedIn(UUID)
    }

    private(set) var accountState: AccountState = .unknown {
        didSet {
            guard accountState != oldValue else { return }
            accountDidChange(accountState)
        }
    }
    private(set) var currentUser: UserProfile?
    private(set) var currentIdentity: AuthIdentity?
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    /// Why the user was signed out without asking to be. Shown in Settings until the
    /// next sign-in.
    private(set) var sessionNotice: String?

    var isAuthenticated: Bool {
        if case .signedIn = accountState { return true }
        return false
    }

    /// Tracks failed login attempts for brute force protection (US-143).
    let loginAttemptTracker: LoginAttemptTracker

    /// Inactivity timeout and re-authentication (US-145).
    let sessionManager: SessionManager

    /// US-149: Security audit logger for authentication events.
    private let auditLogger: SecurityAuditLogger

    /// Told about every change of account, including on launches without a screen.
    @ObservationIgnored var accountDidChange: (AccountState) -> Void = { _ in }
    /// Removes the data of a deleted account from this phone.
    @ObservationIgnored var wipeLocalData: (DeletedAccount) async -> Void = { _ in }

    private let backend: any AuthBackend
    private let profiles: ProfileService
    private let pushTokens: any PushTokenSyncing
    private let accountLink: AccountLink
    private let deletedAccounts: DeletedAccountStore

    /// Where the local profile lives. Set once at launch by `attach(modelContext:)`.
    @ObservationIgnored private var modelContext: ModelContext?
    @ObservationIgnored private var authStateTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    /// True while this service is signing out, when `.signedOut` events are its own.
    @ObservationIgnored private var isEndingSession = false

    // MARK: - Initialization

    init(
        backend: (any AuthBackend)? = nil,
        pushTokens: (any PushTokenSyncing)? = nil,
        profiles: ProfileService? = nil,
        sessionManager: SessionManager? = nil,
        loginAttemptTracker: LoginAttemptTracker? = nil,
        auditLogger: SecurityAuditLogger? = nil,
        accountLink: AccountLink = AccountLink(),
        deletedAccounts: DeletedAccountStore = DeletedAccountStore()
    ) {
        self.backend = backend ?? SupabaseAuthBackend()
        self.pushTokens = pushTokens ?? PushRegistrationService.shared
        self.profiles = profiles ?? .shared
        self.sessionManager = sessionManager ?? SessionManager()
        self.loginAttemptTracker = loginAttemptTracker ?? LoginAttemptTracker()
        self.auditLogger = auditLogger ?? .shared
        self.accountLink = accountLink
        self.deletedAccounts = deletedAccounts
        observeAuthState()
    }

    deinit {
        authStateTask?.cancel()
    }

    /// Connects the store once it is open, and loads the profile if a session was
    /// restored before that.
    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
        if let currentIdentity {
            syncLocalProfile(for: currentIdentity, chosenName: nil)
        }
    }

    // MARK: - Auth State Observation

    private func observeAuthState() {
        let events = backend.events
        authStateTask = Task { [weak self] in
            for await (event, identity) in events {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event, identity: identity)
            }
        }
    }

    private func handle(_ event: AuthBackendEvent, identity: AuthIdentity?) async {
        switch event {
        case .initialSession:
            // The stored session can be expired, so it is not taken at face value.
            await restoreSession()

        case .signedIn:
            guard let identity else { return }
            adopt(identity)
            sessionManager.recordActivity()
            // US-195: a device token obtained before the user had a session
            // is queued rather than dropped; bind it to the account now.
            await pushTokens.handleSignIn()

        case .tokenRefreshed, .userUpdated:
            guard let identity else { return }
            adopt(identity)

        case .signedOut:
            // Events arrive late. If a session exists again, or this service already
            // ended it, there is nothing left to do.
            guard backend.cachedIdentity == nil, isAuthenticated, !isEndingSession else { return }
            auditLogger.log(event: .sessionExpired, email: currentIdentity?.email)
            finishSignOut(notice: SessionManager.ExpiryReason.tokenRefreshFailed.message)
        }
    }

    // MARK: - Session Restore

    /// Brings back the stored session. Runs at launch, and again on the next foreground
    /// if the phone was locked the first time.
    func restoreSession() async {
        // Launch and the first foreground both ask, usually at the same moment.
        if let restoreTask {
            await restoreTask.value
            return
        }
        let task = Task { await performRestore() }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    private func performRestore() async {
        // A locked phone hides the session. Leave the state alone rather than guess.
        guard !backend.isSessionStoreLocked else { return }

        guard let cached = backend.cachedIdentity else {
            if !isAuthenticated {
                accountState = .signedOut
            }
            return
        }

        guard await endSessionIfInactive() == false else { return }

        // Signed in from here on, with or without a connection.
        adopt(cached)

        do {
            let identity = try await backend.validateSession()
            // The user can sign out while the request is running.
            guard accountState == .signedIn(cached.id), !isEndingSession else { return }
            adopt(identity)
        } catch {
            guard AuthFailureClassifier.isSessionEnded(error), !backend.isSessionStoreLocked else {
                // No connection, or a server problem: still signed in, try again later.
                return
            }
            auditLogger.log(event: .sessionExpired, email: cached.email)
            try? await endSession(notice: SessionManager.ExpiryReason.tokenRefreshFailed.message)
        }
    }

    /// Call whenever the app comes to the foreground.
    func handleForeground() async {
        switch accountState {
        case .unknown:
            await restoreSession()
        case .signedOut:
            break
        case .signedIn:
            // Check before recording, or the gap being checked is erased.
            guard await endSessionIfInactive() == false else { return }
        }
        // Only here, not on every restore: a launch in the background is not use.
        if isAuthenticated {
            sessionManager.recordActivity()
        }
    }

    /// US-145: Signs out after too long without use. Returns true if it did.
    private func endSessionIfInactive() async -> Bool {
        guard !isEndingSession else { return true }
        guard !sessionManager.checkSessionValidity() else { return false }
        let notice = sessionManager.sessionExpiryReason?.message
        auditLogger.log(event: .sessionExpired, email: backend.cachedIdentity?.email)
        try? await endSession(notice: notice)
        return true
    }

    // MARK: - Apple Sign In (US-070, US-175)

    /// Signs in using an Apple ID credential. US-175: the `rawNonce` passed in must
    /// match the SHA256 hash that was set on the original ASAuthorizationAppleIDRequest.
    /// Supabase verifies the hash on the Apple-issued identity token, preventing replay
    /// of a stolen identity token on a different authentication attempt.
    func signInWithApple(credential: ASAuthorizationAppleIDCredential, rawNonce: String?) async throws {
        errorMessage = nil
        guard let identityToken = credential.identityToken,
              let tokenString = String(data: identityToken, encoding: .utf8) else {
            throw rejected(.invalidCredential)
        }
        guard let rawNonce, !rawNonce.isEmpty else {
            // US-175: refuse credentials that were not bound to a nonce, since such a
            // token is replayable. Caller must always provide a fresh random nonce.
            throw rejected(.invalidCredential)
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let identity = try await backend.signInWithApple(idToken: tokenString, nonce: rawNonce)
            sessionManager.recordActivity()
            auditLogger.log(event: .signInSuccess, email: identity.email)
            // Apple gives the name once, the first time someone signs in.
            let name = credential.fullName.map {
                PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
            } ?? ""
            adopt(identity, chosenName: name)
            await profiles.setDisplayName(name, authId: identity.id)
        } catch {
            auditLogger.log(event: .signInFailure, email: credential.email)
            errorMessage = mapAuthError(error)
            throw error
        }
    }

    // MARK: - Email/Password (US-071)

    enum SignUpResult: Equatable {
        case signedIn
        /// The account starts working when the user opens the link they were sent.
        case confirmationRequired
    }

    /// US-150: Answers `confirmationRequired` for an address that already has an account
    /// as well, so nobody can find out who uses the app.
    func signUp(email: String, password: String, displayName: String) async throws -> SignUpResult {
        errorMessage = nil
        guard isValidEmail(email) else { throw rejected(.invalidEmail) }
        try requireStrong(password)

        isLoading = true
        defer { isLoading = false }

        // Before the request, which replaces the secret an earlier link needed.
        accountLink.remember(.confirmEmail)
        do {
            let sanitizedName = InputSanitizer.sanitizeDisplayName(displayName)
            let identity = try await backend.signUp(
                email: email,
                password: password,
                displayName: sanitizedName
            )
            // US-149: Audit log sign-up
            auditLogger.log(event: .signUp, email: email)

            guard let identity else { return .confirmationRequired }
            sessionManager.recordActivity()
            adopt(identity, chosenName: sanitizedName)
            return .signedIn
        } catch {
            if AuthFailureClassifier.isExistingAccount(error) { return .confirmationRequired }
            if AuthFailureClassifier.isWeakPassword(error) { throw rejected(.passwordTooWeak) }
            errorMessage = deliveryProblem(error)
                ?? String(localized: "Your account could not be created. Please try again.")
            throw error
        }
    }

    /// US-144: The server has the same minimum.
    private func requireStrong(_ password: String) throws {
        guard password.count >= 8 else { throw rejected(.passwordTooShort) }
        guard PasswordValidator.validate(password).requirements.meetsMinimum else {
            throw rejected(.passwordTooWeak)
        }
    }

    /// Sends the confirmation link again.
    ///
    /// - Throws: Only when the user can do something about it. See `resetPassword`.
    func resendConfirmation(email: String) async throws {
        try await requestEmail(for: .confirmEmail) { try await self.backend.resendConfirmation(email: email) }
    }

    func signIn(email: String, password: String) async throws {
        errorMessage = nil
        guard isValidEmail(email) else { throw rejected(.invalidEmail) }

        // US-143: Check brute force lockout before attempting
        if let lockoutMessage = loginAttemptTracker.checkAllowed(email: email) {
            errorMessage = lockoutMessage
            throw AuthError.rateLimited
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let identity = try await backend.signIn(email: email, password: password)

            // US-143: Reset attempt counter on success
            loginAttemptTracker.recordSuccess(email: email)

            sessionManager.recordActivity()

            // US-149: Audit log sign-in success
            auditLogger.log(event: .signInSuccess, email: email)

            adopt(identity)
        } catch {
            // The password was right, so saying this gives nothing away.
            if AuthFailureClassifier.isEmailUnconfirmed(error) { throw rejected(.emailNotConfirmed) }

            // US-143: Record failed attempt (only for credential errors, not network)
            if !AuthFailureClassifier.isConnectivityProblem(error) {
                loginAttemptTracker.recordFailure(email: email)
            }

            // US-149: Audit log sign-in failure
            auditLogger.log(event: .signInFailure, email: email)

            errorMessage = mapAuthError(error)
            throw error
        }
    }

    /// Sends a link for choosing a new password, if the address has an account.
    ///
    /// - Throws: Only when the user can do something about it: a bad address, no
    ///   connection, or asking too often. US-150: anything else stays hidden, because it
    ///   could tell whether the address has an account.
    func resetPassword(email: String) async throws {
        errorMessage = nil
        guard isValidEmail(email) else { throw rejected(.invalidEmail) }

        // US-149: Audit log password reset request
        auditLogger.log(event: .passwordResetRequest, email: email)
        try await requestEmail(for: .resetPassword) { try await self.backend.sendPasswordReset(email: email) }
    }

    private func requestEmail(
        for purpose: AccountLink.Purpose,
        _ send: @MainActor () async throws -> Void
    ) async throws {
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }

        accountLink.remember(purpose)
        do {
            try await send()
        } catch {
            guard let message = deliveryProblem(error) else { return }
            errorMessage = message
            throw error
        }
    }

    // MARK: - Links From Account Emails (US-249)

    /// Uses the link in a confirmation or password email. Signs the user in if it works.
    func handleAccountLink(_ url: URL) async -> AccountLinkOutcome {
        let purpose = accountLink.purpose
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }

        do {
            let identity = try await backend.signIn(withLink: url)
            accountLink.forget()
            sessionManager.recordActivity()
            auditLogger.log(event: .signInSuccess, email: identity.email)
            adopt(identity)
            return purpose == .resetPassword ? .newPassword : .confirmed
        } catch {
            if AuthFailureClassifier.isConnectivityProblem(error) {
                return .failed(String(localized: "No connection. Open the link again when you're back online."))
            }
            guard purpose == .resetPassword else {
                // Opened on another device, the link still confirms the address.
                // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
                // swiftlint:disable:next line_length
                return .failed(String(localized: "This link can't sign you in. It may be old, already used, or meant for another device. Your email may be confirmed, so try signing in with your password."))
            }
            // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
            // swiftlint:disable:next line_length
            return .failed(String(localized: "This link is old, already used, or was asked for on another device. Ask for a new one from the sign-in screen on this iPhone."))
        }
    }

    /// Replaces the password of the signed-in account.
    func setPassword(_ password: String) async throws {
        errorMessage = nil
        try requireStrong(password)

        isLoading = true
        defer { isLoading = false }

        do {
            try await backend.setPassword(password)
            if let email = supabaseEmail {
                // Wrong guesses at the old password no longer matter.
                loginAttemptTracker.recordSuccess(email: email)
            }
        } catch {
            if AuthFailureClassifier.isSamePassword(error) { throw rejected(.samePassword) }
            if AuthFailureClassifier.isWeakPassword(error) { throw rejected(.passwordTooWeak) }
            errorMessage = deliveryProblem(error)
                ?? String(localized: "Your password could not be changed. Ask for a new link and try again.")
            throw error
        }
    }

    // MARK: - Sign Out & Delete (US-072)

    /// Ends the session on this device. The user's other devices stay signed in.
    /// Throws only if a session is still stored afterwards.
    func signOut() async throws {
        // US-149: Audit log sign-out
        auditLogger.log(event: .signOut, email: supabaseEmail)
        try await endSession(notice: nil)
    }

    /// Ends every session of the account, for a lost phone. Without a connection it can
    /// only end the one on this device, and says so.
    func signOutEverywhere() async throws {
        auditLogger.log(event: .signOut, email: supabaseEmail)
        try await endSession(notice: nil, onlyThisDevice: false)
    }

    /// Deletes the account on the server, then everything of the user's on this phone.
    /// Notes that another account recorded here stay.
    ///
    /// If the server does not confirm, nothing here changes. Safe to repeat. Once it has,
    /// the account is on a list, so a removal that is cut short is finished later.
    ///
    /// - Parameter appleAuthorizationCode: See `reauthenticate(credential:rawNonce:)`.
    /// - Throws: `AccountDeletionError`.
    func deleteAccount(appleAuthorizationCode: String? = nil) async throws {
        guard case .signedIn(let authId) = accountState else { throw AccountDeletionError.sessionEnded }

        // Afterwards the server no longer knows it.
        if profiles.knownUserId(for: authId) == nil {
            _ = try? await profiles.userId(for: authId)
            guard accountState == .signedIn(authId) else { throw AccountDeletionError.sessionEnded }
        }
        let userId = localUserId
        let emailDigest = supabaseEmail.map(SecurityAuditLogger.digest(ofEmail:))

        do {
            try await backend.deleteAccount(appleAuthorizationCode: appleAuthorizationCode)
        } catch {
            let problem = AccountDeletionError(error)
            if problem == .sessionEnded {
                // Signs out if that is true, so the user can sign in again.
                await restoreSession()
            }
            throw problem
        }

        let account = DeletedAccount(authId: authId, userId: userId, emailDigest: emailDigest, date: Date())
        // Before anything else, because the app can be closed at any point from here on.
        deletedAccounts.add(account)

        // US-195: the users row (and its apns_token) is already gone, so only the
        // local token state needs dropping.
        pushTokens.handleAccountDeleted()

        isEndingSession = true
        defer { isEndingSession = false }
        // The account no longer exists; there is nothing left to revoke elsewhere.
        try? await backend.signOut(onlyThisDevice: true)
        // Before the wipe, because screens show the profile it deletes.
        finishSignOut(notice: nil)
        await wipeLocalData(account)
    }

    // MARK: - Signing in again

    var canReauthenticateWithApple: Bool {
        currentIdentity?.appleUserId != nil
    }

    var canReauthenticateWithPassword: Bool {
        currentIdentity?.hasPassword == true && currentIdentity?.email != nil
    }

    /// Signs the current user in again. The server requires it before deleting an account.
    func reauthenticate(password: String) async throws {
        guard let email = supabaseEmail else { throw AuthError.invalidCredential }
        try await signIn(email: email, password: password)
    }

    /// - Returns: Apple's authorization code, valid for a few minutes.
    func reauthenticate(credential: ASAuthorizationAppleIDCredential, rawNonce: String?) async throws -> String? {
        // Checked first: signing in with another Apple ID would switch accounts, and the
        // deletion that follows would then hit the wrong one.
        guard credential.user == currentIdentity?.appleUserId else {
            throw rejected(.differentAccount)
        }
        try await signInWithApple(credential: credential, rawNonce: rawNonce)
        return credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// - Parameter onlyThisDevice: False only when the user asked for it. A tablet nobody
    ///   has used for a week must not sign the phone out.
    private func endSession(notice: String?, onlyThisDevice: Bool = true) async throws {
        isEndingSession = true
        defer { isEndingSession = false }
        var notice = notice

        // US-195: clear the device's APNs token *before* dropping the session.
        // Afterwards there is no authenticated row to update, and a stale token
        // would keep delivering another account's digests to this device.
        await pushTokens.handleSignOut()

        do {
            try await backend.signOut(onlyThisDevice: onlyThisDevice)
        } catch {
            if !onlyThisDevice {
                notice = Self.otherDevicesNotice
            }
            // Offline, the SDK may have dropped the session before the request failed.
            if backend.cachedIdentity != nil {
                try await backend.signOut(onlyThisDevice: true)
            }
        }
        finishSignOut(notice: notice)
    }

    private static let otherDevicesNotice = String(
        localized: "You are signed out on this iPhone, but not on your other devices. Sign in and try again when you are online."
    )

    private func finishSignOut(notice: String?) {
        // US-145: Clear all session data on sign out
        sessionManager.clearSession()
        accountState = .signedOut
        currentIdentity = nil
        currentUser = nil
        sessionNotice = notice
    }

    // MARK: - Session Helpers

    /// The current authenticated user's email (for re-auth flows, US-145).
    var supabaseEmail: String? {
        currentIdentity?.email ?? backend.cachedIdentity?.email
    }

    var signedInAccountId: UUID? {
        if case .signedIn(let authId) = accountState { return authId }
        return nil
    }

    /// The account whose session is stored, whether or not it has been restored yet.
    var storedAccountId: UUID? {
        backend.cachedIdentity?.id
    }

    /// The signed-in user's `public.users.id`, as far as this phone knows it.
    var localUserId: UUID? {
        guard let authId = signedInAccountId else { return nil }
        // The profile takes over the server's id the first time it is loaded.
        return profiles.knownUserId(for: authId) ?? currentUser?.id
    }

    // MARK: - Local Profile

    /// Makes `identity` the signed-in account. Safe to repeat: a sign-in reaches here
    /// both from the call itself and from the SDK's event.
    private func adopt(_ identity: AuthIdentity, chosenName: String? = nil) {
        accountState = .signedIn(identity.id)
        currentIdentity = identity
        sessionNotice = nil
        errorMessage = nil
        syncLocalProfile(for: identity, chosenName: chosenName)
    }

    /// Loads the stored profile for `identity`, creating it the first time.
    ///
    /// - Parameter chosenName: A name the user just gave. Nil keeps the stored one.
    private func syncLocalProfile(for identity: AuthIdentity, chosenName: String?) {
        guard let modelContext else { return }

        let authId: UUID? = identity.id
        var descriptor = FetchDescriptor<UserProfile>(predicate: #Predicate { $0.authId == authId })
        descriptor.fetchLimit = 1

        do {
            let chosen = chosenName.map(InputSanitizer.sanitizeDisplayName) ?? ""
            if let existing = try modelContext.fetch(descriptor).first {
                if !chosen.isEmpty {
                    existing.displayName = chosen
                }
                currentUser = existing
            } else {
                // Never fall back to the email: family members see this name.
                let known = InputSanitizer.sanitizeDisplayName(identity.displayName ?? "")
                let name = [chosen, known].first { !$0.isEmpty } ?? String(localized: "User")
                let profile = UserProfile(authId: identity.id, displayName: name)
                modelContext.insert(profile)
                currentUser = profile
            }
            if modelContext.hasChanges {
                try modelContext.save()
            }
        } catch {
            // The account works without a local profile; the next launch tries again.
            CrashReportingService.capture(error, context: ["operation": "sync_local_profile"])
        }
    }

    /// Changes the name family members see, here now and on the server when it can be reached.
    func setDisplayName(_ name: String) async throws {
        let name = InputSanitizer.sanitizeDisplayName(name)
        guard !name.isEmpty, let currentUser, let authId = currentIdentity?.id else { return }
        currentUser.displayName = name
        do {
            try modelContext?.save()
        } catch {
            modelContext?.rollback()
            throw error
        }
        await profiles.setDisplayName(name, authId: authId)
    }

    // MARK: - Helpers

    /// Surfaces a client-side validation failure through the same channel as server
    /// errors, so a view has one place to read from.
    ///
    /// `errorMessage` is deliberately `private(set)`: only this service decides what
    /// its error state is.
    func reportValidationError(_ message: String) {
        errorMessage = message
    }

    /// Shows `error` to the user. For `throw rejected(...)`.
    private func rejected(_ error: AuthError) -> AuthError {
        errorMessage = error.localizedDescription
        return error
    }

    /// What to say about a request the user can repeat, or nil for any other failure.
    private func deliveryProblem(_ error: Error) -> String? {
        if AuthFailureClassifier.isConnectivityProblem(error) {
            return String(localized: "Network error. Please check your connection and try again.")
        }
        if AuthFailureClassifier.isRateLimit(error) {
            return String(localized: "Too many requests. Wait a few minutes, then try again.")
        }
        return nil
    }

    private func isValidEmail(_ email: String) -> Bool {
        let regex = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
        return email.wholeMatch(of: regex) != nil
    }

    /// US-150: Maps auth errors to user-facing messages without revealing
    /// whether an email exists in the system (prevents account enumeration).
    private func mapAuthError(_ error: Error) -> String {
        if let authError = error as? AuthError {
            return authError.localizedDescription
        }
        if let problem = deliveryProblem(error) {
            return problem
        }
        // US-150: Generic message for all credential errors. Never say "email not found"
        // or "account already exists", to prevent email enumeration. The server gives this
        // same answer to the right password while an account is paused.
        return String(localized: "Invalid email or password. After several wrong tries, sign-in pauses for 15 minutes. Wait, or reset your password.")
    }
}

// MARK: - Auth Errors

enum AuthError: LocalizedError {
    case invalidCredential
    case invalidEmail
    case passwordTooShort
    case passwordTooWeak
    case passwordsDoNotMatch
    case rateLimited
    case differentAccount
    case emailNotConfirmed
    case samePassword

    var errorDescription: String? {
        switch self {
        case .invalidCredential:
            String(localized: "Invalid Apple ID credential. Please try again.")
        case .invalidEmail:
            String(localized: "Please enter a valid email address.")
        case .passwordTooShort:
            String(localized: "Password must be at least 8 characters.")
        case .passwordTooWeak:
            String(localized: "Password does not meet security requirements.")
        case .passwordsDoNotMatch:
            String(localized: "Passwords do not match.")
        case .rateLimited:
            String(localized: "Too many attempts. Please wait before trying again.")
        case .differentAccount:
            String(localized: "That Apple Account belongs to someone else. Use the one you signed up with.")
        case .emailNotConfirmed:
            String(localized: "Confirm your email first. Open the link we sent you.")
        case .samePassword:
            String(localized: "That is your current password. Choose a different one.")
        }
    }
}
