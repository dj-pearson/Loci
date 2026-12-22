package app.lociate.android.ui.screen.onboarding

import android.Manifest
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.ui.component.BrandMark
import app.lociate.android.ui.component.readableWidth
import app.lociate.android.util.AppPermissions
import kotlinx.coroutines.launch

internal enum class OnboardingPage(
    /** Null shows the brand mark. */
    val icon: ImageVector?,
    @StringRes val title: Int,
    @StringRes val body: Int,
    @StringRes val primaryAction: Int,
    /** Requested by the primary button. Empty for pages that only explain. */
    val permissions: List<String> = emptyList()
) {
    INTRO(
        null,
        R.string.onboarding_intro_title,
        R.string.onboarding_intro_body,
        R.string.onboarding_get_started
    ),

    // Foreground only. Background access is asked for later, on the reminders screen,
    // after its own disclosure.
    LOCATION(
        Icons.Default.LocationOn,
        R.string.onboarding_location_title,
        R.string.onboarding_location_body,
        R.string.onboarding_location_allow,
        AppPermissions.LOCATION
    ),
    MICROPHONE(
        Icons.Default.Mic,
        R.string.onboarding_mic_title,
        R.string.onboarding_mic_body,
        R.string.onboarding_mic_allow,
        listOf(Manifest.permission.RECORD_AUDIO)
    ),
    NOTIFICATIONS(
        Icons.Default.Notifications,
        R.string.onboarding_notifications_title,
        R.string.onboarding_notifications_body,
        R.string.onboarding_notifications_allow,
        listOf(Manifest.permission.POST_NOTIFICATIONS)
    ),
    FIRST_NOTE(
        null,
        R.string.onboarding_ready_title,
        R.string.onboarding_ready_body,
        R.string.onboarding_record_first
    );

    companion object {
        /** Before Android 13 there is no notification permission to ask for. */
        fun pagesFor(sdkInt: Int): List<OnboardingPage> =
            entries.filter { it != NOTIFICATIONS || sdkInt >= Build.VERSION_CODES.TIRAMISU }
    }
}

/**
 * First-run introduction (US-315).
 *
 * Every page moves on whatever the user answers, so refusing a permission never traps
 * them; the recording and reminders screens ask again when it matters.
 */
@Composable
fun OnboardingScreen(
    onComplete: () -> Unit,
    onRecordFirstNote: () -> Unit,
    onLocationGranted: () -> Unit
) {
    val pages = OnboardingPage.pagesFor(Build.VERSION.SDK_INT)
    val pagerState = rememberPagerState(pageCount = { pages.size })
    val scope = rememberCoroutineScope()

    fun goTo(page: Int) {
        scope.launch { pagerState.animateScrollToPage(page.coerceIn(pages.indices)) }
    }

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { results ->
        if (AppPermissions.LOCATION.any { results[it] == true }) onLocationGranted()
        goTo(pagerState.currentPage + 1)
    }

    BackHandler(enabled = pagerState.currentPage > 0) { goTo(pagerState.currentPage - 1) }

    Column(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 24.dp, end = 8.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = stringResource(
                    R.string.onboarding_progress,
                    pagerState.currentPage + 1,
                    pages.size
                ),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            TextButton(onClick = onComplete) { Text(stringResource(R.string.onboarding_skip)) }
        }

        HorizontalPager(state = pagerState, modifier = Modifier.weight(1f)) { index ->
            val page = pages[index]
            OnboardingPageContent(
                page = page,
                onPrimary = {
                    when {
                        page == OnboardingPage.FIRST_NOTE -> onRecordFirstNote()
                        page.permissions.isEmpty() -> goTo(index + 1)
                        else -> permissionLauncher.launch(page.permissions.toTypedArray())
                    }
                },
                onSecondary = {
                    if (page == OnboardingPage.FIRST_NOTE) onComplete() else goTo(index + 1)
                }
            )
        }
    }
}

/**
 * The buttons sit at the bottom, under the thumb, while there is room. Otherwise they scroll
 * with the text, so nothing is cut off at 200% font size or in landscape.
 */
@Composable
private fun OnboardingPageContent(
    page: OnboardingPage,
    onPrimary: () -> Unit,
    onSecondary: () -> Unit
) {
    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .readableWidth()
                .verticalScroll(rememberScrollState())
                .heightIn(min = maxHeight)
                .padding(24.dp),
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            Column(
                modifier = Modifier.padding(top = 48.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                PageMark(page)
                Text(
                    text = stringResource(page.title),
                    style = MaterialTheme.typography.displaySmall,
                    modifier = Modifier.semantics { heading() }
                )
                Text(
                    text = stringResource(page.body),
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Column {
                Button(onClick = onPrimary, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(page.primaryAction))
                }
                if (page != OnboardingPage.INTRO) {
                    TextButton(onClick = onSecondary, modifier = Modifier.fillMaxWidth()) {
                        Text(
                            stringResource(
                                if (page == OnboardingPage.FIRST_NOTE) {
                                    R.string.onboarding_open_map
                                } else {
                                    R.string.not_now
                                }
                            )
                        )
                    }
                }
            }
        }
    }
}

/** The app's own mark first and last; in between, what is being asked for. */
@Composable
private fun PageMark(page: OnboardingPage) {
    if (page.icon == null) {
        BrandMark(size = 112.dp)
    } else {
        Icon(
            imageVector = page.icon,
            contentDescription = null,
            modifier = Modifier.size(72.dp),
            tint = MaterialTheme.colorScheme.primary
        )
    }
}
