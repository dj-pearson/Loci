import SwiftUI

struct BiometricLockView: View {
    let biometricService: BiometricLockService
    let phase: ScenePhase

    @State private var errorMessage: String?
    /// Face ID's own prompt makes the app inactive for a moment, so becoming active again
    /// is no reason to ask again. Having been in the background is.
    @State private var hasAsked = false

    var body: some View {
        ScrollView {
            VStack(spacing: Space.md) {
                BrandMark(size: 88)
                    .padding(.bottom, Space.xs)

                Text(String(localized: "Lociate is Locked"))
                    .font(.display)
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)

                Text(String(localized: "Authenticate to access your notes"))
                    .font(.body)
                    .foregroundStyle(Palette.inkSecondary)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(Palette.signal)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.lg)
            .padding(.top, 120)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onPaper()
        .pinnedActions {
            Button {
                Task { await unlock() }
            } label: {
                Label(
                    String(localized: "Unlock with \(biometricService.biometricType.displayName)"),
                    systemImage: biometricService.biometricType.systemImageName
                )
            }
            .buttonStyle(.primary)
            .disabled(biometricService.isAuthenticating)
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
