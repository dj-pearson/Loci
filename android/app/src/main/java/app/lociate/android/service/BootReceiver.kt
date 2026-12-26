package app.lociate.android.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.location.LocationManager
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent
import timber.log.Timber

/**
 * Registers geofences again after Android dropped them (US-219, US-320).
 *
 * A reboot clears them, and so does turning location off, which the provider broadcast
 * reports where Android delivers it to an app that isn't running.
 */
class BootReceiver : BroadcastReceiver() {

    @EntryPoint
    @InstallIn(SingletonComponent::class)
    interface Dependencies {
        fun geofenceRegistry(): GeofenceRegistry
        fun geofenceService(): GeofenceService
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED &&
            intent.action != LocationManager.PROVIDERS_CHANGED_ACTION
        ) {
            return
        }

        Timber.d("Registering geofences again after ${intent.action}")
        val dependencies = EntryPointAccessors.fromApplication(
            context.applicationContext,
            Dependencies::class.java
        )
        dependencies.geofenceRegistry().assumeLost()
        // WorkManager, because a receiver has too little time for database work.
        dependencies.geofenceService().requestReconcile()
    }
}
