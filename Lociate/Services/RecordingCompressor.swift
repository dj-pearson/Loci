import AVFoundation
import Foundation

/// Turns what the recorder wrote into the M4A a note keeps.
///
/// An M4A file can only be played once it has been closed, so a crash, or iOS ending the
/// app, would lose the whole recording. Uncompressed audio in a CAF file can be played up
/// to the moment it was cut off, so that is what is recorded, and this runs afterwards.
enum RecordingCompressor {
    enum CompressionError: Error {
        /// Stopped before the microphone delivered anything.
        case empty
    }

    /// Leaves `source` as it is. If this fails, nothing is left beside it.
    static func compress(_ source: URL) throws -> URL {
        let input = try AVAudioFile(forReading: source)
        guard input.length > 0 else { throw CompressionError.empty }

        let target = source.deletingPathExtension().appendingPathExtension(AppConstants.Audio.fileExtension)
        try? FileManager.default.removeItem(at: target)
        do {
            try copy(input, to: target)
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    /// A function of its own, because the file is complete once `output` is released.
    private static func copy(_ input: AVAudioFile, to target: URL) throws {
        let format = input.processingFormat
        let output = try AVAudioFile(
            forWriting: target,
            settings: AppConstants.Audio.compressedSettings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw CompressionError.empty
        }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try output.write(from: buffer)
        }
    }
}
