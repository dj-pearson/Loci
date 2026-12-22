import Foundation
import Supabase

/// The signed-in account, as the auth server knows it. `id` is the auth uid (JWT `sub`),
/// not `public.users.id`.
struct AuthIdentity: Equatable, Sendable {
    let id: UUID
    var email: String?
    var displayName: String?
    /// Apple's id for the user, if they can sign in with Apple.
    var appleUserId: String?
    var hasPassword = true
}

/// Why the account still exists.
enum AccountDeletionError: LocalizedError, Equatable {
    /// The server wants a sign-in from the last few minutes.
    case signInRequired
    case offline
    case sessionEnded
    /// Carries what the server said, which names a reference for support.
    case failed(String)

    init(_ error: any Error) {
        if let error = error as? AccountDeletionError {
            self = error
            return
        }
        if let rejection = error as? SyncRejection {
            if rejection.code == "reauth_required" {
                self = .signInRequired
            } else {
                self = rejection.kind == .sessionEnded ? .sessionEnded : .failed(rejection.message)
            }
            return
        }
        self = switch SyncProblem(error) {
        case .offline: .offline
        case .sessionEnded: .sessionEnded
        default: .failed("")
        }
    }

    var errorDescription: String? {
        switch self {
        case .signInRequired:
            String(localized: "Sign in again to delete your account.")
        case .offline:
            String(localized: "No connection. Nothing was deleted on this iPhone.")
        case .sessionEnded:
            String(localized: "Your session has ended. Sign in again, then delete your account.")
        case .failed(let message):
            message.isEmpty
                ? String(localized: "Something went wrong on our server. Nothing was deleted on this iPhone.")
                : message
        }
    }
}

enum AuthBackendEvent: Equatable, Sendable {
    /// First event after launch: whatever session was stored, possibly expired.
    case initialSession
    case signedIn
    case tokenRefreshed
    case userUpdated
    case signedOut
}

/// What `AuthService` needs from the auth SDK. A protocol so the session rules can be
/// tested against launches, lost connections and rejected tokens.
@MainActor
protocol AuthBackend: AnyObject {
    var events: AsyncStream<(event: AuthBackendEvent, identity: AuthIdentity?)> { get }

    /// The stored account, read without touching the network. Nil when signed out.
    var cachedIdentity: AuthIdentity? { get }

    /// The stored session exists but cannot be read until the phone is unlocked.
    var isSessionStoreLocked: Bool { get }

    /// Refreshes the session if it has expired. Throws when it cannot.
    func validateSession() async throws -> AuthIdentity

    func signIn(email: String, password: String) async throws -> AuthIdentity
    func signInWithApple(idToken: String, nonce: String) async throws -> AuthIdentity
    /// Returns nil when the account needs its email confirmed before a session exists.
    func signUp(email: String, password: String, displayName: String) async throws -> AuthIdentity?
    func resendConfirmation(email: String) async throws
    func sendPasswordReset(email: String) async throws
    /// Signs in with a link from an account email.
    func signIn(withLink url: URL) async throws -> AuthIdentity
    func setPassword(_ password: String) async throws
    func signOut(onlyThisDevice: Bool) async throws
    /// - Parameter appleAuthorizationCode: From an Apple sign-in just now, so the server
    ///   can revoke the app's access.
    func deleteAccount(appleAuthorizationCode: String?) async throws
}

final class SupabaseAuthBackend: AuthBackend {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient = SupabaseClientProvider.shared) {
        self.supabase = supabase
    }

    var events: AsyncStream<(event: AuthBackendEvent, identity: AuthIdentity?)> {
        let changes = supabase.auth.authStateChanges
        return AsyncStream { continuation in
            let task = Task {
                for await (event, session) in changes {
                    let mapped: AuthBackendEvent? = switch event {
                    case .initialSession: .initialSession
                    case .signedIn: .signedIn
                    case .tokenRefreshed: .tokenRefreshed
                    case .userUpdated: .userUpdated
                    case .signedOut: .signedOut
                    default: nil
                    }
                    guard let mapped else { continue }
                    continuation.yield((event: mapped, identity: session.map { Self.identity(of: $0.user) }))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    var cachedIdentity: AuthIdentity? {
        supabase.auth.currentUser.map(Self.identity)
    }

    var isSessionStoreLocked: Bool {
        KeychainService.store.isLocked(KeychainItemID(service: KeychainService.authService, account: nil))
    }

    func validateSession() async throws -> AuthIdentity {
        Self.identity(of: try await supabase.auth.session.user)
    }

    func signIn(email: String, password: String) async throws -> AuthIdentity {
        Self.identity(of: try await supabase.auth.signIn(email: email, password: password).user)
    }

    func signInWithApple(idToken: String, nonce: String) async throws -> AuthIdentity {
        let session = try await supabase.auth.signInWithIdToken(
            credentials: .init(provider: .apple, idToken: idToken, nonce: nonce)
        )
        return Self.identity(of: session.user)
    }

    func signUp(email: String, password: String, displayName: String) async throws -> AuthIdentity? {
        let response = try await supabase.auth.signUp(
            email: email,
            password: password,
            data: ["display_name": .string(displayName)],
            redirectTo: AccountLink.callbackURL
        )
        return response.session.map { Self.identity(of: $0.user) }
    }

    func sendPasswordReset(email: String) async throws {
        try await supabase.auth.resetPasswordForEmail(email, redirectTo: AccountLink.callbackURL)
    }

    func resendConfirmation(email: String) async throws {
        try await supabase.auth.resend(email: email, type: .signup, emailRedirectTo: AccountLink.callbackURL)
    }

    func signIn(withLink url: URL) async throws -> AuthIdentity {
        Self.identity(of: try await supabase.auth.session(from: url).user)
    }

    func setPassword(_ password: String) async throws {
        _ = try await supabase.auth.update(user: UserAttributes(password: password))
    }

    func signOut(onlyThisDevice: Bool) async throws {
        try await supabase.auth.signOut(scope: onlyThisDevice ? .local : .global)
    }

    private struct DeletionRequest: Encodable {
        let appleAuthorizationCode: String
    }

    func deleteAccount(appleAuthorizationCode: String?) async throws {
        do {
            if let appleAuthorizationCode {
                try await supabase.functions.invoke(
                    "api/account/delete",
                    options: .init(body: DeletionRequest(appleAuthorizationCode: appleAuthorizationCode))
                )
            } else {
                try await supabase.functions.invoke("api/account/delete", options: .init(method: .post))
            }
        } catch {
            throw ServerErrors.rejection(from: error) ?? error
        }
    }

    nonisolated private static func identity(of user: User) -> AuthIdentity {
        // Same order the server uses when it creates the profile row.
        let name = ["display_name", "full_name", "name"]
            .compactMap { user.userMetadata[$0]?.stringValue }
            .first { !$0.isEmpty }
        let apple = user.identities?.first { $0.provider == "apple" }
        return AuthIdentity(
            id: user.id,
            email: user.email,
            displayName: name,
            appleUserId: apple.map { $0.identityData?["sub"]?.stringValue ?? $0.id },
            // Unknown counts as yes, so there is always some way to sign in again.
            hasPassword: user.identities.map { $0.contains { $0.provider == "email" } || apple == nil } ?? true
        )
    }
}
