import SwiftUI

struct NotificationPermissionView: View {
    let notificationService: NotificationService
    let onComplete: () -> Void
    let onSkip: () -> Void

    var body: some View {
        OnboardingPage(
            symbol: "bell.fill",
            title: String(localized: "Let Your Notes Find You"),
            text: String(localized: "Lociate sends an alert when you return to a place where you left a note. You can set quiet hours in Settings.")
        ) {
            Button(String(localized: "Enable Notifications")) {
                Task {
                    await notificationService.requestPermission()
                    onComplete()
                }
            }
            .buttonStyle(.primary)

            Button(String(localized: "Maybe Later"), action: onSkip)
                .buttonStyle(.secondary)
        }
    }
}
