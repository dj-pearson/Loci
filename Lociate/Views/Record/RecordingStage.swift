import SwiftUI

/// The microphone button with everything around it while recording: what was said, the
/// sound, and the time. For new notes and for recording one again.
struct RecordingStage<Header: View>: View {
    let viewModel: RecordViewModel
    /// Shown until the recording starts.
    let title: String
    let text: String
    @ViewBuilder let header: Header

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Loudness over the last few seconds.
    @State private var levels: [Float] = []

    var body: some View {
        VStack(spacing: Space.md) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.md) {
                        header
                        words
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Space.lg)
                    .padding(.top, Space.xs)
                    .id(Self.wordsID)
                }
                .onChange(of: viewModel.transcription) {
                    withAnimation(reduceMotion ? nil : Motion.quick) {
                        proxy.scrollTo(Self.wordsID, anchor: .bottom)
                    }
                }
            }

            if dynamicTypeSize.isAccessibilitySize {
                // The words scroll, and at these sizes they usually have to.
                Rectangle()
                    .fill(Palette.line)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }

            if viewModel.isRecording {
                RecordingLevelsView(levels: levels)
                    .padding(.horizontal, Space.lg)
                durationLabel
            }

            RecordControl(isRecording: viewModel.isRecording, level: viewModel.amplitude) {
                Task {
                    if viewModel.isRecording {
                        await viewModel.stopRecording()
                    } else {
                        await viewModel.startRecording()
                    }
                }
            }
            .disabled(viewModel.progressMessage != nil)

            Text(viewModel.isRecording ? String(localized: "Tap to stop") : String(localized: "Tap to record"))
                .font(.subheadline)
                .foregroundStyle(Palette.inkSecondary)
                // The button says the same.
                .accessibilityHidden(true)
                .padding(.bottom, Space.lg)
        }
        .background(Palette.paper.ignoresSafeArea())
        .task(id: viewModel.isRecording) {
            levels = []
            while viewModel.isRecording, !Task.isCancelled {
                levels = (levels + [viewModel.amplitude]).suffix(RecordingLevelsView.count)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private static var wordsID: String { "words" }

    /// What to do, and then what was said so far.
    @ViewBuilder
    private var words: some View {
        if !viewModel.isRecording {
            Text(title)
                .font(.display)
                // Any larger and the question does not fit above the button on a small phone.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.body)
                .foregroundStyle(Palette.inkSecondary)
        } else if !viewModel.transcription.isEmpty {
            Text(viewModel.transcription)
                .font(.title3)
                .foregroundStyle(Palette.ink)
        } else {
            Text(viewModel.isTranscriptionAvailable
                 ? String(localized: "Listening...")
                 : String(localized: "Recording. Transcription isn't available for your language on this iPhone, but the audio is kept."))
                .font(.title3)
                .foregroundStyle(Palette.inkSecondary)
        }
    }

    private var durationLabel: some View {
        Text("\(clock(viewModel.recordingDuration)) / \(clock(AppConstants.maxRecordingDurationSeconds))")
            .font(.headline.monospacedDigit())
            .foregroundStyle(Palette.ink)
            .accessibilityLabel(String(localized: "Recording duration: \(clock(viewModel.recordingDuration))"))
    }

    private func clock(_ time: TimeInterval) -> String {
        Duration.seconds(time.rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }
}
