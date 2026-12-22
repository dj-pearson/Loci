import SwiftUI

/// A simplified recording view for re-recording audio on an existing locus.
/// Captures a new audio file and transcription, returning them via callbacks.
struct ReRecordView: View {
    @Bindable var recordViewModel: RecordViewModel
    /// Returns whether the note took over the recording. On false it is kept for another try.
    let onSave: (URL, String) -> Bool
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let result = recordViewModel.finishedRecording {
                    // Review state: show transcription and confirm
                    reviewView(url: result.url, transcription: result.transcription)
                } else {
                    // Recording state
                    RecordingStage(
                        viewModel: recordViewModel,
                        title: String(localized: "Say it again"),
                        text: String(localized: "The new recording and its text replace the old ones. The note stays where it is.")
                    ) {}
                }
            }
            .navigationTitle(String(localized: "Re-record Audio"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        // `close()` deletes the recording when the screen goes away.
                        onCancel()
                    }
                }
            }
            .overlay {
                if let message = recordViewModel.progressMessage {
                    RecordingProgressOverlay(message: message)
                        .allowsHitTesting(false)
                }
            }
            .recordingErrorAlert(recordViewModel)
        }
        .interactiveDismissDisabled(recordViewModel.hasUnsavedWork)
        .onAppear {
            recordViewModel.open()
        }
        .onDisappear {
            recordViewModel.close()
        }
    }

    // MARK: - Review View

    private func reviewView(url: URL, transcription: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                Text(String(localized: "Recording Complete"))
                    .font(.screenTitle)
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)

                if let notice = recordViewModel.stopNotice {
                    RecordingNotice(text: notice)
                }

                TranscriptText(text: transcription)
                    .card()
            }
            .padding(Space.md)
        }
        .onPaper()
        .pinnedActions {
            Button(String(localized: "Use This Recording")) {
                if onSave(url, transcription) {
                    recordViewModel.releaseRecording()
                } else {
                    recordViewModel.reportSaveFailure()
                }
            }
            .buttonStyle(.primary)

            Button(String(localized: "Record Again")) {
                recordViewModel.discardRecording()
            }
            .buttonStyle(.secondary)
        }
    }
}
