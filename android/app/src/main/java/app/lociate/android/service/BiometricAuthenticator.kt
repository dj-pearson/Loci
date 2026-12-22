package app.lociate.android.service

import android.app.KeyguardManager
import android.content.Context
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.withResumed
import app.lociate.android.R
import dagger.Binds
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import timber.log.Timber

/** The system's own unlock prompt, separate from the lock's rules so those can be tested. */
interface BiometricAuthenticator {
    /** False when the device has neither a biometric nor a PIN, pattern or password. */
    fun canAuthenticate(): Boolean

    /** Shows the prompt. False when the user fails or cancels it. */
    suspend fun prompt(activity: FragmentActivity): Boolean
}

@Singleton
class SystemBiometricAuthenticator @Inject constructor(
    @ApplicationContext private val context: Context
) : BiometricAuthenticator {

    /**
     * A screen lock is enough by itself. Asking the keyguard as well matters because, with
     * the fingerprint reader unavailable, some devices report an error although the PIN
     * would still work.
     */
    override fun canAuthenticate(): Boolean =
        BiometricManager.from(context).canAuthenticate(AUTHENTICATORS) ==
            BiometricManager.BIOMETRIC_SUCCESS ||
            context.getSystemService(KeyguardManager::class.java)?.isDeviceSecure == true

    override suspend fun prompt(activity: FragmentActivity): Boolean {
        // BiometricPrompt ignores the request, without a callback, unless it can add its
        // fragment. Waiting avoids a prompt that never answers.
        activity.withResumed { }
        return suspendCancellableCoroutine { continuation ->
            val callback = object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(
                    result: BiometricPrompt.AuthenticationResult
                ) {
                    if (continuation.isActive) continuation.resume(true)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    Timber.d("Biometric auth error $errorCode: $errString")
                    if (continuation.isActive) continuation.resume(false)
                }

                override fun onAuthenticationFailed() {
                    // One attempt that did not match. The prompt stays up, so this is not
                    // the answer yet.
                    Timber.d("Biometric attempt did not match")
                }
            }

            val prompt =
                BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback)
            prompt.authenticate(
                BiometricPrompt.PromptInfo.Builder()
                    .setTitle(activity.getString(R.string.biometric_prompt_title))
                    .setSubtitle(activity.getString(R.string.biometric_prompt_subtitle))
                    // With DEVICE_CREDENTIAL allowed no negative button may be set; the
                    // system offers the PIN itself.
                    .setAllowedAuthenticators(AUTHENTICATORS)
                    .build()
            )
            continuation.invokeOnCancellation { prompt.cancelAuthentication() }
        }
    }

    private companion object {
        /** STRONG would hide the feature on a large share of devices. */
        const val AUTHENTICATORS = BIOMETRIC_WEAK or DEVICE_CREDENTIAL
    }
}

@Module
@InstallIn(SingletonComponent::class)
abstract class BiometricModule {
    @Binds
    @Singleton
    abstract fun bindBiometricAuthenticator(
        impl: SystemBiometricAuthenticator
    ): BiometricAuthenticator
}
