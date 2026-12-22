import Foundation
import LocalAuthentication

@MainActor
@Observable
final class BiometricLockService {
    // MARK: - State

    private(set) var isLocked: Bool
    /// True while the system is asking for Face ID or the passcode.
    private(set) var isAuthenticating = false

    // MARK: - Settings (saved to UserDefaults)

    /// Stored so `@Observable` tracks it; the toggle in Settings depends on that.
    var isBiometricLockEnabled: Bool {
        didSet { defaults.set(isBiometricLockEnabled, forKey: Self.lockEnabledKey) }
    }

    private static let lockEnabledKey = "loci_biometric_lock_enabled"
    private let defaults: UserDefaults

    /// Asks the owner of the phone to identify themselves. Injected so tests can answer.
    typealias OwnerCheck = @MainActor (_ reason: String) async throws -> Bool
    private let checkOwner: OwnerCheck

    init(defaults: UserDefaults = .standard, checkOwner: @escaping OwnerCheck = BiometricLockService.askOwner) {
        self.defaults = defaults
        self.checkOwner = checkOwner
        let isEnabled = defaults.bool(forKey: Self.lockEnabledKey)
        isBiometricLockEnabled = isEnabled
        // Locked from the first frame, before the app has even become active.
        isLocked = isEnabled
    }

    // MARK: - Grace Period

    private static let gracePeriod: TimeInterval = 5 * 60 // 5 minutes
    private var lastAuthenticatedDate: Date?

    // MARK: - Biometric Availability

    var biometricType: BiometricType {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .none
        }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        case .opticID: return .opticID
        @unknown default: return .none
        }
    }

    func canUseBiometrics() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    /// Turning the lock on takes Face ID or Touch ID. Turning it off must work without:
    /// the app goes on asking for the passcode after either has been taken away.
    var canChangeLock: Bool {
        isBiometricLockEnabled || canUseBiometrics()
    }

    // MARK: - Authentication

    /// Triggers biometric prompt with device passcode fallback.
    /// Returns `true` if authentication succeeded.
    func authenticate() async throws -> Bool {
        try await authenticate(reason: String(localized: "Unlock Lociate to access your notes"))
    }

    /// Makes sure the owner is the one asking, before something leaves the app.
    func confirmOwner(reason: String) async throws -> Bool {
        try await authenticate(reason: reason)
    }

    private func authenticate(reason: String) async throws -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let success = try await checkOwner(reason)
            if success {
                lastAuthenticatedDate = Date()
                isLocked = false
                SecurityAuditLogger.shared.log(event: .biometricUnlock)
            }
            return success
        } catch {
            SecurityAuditLogger.shared.log(event: .biometricFailure)
            throw BiometricError.authenticationFailed(error)
        }
    }

    static func askOwner(reason: String) async throws -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = String(localized: "Use Passcode")

        var error: NSError?
        // With passcode fallback.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // A phone without a passcode has no owner to check, and locking its user out
            // of their own notes would protect nothing.
            if (error as? LAError)?.code == .passcodeNotSet { return true }
            throw error ?? LAError(.authenticationFailed)
        }
        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }

    // MARK: - Lock Management

    /// Called when app enters foreground to determine if lock should engage.
    /// Since we now lock immediately on `.background` (see recordBackgroundTransition),
    /// the grace period only survives brief `.inactive` transitions (e.g. notification
    /// center pull-down) — never a true background send.
    func lockIfNeeded() {
        guard isBiometricLockEnabled else {
            isLocked = false
            return
        }
        // The prompt itself makes the app inactive and then active again.
        guard !isAuthenticating else { return }

        if let lastAuth = lastAuthenticatedDate,
           Date().timeIntervalSince(lastAuth) < Self.gracePeriod {
            return
        }

        isLocked = true
    }

    /// Called on scenePhase==.background. Locks immediately so an attacker who
    /// pockets a briefly-unlocked device cannot reopen the app without biometric
    /// re-auth. This closes the 5-minute grace-period bypass identified in the
    /// 2026-04 security audit (US-175).
    func recordBackgroundTransition() {
        guard isBiometricLockEnabled else { return }
        lastAuthenticatedDate = nil
        isLocked = true
    }
}

// MARK: - Types

enum BiometricType {
    case faceID
    case touchID
    case opticID
    case none

    var displayName: String {
        switch self {
        case .faceID: String(localized: "Face ID")
        case .touchID: String(localized: "Touch ID")
        case .opticID: String(localized: "Optic ID")
        // What the lock then falls back to.
        case .none: String(localized: "Passcode")
        }
    }

    var systemImageName: String {
        switch self {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        case .none: "lock"
        }
    }
}

enum BiometricError: Error, LocalizedError {
    case authenticationFailed(Error)
    case biometricsUnavailable

    var errorDescription: String? {
        switch self {
        case .authenticationFailed(let underlying):
            String(localized: "Authentication failed: \(underlying.localizedDescription)")
        case .biometricsUnavailable:
            String(localized: "Biometric authentication is not available on this device.")
        }
    }
}
