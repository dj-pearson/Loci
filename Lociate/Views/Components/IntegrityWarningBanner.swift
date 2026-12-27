import SwiftUI

/// US-148: Warning banner shown when device integrity checks fail.
/// Informational only — does not block app usage per App Store guidelines.
struct IntegrityWarningBanner: View {
    let issues: [IntegrityCheckService.IntegrityIssue]
    @State private var isDismissed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !isDismissed && !issues.isEmpty {
            Notice(
                systemImage: "exclamationmark.shield.fill",
                title: String(localized: "Device Security Warning"),
                text: String(localized: "This device may have been modified. Some security features may be reduced."),
                onDismiss: {
                    // Closing it moves every screen below up, so Reduce Motion skips the animation.
                    withAnimation(reduceMotion ? nil : Motion.smooth) { isDismissed = true }
                }
            )
            .background(Palette.card)
            // It stays above every screen, so it must leave room for them.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .transition(.opacity)
        }
    }
}
