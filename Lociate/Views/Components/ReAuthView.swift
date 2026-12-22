import AuthenticationServices
import SwiftUI

/// Asks the user to sign in again before their account is deleted (US-145).
///
/// Face ID is not offered. It proves who is holding the phone, but the server only
/// accepts a fresh password or Apple sign-in.
struct ReAuthView: View {
    @Environment(AuthService.self) private var authService
    @Environment(\.dismiss) private var dismiss

    /// Runs after a sign-in. Gets Apple's authorization code if Apple was used, which
    /// the server needs to revoke the app's access.
    let onSignedIn: (String?) -> Void

    @State private var password = ""
    @State private var nonce: String?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.lg) {
                    Image(systemName: "lock.shield.fill")
                        .font(.largeTitle)
                        .imageScale(.large)
                        .foregroundStyle(Theme.primary)
                        .accessibilityHidden(true)

                    Text(String(localized: "Sign in again to delete your account. This makes sure that it's you."))
                        .font(Theme.Typography.body)
                        .multilineTextAlignment(.center)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.error)
                            .multilineTextAlignment(.center)
                    }

                    if authService.canReauthenticateWithApple {
                        appleButton
                    }
                    if authService.canReauthenticateWithPassword {
                        passwordForm
                    }
                }
                .padding(Theme.Spacing.lg)
            }
            .navigationTitle(String(localized: "Confirm Your Identity"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
            }
            .disabled(authService.isLoading)
        }
        .makesWayForLinks()
    }

    private var appleButton: some View {
        SignInWithAppleButton(.continue) { request in
            let nonce = AppleNonce.make()
            self.nonce = nonce
            request.nonce = AppleNonce.hash(nonce)
        } onCompletion: { result in
            finishAppleSignIn(result)
        }
        .signInWithAppleButtonStyle(.black)
        .frame(height: 50)
        .clipShape(RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
    }

    private var passwordForm: some View {
        VStack(spacing: Theme.Spacing.md) {
            SecureField(String(localized: "Password"), text: $password)
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
                .submitLabel(.go)
                .onSubmit(verifyPassword)

            Button(action: verifyPassword) {
                Group {
                    if authService.isLoading {
                        ProgressView()
                    } else {
                        Text(String(localized: "Continue"))
                            .font(Theme.Typography.headline)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.primary)
            .disabled(password.isEmpty)
        }
    }

    private func verifyPassword() {
        guard !password.isEmpty else { return }
        errorMessage = nil
        Task {
            do {
                try await authService.reauthenticate(password: password)
                finish(authorizationCode: nil)
            } catch {
                errorMessage = authService.errorMessage ?? error.localizedDescription
            }
        }
    }

    private func finishAppleSignIn(_ result: Result<ASAuthorization, any Error>) {
        let nonce = nonce
        self.nonce = nil
        errorMessage = nil
        switch result {
        case .failure(let error):
            // Closing Apple's sheet is not an error.
            guard (error as? ASAuthorizationError)?.code != .canceled else { return }
            errorMessage = AuthError.invalidCredential.localizedDescription
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return }
            Task {
                do {
                    let code = try await authService.reauthenticate(credential: credential, rawNonce: nonce)
                    finish(authorizationCode: code)
                } catch {
                    errorMessage = authService.errorMessage ?? error.localizedDescription
                }
            }
        }
    }

    private func finish(authorizationCode: String?) {
        dismiss()
        onSignedIn(authorizationCode)
    }
}
