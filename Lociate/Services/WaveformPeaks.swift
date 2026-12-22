import AVFoundation
import Foundation

/// Measures how loud a recording is over time, for drawing its waveform.
enum WaveformPeaks {
    /// - Returns: `count` values from 0 to 1, where 1 is the loudest part. Empty if the
    ///   file holds no audio.
    static func measure(_ url: URL, count: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let total = Int(file.length)
        guard total > 0, count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384)
        else { return [] }

        var collector = PeakCollector(sampleCount: total, count: count)
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            collector.append(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
        }
        return collector.normalized()
    }
}

/// Reduces a stream of samples to a fixed number of peaks.
struct PeakCollector {
    private let samplesPerPeak: Int
    private var peaks: [Float]
    private var position = 0

    init(sampleCount: Int, count: Int) {
        samplesPerPeak = max(1, (sampleCount + count - 1) / max(1, count))
        peaks = Array(repeating: 0, count: max(0, count))
    }

    mutating func append(_ samples: some Sequence<Float>) {
        for sample in samples {
            let index = position / samplesPerPeak
            position += 1
            guard index < peaks.count else { return }
            peaks[index] = max(peaks[index], abs(sample))
        }
    }

    /// Scaled so the loudest is 1. A quiet recording should still show its shape, but
    /// pure silence stays flat.
    func normalized() -> [Float] {
        guard let loudest = peaks.max(), loudest > 0.001 else { return peaks.map { _ in 0 } }
        return peaks.map { $0 / loudest }
    }
}
