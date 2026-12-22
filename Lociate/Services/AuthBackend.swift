import Foundation
import Supabase

/// The signed-in account, as the auth server knows it. `id` is the auth uid (JWT `sub`),
/// not `public.users.id`.
struct AuthIdentity: Equatable, Sendable {
    let id: UUID
    var email: String?
    var displayName: String?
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
    func sendPasswordReset(email: String) async throws
    func signOut(onlyThisDevice: Bool) async throws
    func deleteAccount() async throws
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
            data: ["display_name": .string(displayName)]
        )
        return response.session.map { Self.identity(of: $0.user) }
    }

    func sendPasswordReset(email: String) async throws {
        try await supabase.auth.resetPasswordForEmail(email)
    }

    func signOut(onlyThisDevice: Bool) async throws {
        try await supabase.auth.signOut(scope: onlyThisDevice ? .local : .global)
    }

    func deleteAccount() async throws {
        try await supabase.rpc("delete_user_account").execute()
    }

    private nonisolated static func identity(of user: User) -> AuthIdentity {
        // Same order the server uses when it creates the profile row.
        let name = ["display_name", "full_name", "name"]
            .compactMap { user.userMetadata[$0]?.stringValue }
            .first { !$0.isEmpty }
        return AuthIdentity(id: user.id, email: user.email, displayName: name)
    }
}
