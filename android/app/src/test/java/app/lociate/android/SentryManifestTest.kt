package app.lociate.android

import android.app.Application
import android.content.pm.PackageManager
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertFalse
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** With auto-init on and no DSN, Sentry's provider throws and the app dies at launch. */
@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class SentryManifestTest {
    @Test
    fun `Sentry does not start itself`() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val metaData = context.packageManager
            .getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
            .metaData
        assertFalse(metaData.getBoolean("io.sentry.auto-init", true))
    }
}
