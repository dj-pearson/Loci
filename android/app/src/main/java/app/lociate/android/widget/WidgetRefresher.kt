package app.lociate.android.widget

import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.service.BiometricLockService
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

/**
 * Redraws the widget whenever something it shows has changed, whoever changed it (US-338).
 * A change of plan is announced by EntitlementRepository itself.
 */
@Singleton
class WidgetRefresher @Inject constructor(
    private val locusDao: LocusDao,
    private val biometricLock: BiometricLockService,
    private val widgetUpdater: WidgetUpdater
) {
    /** Never returns; run it in the application scope. */
    @OptIn(FlowPreview::class)
    suspend fun run() {
        val notes = locusDao.observeAllActive().map { notes ->
            notes.map {
                listOf(it.id, it.latitude, it.longitude, it.locationName, it.transcription, it.category)
            }
        }
        combine(notes, biometricLock.isEnabled, widgetUpdater.location, ::Triple)
            .distinctUntilChanged()
            // A sync can change many notes in a row.
            .debounce(QUIET_MS)
            .collect { widgetUpdater.requestUpdate() }
    }

    private companion object {
        const val QUIET_MS = 500L
    }
}
