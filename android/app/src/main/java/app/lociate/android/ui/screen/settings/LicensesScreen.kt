package app.lociate.android.ui.screen.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.openLink

/** The open-source software in the app and the terms it comes with (US-335). */
@Composable
fun LicensesScreen(onBack: () -> Unit) {
    val links = LocalUriHandler.current
    Column(modifier = Modifier.fillMaxSize()) {
        BackTopBar(stringResource(R.string.licenses_title), onBack)
        LazyColumn(
            contentPadding = PaddingValues(24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item { LicenseTitle(stringResource(R.string.licenses_apache)) }
            items(APACHE) { Text(it, style = MaterialTheme.typography.bodyLarge) }
            item {
                TextButton(onClick = { links.openLink(APACHE_URL) }) {
                    Text(stringResource(R.string.licenses_read))
                }
            }
            item { LicenseTitle(stringResource(R.string.licenses_mit)) }
            items(MIT) { (name, copyright) ->
                Column {
                    Text(name, style = MaterialTheme.typography.bodyLarge)
                    Text(
                        text = copyright,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
            // This license asks for its text to travel with the software.
            item { Text(MIT_TEXT, style = MaterialTheme.typography.bodySmall) }
        }
    }
}

@Composable
private fun LicenseTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.semantics { heading() }
    )
}

private const val APACHE_URL = "https://www.apache.org/licenses/LICENSE-2.0"

private val APACHE = listOf(
    "AndroidX and Jetpack Compose",
    "Dagger and Hilt",
    "Firebase Android SDK",
    "Kotlin, kotlinx.coroutines and kotlinx.serialization",
    "Ktor",
    "Maps Compose and Maps SDK for Android Utility Library",
    "OkHttp",
    "Timber"
)

private val MIT = listOf(
    "RevenueCat Purchases" to "Copyright (c) 2018 RevenueCat, Inc.",
    "Sentry" to "Copyright (c) 2019 Sentry\n" +
        "Copyright (c) 2015 Salomon BRYS for Android ANRWatchDog",
    "supabase-kt" to "Copyright (c) 2025 Jan Tennert"
)

/** A legal text, so it is not translated. */
private val MIT_TEXT = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this
    software and associated documentation files (the "Software"), to deal in the Software
    without restriction, including without limitation the rights to use, copy, modify, merge,
    publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons
    to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or
    substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
    INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
    PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE
    FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
    OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
    DEALINGS IN THE SOFTWARE.
""".trimIndent().replace(Regex("(?<!\n)\n(?!\n)"), " ")
