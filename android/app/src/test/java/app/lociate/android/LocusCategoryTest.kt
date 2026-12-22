package app.lociate.android

import com.google.common.truth.Truth.assertThat
import app.lociate.android.domain.model.LocusCategory
import org.junit.Test

class LocusCategoryTest {

    @Test
    fun `fromString returns correct category`() {
        assertThat(LocusCategory.fromString("FOOD")).isEqualTo(LocusCategory.FOOD)
        assertThat(LocusCategory.fromString("food")).isEqualTo(LocusCategory.FOOD)
        assertThat(LocusCategory.fromString("Food")).isEqualTo(LocusCategory.FOOD)
    }

    @Test
    fun `fromString returns GENERAL for unknown`() {
        assertThat(LocusCategory.fromString("unknown")).isEqualTo(LocusCategory.GENERAL)
        assertThat(LocusCategory.fromString("")).isEqualTo(LocusCategory.GENERAL)
    }

    @Test
    fun `all 10 categories exist`() {
        assertThat(LocusCategory.entries).hasSize(10)
    }

    /** The names are what the database, the server and iOS store; only the label is translated. */
    @Test
    fun `the stored names never change and each has its own label`() {
        assertThat(LocusCategory.entries.map { it.name }).containsExactly(
            "GENERAL", "FOOD", "SHOPPING", "PARKING", "HEALTH", "TRAVEL", "TIP", "WARNING", "HOME", "OUTDOOR"
        )
        assertThat(LocusCategory.entries.map { it.label }.toSet()).hasSize(10)
    }
}
