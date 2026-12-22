import Foundation
import SwiftData
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthService.self) private var authService
    @Environment(SubscriptionService.self) private var subscriptionService

    @Bindable var viewModel: SettingsViewModel
    var householdViewModel: HouseholdViewModel
    var biometricService: BiometricLockService

    @State private var showSignOutConfirmation = false
    @State private var showSignOutFailure = false
    @State private var clearCacheMessage: String?
    @State private var showCreateHousehold = false
    @State private var showJoinHousehold = false
    @State private var showSignIn = false

    /// Read from the services, never copied: they are the only record of who is signed in.
    private var account: AccountSummary {
        AccountSummary(auth: authService, tier: subscriptionService.currentTier)
    }

    var body: some View {
        Form {
            accountHeaderCard
            accountSection
            SyncSection()
            PrivacySection(isSignedIn: account.isSignedIn, biometricService: biometricService)
            notificationsSection
            LocationAccessSection()
            dataSection
            familySection
            aboutSection
        }
        .navigationTitle(String(localized: "Settings"))
        .sheet(isPresented: $showSignIn) {
            SignInView()
        }
    }

    // MARK: - Account Header Card (US-173)

    /// Premium account header shown at the top of Settings. Gradient
    /// avatar tile, display name, tier badge, and an upgrade CTA for
    /// free-tier users.
    ///
    /// US-179: The entire card is now a NavigationLink into AccountView so
    /// tapping it feels natural and opens the full account hub.
    private var accountHeaderCard: some View {
        Section {
            NavigationLink {
                AccountView()
            } label: {
                HStack(spacing: DesignSystem.Space.md) {
                    // Gradient avatar tile with initial.
                    ZStack {
                        RoundedRectangle(cornerRadius: DesignSystem.Radius.md, style: .continuous)
                            .fill(DesignSystem.Gradients.primary)
                            .frame(width: 56, height: 56)
                            .elevation(.level2)
                        Text(account.initial)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.displayName)
                            .font(.headline)
                            .foregroundStyle(Theme.textPrimary)

                        // Tier badge with gradient background.
                        HStack(spacing: 4) {
                            Image(systemName: tierBadgeIcon)
                                .font(.caption2.weight(.bold))
                            Text(account.tier.displayName)
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(tierBadgeGradient, in: Capsule())
                    }

                    Spacer()
                }
                .padding(.vertical, DesignSystem.Space.xxs)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(String(localized: "\(account.displayName), \(account.tier.displayName) tier"))
                .accessibilityHint(String(localized: "Opens account settings"))
            }
            .disabled(!account.isSignedIn)
        }
    }

    private var tierBadgeIcon: String {
        switch account.tier {
        case .free: "sparkles"
        case .premium: "crown.fill"
        case .family: "person.3.fill"
        }
    }

    private var tierBadgeGradient: LinearGradient {
        switch account.tier {
        case .free: DesignSystem.Gradients.primary
        case .premium: DesignSystem.Gradients.premium
        case .family: DesignSystem.Gradients.family
        }
    }

    // MARK: - Account Section

    private var accountSection: some View {
        Section(String(localized: "Account")) {
            if account.isSignedIn {
                HStack {
                    Label(account.displayName, systemImage: "person.circle")
                    Spacer()
                    Text(account.tier.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                manageSubscriptionLink

                Button(role: .destructive) {
                    showSignOutConfirmation = true
                } label: {
                    Label(String(localized: "Sign Out"), systemImage: "rectangle.portrait.and.arrow.right")
                }
                .confirmationDialog(
                    String(localized: "Sign Out"),
                    isPresented: $showSignOutConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(String(localized: "Sign Out"), role: .destructive) {
                        Task { await signOut() }
                    }
                } message: {
                    Text(String(localized: "Your local data will be kept, but cloud sync will stop."))
                }
            } else {
                if let notice = authService.sessionNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // US-176: Real Sign In destination (was a Text placeholder).
                Button {
                    showSignIn = true
                } label: {
                    Label(String(localized: "Sign In"), systemImage: "person.badge.plus")
                }

                // Buying and restoring go through the App Store and need no account.
                manageSubscriptionLink
            }
        }
        .alert(String(localized: "Error"), isPresented: $showSignOutFailure) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(String(localized: "Could not sign out. Please try again."))
        }
    }

    private var manageSubscriptionLink: some View {
        NavigationLink {
            ManageSubscriptionView()
        } label: {
            Label(String(localized: "Manage Subscription"), systemImage: "creditcard")
        }
    }

    private func signOut() async {
        do {
            try await authService.signOut()
        } catch {
            showSignOutFailure = true
        }
    }

    // MARK: - Notifications Section

    @Environment(NotificationService.self) private var notificationService

    private var notificationsSection: some View {
        Section(String(localized: "Notifications")) {
            if notificationService.authorizationStatus == .denied {
                notificationDeniedBanner
            }

            Toggle(isOn: Binding(
                get: { viewModel.notificationsEnabled },
                set: { viewModel.notificationsEnabled = $0 }
            )) {
                Label(String(localized: "Proximity Alerts"), systemImage: "bell")
            }
            .disabled(notificationService.authorizationStatus == .denied)

            if viewModel.notificationsEnabled && notificationService.authorizationStatus != .denied {
                Toggle(isOn: $viewModel.quietHoursEnabled) {
                    Label(String(localized: "Quiet Hours"), systemImage: "moon")
                }
            }

            if viewModel.notificationsEnabled && viewModel.quietHoursEnabled
                && notificationService.authorizationStatus != .denied {
                DatePicker(
                    String(localized: "Quiet Hours Start"),
                    selection: Binding(
                        get: { viewModel.quietHoursStart },
                        set: { viewModel.quietHoursStart = $0 }
                    ),
                    displayedComponents: .hourAndMinute
                )

                DatePicker(
                    String(localized: "Quiet Hours End"),
                    selection: Binding(
                        get: { viewModel.quietHoursEnd },
                        set: { viewModel.quietHoursEnd = $0 }
                    ),
                    displayedComponents: .hourAndMinute
                )

                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: notificationService.isQuietHoursActive ? "moon.fill" : "moon")
                        .foregroundStyle(notificationService.isQuietHoursActive ? Theme.warning : Theme.textSecondary)
                        .font(.caption)
                    Text(notificationService.isQuietHoursActive
                         ? String(localized: "Quiet hours are active")
                         : String(localized: "Quiet hours are inactive"))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }

                Text(String(localized: "If you pass a note during quiet hours, the alert arrives when they end."))
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
            }

            if case .signedIn(let authId) = authService.accountState {
                Toggle(isOn: Binding(
                    get: { ProfileService.shared.isDigestEnabled },
                    set: { isEnabled in
                        Task { await ProfileService.shared.setDigestEnabled(isEnabled, authId: authId) }
                    }
                )) {
                    Label(String(localized: "Weekly Summary"), systemImage: "calendar")
                }
                .disabled(notificationService.authorizationStatus == .denied)
            }
        }
    }

    private var notificationDeniedBanner: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Label {
                Text(String(localized: "Notifications Disabled"))
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(Theme.warning)
            }

            // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
            // swiftlint:disable:next line_length
            Text(String(localized: "Lociate uses notifications to alert you when you return to a saved location. Enable notifications to receive proximity alerts."))
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text(String(localized: "Open Settings"))
                    .font(.caption.weight(.medium))
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    // MARK: - Data Section

    @State private var showDeleteArchivedConfirmation = false
    @State private var deletedArchivedCount = 0
    @State private var showDeletedArchivedAlert = false

    private var dataSection: some View {
        Section(String(localized: "Data")) {
            if viewModel.isStorageLow {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                    Text(String(localized: "Device storage is running low. Consider deleting archived audio to free space."))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.vertical, Theme.Spacing.xs)
            }

            HStack {
                Label(String(localized: "Storage Used"), systemImage: "internaldrive")
                Spacer()
                Text(formattedStorageSize(viewModel.storageUsed))
                    .foregroundStyle(.secondary)
            }

            Button {
                clearCacheMessage = viewModel.clearCacheMessage(modelContext: modelContext)
            } label: {
                Label(String(localized: "Clear Cache"), systemImage: "trash")
            }
            .clearCacheAlert(message: $clearCacheMessage)

            NavigationLink(value: AppRoute.archivedNotes) {
                Label(String(localized: "Archived Notes"), systemImage: "archivebox")
            }

            Button(role: .destructive) {
                showDeleteArchivedConfirmation = true
            } label: {
                Label(String(localized: "Delete Archived Audio"), systemImage: "archivebox.fill")
            }
            .confirmationDialog(
                String(localized: "Delete Archived Audio"),
                isPresented: $showDeleteArchivedConfirmation,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Delete All Archived Audio"), role: .destructive) {
                    deletedArchivedCount = viewModel.deleteArchivedAudio(modelContext: modelContext)
                    showDeletedArchivedAlert = true
                }
            } message: {
                Text(String(localized: "This will permanently delete audio files for all archived loci. The text transcriptions will be preserved."))
            }
            .alert(
                String(localized: "Archived Audio Deleted"),
                isPresented: $showDeletedArchivedAlert
            ) {
                Button(String(localized: "OK")) {}
            } message: {
                Text(String(localized: "\(deletedArchivedCount) audio file(s) deleted."))
            }
        }
    }

    // MARK: - Family Section

    private var familySection: some View {
        Section(String(localized: "Family")) {
            if IntegrityCheckService.shared.shouldBlockSensitiveOperations {
                // US-184: Household creation/join is disabled on compromised
                // devices — invite codes and member lists are sensitive.
                Label(
                    String(localized: "Family sharing disabled on this device."),
                    systemImage: "exclamationmark.shield"
                )
                .font(.caption)
                .foregroundStyle(Theme.warning)
            } else if !householdViewModel.hasHousehold {
                Button {
                    showCreateHousehold = true
                } label: {
                    Label(String(localized: "Create Family"), systemImage: "person.2.badge.plus")
                }
                .sheet(isPresented: $showCreateHousehold) {
                    CreateHouseholdView(viewModel: householdViewModel)
                }

                Button {
                    showJoinHousehold = true
                } label: {
                    Label(String(localized: "Join Family"), systemImage: "person.badge.key")
                }
                .sheet(isPresented: $showJoinHousehold) {
                    JoinHouseholdView(viewModel: householdViewModel)
                }
            } else {
                HStack {
                    Label(String(localized: "Household"), systemImage: "house")
                    Spacer()
                    Text(String(localized: "household_member_count", count: householdViewModel.memberCount))
                        .foregroundStyle(.secondary)
                }

                NavigationLink {
                    HouseholdMembersView(viewModel: householdViewModel)
                } label: {
                    Label(String(localized: "Manage Members"), systemImage: "person.2")
                }
            }
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        Section(String(localized: "About")) {
            HStack {
                Label(String(localized: "Version"), systemImage: "info.circle")
                Spacer()
                Text(appVersion)
                    .foregroundStyle(.secondary)
            }

            Link(destination: URL(string: "https://lociate.app/privacy")!) {
                Label(String(localized: "Privacy Policy"), systemImage: "hand.raised")
            }

            Link(destination: URL(string: "https://lociate.app/terms")!) {
                Label(String(localized: "Terms of Service"), systemImage: "doc.text")
            }

            Link(destination: URL(string: "https://lociate.app/support")!) {
                Label(String(localized: "Support & Feedback"), systemImage: "envelope")
            }

            HStack {
                Spacer()
                Text(String(localized: "Made by Pearson Media LLC"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
        }
    }

    // MARK: - Helpers

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func formattedStorageSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

// MARK: - SubscriptionTier Display Name

private extension SubscriptionTier {
    var displayName: String {
        switch self {
        case .free: String(localized: "Free")
        case .premium: String(localized: "Premium")
        case .family: String(localized: "Family")
        }
    }
}
