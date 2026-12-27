import Foundation
import RevenueCat

enum RevenueCatConfiguration {
    // MARK: - API Keys

    static var apiKey: String {
        BuildSecrets.revenueCatAPIKey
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
    static func configure() {
        Purchases.logLevel = {
            #if DEBUG
            return .debug
            #else
            return .warn
            #endif
        }()

        Purchases.configure(withAPIKey: apiKey)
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
