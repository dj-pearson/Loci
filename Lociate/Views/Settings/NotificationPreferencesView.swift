import SwiftUI

/// Everything about when Lociate may interrupt: alerts, quiet hours and the weekly summary.
struct NotificationPreferencesView: View {
    @Environment(AuthService.self) private var authService
    @Environment(NotificationService.self) private var notificationService
    @Environment(BackgroundSyncManager.self) private var syncManager
    @Bindable var viewModel: SettingsViewModel

    private var isDenied: Bool {
        notificationService.authorizationStatus == .denied
    }

    var body: some View {
        PaperForm {
            if isDenied {
                Section {
                    Notice(
                        systemImage: "bell.slash.fill",
                        title: String(localized: "Notifications Disabled"),
                        text: String(localized: "Allow notifications in iOS Settings to be alerted when you return to a note."),
                        actionTitle: String(localized: "Open Settings"),
                        action: AppSettings.open
                    )
                    .listRowInsets(EdgeInsets())
                }
            }

            Section {
                Toggle(String(localized: "Proximity Alerts"), isOn: $viewModel.notificationsEnabled)
                    .disabled(isDenied)
            } footer: {
                Text(String(localized: "Lociate alerts you when you return to a place where you left a note."))
                    .foregroundStyle(Palette.inkSecondary)
            }

            if viewModel.notificationsEnabled && !isDenied {
                quietHoursSection
            }

            // The server makes it from the notes it has.
            if syncManager.scope.syncsNotes, case .signedIn(let authId) = authService.accountState {
                Section {
                    Toggle(String(localized: "Weekly Summary"), isOn: Binding(
                        get: { ProfileService.shared.isDigestEnabled },
                        set: { isEnabled in
                            Task { await ProfileService.shared.setDigestEnabled(isEnabled, authId: authId) }
                        }
                    ))
                    .disabled(isDenied)
                } footer: {
                    Text(String(localized: "One notification a week about your notes."))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
        }
        .tint(Palette.brand)
        .navigationTitle(String(localized: "Alerts"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var quietHoursSection: some View {
        Section {
            Toggle(String(localized: "Quiet Hours"), isOn: $viewModel.quietHoursEnabled)

            if viewModel.quietHoursEnabled {
                DatePicker(
                    String(localized: "From"),
                    selection: $viewModel.quietHoursStart,
                    displayedComponents: .hourAndMinute
                )
                .accessibilityLabel(String(localized: "Quiet Hours Start"))

                DatePicker(
                    String(localized: "To"),
                    selection: $viewModel.quietHoursEnd,
                    displayedComponents: .hourAndMinute
                )
                .accessibilityLabel(String(localized: "Quiet Hours End"))
            }
        } footer: {
            Text(viewModel.quietHoursEnabled && notificationService.isQuietHoursActive
                ? String(localized: "Quiet hours are on now. If you pass a note, the alert arrives when they end.")
                : String(localized: "If you pass a note during quiet hours, the alert arrives when they end."))
                .foregroundStyle(Palette.inkSecondary)
        }
    }
}
