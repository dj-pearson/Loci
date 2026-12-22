import Foundation
import SwiftUI

/// Tracks how long an account has been inactive on this device, and re-authentication
/// for sensitive operations. (US-145)
@MainActor
@Observable
final class SessionManager {
    // MARK: - State

    private(set) var sessionExpiryReason: ExpiryReason?
    private(set) var requiresReAuth = false
    var reAuthCompletion: ((Bool) -> Void)?

    enum ExpiryReason {
        case inactivity
        case tokenRefreshFailed

        var message: String {
            switch self {
            case .inactivity:
                String(localized: "Your session expired due to inactivity. Please sign in again.")
            case .tokenRefreshFailed:
                String(localized: "Your session could not be refreshed. Please sign in again.")
            }
        }
    }

    // MARK: - Keychain Keys

    private enum Keys {
        static let lastActivity = "app.lociate.ios.session.lastActivity"
    }

    private let keychain: KeychainItemStore
    private let now: () -> Date

    init(keychain: KeychainItemStore = KeychainService.store, now: @escaping () -> Date = Date.init) {
        self.keychain = keychain
        self.now = now
    }

    // MARK: - Activity Tracking

    @ObservationIgnored private var lastActivityUpdateTime: Date?

    /// Record meaningful user activity (creating/editing loci, navigating, etc.).
    /// Throttled to avoid excessive writes.
    func recordActivity() {
        let now = now()

        // Throttle updates to once per interval
        if let lastUpdate = lastActivityUpdateTime,
           now.timeIntervalSince(lastUpdate) < AppConstants.sessionActivityUpdateIntervalSeconds {
            return
        }

        if saveTimestamp(now, forKey: Keys.lastActivity) {
            lastActivityUpdateTime = now
        }
    }

    /// Returns false when the account has been inactive too long and must sign in again.
    ///
    /// Call this before `recordActivity()`, which would otherwise hide the gap.
    func checkSessionValidity() -> Bool {
        let lastActivity: Date?
        do {
            lastActivity = try loadTimestamp(forKey: Keys.lastActivity)
        } catch {
            // Usually a locked phone. The record exists but cannot be read, so this says
            // nothing about inactivity; the next foreground checks again.
            return true
        }

        guard let lastActivity else {
            // No activity recorded: a new session, so the clock starts here.
            recordActivity()
            return true
        }

        let limit = TimeInterval(AppConstants.sessionInactivityTimeoutDays) * 24 * 60 * 60
        if now().timeIntervalSince(lastActivity) >= limit {
            sessionExpiryReason = .inactivity
            return false
        }

        return true
    }

    // MARK: - Re-Authentication for Sensitive Operations

    /// Sensitive operations that require re-authentication.
    enum SensitiveOperation: String {
        case deleteAccount = "delete your account"
        case changePassword = "change your password"
        case manageHousehold = "manage household settings"
        case exportData = "export your data"
    }

    /// Request re-authentication before a sensitive operation.
    /// Caller should present a biometric/password prompt.
    func requestReAuth(for operation: SensitiveOperation, completion: @escaping (Bool) -> Void) {
        requiresReAuth = true
        reAuthCompletion = { [weak self] success in
            self?.requiresReAuth = false
            self?.reAuthCompletion = nil
            if success {
                self?.recordActivity()
            }
            completion(success)
        }
    }

    /// Complete the re-authentication flow.
    func completeReAuth(success: Bool) {
        reAuthCompletion?(success)
    }

    // MARK: - Session Cleanup

    /// Clear all session data on sign out.
    func clearSession() {
        try? keychain.delete(key: Keys.lastActivity)
        sessionExpiryReason = nil
        requiresReAuth = false
        reAuthCompletion = nil
        lastActivityUpdateTime = nil
    }

    // MARK: - Keychain Helpers

    private func saveTimestamp(_ date: Date, forKey key: String) -> Bool {
        let data = withUnsafeBytes(of: date.timeIntervalSince1970) { Data($0) }
        return (try? keychain.save(key: key, data: data)) != nil
    }

    private func loadTimestamp(forKey key: String) throws -> Date? {
        guard let data = try keychain.load(key: key),
              data.count == MemoryLayout<TimeInterval>.size else { return nil }
        let interval = data.withUnsafeBytes { $0.loadUnaligned(as: TimeInterval.self) }
        return Date(timeIntervalSince1970: interval)
    }
}
