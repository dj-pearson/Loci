package app.lociate.android.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Modifier
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import androidx.navigation.compose.rememberNavController
import app.lociate.android.service.BiometricLockService
import app.lociate.android.ui.component.BiometricLockGate
import app.lociate.android.ui.component.setHiddenFromRecents
import app.lociate.android.ui.navigation.LociateNavHost
import app.lociate.android.ui.theme.LociateTheme
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.launch

// US-212: FragmentActivity, not ComponentActivity — BiometricPrompt requires a
// FragmentActivity host. `setContent` works either way, since FragmentActivity is
// itself a ComponentActivity.
@AndroidEntryPoint
class MainActivity : FragmentActivity() {

    @Inject
    lateinit var biometricLockService: BiometricLockService

    private val launchViewModel: LaunchViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        // Before super: it swaps the launch theme for the app's own.
        installSplashScreen()
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        // US-212: evaluate the lock before the first composition, so protected
        // content is never briefly visible on a cold start.
        lockUnlessRecreated()

        // US-323: before the first frame, and again whenever the setting changes.
        setHiddenFromRecents(biometricLockService.isEnabled.value)
        lifecycleScope.launch {
            biometricLockService.isEnabled.collect { setHiddenFromRecents(it) }
        }

        // US-312: not after a rotation, and not when reopened from Recents, where Android
        // replays the original intent with a link that has already been used.
        val isFromHistory = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !isFromHistory) launchViewModel.handleIntent(intent)

        setContent {
            LociateTheme {
                val isLocked by biometricLockService.isLocked.collectAsState()
                // Both outlive the lock, so unlocking returns to the same screen with its
                // scroll position, form fields and unsaved recording.
                val navController = rememberNavController()
                val savedScreens = rememberSaveableStateHolder()

                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = MaterialTheme.colorScheme.background
                ) {
                    if (isLocked) {
                        // In place of the app, not on top of it: dialogs have windows of
                        // their own and would show, and be read out, above an overlay.
                        BiometricLockGate(biometricLockService)
                    } else {
                        savedScreens.SaveableStateProvider("app") {
                            LociateNavHost(launchViewModel, navController)
                        }
                    }
                }
            }
        }
    }

    /** The activity is singleTop, so a link or notification lands here while it is running. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        launchViewModel.handleIntent(intent)
    }

    override fun onStart() {
        super.onStart()
        launchViewModel.onForeground()
        lockUnlessRecreated()
        launchViewModel.isRecreating = false
    }

    /** Rotating the phone stops and starts the activity, but the user never left. */
    private fun lockUnlessRecreated() {
        if (!launchViewModel.isRecreating) biometricLockService.lockIfNeeded()
    }

    override fun onStop() {
        super.onStop()
        if (isChangingConfigurations) {
            launchViewModel.isRecreating = true
            return
        }
        // US-212: lock immediately and discard the grace period, matching the iOS
        // hardening from US-175 — otherwise anyone who picks up a briefly-unlocked
        // device can reopen the app.
        biometricLockService.recordBackgroundTransition()
    }
}
