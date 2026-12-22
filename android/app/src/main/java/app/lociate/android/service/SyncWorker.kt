package app.lociate.android.service

import android.content.Context
import androidx.hilt.work.HiltWorker
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.remote.api.SyncUploadResult
import app.lociate.android.util.CrashReporting
import dagger.assisted.Assisted
import dagger.assisted.AssistedInject
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import timber.log.Timber

/**
 * Runs [SyncRepository.sync] in the background (US-194, US-325).
 *
 * Everything the pass does happens in the repository; this only tells WorkManager whether
 * to repeat it.
 */
@HiltWorker
class SyncWorker @AssistedInject constructor(
    @Assisted context: Context,
    @Assisted workerParams: WorkerParameters,
    private val syncRepository: SyncRepository
) : CoroutineWorker(context, workerParams) {

    override suspend fun doWork(): Result {
        val outcome: SyncUploadResult? = try {
            syncRepository.sync()
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            Timber.w("Sync stopped: ${e.message}")
            if (e.failure == ApiFailure.SESSION_ENDED) return Result.failure()
            null
        } catch (e: Exception) {
            Timber.e(e, "Sync failed")
            CrashReporting.captureException(e, mapOf("operation" to "sync"))
            null
        }

        return when (SyncDecision.from(outcome, runAttemptCount)) {
            SyncDecision.SUCCESS -> Result.success()
            SyncDecision.RETRY -> Result.retry()
            SyncDecision.FAILURE -> Result.failure()
        }
    }

    companion object {
        private const val SYNC_WORK_NAME = "loci_periodic_sync"
        private const val SYNC_ONCE_NAME = "loci_sync_once"
        const val MAX_ATTEMPTS = 3

        private val networkConstraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()

        /**
         * Schedule periodic sync every 15 minutes when network is available.
         */
        fun schedulePeriodicSync(context: Context) {
            val request = PeriodicWorkRequestBuilder<SyncWorker>(
                15, TimeUnit.MINUTES
            )
                .setConstraints(networkConstraints)
                .setBackoffCriteria(
                    BackoffPolicy.EXPONENTIAL,
                    30, TimeUnit.SECONDS
                )
                .build()

            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                SYNC_WORK_NAME,
                ExistingPeriodicWorkPolicy.KEEP,
                request
            )
            Timber.d("Periodic sync scheduled")
        }

        /** @see SyncScheduler */
        fun syncNow(context: Context, isUserWaiting: Boolean) {
            val request = OneTimeWorkRequestBuilder<SyncWorker>()
                .setConstraints(networkConstraints)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                SYNC_ONCE_NAME,
                if (isUserWaiting) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
                request
            )
        }

        /** After account deletion there is nothing left to sync, or to sync with. */
        fun cancelSync(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(SYNC_ONCE_NAME)
        }
    }
}
