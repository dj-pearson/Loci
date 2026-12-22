import SwiftUI

/// The lock, the security log, and what the user can do with their data.
struct PrivacySection: View {
    let biometricService: BiometricLockService

    @State private var lockError: String?

    private var isBlocked: Bool {
        IntegrityCheckService.shared.shouldBlockSensitiveOperations
    }

    var body: some View {
        Section(String(localized: "Privacy")) {
            lockSetting

            // US-149: Security audit log for transparency
            NavigationLink {
                SecurityAuditLogView()
            } label: {
                Label(
                    String(localized: "Security Log"),
                    systemImage: "shield.checkered"
                )
            }

            Toggle(isOn: Binding(
                get: { !AnalyticsService.shared.isOptedOut },
                set: { isOn in
                    AnalyticsService.shared.isOptedOut = !isOn
                    if isOn { AnalyticsService.shared.configure() }
                }
            )) {
                Label(String(localized: "Share Usage Statistics"), systemImage: "chart.bar")
            }
            .tint(Palette.brand)

            // US-184: refuse on compromised devices.
            ExportDataButton(biometricService: biometricService)
                .disabled(isBlocked)
        }
    }

    @ViewBuilder
    private var lockSetting: some View {
        if biometricService.canUseBiometrics() {
            Toggle(isOn: Binding(
                get: { biometricService.isBiometricLockEnabled },
                set: setLock
            )) {
                Label(
                    String(localized: "Require \(biometricService.biometricType.displayName)"),
                    systemImage: biometricService.biometricType.systemImageName
                )
            }
            .tint(Palette.brand)
            .disabled(isBlocked)
            .alert(
                String(localized: "Lock Not Turned On"),
                isPresented: .init(get: { lockError != nil }, set: { if !$0 { lockError = nil } })
            ) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(lockError ?? "")
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Label(String(localized: "Biometric Lock"), systemImage: "lock")
                Text(String(localized: "Biometric authentication is not available on this device."))
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private func setLock(_ isOn: Bool) {
        // US-184: the biometric API cannot be trusted under jailbreak.
        guard !isBlocked else { return }
        guard isOn else {
            biometricService.isBiometricLockEnabled = false
            return
        }
        Task {
            do {
                if try await biometricService.authenticate() {
                    biometricService.isBiometricLockEnabled = true
                }
            } catch {
                lockError = error.localizedDescription
            }
        }
    }
}
