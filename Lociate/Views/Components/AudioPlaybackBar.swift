import SwiftUI
import UIKit

struct AudioPlaybackBar: View {
    @Bindable var playerService: AudioPlayerService
    let audioURL: URL?
    /// Set when the server has the recording, for when it is not on this phone.
    var cloud: CloudRecording?

    /// A recording that can be fetched.
    struct CloudRecording {
        /// Signed out, there is a recording but no way to get it.
        let canDownload: Bool
        /// Returns the downloaded file, or nil if the recording is gone.
        let download: @MainActor () async throws -> URL?
    }

    @State private var isDownloading = false
    @State private var downloadFailed = false
    @State private var isSeeking = false
    @State private var seekValue: Double = 0

    var body: some View {
        VStack(spacing: Space.xs) {
            if !playerService.peaks.isEmpty {
                AudioWaveformView(
                    peaks: playerService.peaks,
                    progress: displayedProgress
                )
            }

            if let error = playerService.playbackError {
                Label(
                    message(for: error),
                    systemImage: isOnlyInCloud && !downloadFailed ? "icloud.and.arrow.down" : "exclamationmark.triangle.fill"
                )
                .font(.subheadline)
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if isOnlyInCloud, cloud?.canDownload == true {
                downloadButton
            }

            // Controls
            HStack(spacing: Space.md) {
                // Play/Pause button
                Button {
                    if isOnlyInCloud, cloud?.canDownload == true {
                        Task { await download(thenPlay: true) }
                    } else {
                        togglePlayback()
                    }
                } label: {
                    Image(systemName: playerService.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundStyle(Palette.onBrand)
                        .frame(width: 52, height: 52)
                        .background(Palette.brand, in: Circle())
                }
                .disabled(isDownloading)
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
                    .tint(Palette.brand)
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
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Palette.inkSecondary)

                        Spacer()

                        Text(formatTime(playerService.duration))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
            }
        }
        .card()
        .task(id: audioURL) {
            playerService.load(url: audioURL)
        }
    }

    // MARK: - Download

    private var isOnlyInCloud: Bool {
        playerService.playbackError == .missing && cloud != nil
    }

    private var downloadButton: some View {
        Button {
            Task { await download(thenPlay: false) }
        } label: {
            if isDownloading {
                HStack(spacing: Space.xs) {
                    ProgressView()
                    Text(String(localized: "Downloading..."))
                }
            } else {
                Text(String(localized: "Download Recording"))
            }
        }
        .buttonStyle(.secondary)
        .disabled(isDownloading)
    }

    private func download(thenPlay: Bool) async {
        guard let cloud, !isDownloading else { return }
        isDownloading = true
        downloadFailed = false
        defer { isDownloading = false }
        do {
            // Loaded here as well as through `audioURL`, which does not change when the
            // file gets the name it had before.
            guard let file = try await cloud.download() else { throw URLError(.fileDoesNotExist) }
            if thenPlay {
                playerService.play(url: file)
            } else {
                playerService.load(url: file)
            }
        } catch {
            downloadFailed = true
            announceError()
        }
    }

    private func message(for error: AudioPlayerService.PlaybackError) -> String {
        guard isOnlyInCloud, let cloud else { return error.message }
        if downloadFailed {
            return String(localized: "The recording couldn't be downloaded. Check your connection and try again.")
        }
        return cloud.canDownload
            ? String(localized: "This recording is not on this iPhone yet.")
            : String(localized: "This recording is not on this iPhone. Sign in to download it.")
    }

    private func announceError() {
        guard let error = playerService.playbackError else { return }
        UIAccessibility.post(notification: .announcement, argument: message(for: error))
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
        announceError()
    }

    private func formatTime(_ time: TimeInterval) -> String {
        Duration.seconds(max(0, time).rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }
}

#Preview {
    AudioPlaybackBar(
        playerService: AudioPlayerService(),
        audioURL: nil
    )
    .padding()
}
