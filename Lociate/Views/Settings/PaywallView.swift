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
        /// This build cannot sell anything.
        case unavailable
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
                VStack(spacing: Space.lg) {
                    header
                    offers
                    PlanComparisonView()
                    restoreAndLegalSection
                }
                .padding(.horizontal, Space.md)
                .padding(.bottom, Space.xl)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .onPaper()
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
        VStack(spacing: Space.xs) {
            Text(blockedFeature?.title ?? String(localized: "Premium and Family"))
                .font(.display)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text(blockedFeature?.message
                ?? String(localized: "Keep as many notes as you like, on all your devices. Family adds sharing with up to 6 people."))
                .foregroundStyle(Palette.inkSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, Space.md)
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
        case .unavailable:
            Text(SubscriptionService.storeUnavailableMessage)
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .card(padding: Space.lg)
        case .ready(let plans) where plans.isEmpty:
            notice(String(localized: "Nothing is for sale right now. Please try again later."))
        case .ready(let plans):
            billingPicker
            planCard(
                title: String(localized: "Premium"),
                tier: .premium,
                monthly: plans[RevenueCatConfiguration.OfferingID.premiumMonthly],
                yearly: plans[RevenueCatConfiguration.OfferingID.premiumYearly]
            )
            planCard(
                title: String(localized: "Family"),
                tier: .family,
                monthly: plans[RevenueCatConfiguration.OfferingID.familyMonthly],
                yearly: plans[RevenueCatConfiguration.OfferingID.familyYearly]
            )
            lifetimeSection(plans)
        }
    }

    private func notice(_ text: String) -> some View {
        VStack(spacing: Space.md) {
            Text(text)
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
            Button(String(localized: "Try Again")) {
                Task { await loadPlans() }
            }
            .buttonStyle(.secondary)
        }
        .card(padding: Space.lg)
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
        tier: SubscriptionTier,
        monthly: SubscriptionService.Plan?,
        yearly: SubscriptionService.Plan?
    ) -> some View {
        // A plan the store does not offer is left out rather than shown without a price.
        if let plan = billing == .yearly ? yearly : monthly {
            VStack(alignment: .leading, spacing: Space.xs) {
                Label(title, systemImage: tier.systemImageName)
                    .font(.headline)
                    .foregroundStyle(Palette.brand)

                Text(plan.offer.billedText)
                    .font(.screenTitle)
                    .foregroundStyle(Palette.ink)

                if let percent = plan.offer.savingsPercent(comparedTo: monthly?.offer) {
                    Text(String(localized: "\((Double(percent) / 100).formatted(.percent)) less than paying monthly"))
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                }

                ForEach(features(of: tier), id: \.self) { feature in
                    Label {
                        Text(feature)
                            .foregroundStyle(Palette.ink)
                    } icon: {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Palette.brand)
                    }
                    .font(.body)
                }

                if isIncluded(tier) {
                    Text(subscriptionService.currentTier == tier
                        ? String(localized: "This is your plan.")
                        : String(localized: "Your plan includes this."))
                        .font(.headline)
                        .padding(.top, Space.xs)
                } else {
                    buyButton(for: plan)
                }
            }
            .card()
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
        VStack(alignment: .leading, spacing: Space.xs) {
            Button {
                Task { await buy(plan) }
            } label: {
                Text(plan.offer.freeTrial == nil
                    ? String(localized: "Subscribe")
                    : String(localized: "Start Free Trial"))
            }
            .buttonStyle(.primary)
            .disabled(subscriptionService.isLoading)

            Text(plan.offer.disclosure)
                .font(.footnote)
                .foregroundStyle(Palette.inkSecondary)
        }
        .padding(.top, Space.xs)
    }

    // MARK: - Lifetime

    @ViewBuilder
    private func lifetimeSection(_ plans: [SubscriptionService.Plan]) -> some View {
        let individual = isIncluded(.premium) ? nil : plans[RevenueCatConfiguration.OfferingID.lifetimeIndividual]
        let family = plans[RevenueCatConfiguration.OfferingID.lifetimeFamily]

        if individual != nil || family != nil {
            VStack(alignment: .leading, spacing: Space.md) {
                Text(String(localized: "Pay Once"))
                    .font(.sectionTitle)
                    .foregroundStyle(Palette.ink)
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
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            .card()
        }
    }

    private func lifetimeRow(title: String, plan: SubscriptionService.Plan) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Button {
                Task { await buy(plan) }
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    Text(plan.offer.priceText)
                        .fontWeight(.bold)
                }
            }
            .buttonStyle(.secondary)
            .disabled(subscriptionService.isLoading)

            Text(plan.offer.disclosure)
                .font(.footnote)
                .foregroundStyle(Palette.inkSecondary)
        }
    }

    // MARK: - Restore & Legal

    private var restoreAndLegalSection: some View {
        VStack(spacing: Space.xs) {
            Button {
                Task { await restorePurchases() }
            } label: {
                if subscriptionService.isLoading {
                    ProgressView()
                        .frame(minHeight: TapTarget.minimum)
                } else {
                    Text(String(localized: "Restore Purchases"))
                        .frame(minHeight: TapTarget.minimum)
                }
            }
            .disabled(subscriptionService.isLoading || !subscriptionService.isStoreAvailable)

            // Side by side until the text is too large for that.
            FlowLayout(spacing: Space.lg) {
                Link(destination: URL(string: "https://lociate.app/terms")!) {
                    Text(String(localized: "Terms of Service"))
                        .frame(minHeight: TapTarget.minimum)
                }
                Link(destination: URL(string: "https://lociate.app/privacy")!) {
                    Text(String(localized: "Privacy Policy"))
                        .frame(minHeight: TapTarget.minimum)
                }
            }
            .font(.subheadline)
        }
    }

    // MARK: - Actions

    private func loadPlans() async {
        guard subscriptionService.isStoreAvailable else {
            state = .unavailable
            return
        }
        state = .loading
        do {
            state = .ready(try await subscriptionService.fetchPlans())
        } catch is SubscriptionService.StoreUnavailable {
            state = .unavailable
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
