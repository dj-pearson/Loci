import StoreKit
import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Environment(AuthService.self) private var authService
    @Environment(SubscriptionService.self) private var subscriptionService
    @Environment(NotificationService.self) private var notificationService

    @Bindable var viewModel: SettingsViewModel
    var householdViewModel: HouseholdViewModel
    var biometricService: BiometricLockService

    @State private var clearCacheMessage: String?
    @State private var showClearCacheConfirmation = false
    @State private var showCreateHousehold = false
    @State private var showJoinHousehold = false
    @State private var showSignIn = false

    /// Read from the services, never copied: they are the only record of who is signed in.
    private var account: AccountSummary {
        AccountSummary(auth: authService, tier: subscriptionService.currentTier)
    }

    var body: some View {
        PaperForm {
            accountSection
            familySection
            SyncSection()
            alertsSection
            LocationAccessSection()
            PrivacySection(biometricService: biometricService)
            dataSection
            aboutSection
        }
        .navigationTitle(String(localized: "Settings"))
        .sheet(isPresented: $showSignIn) {
            SignInView()
        }
    }

    // MARK: - Account Section

    private var accountSection: some View {
        Section {
            if account.isSignedIn {
                NavigationLink {
                    AccountView()
                } label: {
                    IdentityRow(
                        title: account.displayName,
                        subtitle: account.email ?? String(localized: "Signed in"),
                        icon: .letter(account.initial)
                    )
                }
                .accessibilityHint(String(localized: "Opens account settings"))
            } else {
                Button {
                    showSignIn = true
                } label: {
                    IdentityRow(
                        title: String(localized: "Sign In"),
                        subtitle: authService.sessionNotice
                            ?? String(localized: "To sync your notes and share them with family."),
                        icon: .symbol("person.fill")
                    )
                }
            }

            // Buying and restoring go through the App Store and need no account.
            NavigationLink {
                ManageSubscriptionView()
            } label: {
                LabeledContent {
                    Text(account.tier.displayName)
                } label: {
                    Label(String(localized: "Plan"), systemImage: account.tier.systemImageName)
                }
            }
        }
    }

    // MARK: - Alerts Section

    private var alertsSection: some View {
        Section {
            NavigationLink {
                NotificationPreferencesView(viewModel: viewModel)
            } label: {
                LabeledContent {
                    Text(alertStatus)
                } label: {
                    Label(String(localized: "Alerts"), systemImage: "bell")
                }
            }
        }
    }

    private var alertStatus: String {
        viewModel.notificationsEnabled && notificationService.authorizationStatus != .denied
            ? String(localized: "On")
            : String(localized: "Off")
    }

    // MARK: - Data Section

    @State private var showDeleteArchivedConfirmation = false
    @State private var deletedArchivedCount = 0
    @State private var showDeletedArchivedAlert = false

    private var dataSection: some View {
        Section(String(localized: "Data")) {
            if viewModel.isStorageLow {
                Notice(
                    systemImage: "externaldrive.badge.exclamationmark",
                    text: String(localized: "Device storage is running low. Consider deleting archived audio to free space.")
                )
                .listRowInsets(EdgeInsets())
            }

            LabeledContent {
                Text(viewModel.storageUsed.formatted(.byteCount(style: .file)))
            } label: {
                Label(String(localized: "Storage Used"), systemImage: "internaldrive")
            }

            NavigationLink(value: AppRoute.archivedNotes) {
                Label(String(localized: "Archived Notes"), systemImage: "archivebox")
            }

            Button {
                showClearCacheConfirmation = true
            } label: {
                Label(String(localized: "Clear Cache"), systemImage: "trash")
            }
            .confirmationDialog(
                String(localized: "Clear Cache"),
                isPresented: $showClearCacheConfirmation,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Clear Cache")) {
                    clearCacheMessage = viewModel.clearCacheMessage(modelContext: modelContext)
                }
            } message: {
                Text(String(localized: "This deletes recordings that no longer belong to a note. Your notes are not touched."))
            }
            .clearCacheAlert(message: $clearCacheMessage)

            Button(role: .destructive) {
                showDeleteArchivedConfirmation = true
            } label: {
                Label(String(localized: "Delete Archived Audio"), systemImage: "waveform.slash")
                    .rowAction(Palette.signal)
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
                Text(String(localized: "This removes the recordings of all archived notes from this iPhone. Synced ones can be downloaded again, the others are gone for good. The text stays."))
            }
            .alert(
                String(localized: "Archived Audio Deleted"),
                isPresented: $showDeletedArchivedAlert
            ) {
                Button(String(localized: "OK")) {}
            } message: {
                Text(String(localized: "deleted_recordings_count", count: deletedArchivedCount))
            }
        }
    }

    // MARK: - Family Section

    private var familySection: some View {
        Section(String(localized: "Family")) {
            if IntegrityCheckService.shared.shouldBlockSensitiveOperations {
                // US-184: Household creation/join is disabled on compromised
                // devices — invite codes and member lists are sensitive.
                Notice(
                    systemImage: "exclamationmark.shield.fill",
                    text: String(localized: "Family sharing disabled on this device.")
                )
                .listRowInsets(EdgeInsets())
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
                NavigationLink {
                    HouseholdMembersView(viewModel: householdViewModel)
                } label: {
                    LabeledContent {
                        Text(String(localized: "household_member_count", count: householdViewModel.memberCount))
                    } label: {
                        Label(String(localized: "Members"), systemImage: "person.2")
                    }
                }
            }
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        Section {
            Link(destination: URL(string: "https://lociate.app/privacy")!) {
                Label(String(localized: "Privacy Policy"), systemImage: "hand.raised")
            }

            Link(destination: URL(string: "https://lociate.app/terms")!) {
                Label(String(localized: "Terms of Service"), systemImage: "doc.text")
            }

            Link(destination: URL(string: "https://lociate.app/support")!) {
                Label(String(localized: "Support & Feedback"), systemImage: "envelope")
            }

            Button {
                requestReview()
            } label: {
                Label(String(localized: "Rate on App Store"), systemImage: "star")
            }

            NavigationLink {
                AcknowledgementsView()
            } label: {
                Label(String(localized: "Open Source Licenses"), systemImage: "text.book.closed")
            }

            LabeledContent {
                Text(appVersion)
            } label: {
                Label(String(localized: "Version"), systemImage: "info.circle")
            }
        } header: {
            Text(String(localized: "About"))
        } footer: {
            Text(String(localized: "Made by Pearson Media LLC"))
                .foregroundStyle(Palette.inkSecondary)
        }
    }

    // MARK: - Helpers

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
