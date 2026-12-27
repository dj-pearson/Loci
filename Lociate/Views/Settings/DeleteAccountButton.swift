import SwiftUI

/// The one way to delete an account.
struct DeleteAccountButton: View {
    @Environment(AuthService.self) private var authService
    @Environment(\.modelContext) private var modelContext

    let onDeleted: () -> Void

    @State private var isConfirming = false
    /// Another account recorded notes on this phone, and those stay.
    @State private var hasOthersNotes = false
    @State private var isDeleting = false
    @State private var needsSignIn = false
    @State private var errorMessage: String?

    var body: some View {
        Button(role: .destructive) {
            hasOthersNotes = LocalDataWiper.hasNotesOfOthers(than: authService.localUserId, in: modelContext)
            isConfirming = true
        } label: {
            if isDeleting {
                HStack {
                    Label(String(localized: "Deleting Account..."), systemImage: "trash")
                    Spacer()
                    ProgressView()
                }
            } else {
                Label(String(localized: "Delete Account"), systemImage: "trash")
                    .rowAction(Palette.signal)
            }
        }
        // US-184: refuse on compromised devices.
        .disabled(isDeleting || IntegrityCheckService.shared.shouldBlockSensitiveOperations)
        .alert(String(localized: "Delete Account"), isPresented: $isConfirming) {
            Button(
                hasOthersNotes ? String(localized: "Delete Account") : String(localized: "Delete Everything"),
                role: .destructive
            ) {
                delete()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            if hasOthersNotes {
                // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
                // swiftlint:disable:next line_length
                Text(String(localized: "This permanently deletes your account, voice notes, recordings and household, here and on our server. Notes that another account recorded on this iPhone stay here. It can't be undone. It doesn't cancel a subscription; do that in your App Store settings."))
            } else {
                // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
                // swiftlint:disable:next line_length
                Text(String(localized: "This permanently deletes your account, voice notes, recordings and household, here and on our server. It can't be undone. It doesn't cancel a subscription; do that in your App Store settings."))
            }
        }
        .sheet(isPresented: $needsSignIn) {
            ReAuthView { code in
                delete(appleAuthorizationCode: code)
            }
        }
        .alert(
            String(localized: "Your Account Wasn't Deleted"),
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(String(localized: "Try Again")) { delete() }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func delete(appleAuthorizationCode: String? = nil) {
        guard !isDeleting else { return }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                try await authService.deleteAccount(appleAuthorizationCode: appleAuthorizationCode)
                onDeleted()
            } catch AccountDeletionError.signInRequired {
                needsSignIn = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
