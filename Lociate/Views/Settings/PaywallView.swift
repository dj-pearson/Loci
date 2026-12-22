import SwiftUI

/// The plans, what they cost, and the terms. Prices, periods and trials are whatever the
/// App Store says; without an answer from it nothing can be bought here.
struct PaywallView: View {
    private enum Billing: Hashable {
        case monthly, yearly
    }

    private enum LoadState {
        case loading
        case failed
        case ready([SubscriptionService.Plan])
    }

    let subscriptionService: SubscriptionService
    /// What the user tried to do that needs a plan, if that is why they are here.
    var blockedFeature: BlockedFeature?

    @Environment(\.dismiss) private var dismiss
    @State private var state = LoadState.loading
    @State private var billing = Billing.monthly
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.lg) {
                    header
                    offers
                    PlanComparisonView()
                    restoreAndLegalSection
                }
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.bottom, Theme.Spacing.xl)
            }
            .background(Theme.background)
            .navigationTitle(String(localized: "Choose Your Plan"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close")) {
                        dismiss()
                    }
                }
            }
            .alert(
                String(localized: "Purchases"),
                isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })
            ) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .task {
                await loadPlans()
            }
            .onAppear {
                AnalyticsService.shared.trackPaywallShown()
            }
        }
        .makesWayForLinks()
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: Theme.Spacing.sm) {
            Text(blockedFeature?.title ?? String(localized: "Premium and Family"))
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)

            Text(blockedFeature?.message
                ?? String(localized: "Keep as many notes as you like, on all your devices. Family adds sharing with up to 6 people."))
                .foregroundStyle(Theme.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, Theme.Spacing.md)
    }

    // MARK: - Offers

    @ViewBuilder
    private var offers: some View {
        switch state {
        case .loading:
            ProgressView(String(localized: "Getting prices..."))
                .frame(maxWidth: .infinity, minHeight: 160)
        case .failed:
            notice(String(localized: "Prices could not be loaded. Check your connection and try again."))
        case .ready(let plans) where plans.isEmpty:
            notice(String(localized: "Nothing is for sale right now. Please try again later."))
        case .ready(let plans):
            billingPicker
            planCard(
                title: String(localized: "Premium"),
                systemImage: "star.fill",
                tier: .premium,
                monthly: plans[RevenueCatConfiguration.OfferingID.premiumMonthly],
                yearly: plans[RevenueCatConfiguration.OfferingID.premiumYearly]
            )
            planCard(
                title: String(localized: "Family"),
                systemImage: "person.3.fill",
                tier: .family,
                monthly: plans[RevenueCatConfiguration.OfferingID.familyMonthly],
                yearly: plans[RevenueCatConfiguration.OfferingID.familyYearly]
            )
            lifetimeSection(plans)
        }
    }

    private func notice(_ text: String) -> some View {
        VStack(spacing: Theme.Spacing.md) {
            Text(text)
                .multilineTextAlignment(.center)
            Button(String(localized: "Try Again")) {
                Task { await loadPlans() }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(Theme.Spacing.lg)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large))
    }

    private var billingPicker: some View {
        Picker(String(localized: "Billing"), selection: $billing) {
            Text(String(localized: "Monthly")).tag(Billing.monthly)
            Text(String(localized: "Yearly")).tag(Billing.yearly)
        }
        .pickerStyle(.segmented)
        .accessibilityLabel(String(localized: "Billing"))
    }

    // MARK: - Subscriptions

    @ViewBuilder
    private func planCard(
        title: String,
        systemImage: String,
        tier: SubscriptionTier,
        monthly: SubscriptionService.Plan?,
        yearly: SubscriptionService.Plan?
    ) -> some View {
        // A plan the store does not offer is left out rather than shown without a price.
        if let plan = billing == .yearly ? yearly : monthly {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Label(title, systemImage: systemImage)
                    .font(Theme.Typography.headline)

                Text(plan.offer.billedText)
                    .font(.title2.weight(.bold))

                if let percent = plan.offer.savingsPercent(comparedTo: monthly?.offer) {
                    Text(String(localized: "\(percent)% less than paying monthly"))
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                }

                ForEach(features(of: tier), id: \.self) { feature in
                    Label(feature, systemImage: "checkmark")
                        .font(Theme.Typography.body)
                }

                if isIncluded(tier) {
                    Text(subscriptionService.currentTier == tier
                        ? String(localized: "This is your plan.")
                        : String(localized: "Your plan includes this."))
                        .font(.headline)
                        .padding(.top, Theme.Spacing.sm)
                } else {
                    buyButton(for: plan)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.md)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large))
        }
    }

    private func isIncluded(_ tier: SubscriptionTier) -> Bool {
        switch subscriptionService.currentTier {
        case .free: false
        case .premium: tier == .premium
        case .family: true
        }
    }

    private func features(of tier: SubscriptionTier) -> [String] {
        tier == .family
            ? [
                String(localized: "Everything in Premium"),
                String(localized: "Share notes with up to 6 people"),
            ]
            : [
                String(localized: "Unlimited notes"),
                String(localized: "Sync and backup"),
                String(localized: "Search"),
                String(localized: "Home screen widget"),
                String(localized: "Categories picked for you"),
            ]
    }

    private func buyButton(for plan: SubscriptionService.Plan) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Button {
                Task { await buy(plan) }
            } label: {
                Text(plan.offer.freeTrial == nil
                    ? String(localized: "Subscribe")
                    : String(localized: "Start Free Trial"))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .disabled(subscriptionService.isLoading)

            Text(plan.offer.disclosure)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.top, Theme.Spacing.sm)
    }

    // MARK: - Lifetime

    @ViewBuilder
    private func lifetimeSection(_ plans: [SubscriptionService.Plan]) -> some View {
        let individual = isIncluded(.premium) ? nil : plans[RevenueCatConfiguration.OfferingID.lifetimeIndividual]
        let family = plans[RevenueCatConfiguration.OfferingID.lifetimeFamily]

        if individual != nil || family != nil {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Text(String(localized: "Pay Once"))
                    .font(Theme.Typography.headline)
                    .accessibilityAddTraits(.isHeader)

                if let individual {
                    lifetimeRow(title: String(localized: "Premium for Life"), plan: individual)
                }
                if let family {
                    lifetimeRow(title: String(localized: "Family for Life"), plan: family)
                }

                if subscriptionService.currentTier != .free {
                    Text(String(localized: "This doesn't cancel a subscription you already have. Do that in your App Store settings."))
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.md)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large))
        }
    }

    private func lifetimeRow(title: String, plan: SubscriptionService.Plan) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Button {
                Task { await buy(plan) }
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    Text(plan.offer.priceText)
                        .fontWeight(.bold)
                }
                .frame(minHeight: 32)
            }
            .buttonStyle(.bordered)
            .disabled(subscriptionService.isLoading)

            Text(plan.offer.disclosure)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    // MARK: - Restore & Legal

    private var restoreAndLegalSection: some View {
        VStack(spacing: Theme.Spacing.sm) {
            Button {
                Task { await restorePurchases() }
            } label: {
                if subscriptionService.isLoading {
                    ProgressView()
                        .frame(minHeight: 44)
                } else {
                    Text(String(localized: "Restore Purchases"))
                        .frame(minHeight: 44)
                }
            }
            .disabled(subscriptionService.isLoading)

            HStack(spacing: Theme.Spacing.lg) {
                Link(destination: URL(string: "https://lociate.app/terms")!) {
                    Text(String(localized: "Terms of Service"))
                        .frame(minHeight: 44)
                }
                Link(destination: URL(string: "https://lociate.app/privacy")!) {
                    Text(String(localized: "Privacy Policy"))
                        .frame(minHeight: 44)
                }
            }
            .font(.footnote)
        }
    }

    // MARK: - Actions

    private func loadPlans() async {
        state = .loading
        do {
            state = .ready(try await subscriptionService.fetchPlans())
        } catch {
            state = .failed
        }
    }

    private func buy(_ plan: SubscriptionService.Plan) async {
        do {
            if try await subscriptionService.purchase(plan.package) {
                dismiss()
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func restorePurchases() async {
        do {
            if try await subscriptionService.restorePurchases() == .free {
                message = SubscriptionService.nothingToRestoreMessage
            } else {
                dismiss()
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

private extension [SubscriptionService.Plan] {
    subscript(id: String) -> SubscriptionService.Plan? {
        first { $0.id == id }
    }
}
