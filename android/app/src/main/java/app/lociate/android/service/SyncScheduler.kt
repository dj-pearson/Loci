package app.lociate.android.service

import android.content.Context
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/** Asks for a sync pass. Cheap: without a connection or an account the pass waits or ends. */
@Singleton
class SyncScheduler @Inject constructor(@ApplicationContext private val context: Context) {

    /** After a change, a sign-in or a return to the app. Joins a pass that is already due. */
    fun requestSync() = SyncWorker.syncNow(context, isUserWaiting = false)

    /** The user tapped "sync now", so a pass that is waiting to be repeated starts at once. */
    fun syncNow() = SyncWorker.syncNow(context, isUserWaiting = true)
}
