package app.lociate.android.data.repository

import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.repository.LocusRepository
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first

/** The user's archived notes, and the way back from there (US-333). */
@Singleton
class ArchivedNotes @Inject constructor(
    private val locusRepository: LocusRepository,
    private val entitlements: EntitlementRepository
) {
    val notes: Flow<List<Locus>> = locusRepository.observeArchived()

    /**
     * Makes a note active again.
     *
     * @return false when the plan has no room for it. Archived notes don't count, so
     *   without this check archiving would be a way around the free limit.
     */
    suspend fun restore(id: String): Boolean {
        val active = locusRepository.observeOwnActiveCount().first()
        if (active >= entitlements.tier.value.maxLoci) return false
        locusRepository.unarchive(id)
        return true
    }
}
