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

    private(set) var accountState: AccountState = .unknown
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

    private let backend: any AuthBackend
    private let pushTokens: any PushTokenSyncing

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
        sessionManager: SessionManager? = nil,
        loginAttemptTracker: LoginAttemptTracker? = nil,
        auditLogger: SecurityAuditLogger? = nil
    ) {
        self.backend = backend ?? SupabaseAuthBackend()
        self.pushTokens = pushTokens ?? PushRegistrationService.shared
        self.sessionManager = sessionManager ?? SessionManager()
        self.loginAttemptTracker = loginAttemptTracker ?? LoginAttemptTracker()
        self.auditLogger = auditLogger ?? .shared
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
        guard let identityToken = credential.identityToken,
              let tokenString = String(data: identityToken, encoding: .utf8) else {
            throw AuthError.invalidCredential
        }
        guard let rawNonce, !rawNonce.isEmpty else {
            // US-175: refuse credentials that were not bound to a nonce, since such a
            // token is replayable. Caller must always provide a fresh random nonce.
            throw AuthError.invalidCredential
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let identity = try await backend.signInWithApple(idToken: tokenString, nonce: rawNonce)
            sessionManager.recordActivity()
            auditLogger.log(event: .signInSuccess, email: identity.email)
            adopt(
                identity,
                chosenName: credential.fullName.flatMap {
                    PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
                }
            )
        } catch {
            auditLogger.log(event: .signInFailure, email: credential.email)
            errorMessage = mapAuthError(error)
            throw error
        }
    }

    // MARK: - Email/Password (US-071)

    func signUp(email: String, password: String, displayName: String) async throws {
        guard isValidEmail(email) else { throw AuthError.invalidEmail }
        guard password.count >= 8 else { throw AuthError.passwordTooShort }

        // US-144: Enforce password complexity requirements
        let validation = PasswordValidator.validate(password)
        guard validation.requirements.meetsMinimum else { throw AuthError.passwordTooWeak }

        isLoading = true
        defer { isLoading = false }

        do {
            let sanitizedName = InputSanitizer.sanitizeDisplayName(displayName)
            let identity = try await backend.signUp(
                email: email,
                password: password,
                displayName: sanitizedName
            )

            if let identity {
                // US-149: Audit log sign-up
                auditLogger.log(event: .signUp, email: email)
                sessionManager.recordActivity()
                adopt(identity, chosenName: sanitizedName)
            }
        } catch {
            // US-150: Generic error to prevent email enumeration.
            // Don't reveal whether the email already exists.
            errorMessage = String(localized: "If this email is available, you will receive a confirmation.")
            throw error
        }
    }

    func signIn(email: String, password: String) async throws {
        guard isValidEmail(email) else { throw AuthError.invalidEmail }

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

    /// US-150: Always shows success regardless of whether the email exists,
    /// to prevent account enumeration attacks.
    func resetPassword(email: String) async throws {
        guard isValidEmail(email) else { throw AuthError.invalidEmail }

        isLoading = true
        defer { isLoading = false }

        // US-149: Audit log password reset request
        auditLogger.log(event: .passwordResetRequest, email: email)

        // US-150: Intentionally does not throw or show an error even if the email
        // doesn't exist.
        try? await backend.sendPasswordReset(email: email)
    }

    // MARK: - Sign Out & Delete (US-072)

    /// Ends the session everywhere, or on this device alone when there is no connection.
    /// Throws only if a session is still stored afterwards.
    func signOut() async throws {
        // US-149: Audit log sign-out
        auditLogger.log(event: .signOut, email: supabaseEmail)
        try await endSession(notice: nil)
    }

    func deleteAccount(modelContext: ModelContext) async throws {
        let email = supabaseEmail

        // Call server-side deletion RPC
        try await backend.deleteAccount()

        // US-149: Audit log account deletion
        auditLogger.log(event: .accountDeleted, email: email)

        // US-195: the users row (and its apns_token) is already gone, so only the
        // local token state needs dropping.
        pushTokens.handleAccountDeleted()

        // Signing out clears `currentUser`, so keep hold of the profile to delete.
        let profile = currentUser
        isEndingSession = true
        defer { isEndingSession = false }
        // The account no longer exists; there is nothing left to revoke elsewhere.
        try? await backend.signOut(onlyThisDevice: true)
        finishSignOut(notice: nil)

        if let profile {
            modelContext.delete(profile)
            try modelContext.save()
        }
    }

    private func endSession(notice: String?) async throws {
        isEndingSession = true
        defer { isEndingSession = false }

        // US-195: clear the device's APNs token *before* dropping the session.
        // Afterwards there is no authenticated row to update, and a stale token
        // would keep delivering another account's digests to this device.
        await pushTokens.handleSignOut()

        do {
            try await backend.signOut(onlyThisDevice: false)
        } catch {
            // Offline, the SDK may have dropped the session before the request failed.
            if backend.cachedIdentity != nil {
                try await backend.signOut(onlyThisDevice: true)
            }
        }
        finishSignOut(notice: notice)
    }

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

    // MARK: - Helpers

    /// Surfaces a client-side validation failure through the same channel as server
    /// errors, so a view has one place to read from.
    ///
    /// `errorMessage` is deliberately `private(set)`: only this service decides what
    /// its error state is.
    func reportValidationError(_ message: String) {
        errorMessage = message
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
        if AuthFailureClassifier.isConnectivityProblem(error) {
            return String(localized: "Network error. Please check your connection and try again.")
        }
        // US-150: Generic message for all credential errors. Never say "email not found"
        // or "account already exists", to prevent email enumeration.
        return String(localized: "Invalid email or password.")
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
        }
    }
}
