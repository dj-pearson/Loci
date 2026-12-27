package app.lociate.android

import androidx.work.impl.WorkManagerImpl
import org.junit.rules.TestWatcher
import org.junit.runner.Description

/**
 * Removes the test WorkManager afterwards. It is static, so [AppStartupTest] would otherwise
 * find it in place of the one the application sets up.
 */
class ResetWorkManagerRule : TestWatcher() {
    override fun finished(description: Description) = WorkManagerImpl.setDelegate(null)
}
