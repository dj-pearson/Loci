package app.lociate.android

import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.MediaRecorder
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.RecordingForegroundService
import com.google.common.truth.Truth.assertThat
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import dagger.hilt.android.testing.HiltTestApplication
import io.mockk.every
import io.mockk.mockkConstructor
import io.mockk.unmockkConstructor
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-318: the recorder and the service that keeps it alive, against the merged manifest. */
@HiltAndroidTest
@RunWith(AndroidJUnit4::class)
@Config(application = HiltTestApplication::class)
class RecordingServiceTest {

    @get:Rule
    val hiltRule = HiltAndroidRule(this)

    @Inject
    lateinit var recorder: AudioRecorderService

    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Before
    fun setUp() {
        hiltRule.inject()
        mockkConstructor(MediaRecorder::class)
        every { anyConstructed<MediaRecorder>().prepare() } returns Unit
        every { anyConstructed<MediaRecorder>().start() } returns Unit
        every { anyConstructed<MediaRecorder>().stop() } returns Unit
        every { anyConstructed<MediaRecorder>().release() } returns Unit
    }

    @After
    fun tearDown() {
        recorder.stopRecording()
        unmockkConstructor(MediaRecorder::class)
    }

    @Test
    fun theServiceRunsExactlyAsLongAsTheRecording() {
        recorder.startRecording().getOrThrow()
        RecordingForegroundService.start(context)
        assertThat(shadowOf(context as Application).nextStartedService.component?.className)
            .isEqualTo(RecordingForegroundService::class.java.name)

        val service = Robolectric.buildService(RecordingForegroundService::class.java)
            .create().startCommand(0, 1).get()
        val shadow = shadowOf(service)
        assertThat(shadow.lastForegroundNotificationId)
            .isEqualTo(RecordingForegroundService.NOTIFICATION_ID)
        assertThat(service.foregroundServiceType)
            .isEqualTo(ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        assertThat(shadow.isStoppedBySelf).isFalse()

        recorder.stopRecording()
        shadowOf(context.mainLooper).idle()
        assertThat(shadow.isStoppedBySelf).isTrue()
        assertThat(shadow.isForegroundStopped).isTrue()
    }

    @Test
    fun theNotificationsStopButtonReachesTheRecorder() = runBlocking {
        var requested = false
        val waiting = launch {
            recorder.stopRequests.first()
            requested = true
        }
        yield()
        Robolectric.buildService(
            RecordingForegroundService::class.java,
            Intent(RecordingForegroundService.ACTION_STOP)
        ).create().startCommand(0, 1)
        waiting.join()
        assertThat(requested).isTrue()
    }

    @Test
    fun aSecondStartIsRefusedAndTheFirstGoesOn() {
        val path = recorder.startRecording().getOrThrow()
        assertThat(recorder.startRecording().isFailure).isTrue()
        assertThat(recorder.isRecording.value).isTrue()
        assertThat(recorder.stopRecording()).isEqualTo(path)
    }

    @Test
    fun aFailedStopReturnsNothingAndLeavesNoFile() {
        val file = File(recorder.startRecording().getOrThrow()).apply { writeText("broken") }
        every { anyConstructed<MediaRecorder>().stop() } throws RuntimeException("stop failed.")

        assertThat(recorder.stopRecording()).isNull()
        assertThat(file.exists()).isFalse()
        assertThat(recorder.isRecording.value).isFalse()
    }

    @Test
    fun theManifestDeclaresOnlyTheServicesThatExist() {
        val info = context.packageManager.getPackageInfo(
            context.packageName,
            PackageManager.GET_SERVICES or PackageManager.GET_PERMISSIONS
        )
        val permissions = info.requestedPermissions.orEmpty().toList()
        assertThat(permissions).contains("android.permission.FOREGROUND_SERVICE_MICROPHONE")
        assertThat(permissions).doesNotContain("android.permission.FOREGROUND_SERVICE_LOCATION")

        val own = info.services.orEmpty().filter { it.name.startsWith("app.lociate.android") }
        own.forEach { Class.forName(it.name) }
        val recording = own.single { it.name == RecordingForegroundService::class.java.name }
        assertThat(recording.foregroundServiceType)
            .isEqualTo(ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
    }
}
