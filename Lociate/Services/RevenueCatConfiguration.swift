import Foundation
import os.log
import RevenueCat

enum RevenueCatConfiguration {
    // MARK: - API Keys

    static var apiKey: String {
        BuildSecrets.revenueCatAPIKey
    }

    private static let logger = Logger(subsystem: "app.lociate.ios", category: "Purchases")

    /// Whether `key` can configure RevenueCat. An empty or template key gives a paywall
    /// whose every button fails, so purchases are switched off instead.
    static func isUsableKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !BuildSecretsValidator.placeholders.contains(trimmed)
    }

    // MARK: - Offering IDs

    enum OfferingID {
        static let premiumMonthly = "premium_monthly"
        static let premiumYearly = "premium_yearly"
        static let familyMonthly = "family_monthly"
        static let familyYearly = "family_yearly"
        static let lifetimeIndividual = "lifetime_individual"
        static let lifetimeFamily = "lifetime_family"
    }

    // MARK: - Entitlement IDs

    enum EntitlementID {
        static let premium = "premium"
        static let family = "family"
    }

    // MARK: - Configure

    /// Call this once during app startup (e.g., in LociateApp.init).
    ///
    /// - Returns: False when the build has no usable key. Nothing is configured then, and
    ///   `Purchases.shared` must not be touched.
    @discardableResult
    static func configure() -> Bool {
        guard isUsableKey(apiKey) else {
            // A fault, so it shows in a sysdiagnose from a shipped build. CI is meant to
            // stop such a build before it gets this far.
            logger.fault("RevenueCat API key is missing or a placeholder. Purchases are disabled in this build.")
            return false
        }

        Purchases.logLevel = {
            #if DEBUG
            return .debug
            #else
            return .warn
            #endif
        }()

        Purchases.configure(withAPIKey: apiKey)
        return true
    }

    /// Ties purchases to the account. `userId` is the auth uid in lowercase; the server
    /// matches webhook events on that exact string.
    static func identify(userId: String) async throws -> CustomerInfo {
        guard Purchases.shared.appUserID != userId else {
            return try await Purchases.shared.customerInfo()
        }
        return try await Purchases.shared.logIn(userId).customerInfo
    }

    /// Detaches purchases from the account on sign-out. RevenueCat reports an error when
    /// nobody is logged in, so that case is answered directly.
    static func resetUser() async throws -> CustomerInfo {
        guard !Purchases.shared.isAnonymous else {
            return try await Purchases.shared.customerInfo()
        }
        return try await Purchases.shared.logOut()
    }
}
