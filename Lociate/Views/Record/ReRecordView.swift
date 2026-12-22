import SwiftUI

/// A simplified recording view for re-recording audio on an existing locus.
/// Captures a new audio file and transcription, returning them via callbacks.
struct ReRecordView: View {
    @Bindable var recordViewModel: RecordViewModel
    /// Returns whether the note took over the recording. On false it is kept for another try.
    let onSave: (URL, String) -> Bool
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background
                    .ignoresSafeArea()

                if let result = recordViewModel.finishedRecording {
                    // Review state: show transcription and confirm
                    reviewView(url: result.url, transcription: result.transcription)
                } else {
                    // Recording state
                    recordingStateView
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

    // MARK: - Recording State

    private var recordingStateView: some View {
        VStack(spacing: Theme.Spacing.lg) {
            Spacer()

            // Live transcription
            transcriptionArea

            Spacer()

            // Record button
            RecordButton(
                isRecording: recordViewModel.isRecording,
                amplitude: recordViewModel.amplitude
            ) {
                Task {
                    if recordViewModel.isRecording {
                        await recordViewModel.stopRecording()
                    } else {
                        await recordViewModel.startRecording()
                    }
                }
            }
            .disabled(recordViewModel.progressMessage != nil)

            // Duration
            durationLabel

            Spacer()
                .frame(height: Theme.Spacing.xl)
        }
        .padding(.horizontal, Theme.Spacing.lg)
    }

    // MARK: - Review View

    private func reviewView(url: URL, transcription: String) -> some View {
        VStack(spacing: Theme.Spacing.lg) {
            Spacer()

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(Theme.success)

            Text(String(localized: "Recording Complete"))
                .font(Theme.Typography.headline)
                .foregroundStyle(Theme.textPrimary)

            if let notice = recordViewModel.stopNotice {
                RecordingNotice(text: notice)
                    .padding(.horizontal, Theme.Spacing.md)
            }

            if !transcription.isEmpty {
                ScrollView {
                    Text(transcription)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.textPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Theme.Spacing.md)
                }
                .frame(maxHeight: 200)
                .padding(.horizontal, Theme.Spacing.md)
            } else {
                Text(String(localized: "No transcription available"))
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textSecondary)
            }

            Spacer()

            VStack(spacing: Theme.Spacing.sm) {
                Button {
                    if onSave(url, transcription) {
                        recordViewModel.releaseRecording()
                    } else {
                        recordViewModel.reportSaveFailure()
                    }
                } label: {
                    Text(String(localized: "Use This Recording"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Theme.primary, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
                }

                Button {
                    recordViewModel.discardRecording()
                } label: {
                    Text(String(localized: "Record Again"))
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.bottom, Theme.Spacing.lg)
        }
    }

    // MARK: - Transcription Area

    private var transcriptionArea: some View {
        Group {
            if recordViewModel.isRecording && !recordViewModel.transcription.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(recordViewModel.transcription)
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.textPrimary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, Theme.Spacing.md)
                            .id("transcriptionEnd")
                    }
                    .frame(maxHeight: 200)
                    .onChange(of: recordViewModel.transcription) {
                        if reduceMotion {
                            proxy.scrollTo("transcriptionEnd", anchor: .bottom)
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("transcriptionEnd", anchor: .bottom)
                            }
                        }
                    }
                }
                .transition(.opacity)
            } else if !recordViewModel.isRecording {
                Text(String(localized: "Tap to start recording"))
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            } else {
                Text(recordViewModel.isTranscriptionAvailable
                     ? String(localized: "Listening...")
                     : String(localized: "Recording. Transcription isn't available for your language on this iPhone, but the audio is kept."))
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textSecondary)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: recordViewModel.isRecording)
        .animation(.easeInOut(duration: 0.3), value: recordViewModel.transcription.isEmpty)
    }

    // MARK: - Duration Label

    private var durationLabel: some View {
        Group {
            if recordViewModel.isRecording {
                Text(formattedDuration)
                    .font(.system(.title3, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
                    .accessibilityLabel(String(localized: "Recording duration: \(formattedDuration)"))
            } else {
                Text(" ")
                    .font(.system(.title3, design: .monospaced))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: recordViewModel.isRecording)
    }

    // MARK: - Helpers

    private var formattedDuration: String {
        let totalSeconds = Int(recordViewModel.recordingDuration)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
