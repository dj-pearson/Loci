package app.lociate.android.ui.screen.settings

import androidx.annotation.ArrayRes
import androidx.annotation.RawRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.stringArrayResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.ui.component.ScreenFrame
import app.lociate.android.ui.component.alignTextButton
import app.lociate.android.ui.component.listPadding
import app.lociate.android.ui.component.openLink

/** The open-source software in the app and the terms it comes with (US-335). */
@Composable
fun LicensesScreen(onBack: () -> Unit) {
    val links = LocalUriHandler.current
    val apacheUrl = stringResource(R.string.license_apache_url)
    ScreenFrame(stringResource(R.string.licenses_title), onBack) {
        LazyColumn(
            contentPadding = listPadding(all = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(horizontal = 24.dp)
        ) {
            item { LicenseTitle(stringResource(R.string.licenses_apache)) }
            item { Software(R.array.apache_software) }
            item {
                TextButton(
                    onClick = { links.openLink(apacheUrl) },
                    modifier = Modifier.alignTextButton()
                ) {
                    Text(stringResource(R.string.licenses_read))
                }
            }
            // These two ask for their text to travel with the software.
            item { LicenseTitle(stringResource(R.string.licenses_mit)) }
            item { Software(R.array.mit_software) }
            item { LicenseText(R.raw.license_mit) }
            item { LicenseTitle(stringResource(R.string.licenses_ofl)) }
            item { Software(R.array.ofl_software) }
            item { LicenseText(R.raw.license_ofl) }
        }
    }
}

@Composable
private fun LicenseTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.padding(top = 12.dp).semantics { heading() }
    )
}

@Composable
private fun Software(@ArrayRes names: Int) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        stringArrayResource(names).forEach {
            Text(it, style = MaterialTheme.typography.bodyLarge)
        }
    }
}

@Composable
private fun LicenseText(@RawRes id: Int) {
    val resources = LocalContext.current.resources
    val text = remember(id) { resources.openRawResource(id).bufferedReader().use { it.readText() } }
    Text(
        text = text.trim(),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant
    )
}
