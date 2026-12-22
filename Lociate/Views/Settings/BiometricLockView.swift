import SwiftUI

struct BiometricLockView: View {
    let biometricService: BiometricLockService
    let phase: ScenePhase

    @State private var errorMessage: String?
    /// Face ID's own prompt makes the app inactive for a moment, so becoming active again
    /// is no reason to ask again. Having been in the background is.
    @State private var hasAsked = false

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: Theme.Spacing.lg) {
                Image(systemName: biometricService.biometricType.systemImageName)
                    .font(.system(size: 64))
                    .foregroundStyle(Theme.primary)

                Text(String(localized: "Lociate is Locked"))
                    .font(Theme.Typography.title)

                Text(String(localized: "Authenticate to access your notes"))
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textSecondary)

                if let errorMessage {
                    Text(errorMessage)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Theme.Spacing.lg)
                }

                Button {
                    Task { await unlock() }
                } label: {
                    Label(
                        String(localized: "Unlock with \(biometricService.biometricType.displayName)"),
                        systemImage: biometricService.biometricType.systemImageName
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Theme.primary)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Spacing.sm))
                }
                .disabled(biometricService.isAuthenticating)
                .padding(.horizontal, Theme.Spacing.xl)
            }
        }
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .background:
                hasAsked = false
            case .active where !hasAsked:
                hasAsked = true
                Task { await unlock() }
            default:
                break
            }
        }
    }

    private func unlock() async {
        errorMessage = nil
        do {
            _ = try await biometricService.authenticate()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
