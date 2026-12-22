import AVFoundation
import Foundation

@MainActor
@Observable
final class AudioPlayerService: NSObject, AVAudioPlayerDelegate {
    // MARK: - Properties

    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var progress: Double = 0

    @ObservationIgnored private var audioPlayer: AVAudioPlayer?
    @ObservationIgnored private var progressTimer: Timer?
    @ObservationIgnored private var decryptedTempURL: URL?

    // MARK: - Playback Controls

    func play(url: URL) {
        if let player = audioPlayer, player.url == url {
            player.play()
            isPlaying = true
            startProgressTimer()
            return
        }

        stop()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            // Decrypt encrypted audio to a temp file for playback
            let playbackURL: URL
            if AudioEncryptionService.isFileEncrypted(at: url) {
                let tempURL = try AudioEncryptionService.decryptFileForPlayback(at: url)
                decryptedTempURL = tempURL
                playbackURL = tempURL
            } else {
                playbackURL = url
            }

            let player = try AVAudioPlayer(contentsOf: playbackURL)
            player.delegate = self
            player.prepareToPlay()
            audioPlayer = player

            duration = player.duration
            currentTime = 0
            progress = 0

            player.play()
            isPlaying = true
            startProgressTimer()
        } catch {
            reset()
        }
    }

    func pause() {
        guard let player = audioPlayer, player.isPlaying else { return }
        player.pause()
        isPlaying = false
        stopProgressTimer()
        updateProgress()
    }

    func stop() {
        audioPlayer?.stop()
        stopProgressTimer()
        reset()
    }

    func seek(to time: TimeInterval) {
        guard let player = audioPlayer else { return }
        let clampedTime = min(max(0, time), player.duration)
        player.currentTime = clampedTime
        updateProgress()
    }

    // MARK: - AVAudioPlayerDelegate

    // AVFoundation does not promise a thread for these, so they only hop. A callback from
    // a player that has since been replaced is ignored.

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.isCurrent(finished) else { return }
            self.stopProgressTimer()
            self.isPlaying = false
            self.currentTime = self.duration
            self.progress = 1.0
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failed = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.isCurrent(failed) else { return }
            self.stop()
        }
    }

    private func isCurrent(_ player: ObjectIdentifier) -> Bool {
        audioPlayer.map(ObjectIdentifier.init) == player
    }

    // MARK: - Progress Timer

    private func startProgressTimer() {
        stopProgressTimer()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateProgress()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func updateProgress() {
        guard let player = audioPlayer else { return }
        currentTime = player.currentTime
        duration = player.duration
        progress = player.duration > 0 ? player.currentTime / player.duration : 0
    }

    // MARK: - Cleanup

    private func reset() {
        audioPlayer = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        progress = 0
        cleanupDecryptedFile()
    }

    private func cleanupDecryptedFile() {
        if let tempURL = decryptedTempURL {
            // US-178: Delegate deletion to AudioEncryptionService so the central
            // tracker releases its entry; avoids leaving stale paths in the set.
            AudioEncryptionService.releaseTempFile(at: tempURL)
            decryptedTempURL = nil
        }
    }

    deinit {
        progressTimer?.invalidate()
        audioPlayer?.stop()
        if let decryptedTempURL {
            AudioEncryptionService.releaseTempFile(at: decryptedTempURL)
        }
    }
}
