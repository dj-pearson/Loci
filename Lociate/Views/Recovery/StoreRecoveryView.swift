import SwiftUI

/// Shown instead of the app when the notes cannot be opened. Nothing is deleted from
/// here: starting over renames the unreadable file and leaves the recordings in place.
struct StoreRecoveryView: View {
    /// Tries to open the notes again.
    let onRetry: () -> Void
    /// Sets the unreadable notes aside, then opens an empty store. Throws if it cannot.
    let onStartOver: () throws -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var export: RecordingExport.Result?
    @State private var isExporting = false
    @State private var showStartOverConfirmation = false
    @State private var showStartOverFailure = false

    var body: some View {
        NavigationStack {
            PaperForm {
                Section {
                    Text(String(localized: "Your notes could not be opened"))
                        .font(.screenTitle)
                        .accessibilityAddTraits(.isHeader)
                    // swiftlint:disable:next line_length
                    Text(String(localized: "Your notes and recordings are still on this device. Restarting your phone or updating Lociate may fix this."))
                        .foregroundStyle(Palette.inkSecondary)
                    Button(String(localized: "Try Again"), action: onRetry)
                        .rowAction()
                }

                recordingsSection

                Section {
                    Button(String(localized: "Start Over"), role: .destructive) {
                        showStartOverConfirmation = true
                    }
                    .rowAction(Palette.signal)
                } footer: {
                    Text(String(localized: "Opens Lociate with no notes. The old file is kept in case it can be repaired."))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            .navigationTitle("Lociate")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: scenePhase) { _, phase in
            // The decrypted copies are deleted in the background, so prepare them again.
            if phase == .background {
                export = nil
            }
        }
        .confirmationDialog(
            String(localized: "Start Over"),
            isPresented: $showStartOverConfirmation,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Start Over"), role: .destructive) {
                do {
                    try onStartOver()
                } catch {
                    showStartOverFailure = true
                }
            }
        } message: {
            Text(String(localized: "Your notes will no longer appear in Lociate. Save your recordings first if you want to keep listening to them."))
        }
        .alert(String(localized: "Error"), isPresented: $showStartOverFailure) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(String(localized: "Lociate could not start over. Please restart your phone and try again."))
        }
    }

    private var recordingsSection: some View {
        Section(String(localized: "Recordings")) {
            if let export {
                if export.files.isEmpty {
                    Text(String(localized: "No recordings could be read."))
                        .foregroundStyle(Palette.inkSecondary)
                } else {
                    ShareLink(items: export.files) {
                        Label(
                            String(localized: "save_recordings_count", count: export.files.count),
                            systemImage: "square.and.arrow.up"
                        )
                    }
                }
                if export.failedCount > 0 {
                    Text(String(localized: "unreadable_recordings_count", count: export.failedCount))
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)
                }
            } else {
                Button {
                    Task {
                        isExporting = true
                        export = await RecordingExport.prepare()
                        isExporting = false
                    }
                } label: {
                    HStack {
                        Label(String(localized: "Prepare Recordings to Save"), systemImage: "waveform")
                        if isExporting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isExporting)
            }
        }
    }
}

#Preview {
    StoreRecoveryView(onRetry: {}, onStartOver: {})
}
