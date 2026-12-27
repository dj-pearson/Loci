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
    /// Stops listening and waits briefly for the last words.
    func finishLiveTranscription() async -> LiveTranscript
    /// Stops listening at once and drops whatever is pending.
    func cancelLiveTranscription()
    /// - Parameter url: Plain audio. The recognizer cannot read an encrypted recording.
    func transcribeFile(url: URL) async throws -> String
}

struct LiveTranscript: Equatable, Sendable {
    var text = ""
    /// False when the recognizer stopped early, never confirmed the end, or lost part of
    /// what it had heard. The recorded file then gives a better result.
    var isComplete = false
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
    /// The most text seen in this recording. After a long pause the recognizer can start
    /// over and forget what came before, which shows as the text getting much shorter.
    @ObservationIgnored private var longestLength = 0
    /// How long to wait for the last words, and for a whole file.
    nonisolated private static let finalResultTimeout: Duration = .seconds(2)
    nonisolated private static let fileTimeout: Duration = .seconds(60)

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

    /// Asks from onboarding, next to the microphone, so the first recording does not
    /// open with a speech prompt nobody explained. Does nothing once the user has answered.
    static func requestPermissionIfUndetermined() async {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return }
        _ = await requestAuthorization()
    }

    nonisolated private static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: - Availability

    private func updateAvailability() {
        // Without an on-device model the only alternative is Apple's servers, and voice
        // notes do not leave the phone to be transcribed.
        isAvailable = supportsOnDeviceRecognition
                    && speechRecognizer?.isAvailable ?? false
                    && permissionStatus == .granted
    }

    // MARK: - Recognition Request Configuration

    func configureRecognitionRequest(_ request: SFSpeechRecognitionRequest) {
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true

        if #available(iOS 18.0, *) {
            request.addsPunctuation = true
        }
    }

    // MARK: - Live Streaming Transcription

    func startLiveTranscription(audioEngine: AVAudioEngine) throws {
        guard let recognizer = speechRecognizer, recognizer.isAvailable, supportsOnDeviceRecognition else {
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
        cancelLiveTranscription()

        // Installing a tap with an empty format is a crash, not an error. It happens when
        // another app or a call holds the microphone.
        guard audioEngine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else {
            throw TranscriptionError.audioEngineError(String(localized: "No microphone input"))
        }

        self.audioEngine = audioEngine
        transcription = ""
        longestLength = 0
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
                cancelLiveTranscription()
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
            longestLength = max(longestLength, text.count)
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

    nonisolated private static func startTask(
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
    nonisolated private static func installTap(
        on inputNode: AVAudioInputNode,
        feeding request: SFSpeechAudioBufferRecognitionRequest
    ) {
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    func finishLiveTranscription() async -> LiveTranscript {
        // A result or failure before we asked for the end means it stopped listening early.
        let stoppedEarly = !isTranscribing
        stopListening()
        recognitionRequest?.endAudio()

        let current = generation
        let deadline = ContinuousClock.now + Self.finalResultTimeout
        while isTranscribing, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            // Cancelled, or a new recording started, while waiting.
            guard current == generation else { return LiveTranscript() }
        }

        let transcript = LiveTranscript(
            text: transcription,
            isComplete: isFinal && !stoppedEarly && transcription.count * 2 >= longestLength
        )
        cancelLiveTranscription()
        return transcript
    }

    func cancelLiveTranscription() {
        generation += 1
        stopListening()
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isTranscribing = false
    }

    /// Everything the microphone delivered has already been passed on, so stopping the
    /// engine loses nothing. The recognizer keeps working on it.
    private func stopListening() {
        guard let engine = audioEngine else { return }
        // Remove the tap before stopping the engine
        if engine.inputNode.numberOfInputs > 0 {
            engine.inputNode.removeTap(onBus: 0)
        }
        engine.stop()
        audioEngine = nil
    }

    // MARK: - File Transcription

    func transcribeFile(url: URL) async throws -> String {
        guard let recognizer = speechRecognizer, recognizer.isAvailable, supportsOnDeviceRecognition else {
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
        // Nobody sees partial results for a file.
        request.shouldReportPartialResults = false

        return try await Self.recognizeFile(with: recognizer, request: request)
    }

    nonisolated private static func recognizeFile(
        with recognizer: SFSpeechRecognizer,
        request: SFSpeechURLRecognitionRequest
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let outcome = RecognitionOutcome { continuation.resume(with: $0) }
            let task = recognizer.recognitionTask(with: request) { result, error in
                outcome.receive(
                    text: result?.bestTranscription.formattedString,
                    isFinal: result?.isFinal ?? false,
                    failure: error?.localizedDescription
                )
            }
            Task {
                try? await Task.sleep(for: fileTimeout)
                guard outcome.giveUp() else { return }
                task.cancel()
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

/// Turns the recognizer's callbacks into one result.
///
/// It can report an error after a final result, and resuming a continuation twice is a
/// crash, so only the first outcome counts.
final class RecognitionOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var finish: ((Result<String, any Error>) -> Void)?

    init(finish: @escaping (Result<String, any Error>) -> Void) {
        self.finish = finish
    }

    func receive(text: String?, isFinal: Bool, failure: String?) {
        if let failure {
            complete(.failure(TranscriptionService.TranscriptionError.recognitionFailed(failure)))
        } else if isFinal, let text {
            complete(.success(text))
        }
    }

    /// Ends the wait with an error. Returns false if there was already an outcome.
    func giveUp() -> Bool {
        complete(.failure(TranscriptionService.TranscriptionError.recognitionFailed("Timed out")))
    }

    @discardableResult
    private func complete(_ result: Result<String, any Error>) -> Bool {
        lock.lock()
        let finish = finish
        self.finish = nil
        lock.unlock()
        finish?(result)
        return finish != nil
    }
}
