package app.lociate.android.ui.component

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.domain.model.Locus
import app.lociate.android.util.formatDistance
import app.lociate.android.util.toNoteTime

/**
 * One note in a list.
 *
 * @param modifier what a tap does; applied inside the row's shape.
 * @param sharedBy the author, when it is not the user.
 * @param trailing buttons that belong to the row.
 */
@Composable
fun NoteRow(
    note: Locus,
    modifier: Modifier = Modifier,
    sharedBy: String? = null,
    distanceMeters: Double? = null,
    isSelected: Boolean = false,
    leading: @Composable () -> Unit = {
        CategoryBadge(note.category, size = 44.dp, shape = RoundedCornerShape(10.dp))
    },
    trailing: @Composable () -> Unit = {}
) {
    val context = LocalContext.current
    val shape = RoundedCornerShape(14.dp)
    Surface(
        shape = shape,
        color = if (isSelected) {
            MaterialTheme.colorScheme.secondaryContainer
        } else {
            MaterialTheme.colorScheme.surfaceContainerLow
        },
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp)
    ) {
        Row(
            modifier = Modifier
                .clip(shape)
                .then(modifier)
                .padding(16.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            leading()
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = note.transcription.ifBlank {
                        note.locationName ?: stringResource(R.string.note_untitled)
                    },
                    style = MaterialTheme.typography.titleMedium,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                val place = note.locationName?.takeIf {
                    it.isNotBlank() && note.transcription.isNotBlank()
                }
                if (place != null) Detail(place)
                val time = note.createdAt.toNoteTime(context)
                Detail(
                    if (distanceMeters == null) {
                        time
                    } else {
                        stringResource(
                            R.string.note_distance_and_time,
                            formatDistance(distanceMeters),
                            time
                        )
                    }
                )
                if (sharedBy != null) Detail(stringResource(R.string.note_shared_by, sharedBy))
            }
            trailing()
        }
    }
}

@Composable
private fun Detail(text: String, color: Color = MaterialTheme.colorScheme.onSurfaceVariant) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodySmall,
        color = color,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis
    )
}
