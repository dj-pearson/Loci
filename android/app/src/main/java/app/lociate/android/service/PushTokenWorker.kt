package app.lociate.android.service

import android.content.Context
import androidx.hilt.work.HiltWorker
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import app.lociate.android.data.remote.api.ApiException
import dagger.assisted.Assisted
import dagger.assisted.AssistedInject
import java.io.IOException
import java.util.concurrent.TimeUnit
import timber.log.Timber

/** Runs [PushRegistrationService.reconcile] when the phone is online (US-331). */
@HiltWorker
class PushTokenWorker @AssistedInject constructor(
    @Assisted context: Context,
    @Assisted workerParams: WorkerParameters,
    private val pushRegistrationService: PushRegistrationService
) : CoroutineWorker(context, workerParams) {

    override suspend fun doWork(): Result = try {
        pushRegistrationService.reconcile()
        Result.success()
    } catch (e: ApiException) {
        Timber.w("Push token not stored: ${e.message}")
        if (PushRegistrationService.isWorthRepeating(e)) retry() else Result.failure()
    } catch (e: IOException) {
        Timber.w("Push token unavailable: ${e.message}")
        retry()
    }

    /** A phone without Play services never answers. The next app start asks again. */
    private fun retry() = if (runAttemptCount < MAX_ATTEMPTS) Result.retry() else Result.failure()

    companion object {
        const val WORK_NAME = "loci_push_token"
        private const val MAX_ATTEMPTS = 8

        fun enqueue(context: Context) {
            val request = OneTimeWorkRequestBuilder<PushTokenWorker>()
                .setConstraints(
                    Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
                )
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context)
                .enqueueUniqueWork(WORK_NAME, ExistingWorkPolicy.REPLACE, request)
        }
    }
}
