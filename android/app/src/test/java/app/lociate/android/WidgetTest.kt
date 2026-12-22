package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.BiometricLockService
import app.lociate.android.util.SecurePreferences
import app.lociate.android.util.formatDistance
import app.lociate.android.widget.WidgetDataSource
import app.lociate.android.widget.WidgetRefresher
import app.lociate.android.widget.WidgetUpdater
import com.google.common.truth.Truth.assertThat
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import java.util.Locale
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-338: when the widget is redrawn, and what it may show. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class WidgetTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val f = NoteFixture().apply { tier.value = SubscriptionTier.PREMIUM }
    private val preferences = inMemoryPreferences()
    private val lock = MutableStateFlow(false)
    private val position = MutableStateFlow<Pair<Double, Double>?>(null)
    private val updater = mockk<WidgetUpdater>(relaxed = true) { every { location } returns position }

    @After
    fun tearDown() = f.close()

    @Test
    fun everythingTheWidgetShowsRedrawsIt() = runTest(dispatcher) {
        val id = f.add()
        val other = f.add()
        val refresher = WidgetRefresher(
            f.dao,
            mockk<BiometricLockService> { every { isEnabled } returns lock },
            updater
        )
        backgroundScope.launch { refresher.run() }
        advanceTimeBy(1_000)

        var expected = 1
        coVerify(exactly = expected) { updater.requestUpdate() }
        suspend fun TestScope.redrawsAfter(change: suspend () -> Unit) {
            change()
            advanceTimeBy(1_000)
            expected++
            coVerify(exactly = expected) { updater.requestUpdate() }
        }
        redrawsAfter { f.repository.archive(id) }
        redrawsAfter { f.repository.delete(other) }
        redrawsAfter { f.add() }
        redrawsAfter { lock.value = true }
        redrawsAfter { position.value = 1.0 to 1.0 }
    }

    @Test
    fun aChangeOfPlanRedrawsIt() = runTest(dispatcher) {
        val entitlements =
            EntitlementRepository(FakeStore(), f.database.householdDao(), preferences, updater, mockk())
        entitlements.acceptServerTier("auth", SubscriptionTier.PREMIUM)
        coVerify(exactly = 1) { updater.requestUpdate() }
    }

    /** A widget that is still composed only learns of a change from this. */
    @Test
    fun anUpdateIsAnnouncedToAWidgetThatIsStillComposed() = runTest(dispatcher) {
        val real = WidgetUpdater(f.context, preferences)
        val before = real.version.value
        real.requestUpdate()
        assertThat(real.version.value).isGreaterThan(before)
    }

    @Test
    fun withTheAppLockOnItNamesOnlyTheCategory() = runTest(dispatcher) {
        WidgetUpdater(f.context, preferences).recordLocation(1.0, 1.0)
        val id = f.add("the safe code", category = "PARKING")
        val source = WidgetDataSource(f.context, f.dao, f.entitlements, preferences)

        val untitled = source.load().loci.single()
        assertThat(untitled.title).isEqualTo("Parking")
        assertThat(untitled.transcription).isEqualTo("the safe code")
        f.dao.fillLocationName(id, "Main Street")
        assertThat(source.load().loci.single().title).isEqualTo("Main Street")

        preferences.putBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED, true)
        val locked = source.load()
        assertThat(locked.loci.single().title).isEqualTo("Parking")
        assertThat(locked.toString()).doesNotContain("safe code")
        assertThat(locked.toString()).doesNotContain("Main Street")
    }

    @Test
    fun distancesFollowTheLanguage() {
        assertThat(formatDistance(999.4, Locale.US)).isEqualTo("999 m")
        assertThat(formatDistance(999.6, Locale.US)).isEqualTo("1.0 km")
        assertThat(formatDistance(1_540.0, Locale.GERMANY)).isEqualTo("1,5 km")
    }
}
