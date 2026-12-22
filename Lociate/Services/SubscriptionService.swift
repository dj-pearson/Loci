import Foundation
import RevenueCat
import WidgetKit

@MainActor
@Observable
final class SubscriptionService: NSObject, PurchasesDelegate {
    // MARK: - Published State

    /// Starts as it was last time: RevenueCat is not asked on background launches, and
    /// may not answer without a connection.
    private(set) var currentTier: SubscriptionTier {
        didSet {
            guard currentTier != oldValue else { return }
            defaults.set(currentTier.rawValue, forKey: Self.lastTierKey)
            tierDidChange()
        }
    }
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    private static let lastTierKey = "loci_last_known_tier"
    private let defaults: UserDefaults
    @ObservationIgnored var tierDidChange: () -> Void = {}

    /// Who purchases belong to. Remembered until `start()`, because the session is
    /// usually restored before RevenueCat has been configured.
    @ObservationIgnored private var account: AuthService.AccountState = .unknown
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var identityTask: Task<Void, Never>?

    // MARK: - Initialization

    /// Deliberately does NOT touch `Purchases.shared`.
    ///
    /// `Purchases.shared` traps with "Purchases has not been configured" until
    /// `Purchases.configure` has run. LociateApp creates this service in a stored
    /// property initializer, which runs while the App value is being constructed —
    /// long before the deferred `.task` that calls `RevenueCatConfiguration.configure()`
    /// (US-177 moved configuration off the launch path). Reaching for the SDK here was
    /// therefore a guaranteed crash on launch, and it is what made the iOS unit tests
    /// abort: the test host launches the app.
    ///
    /// Call `start()` once RevenueCat has been configured.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        currentTier = defaults.string(forKey: Self.lastTierKey).flatMap(SubscriptionTier.init(rawValue:)) ?? .free
        super.init()
    }

    /// Attaches the delegate and loads entitlements. Safe to call more than once.
    ///
    /// Must run after `RevenueCatConfiguration.configure()`.
    func start() {
        Purchases.shared.delegate = self
        isStarted = true
        Task {
            await checkEntitlements()
        }
        syncIdentity()
    }

    // MARK: - Account

    /// Follows the signed-in account. Safe to call before `start()`.
    func setAccount(_ account: AuthService.AccountState) {
        self.account = account
        syncIdentity()
    }

    /// Brings RevenueCat's user in line with the account. Does nothing when they already
    /// match, so it is also called on foreground to retry one that failed offline.
    func syncIdentity() {
        guard isStarted, account != .unknown else { return }
        let account = account
        let previous = identityTask
        identityTask = Task {
            // In order: a sign-out followed at once by a sign-in must not end anonymous.
            await previous?.value
            do {
                switch account {
                case .unknown:
                    break
                case .signedIn(let authId):
                    updateTier(from: try await RevenueCatConfiguration.identify(userId: authId.uuidString.lowercased()))
                case .signedOut:
                    updateTier(from: try await RevenueCatConfiguration.resetUser())
                }
            } catch {
                // Retried on the next foreground; the tier keeps its current value.
            }
        }
    }

    // MARK: - Offerings

    /// Fetches available subscription packages from RevenueCat.
    func fetchOfferings() async throws -> [Package] {
        isLoading = true
        defer { isLoading = false }

        let offerings = try await Purchases.shared.offerings()
        guard let current = offerings.current else {
            return []
        }
        return current.availablePackages
    }

    // MARK: - Purchase

    /// Completes a purchase for the given package.
    /// Returns `true` if the purchase succeeded and entitlements were updated.
    @discardableResult
    func purchase(_ package: Package) async throws -> Bool {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let result = try await Purchases.shared.purchase(package: package)

        if result.userCancelled {
            return false
        }

        updateTier(from: result.customerInfo)
        AnalyticsService.shared.trackSubscriptionPurchased()
        return true
    }

    // MARK: - Restore

    /// Restores previous purchases and updates the subscription tier.
    func restorePurchases() async throws {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let customerInfo = try await Purchases.shared.restorePurchases()
        updateTier(from: customerInfo)
    }

    // MARK: - Entitlements

    /// Checks current entitlements and updates the subscription tier.
    func checkEntitlements() async {
        do {
            let customerInfo = try await Purchases.shared.customerInfo()
            updateTier(from: customerInfo)
        } catch {
            // Silently fail — tier stays at current value (offline-first)
        }
    }

    // MARK: - Feature Gating

    /// Returns `true` if the given feature requires a subscription upgrade.
    func isPremiumFeature(_ feature: PremiumFeature) -> Bool {
        switch feature {
        case .unlimitedLoci:
            return currentTier == .free
        case .aiCategorization:
            return !currentTier.limits.hasAICategorization
        case .cloudSync:
            return !currentTier.limits.hasCloudSync
        case .widget:
            return !currentTier.limits.hasWidget
        case .search:
            return !currentTier.limits.hasSearch
        case .familySharing:
            return !currentTier.limits.hasFamilySharing
        }
    }

    /// Account deletion. A subscription outlives it and comes back with "Restore".
    func forgetTier() {
        currentTier = .free
        updateWidget()
    }

    // MARK: - PurchasesDelegate

    nonisolated func purchases(_ purchases: Purchases, receivedUpdated customerInfo: CustomerInfo) {
        Task { @MainActor in
            self.updateTier(from: customerInfo)
        }
    }

    // MARK: - Private

    private func updateTier(from customerInfo: CustomerInfo) {
        if customerInfo.entitlements[RevenueCatConfiguration.EntitlementID.family]?.isActive == true {
            currentTier = .family
        } else if customerInfo.entitlements[RevenueCatConfiguration.EntitlementID.premium]?.isActive == true {
            currentTier = .premium
        } else {
            currentTier = .free
        }

        updateWidget()
    }

    private func updateWidget() {
        // Persist premium status to App Group for widget access
        let defaults = UserDefaults(suiteName: "group.app.lociate.ios")
        defaults?.set(currentTier != .free, forKey: "widget_is_premium")
        WidgetCenter.shared.reloadAllTimelines()
    }

    func clearError() {
        errorMessage = nil
    }
}

// MARK: - Premium Features

enum PremiumFeature: String, CaseIterable {
    case unlimitedLoci
    case aiCategorization
    case cloudSync
    case widget
    case search
    case familySharing
}
