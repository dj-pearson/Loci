package app.lociate.android

import android.Manifest
import android.app.Application
import android.location.Address
import android.location.Geocoder
import android.location.Location
import android.os.Looper
import android.os.SystemClock
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.LocationService
import app.lociate.android.widget.WidgetUpdater
import com.google.android.gms.location.CurrentLocationRequest
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.tasks.TaskCompletionSource
import com.google.android.gms.tasks.Tasks
import com.google.common.truth.Truth.assertThat
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkConstructor
import io.mockk.unmockkConstructor
import io.mockk.verify
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowSystemClock

/** US-317: a note must be pinned to where the user is, not to where they last were. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class LocationServiceTest {

    private val app = ApplicationProvider.getApplicationContext<Application>()
    private val client = mockk<FusedLocationProviderClient>()
    private val service = LocationService(app, client)
    private val fresh = fix(ageSeconds = 0)

    @Before
    fun setUp() {
        ShadowSystemClock.advanceBy(1, TimeUnit.HOURS)
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        every {
            client.getCurrentLocation(any<CurrentLocationRequest>(), any())
        } returns Tasks.forResult(fresh)
    }

    private fun fix(ageSeconds: Long, accuracy: Float = 10f) = Location("test").apply {
        this.accuracy = accuracy
        elapsedRealtimeNanos =
            SystemClock.elapsedRealtimeNanos() - TimeUnit.SECONDS.toNanos(ageSeconds)
    }

    private fun current(cached: Location?, timeoutMs: Long = 200) = runBlocking {
        every { client.lastLocation } returns Tasks.forResult(cached)
        service.currentLocation(timeoutMs)
    }

    /** US-338: the widget measures from wherever the app last saw the user. */
    @Test
    fun everyFixMovesTheWidget() = runBlocking {
        val widget = WidgetUpdater(app, inMemoryPreferences())
        val service = LocationService(app, client, onFix = widget::recordLocation)
        val known = fix(ageSeconds = 5).apply {
            latitude = 1.0
            longitude = 2.0
        }
        every { client.lastLocation } returns Tasks.forResult(known)
        service.currentLocation()
        assertThat(widget.lastRecordedLocation()).isEqualTo(1.0 to 2.0)
        known.latitude = 3.0
        service.lastKnownLocation()
        assertThat(widget.lastRecordedLocation()).isEqualTo(3.0 to 2.0)
    }

    @Test
    fun aRecentPreciseFixIsUsedAsItIs() {
        val cached = fix(ageSeconds = 5)
        assertThat(current(cached)).isSameInstanceAs(cached)
        verify(exactly = 0) { client.getCurrentLocation(any<CurrentLocationRequest>(), any()) }
    }

    @Test
    fun anOldOrVagueFixIsReplaced() {
        assertThat(current(fix(ageSeconds = 60))).isSameInstanceAs(fresh)
        assertThat(current(fix(ageSeconds = 5, accuracy = 900f))).isSameInstanceAs(fresh)
        assertThat(current(null)).isSameInstanceAs(fresh)
    }

    @Test
    fun afterATimeoutOnlyAFixFromTheLastMinutesWillDo() {
        every {
            client.getCurrentLocation(any<CurrentLocationRequest>(), any())
        } returns TaskCompletionSource<Location>().task
        val cached = fix(ageSeconds = 90)
        assertThat(current(cached)).isSameInstanceAs(cached)
        assertThat(current(fix(ageSeconds = 600))).isNull()
    }

    @Test
    fun anApproximateGrantIsEnough() {
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        assertThat(current(null)).isNull()

        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_COARSE_LOCATION)
        val cached = fix(ageSeconds = 5, accuracy = 2_000f)
        assertThat(current(cached)).isSameInstanceAs(cached)
    }

    @Test
    fun aFailingProviderIsNoLocation() = runBlocking {
        every { client.lastLocation } returns Tasks.forException(SecurityException("revoked"))
        assertThat(service.currentLocation()).isNull()
    }

    @Test
    fun theGeocoderNeverRunsOnTheMainThread() {
        mockkConstructor(Geocoder::class)
        try {
            var looper: Looper? = Looper.getMainLooper()
            @Suppress("DEPRECATION")
            every {
                anyConstructed<Geocoder>().getFromLocation(any(), any(), any())
            } answers {
                looper = Looper.myLooper()
                listOf(Address(Locale.US).apply { locality = "Springfield" })
            }
            val name = runBlocking { service.reverseGeocode(1.0, 1.0) }
            assertThat(name).isEqualTo("Springfield")
            assertThat(looper).isNull()
        } finally {
            unmockkConstructor(Geocoder::class)
        }
    }

    @Test
    fun anAddressWithNothingUsefulIsNoName() {
        assertThat(LocationService.placeName(Address(Locale.US))).isNull()
    }
}
