import AVFoundation
import CoreLocation
import SwiftData
import XCTest

@testable import Lociate

@MainActor
private final class StubRecorder: AudioRecording {
    var currentAmplitude: Float = 0
    private(set) var startedOnMainThread = false
    private(set) var isRecording = false

    func requestMicrophonePermission() async -> Bool { true }

    func startRecording() throws -> URL {
        startedOnMainThread = Thread.isMainThread
        isRecording = true
        return URL(fileURLWithPath: "/tmp/stub.m4a")
    }

    func stopRecording() { isRecording = false }
    func deleteRecording(at url: URL) {}
}

@MainActor
private final class StubTranscriber: LiveTranscribing {
    var transcription = ""
    var isAvailable = false

    func requestTranscriptionPermission() async -> Bool { false }
    func startLiveTranscription(audioEngine: AVAudioEngine) throws {}
    func stopLiveTranscription() {}
    func transcribeFile(url: URL) async throws -> String { "" }
}

@MainActor
private final class StubLocation: LocationProviding {
    var currentLocation: CLLocation? = CLLocation(latitude: 40, longitude: -111)
    var isAuthorized = true
}

/// US-272: recording started on a background thread, where its timer never fired.
final class RecordViewModelTests: XCTestCase {
    @MainActor
    private func makeViewModel(
        _ container: ModelContainer,
        recorder: StubRecorder,
        isReplacement: Bool = false
    ) -> RecordViewModel {
        RecordViewModel(
            modelContext: container.mainContext,
            subscriptionService: SubscriptionService(),
            locationService: StubLocation(),
            audioService: recorder,
            transcriptionService: StubTranscriber(),
            isReplacement: isReplacement
        )
    }

    @MainActor
    func testDurationAdvancesWhileRecording() async throws {
        let container = try TestSupport.makeContainer()
        let recorder = StubRecorder()
        let viewModel = makeViewModel(container, recorder: recorder)

        await viewModel.startRecording()
        XCTAssertTrue(viewModel.isRecording)
        XCTAssertTrue(recorder.startedOnMainThread)

        try await TestSupport.wait(for: { viewModel.recordingDuration >= 2 }, "The timer never fired")

        viewModel.cancelRecording()
        XCTAssertFalse(viewModel.isRecording)
        XCTAssertFalse(recorder.isRecording)
    }

    @MainActor
    func testFreeLimitBlocksNewNotesButNotReRecording() async throws {
        let container = try TestSupport.makeContainer()
        for index in 0..<AppConstants.maxFreeLocis {
            container.mainContext.insert(Locus(latitude: 1, longitude: 2, audioFileURL: "\(index).m4a"))
        }
        try container.mainContext.save()

        let blocked = makeViewModel(container, recorder: StubRecorder())
        await blocked.startRecording()
        XCTAssertFalse(blocked.isRecording)
        XCTAssertEqual(blocked.blockedFeature, .lociLimit)

        let replacement = makeViewModel(container, recorder: StubRecorder(), isReplacement: true)
        await replacement.startRecording()
        XCTAssertTrue(replacement.isRecording)
        replacement.cancelRecording()
    }
}
