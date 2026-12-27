import SwiftUI

/// The plan the user has, and how to change it (US-176).
struct ManageSubscriptionView: View {
    @Environment(SubscriptionService.self) private var subscriptionService

    @State private var isRestoring = false
    @State private var restoreMessage: String?
    @State private var showPaywall = false

    private static let appStoreSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    var body: some View {
        PaperForm {
            currentPlanSection
            manageSection
            actionsSection
        }
        .navigationTitle(String(localized: "Plan"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            String(localized: "Restore Purchases"),
            isPresented: Binding(
                get: { restoreMessage != nil },
                set: { if !$0 { restoreMessage = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) { restoreMessage = nil }
        } message: {
            Text(restoreMessage ?? "")
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(subscriptionService: subscriptionService)
        }
    }

    // MARK: - Current Plan

    private var currentPlanSection: some View {
        Section {
            IdentityRow(
                title: subscriptionService.currentTier.displayName,
                subtitle: tierDescription,
                icon: .symbol(subscriptionService.currentTier.systemImageName)
            )
        }
    }

    // MARK: - Manage

    private var manageSection: some View {
        Section {
            if subscriptionService.currentTier == .free {
                Button {
                    showPaywall = true
                } label: {
                    Label(String(localized: "See Plans"), systemImage: "star")
                }
            } else {
                Link(destination: Self.appStoreSubscriptionsURL) {
                    Label(String(localized: "Change or Cancel Plan"), systemImage: "arrow.up.forward.app")
                }
                .accessibilityHint(String(localized: "Opens your Apple ID subscriptions in the App Store"))
            }

            Button {
                Task { await restorePurchases() }
            } label: {
                if isRestoring {
                    HStack {
                        Label(String(localized: "Restoring..."), systemImage: "arrow.clockwise")
                        Spacer()
                        ProgressView()
                    }
                } else {
                    Label(String(localized: "Restore Purchases"), systemImage: "arrow.clockwise")
                }
            }
            .disabled(isRestoring || !subscriptionService.isStoreAvailable)

            if !subscriptionService.isStoreAvailable {
                Text(SubscriptionService.storeUnavailableMessage)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    // MARK: - Actions

    private var actionsSection: some View {
        Section(String(localized: "Help")) {
            Link(destination: URL(string: "https://lociate.app/support")!) {
                Label(String(localized: "Subscription Support"), systemImage: "questionmark.circle")
            }
        }
    }

    // MARK: - Helpers

    private var tierDescription: String {
        switch subscriptionService.currentTier {
        case .free:
            String(localized: "Up to \(AppConstants.maxFreeLocis.formatted()) notes, all of them on this iPhone.")
        case .premium:
            String(localized: "Unlimited notes, sync, search, the widget, and categories picked for you.")
        case .family:
            String(localized: "Everything in Premium, shared with up to 6 people.")
        }
    }

    private func restorePurchases() async {
        isRestoring = true
        defer { isRestoring = false }
        do {
            let tier = try await subscriptionService.restorePurchases()
            restoreMessage = tier == .free
                ? SubscriptionService.nothingToRestoreMessage
                : String(localized: "Your purchases are restored.")
        } catch {
            restoreMessage = error.localizedDescription
        }
    }
}
