import SwiftUI

struct JoinHouseholdView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthService.self) private var authService

    @Bindable var viewModel: HouseholdViewModel

    @State private var showSignIn = false
    @State private var inviteCode: String
    @State private var hasJoined = false

    /// - Parameter code: From an invite link, or empty when the user types it.
    init(viewModel: HouseholdViewModel, code: String = "") {
        self.viewModel = viewModel
        _inviteCode = State(initialValue: code)
    }

    var body: some View {
        NavigationStack {
            Group {
                if hasJoined {
                    successView
                } else {
                    codeEntryView
                }
            }
            .navigationTitle(hasJoined
                ? String(localized: "Welcome!")
                : String(localized: "Join Family"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !hasJoined {
                        Button(String(localized: "Cancel")) {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if hasJoined {
                        Button(String(localized: "Done")) {
                            dismiss()
                        }
                    }
                }
            }
            .alert(
                String(localized: "Error"),
                isPresented: .init(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.clearError() } }
                ),
                presenting: viewModel.errorMessage
            ) { _ in
                if !authService.isAuthenticated {
                    Button(String(localized: "Sign In")) { showSignIn = true }
                }
                Button(String(localized: "OK"), role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .sheet(isPresented: $showSignIn) {
                SignInView()
            }
        }
        .makesWayForLinks()
    }

    // MARK: - Code Entry

    private var codeEntryView: some View {
        PaperForm {
            if !authService.isAuthenticated {
                Section {
                    Text(String(localized: "You need an account to join a family."))
                    Button(String(localized: "Sign In")) { showSignIn = true }
                        .rowAction()
                }
            }

            Section {
                TextField(String(localized: "Invite Code"), text: $inviteCode)
                    .font(.title2.monospaced().weight(.bold))
                    .multilineTextAlignment(.center)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .onChange(of: inviteCode) { _, newValue in
                        // Filter to alphanumeric only and limit to 6 characters
                        let filtered = String(newValue.unicodeScalars.filter {
                            CharacterSet.alphanumerics.contains($0)
                        }).uppercased()
                        if filtered.count <= AppConstants.inviteCodeLength {
                            inviteCode = filtered
                        } else {
                            inviteCode = String(filtered.prefix(AppConstants.inviteCodeLength))
                        }
                    }
                    .submitLabel(.join)
                    .onSubmit(joinHousehold)
            } header: {
                Text(String(localized: "Enter the 6-character code from your family member"))
            } footer: {
                Text(String(localized: "Invite codes are case-insensitive and expire after 48 hours."))
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .pinnedActions {
            Button {
                joinHousehold()
            } label: {
                BusyLabel(title: String(localized: "Join Family"), isBusy: viewModel.isLoading)
            }
            .buttonStyle(.primary)
            .disabled(inviteCode.count != AppConstants.inviteCodeLength || viewModel.isLoading || !authService.isAuthenticated)
        }
    }

    // MARK: - Success View

    private var successView: some View {
        ScrollView {
            ScreenHeader(
                systemImage: "person.2.fill",
                title: viewModel.currentHousehold.map { String(localized: "You're in \($0.name)") }
                    ?? String(localized: "You're In!"),
                text: String(localized: "household_member_count", count: viewModel.memberCount)
            )
            .padding(Space.lg)
        }
        .onPaper()
    }

    // MARK: - Actions

    private func joinHousehold() {
        let code = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == AppConstants.inviteCodeLength else { return }

        Task {
            do {
                try await viewModel.joinHousehold(code: code)
                await MainActor.run {
                    hasJoined = true
                    let generator = UINotificationFeedbackGenerator()
                    generator.notificationOccurred(.success)
                }
            } catch {
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.error)
            }
        }
    }
}
