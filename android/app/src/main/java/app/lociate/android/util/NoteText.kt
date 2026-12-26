package app.lociate.android.util

import android.content.Context
import android.text.format.DateFormat
import android.text.format.DateUtils
import java.time.Instant
import java.util.Calendar
import java.util.Locale
import kotlin.math.roundToInt

/** Date and time in the phone's language and its 12 or 24 hour setting. */
fun Instant.toNoteTime(context: Context): String = DateUtils.formatDateTime(
    context,
    toEpochMilli(),
    DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH
)

/** 65 becomes "1:05". */
fun formatDuration(seconds: Int): String = "%d:%02d".format(seconds / 60, seconds % 60)

/** The same units as the iOS app and widget. */
fun formatDistance(meters: Double, locale: Locale = Locale.getDefault()): String =
    if (meters.roundToInt() < 1000) {
        String.format(locale, "%d m", meters.roundToInt())
    } else {
        String.format(locale, "%.1f km", meters / 1000)
    }

/** 1320 becomes "22:00" or "10:00 PM", as the phone is set. */
fun formatTimeOfDay(context: Context, minuteOfDay: Int): String {
    val time = Calendar.getInstance().apply {
        set(Calendar.HOUR_OF_DAY, minuteOfDay / 60)
        set(Calendar.MINUTE, minuteOfDay % 60)
    }
    return DateFormat.getTimeFormat(context).format(time.time)
}
