import CryptoKit
import Foundation
import os.log
import TelemetryDeck

// MARK: - Analytics Event

enum AnalyticsEvent: String {
    case appLaunch = "app_launch"
    case locusCreated = "locus_created"
    case locusViewed = "locus_viewed"
    case recordingStarted = "recording_started"
    case recordingCompleted = "recording_completed"
    case searchPerformed = "search_performed"
    case householdCreated = "household_created"
    case householdJoined = "household_joined"
    case paywallShown = "paywall_shown"
    case subscriptionPurchased = "subscription_purchased"
    case geofenceTriggered = "geofence_triggered"
    case integrityCheckFailed = "integrity_check_failed"
}

// MARK: - Analytics Service

@MainActor
@Observable
final class AnalyticsService {
    static let shared = AnalyticsService()

    private static let appID = BuildSecrets.telemetryDeckAppID
    private static let optOutKey = "lociate_analytics_opt_out"
    private let logger = Logger(subsystem: "app.lociate.ios", category: "Analytics")

    /// Stored so `@Observable` tracks it; written through to UserDefaults.
    var isOptedOut: Bool {
        didSet { defaults.set(isOptedOut, forKey: Self.optOutKey) }
    }

    private let defaults: UserDefaults
    /// Hash of the signed-in user, kept so `configure()` can apply it: the session is
    /// often restored before the SDK is ready.
    @ObservationIgnored private(set) var userHash: String?
    /// Test hook: sees every event that is not dropped by the opt-out.
    @ObservationIgnored private let onTrack: ((AnalyticsEvent, [String: String]) -> Void)?

    private var isDebug: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    init(
        defaults: UserDefaults = .standard,
        onTrack: ((AnalyticsEvent, [String: String]) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.onTrack = onTrack
        isOptedOut = defaults.bool(forKey: Self.optOutKey)
    }

    // MARK: - Configuration

    func configure() {
        // Also called when the user turns statistics back on.
        guard !isConfigured else { return }
        guard !isOptedOut else {
            logger.info("Analytics opted out, skipping configuration")
            return
        }

        guard !Self.appID.isEmpty else {
            logger.info("TelemetryDeck app ID not configured, skipping")
            return
        }

        if isDebug {
            // Debug builds stay console-only so development traffic never pollutes
            // production dashboards.
            logger.info("TelemetryDeck configured in debug mode (console-only)")
            isConfigured = true
        } else {
            TelemetryDeck.initialize(config: .init(appID: Self.appID))
            isConfigured = true
            if let userHash {
                TelemetryDeck.updateDefaultUserID(to: userHash)
            }
            logger.info("TelemetryDeck configured for production")
        }
    }

    /// Guards every signal: without it a build whose app ID is empty would call
    /// into an uninitialized SDK on the first tracked event.
    private(set) var isConfigured = false

    // MARK: - Event Tracking

    func track(_ event: AnalyticsEvent, parameters: [String: String] = [:]) {
        guard !isOptedOut else { return }
        onTrack?(event, parameters)

        if isDebug {
            let params = parameters.isEmpty ? "" : " \(parameters)"
            logger.debug("[Analytics] \(event.rawValue)\(params)")
            return
        }

        guard isConfigured else { return }
        TelemetryDeck.signal(event.rawValue, parameters: parameters)
    }

    // MARK: - Convenience Methods

    func trackLocusCreated(category: String) {
        track(.locusCreated, parameters: ["category": category])
    }

    func trackRecordingStarted() {
        track(.recordingStarted)
    }

    func trackRecordingCompleted() {
        track(.recordingCompleted)
    }

    func trackSearchPerformed() {
        track(.searchPerformed)
    }

    func trackHouseholdCreated() {
        track(.householdCreated)
    }

    func trackHouseholdJoined() {
        track(.householdJoined)
    }

    func trackPaywallShown() {
        track(.paywallShown)
    }

    func trackSubscriptionPurchased() {
        track(.subscriptionPurchased)
    }

    func trackAppLaunch() {
        track(.appLaunch)
    }

    func trackLocusViewed() {
        track(.locusViewed)
    }

    func trackGeofenceTriggered() {
        track(.geofenceTriggered)
    }

    // MARK: - User Identity (Hashed)

    /// Sets the TelemetryDeck user identifier as a SHA-256 hash of the user ID.
    /// No raw PII is sent to analytics.
    func setUser(id: String) {
        let hashed = SHA256.hash(data: Data(id.lowercased().utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        userHash = hashed

        // US-199: the crash reporter uses the same hashed identity, so a crash and
        // the analytics trail leading to it can be correlated without either
        // holding a raw user id.
        CrashReportingService.setUser(hashedId: hashed)

        guard !isDebug, isConfigured else { return }
        // Only the hash is ever sent, never the raw Supabase user id or an email address.
        TelemetryDeck.updateDefaultUserID(to: hashed)
    }

    func clearUser() {
        userHash = nil
        CrashReportingService.setUser(hashedId: nil)

        guard !isDebug, isConfigured else { return }
        TelemetryDeck.updateDefaultUserID(to: nil)
    }
}
