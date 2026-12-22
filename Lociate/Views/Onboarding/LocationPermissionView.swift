import SwiftUI

/// Asks for location in two steps, the way iOS requires: While Using first, then Always.
///
/// The second prompt may bring no callback, for example when the user keeps While Using.
/// So there is always a Continue button, and coming back from the prompt also moves on.
struct LocationPermissionView: View {
    let locationService: LocationService
    let onComplete: () -> Void
    let onSkip: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    /// Set once Always has been asked for here.
    @State private var isWaitingForAlways = false
    /// Several signals can arrive for one answer, and each advance is a whole step.
    @State private var hasFinished = false

    var body: some View {
        VStack(spacing: Theme.Spacing.lg) {
            Spacer()

            Image(systemName: "location.circle.fill")
                .font(.system(size: 80))
                .foregroundStyle(Theme.primary)
                .accessibilityHidden(true)

            Text(title)
                .font(Theme.Typography.largeTitle)
                .fontWeight(.bold)
                .multilineTextAlignment(.center)

            Text(explanation)
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Spacing.xl)

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                bulletPoint(
                    icon: "bell",
                    text: String(localized: "iOS watches the places nearest you and wakes Lociate when you reach one.")
                )
                bulletPoint(
                    icon: "map",
                    text: String(localized: "Lociate doesn't keep a record of where you go.")
                )
                bulletPoint(
                    icon: "lock.shield",
                    text: String(localized: "Notes keep their place. Apple looks up its name, and synced notes go to our server.")
                )
            }
            .padding(.horizontal, Theme.Spacing.xl)

            Spacer()

            buttons
        }
        .onChange(of: locationService.authorizationStatus) {
            if locationService.accessStep == .complete {
                finish()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // The prompt makes the app inactive, so this is the user having answered it.
            if phase == .active, isWaitingForAlways {
                finish()
            }
        }
    }

    private var buttons: some View {
        VStack(spacing: Theme.Spacing.sm) {
            if let actionTitle = locationService.accessActionTitle {
                primaryButton(actionTitle) {
                    isWaitingForAlways = locationService.accessStep == .askAlways
                    locationService.performAccessStep()
                }

                Button {
                    if locationService.accessStep == .askWhenInUse {
                        onSkip()
                    } else {
                        finish()
                    }
                } label: {
                    Text(locationService.accessStep == .askWhenInUse
                         ? String(localized: "Maybe Later")
                         : String(localized: "Continue"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            } else {
                primaryButton(String(localized: "Continue"), action: finish)
            }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.bottom, Theme.Spacing.xl)
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Theme.primary, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
                .foregroundStyle(.white)
        }
    }

    private var title: String {
        switch locationService.accessStep {
        case .askWhenInUse, .openSettings, .restricted:
            String(localized: "Enable Location")
        case .askAlways:
            String(localized: "One More Step")
        case .complete:
            String(localized: "Location Is On")
        }
    }

    private var explanation: String {
        if locationService.accessStep == .askWhenInUse {
            return String(localized: "Lociate pins each note to a place and alerts you when you come back to it.")
        }
        return locationService.accessExplanation
    }

    private func finish() {
        guard !hasFinished else { return }
        hasFinished = true
        onComplete()
    }

    private func bulletPoint(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(Theme.primary)
                .frame(width: 24)

            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.textPrimary)
        }
    }
}

#Preview {
    LocationPermissionView(
        locationService: LocationService(),
        onComplete: { },
        onSkip: { }
    )
}
