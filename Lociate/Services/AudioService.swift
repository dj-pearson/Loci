import AVFoundation
import Foundation
import UIKit

/// What `RecordViewModel` needs from the recorder. A protocol so recording can be tested
/// without a microphone.
@MainActor
protocol AudioRecording: AnyObject {
    var currentAmplitude: Float { get }
    func requestMicrophonePermission() async -> Bool
    func startRecording() throws -> URL
    func stopRecording()
    func deleteRecording(at url: URL)
}

@MainActor
@Observable
final class AudioService: AudioRecording {
    // MARK: - Properties

    private(set) var isRecording = false
    private(set) var currentRecordingURL: URL?
    private(set) var currentAmplitude: Float = 0.0
    private(set) var audioError: AudioError?
    private(set) var permissionStatus: PermissionStatus = .notDetermined

    private var audioRecorder: AVAudioRecorder?
    private let audioSession = AVAudioSession.sharedInstance()
    @ObservationIgnored private var amplitudeTimer: Timer?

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

    init() {
        permissionStatus = PermissionStatus(from: audioSession.recordPermission)
    }

    deinit {
        amplitudeTimer?.invalidate()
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
        recorder.record()
        isRecording = true

        startAmplitudeTimer()

        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        return url
    }

    func stopRecording() {
        guard isRecording, let recorder = audioRecorder else { return }

        recorder.stop()
        stopAmplitudeTimer()
        isRecording = false
        currentAmplitude = 0.0

        // US-177: Encrypt on a background task so the UI and record sheet animation
        // are not blocked by CryptoKit work (previously a 50–100ms main-thread freeze).
        if let url = currentRecordingURL {
            Task.detached(priority: .utility) {
                try? AudioEncryptionService.encryptFile(at: url)
            }
        }

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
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

    func cleanup() {
        stopAmplitudeTimer()
        audioRecorder?.stop()
        audioRecorder = nil
        isRecording = false
        currentAmplitude = 0.0
        currentRecordingURL = nil
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }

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
