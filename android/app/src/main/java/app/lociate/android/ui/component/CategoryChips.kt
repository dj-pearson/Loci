package app.lociate.android.ui.component

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.domain.model.LocusCategory

/** One row of filters. Tapping the selected one shows everything again. */
@Composable
fun CategoryFilterChips(
    selectedCategory: LocusCategory?,
    onCategorySelected: (LocusCategory?) -> Unit,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        ChoiceChip(
            label = stringResource(R.string.filter_all),
            isSelected = selectedCategory == null,
            onClick = { onCategorySelected(null) }
        )
        LocusCategory.entries.forEach { category ->
            val isSelected = selectedCategory == category
            CategoryChip(category, isSelected) {
                onCategorySelected(if (isSelected) null else category)
            }
        }
    }
}

/** All ten at once, to choose the one a note belongs to. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun CategorySelector(
    selectedCategory: LocusCategory,
    onCategorySelected: (LocusCategory) -> Unit,
    modifier: Modifier = Modifier
) {
    FlowRow(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        LocusCategory.entries.forEach { category ->
            CategoryChip(category, isSelected = selectedCategory == category) {
                onCategorySelected(category)
            }
        }
    }
}

@Composable
private fun CategoryChip(category: LocusCategory, isSelected: Boolean, onClick: () -> Unit) {
    ChoiceChip(stringResource(category.label), isSelected, onClick) {
        Icon(
            imageVector = category.icon,
            contentDescription = null,
            modifier = Modifier.size(18.dp),
            tint = category.tint(MaterialTheme.colorScheme)
        )
    }
}

/** One of several to choose from. Filled, because on the map it has streets behind it. */
@Composable
fun ChoiceChip(
    label: String,
    isSelected: Boolean,
    onClick: () -> Unit,
    icon: (@Composable () -> Unit)? = null
) {
    val scheme = MaterialTheme.colorScheme
    FilterChip(
        selected = isSelected,
        onClick = onClick,
        label = { Text(label) },
        leadingIcon = icon,
        colors = FilterChipDefaults.filterChipColors(
            containerColor = scheme.surfaceContainerLow,
            labelColor = scheme.onSurface,
            selectedContainerColor = scheme.secondaryContainer,
            selectedLabelColor = scheme.onSecondaryContainer
        ),
        border = FilterChipDefaults.filterChipBorder(
            enabled = true,
            selected = isSelected,
            borderColor = scheme.outlineVariant,
            selectedBorderColor = scheme.primary,
            selectedBorderWidth = 1.5.dp
        )
    )
}
