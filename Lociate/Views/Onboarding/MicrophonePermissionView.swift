import SwiftUI

struct MicrophonePermissionView: View {
    let audioService: AudioService
    let onComplete: () -> Void
    let onSkip: () -> Void

    var body: some View {
        OnboardingPage(
            symbol: "mic.fill",
            title: String(localized: "Record Voice Notes"),
            text: String(
                localized: "Lociate listens only while you record. Your words become text on your iPhone, so iOS also asks about speech recognition."
            )
        ) {
            Button(String(localized: "Enable Microphone")) {
                Task {
                    // Speech only makes sense with a microphone, so it is asked for only
                    // when that was allowed. The recorder asks again if it was skipped.
                    if await audioService.requestMicrophonePermission() {
                        await TranscriptionService.requestPermissionIfUndetermined()
                    }
                    onComplete()
                }
            }
            .buttonStyle(.primary)

            Button(String(localized: "Maybe Later"), action: onSkip)
                .buttonStyle(.secondary)
        }
    }
}
