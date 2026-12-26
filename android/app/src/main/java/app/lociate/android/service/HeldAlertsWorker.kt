package app.lociate.android.service

import android.content.Context
import androidx.hilt.work.HiltWorker
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import dagger.assisted.Assisted
import dagger.assisted.AssistedInject
import java.util.concurrent.TimeUnit

/** Delivers what quiet hours held back, once they are over (US-335). */
@HiltWorker
class HeldAlertsWorker @AssistedInject constructor(
    @Assisted context: Context,
    @Assisted workerParams: WorkerParameters,
    private val handler: GeofenceEventHandler
) : CoroutineWorker(context, workerParams) {

    override suspend fun doWork(): Result {
        handler.releaseHeld()
        return Result.success()
    }

    companion object {
        const val WORK_NAME = "held_place_alerts"

        fun schedule(context: Context, delayMs: Long) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<HeldAlertsWorker>()
                    .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                    .build()
            )
        }
    }
}
