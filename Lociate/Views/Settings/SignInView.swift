import AuthenticationServices
import SwiftUI

struct SignInView: View {
    @Environment(AuthService.self) private var authService
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var showSignUp = false
    @State private var showResetPassword = false
    /// Set after asking for an email, and shows where to look for it.
    @State private var sentLink: SentLink?
    @State private var showError = false
    // US-175: Raw Apple Sign In nonce (SHA256 sent on request, raw sent to Supabase)
    @State private var currentAppleNonce: String?

    @FocusState private var focusedField: SignInField?

    private enum SignInField: Hashable {
        case email, password
    }

    private struct SentLink: Identifiable {
        let email: String
        let purpose: AccountLink.Purpose
        var id: String { purpose.rawValue + email }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.md) {
                    ScreenHeader(
                        title: String(localized: "Sign in to Lociate"),
                        text: String(localized: "Sync your notes across devices and share with family.")
                    )

                    SignInWithAppleButton(.signIn) { request in
                        request.requestedScopes = [.fullName, .email]
                        // US-175: SHA256-hashed nonce on the request; raw nonce is
                        // forwarded to Supabase for replay-attack protection.
                        let nonce = AppleNonce.make()
                        currentAppleNonce = nonce
                        request.nonce = AppleNonce.hash(nonce)
                    } onCompletion: { result in
                        handleAppleSignIn(result)
                    }
                    .appleButtonLook()

                    Text(String(localized: "or"))
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)

                    fields
                    attemptNotice

                    Button {
                        submitSignIn()
                    } label: {
                        BusyLabel(title: String(localized: "Sign In"), isBusy: authService.isLoading)
                    }
                    .buttonStyle(.primary)
                    .disabled(email.isEmpty || password.isEmpty || authService.loginAttemptTracker.isLockedOut)

                    links
                }
                .disabled(authService.isLoading)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.lg)
                .padding(.bottom, Space.lg)
            }
            .onPaper()
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                        .disabled(authService.isLoading)
                }
            }
            .sheet(isPresented: $showSignUp) {
                SignUpView()
            }
            .sheet(item: $sentLink) { link in
                NavigationStack {
                    CheckYourEmailView(email: link.email, purpose: link.purpose) {
                        sentLink = nil
                    }
                }
            }
            .alert(String(localized: "Reset Password"), isPresented: $showResetPassword) {
                TextField(String(localized: "Email"), text: $email)
                Button(String(localized: "Send Reset Link")) {
                    Task { await requestReset() }
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: {
                Text(String(localized: "Enter your email to receive a password reset link."))
            }
            .alert(String(localized: "Error"), isPresented: $showError) {
                Button(String(localized: "OK")) {}
            } message: {
                Text(authService.errorMessage ?? String(localized: "An error occurred."))
            }
            .onChange(of: authService.isAuthenticated) { _, isAuth in
                if isAuth {
                    // US-147: Dismiss keyboard before dismiss animation
                    focusedField = nil
                    HapticManager.saveSuccess()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        dismiss()
                    }
                }
            }
        }
        .makesWayForLinks()
    }

    private var fields: some View {
        VStack(spacing: Space.sm) {
            TextField(String(localized: "Email"), text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focusedField, equals: .email)
                .submitLabel(.next)
                .onSubmit { focusedField = .password }
                .field()

            PasswordField(
                title: String(localized: "Password"),
                text: $password,
                contentType: .password,
                focus: $focusedField,
                field: .password
            )
            .submitLabel(.go)
            .onSubmit { submitSignIn() }
        }
    }

    /// US-143: What wrong passwords have led to.
    @ViewBuilder
    private var attemptNotice: some View {
        let tracker = authService.loginAttemptTracker
        if tracker.isLockedOut {
            Notice(
                systemImage: "lock.fill",
                title: String(localized: "Account temporarily locked"),
                text: lockoutRemainingText
            )
            .floatingCard()
        } else if tracker.failedAttemptCount > 0 {
            Notice(
                systemImage: "exclamationmark.triangle.fill",
                title: String(localized: "failed_attempt_count", count: tracker.failedAttemptCount),
                text: String(localized: "Having trouble? Try resetting your password.")
            )
            .floatingCard()
        }
    }

    private var links: some View {
        VStack(spacing: 0) {
            Button(String(localized: "Forgot Password?")) {
                showResetPassword = true
            }
            .frame(minHeight: TapTarget.minimum)

            Button(String(localized: "Create an Account")) {
                showSignUp = true
            }
            .frame(minHeight: TapTarget.minimum)
        }
        .font(.body.weight(.medium))
    }

    private func requestReset() async {
        do {
            try await authService.resetPassword(email: email)
            sentLink = SentLink(email: email, purpose: .resetPassword)
        } catch {
            HapticManager.delete()
            showError = true
        }
    }

    /// "Try again in 4:32" — hoisted out of the view body, where the doubly-qualified
    /// tracker reference made the line unreadable.
    private var lockoutRemainingText: String {
        let tracker = authService.loginAttemptTracker
        return String(localized: "Try again in \(tracker.formattedTime(tracker.remainingLockoutSeconds))")
    }

    private func handleAppleSignIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return }
            // US-175: Pair the credential with the raw nonce generated in the request
            // builder. Consume once — a fresh nonce is generated for every attempt.
            let rawNonce = currentAppleNonce
            currentAppleNonce = nil
            Task {
                do {
                    try await authService.signInWithApple(credential: credential, rawNonce: rawNonce)
                } catch {
                    HapticManager.delete()
                    showError = true
                }
            }
        case .failure(let error):
            currentAppleNonce = nil
            // Closing Apple's sheet is not an error.
            guard (error as? ASAuthorizationError)?.code != .canceled else { return }
            authService.reportValidationError(AuthError.invalidCredential.localizedDescription)
            HapticManager.delete()
            showError = true
        }
    }

    // US-147: Submit via button or keyboard return key
    private func submitSignIn() {
        guard !email.isEmpty, !password.isEmpty else { return }
        guard !authService.isLoading, !authService.loginAttemptTracker.isLockedOut else { return }
        // Dismiss keyboard before async work
        focusedField = nil
        Task { await signInWithEmail() }
    }

    private func signInWithEmail() async {
        do {
            try await authService.signIn(email: email, password: password)
        } catch AuthError.emailNotConfirmed {
            sentLink = SentLink(email: email, purpose: .confirmEmail)
        } catch {
            HapticManager.delete()
            showError = true
        }
    }
}

struct SignUpView: View {
    @Environment(AuthService.self) private var authService
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var displayName = ""
    @State private var showError = false
    /// True once the account needs only its email confirmed.
    @State private var isWaitingForConfirmation = false

    @FocusState private var focusedField: SignUpField?

    private enum SignUpField: Hashable {
        case displayName, email, password, confirmPassword
    }

    /// US-144: Password meets minimum requirements (fair or above).
    private var passwordMeetsMinimum: Bool {
        PasswordValidator.validate(password).requirements.meetsMinimum
    }

    /// US-144: Passwords match.
    private var passwordsMatch: Bool {
        !confirmPassword.isEmpty && password == confirmPassword
    }

    private var canSubmit: Bool {
        !email.isEmpty && !displayName.isEmpty && passwordMeetsMinimum && passwordsMatch && !authService.isLoading
    }

    var body: some View {
        NavigationStack {
            if isWaitingForConfirmation {
                CheckYourEmailView(email: email, purpose: .confirmEmail) { dismiss() }
            } else {
                form
            }
        }
        .onChange(of: authService.isAuthenticated) { _, isAuth in
            if isAuth {
                focusedField = nil
                HapticManager.saveSuccess()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    dismiss()
                }
            }
        }
        .makesWayForLinks(hasUnsavedWork: !password.isEmpty && !isWaitingForConfirmation)
    }

    private var form: some View {
        ScrollView {
            VStack(spacing: Space.sm) {
                ScreenHeader(
                    title: String(localized: "Create Account"),
                    text: String(localized: "Your notes stay yours. You choose what your family sees.")
                )

                // US-147: Return goes from field to field, then submits.
                TextField(String(localized: "Display Name"), text: $displayName)
                    .textContentType(.name)
                    .focused($focusedField, equals: .displayName)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .email }
                    .field()

                TextField(String(localized: "Email"), text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .password }
                    .field()

                PasswordField(
                    title: String(localized: "Password"),
                    text: $password,
                    contentType: .newPassword,
                    focus: $focusedField,
                    field: .password
                )
                .submitLabel(.next)
                .onSubmit { focusedField = .confirmPassword }

                // US-144: Password strength indicator
                if !password.isEmpty {
                    PasswordStrengthView(password: password)
                }

                PasswordField(
                    title: String(localized: "Confirm Password"),
                    text: $confirmPassword,
                    contentType: .newPassword,
                    focus: $focusedField,
                    field: .confirmPassword
                )
                .submitLabel(.go)
                .onSubmit { submitSignUp() }

                if !confirmPassword.isEmpty && !passwordsMatch {
                    Text(String(localized: "Passwords do not match"))
                        .font(.subheadline)
                        .foregroundStyle(Palette.signal)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .disabled(authService.isLoading)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.lg)
        }
        .onPaper()
        .scrollDismissesKeyboard(.interactively)
        .pinnedActions {
            Button {
                submitSignUp()
            } label: {
                BusyLabel(title: String(localized: "Create Account"), isBusy: authService.isLoading)
            }
            .buttonStyle(.primary)
            .disabled(!canSubmit)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Cancel")) { dismiss() }
                    .disabled(authService.isLoading)
            }
        }
        .alert(String(localized: "Error"), isPresented: $showError) {
            Button(String(localized: "OK")) {}
        } message: {
            Text(authService.errorMessage ?? String(localized: "An error occurred."))
        }
    }

    // US-147: Submit via button or keyboard return key
    private func submitSignUp() {
        guard canSubmit else { return }
        focusedField = nil
        Task { await signUp() }
    }

    private func signUp() async {
        // US-144: Validate password strength before submitting
        guard passwordMeetsMinimum else {
            authService.reportValidationError(AuthError.passwordTooWeak.localizedDescription)
            HapticManager.delete()
            showError = true
            return
        }
        guard passwordsMatch else {
            authService.reportValidationError(AuthError.passwordsDoNotMatch.localizedDescription)
            HapticManager.delete()
            showError = true
            return
        }
        do {
            let result = try await authService.signUp(email: email, password: password, displayName: displayName)
            isWaitingForConfirmation = result == .confirmationRequired
        } catch {
            HapticManager.delete()
            showError = true
        }
    }
}

extension View {
    /// Apple's button in the size of the app's own.
    func appleButtonLook() -> some View {
        modifier(AppleButtonLook())
    }
}

private struct AppleButtonLook: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            // Apple's button keeps the style it was made with.
            .id(colorScheme)
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}
