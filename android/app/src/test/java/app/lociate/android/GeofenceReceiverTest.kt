package app.lociate.android

import android.content.Context
import android.content.Intent
import android.location.LocationManager
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.service.BootReceiver
import app.lociate.android.service.GeofenceBroadcastReceiver
import app.lociate.android.service.GeofenceEventHandler
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.service.GeofenceTarget
import app.lociate.android.service.NoteActionReceiver
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent
import com.google.common.truth.Truth.assertThat
import dagger.hilt.android.testing.BindValue
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import dagger.hilt.android.testing.HiltTestApplication
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import io.mockk.verify
import javax.inject.Inject
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-320: the receivers find their dependencies and pass the event on. */
@HiltAndroidTest
@RunWith(AndroidJUnit4::class)
@Config(application = HiltTestApplication::class)
class GeofenceReceiverTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    @get:Rule
    val hiltRule = HiltAndroidRule(this)

    @BindValue
    val handler: GeofenceEventHandler = mockk(relaxed = true)

    @Inject
    lateinit var registry: GeofenceRegistry

    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Before
    fun setUp() {
        hiltRule.inject()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        mockkStatic(GeofencingEvent::class)
    }

    @After
    fun tearDown() = unmockkStatic(GeofencingEvent::class)

    private fun receive(transition: Int, vararg ids: String, error: Int? = null) {
        every { GeofencingEvent.fromIntent(any()) } returns mockk {
            every { hasError() } returns (error != null)
            every { errorCode } returns (error ?: 0)
            every { geofenceTransition } returns transition
            every { triggeringLocation } returns null
            every { triggeringGeofences } returns ids.map { id ->
                mockk<Geofence> { every { requestId } returns id }
            }
        }
        GeofenceBroadcastReceiver().onReceive(context, Intent())
    }

    @Test
    fun enteringPassesOnEveryNote() {
        receive(Geofence.GEOFENCE_TRANSITION_ENTER, "a", "b")
        coVerify(timeout = 5_000) { handler.onEntered(listOf("a", "b"), any()) }
    }

    @Test
    fun onlyLeavingTheRefreshAreaCountsAsLeaving() {
        receive(Geofence.GEOFENCE_TRANSITION_EXIT, GeofenceTarget.REFRESH_AREA_ID)
        coVerify(timeout = 5_000) { handler.onLeftRefreshArea(null, null) }
        coVerify(exactly = 0) { handler.onEntered(any(), any()) }
    }

    @Test
    fun anErrorIsPassedOnInsteadOfDropped() {
        receive(-1, error = 1000)
        verify { handler.onError(1000) }
    }

    @Test
    fun theArchiveButtonOnAReminderArchivesItsNote() {
        val button = NoteActionReceiver.archiveIntent(context, "a")
        NoteActionReceiver().onReceive(context, shadowOf(button).savedIntent)
        coVerify(timeout = 5_000) { handler.archive("a") }
    }

    @Test
    fun aRestartOrALocationSwitchRegistersThemAgain() {
        val target = GeofenceTarget("a", 1.0, 1.0, 100f)
        for (action in listOf(
            Intent.ACTION_BOOT_COMPLETED,
            LocationManager.PROVIDERS_CHANGED_ACTION
        )) {
            registry.markRegistered(listOf(target))
            BootReceiver().onReceive(context, Intent(action))
            assertThat(registry.registered()).containsExactly("a", "")
        }
        assertThat(
            WorkManager.getInstance(context)
                .getWorkInfosForUniqueWork("loci_geofence_registration").get()
        ).isNotEmpty()

        registry.markRegistered(listOf(target))
        BootReceiver().onReceive(context, Intent("something.else"))
        assertThat(registry.registered()).containsExactly("a", target.signature)
    }
}
