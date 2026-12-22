import AVFoundation
import CoreLocation
import Foundation
import SwiftData
import UIKit

@MainActor
@Observable
final class RecordViewModel {
    // MARK: - State

    private(set) var isRecording = false
    private(set) var isPreparing = false
    private(set) var isSaving = false
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var errorMessage: String?
    private(set) var didSaveLocus = false
    private(set) var didReachMaxDuration = false

    var transcription: String {
        transcriptionService.transcription
    }

    var amplitude: Float {
        audioService.currentAmplitude
    }

    var currentLocation: CLLocation? {
        locationService.currentLocation
    }

    /// Set when a premium feature is blocked; drives the upgrade prompt.
    private(set) var blockedFeature: BlockedFeature?

    // MARK: - Dependencies

    private let locationService: any LocationProviding
    private let audioService: any AudioRecording
    private let transcriptionService: any LiveTranscribing
    private let geocodingService: ReverseGeocodingService
    private let subscriptionService: SubscriptionService
    private let modelContext: ModelContext
    private let repository: LocusRepository

    /// True when the recording replaces an existing note's audio, which the free tier's
    /// note limit does not apply to.
    private let isReplacement: Bool

    // MARK: - Private State

    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var durationTimer: Timer?
    @ObservationIgnored private var audioEngine: AVAudioEngine?

    // MARK: - Initialization

    /// - Parameter subscriptionService: The app's instance. A new one would always report
    ///   the free tier.
    init(
        modelContext: ModelContext,
        subscriptionService: SubscriptionService,
        locationService: any LocationProviding,
        audioService: (any AudioRecording)? = nil,
        transcriptionService: (any LiveTranscribing)? = nil,
        isReplacement: Bool = false
    ) {
        self.modelContext = modelContext
        self.repository = LocusRepository(modelContext: modelContext)
        self.subscriptionService = subscriptionService
        self.locationService = locationService
        self.audioService = audioService ?? AudioService()
        self.transcriptionService = transcriptionService ?? TranscriptionService()
        self.geocodingService = ReverseGeocodingService()
        self.isReplacement = isReplacement
    }

    deinit {
        durationTimer?.invalidate()
    }

    // MARK: - Recording Flow

    func startRecording() async {
        guard !isRecording, !isPreparing else { return }

        // Check free tier loci limit
        if !isReplacement,
           !TierEnforcement.canCreateLocus(tier: subscriptionService.currentTier, modelContext: modelContext) {
            blockedFeature = .lociLimit
            return
        }

        isPreparing = true
        errorMessage = nil

        // Validate microphone permission
        let micGranted = await audioService.requestMicrophonePermission()
        guard micGranted else {
            isPreparing = false
            errorMessage = String(localized: "Microphone access is required to record voice notes. Please enable it in Settings.")
            return
        }

        // Validate location permission
        guard locationService.isAuthorized else {
            isPreparing = false
            errorMessage = String(localized: "Location access is required to pin voice notes. Please enable it in Settings.")
            return
        }

        // Request transcription permission (non-blocking — recording works without it)
        await transcriptionService.requestTranscriptionPermission()

        // Start audio recording
        do {
            let url = try audioService.startRecording()
            recordingURL = url
        } catch {
            isPreparing = false
            errorMessage = String(localized: "Failed to start recording. Please try again.")
            return
        }

        // Start live transcription if available
        if transcriptionService.isAvailable {
            do {
                let engine = AVAudioEngine()
                audioEngine = engine
                try transcriptionService.startLiveTranscription(audioEngine: engine)
            } catch {
                // Transcription failure is non-fatal — recording continues
                audioEngine = nil
            }
        }

        isPreparing = false
        isRecording = true
        recordingDuration = 0
        startDurationTimer()
        AnalyticsService.shared.trackRecordingStarted()
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Recording started"))
    }

    /// What a finished recording produced: the audio file, its transcription, and where
    /// it was captured.
    struct RecordingResult {
        let url: URL
        let transcription: String
        let coordinate: CLLocationCoordinate2D
    }

    /// Stops recording and returns the audio URL, transcription text, and captured coordinate.
    /// Returns `nil` if recording was not active or location is unavailable.
    func stopRecording() async -> RecordingResult? {
        guard isRecording else { return nil }

        UIAccessibility.post(notification: .announcement, argument: String(localized: "Recording stopped"))

        // Stop services
        audioService.stopRecording()
        transcriptionService.stopLiveTranscription()
        stopDurationTimer()

        if let engine = audioEngine {
            engine.stop()
            audioEngine = nil
        }

        isRecording = false

        guard let url = recordingURL else { return nil }

        // Capture final transcription — if live transcription was empty, try file-based
        var finalTranscription = transcription
        if finalTranscription.isEmpty, transcriptionService.isAvailable {
            finalTranscription = (try? await transcriptionService.transcribeFile(url: url)) ?? ""
        }

        // Capture coordinate
        guard let coordinate = currentLocation?.coordinate else {
            errorMessage = String(localized: "Unable to determine your location. The voice note was saved but may not have an accurate position.")
            return RecordingResult(
                url: url,
                transcription: finalTranscription,
                coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0)
            )
        }

        return RecordingResult(url: url, transcription: finalTranscription, coordinate: coordinate)
    }

    /// Cancels an in-progress recording and deletes the audio file.
    func cancelRecording() {
        guard isRecording else { return }

        audioService.stopRecording()
        transcriptionService.stopLiveTranscription()
        stopDurationTimer()

        if let engine = audioEngine {
            engine.stop()
            audioEngine = nil
        }

        if let url = recordingURL {
            audioService.deleteRecording(at: url)
        }

        isRecording = false
        recordingDuration = 0
        recordingURL = nil
        errorMessage = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func clearBlockedFeature() {
        blockedFeature = nil
    }

    // MARK: - Save Flow

    /// Saves a recorded locus to SwiftData, reverse geocodes its location, auto-categorizes
    /// the transcription, refreshes geofences, and fires a success haptic.
    ///
    /// US-177: Geocoding and keyword categorization now run off the main actor with a
    /// 2-second timeout on geocoding; if the network is slow, the locus is saved
    /// immediately with a nil locationName and the name is patched in a follow-up task.
    func saveLocus(
        audioURL: URL,
        transcription: String,
        coordinate: CLLocationCoordinate2D,
        category: LocusCategory,
        isShared: Bool,
        householdId: UUID? = nil,
        createdByName: String? = nil
    ) async {
        isSaving = true

        // US-177: Bounded reverse geocode, so a slow network never blocks the save by
        // more than 2s. The lookup itself keeps running and fills the name in later.
        let geocoder = geocodingService
        let lookup = Task { try? await geocoder.reverseGeocode(coordinate) }
        let locationName = await Self.value(of: lookup, within: .seconds(2))

        // US-177: Keyword categorization runs off the main actor.
        let finalCategory: LocusCategory
        if category == .general {
            finalCategory = await Task.detached(priority: .userInitiated) {
                AICategoryService.categorize(transcription: transcription)
            }.value
        } else {
            finalCategory = category
        }

        // Create and insert Locus into SwiftData
        let locus = Locus(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            locationName: locationName,
            audioFileURL: audioURL.lastPathComponent,
            transcription: InputSanitizer.sanitizeTranscription(transcription),
            category: finalCategory,
            isShared: isShared,
            createdByName: isShared ? createdByName.map { InputSanitizer.sanitizeDisplayName($0) } : nil,
            householdId: isShared ? householdId : nil
        )

        do {
            try repository.create(locus)
        } catch {
            isSaving = false
            errorMessage = String(localized: "Failed to save voice note. Please try again.")
            return
        }

        // US-177: The note is saved without a place name; add it when the lookup ends.
        if locationName == nil {
            let locusID = locus.id
            let repository = repository
            Task {
                guard let lateName = await lookup.value else { return }
                // Failing leaves the note without a name, which the UI already handles.
                try? repository.setLocationName(lateName, forLocusWithID: locusID)
            }
        }

        // Success haptic
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)

        AnalyticsService.shared.trackRecordingCompleted()
        AnalyticsService.shared.trackLocusCreated(category: finalCategory.rawValue)

        isSaving = false
        didSaveLocus = true
    }

    /// Waits for `lookup`, but no longer than `timeout`.
    ///
    /// Not a task group: a group waits for all its children before returning, and
    /// CoreLocation's geocoder ignores cancellation, so the deadline would not hold.
    private static func value(of lookup: Task<String?, Never>, within timeout: Duration) async -> String? {
        let (results, continuation) = AsyncStream.makeStream(of: String?.self)
        Task { continuation.yield(await lookup.value) }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            continuation.yield(nil)
        }
        defer { deadline.cancel() }
        for await first in results {
            return first
        }
        return nil
    }

    // MARK: - Duration Timer

    private func startDurationTimer() {
        stopDurationTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.durationTimerFired()
            }
        }
        // `.common` keeps the clock running while the user scrolls the transcription.
        RunLoop.main.add(timer, forMode: .common)
        durationTimer = timer
    }

    private func durationTimerFired() {
        guard isRecording else { return }
        recordingDuration += 1

        // Auto-stop at max duration
        if recordingDuration >= AppConstants.maxRecordingDurationSeconds {
            didReachMaxDuration = true
        }
    }

    private func stopDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = nil
    }
}
