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
        OnboardingPage(symbol: "location.fill", title: title, text: explanation) {
            VStack(alignment: .leading, spacing: Space.md) {
                OnboardingPoint(
                    systemImage: "bell",
                    text: String(localized: "iOS watches the places nearest you and wakes Lociate when you reach one.")
                )
                OnboardingPoint(
                    systemImage: "map",
                    text: String(localized: "Lociate doesn't keep a record of where you go.")
                )
                OnboardingPoint(
                    systemImage: "lock.shield",
                    text: String(localized: "Notes keep their place. Apple looks up its name, and synced notes go to our server.")
                )
            }
            .padding(.top, Space.xs)
        } actions: {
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

    @ViewBuilder
    private var buttons: some View {
        if let actionTitle = locationService.accessActionTitle {
            Button(actionTitle) {
                isWaitingForAlways = locationService.accessStep == .askAlways
                locationService.performAccessStep()
            }
            .buttonStyle(.primary)

            if locationService.accessStep == .askWhenInUse {
                Button(String(localized: "Maybe Later"), action: onSkip)
                    .buttonStyle(.secondary)
            } else {
                Button(String(localized: "Continue"), action: finish)
                    .buttonStyle(.secondary)
            }
        } else {
            Button(String(localized: "Continue"), action: finish)
                .buttonStyle(.primary)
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
}

#Preview {
    LocationPermissionView(
        locationService: LocationService(),
        onComplete: { },
        onSkip: { }
    )
}
