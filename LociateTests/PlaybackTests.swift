import AVFoundation
import XCTest

@testable import Lociate

/// US-285: playback, waveform and recognition results.
final class PlaybackTests: XCTestCase {
    @MainActor
    func testMissingFileIsReported() throws {
        let player = AudioPlayerService()
        player.play(url: try TestSupport.makeDirectory().appendingPathComponent("gone.m4a"))
        XCTAssertEqual(player.playbackError, .missing)
        XCTAssertFalse(player.isPlaying)

        player.play(url: nil)
        XCTAssertEqual(player.playbackError, .missing)
    }

    @MainActor
    func testDamagedFileIsReported() throws {
        let url = try TestSupport.makeDirectory().appendingPathComponent("bad.m4a")
        try Data([0, 0, 0, 0] + Array("ftyp".utf8)).write(to: url)
        let player = AudioPlayerService()
        player.play(url: url)
        XCTAssertEqual(player.playbackError, .unreadable)
        XCTAssertEqual(AudioPlayerService.playability(of: url), .damaged)
    }

    // MARK: - Waveform

    func testPeaksFollowTheSamples() {
        var collector = PeakCollector(sampleCount: 8, count: 4)
        collector.append([0.1, -0.2, 0.4, 0])
        collector.append([0, 0, 0.1, -0.1])
        let peaks = collector.normalized()
        XCTAssertEqual(peaks.count, 4)
        for (peak, expected) in zip(peaks, [0.5, 1, 0, 0.25] as [Float]) {
            XCTAssertEqual(peak, expected, accuracy: 0.001)
        }
    }

    func testSilenceIsFlatAndExtraSamplesAreIgnored() {
        var collector = PeakCollector(sampleCount: 2, count: 2)
        collector.append([0, 0, 1, 1])
        XCTAssertEqual(collector.normalized(), [0, 0])
    }

    // MARK: - Recognition

    /// Resuming a continuation twice is a crash, and the recognizer does call back twice.
    func testFinalResultThenErrorCountsOnce() {
        var results: [String?] = []
        let outcome = RecognitionOutcome { results.append(try? $0.get()) }
        outcome.receive(text: "half", isFinal: false, failure: nil)
        XCTAssertTrue(results.isEmpty)
        outcome.receive(text: "whole", isFinal: true, failure: nil)
        outcome.receive(text: nil, isFinal: false, failure: "stopped")
        XCTAssertFalse(outcome.giveUp())
        XCTAssertEqual(results, ["whole"])
    }
}
