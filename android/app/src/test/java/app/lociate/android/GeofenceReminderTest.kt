package app.lociate.android

import android.Manifest
import android.app.Application
import android.app.NotificationManager
import android.content.Context
import androidx.core.app.NotificationManagerCompat
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.ListenableWorker
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerFactory
import androidx.work.WorkerParameters
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.local.converter.toEntity
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AlertPreferences
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.GeofenceEventHandler
import app.lociate.android.service.GeofenceReconciler
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.GeofenceTarget
import app.lociate.android.service.HeldAlertsWorker
import app.lociate.android.service.LocationService
import app.lociate.android.service.NoteActionReceiver
import app.lociate.android.service.QuietHours
import app.lociate.android.util.AppConstants
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.DeepLinkValidator
import app.lociate.android.widget.WidgetUpdater
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.tasks.Tasks
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import io.mockk.verifyOrder
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-320: which notes are monitored, and which of them may ring. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class GeofenceReminderTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    private val app = ApplicationProvider.getApplicationContext<Application>()
    private val context: Context = app
    private val preferences = inMemoryPreferences()
    private val registry = GeofenceRegistry(preferences)
    private val client = mockk<GeofencingClient> {
        every { addGeofences(any(), any()) } returns Tasks.forResult(null)
        every { removeGeofences(any<List<String>>()) } returns Tasks.forResult(null)
    }
    private val service = GeofenceService(context, client, AppPermissions(context), registry)
    private val repository = mockk<LocusRepository>(relaxed = true) {
        every { observeIsSharedByOther(any()) } returns flowOf(false)
    }
    private val widget = WidgetUpdater(context, preferences)

    /** Quiet hours are off unless a test is about them, or the time of day would matter. */
    private val alerts = AlertSettings(preferences).apply {
        set(AlertPreferences(quietHours = QuietHours(isEnabled = false)))
    }
    private val handler =
        GeofenceEventHandler(context, repository, service, registry, widget, alerts)

    @Before
    fun setUp() {
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        shadowOf(app).grantPermissions(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_BACKGROUND_LOCATION,
            Manifest.permission.POST_NOTIFICATIONS
        )
    }

    private fun note(latitude: Double = 1.0, ageMs: Long = DAY_MS, name: String? = "Main Street") =
        Locus(
            latitude = latitude,
            longitude = 1.0,
            audioFilePath = "/a.m4a",
            locationName = name,
            transcription = "the safe code",
            createdAt = Instant.ofEpochMilli(NOW - ageMs)
        ).also { coEvery { repository.getById(it.id.toString()) } returns it }

    private val Locus.key get() = id.toString()
    private val Locus.target
        get() = GeofenceTarget(key, latitude, longitude, AppConstants.GEOFENCE_RADIUS_METERS)

    private fun notifications() =
        shadowOf(context.getSystemService(NotificationManager::class.java)).allNotifications

    private fun reconcileJobs(): List<WorkInfo> = WorkManager.getInstance(context)
        .getWorkInfosForUniqueWork("loci_geofence_registration").get()

    // --- What is registered ---

    @Test
    fun thePlanRemovesWhatIsGoneAndAddsWhatIsNewOrMoved() {
        val kept = note()
        val moved = note()
        val added = note()
        val registered = mapOf(
            kept.key to kept.target.signature,
            moved.key to moved.target.copy(latitude = 9.0).signature,
            "gone" to "x"
        )
        val plan =
            GeofenceReconciler.plan(registered, listOf(kept.target, moved.target, added.target))
        assertThat(plan.remove).containsExactly("gone")
        assertThat(plan.add).containsExactly(moved.target, added.target)
    }

    @Test
    fun withNoNotesLeftEverythingIsRemoved() = runBlocking {
        val last = note()
        service.reconcile(listOf(last), 1.0, 1.0)
        service.reconcile(emptyList(), 1.0, 1.0)

        verify(exactly = 1) { client.addGeofences(any(), any()) }
        verify(exactly = 1) { client.removeGeofences(listOf(last.key)) }
        assertThat(registry.registered()).isEmpty()
    }

    @Test
    fun anUnchangedListAsksForNothingUntilAndroidDropsIt() = runBlocking {
        val loci = listOf(note())
        service.reconcile(loci, 1.0, 1.0)
        service.reconcile(loci, 1.0, 1.0)
        verify(exactly = 1) { client.addGeofences(any(), any()) }

        registry.assumeLost()
        service.reconcile(loci, 1.0, 1.0)
        verify(exactly = 2) { client.addGeofences(any(), any()) }
    }

    @Test
    fun moreNotesThanSlotsKeepTheNearestAndWatchForTheUserLeaving() = runBlocking {
        val loci = (1..150).map { note(latitude = 1.0 + it * 0.01) }
        val targets = GeofenceReconciler.targets(loci, 1.0, 1.0)

        assertThat(targets).hasSize(AppConstants.MAX_NOTE_GEOFENCES + 1)
        assertThat(targets.map { it.id }).contains(loci.first().key)
        assertThat(targets.map { it.id }).doesNotContain(loci.last().key)
        assertThat(targets.single { it.isRefreshArea }.latitude).isEqualTo(1.0)

        // The user moves to the other end: removals go first, or the limit is exceeded.
        service.reconcile(loci, 1.0, 1.0)
        service.reconcile(loci, 2.5, 1.0)
        verifyOrder {
            client.addGeofences(any(), any())
            client.removeGeofences(match<List<String>> { loci.first().key in it })
            client.addGeofences(any(), any())
        }
        assertThat(registry.registered()).containsKey(loci.last().key)
        assertThat(registry.registered()).hasSize(AppConstants.MAX_NOTE_GEOFENCES + 1)
    }

    @Test
    fun savingANoteInPlaceDoesNotRing() {
        val request: GeofencingRequest = GeofenceService.requestFor(listOf(note().target))
        assertThat(request.initialTrigger).isEqualTo(0)
    }

    @Test
    fun aRefusedRegistrationIsRetriedAndThenFails() = runBlocking {
        val loci = listOf(note())
        every { client.addGeofences(any(), any()) } returns
            Tasks.forException(IllegalStateException("not available"))
        assertThrows(IllegalStateException::class.java) {
            runBlocking { service.reconcile(loci, 1.0, 1.0) }
        }
        // Not known to be active, so the next run asks again.
        assertThat(registry.registered()[loci.single().key]).isEmpty()

        val dao = mockk<LocusDao> {
            coEvery { observeAllActiveOnce() } returns loci.map { it.toEntity() }
        }
        assertThat(run(dao, attempt = 0)).isEqualTo(ListenableWorker.Result.retry())
        assertThat(run(dao, attempt = 5)).isEqualTo(ListenableWorker.Result.failure())

        every { client.addGeofences(any(), any()) } returns Tasks.forResult(null)
        assertThat(run(dao, attempt = 1)).isEqualTo(ListenableWorker.Result.success())
    }

    private val location = mockk<LocationService> {
        coEvery { lastKnownLocation() } returns null
    }

    private suspend fun run(dao: LocusDao, attempt: Int): ListenableWorker.Result =
        TestListenableWorkerBuilder<GeofenceRegistrationWorker>(context)
            .setRunAttemptCount(attempt)
            .setWorkerFactory(object : WorkerFactory() {
                override fun createWorker(
                    appContext: Context,
                    workerClassName: String,
                    workerParameters: WorkerParameters
                ) = GeofenceRegistrationWorker(
                    appContext,
                    workerParameters,
                    dao,
                    service,
                    location,
                    widget,
                    alerts
                )
            })
            .build()
            .doWork()

    @Test
    fun withoutBackgroundLocationNothingIsRequested() = runBlocking {
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        service.reconcile(listOf(note()), 1.0, 1.0)
        verify(exactly = 0) { client.addGeofences(any(), any()) }
    }

    // --- What rings ---

    @Test
    fun enteringRingsOnceAndSaysNothingPrivateOnALockedScreen() = runBlocking {
        val note = note()
        handler.onEntered(listOf(note.key), NOW)
        handler.onEntered(listOf(note.key), NOW + 60_000)

        val shown = notifications().single()
        val text = shown.extras.getCharSequence("android.title").toString()
        assertThat(text).contains("Main Street")
        assertThat(shown.publicVersion.extras.getCharSequence("android.title").toString())
            .doesNotContain("Main Street")
        assertThat(shown.extras.toString()).doesNotContain("safe code")
        val opened = shadowOf(shown.contentIntent).savedIntent
        assertThat(DeepLinkValidator.resolve(opened))
            .isEqualTo(DeepLinkValidator.Destination.Locus(note.key))

        NotificationManagerCompat.from(context).cancelAll()
        handler.onEntered(listOf(note.key), NOW + AppConstants.REMINDER_COOLDOWN_MS)
        assertThat(notifications()).hasSize(1)
    }

    @Test
    fun aNoteJustRecordedStaysQuiet() = runBlocking {
        handler.onEntered(listOf(note(ageMs = 60_000).key), NOW)
        assertThat(notifications()).isEmpty()
    }

    @Test
    fun archivedAndDeletedNotesStayQuietAndLoseTheirGeofence() = runBlocking {
        val archived = note()
        val deleted = note()
        service.reconcile(listOf(archived, deleted), 1.0, 1.0)
        coEvery { repository.getById(archived.key) } returns archived.copy(isArchived = true)
        coEvery { repository.getById(deleted.key) } returns null

        handler.onEntered(listOf(archived.key, deleted.key), NOW)

        assertThat(notifications()).isEmpty()
        assertThat(registry.registered()).isEmpty()
        verify(exactly = 2) { client.removeGeofences(any<List<String>>()) }
    }

    @Test
    fun aReminderThatCouldNotBeShownDoesNotCount() = runBlocking {
        val note = note()
        val manager = context.getSystemService(NotificationManager::class.java)
        shadowOf(manager).setNotificationsEnabled(false)
        handler.onEntered(listOf(note.key), NOW)
        shadowOf(manager).setNotificationsEnabled(true)
        handler.onEntered(listOf(note.key), NOW + 60_000)
        assertThat(notifications()).hasSize(1)
    }

    @Test
    fun leavingTheAreaRemembersThePlaceAndChoosesAgain() = runBlocking {
        handler.onLeftRefreshArea(3.0, 4.0)
        assertThat(widget.lastRecordedLocation()).isEqualTo(3.0 to 4.0)
        assertThat(reconcileJobs()).hasSize(1)
    }

    @Test
    fun anErrorFromPlayServicesRegistersEverythingAgain() {
        val note = note()
        registry.markRegistered(listOf(note.target))
        handler.onError(1000)
        assertThat(registry.registered()).containsExactly(note.key, "")
        assertThat(reconcileJobs()).hasSize(1)
    }

    // --- US-335: what the user chose ---

    /** A window of two hours around [NOW], whatever the time zone of this machine. */
    private fun quietAround(now: Long): QuietHours {
        val time = Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault())
        val minute = time.hour * 60 + time.minute
        return QuietHours(true, (minute + 1380) % 1440, (minute + 60) % 1440)
    }

    private fun heldJobs(): List<WorkInfo> = WorkManager.getInstance(context)
        .getWorkInfosForUniqueWork(HeldAlertsWorker.WORK_NAME).get()
        .filter { !it.state.isFinished }

    @Test
    fun turnedOffNothingRingsAndTheGeofencesGoAlsoAfterARestart() = runBlocking {
        val note = note()
        service.reconcile(listOf(note), 1.0, 1.0)
        alerts.set(alerts.preferences.value.copy(isEnabled = false))
        handler.onSettingsChanged()
        assertThat(reconcileJobs()).hasSize(1)

        handler.onEntered(listOf(note.key), NOW)
        assertThat(notifications()).isEmpty()

        val dao = mockk<LocusDao> {
            coEvery { observeAllActiveOnce() } returns listOf(note.toEntity())
        }
        run(dao, attempt = 0)
        assertThat(registry.registered()).isEmpty()

        assertThat(AlertSettings(preferences).preferences.value.isEnabled).isFalse()
    }

    @Test
    fun quietHoursHoldAReminderUntilTheyEnd() = runBlocking {
        val note = note()
        alerts.set(AlertPreferences(quietHours = quietAround(NOW)))
        handler.onEntered(listOf(note.key), NOW)
        assertThat(notifications()).isEmpty()
        assertThat(heldJobs()).hasSize(1)

        // Too early, so it goes on waiting.
        handler.releaseHeld(NOW + 60_000)
        assertThat(notifications()).isEmpty()
        assertThat(heldJobs()).hasSize(1)

        handler.releaseHeld(NOW + 2 * 60 * 60_000)
        assertThat(notifications()).hasSize(1)
        assertThat(registry.held()).isEmpty()
        handler.releaseHeld(NOW + 3 * 60 * 60_000)
        assertThat(notifications()).hasSize(1)
    }

    @Test
    fun aHeldReminderIsDroppedWithItsNoteOrWithTheAlerts() = runBlocking {
        val note = note()
        alerts.set(AlertPreferences(quietHours = quietAround(NOW)))
        handler.onEntered(listOf(note.key), NOW)
        coEvery { repository.getById(note.key) } returns note.copy(isArchived = true)
        handler.releaseHeld(NOW + 2 * 60 * 60_000)
        assertThat(notifications()).isEmpty()

        val other = note()
        handler.onEntered(listOf(other.key), NOW)
        alerts.set(alerts.preferences.value.copy(isEnabled = false))
        handler.onSettingsChanged()
        assertThat(registry.held()).isEmpty()
    }

    @Test
    fun quietHoursMayCrossMidnight() {
        fun at(time: String) = Instant.parse("2026-03-01T$time:00Z")
        val night = QuietHours(true, 22 * 60, 7 * 60)
        for ((time, isQuiet) in mapOf(
            "21:59" to false,
            "22:00" to true,
            "23:59" to true,
            "00:00" to true,
            "06:59" to true,
            "07:00" to false,
            "12:00" to false
        )) {
            assertThat(night.contains(at(time), ZoneOffset.UTC)).isEqualTo(isQuiet)
        }
        assertThat(night.nextEnd(at("23:00"), ZoneOffset.UTC))
            .isEqualTo(Instant.parse("2026-03-02T07:00:00Z"))
        assertThat(night.nextEnd(at("03:00"), ZoneOffset.UTC)).isEqualTo(at("07:00"))

        val siesta = QuietHours(true, 13 * 60, 15 * 60)
        assertThat(siesta.contains(at("14:00"), ZoneOffset.UTC)).isTrue()
        assertThat(siesta.contains(at("15:00"), ZoneOffset.UTC)).isFalse()
        assertThat(siesta.copy(isEnabled = false).contains(at("14:00"), ZoneOffset.UTC)).isFalse()
    }

    @Test
    fun theReminderOffersToArchiveOnlyOnesOwnNote(): Unit = runBlocking {
        val mine = note()
        handler.onEntered(listOf(mine.key), NOW)
        val shown = notifications().single()
        assertThat(shown.actions.map { it.title.toString() })
            .containsExactly("View", "Archive").inOrder()
        assertThat(shadowOf(shown.actions[1].actionIntent).savedIntent.component?.className)
            .isEqualTo(NoteActionReceiver::class.java.name)
        handler.archive(mine.key)
        coVerify { repository.archive(mine.key) }
        assertThat(notifications()).isEmpty()

        val theirs = note()
        every { repository.observeIsSharedByOther(theirs.key) } returns flowOf(true)
        handler.onEntered(listOf(theirs.key), NOW)
        assertThat(notifications().single().actions.map { it.title.toString() })
            .containsExactly("View")
    }

    @Test
    fun aNoteAnotherAccountRecordedHereCanBeArchivedFromItsReminder(): Unit = runBlocking {
        val f = NoteFixture()
        try {
            f.signInAs(ME)
            f.joinHousehold()
            val id = f.add(createdAt = NOW - DAY_MS, sharedBy = "Ben", isRecordedHere = true)
            val real = GeofenceEventHandler(context, f.repository, service, registry, widget, alerts)
            real.onEntered(listOf(id), NOW)
            assertThat(notifications().single().actions.map { it.title.toString() })
                .containsExactly("View", "Archive").inOrder()
            real.archive(id)
            assertThat(f.dao.getById(id)!!.isArchived).isTrue()
        } finally {
            f.close()
        }
    }
}

private const val NOW = 1_800_000_000_000L
private const val DAY_MS = 24 * 60 * 60 * 1000L
