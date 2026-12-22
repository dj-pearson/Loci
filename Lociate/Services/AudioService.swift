import AVFoundation
import Foundation
import UIKit

/// What `RecordViewModel` needs from the recorder. A protocol so recording can be tested
/// without a microphone.
@MainActor
protocol AudioRecording: AnyObject {
    var currentAmplitude: Float { get }
    /// Called when something other than `stopRecording()` ended the capture: a phone call,
    /// Siri, an audio system reset or a recorder failure. The file so far is complete.
    var onInterruption: (() -> Void)? { get set }
    func requestMicrophonePermission() async -> Bool
    func startRecording() throws -> URL
    /// Stops and completes the file. The audio session stays active until `endSession()`.
    func stopRecording()
    /// Lets other apps' audio resume. Call once nothing is using the microphone.
    func endSession()
    func deleteRecording(at url: URL)
}

@MainActor
@Observable
final class AudioService: NSObject, AudioRecording, AVAudioRecorderDelegate {
    // MARK: - Properties

    private(set) var isRecording = false
    private(set) var currentRecordingURL: URL?
    private(set) var currentAmplitude: Float = 0.0
    private(set) var audioError: AudioError?
    private(set) var permissionStatus: PermissionStatus = .notDetermined

    @ObservationIgnored var onInterruption: (() -> Void)?

    private var audioRecorder: AVAudioRecorder?
    private let audioSession = AVAudioSession.sharedInstance()
    @ObservationIgnored private var amplitudeTimer: Timer?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    // MARK: - Permission Status

    enum PermissionStatus {
        case notDetermined
        case granted
        case denied

        init(from recordPermission: AVAudioSession.RecordPermission) {
            switch recordPermission {
            case .granted:
                self = .granted
            case .denied:
                self = .denied
            case .undetermined:
                self = .notDetermined
            @unknown default:
                self = .notDetermined
            }
        }
    }

    // MARK: - Initialization

    override init() {
        permissionStatus = PermissionStatus(from: AVAudioSession.sharedInstance().recordPermission)
        super.init()
        observeInterruptions()
    }

    deinit {
        amplitudeTimer?.invalidate()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Interruptions

    private func observeInterruptions() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] notification in
                guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: rawType) == .began else { return }
                MainActor.assumeIsolated {
                    self?.captureWasInterrupted()
                }
            },
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.captureWasInterrupted()
                }
            },
            // Unplugging a headset normally moves recording to the built-in microphone.
            // If it stopped the recorder instead, treat it like any other interruption.
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let recorder = self.audioRecorder, !recorder.isRecording else { return }
                    self.captureWasInterrupted()
                }
            },
            // An M4A file can only be played once the recorder has closed it, so without
            // this the recording would be lost when the user swipes the app away.
            center.addObserver(
                forName: UIApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.audioRecorder?.stop()
                }
            },
        ]
    }

    private func captureWasInterrupted() {
        guard isRecording else { return }
        finishCapture()
        onInterruption?()
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        recorderDidEnd(recorder)
    }

    /// Also called after our own `stopRecording()`, which `captureWasInterrupted` ignores.
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        recorderDidEnd(recorder)
    }

    private nonisolated func recorderDidEnd(_ recorder: AVAudioRecorder) {
        let ended = ObjectIdentifier(recorder)
        Task { @MainActor in
            guard self.audioRecorder.map(ObjectIdentifier.init) == ended else { return }
            self.captureWasInterrupted()
        }
    }

    // MARK: - Audio Session Configuration

    func configureAudioSession() throws {
        try audioSession.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.defaultToSpeaker]
        )
        try audioSession.setActive(true)
    }

    // MARK: - Microphone Permission

    func requestMicrophonePermission() async -> Bool {
        if audioSession.recordPermission == .granted {
            permissionStatus = .granted
            return true
        }

        let granted = await AVAudioApplication.requestRecordPermission()
        permissionStatus = granted ? .granted : .denied
        return granted
    }

    // MARK: - Recording URL Generation

    func generateRecordingURL() -> URL {
        let documentsDirectory = URL.documentsDirectory

        let uuid = UUID().uuidString
        let timestamp = Int(Date().timeIntervalSince1970)
        let fileName = "locus_\(uuid)_\(timestamp).\(AppConstants.Audio.fileExtension)"

        return documentsDirectory.appendingPathComponent(fileName)
    }

    // MARK: - Recorder Preparation

    func prepareRecorder() throws -> URL {
        let url = generateRecordingURL()

        do {
            try configureAudioSession()
        } catch {
            audioError = .sessionConfigurationFailed(error.localizedDescription)
            throw AudioError.sessionConfigurationFailed(error.localizedDescription)
        }

        do {
            audioRecorder = try AVAudioRecorder(
                url: url,
                settings: AppConstants.Audio.recorderSettings
            )
            audioRecorder?.delegate = self
            audioRecorder?.prepareToRecord()
            currentRecordingURL = url
            return url
        } catch {
            audioError = .recorderCreationFailed(error.localizedDescription)
            throw AudioError.recorderCreationFailed(error.localizedDescription)
        }
    }

    // MARK: - Recording Controls

    @discardableResult
    func startRecording() throws -> URL {
        guard permissionStatus == .granted else {
            audioError = .microphonePermissionDenied
            throw AudioError.microphonePermissionDenied
        }

        let url = try prepareRecorder()

        guard let recorder = audioRecorder else {
            audioError = .recordingFailed("Recorder not available")
            throw AudioError.recordingFailed("Recorder not available")
        }

        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            // Happens during a phone call, or when another app holds the microphone.
            audioRecorder = nil
            deleteRecording(at: url)
            endSession()
            audioError = .recordingFailed("The recorder did not start")
            throw AudioError.recordingFailed("The recorder did not start")
        }
        isRecording = true

        startAmplitudeTimer()

        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        return url
    }

    func stopRecording() {
        guard isRecording else { return }
        finishCapture()

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    /// Encrypting the file is left to `RecordViewModel`: it has to wait until the
    /// recording has been transcribed, and must not happen for a discarded one.
    private func finishCapture() {
        isRecording = false
        audioRecorder?.stop()
        audioRecorder = nil
        stopAmplitudeTimer()
        currentAmplitude = 0.0
    }

    func endSession() {
        guard !isRecording else { return }
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Amplitude Metering

    private func startAmplitudeTimer() {
        stopAmplitudeTimer()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateAmplitude()
            }
        }
        // `.common` keeps the level moving while the user scrolls the transcription.
        RunLoop.main.add(timer, forMode: .common)
        amplitudeTimer = timer
    }

    private func stopAmplitudeTimer() {
        amplitudeTimer?.invalidate()
        amplitudeTimer = nil
    }

    private func updateAmplitude() {
        guard let recorder = audioRecorder, recorder.isRecording else {
            currentAmplitude = 0.0
            return
        }

        recorder.updateMeters()

        // averagePower returns dB in range [-160, 0]. Normalize to [0, 1].
        let power = recorder.averagePower(forChannel: 0)
        let minDb: Float = -60.0
        let normalizedPower = max(0.0, (power - minDb) / (-minDb))
        currentAmplitude = normalizedPower
    }

    // MARK: - Cleanup

    func deleteRecording(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Error Types

    // Must conform to Error — every `throw AudioError.…` in this file failed to
    // compile without it.
    enum AudioError: Error, Equatable {
        case microphonePermissionDenied
        case sessionConfigurationFailed(String)
        case recorderCreationFailed(String)
        case recordingFailed(String)

        var localizedDescription: String {
            switch self {
            case .microphonePermissionDenied:
                String(localized: "Microphone access has been denied. Please enable it in Settings to record voice notes.")
            case .sessionConfigurationFailed(let message):
                String(localized: "Failed to configure audio session: \(message)")
            case .recorderCreationFailed(let message):
                String(localized: "Failed to create audio recorder: \(message)")
            case .recordingFailed(let message):
                String(localized: "Recording failed: \(message)")
            }
        }
    }
}
