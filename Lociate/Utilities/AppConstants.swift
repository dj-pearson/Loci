import AVFoundation
import Foundation

enum AppConstants {
    // MARK: - Free Tier Limits
    static let maxFreeLocis = 10

    // MARK: - Geofencing
    static let geofenceRadius: Double = 100.0
    static let maxGeofences = 20

    // MARK: - Household
    static let maxHouseholdMembers = 6
    static let inviteCodeLength = 6

    // MARK: - Recording Limits
    static let maxRecordingDurationSeconds: TimeInterval = 300 // 5 minutes
    static let lowStorageThresholdBytes: Int64 = 100 * 1024 * 1024 // 100 MB

    // MARK: - Session Security (US-145, US-184)
    /// US-184: Reduced from 30 → 7 days. A voice-note + location app with
    /// household sharing is sensitive enough that stale sessions should
    /// expire inside of a week rather than a month.
    static let sessionInactivityTimeoutDays: Int = 7
    static let sessionActivityUpdateIntervalSeconds: TimeInterval = 300 // 5 minutes

    // MARK: - Audio Format
    enum Audio {
        static let formatID = kAudioFormatMPEG4AAC
        static let sampleRate: Double = 44100.0
        static let numberOfChannels: Int = 1
        static let bitRate = 64000
        static let fileExtension = "m4a"
        /// While recording. See `RecordingCompressor`.
        static let captureExtension = "caf"
        /// Every kind of recording the app may have on disk.
        static let allExtensions: Set = [fileExtension, captureExtension]

        /// Uncompressed, about 5 MB a minute, for as long as the recording runs.
        static var recorderSettings: [String: Any] {
            [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: numberOfChannels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
        }

        static var compressedSettings: [String: Any] {
            [
                AVFormatIDKey: formatID,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: numberOfChannels,
                AVEncoderBitRateKey: bitRate,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
        }
    }
}
