import Foundation
import os.log
import Supabase
import UIKit
import UserNotifications

/// Where the server keeps the phones of an account. A protocol so tests can take the network away.
@MainActor
protocol PushTokenStore: AnyObject {
    /// Whether a session is stored, without asking the server.
    var isSignedIn: Bool { get }
    /// Makes the token this account's, and nobody else's.
    func save(_ token: String) async throws
    /// Leaves the account's other phones alone.
    func clear(_ token: String) async throws
}

/// iOS's side of push: asking for a token, and giving it up.
@MainActor
protocol PushRegistering: AnyObject {
    func isAuthorized() async -> Bool
    func register()
    /// Works without a connection. Whatever is sent to the old token no longer arrives.
    func unregister()
}

@MainActor
private final class SupabasePushTokenStore: PushTokenStore {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient) {
        self.supabase = supabase
    }

    var isSignedIn: Bool { supabase.auth.currentUser != nil }

    func save(_ token: String) async throws {
        try await requireSession()
        try await supabase
            .rpc("register_push_token", params: ["p_platform": "ios", "p_token": token])
            .execute()
    }

    func clear(_ token: String) async throws {
        try await requireSession()
        try await supabase
            .rpc("unregister_push_token", params: ["p_token": token])
            .execute()
    }

    /// Asked first, because removing a token without a valid session changes nothing and
    /// reports no error.
    private func requireSession() async throws {
        _ = try await supabase.auth.session
    }
}

@MainActor
private final class SystemPushRegistration: PushRegistering {
    func isAuthorized() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
    }

    func register() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    func unregister() {
        UIApplication.shared.unregisterForRemoteNotifications()
    }
}

/// Registers this phone with APNs, and tells the server which account it belongs to
/// (US-195, US-197). Each phone adds and removes only itself.
@MainActor
@Observable
final class PushRegistrationService: PushTokenSyncing {
    static let shared = PushRegistrationService()

    private let logger = Logger(subsystem: "app.lociate.ios", category: "PushRegistration")
    private let defaults: UserDefaults
    private let store: any PushTokenStore
    private let device: any PushRegistering

    /// Last token the server got, to be able to take it back after a relaunch.
    private static let syncedTokenKey = "push_synced_apns_token"
    /// Token obtained but not yet persisted server-side (offline, or signed out).
    private static let pendingTokenKey = "push_pending_apns_token"

    /// Saved since the app started. The server can lose a token, so every launch sends it.
    @ObservationIgnored private var sentToken: String?

    private(set) var currentToken: String?
    private(set) var lastError: String?

    init(
        defaults: UserDefaults = .standard,
        store: (any PushTokenStore)? = nil,
        device: (any PushRegistering)? = nil
    ) {
        self.defaults = defaults
        self.store = store ?? SupabasePushTokenStore(supabase: SupabaseClientProvider.shared)
        self.device = device ?? SystemPushRegistration()
        currentToken = defaults.string(forKey: Self.syncedTokenKey)
            ?? defaults.string(forKey: Self.pendingTokenKey)
    }

    // MARK: - Registration

    /// Asks iOS for a device token.
    ///
    /// Must only be called once notification authorization has been granted:
    /// registering first produces a token the user has not consented to receive
    /// alerts on, and iOS may not deliver one at all.
    func registerIfAuthorized(isAuthorized: Bool) {
        guard isAuthorized else {
            logger.debug("Notification permission not granted — skipping APNs registration")
            if currentToken != nil {
                // Granted before, and turned off in Settings since.
                Task { await giveUpToken() }
            }
            return
        }
        // Every push is about an account. Signed out, the phone stays unregistered.
        guard store.isSignedIn else { return }
        device.register()
    }

    // MARK: - Token lifecycle

    /// Called from the app delegate when APNs hands back a device token.
    func handleRegistration(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        currentToken = token
        lastError = nil

        guard token != sentToken else { return }

        defaults.set(token, forKey: Self.pendingTokenKey)
        Task { await syncPendingToken() }
    }

    /// Called from the app delegate when registration fails.
    ///
    /// A failure here must never be fatal: no push is a degraded experience, but
    /// geofence notifications are local and keep working regardless.
    func handleRegistrationFailure(_ error: Error) {
        lastError = error.localizedDescription
        logger.error("APNs registration failed: \(error.localizedDescription, privacy: .public)")
    }

    /// Retries a queued upsert. Safe to call repeatedly — it no-ops when there is
    /// nothing pending, no session, or no connectivity.
    func syncPendingToken() async {
        guard let token = defaults.string(forKey: Self.pendingTokenKey) else { return }

        guard store.isSignedIn else {
            // Signed out: keep the token queued for after the next sign-in.
            logger.debug("No session — leaving APNs token queued")
            return
        }

        do {
            try await store.save(token)
            sentToken = token
            defaults.set(token, forKey: Self.syncedTokenKey)
            defaults.removeObject(forKey: Self.pendingTokenKey)
            logger.info("APNs token registered for the current user")
        } catch {
            // Stays pending; retried on the next connectivity change, sign-in, or
            // foreground.
            logger.error("Failed to upsert APNs token: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Called after a successful sign-in, so a token obtained before the user had
    /// a session still reaches the server.
    func handleSignIn() async {
        // Force a re-upsert: this token now belongs to a different account.
        sentToken = nil
        if let token = currentToken {
            defaults.set(token, forKey: Self.pendingTokenKey)
            defaults.removeObject(forKey: Self.syncedTokenKey)
        }
        // Signing out gave the token up, so there may be none until iOS sends a new one.
        registerIfAuthorized(isAuthorized: await device.isAuthorized())
        await syncPendingToken()
    }

    /// Clears the stored token server-side and locally, and gives it up on this phone.
    ///
    /// Without this, a signed-out device keeps receiving another account's
    /// digests, and a shared device leaks notifications across users. Giving it up needs
    /// no connection, so it also covers a sign-out while offline.
    func handleSignOut() async {
        await giveUpToken()
    }

    private func giveUpToken() async {
        defer {
            device.unregister()
            sentToken = nil
            defaults.removeObject(forKey: Self.syncedTokenKey)
            defaults.removeObject(forKey: Self.pendingTokenKey)
            currentToken = nil
        }

        guard store.isSignedIn, let token = currentToken else { return }

        do {
            try await store.clear(token)
            logger.info("APNs token cleared for the signed-out user")
        } catch {
            logger.error("Failed to clear APNs token: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Drops local token state after account deletion. The row is already gone,
    /// so there is nothing to clear server-side.
    func handleAccountDeleted() {
        device.unregister()
        sentToken = nil
        defaults.removeObject(forKey: Self.syncedTokenKey)
        defaults.removeObject(forKey: Self.pendingTokenKey)
        currentToken = nil
    }
}
