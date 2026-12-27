package app.lociate.android.service

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import app.lociate.android.util.DeepLinkValidator
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.launch
import timber.log.Timber

/** Archives a note from its reminder, without opening the app. */
class NoteActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_ARCHIVE) return
        val id = intent.getStringExtra(DeepLinkValidator.EXTRA_LOCUS_ID) ?: return
        val dependencies = EntryPointAccessors.fromApplication(
            context.applicationContext,
            GeofenceEntryPoint::class.java
        )
        // Null only when called outside a real broadcast.
        val pending: PendingResult? = goAsync()
        dependencies.applicationScope().launch {
            try {
                dependencies.geofenceEventHandler().archive(id)
            } catch (e: Exception) {
                Timber.e(e, "Could not archive a note from its reminder")
            } finally {
                pending?.finish()
            }
        }
    }

    companion object {
        private const val ACTION_ARCHIVE = "app.lociate.android.ARCHIVE_NOTE"

        fun archiveIntent(context: Context, locusId: String): PendingIntent =
            PendingIntent.getBroadcast(
                context,
                0,
                Intent(context, NoteActionReceiver::class.java).apply {
                    action = ACTION_ARCHIVE
                    // Extras don't tell two pending intents apart; the data does.
                    data = Uri.fromParts("note", locusId, null)
                    putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, locusId)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
    }
}
