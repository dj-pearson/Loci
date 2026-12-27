package app.lociate.android.service

import android.content.Context
import androidx.hilt.work.HiltWorker
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import app.lociate.android.data.local.converter.toDomain
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.widget.WidgetUpdater
import dagger.assisted.Assisted
import dagger.assisted.AssistedInject
import kotlinx.coroutines.CancellationException
import timber.log.Timber

/**
 * Keeps the registered geofences in step with the saved notes (US-219, US-320).
 *
 * A worker rather than an inline call: Android drops geofences on a reboot, so they have
 * to be registered again without any screen being open.
 */
@HiltWorker
class GeofenceRegistrationWorker @AssistedInject constructor(
    @Assisted context: Context,
    @Assisted workerParams: WorkerParameters,
    private val locusDao: LocusDao,
    private val geofenceService: GeofenceService,
    private val locationService: LocationService,
    private val widgetUpdater: WidgetUpdater,
    private val alertSettings: AlertSettings,
) : CoroutineWorker(context, workerParams) {

    override suspend fun doWork(): Result {
        return try {
            // An empty list is not a reason to stop early: the last note's geofence still
            // has to go.
            val loci = if (alertSettings.preferences.value.isEnabled) {
                locusDao.observeAllActiveOnce().map { it.toDomain() }
            } else {
                emptyList()
            }

            // Records the position as well.
            locationService.lastKnownLocation()
            val from = widgetUpdater.lastRecordedLocation()

            geofenceService.reconcile(loci, from?.first, from?.second)
            Result.success()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Timber.w(e, "Geofence registration failed")
            if (runAttemptCount < MAX_ATTEMPTS) Result.retry() else Result.failure()
        }
    }

    companion object {
        private const val WORK_NAME = "loci_geofence_registration"
        private const val MAX_ATTEMPTS = 5

        /**
         * Re-registers geofences. Safe to call often — REPLACE coalesces bursts, so
         * saving several loci in a row does not queue redundant work.
         */
        fun enqueue(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<GeofenceRegistrationWorker>().build()
            )
        }
    }
}
