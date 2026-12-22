package app.lociate.android

import android.content.Context
import androidx.hilt.work.HiltWorkerFactory
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.Configuration
import androidx.work.ListenableWorker
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.SynchronousExecutor
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.service.HeldAlertsWorker
import app.lociate.android.service.SyncWorker
import com.google.common.truth.Truth.assertThat
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import dagger.hilt.android.testing.HiltTestApplication
import javax.inject.Inject
import kotlinx.coroutines.runBlocking
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * US-311: both workers take injected dependencies, so WorkManager can only build them
 * through the Hilt factory. Without it they failed before doWork() ran.
 */
@HiltAndroidTest
@RunWith(AndroidJUnit4::class)
@Config(application = HiltTestApplication::class)
class HiltWorkerTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    @get:Rule
    val hiltRule = HiltAndroidRule(this)

    @Inject
    lateinit var workerFactory: HiltWorkerFactory

    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Before
    fun setUp() {
        hiltRule.inject()
        WorkManagerTestInitHelper.initializeTestWorkManager(
            context,
            Configuration.Builder()
                .setWorkerFactory(workerFactory)
                .setExecutor(SynchronousExecutor())
                .build()
        )
    }

    @Test
    fun geofenceRegistrationRunsThroughWorkManager() {
        val request = OneTimeWorkRequestBuilder<GeofenceRegistrationWorker>().build()
        val workManager = WorkManager.getInstance(context)
        workManager.enqueue(request).result.get()

        val deadline = System.currentTimeMillis() + 10_000
        var info = workManager.getWorkInfoById(request.id).get()
        while (info?.state?.isFinished != true && System.currentTimeMillis() < deadline) {
            Thread.sleep(50)
            info = workManager.getWorkInfoById(request.id).get()
        }
        assertThat(info?.state).isEqualTo(WorkInfo.State.SUCCEEDED)
    }

    @Test
    fun syncWorkerIsBuiltByTheFactoryAndRuns() = runBlocking {
        val worker = TestListenableWorkerBuilder<SyncWorker>(context)
            .setWorkerFactory(workerFactory)
            .build()
        // Signed out, so there is nothing to upload; what matters is that it ran.
        assertThat(worker.doWork()).isAnyOf(
            ListenableWorker.Result.success(),
            ListenableWorker.Result.retry()
        )
    }

    @Test
    fun heldAlertsWorkerIsBuiltByTheFactoryAndRuns() = runBlocking {
        val worker = TestListenableWorkerBuilder<HeldAlertsWorker>(context)
            .setWorkerFactory(workerFactory)
            .build()
        assertThat(worker.doWork()).isEqualTo(ListenableWorker.Result.success())
    }

    @Test
    fun theApplicationSuppliesTheInjectedFactory() {
        val app = LociateApplication().also { it.workerFactory = workerFactory }
        assertThat(app.workManagerConfiguration.workerFactory).isSameInstanceAs(workerFactory)
    }
}
