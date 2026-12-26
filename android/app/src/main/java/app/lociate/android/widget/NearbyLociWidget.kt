package app.lociate.android.widget

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.action.Action
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
// Not the one in androidx.glance.action, which cannot carry a deep link.
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.appWidgetBackground
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.lazy.LazyColumn
import androidx.glance.appwidget.lazy.items
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.material3.ColorProviders
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import app.lociate.android.R
import app.lociate.android.ui.MainActivity
import app.lociate.android.ui.theme.DarkColors
import app.lociate.android.ui.theme.LightColors
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CancellationException
import timber.log.Timber

/**
 * Home-screen widget listing the nearest loci (US-213).
 *
 * The tier table advertises a widget on both platforms, but only iOS had one.
 * Content, ordering, and the three states (list / empty / Premium-locked) mirror
 * the iOS `NearbyLociTimelineProvider`.
 */
class NearbyLociWidget : GlanceAppWidget() {

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val dependencies = EntryPointAccessors
            .fromApplication(context, WidgetEntryPoint::class.java)
        val source = dependencies.widgetDataSource()
        val version = dependencies.widgetUpdater().version
        val loadedVersion = version.value
        val loaded = source.loadOrEmpty()

        provideContent {
            val current by version.collectAsState()
            val snapshot by produceState(loaded, current) {
                if (current != loadedVersion) value = source.loadOrEmpty()
            }
            GlanceTheme(colors = BrandColors) {
                when {
                    !snapshot.isPremium -> LockedState()
                    snapshot.loci.isEmpty() -> EmptyState()
                    else -> LociList(snapshot.loci)
                }
            }
        }
    }

    private suspend fun WidgetDataSource.loadOrEmpty(): WidgetSnapshot = try {
        load()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        // A failed load must render an empty widget, never crash the launcher.
        // Defaulting to isPremium=true avoids falsely telling a paying user to
        // upgrade because the database was momentarily unreadable.
        Timber.e(e, "Widget data load failed")
        WidgetSnapshot(isPremium = true, loci = emptyList())
    }

    @Composable
    private fun LociList(loci: List<WidgetLocus>) {
        val context = LocalContext.current

        Column(modifier = GlanceModifier.card().padding(top = 14.dp)) {
            Text(
                text = context.getString(R.string.widget_title),
                style = TextStyle(
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    color = GlanceTheme.colors.primary
                ),
                modifier = GlanceModifier.padding(horizontal = 14.dp)
            )
            Spacer(GlanceModifier.height(4.dp))
            // Scrolls: at the smallest size not every row fits.
            LazyColumn {
                items(loci) { locus ->
                    LocusRow(locus, actionStartActivity(deepLinkIntent(context, locus.id)))
                }
            }
        }
    }

    @Composable
    private fun LocusRow(locus: WidgetLocus, open: Action) {
        Row(
            modifier = GlanceModifier
                .fillMaxWidth()
                .clickable(open)
                .padding(horizontal = 14.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = GlanceModifier.defaultWeight()) {
                Text(
                    text = locus.title,
                    maxLines = 1,
                    style = TextStyle(
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Medium,
                        color = GlanceTheme.colors.onSurface
                    )
                )
                if (locus.transcription.isNotBlank()) {
                    Text(text = locus.transcription, maxLines = 1, style = detailStyle())
                }
            }
            Spacer(GlanceModifier.width(8.dp))
            Text(text = locus.formattedDistance, style = detailStyle())
        }
    }

    @Composable
    private fun detailStyle() = TextStyle(
        fontSize = 12.sp,
        color = GlanceTheme.colors.onSurfaceVariant
    )

    /** The rounded corners are the launcher's own from Android 12 on. */
    @Composable
    private fun GlanceModifier.card() = fillMaxSize()
        .appWidgetBackground()
        .background(GlanceTheme.colors.surface)
        .cornerRadius(16.dp)

    /**
     * Opens the locus through the same `lociate://locus/<id>` route notifications
     * use, so `DeepLinkValidator` still vets the id — the widget is not a trusted
     * caller just because it ships in the same APK.
     */
    private fun deepLinkIntent(context: Context, locusId: String): Intent =
        Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = Uri.parse("lociate://locus/$locusId")
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }

    @Composable
    private fun EmptyState() {
        val context = LocalContext.current
        CenteredMessage(
            title = context.getString(R.string.widget_empty),
            body = null,
            onClickIntent = Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }

    @Composable
    private fun LockedState() {
        val context = LocalContext.current
        CenteredMessage(
            title = context.getString(R.string.widget_locked_title),
            body = context.getString(R.string.widget_locked_body),
            // Tapping the locked state should reach the paywall, not the map.
            onClickIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                data = Uri.parse("lociate://paywall")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        )
    }

    @Composable
    private fun CenteredMessage(title: String, body: String?, onClickIntent: Intent) {
        Column(
            modifier = GlanceModifier
                .card()
                .clickable(actionStartActivity(onClickIntent))
                .padding(12.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Image(
                provider = ImageProvider(R.drawable.brand_mark),
                contentDescription = null,
                colorFilter = ColorFilter.tint(GlanceTheme.colors.primary),
                modifier = GlanceModifier.size(48.dp)
            )
            Spacer(GlanceModifier.height(6.dp))
            Text(
                text = title,
                style = TextStyle(
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    textAlign = TextAlign.Center,
                    color = GlanceTheme.colors.onSurface
                )
            )
            if (body != null) {
                Spacer(GlanceModifier.height(2.dp))
                Text(text = body, style = detailStyle().copy(textAlign = TextAlign.Center))
            }
        }
    }
}

/** The app's colours, not the wallpaper's (US-341). */
private val BrandColors = ColorProviders(light = LightColors, dark = DarkColors)

/** Registered in AndroidManifest.xml against nearby_loci_widget_info.xml. */
class NearbyLociWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = NearbyLociWidget()
}
