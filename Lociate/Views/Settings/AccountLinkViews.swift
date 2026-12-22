import SwiftUI

/// Tells the user to look for an email from Lociate, and sends it again on request.
///
/// It reads the same whether or not the address has an account (US-150).
struct CheckYourEmailView: View {
    let email: String
    let purpose: AccountLink.Purpose
    let onDone: () -> Void

    @Environment(AuthService.self) private var authService
    @State private var status: String?

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.lg) {
                AccountMessage(
                    systemImage: "envelope",
                    title: String(localized: "Check Your Email"),
                    text: explanation
                )

                if let status {
                    Text(status)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                }

                Button {
                    Task { await sendAgain() }
                } label: {
                    if authService.isLoading {
                        ProgressView()
                            .frame(minHeight: 44)
                    } else {
                        Text(String(localized: "Send It Again"))
                            .frame(minHeight: 44)
                    }
                }
                .disabled(authService.isLoading)
            }
            .padding(Theme.Spacing.lg)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Done"), action: onDone)
            }
        }
    }

    private var explanation: String {
        switch purpose {
        case .confirmEmail:
            // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
            // swiftlint:disable:next line_length
            String(localized: "We sent a link to \(email). Open it on this iPhone to finish. If you already have an account with this address, sign in or reset your password instead.")
        case .resetPassword:
            String(localized: "If \(email) has an account, we sent it a link. Open it on this iPhone to choose a new password.")
        }
    }

    private func sendAgain() async {
        status = nil
        do {
            switch purpose {
            case .confirmEmail:
                try await authService.resendConfirmation(email: email)
            case .resetPassword:
                try await authService.resetPassword(email: email)
            }
            status = String(localized: "Sent. Only the newest link works.")
        } catch {
            status = authService.errorMessage
        }
        if let status {
            AccessibilityNotification.Announcement(status).post()
        }
    }
}

/// What the user sees after opening a link from an account email.
struct AccountLinkView: View {
    let outcome: AccountLinkOutcome

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            switch outcome {
            case .newPassword:
                NewPasswordView()
            case .confirmed:
                message(
                    systemImage: "checkmark.circle",
                    title: String(localized: "Email Confirmed"),
                    text: String(localized: "You're signed in.")
                )
            case .failed(let reason):
                message(
                    systemImage: "exclamationmark.triangle",
                    title: String(localized: "This Link Didn't Work"),
                    text: reason
                )
            }
        }
    }

    private func message(systemImage: String, title: String, text: String) -> some View {
        ScrollView {
            AccountMessage(systemImage: systemImage, title: title, text: text)
                .padding(Theme.Spacing.lg)
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Done")) { dismiss() }
            }
        }
        .makesWayForLinks()
    }
}

/// Opened by the link in a password email, which has just signed the user in.
private struct NewPasswordView: View {
    @Environment(AuthService.self) private var authService
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirmation = ""
    @State private var isChanged = false
    @State private var errorMessage: String?

    private var canSubmit: Bool {
        PasswordValidator.validate(password).requirements.meetsMinimum
            && password == confirmation
            && !authService.isLoading
    }

    var body: some View {
        Form {
            Section {
                SecureField(String(localized: "New Password"), text: $password)
                    .textContentType(.newPassword)
                SecureField(String(localized: "Confirm Password"), text: $confirmation)
                    .textContentType(.newPassword)
                    .submitLabel(.done)
                    .onSubmit(submit)
            } footer: {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    if !password.isEmpty {
                        PasswordStrengthView(password: password)
                    }
                    if !confirmation.isEmpty && password != confirmation {
                        Text(String(localized: "Passwords do not match"))
                            .foregroundStyle(Theme.error)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(Theme.error)
                    }
                }
            }
        }
        .navigationTitle(String(localized: "Choose a New Password"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                // The old password keeps working, and the user stays signed in.
                Button(String(localized: "Not Now")) { dismiss() }
                    .disabled(authService.isLoading)
            }
            ToolbarItem(placement: .confirmationAction) {
                if authService.isLoading {
                    ProgressView()
                } else {
                    Button(String(localized: "Save"), action: submit)
                        .disabled(!canSubmit)
                }
            }
        }
        .alert(String(localized: "Password Changed"), isPresented: $isChanged) {
            Button(String(localized: "OK")) { dismiss() }
        } message: {
            Text(String(localized: "Use it the next time you sign in."))
        }
        .makesWayForLinks(hasUnsavedWork: !password.isEmpty)
    }

    private func submit() {
        guard canSubmit else { return }
        errorMessage = nil
        Task {
            do {
                try await authService.setPassword(password)
                isChanged = true
            } catch {
                errorMessage = authService.errorMessage ?? error.localizedDescription
            }
        }
    }
}

private struct AccountMessage: View {
    let systemImage: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(Theme.primary)
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Spacing.lg)
    }
}
