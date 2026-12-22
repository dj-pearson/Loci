import SwiftUI
import UIKit

struct AudioPlaybackBar: View {
    @Bindable var playerService: AudioPlayerService
    let audioURL: URL?
    var waveformColor: Color = Theme.primary
    /// The server has the recording, so a missing file is still to be downloaded.
    var isInCloud = false

    @State private var isSeeking = false
    @State private var seekValue: Double = 0

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            if !playerService.peaks.isEmpty {
                AudioWaveformView(
                    peaks: playerService.peaks,
                    progress: displayedProgress,
                    barColor: waveformColor
                )
            }

            if let error = playerService.playbackError {
                Label(
                    message(for: error),
                    systemImage: isWaitingForDownload(error) ? "icloud.and.arrow.down" : "exclamationmark.triangle.fill"
                )
                    .font(.footnote)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Controls
            HStack(spacing: Theme.Spacing.md) {
                // Play/Pause button
                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: playerService.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(waveformColor)
                }
                .accessibilityLabel(playerService.isPlaying
                                    ? String(localized: "Pause recording")
                                    : String(localized: "Play recording, \(formatTime(playerService.duration))"))
                .accessibilityHint(playerService.isPlaying
                                   ? String(localized: "Double tap to pause")
                                   : String(localized: "Double tap to play"))

                VStack(spacing: 2) {
                    // Progress slider
                    Slider(value: position, in: 0...1) { editing in
                        if editing {
                            seekValue = playerService.progress
                            isSeeking = true
                        } else {
                            isSeeking = false
                            seek(toFraction: seekValue)
                        }
                    }
                    .disabled(playerService.duration <= 0)
                    .tint(waveformColor)
                    .accessibilityLabel(String(localized: "Playback position"))
                    .accessibilityValue(String(localized: "\(formatTime(playerService.currentTime)) of \(formatTime(playerService.duration))"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment:
                            step(by: 1)
                        case .decrement:
                            step(by: -1)
                        @unknown default:
                            break
                        }
                    }

                    // Time labels
                    HStack {
                        Text(formatTime(displayedProgress * playerService.duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)

                        Spacer()

                        Text(formatTime(playerService.duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .padding(Theme.Spacing.md)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
        .task(id: audioURL) {
            playerService.load(url: audioURL)
        }
    }

    private func isWaitingForDownload(_ error: AudioPlayerService.PlaybackError) -> Bool {
        error == .missing && isInCloud
    }

    private func message(for error: AudioPlayerService.PlaybackError) -> String {
        isWaitingForDownload(error)
            ? String(localized: "This recording hasn't downloaded yet. It arrives with the next sync.")
            : error.message
    }

    // MARK: - Position

    private var displayedProgress: Double {
        isSeeking ? seekValue : playerService.progress
    }

    /// While a finger is down this only moves the thumb. Any other change, such as from
    /// Switch Control, seeks at once.
    private var position: Binding<Double> {
        Binding(
            get: { displayedProgress },
            set: { newValue in
                seekValue = newValue
                if !isSeeking {
                    seek(toFraction: newValue)
                }
            }
        )
    }

    private func seek(toFraction fraction: Double) {
        playerService.seek(to: fraction * playerService.duration)
    }

    /// One VoiceOver swipe: five seconds, or a tenth of a long recording.
    private func step(by direction: Double) {
        let distance = max(5, playerService.duration / 10)
        playerService.seek(to: playerService.currentTime + direction * distance)
    }

    private func togglePlayback() {
        if playerService.isPlaying {
            playerService.pause()
        } else {
            playerService.play(url: audioURL)
        }
        if let error = playerService.playbackError {
            UIAccessibility.post(notification: .announcement, argument: message(for: error))
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = Int(max(0, time))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

#Preview {
    AudioPlaybackBar(
        playerService: AudioPlayerService(),
        audioURL: nil
    )
    .padding()
}
