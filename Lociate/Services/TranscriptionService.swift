import AVFoundation
import Foundation
import Speech

/// What `RecordViewModel` needs from speech recognition.
@MainActor
protocol LiveTranscribing: AnyObject {
    var transcription: String { get }
    var isAvailable: Bool { get }
    @discardableResult
    func requestTranscriptionPermission() async -> Bool
    func startLiveTranscription(audioEngine: AVAudioEngine) throws
    func stopLiveTranscription()
    func transcribeFile(url: URL) async throws -> String
}

/// Speech calls back on its own queues. Every closure handed to the framework is made in a
/// `nonisolated static` function so none of them can touch this class's state directly;
/// results come back through the main queue, in order.
@MainActor
@Observable
final class TranscriptionService: LiveTranscribing {
    // MARK: - Properties

    private(set) var isAvailable = false
    private(set) var permissionStatus: PermissionStatus = .notDetermined
    private(set) var transcriptionError: TranscriptionError?
    private(set) var transcription: String = ""
    private(set) var isFinal = false
    private(set) var isTranscribing = false

    private let speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine: AVAudioEngine?
    /// Counts recordings, so a late result from a stopped one is not mixed into the next.
    @ObservationIgnored private var generation = 0

    private var supportsOnDeviceRecognition: Bool {
        speechRecognizer?.supportsOnDeviceRecognition ?? false
    }

    // MARK: - Permission Status

    enum PermissionStatus {
        case notDetermined
        case granted
        case denied
        case restricted

        init(from status: SFSpeechRecognizerAuthorizationStatus) {
            switch status {
            case .authorized:
                self = .granted
            case .denied:
                self = .denied
            case .restricted:
                self = .restricted
            case .notDetermined:
                self = .notDetermined
            @unknown default:
                self = .notDetermined
            }
        }
    }

    // MARK: - Initialization

    init(locale: Locale = .current) {
        speechRecognizer = SFSpeechRecognizer(locale: locale)
        permissionStatus = PermissionStatus(from: SFSpeechRecognizer.authorizationStatus())
        updateAvailability()
    }

    // MARK: - Permission

    func requestTranscriptionPermission() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized {
            permissionStatus = .granted
            updateAvailability()
            return true
        }

        let status = await Self.requestAuthorization()
        permissionStatus = PermissionStatus(from: status)
        updateAvailability()
        return status == .authorized
    }

    private nonisolated static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: - Availability

    private func updateAvailability() {
        isAvailable = speechRecognizer?.isAvailable ?? false
                    && permissionStatus == .granted
    }

    // MARK: - Recognition Request Configuration

    func configureRecognitionRequest(_ request: SFSpeechRecognitionRequest) {
        if supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        } else {
            // Fallback to server recognition when on-device is unavailable
            request.requiresOnDeviceRecognition = false
        }

        request.shouldReportPartialResults = true

        if #available(iOS 18.0, *) {
            request.addsPunctuation = true
        }
    }

    // MARK: - Live Streaming Transcription

    func startLiveTranscription(audioEngine: AVAudioEngine) throws {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            let error = TranscriptionError.recognizerUnavailable
            transcriptionError = error
            throw error
        }

        guard permissionStatus == .granted else {
            let error = TranscriptionError.permissionDenied
            transcriptionError = error
            throw error
        }

        // Cancel any existing task
        stopLiveTranscription()

        self.audioEngine = audioEngine
        transcription = ""
        isFinal = false
        transcriptionError = nil

        let request = SFSpeechAudioBufferRecognitionRequest()
        configureRecognitionRequest(request)
        request.shouldReportPartialResults = true
        recognitionRequest = request

        let generation = generation
        recognitionTask = Self.startTask(with: recognizer, request: request) { [weak self] update in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.apply(update, from: generation)
                }
            }
        }

        // Install audio tap on the input node
        Self.installTap(on: audioEngine.inputNode, feeding: request)

        if !audioEngine.isRunning {
            do {
                try audioEngine.start()
            } catch {
                stopLiveTranscription()
                let engineError = TranscriptionError.audioEngineError(error.localizedDescription)
                transcriptionError = engineError
                throw engineError
            }
        }

        isTranscribing = true
    }

    private struct RecognitionUpdate: Sendable {
        var text: String?
        var isFinal = false
        var failure: String?
    }

    private func apply(_ update: RecognitionUpdate, from generation: Int) {
        guard generation == self.generation else { return }

        if let text = update.text {
            transcription = text
            isFinal = update.isFinal
            if update.isFinal {
                isTranscribing = false
            }
        }
        if let failure = update.failure {
            transcriptionError = .recognitionFailed(failure)
            isTranscribing = false
        }
    }

    private nonisolated static func startTask(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechRecognitionRequest,
        onUpdate: @escaping @Sendable (RecognitionUpdate) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            var update = RecognitionUpdate()
            if let result {
                update.text = result.bestTranscription.formattedString
                update.isFinal = result.isFinal
            }
            if let error {
                // 216 is how the framework reports our own cancel, not a failure.
                let nsError = error as NSError
                if !(nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 216) {
                    update.failure = error.localizedDescription
                }
            }
            onUpdate(update)
        }
    }

    /// The tap runs on the audio thread, so it holds the request itself and nothing else.
    private nonisolated static func installTap(
        on inputNode: AVAudioInputNode,
        feeding request: SFSpeechAudioBufferRecognitionRequest
    ) {
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    func stopLiveTranscription() {
        generation += 1

        // Remove the tap before stopping the engine
        if let engine = audioEngine, engine.inputNode.numberOfInputs > 0 {
            engine.inputNode.removeTap(onBus: 0)
        }

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        audioEngine = nil
        isTranscribing = false
    }

    // MARK: - File Transcription

    func transcribeFile(url: URL) async throws -> String {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            let error = TranscriptionError.recognizerUnavailable
            transcriptionError = error
            throw error
        }

        guard permissionStatus == .granted else {
            let error = TranscriptionError.permissionDenied
            transcriptionError = error
            throw error
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        configureRecognitionRequest(request)

        return try await Self.recognizeFile(with: recognizer, request: request)
    }

    private nonisolated static func recognizeFile(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechURLRecognitionRequest
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            // The framework can report an error after a final result. Resuming a
            // continuation twice is a crash, so only the first outcome counts.
            let once = OnceFlag()
            recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    guard once.claim() else { return }
                    continuation.resume(throwing: TranscriptionError.recognitionFailed(error.localizedDescription))
                } else if let result, result.isFinal {
                    guard once.claim() else { return }
                    continuation.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }

    // MARK: - Error Types

    enum TranscriptionError: Error, Equatable {
        case recognizerUnavailable
        case permissionDenied
        case recognitionFailed(String)
        case audioEngineError(String)

        var localizedDescription: String {
            switch self {
            case .recognizerUnavailable:
                String(localized: "Speech recognition is not available on this device.")
            case .permissionDenied:
                String(localized: "Speech recognition permission has been denied. Please enable it in Settings.")
            case .recognitionFailed(let message):
                String(localized: "Speech recognition failed: \(message)")
            case .audioEngineError(let message):
                String(localized: "Audio engine error: \(message)")
            }
        }
    }
}

/// Lets exactly one caller through.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isClaimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isClaimed else { return false }
        isClaimed = true
        return true
    }
}
