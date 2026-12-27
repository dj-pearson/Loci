package app.lociate.android

import androidx.test.platform.app.InstrumentationRegistry
import app.lociate.android.util.SecurePreferences
import org.junit.rules.ExternalResource

/**
 * US-315: a fresh install opens onboarding, so tests about the main screens have to mark
 * it finished. Order this before the activity rule: the flag is read at launch.
 */
class OnboardingCompletedRule : ExternalResource() {
    override fun before() {
        SecurePreferences(InstrumentationRegistry.getInstrumentation().targetContext)
            .putBoolean(SecurePreferences.KEY_ONBOARDING_COMPLETED, true)
    }
}
