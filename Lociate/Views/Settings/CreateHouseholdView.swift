import SwiftUI

struct CreateHouseholdView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthService.self) private var authService
    @Environment(SubscriptionService.self) private var subscriptionService

    @Bindable var viewModel: HouseholdViewModel

    @State private var showSignIn = false
    @State private var showPaywall = false
    @State private var familyName = ""
    @State private var hasCreated = false

    var body: some View {
        NavigationStack {
            Group {
                if hasCreated {
                    inviteCodeView
                } else {
                    createFormView
                }
            }
            .navigationTitle(hasCreated
                ? String(localized: "Invite Family")
                : String(localized: "Create Family"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !hasCreated {
                        Button(String(localized: "Cancel")) {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if hasCreated {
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
            .sheet(isPresented: $showPaywall) {
                PaywallView(subscriptionService: subscriptionService, blockedFeature: .familySharing)
            }
        }
        .makesWayForLinks()
    }

    // MARK: - Create Form

    private var createFormView: some View {
        PaperForm {
            if !authService.isAuthenticated {
                Section {
                    Text(String(localized: "You need an account to create a family."))
                    Button(String(localized: "Sign In")) { showSignIn = true }
                        .rowAction()
                }
            } else if !subscriptionService.currentTier.limits.hasFamilySharing {
                Section {
                    Text(String(localized: "Creating a family is part of the Family plan. Joining one is free."))
                    Button(String(localized: "See Plans")) { showPaywall = true }
                        .rowAction()
                }
            }

            Section {
                TextField(String(localized: "Family Name"), text: $familyName)
                    .textContentType(.organizationName)
                    .submitLabel(.done)
                    .onSubmit(createHousehold)
            } header: {
                Text(String(localized: "Give your family group a name"))
            } footer: {
                Text(String(localized: "You can invite up to 5 other family members to share voice notes at your favorite places."))
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .pinnedActions {
            Button {
                createHousehold()
            } label: {
                BusyLabel(title: String(localized: "Create Family"), isBusy: viewModel.isLoading)
            }
            .buttonStyle(.primary)
            .disabled(!canCreate)
        }
    }

    private var canCreate: Bool {
        authService.isAuthenticated
            && subscriptionService.currentTier.limits.hasFamilySharing
            && !familyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !viewModel.isLoading
    }

    // MARK: - Invite Code View

    private var inviteCodeView: some View {
        ScrollView {
            VStack(spacing: Space.md) {
                ScreenHeader(
                    systemImage: "person.2.fill",
                    title: String(localized: "Family Created!"),
                    text: String(localized: "Share this code with your family members so they can join.")
                )

                InviteCodeText(code: viewModel.inviteCode)
                    .font(.largeTitle.monospaced().weight(.bold))
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Space.sm)
                    .card()

                Text(String(localized: "Code expires in 48 hours"))
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(Space.lg)
        }
        .onPaper()
        .pinnedActions {
            ShareLink(
                item: shareText,
                subject: Text(String(localized: "Join my family on Lociate")),
                message: Text(shareText)
            ) {
                Label(String(localized: "Share Invite Code"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.primary)
            .disabled(viewModel.inviteCode == nil)

            Button(String(localized: "Regenerate Code")) {
                regenerateCode()
            }
            .buttonStyle(.secondary)
            .disabled(viewModel.isLoading)
        }
    }

    // MARK: - Actions

    private func createHousehold() {
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canCreate else { return }

        Task {
            do {
                try await viewModel.createHousehold(name: trimmed)
                // The family exists from here on, with or without a code. The next screen
                // can ask for another.
                try? await viewModel.generateInviteCode()
                await MainActor.run {
                    hasCreated = true
                    let generator = UINotificationFeedbackGenerator()
                    generator.notificationOccurred(.success)
                }
            } catch {
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.error)
            }
        }
    }

    private func regenerateCode() {
        Task {
            do {
                try await viewModel.generateInviteCode()
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.success)
            } catch {
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.error)
            }
        }
    }

    // MARK: - Computed Properties

    private var shareText: String {
        let code = viewModel.inviteCode ?? ""
        return String(localized: "Join my family on Lociate! Use invite code: \(code)")
    }
}

/// An invite code, or dashes while there is none. VoiceOver spells it.
struct InviteCodeText: View {
    let code: String?

    var body: some View {
        Text(code ?? String(repeating: "-", count: AppConstants.inviteCodeLength))
            .kerning(4)
            .lineLimit(1)
            .foregroundStyle(Palette.ink)
            .speechSpellsOutCharacters()
            .textSelection(.enabled)
    }
}
