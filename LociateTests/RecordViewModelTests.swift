import AVFoundation
import CoreLocation
import SwiftData
import XCTest

@testable import Lociate

/// Writes real files, so tests can check what is left on disk.
@MainActor
private final class StubRecorder: AudioRecording {
    /// Enough of an M4A header to count as plain audio.
    static let audio = Data([0, 0, 0, 0x20]) + Data("ftypM4A ".utf8)

    let directory: URL
    var currentAmplitude: Float = 0
    var onInterruption: (() -> Void)?
    private(set) var startedOnMainThread = false
    private(set) var isRecording = false
    private(set) var recordings: [URL] = []

    init(directory: URL) {
        self.directory = directory
    }

    func requestMicrophonePermission() async -> Bool { true }

    func startRecording() throws -> URL {
        startedOnMainThread = Thread.isMainThread
        let url = directory.appendingPathComponent("\(recordings.count).m4a")
        try Self.audio.write(to: url)
        isRecording = true
        recordings.append(url)
        return url
    }

    func stopRecording() { isRecording = false }
    func endSession() {}

    func deleteRecording(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    func interrupt() {
        isRecording = false
        onInterruption?()
    }
}

@MainActor
private final class StubTranscriber: LiveTranscribing {
    var transcription = ""
    var isAvailable = false
    var live = LiveTranscript()
    var fileText = ""
    /// What the file held when it was transcribed.
    private(set) var transcribedData: [Data] = []

    func requestTranscriptionPermission() async -> Bool { isAvailable }
    func startLiveTranscription(audioEngine: AVAudioEngine) throws {}
    func finishLiveTranscription() async -> LiveTranscript { live }
    func cancelLiveTranscription() {}

    func transcribeFile(url: URL) async throws -> String {
        transcribedData.append(try Data(contentsOf: url))
        return fileText
    }
}

@MainActor
private final class StubLocation: LocationProviding {
    var currentLocation: CLLocation? = CLLocation(latitude: 40, longitude: -111)
    var pinnableFix: CLLocation?
    var isAuthorized = true
    private(set) var isPrecise = false

    init(pinnableFix: CLLocation? = CLLocation(latitude: 40, longitude: -111)) {
        self.pinnableFix = pinnableFix
    }

    func startPreciseUpdates() { isPrecise = true }
    func stopPreciseUpdates() { isPrecise = false }
}

final class RecordViewModelTests: XCTestCase {
    /// A view model with everything it depends on replaced.
    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let recorder: StubRecorder
        let transcriber = StubTranscriber()
        let location: StubLocation
        let drafts: RecordingDraftStore
        let viewModel: RecordViewModel

        init(
            location: StubLocation? = nil,
            container: ModelContainer? = nil,
            isReplacement: Bool = false,
            pinnedCoordinate: CLLocationCoordinate2D? = nil,
            maxDuration: TimeInterval = 300,
            encrypt: @escaping @Sendable (URL) throws -> Void = { try Data("encrypted".utf8).write(to: $0) }
        ) throws {
            let container = try container ?? TestSupport.makeContainer()
            self.container = container
            let location = location ?? StubLocation()
            self.location = location
            recorder = StubRecorder(directory: try TestSupport.makeDirectory())
            drafts = RecordingDraftStore(defaults: try TestSupport.makeDefaults())
            viewModel = RecordViewModel(
                modelContext: container.mainContext,
                subscriptionService: SubscriptionService(),
                locationService: location,
                audioService: recorder,
                transcriptionService: transcriber,
                isReplacement: isReplacement,
                pinnedCoordinate: pinnedCoordinate,
                drafts: drafts,
                maxDuration: maxDuration,
                encryptRecording: encrypt
            )
        }

        var filesLeft: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: recorder.directory.path)) ?? []).sorted()
        }

        func save(_ result: RecordViewModel.RecordingResult, at coordinate: CLLocationCoordinate2D) async {
            await viewModel.saveLocus(
                audioURL: result.url,
                transcription: result.transcription,
                coordinate: coordinate,
                category: .home,
                isShared: false
            )
        }
    }

    /// US-272: recording started on a background thread, where its timer never fired.
    @MainActor
    func testDurationAdvancesWhileRecording() async throws {
        let fixture = try Fixture()
        let viewModel = fixture.viewModel

        await viewModel.startRecording()
        XCTAssertTrue(viewModel.isRecording)
        XCTAssertTrue(fixture.recorder.startedOnMainThread)

        try await TestSupport.wait(for: { viewModel.recordingDuration >= 2 }, "The timer never fired")

        viewModel.discardRecording()
        XCTAssertFalse(viewModel.isRecording)
        XCTAssertFalse(fixture.recorder.isRecording)
    }

    @MainActor
    func testFreeLimitBlocksNewNotesButNotReRecording() async throws {
        let container = try TestSupport.makeContainer()
        for index in 0..<AppConstants.maxFreeLocis {
            container.mainContext.insert(Locus(latitude: 1, longitude: 2, audioFileURL: "\(index).m4a"))
        }
        try container.mainContext.save()

        let blocked = try Fixture(container: container)
        await blocked.viewModel.startRecording()
        XCTAssertFalse(blocked.viewModel.isRecording)
        XCTAssertEqual(blocked.viewModel.blockedFeature, .lociLimit)

        let replacement = try Fixture(container: container, isReplacement: true)
        await replacement.viewModel.startRecording()
        XCTAssertTrue(replacement.viewModel.isRecording)
        replacement.viewModel.discardRecording()
    }

    // MARK: - US-283: where the note goes

    @MainActor
    func testUsesThePinnableFixAndNotTheLastKnownPlace() async throws {
        let fixture = try Fixture(location: StubLocation(pinnableFix: CLLocation(latitude: 41, longitude: -112)))
        await fixture.viewModel.startRecording()
        let result = await fixture.viewModel.stopRecording()
        XCTAssertEqual(result?.coordinate?.latitude, 41)
        XCTAssertEqual(result?.coordinate?.longitude, -112)
    }

    @MainActor
    func testWithoutLocationTheRecordingIsKeptAndAsksForAPin() async throws {
        let location = StubLocation(pinnableFix: nil)
        location.isAuthorized = false
        let fixture = try Fixture(location: location)
        await fixture.viewModel.startRecording()
        XCTAssertNil(fixture.viewModel.errorMessage)

        await fixture.viewModel.stopRecording()

        let result = try XCTUnwrap(fixture.viewModel.finishedRecording)
        XCTAssertNil(result.coordinate)
        XCTAssertEqual(fixture.filesLeft, ["0.m4a"])

        await fixture.save(result, at: CLLocationCoordinate2D(latitude: 10, longitude: 20))
        let saved = try XCTUnwrap(try fixture.container.mainContext.fetch(FetchDescriptor<Locus>()).first)
        XCTAssertEqual(saved.latitude, 10)
        XCTAssertEqual(saved.createdAt, result.recordedAt)
    }

    @MainActor
    func testPinChosenOnTheMapNeedsNoGPS() async throws {
        let place = CLLocationCoordinate2D(latitude: 10, longitude: 20)
        let fixture = try Fixture(location: StubLocation(pinnableFix: nil), pinnedCoordinate: place)
        fixture.viewModel.open()
        XCTAssertFalse(fixture.location.isPrecise)
        await fixture.viewModel.startRecording()
        let result = await fixture.viewModel.stopRecording()
        XCTAssertEqual(result?.coordinate?.latitude, 10)
    }

    @MainActor
    func testGPSRunsOnlyWhileTheScreenIsOpen() throws {
        let fixture = try Fixture()
        XCTAssertFalse(fixture.location.isPrecise)
        fixture.viewModel.open()
        XCTAssertTrue(fixture.location.isPrecise)
        fixture.viewModel.close()
        XCTAssertFalse(fixture.location.isPrecise)
    }

    // MARK: - US-283: nothing left behind

    @MainActor
    func testDiscardingAFinishedRecordingDeletesIt() async throws {
        let fixture = try Fixture()
        await fixture.viewModel.startRecording()
        await fixture.viewModel.stopRecording()
        XCTAssertEqual(fixture.drafts.all.count, 1)

        fixture.viewModel.discardRecording()

        XCTAssertEqual(fixture.filesLeft, [])
        XCTAssertTrue(fixture.drafts.all.isEmpty)
        XCTAssertNil(fixture.viewModel.finishedRecording)
    }

    @MainActor
    func testClosingTheScreenStopsAndDeletes() async throws {
        let fixture = try Fixture()
        await fixture.viewModel.startRecording()
        fixture.viewModel.close()
        XCTAssertFalse(fixture.recorder.isRecording)
        XCTAssertEqual(fixture.filesLeft, [])
        XCTAssertTrue(fixture.drafts.all.isEmpty)
    }

    @MainActor
    func testClosingWhileFinishingLeavesNoFile() async throws {
        // No fix ever comes, so finishing is still waiting for one when the screen closes.
        let fixture = try Fixture(location: StubLocation(pinnableFix: nil))
        await fixture.viewModel.startRecording()
        let finishing = Task { await fixture.viewModel.stopRecording() }
        try await TestSupport.wait(for: { fixture.viewModel.isFinishing })

        fixture.viewModel.close()

        let result = await finishing.value
        XCTAssertNil(result)
        XCTAssertNil(fixture.viewModel.finishedRecording)
        XCTAssertEqual(fixture.filesLeft, [])
    }

    @MainActor
    func testSavedRecordingSurvivesClosing() async throws {
        let fixture = try Fixture()
        await fixture.viewModel.startRecording()
        await fixture.viewModel.stopRecording()
        let result = try XCTUnwrap(fixture.viewModel.finishedRecording)
        await fixture.save(result, at: CLLocationCoordinate2D(latitude: 1, longitude: 2))
        XCTAssertTrue(fixture.viewModel.didSaveLocus)

        fixture.viewModel.close()

        XCTAssertEqual(fixture.filesLeft, ["0.m4a"])
        XCTAssertTrue(fixture.drafts.all.isEmpty)
    }

    // MARK: - US-284: transcribe first, then encrypt

    @MainActor
    func testFileIsTranscribedBeforeItIsEncrypted() async throws {
        let fixture = try Fixture()
        fixture.transcriber.isAvailable = true
        fixture.transcriber.live = LiveTranscript(text: "half", isComplete: false)
        fixture.transcriber.fileText = "half and the rest"
        await fixture.viewModel.startRecording()
        let result = await fixture.viewModel.stopRecording()

        XCTAssertEqual(fixture.transcriber.transcribedData, [StubRecorder.audio])
        XCTAssertEqual(result?.transcription, "half and the rest")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result?.url)), Data("encrypted".utf8))
    }

    @MainActor
    func testCompleteLiveTextNeedsNoSecondPass() async throws {
        let fixture = try Fixture()
        fixture.transcriber.isAvailable = true
        fixture.transcriber.live = LiveTranscript(text: "all of it", isComplete: true)
        await fixture.viewModel.startRecording()
        let result = await fixture.viewModel.stopRecording()
        XCTAssertEqual(result?.transcription, "all of it")
        XCTAssertTrue(fixture.transcriber.transcribedData.isEmpty)
    }

    @MainActor
    func testFailedEncryptionKeepsTheRecording() async throws {
        let fixture = try Fixture(encrypt: { _ in throw TestFailure() })
        await fixture.viewModel.startRecording()
        let result = await fixture.viewModel.stopRecording()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result?.url)), StubRecorder.audio)
    }

    // MARK: - US-285: endings the user did not choose

    @MainActor
    func testInterruptionKeepsThePartialRecording() async throws {
        let fixture = try Fixture()
        await fixture.viewModel.startRecording()

        fixture.recorder.interrupt()

        try await TestSupport.wait(for: { fixture.viewModel.finishedRecording != nil })
        XCTAssertFalse(fixture.viewModel.isRecording)
        XCTAssertFalse(fixture.viewModel.isFinishing)
        XCTAssertEqual(fixture.viewModel.stopReason, .interrupted)
        XCTAssertEqual(fixture.filesLeft, ["0.m4a"])
    }

    @MainActor
    func testSecondRecordingAlsoStopsAtTheLimit() async throws {
        XCTAssertEqual(AppConstants.maxRecordingDurationSeconds, 300)
        let fixture = try Fixture(maxDuration: 1)
        for take in 1...2 {
            await fixture.viewModel.startRecording()
            XCTAssertTrue(fixture.viewModel.isRecording)
            try await TestSupport.wait(for: { fixture.viewModel.finishedRecording != nil }, "Take \(take) never stopped")
            XCTAssertEqual(fixture.viewModel.stopReason, .limit)
            // Record Again.
            fixture.viewModel.discardRecording()
        }
        XCTAssertEqual(fixture.filesLeft, [])
    }

    // MARK: - US-285: recovery at the next launch

    @MainActor
    func testRecordingCutOffByTerminationCanBeSaved() async throws {
        let first = try Fixture()
        await first.viewModel.startRecording()
        // The process ends here: nothing is stopped, discarded or saved.

        let findings = RecordingRecovery.inspect(first.drafts, in: first.recorder.directory) { _ in .playable }
        let draft = try XCTUnwrap(findings.recoverable.first)
        XCTAssertEqual(draft.latitude, 40)

        // The user is elsewhere by the next launch.
        let second = try Fixture(location: StubLocation(pinnableFix: CLLocation(latitude: 5, longitude: 5)))
        await second.viewModel.recover(draft, in: first.recorder.directory)
        let result = try XCTUnwrap(second.viewModel.finishedRecording)
        XCTAssertEqual(result.coordinate?.latitude, 40)
        // Dates pass through JSON, which rounds them.
        XCTAssertEqual(
            result.recordedAt.timeIntervalSince1970, draft.startedAt.timeIntervalSince1970, accuracy: 0.001
        )
    }

    @MainActor
    func testUnplayableLeftoverIsReportedAndRemoved() throws {
        let directory = try TestSupport.makeDirectory()
        let store = RecordingDraftStore(defaults: try TestSupport.makeDefaults())
        for name in ["damaged.m4a", "locked.m4a"] {
            try StubRecorder.audio.write(to: directory.appendingPathComponent(name))
            store.save(RecordingDraft(fileName: name, startedAt: Date()))
        }
        store.save(RecordingDraft(fileName: "gone.m4a", startedAt: Date()))

        let findings = RecordingRecovery.inspect(store, in: directory) {
            $0.lastPathComponent == "damaged.m4a" ? .damaged : .unknown
        }

        XCTAssertEqual(findings, .init(recoverable: [], lostCount: 1))
        // A key that cannot be read now may be readable later, so that file stays.
        XCTAssertEqual(store.all.map(\.fileName), ["locked.m4a"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["locked.m4a"])
    }
}
