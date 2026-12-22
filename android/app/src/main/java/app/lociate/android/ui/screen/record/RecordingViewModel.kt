package app.lociate.android.ui.screen.record

import android.content.Context
import android.os.SystemClock
import androidx.annotation.VisibleForTesting
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.di.ApplicationScope
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AICategoryService
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.service.LocationService
import app.lociate.android.service.RecordingDraft
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.service.RecordingForegroundService
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.util.AppConstants
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.HapticManager
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import java.time.Instant
import java.util.UUID
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import timber.log.Timber

/** Where the note will be pinned (US-317). */
sealed interface PinState {
    data object Finding : PinState

    /** No position. The recording is kept while the user retries or picks a place. */
    data object Unavailable : PinState

    data class Ready(
        val latitude: Double,
        val longitude: Double,
        /** Too coarse to say which building, so the user is told. */
        val isApproximate: Boolean = false
    ) : PinState
}

/** Something the user should know about the recording. */
enum class RecordingNotice {
    START_FAILED,
    TOO_SHORT,
    TIME_LIMIT,
    ENDED_BY_CALL,
    RECOVERED,
    SAVE_FAILED,

    /** US-328: the free plan is full. */
    LIMIT_REACHED
}

/**
 * Records a note and holds it until it is saved or discarded.
 *
 * A finished recording is a [RecordingDraft], which is stored, so the only ways to lose one
 * are [discardRecording] and saving it.
 */
@HiltViewModel
class RecordingViewModel @Inject constructor(
    private val audioRecorder: AudioRecorderService,
    private val audioPlayer: AudioPlayerService,
    private val speechRecognition: SpeechRecognitionService,
    private val locationService: LocationService,
    private val drafts: RecordingDraftStore,
    private val widgetUpdater: WidgetUpdater,
    private val profileRepository: ProfileRepository,
    householdRepository: HouseholdRepository,
    @ApplicationContext private val appContext: Context,
    @ApplicationScope private val applicationScope: CoroutineScope,
    private val appPermissions: AppPermissions,
    private val locusRepository: LocusRepository,
    private val entitlements: EntitlementRepository,
    private val haptics: HapticManager
) : ViewModel() {

    val isRecording = audioRecorder.isRecording
    val amplitude = audioRecorder.amplitude
    val liveTranscript = speechRecognition.text
    val transcriptionStatus = speechRecognition.status

    private val _elapsedSeconds = MutableStateFlow(0)
    val elapsedSeconds: StateFlow<Int> = _elapsedSeconds.asStateFlow()

    private val _notice = MutableStateFlow<RecordingNotice?>(null)
    val notice: StateFlow<RecordingNotice?> = _notice.asStateFlow()

    // --- The finished recording ---

    private val _draft = MutableStateFlow<RecordingDraft?>(null)

    /** Not null while a finished recording waits to be saved or discarded. */
    val draft: StateFlow<RecordingDraft?> = _draft.asStateFlow()

    private val _pin = MutableStateFlow<PinState>(PinState.Finding)
    val pin: StateFlow<PinState> = _pin.asStateFlow()

    private val _placeName = MutableStateFlow<String?>(null)
    val placeName: StateFlow<String?> = _placeName.asStateFlow()

    private val _transcript = MutableStateFlow("")
    val transcript: StateFlow<String> = _transcript.asStateFlow()

    private val _selectedCategory = MutableStateFlow(LocusCategory.GENERAL)
    val selectedCategory: StateFlow<LocusCategory> = _selectedCategory.asStateFlow()

    private val _suggestedCategory = MutableStateFlow<LocusCategory?>(null)

    /** US-216: null when nothing stood out, or the tier does not include suggestions. */
    val suggestedCategory: StateFlow<LocusCategory?> = _suggestedCategory.asStateFlow()

    /** The household to offer sharing with. Any member may share, whatever their own tier. */
    val householdName: StateFlow<String?>

    private val household = householdRepository.household
        .stateIn(viewModelScope, SharingStarted.Eagerly, null)

    private val _isShared = MutableStateFlow(false)
    val isShared: StateFlow<Boolean> = _isShared.asStateFlow()

    private val _isSaving = MutableStateFlow(false)
    val isSaving: StateFlow<Boolean> = _isSaving.asStateFlow()

    val isPlaying = audioPlayer.isPlaying
    val playbackPosition = audioPlayer.currentPosition
    val playbackDuration = audioPlayer.duration

    val hasMicrophonePermission: Boolean get() = appPermissions.hasMicrophone
    val hasLocationPermission: Boolean get() = appPermissions.hasLocation

    /** Milliseconds that only go forward; a clock change must not end a recording. */
    @VisibleForTesting
    internal var clock: () -> Long = SystemClock::elapsedRealtime

    private var ticker: Job? = null
    private var locating: Job? = null
    private var naming: Job? = null
    private var transcribing: Job? = null
    private var audioPath: String? = null
    private var recordedAt = 0L

    /** Once the user has chosen or typed something, nothing automatic may replace it. */
    private var userChoseCategory = false
    private var userEditedTranscript = false

    init {
        householdName = household.map { it?.name }
            .stateIn(viewModelScope, SharingStarted.Eagerly, null)
        viewModelScope.launch {
            audioRecorder.stopRequests.collect {
                if (isRecording.value) stopRecording(automaticStopReason())
            }
        }
        viewModelScope.launch { recoverDraft() }
    }

    /** A new location grant can make geofences possible, and nothing else would notice. */
    fun onLocationGranted() {
        GeofenceRegistrationWorker.enqueue(appContext)
    }

    private val activeNotes = locusRepository.observeOwnActiveCount()
        .stateIn(viewModelScope, SharingStarted.Eagerly, null)

    private fun isAtLimit(count: Int?): Boolean =
        count != null && count >= entitlements.tier.value.maxLoci

    // --- Recording ---

    fun startRecording() {
        // A draft that is still waiting would be overwritten.
        if (isRecording.value || _draft.value != null) return
        // Before the recording, so that nobody speaks for minutes and then cannot save.
        if (isAtLimit(activeNotes.value)) {
            _notice.value = RecordingNotice.LIMIT_REACHED
            return
        }
        // Or the microphone would pick up the note that is playing.
        audioPlayer.stop()

        audioPath = audioRecorder.startRecording().getOrElse {
            _notice.value = RecordingNotice.START_FAILED
            haptics.failed()
            return
        }
        haptics.recordingStarted()
        recordedAt = System.currentTimeMillis()
        resetDraftState()
        RecordingForegroundService.start(appContext)
        findLocation()
        speechRecognition.startListening()
        ticker = viewModelScope.launch { watchRecording() }
    }

    /** Runs the timer and the meter, and ends a recording that cannot usefully go on. */
    private suspend fun watchRecording() {
        val startedAt = clock()
        while (true) {
            audioRecorder.updateAmplitude()
            // The recording matters more than the transcript if only one can be had.
            if (audioRecorder.isSilenced) speechRecognition.giveUp()

            val elapsed = clock() - startedAt
            _elapsedSeconds.value = (elapsed / 1000).toInt()
            automaticStopReason(elapsed)?.let {
                stopRecording(it)
                return
            }
            delay(TICK_MS)
        }
    }

    private fun automaticStopReason(elapsed: Long = 0): RecordingNotice? = when {
        elapsed >= AppConstants.MAX_RECORDING_MS -> RecordingNotice.TIME_LIMIT
        audioRecorder.isInterruptedByCall -> RecordingNotice.ENDED_BY_CALL
        else -> null
    }

    /** @param reason why it ended, when the user did not end it. */
    fun stopRecording(reason: RecordingNotice? = null) {
        if (!isRecording.value) return
        ticker?.cancel()

        val path = audioRecorder.stopRecording()
        audioPath = null
        if (path == null) {
            // Nothing usable was captured and the file is gone, so there is nothing to save.
            speechRecognition.close()
            locating?.cancel()
            _notice.value = RecordingNotice.TOO_SHORT
            haptics.failed()
            return
        }

        haptics.recordingStopped()
        _notice.value = reason
        _transcript.value = speechRecognition.text.value
        updateDraft(newDraft(path))
        transcribing = viewModelScope.launch {
            val final = speechRecognition.finish()
            if (!userEditedTranscript) {
                _transcript.value = final
                _draft.value?.let { updateDraft(it.copy(transcript = final)) }
            }
            suggestCategory()
        }
    }

    private fun newDraft(path: String): RecordingDraft {
        val ready = _pin.value as? PinState.Ready
        return RecordingDraft(
            audioPath = path,
            transcript = speechRecognition.text.value,
            latitude = ready?.latitude,
            longitude = ready?.longitude,
            isApproximate = ready?.isApproximate == true,
            recordedAt = recordedAt
        )
    }

    private fun updateDraft(draft: RecordingDraft) {
        _draft.value = draft
        drafts.save(draft)
    }

    /** Offers a recording from an earlier session that was neither saved nor discarded. */
    private suspend fun recoverDraft() {
        val stored = drafts.load() ?: return
        if (isRecording.value || _draft.value != null) return
        _draft.value = stored
        _transcript.value = stored.transcript
        _notice.value = RecordingNotice.RECOVERED
        if (stored.latitude != null && stored.longitude != null) {
            _pin.value =
                PinState.Ready(stored.latitude, stored.longitude, stored.isApproximate)
            findPlaceName(stored.latitude, stored.longitude)
        } else {
            // The user may be somewhere else by now, so this is theirs to decide.
            _pin.value = PinState.Unavailable
        }
        suggestCategory()
    }

    private fun resetDraftState() {
        locating?.cancel()
        naming?.cancel()
        transcribing?.cancel()
        _notice.value = null
        _draft.value = null
        _pin.value = PinState.Finding
        _placeName.value = null
        _transcript.value = ""
        _selectedCategory.value = LocusCategory.GENERAL
        _suggestedCategory.value = null
        _isShared.value = false
        _elapsedSeconds.value = 0
        userChoseCategory = false
        userEditedTranscript = false
    }

    // --- Place ---

    /** Pins the note to where the device is now. Also the retry after a failed attempt. */
    fun findLocation() {
        locating?.cancel()
        _pin.value = PinState.Finding
        locating = viewModelScope.launch {
            val fix = locationService.currentLocation()
            if (fix == null) {
                _pin.value = PinState.Unavailable
                return@launch
            }
            setPin(
                PinState.Ready(
                    fix.latitude,
                    fix.longitude,
                    isApproximate = !fix.hasAccuracy() || fix.accuracy > APPROXIMATE_METERS
                )
            )
        }
    }

    /** Pins the note to a place the user picked on the map. */
    fun pinTo(latitude: Double, longitude: Double) {
        locating?.cancel()
        setPin(PinState.Ready(latitude, longitude))
    }

    /** Where to open the map picker: the pin, else the last place this device was seen. */
    fun mapStart(): Pair<Double, Double>? =
        (_pin.value as? PinState.Ready)?.let { it.latitude to it.longitude }
            ?: widgetUpdater.lastRecordedLocation()

    private fun setPin(ready: PinState.Ready) {
        _pin.value = ready
        _draft.value?.let {
            updateDraft(
                it.copy(
                    latitude = ready.latitude,
                    longitude = ready.longitude,
                    isApproximate = ready.isApproximate
                )
            )
        }
        findPlaceName(ready.latitude, ready.longitude)
    }

    private fun findPlaceName(latitude: Double, longitude: Double) {
        naming?.cancel()
        _placeName.value = null
        naming = viewModelScope.launch {
            _placeName.value = locationService.reverseGeocode(latitude, longitude)
        }
    }

    // --- Review ---

    fun editTranscript(text: String) {
        userEditedTranscript = true
        _transcript.value = text
        _draft.value?.let { updateDraft(it.copy(transcript = text)) }
    }

    fun selectCategory(category: LocusCategory) {
        _selectedCategory.value = category
        userChoseCategory = true
    }

    fun setShared(shared: Boolean) {
        _isShared.value = shared
    }

    fun playPause() {
        val path = _draft.value?.audioPath ?: return
        when {
            audioPlayer.isPlaying.value -> audioPlayer.pause()
            audioPlayer.currentPosition.value > 0 -> audioPlayer.resume()
            else -> audioPlayer.play(path)
        }
    }

    /**
     * US-216: preselects a category from the final transcript, so what the screen shows as
     * selected is what gets saved. Partial text would keep changing the choice.
     */
    private fun suggestCategory() {
        val suggestion = AICategoryService.categorize(_transcript.value, entitlements.tier.value)
            .takeIf { it != LocusCategory.GENERAL }
        if (userChoseCategory) return
        _suggestedCategory.value = suggestion
        if (suggestion != null) _selectedCategory.value = suggestion
    }

    /**
     * Saves the note and then calls [onSaved].
     *
     * Nothing is lost when it cannot: without a position the pin becomes
     * [PinState.Unavailable], and after a failure the draft is still there to try again.
     */
    fun saveLocus(onSaved: () -> Unit) {
        if (_draft.value == null || _isSaving.value) return
        _isSaving.value = true
        _notice.value = null

        viewModelScope.launch {
            try {
                // Both are bounded: a fix by its timeout, the last words by theirs.
                transcribing?.join()
                locating?.join()
                val pin = _pin.value as? PinState.Ready
                if (pin == null) {
                    _pin.value = PinState.Unavailable
                    return@launch
                }
                if (isAtLimit(locusRepository.observeOwnActiveCount().first())) {
                    // The recording stays, so it can be saved once there is room for it.
                    _notice.value = RecordingNotice.LIMIT_REACHED
                    return@launch
                }
                val draft = _draft.value ?: return@launch
                val locus = buildLocus(draft, pin, profile())
                locusRepository.save(locus)
                haptics.saved()
                finishSave(locus)
                onSaved()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Timber.e(e, "Could not save the note")
                _notice.value = RecordingNotice.SAVE_FAILED
                haptics.failed()
            } finally {
                _isSaving.value = false
            }
        }
    }

    private fun buildLocus(
        draft: RecordingDraft,
        pin: PinState.Ready,
        profile: UserProfileEntity?
    ): Locus {
        val sharedWith = household.value?.takeIf { _isShared.value }
        return Locus(
            id = UUID.fromString(draft.id),
            latitude = pin.latitude,
            longitude = pin.longitude,
            locationName = _placeName.value,
            audioFilePath = draft.audioPath,
            transcription = _transcript.value.trim(),
            category = _selectedCategory.value,
            isShared = sharedWith != null,
            householdId = sharedWith?.let { UUID.fromString(it.id) },
            createdByName = profile?.displayName?.takeIf { sharedWith != null },
            ownerUserId = profile?.let { UUID.fromString(it.id) },
            createdAt = Instant.ofEpochMilli(draft.recordedAt)
        )
    }

    /** The note is safe from here on, so nothing in this may wait or fail the save. */
    private fun finishSave(locus: Locus) {
        audioPlayer.stop()
        drafts.clear()
        _draft.value = null

        // On the application's scope, because this screen is about to close.
        applicationScope.launch { widgetUpdater.requestUpdate() }
        if (locus.locationName == null) {
            applicationScope.launch {
                locationService.reverseGeocode(locus.latitude, locus.longitude)
                    ?.let { locusRepository.fillLocationName(locus.id.toString(), it) }
            }
        }
    }

    private suspend fun profile(): UserProfileEntity? = try {
        profileRepository.profile.first()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        Timber.w(e, "Could not read the profile")
        null
    }

    /** Deletes the recording, finished or not. The screen asks first. */
    fun discardRecording() {
        ticker?.cancel()
        val unfinished = if (isRecording.value) audioRecorder.stopRecording() else null
        audioPlayer.stop()
        speechRecognition.close()
        (unfinished ?: _draft.value?.audioPath)?.let(audioRecorder::deleteRecording)
        drafts.clear()
        audioPath = null
        resetDraftState()
    }

    /**
     * The screen is gone for good. A recording still running must not outlive it, because
     * nothing would show that the microphone is on. What was said is kept as a draft.
     */
    override fun onCleared() {
        super.onCleared()
        if (audioPath != null && isRecording.value) {
            audioRecorder.stopRecording()?.let { drafts.save(newDraft(it)) }
        }
        speechRecognition.close()
        audioPlayer.stop()
    }

    private companion object {
        const val TICK_MS = 100L
        const val APPROXIMATE_METERS = 100f
    }
}
