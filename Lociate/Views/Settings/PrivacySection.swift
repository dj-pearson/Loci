import SwiftUI

/// The lock, the security log, and what the user can do with their data.
struct PrivacySection: View {
    let biometricService: BiometricLockService

    @Environment(BackgroundSyncManager.self) private var syncManager
    @State private var lockError: String?

    private var isBlocked: Bool {
        IntegrityCheckService.shared.shouldBlockSensitiveOperations
    }

    var body: some View {
        Section {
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

            ExportDataButton(biometricService: biometricService)
        } header: {
            Text(String(localized: "Privacy"))
        } footer: {
            if syncManager.scope.leavesPrivateNotesOnlyOnThisPhone {
                Text(Self.backupFooter)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private static let backupFooter = String(
        localized: "Private notes aren't backed up or synced on your plan. An export is the only copy that survives a new iPhone."
    )

    @ViewBuilder
    private var lockSetting: some View {
        if biometricService.canChangeLock {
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
