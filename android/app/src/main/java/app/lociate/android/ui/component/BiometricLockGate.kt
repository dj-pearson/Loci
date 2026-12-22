package app.lociate.android.ui.component

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.lociate.android.R
import app.lociate.android.service.BiometricLockService
import kotlinx.coroutines.launch

/**
 * What the app shows while [BiometricLockService.isLocked] (US-212, US-323).
 *
 * If the device credential was removed after the lock was turned on, no prompt can
 * succeed. The gate then says so and leads to the settings page that fixes it. It does not
 * open the app instead, because that would turn the lock off for whoever holds the phone.
 */
@Composable
fun BiometricLockGate(
    biometricLockService: BiometricLockService,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val activity = context.findActivity() as? FragmentActivity
    var canAuthenticate by remember { mutableStateOf(biometricLockService.canAuthenticate()) }

    fun prompt() {
        val host = activity ?: return
        scope.launch { biometricLockService.authenticate(host) }
    }

    // The user may be coming back from setting up a screen lock.
    LifecycleResumeEffect(Unit) {
        canAuthenticate = biometricLockService.canAuthenticate()
        onPauseOrDispose { }
    }

    // Prompt on appearance so the user is not made to tap twice to get in.
    LaunchedEffect(canAuthenticate) { if (canAuthenticate) prompt() }

    Surface(
        modifier = modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            Icon(
                imageVector = Icons.Default.Lock,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary
            )
            Spacer(Modifier.height(16.dp))
            Text(
                text = stringResource(R.string.biometric_locked_message),
                style = MaterialTheme.typography.titleMedium,
                textAlign = TextAlign.Center
            )
            if (canAuthenticate) {
                Spacer(Modifier.height(24.dp))
                Button(onClick = { prompt() }) {
                    Text(stringResource(R.string.biometric_unlock))
                }
            } else {
                Spacer(Modifier.height(8.dp))
                Text(
                    text = stringResource(R.string.biometric_credential_missing),
                    style = MaterialTheme.typography.bodyLarge,
                    textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(24.dp))
                Button(onClick = { context.openScreenLockSettings() }) {
                    Text(stringResource(R.string.set_up_screen_lock))
                }
            }
        }
    }
}
