import SwiftUI

/// The signed-in user: name, email, password, and the ways out (US-179).
struct AccountView: View {
    @Environment(AuthService.self) private var authService
    @Environment(SubscriptionService.self) private var subscriptionService
    @Environment(\.dismiss) private var dismiss

    @State private var isEditingName = false
    @State private var draftDisplayName: String = ""
    @State private var showSignOutConfirmation = false
    @State private var showSignOutEverywhereConfirmation = false
    @State private var errorMessage: String?

    @FocusState private var nameFieldFocused: Bool

    var body: some View {
        PaperForm {
            profileSection
            securitySection
            dangerSection
        }
        .navigationTitle(String(localized: "Account"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            String(localized: "Account"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// Read from the services on every render, never copied.
    private var account: AccountSummary {
        AccountSummary(auth: authService, tier: subscriptionService.currentTier)
    }

    // MARK: - Profile Section

    private var profileSection: some View {
        Section {
            IdentityRow(
                title: account.displayName,
                subtitle: account.email ?? String(localized: "Signed in"),
                icon: .letter(account.initial)
            )

            if isEditingName {
                VStack(alignment: .leading, spacing: Space.xs) {
                    TextField(String(localized: "Display name"), text: $draftDisplayName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($nameFieldFocused)
                        .submitLabel(.done)
                        .onSubmit { commitDisplayName() }

                    HStack(spacing: Space.lg) {
                        Button(String(localized: "Save")) { commitDisplayName() }
                            .fontWeight(.semibold)
                            .disabled(draftDisplayName.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button(String(localized: "Cancel"), role: .cancel) {
                            isEditingName = false
                            nameFieldFocused = false
                        }
                    }
                    .buttonStyle(.borderless)
                    .rowAction()
                    .frame(minHeight: TapTarget.minimum)
                }
            } else {
                Button {
                    beginEditingName()
                } label: {
                    Label(String(localized: "Edit Display Name"), systemImage: "pencil")
                }
                .disabled(authService.currentUser == nil)
            }
        }
    }

    // MARK: - Security Section

    private var securitySection: some View {
        Section(String(localized: "Security")) {
            Button {
                Task { await requestPasswordReset() }
            } label: {
                Label(String(localized: "Send Password Reset Email"), systemImage: "key")
            }
            .disabled(account.email == nil)
        }
    }

    // MARK: - Danger Section

    private var dangerSection: some View {
        Section {
            Button(role: .destructive) {
                showSignOutConfirmation = true
            } label: {
                Label(String(localized: "Sign Out"), systemImage: "rectangle.portrait.and.arrow.right")
                    .rowAction(Palette.signal)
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
                Text(String(localized: "Your notes stay on this iPhone, but sync stops here. Your other devices stay signed in."))
            }

            Button(role: .destructive) {
                showSignOutEverywhereConfirmation = true
            } label: {
                Label(String(localized: "Sign Out on All Devices"), systemImage: "iphone.slash")
                    .rowAction(Palette.signal)
            }
            .confirmationDialog(
                String(localized: "Sign Out on All Devices"),
                isPresented: $showSignOutEverywhereConfirmation,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Sign Out on All Devices"), role: .destructive) {
                    Task { await signOut(everywhere: true) }
                }
            } message: {
                Text(String(localized: "Use this if you lost a device. The others can take up to an hour to sign out. Notes stay on each device."))
            }

            DeleteAccountButton { dismiss() }
        }
    }

    // MARK: - Helpers

    private func beginEditingName() {
        draftDisplayName = authService.currentUser?.displayName ?? ""
        isEditingName = true
        nameFieldFocused = true
    }

    private func commitDisplayName() {
        isEditingName = false
        nameFieldFocused = false
        let name = draftDisplayName
        Task {
            do {
                try await authService.setDisplayName(name)
                HapticManager.saveSuccess()
            } catch {
                errorMessage = String(localized: "Your name could not be saved. Please try again.")
            }
        }
    }

    private func requestPasswordReset() async {
        guard let email = account.email else { return }
        do {
            try await authService.resetPassword(email: email)
            HapticManager.saveSuccess()
            errorMessage = String(localized: "We sent you a link. Open it on this iPhone to choose a new password.")
        } catch {
            errorMessage = authService.errorMessage
        }
    }

    private func signOut(everywhere: Bool = false) async {
        do {
            if everywhere {
                try await authService.signOutEverywhere()
            } else {
                try await authService.signOut()
            }
            dismiss()
        } catch {
            errorMessage = String(localized: "Could not sign out. Please try again.")
        }
    }
}
