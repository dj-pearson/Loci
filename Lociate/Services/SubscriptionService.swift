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
    /// False when this build has no RevenueCat key. Nothing can be bought or restored.
    private(set) var isStoreAvailable = true

    /// Why a purchase or restore did not start.
    struct StoreUnavailable: LocalizedError {
        var errorDescription: String? { SubscriptionService.storeUnavailableMessage }
    }

    nonisolated static let storeUnavailableMessage = String(
        localized: "Purchases aren't available in this version of Lociate. Your notes and the free plan work as usual."
    )

    private static let lastTierKey = "loci_last_known_tier"
    private let defaults: UserDefaults
    @ObservationIgnored var tierDidChange: () -> Void = {}

    /// Who purchases belong to. Remembered until `start()`, because the session is
    /// usually restored before RevenueCat has been configured.
    @ObservationIgnored private var account: AuthService.AccountState = .unknown
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var startWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var identityTask: Task<Void, Never>?
    private let confirmation: PlanConfirmation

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
    init(defaults: UserDefaults = .standard, confirmation: PlanConfirmation? = nil) {
        self.defaults = defaults
        self.confirmation = confirmation ?? PlanConfirmation(defaults: defaults)
        currentTier = defaults.string(forKey: Self.lastTierKey).flatMap(SubscriptionTier.init(rawValue:)) ?? .free
        super.init()
    }

    /// Attaches the delegate and loads entitlements. Safe to call more than once.
    ///
    /// Must run after `RevenueCatConfiguration.configure()`.
    func start() {
        Purchases.shared.delegate = self
        isStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters = []
        Task {
            await checkEntitlements()
        }
        syncIdentity()
    }

    /// The build has no RevenueCat key, so `start()` will never run. Anyone waiting for
    /// it is told instead of waiting forever.
    func markStoreUnavailable() {
        isStoreAvailable = false
        startWaiters.forEach { $0.resume() }
        startWaiters = []
    }

    /// A link can open the paywall before the deferred launch work has reached RevenueCat.
    private func waitUntilStarted() async throws {
        if !isStarted, isStoreAvailable {
            await withCheckedContinuation { startWaiters.append($0) }
        }
        guard isStarted else { throw StoreUnavailable() }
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
                    await confirmation.confirm(currentTier, for: authId)
                case .signedOut:
                    updateTier(from: try await RevenueCatConfiguration.resetUser())
                }
            } catch {
                // Retried on the next foreground; the tier keeps its current value.
            }
        }
    }

    /// Has the server look the plan up, after it treated the account as having less.
    ///
    /// - Returns: Whether it has the plan now, so that what it refused is worth another try.
    func confirmRefusedPlan() async -> Bool {
        await identityTask?.value
        guard case .signedIn(let authId) = account else { return false }
        return await confirmation.confirm(currentTier, for: authId, isRefused: true)
    }

    // MARK: - Offerings

    /// A plan the user can buy, and what it costs them.
    struct Plan: Identifiable {
        let package: Package
        let offer: PlanOffer

        var id: String { offer.id }
    }

    /// Asks the store what is for sale. Empty when nothing is.
    func fetchPlans() async throws -> [Plan] {
        #if DEBUG
        if DemoMode.isActive { return DemoMode.plans }
        #endif
        try await waitUntilStarted()
        let packages = try await Purchases.shared.offerings().current?.availablePackages ?? []
        let withTrial = packages.filter { $0.storeProduct.introductoryDiscount?.paymentMode == .freeTrial }
        let eligibility = withTrial.isEmpty
            ? [:]
            : await Purchases.shared.checkTrialOrIntroDiscountEligibility(packages: withTrial)
        return packages.map { package in
            // "Unknown" is not a promise the app can make.
            Plan(package: package, offer: PlanOffer(package, isTrialEligible: eligibility[package]?.status == .eligible))
        }
    }

    // MARK: - Purchase

    /// Completes a purchase for the given package.
    /// Returns `true` if the purchase succeeded and entitlements were updated.
    @discardableResult
    func purchase(_ package: Package) async throws -> Bool {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        try await waitUntilStarted()
        let result = try await Purchases.shared.purchase(package: package)

        if result.userCancelled {
            return false
        }

        updateTier(from: result.customerInfo)
        syncIdentity()
        AnalyticsService.shared.trackSubscriptionPurchased()
        return true
    }

    // MARK: - Restore

    static let nothingToRestoreMessage = String(
        localized: "No purchases were found for the Apple Account this iPhone uses in the App Store."
    )

    /// Restores previous purchases and updates the subscription tier.
    ///
    /// - Returns: The plan the user has afterwards, which is free when nothing was found.
    func restorePurchases() async throws -> SubscriptionTier {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        try await waitUntilStarted()
        let customerInfo = try await Purchases.shared.restorePurchases()
        updateTier(from: customerInfo)
        syncIdentity()
        return currentTier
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
        WidgetSettings().isPremium = currentTier != .free
        WidgetCenter.shared.reloadAllTimelines()
    }

    func clearError() {
        errorMessage = nil
    }
}

// MARK: - Store Data

private extension PlanOffer {
    init(_ package: Package, isTrialEligible: Bool) {
        let product = package.storeProduct
        let trial = product.introductoryDiscount.flatMap { discount -> Period? in
            guard isTrialEligible, discount.paymentMode == .freeTrial else { return nil }
            return Period(discount.subscriptionPeriod, times: discount.numberOfPeriods)
        }
        self.init(
            id: package.identifier,
            price: product.price,
            priceText: product.localizedPriceString,
            period: product.subscriptionPeriod.map { Period($0) },
            freeTrial: trial
        )
    }
}

private extension PlanOffer.Period {
    init(_ period: SubscriptionPeriod, times: Int = 1) {
        let unit: Unit = switch period.unit {
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        }
        self.init(value: period.value * max(times, 1), unit: unit)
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
