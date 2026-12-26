import SwiftUI

struct WelcomeOnboardingView: View {
    let onContinue: () -> Void

    var body: some View {
        OnboardingPage(
            title: String(localized: "Leave Notes Where They Matter"),
            text: String(localized: "Lociate pins your voice notes to places.")
        ) {
            VStack(alignment: .leading, spacing: Space.md) {
                OnboardingPoint(
                    systemImage: "mic.fill",
                    title: String(localized: "Say it"),
                    text: String(localized: "Tap once and talk. The words are written down on your iPhone.")
                )
                OnboardingPoint(
                    systemImage: "bell.fill",
                    title: String(localized: "Come back to it"),
                    text: String(localized: "When you return to the place, the note finds you.")
                )
                OnboardingPoint(
                    systemImage: "person.2.fill",
                    title: String(localized: "Share it with family"),
                    text: String(localized: "Only the notes you choose, and only with people you invite.")
                )
            }
            .padding(.top, Space.xs)
        } actions: {
            Button(String(localized: "Get Started"), action: onContinue)
                .buttonStyle(.primary)
        }
    }
}

#Preview {
    WelcomeOnboardingView {}
}
