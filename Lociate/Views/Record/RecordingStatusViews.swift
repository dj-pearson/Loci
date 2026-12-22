import SwiftUI
import UIKit

enum AppSettings {
    /// Opens this app's page in the Settings app.
    @MainActor
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

extension View {
    /// Shows what went wrong while recording or saving. When only the Settings app can fix
    /// it, the alert leads there.
    ///
    /// - Parameter isActive: False while another sheet covers this view, since iOS will not
    ///   show an alert from underneath one.
    func recordingErrorAlert(_ viewModel: RecordViewModel, isActive: Bool = true) -> some View {
        alert(
            String(localized: "Recording Error"),
            isPresented: Binding(
                get: { isActive && viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.clearError() } }
            ),
            // Kept by the alert, because dismissing it clears `errorNeedsSettings` first.
            presenting: viewModel.errorNeedsSettings
        ) { needsSettings in
            if needsSettings {
                Button(String(localized: "Open Settings")) {
                    AppSettings.open()
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } else {
                Button(String(localized: "OK"), role: .cancel) {}
            }
        } message: { _ in
            Text(viewModel.errorMessage ?? "")
        }
    }
}

/// Covers the screen while something finishes.
struct RecordingProgressOverlay: View {
    let message: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .ignoresSafeArea()

            ProgressView(message)
                .padding(Theme.Spacing.lg)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
        }
    }
}

extension RecordViewModel {
    /// What to say while the user waits, or nil when nothing is going on.
    var progressMessage: String? {
        if isPreparing { return String(localized: "Preparing...") }
        if isFinishing { return String(localized: "Finishing your recording...") }
        if isSaving { return String(localized: "Saving...") }
        return nil
    }

    /// Explains a recording that ended without the user stopping it.
    var stopNotice: String? {
        switch stopReason {
        case .user:
            nil
        case .limit:
            String(localized: "Recording stopped at the 5 minute limit.")
        case .interrupted:
            String(localized: "Another app or a call interrupted the recording. Everything up to then is kept.")
        }
    }
}

/// A line of explanation above a finished recording.
struct RecordingNotice: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "info.circle.fill")
            .font(.footnote)
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.md)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
    }
}
