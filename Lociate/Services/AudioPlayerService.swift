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
    /// Why the recording cannot be played, or nil.
    private(set) var playbackError: PlaybackError?
    /// Loudness across the recording, measured from its samples. Empty until measured.
    private(set) var peaks: [Float] = []

    enum PlaybackError: Equatable {
        /// The file is not on this phone.
        case missing
        /// The file is here but cannot be decrypted or decoded.
        case unreadable
        /// iOS would not start playback, for example during a phone call.
        case unavailable

        var message: String {
            switch self {
            case .missing:
                String(localized: "This recording isn't on this iPhone.")
            case .unreadable:
                String(localized: "This recording can't be played. The file may be damaged.")
            case .unavailable:
                String(localized: "This recording can't be played right now. Try again in a moment.")
            }
        }
    }

    static let peakCount = 50

    /// The stored file. The player itself may be reading a decrypted copy of it.
    @ObservationIgnored private var sourceURL: URL?
    @ObservationIgnored private var peaksTask: Task<Void, Never>?
    @ObservationIgnored private var ownsSession = false
    @ObservationIgnored private var interruptionObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var audioPlayer: AVAudioPlayer?
    @ObservationIgnored private var progressTimer: Timer?
    @ObservationIgnored private var decryptedTempURL: URL?

    override init() {
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawType) == .began else { return }
            MainActor.assumeIsolated {
                self?.playbackWasInterrupted()
            }
        }
    }

    // MARK: - Loading

    /// Opens a recording without playing it, so its length and waveform can be shown and
    /// it can be scrubbed first. Does nothing if it is already open.
    @discardableResult
    func load(url: URL?) -> Bool {
        if let url, sourceURL == url, audioPlayer != nil { return true }
        stop()

        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            playbackError = .missing
            return false
        }
        do {
            let playbackURL: URL
            if AudioEncryptionService.isFileEncrypted(at: url) {
                playbackURL = try AudioEncryptionService.decryptFileForPlayback(at: url)
                decryptedTempURL = playbackURL
            } else {
                playbackURL = url
            }

            let player = try AVAudioPlayer(contentsOf: playbackURL)
            player.delegate = self
            // Not `prepareToPlay()`: it takes over the audio session, which would stop the
            // user's music just for opening a note.
            audioPlayer = player
            sourceURL = url
            duration = player.duration
            measurePeaks(of: playbackURL)
            return true
        } catch {
            reset()
            playbackError = .unreadable
            CrashReportingService.capture(error, context: ["operation": "open_recording"])
            return false
        }
    }

    private func measurePeaks(of playbackURL: URL) {
        let count = Self.peakCount
        peaksTask = Task { [weak self] in
            let peaks = await Task.detached(priority: .utility) {
                (try? WaveformPeaks.measure(playbackURL, count: count)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            self?.peaks = peaks
        }
    }

    /// Whether a file from an earlier launch can be played, for `RecordingRecovery`.
    static func playability(of url: URL) -> RecordingRecovery.Playability {
        var playbackURL = url
        if AudioEncryptionService.isFileEncrypted(at: url) {
            do {
                playbackURL = try AudioEncryptionService.decryptFileForPlayback(at: url)
            } catch AudioEncryptionService.EncryptionError.decryptionFailed {
                return .damaged
            } catch {
                return .unknown
            }
        }
        defer {
            if playbackURL != url {
                AudioEncryptionService.releaseTempFile(at: playbackURL)
            }
        }
        guard let player = try? AVAudioPlayer(contentsOf: playbackURL) else { return .damaged }
        return player.duration > 0 ? .playable : .damaged
    }

    // MARK: - Playback Controls

    /// Plays a recording from where it was paused, or from the start.
    func play(url: URL?) {
        guard load(url: url), let player = audioPlayer else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            ownsSession = true
        } catch {
            // Playing can still work, and `play()` below says whether it did.
            CrashReportingService.capture(error, context: ["operation": "start_playback"])
        }

        guard player.play() else {
            releaseSession()
            playbackError = .unavailable
            return
        }
        playbackError = nil
        isPlaying = true
        startProgressTimer()
    }

    private func playbackWasInterrupted() {
        guard isPlaying else { return }
        // iOS has paused the player already, so `pause()` would find nothing to do.
        audioPlayer?.pause()
        isPlaying = false
        stopProgressTimer()
        updateProgress()
    }

    private func releaseSession() {
        guard ownsSession else { return }
        ownsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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
            self.releaseSession()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failed = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.isCurrent(failed) else { return }
            self.stop()
            self.playbackError = .unreadable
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
        sourceURL = nil
        peaksTask?.cancel()
        peaksTask = nil
        peaks = []
        playbackError = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        progress = 0
        cleanupDecryptedFile()
        releaseSession()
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
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        peaksTask?.cancel()
        progressTimer?.invalidate()
        audioPlayer?.stop()
        if let decryptedTempURL {
            AudioEncryptionService.releaseTempFile(at: decryptedTempURL)
        }
    }
}
