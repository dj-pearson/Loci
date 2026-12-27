package app.lociate.android.ui.screen.map

import app.lociate.android.domain.model.Locus
import app.lociate.android.util.HaversineDistance
import java.time.Instant
import java.time.ZoneId

enum class NoteSort { NEAREST, NEWEST, OLDEST }

enum class NotePeriod { TODAY, THIS_WEEK, EARLIER }

data class ListedNote(
    val note: Locus,
    /**
     * False for a note received from another household member, which only they can change.
     * True for one that an earlier account recorded on this phone.
     */
    val isMine: Boolean,
    /** From where the user was last seen; set only when sorting by it. */
    val distanceMeters: Double? = null
) {
    val id: String get() = note.id.toString()
}

/** @param period null when the list is not ordered by date. */
data class NoteSection(val period: NotePeriod?, val notes: List<ListedNote>)

/** How the list is ordered and grouped (US-337). The same groups as iOS. */
object NoteOrder {

    fun arrange(
        notes: List<ListedNote>,
        sort: NoteSort,
        position: Pair<Double, Double>?,
        now: Instant,
        zone: ZoneId
    ): List<NoteSection> {
        if (notes.isEmpty()) return emptyList()
        if (sort == NoteSort.NEAREST && position != null) {
            val measured = notes.map {
                it.copy(
                    distanceMeters = HaversineDistance.calculate(
                        position.first,
                        position.second,
                        it.note.latitude,
                        it.note.longitude
                    )
                )
            }
            return listOf(NoteSection(null, measured.sortedBy { it.distanceMeters }))
        }

        val today = now.atZone(zone).toLocalDate()
        val startOfToday = today.atStartOfDay(zone).toInstant()
        val startOfWeek = today.minusDays(7).atStartOfDay(zone).toInstant()
        val sorted = if (sort == NoteSort.OLDEST) {
            notes.sortedBy { it.note.createdAt }
        } else {
            notes.sortedByDescending { it.note.createdAt }
        }
        return sorted
            .groupBy {
                when {
                    it.note.createdAt >= startOfToday -> NotePeriod.TODAY
                    it.note.createdAt >= startOfWeek -> NotePeriod.THIS_WEEK
                    else -> NotePeriod.EARLIER
                }
            }
            .map { (period, group) -> NoteSection(period, group) }
    }
}
