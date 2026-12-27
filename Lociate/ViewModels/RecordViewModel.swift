import AVFoundation
import CoreLocation
import Foundation
import SwiftData
import UIKit

@MainActor
@Observable
final class RecordViewModel: Identifiable {
    // MARK: - State

    private(set) var isRecording = false
    private(set) var isPreparing = false
    /// True from the end of capture until the recording is transcribed and encrypted.
    private(set) var isFinishing = false
    private(set) var isSaving = false
    private(set) var recordingDuration: TimeInterval = 0
    private(set) var errorMessage: String?
    private(set) var didSaveLocus = false
    /// The recording waiting for the user to save or discard it.
    private(set) var finishedRecording: RecordingResult?
    /// Why the last capture ended, when it was not the user's doing.
    private(set) var stopReason: StopReason = .user
    /// True when `errorMessage` is about a permission only the Settings app can change.
    private(set) var errorNeedsSettings = false

    var transcription: String {
        transcriptionService.transcription
    }

    var amplitude: Float {
        audioService.currentAmplitude
    }

    /// False when speech cannot be recognized on this phone. Recording still works.
    var isTranscriptionAvailable: Bool {
        transcriptionService.isAvailable
    }

    /// Where a note recorded now would go, as far as is known. For display only.
    var expectedCoordinate: CLLocationCoordinate2D? {
        pinnedCoordinate ?? locationService.currentLocation?.coordinate
    }

    var isLocationAuthorized: Bool {
        locationService.isAuthorized
    }

    /// Whether closing the screen now would lose something.
    var hasUnsavedWork: Bool {
        isRecording || isPreparing || isFinishing || isSaving || finishedRecording != nil
    }

    enum StopReason {
        case user
        /// The recording reached the longest length allowed.
        case limit
        /// A phone call, or another app taking the microphone.
        case interrupted
    }

    /// Set when the plan does not allow another note. The screen then opens the paywall.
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

    /// The place the user chose on the map, if they did.
    let pinnedCoordinate: CLLocationCoordinate2D?

    private let drafts: RecordingDraftStore
    private let maxDuration: TimeInterval
    private let encryptRecording: @Sendable (URL) throws -> Void

    // MARK: - Private State

    /// The recording on disk that no note owns yet. Whoever clears this has either given
    /// the file to a note or deleted it.
    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var draft: RecordingDraft?
    @ObservationIgnored private var durationTimer: Timer?
    @ObservationIgnored private var isClosed = false

    // MARK: - Initialization

    /// - Parameter subscriptionService: The app's instance. A new one would always report
    ///   the free tier.
    init(
        modelContext: ModelContext,
        subscriptionService: SubscriptionService,
        locationService: any LocationProviding,
        audioService: (any AudioRecording)? = nil,
        transcriptionService: (any LiveTranscribing)? = nil,
        isReplacement: Bool = false,
        pinnedCoordinate: CLLocationCoordinate2D? = nil,
        drafts: RecordingDraftStore = RecordingDraftStore(),
        maxDuration: TimeInterval = AppConstants.maxRecordingDurationSeconds,
        encryptRecording: @escaping @Sendable (URL) throws -> Void = { try AudioEncryptionService.encryptFile(at: $0) }
    ) {
        self.modelContext = modelContext
        self.repository = LocusRepository(modelContext: modelContext)
        self.subscriptionService = subscriptionService
        self.locationService = locationService
        self.audioService = audioService ?? AudioService()
        self.transcriptionService = transcriptionService ?? TranscriptionService()
        self.geocodingService = ReverseGeocodingService()
        self.isReplacement = isReplacement
        self.pinnedCoordinate = pinnedCoordinate
        self.drafts = drafts
        self.maxDuration = maxDuration
        self.encryptRecording = encryptRecording
        self.audioService.onInterruption = { [weak self] in
            Task { await self?.stopRecording(reason: .interrupted) }
        }
    }

    deinit {
        durationTimer?.invalidate()
    }

    // MARK: - Screen Lifetime

    /// A re-recording keeps the note's place, and a pin chosen on the map needs no GPS.
    private var needsFix: Bool {
        !isReplacement && pinnedCoordinate == nil
    }

    /// Call when the recording screen appears. GPS runs from here until `close()`, so a
    /// good fix is usually ready by the time the user has finished speaking.
    func open() {
        isClosed = false
        if needsFix {
            locationService.startPreciseUpdates()
        }
    }

    /// Call when the recording screen goes away, however that happened. Nothing may keep
    /// recording without a screen, and no file may stay behind without a note.
    func close() {
        isClosed = true
        locationService.stopPreciseUpdates()
        if !isSaving {
            discardRecording()
        }
    }

    // MARK: - Recording Flow

    func startRecording() async {
        guard !isRecording, !isPreparing, !isFinishing, recordingURL == nil else { return }

        // Check free tier loci limit
        if !isReplacement,
           !TierEnforcement.canCreateLocus(tier: subscriptionService.currentTier, modelContext: modelContext) {
            blockedFeature = .lociLimit
            return
        }

        isPreparing = true
        clearError()
        stopReason = .user

        // Validate microphone permission
        let micGranted = await audioService.requestMicrophonePermission()
        guard micGranted else {
            isPreparing = false
            errorMessage = String(localized: "Microphone access is required to record voice notes. Please enable it in Settings.")
            errorNeedsSettings = true
            return
        }

        // Location is not required: without it the user places the pin afterwards.

        // Request transcription permission (non-blocking — recording works without it)
        await transcriptionService.requestTranscriptionPermission()

        // The screen may have been closed while a permission prompt was up.
        guard !isClosed else {
            isPreparing = false
            return
        }

        // Start audio recording
        do {
            let url = try audioService.startRecording()
            recordingURL = url
            saveDraft(for: url)
        } catch {
            isPreparing = false
            errorMessage = String(localized: "Failed to start recording. Please try again.")
            return
        }

        // Start live transcription if available
        if transcriptionService.isAvailable {
            do {
                try transcriptionService.startLiveTranscription(audioEngine: AVAudioEngine())
            } catch {
                // Not fatal: the file is transcribed when the recording ends.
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
        /// Nil when there was no fix good enough to pin a note to.
        let coordinate: CLLocationCoordinate2D?
        let recordedAt: Date
    }

    /// Stops recording, then transcribes and encrypts the file. The result also appears in
    /// `finishedRecording`. Nil if nothing was being recorded or it was discarded meanwhile.
    ///
    /// The order matters. The recognizer can only read the file while it is plain audio,
    /// and nothing may be encrypted before it is certain the user has not discarded it.
    @discardableResult
    func stopRecording(reason: StopReason = .user) async -> RecordingResult? {
        guard isRecording, let url = recordingURL else { return nil }

        isRecording = false
        isFinishing = true
        stopReason = reason
        stopDurationTimer()
        audioService.stopRecording()
        UIAccessibility.post(notification: .announcement, argument: String(localized: "Recording stopped"))

        // Look for a fix while transcribing, so the user waits for the slower of the two.
        let fix = Task { await findCoordinate() }
        let transcript = await finishTranscription(of: url)
        audioService.endSession()
        let coordinate = await fix.value

        return await finish(url, transcription: transcript, coordinate: coordinate)
    }

    /// Picks up a recording that an earlier launch left behind.
    func recover(_ draft: RecordingDraft, in directory: URL = .documentsDirectory) async {
        guard recordingURL == nil else { return }
        let url = directory.appendingPathComponent(draft.fileName)
        recordingURL = url
        self.draft = draft
        isFinishing = true

        let transcript = transcriptionService.isAvailable ? await transcribeStoredFile(url) : ""
        // Not the current location: the user may be somewhere else by now.
        let coordinate = draft.latitude.flatMap { latitude in
            draft.longitude.map { CLLocationCoordinate2D(latitude: latitude, longitude: $0) }
        }
        _ = await finish(url, transcription: transcript, coordinate: coordinate)
    }

    private func finish(
        _ url: URL,
        transcription: String,
        coordinate: CLLocationCoordinate2D?
    ) async -> RecordingResult? {
        // The recording was discarded while it was being transcribed.
        guard recordingURL == url, let url = await compress(url) else { return nil }

        if !AudioEncryptionService.isFileEncrypted(at: url) {
            let encrypt = encryptRecording
            do {
                try await Task.detached(priority: .userInitiated) { try encrypt(url) }.value
            } catch {
                // The recording is intact, only not encrypted. The next launch tries again.
                CrashReportingService.capture(error, context: ["operation": "encrypt_recording"])
            }
        }
        guard recordingURL == url else {
            // Discarded during encryption, which has just written the file back.
            audioService.deleteRecording(at: url)
            return nil
        }

        let result = RecordingResult(
            url: url,
            transcription: transcription,
            coordinate: coordinate,
            recordedAt: draft?.startedAt ?? Date()
        )
        isFinishing = false
        finishedRecording = result
        return result
    }

    /// Replaces what the recorder wrote with the M4A a note keeps.
    ///
    /// - Returns: Nil if the recording was discarded meanwhile or could not be converted.
    private func compress(_ url: URL) async -> URL? {
        guard url.pathExtension == AppConstants.Audio.captureExtension else { return url }
        let result = await Task.detached(priority: .userInitiated) {
            Result { try RecordingCompressor.compress(url) }
        }.value
        guard recordingURL == url else {
            if case .success(let file) = result {
                audioService.deleteRecording(at: file)
            }
            return nil
        }

        switch result {
        case .success(let file):
            // The draft first, so that a crash here still finds one of the two.
            if var draft {
                draft.fileName = file.lastPathComponent
                self.draft = draft
                drafts.save(draft)
                drafts.remove(fileName: url.lastPathComponent)
            }
            recordingURL = file
            audioService.deleteRecording(at: url)
            return file
        case .failure(RecordingCompressor.CompressionError.empty):
            discardRecording()
            errorMessage = String(localized: "Nothing was recorded. Please try again.")
            return nil
        case .failure(let error):
            CrashReportingService.capture(error, context: ["operation": "compress_recording"])
            // The draft stays, and so does the file: the next launch offers it again.
            recordingURL = nil
            draft = nil
            isFinishing = false
            errorMessage = String(localized: "Your recording could not be prepared. Free up some space on your iPhone, then reopen Lociate.")
            return nil
        }
    }

    /// Deletes the recording, whether it is being made, being processed or waiting to be saved.
    func discardRecording() {
        if isRecording {
            audioService.stopRecording()
        }
        if isRecording || isFinishing {
            transcriptionService.cancelLiveTranscription()
            audioService.endSession()
        }
        stopDurationTimer()

        if let url = recordingURL {
            audioService.deleteRecording(at: url)
        }
        releaseRecording()

        isRecording = false
        isFinishing = false
        finishedRecording = nil
        recordingDuration = 0
        stopReason = .user
        clearError()
    }

    /// Call when a note has taken over the file.
    func releaseRecording() {
        if let url = recordingURL {
            drafts.remove(fileName: url.lastPathComponent)
        }
        recordingURL = nil
        draft = nil
    }

    /// Reports that the note could not take over the recording. It is kept for another try.
    func reportSaveFailure() {
        errorMessage = String(localized: "Failed to save voice note. Please try again.")
    }

    // MARK: - Finishing Steps

    private func findCoordinate() async -> CLLocationCoordinate2D? {
        if let pinnedCoordinate { return pinnedCoordinate }
        guard needsFix else { return nil }
        return await locationService.waitForPinnableFix(upTo: .seconds(5))?.coordinate
    }

    private func finishTranscription(of url: URL) async -> String {
        guard transcriptionService.isAvailable else { return "" }
        let live = await transcriptionService.finishLiveTranscription()
        if live.isComplete, !live.text.isEmpty { return live.text }

        // The live text is missing or cut short. Take the file's, unless that got less.
        let fromFile = await transcribeStoredFile(url)
        return fromFile.count >= live.text.count ? fromFile : live.text
    }

    /// An empty result means no transcription, which the user can add by hand.
    private func transcribeStoredFile(_ url: URL) async -> String {
        guard recordingURL == url else { return "" }
        do {
            guard AudioEncryptionService.isFileEncrypted(at: url) else {
                return try await transcriptionService.transcribeFile(url: url)
            }
            let copy = try AudioEncryptionService.decryptFileForPlayback(at: url)
            defer { AudioEncryptionService.releaseTempFile(at: copy) }
            return try await transcriptionService.transcribeFile(url: copy)
        } catch {
            return ""
        }
    }

    // MARK: - Draft

    private func saveDraft(for url: URL) {
        let draft = RecordingDraft(
            fileName: url.lastPathComponent,
            startedAt: Date(),
            latitude: pinnedCoordinate?.latitude,
            longitude: pinnedCoordinate?.longitude
        )
        self.draft = draft
        drafts.save(draft)
        addLocationToDraft()
    }

    private func addLocationToDraft() {
        guard needsFix, var draft, draft.latitude == nil,
              let coordinate = locationService.pinnableFix?.coordinate else { return }
        draft.latitude = coordinate.latitude
        draft.longitude = coordinate.longitude
        self.draft = draft
        drafts.save(draft)
    }

    func clearError() {
        errorMessage = nil
        errorNeedsSettings = false
    }

    func clearBlockedFeature() {
        blockedFeature = nil
    }

    // MARK: - Category

    /// False on the free plan, where the user picks every category.
    var suggestsCategories: Bool {
        TierEnforcement.canUseAI(tier: subscriptionService.currentTier)
    }

    func suggestedCategory(for transcription: String) -> LocusCategory {
        AICategoryService.categorize(transcription: transcription, tier: subscriptionService.currentTier)
    }

    // MARK: - Save Flow

    /// Saves a recorded locus to SwiftData, reverse geocodes its location, refreshes
    /// geofences, and fires a success haptic.
    ///
    /// US-177: Geocoding runs off the main actor with a 2-second timeout; if the network is
    /// slow, the locus is saved immediately with a nil locationName and the name is patched
    /// in a follow-up task.
    ///
    /// - Parameter category: Saved as it is. The review sheet has already suggested one, so
    ///   `.general` here is the user's choice.
    func saveLocus(
        audioURL: URL,
        transcription: String,
        coordinate: CLLocationCoordinate2D,
        category: LocusCategory,
        sharing: LocusRepository.Sharing = .off
    ) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let recordedAt = finishedRecording?.recordedAt ?? Date()

        // US-177: Bounded reverse geocode, so a slow network never blocks the save by
        // more than 2s. The lookup itself keeps running and fills the name in later.
        let geocoder = geocodingService
        let lookup = Task { try? await geocoder.reverseGeocode(coordinate) }
        let locationName = await Self.value(of: lookup, within: .seconds(2))

        // Create and insert Locus into SwiftData
        let locus = Locus(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            locationName: locationName,
            audioFileURL: audioURL.lastPathComponent,
            transcription: InputSanitizer.sanitizeTranscription(transcription),
            category: category,
            createdAt: recordedAt
        )

        do {
            try repository.create(locus, sharing: sharing)
        } catch {
            reportSaveFailure()
            return
        }
        releaseRecording()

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
        AnalyticsService.shared.trackLocusCreated(category: category.rawValue)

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
        addLocationToDraft()

        if recordingDuration >= maxDuration {
            Task { await stopRecording(reason: .limit) }
        }
    }

    private func stopDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = nil
    }
}
