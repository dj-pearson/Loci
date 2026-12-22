package app.lociate.android

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.filterToOne
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.printToString
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.hilt.work.HiltWorkerFactory
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.Configuration
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.local.converter.toEntity
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.remote.api.AuthGateway
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.EdgeApi
import app.lociate.android.data.remote.api.HouseholdRemote
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.ProfileRemote
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.data.remote.api.SyncRemote
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.di.RepositoryModule
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AndroidDeviceInfoProvider
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.BiometricAuthenticator
import app.lociate.android.service.BiometricModule
import app.lociate.android.service.DeviceInfoProvider
import app.lociate.android.service.PushTokens
import app.lociate.android.service.Store
import app.lociate.android.ui.MainActivity
import app.lociate.android.ui.navigation.Screen
import app.lociate.android.util.AppConstants
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.util.SecurePreferences
import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import dagger.Binds
import dagger.Lazy
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.android.testing.BindValue
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import dagger.hilt.android.testing.HiltTestApplication
import dagger.hilt.android.testing.UninstallModules
import dagger.hilt.components.SingletonComponent
import io.mockk.coEvery
import io.mockk.mockk
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowMediaPlayer
import org.robolectric.shadows.ShadowNetwork
import org.robolectric.shadows.util.DataSource

/**
 * US-340 to US-342: every screen in the real activity, reached the way a user reaches it.
 * Only the server, the store and the fingerprint sensor are stand-ins.
 */
@HiltAndroidTest
@UninstallModules(BiometricModule::class, RepositoryModule::class)
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = HiltTestApplication::class, qualifiers = "w393dp-h851dp-420dpi")
class AppScreensTest {

    /** What stays real of the module this test replaces. */
    @Module
    @InstallIn(SingletonComponent::class)
    abstract class OnThisPhone {
        @Binds
        abstract fun loci(impl: LocusRepositoryImpl): LocusRepository

        @Binds
        abstract fun device(impl: AndroidDeviceInfoProvider): DeviceInfoProvider
    }

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    @get:Rule(order = 0)
    val hiltRule = HiltAndroidRule(this)

    @get:Rule(order = 1)
    val compose = createEmptyComposeRule()

    private val fakeAuthenticator = FakeAuthenticator()
    private val fakeGateway = FakeAuthGateway()
    private val fakeStore = FakeStore()
    private val fakeHouseholds = FakeHouseholdRemote()

    @BindValue
    val authenticator: BiometricAuthenticator = fakeAuthenticator

    @BindValue
    val gateway: AuthGateway = fakeGateway

    @BindValue
    val sync: SyncRemote = FakeSyncRemote().apply { auth = USER }

    @BindValue
    val households: HouseholdRemote = fakeHouseholds

    @BindValue
    val profiles: ProfileRemote = FakeProfileRemote()

    @BindValue
    val push: PushTokens = mockk(relaxed = true)

    @BindValue
    val edge: EdgeApi = mockk { coEvery { post(any(), any()) } returns JsonObject(emptyMap()) }

    @BindValue
    val store: Store = fakeStore

    @Inject
    lateinit var workerFactory: HiltWorkerFactory

    @Inject
    lateinit var locusDao: LocusDao

    @Inject
    lateinit var preferences: SecurePreferences

    @Inject
    lateinit var authRepository: Lazy<AuthRepository>

    @Inject
    lateinit var profileRepository: Lazy<ProfileRepository>

    @Inject
    lateinit var householdRepository: Lazy<HouseholdRepository>

    @Inject
    lateinit var entitlements: Lazy<EntitlementRepository>

    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val scope = CoroutineScope(Dispatchers.Default)
    private var scenario: ActivityScenario<MainActivity>? = null

    @Before
    fun setUp() {
        hiltRule.inject()
        WorkManagerTestInitHelper.initializeTestWorkManager(
            context,
            Configuration.Builder().setWorkerFactory(workerFactory).build()
        )
        preferences.putBoolean(SecurePreferences.KEY_ONBOARDING_COMPLETED, true)
        addNote()
    }

    @After
    fun tearDown() {
        scenario?.close()
        scope.cancel()
    }

    /** The only note, untouched by whatever an earlier round did to it. */
    private fun addNote() = runBlocking {
        val audio = File(AudioRecorderService.audioDirectory(context), "note.m4a").apply { writeText("audio") }
        ShadowMediaPlayer.addMediaInfo(
            DataSource.toDataSource(audio.path),
            ShadowMediaPlayer.MediaInfo(5_000, 0)
        )
        locusDao.getAllIds().forEach { locusDao.deleteById(it) }
        locusDao.insert(
            Locus(
                latitude = 1.0,
                longitude = 1.0,
                audioFilePath = audio.path,
                locationName = "Mill Lane",
                transcription = NOTE
            ).toEntity()
        )
    }

    private fun signIn(tier: SubscriptionTier = SubscriptionTier.FAMILY) = runBlocking {
        // LociateApplication does this, and a Hilt test runs without it.
        scope.launch { entitlements.get().follow(authRepository.get().authState) }
        fakeStore.tiers[USER] = tier
        withTimeout(WAIT_MS) {
            authRepository.get().signIn(EMAIL, PASSWORD)
            profileRepository.get().profile.first { it != null }
            entitlements.get().tier.first { it == tier }
        }
    }

    private fun joinHousehold() = runBlocking {
        fakeHouseholds.snapshot = household(ownerId = ME, name = HOUSEHOLD)
        householdRepository.get().refresh(ME)
    }

    private fun launch(link: String? = null) {
        scenario?.close()
        val intent = Intent(context, MainActivity::class.java)
        if (link != null) intent.data = Uri.parse(link)
        scenario = ActivityScenario.launch(intent)
        showSystemBars()
    }

    /** Robolectric has no system bars of its own. */
    private fun showSystemBars() {
        scenario!!.onActivity {
            val bar = (BAR_DP * it.resources.displayMetrics.density).toInt()
            ViewCompat.dispatchApplyWindowInsets(
                it.window.decorView,
                WindowInsetsCompat.Builder()
                    .setInsets(WindowInsetsCompat.Type.statusBars(), Insets.of(0, bar, 0, 0))
                    .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, bar))
                    .build()
            )
        }
        compose.waitForIdle()
    }

    private fun text(id: Int) = context.getString(id)

    private fun isShown(matcher: SemanticsMatcher) =
        compose.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty()

    private fun await(what: String, matcher: SemanticsMatcher) =
        compose.waitUntil("$what is shown", WAIT_MS) { isShown(matcher) }

    /** Scrolls there first, as a thumb would, when it is in something that scrolls. */
    private fun SemanticsNodeInteraction.press() {
        try {
            performScrollTo()
        } catch (_: AssertionError) {
            // It does not scroll.
        }
        performClick()
        compose.waitForIdle()
    }

    private fun tap(id: Int) {
        val matcher = (hasText(text(id)) or hasContentDescription(text(id))) and hasClickAction()
        await(text(id), matcher)
        compose.onNode(matcher).press()
    }

    // --- Every route ---

    /** Compiles only while it covers every screen there is. */
    private fun walkTo(screen: Screen) {
        when (screen) {
            Screen.Onboarding -> {
                preferences.putBoolean(SecurePreferences.KEY_ONBOARDING_COMPLETED, false)
                launch()
                preferences.putBoolean(SecurePreferences.KEY_ONBOARDING_COMPLETED, true)
            }
            // The link in the e-mail that ForgotPassword sends.
            Screen.NewPassword -> {
                walkTo(Screen.ForgotPassword)
                compose.onNode(hasSetTextAction()).performTextInput(EMAIL)
                tap(R.string.send_reset_link)
                await("the answer", hasText(EMAIL, substring = true) and !hasSetTextAction())
                launch("$CALLBACK?code=34e770dd-9ff9-416c-87fa-43b31d7ef225")
            }
            Screen.Map -> launch()
            Screen.LocusList -> fromMap(R.string.nav_list)
            Screen.Settings -> fromMap(R.string.nav_settings)
            Screen.Recording -> fromMap(R.string.record_button_label)
            Screen.Search -> fromMap(R.string.search_title)
            Screen.Detail -> {
                fromMap(R.string.nav_list)
                await("the note", hasText(NOTE, substring = true))
                compose.onNode(hasText(NOTE, substring = true)).press()
            }
            Screen.SignIn -> fromSettings(R.string.sign_in)
            Screen.SignUp -> fromSettings(R.string.sign_in, R.string.go_to_sign_up)
            Screen.ForgotPassword -> fromSettings(R.string.sign_in, R.string.forgot_password)
            Screen.Reminders -> fromSettings(R.string.reminders_title)
            Screen.CreateHousehold -> fromSettings(R.string.household_create)
            Screen.JoinHousehold -> fromSettings(R.string.household_join)
            Screen.HouseholdMembers -> {
                signIn()
                fromSettings(R.string.household_create)
                await("the name field", hasSetTextAction())
                compose.onNode(hasSetTextAction()).performTextInput(HOUSEHOLD)
                tap(R.string.household_create)
            }
            Screen.Paywall -> fromSettings(R.string.plan_upgrade)
            Screen.Data -> fromSettings(R.string.data_title)
            Screen.Archived -> fromSettings(R.string.archived_title)
            Screen.Licenses -> fromSettings(R.string.licenses_title)
            Screen.SecurityAuditLog -> fromSettings(R.string.security_audit_log)
        }
    }

    private fun fromMap(vararg taps: Int) {
        launch()
        taps.forEach(::tap)
    }

    private fun fromSettings(vararg taps: Int) = fromMap(R.string.nav_settings, *taps)

    /** The title in its top bar, or null for the few screens without one. */
    private fun titleOf(screen: Screen): String? = when (screen) {
        Screen.Onboarding, Screen.Map, Screen.Recording -> null
        Screen.NewPassword -> text(R.string.new_password_title)
        Screen.LocusList -> text(R.string.notes_title)
        Screen.Settings -> text(R.string.settings_title)
        Screen.Search -> text(R.string.search_title)
        Screen.Detail -> text(R.string.note_title)
        Screen.SignIn -> text(R.string.sign_in_title)
        Screen.SignUp -> text(R.string.sign_up_title)
        Screen.ForgotPassword -> text(R.string.reset_password_title)
        Screen.Reminders -> text(R.string.reminders_title)
        Screen.CreateHousehold -> text(R.string.household_create)
        Screen.JoinHousehold -> text(R.string.household_join)
        Screen.HouseholdMembers -> HOUSEHOLD
        Screen.Paywall -> text(R.string.paywall_title)
        Screen.Data -> text(R.string.data_title)
        Screen.Archived -> text(R.string.archived_title)
        Screen.Licenses -> text(R.string.licenses_title)
        Screen.SecurityAuditLog -> text(R.string.security_audit_log)
    }

    /** Material's top bar: the smallest traversal group around the title that does not scroll. */
    private fun topBar(title: String) =
        SemanticsMatcher.keyIsDefined(SemanticsProperties.IsTraversalGroup) and
            hasAnyDescendant(hasText(title)) and !hasScrollAction() and
            !hasAnyDescendant(hasScrollAction()) and !hasAnyAncestor(hasScrollAction()) and
            !hasAnyDescendant(SemanticsMatcher.keyIsDefined(SemanticsProperties.IsTraversalGroup)) and
            // Buttons and the bottom bar are groups too.
            !hasClickAction() and !hasAnyDescendant(isSelected())

    private fun signOf(screen: Screen): SemanticsMatcher = when (screen) {
        Screen.Onboarding -> hasText(text(R.string.onboarding_intro_title))
        Screen.Map -> hasContentDescription(text(R.string.record_button_label))
        Screen.Recording -> hasText(text(R.string.record_title))
        else -> topBar(titleOf(screen)!!)
    }

    @Test
    fun everyScreenOpensFromTheInterfaceAndLeadsBack() {
        val screens = everyScreen()
        assertThat(screens.size).isAtLeast(20)
        for (screen in screens) {
            walkTo(screen)
            await(screen.route, signOf(screen))

            if (screen in TABS || screen == Screen.Onboarding) continue
            val way = if (screen == Screen.Recording) R.string.close else R.string.back
            compose.onNodeWithContentDescription(text(way)).performClick()
            compose.waitUntil("${screen.route} is left", WAIT_MS) { !isShown(signOf(screen)) }
        }
    }

    /** The ones that end up signed in come last; the others are for someone who is not. */
    private fun everyScreen(): List<Screen> = Screen::class.java.declaredClasses
        .filter { Screen::class.java.isAssignableFrom(it) }
        .map { it.getField("INSTANCE").get(null) as Screen }
        .sortedBy { listOf(Screen.NewPassword, Screen.HouseholdMembers).indexOf(it) }

    @Test
    fun theTopBarStartsAtTheTopAndMakesRoomForTheStatusBarOnce() {
        for (screen in everyScreen()) {
            val title = titleOf(screen) ?: continue
            walkTo(screen)
            await(screen.route, topBar(title))
            showSystemBars()

            val density = context.resources.displayMetrics.density
            val bounds = compose.onNode(topBar(title)).fetchSemanticsNode().boundsInWindow
            assertWithMessage("${screen.route}: top").that(bounds.top).isEqualTo(0f)
            assertWithMessage("${screen.route}: height").that(bounds.height / density)
                .isWithin(1f).of(TOP_BAR_DP + BAR_DP)
        }
    }

    @Test
    fun withoutATopBarTheButtonsAreStillBelowTheStatusBar() {
        val firstButtons = mapOf(
            Screen.Onboarding to hasText(text(R.string.onboarding_skip)),
            Screen.Map to hasContentDescription(text(R.string.search_title)),
            Screen.Recording to hasContentDescription(text(R.string.close))
        )
        for ((screen, button) in firstButtons) {
            walkTo(screen)
            await(screen.route, signOf(screen))
            showSystemBars()
            val density = context.resources.displayMetrics.density
            val top = compose.onNode(button).fetchSemanticsNode().boundsInWindow.top / density
            assertWithMessage(screen.route).that(top).isAtLeast(BAR_DP)
            assertWithMessage(screen.route).that(top).isAtMost(BAR_DP * 2 + OFFLINE_BANNER_DP)
        }
    }

    // --- Settings, read aloud ---

    @Test
    fun everySwitchInSettingsIsOneNodeWithItsNameAndState() {
        signIn()
        walkTo(Screen.Settings)
        await("the weekly summary", hasText(text(R.string.digest_title)))

        val toggles = compose.onAllNodes(isToggleable()).fetchSemanticsNodes()
        assertThat(toggles).hasSize(2)
        for (node in toggles) {
            val name = node.config.getOrNull(SemanticsProperties.Text)?.firstOrNull()?.text
            assertThat(name).isNotEmpty()
            assertThat(node.config.getOrNull(SemanticsProperties.Role)).isEqualTo(Role.Switch)
            assertThat(node.config.getOrNull(SemanticsProperties.ToggleableState))
                .isAnyOf(ToggleableState.On, ToggleableState.Off)
            assertThat(node.config.getOrNull(SemanticsActions.OnClick)).isNotNull()
        }
        // Not a second one inside the row, which TalkBack would stop at with nothing to say.
        assertThat(compose.onAllNodes(isToggleable(), useUnmergedTree = true).fetchSemanticsNodes())
            .hasSize(2)
    }

    @Test
    fun withoutSyncTheWeeklySummaryIsOffAndSaysWhy() {
        signIn(SubscriptionTier.FREE)
        walkTo(Screen.Settings)
        val summary = hasText(text(R.string.digest_title)) and isToggleable()
        await("the reason", summary and hasText(text(R.string.digest_needs_sync)))
        compose.onNode(summary).assertIsOff().assertIsNotEnabled()

        joinHousehold()
        await("the usual text", summary and hasText(text(R.string.digest_subtitle)))
        compose.onNode(summary).assertIsOn().assertIsEnabled()
    }

    @Test
    fun offlineTheSyncRowSaysItIsWaitingAndIsNoButton() {
        signIn()
        walkTo(Screen.Settings)
        val row = hasText(text(R.string.sync_problem_offline))
        await("the reason", row)
        compose.onAllNodes(row and hasClickAction()).assertCountEquals(0)
    }

    // --- Nothing that looks like a button does nothing ---

    /** What a click can change that a user would notice. */
    private fun everythingVisible(): String {
        val roots = compose.onAllNodes(isRoot())
        return List(roots.fetchSemanticsNodes().size) { roots[it].printToString(Int.MAX_VALUE) }
            .joinToString() + fakeAuthenticator.prompts
    }

    private fun SemanticsNodeInteraction.isFocusedField(): Boolean = try {
        fetchSemanticsNode().config.let {
            SemanticsActions.SetText in it && it.getOrNull(SemanticsProperties.Focused) == true
        }
    } catch (_: AssertionError) {
        // Gone, so the screen is another one now.
        false
    }

    /** WorkManager does not notice by itself in a test. */
    private fun letSyncRun() {
        val driver = WorkManagerTestInitHelper.getTestDriver(context)!!
        WorkManager.getInstance(context).getWorkInfosForUniqueWork("loci_sync_once").get()
            .filter { it.state == WorkInfo.State.ENQUEUED }
            .forEach { driver.setAllConstraintsMet(it.id) }
    }

    /** Injected for its callback, which has to be there before the network is. */
    @Inject
    lateinit var networkMonitor: NetworkMonitor

    private var isOnline = false

    private fun goOnline() {
        isOnline = true
        shadowOf(context.getSystemService(ConnectivityManager::class.java))
            .networkCallbacks.forEach { it.onAvailable(ShadowNetwork.newInstance(1)) }
        assertThat(networkMonitor.isConnected.value).isTrue()
    }

    private fun assertEveryClickDoesSomething(open: () -> Unit) {
        // The tab that is already open is the one button with nothing left to do.
        val clickable = hasClickAction() and isEnabled() and !isSelected()
        var index = 0
        var count: Int
        do {
            fakeAuthenticator.succeeds = false
            addNote()
            open()
            val nodes = compose.onAllNodes(clickable)
            count = nodes.fetchSemanticsNodes().size
            val name = nodes[index].fetchSemanticsNode().config.let {
                it.getOrNull(SemanticsProperties.ContentDescription) ?: it.getOrNull(SemanticsProperties.Text)
            }
            val before = everythingVisible()
            shadowOf(context as Application).clearNextStartedActivities()
            ShadowDialog.reset()

            // By hand from here, one frame at a time: with a text field in a dialog, Compose never
            // comes to rest under Robolectric, and then every question about the screen hangs.
            compose.mainClock.autoAdvance = false
            nodes[index].performSemanticsAction(SemanticsActions.OnClick)
            val deadline = System.currentTimeMillis() + WAIT_MS
            while (true) {
                compose.mainClock.advanceTimeByFrame()
                if (isOnline) letSyncRun()
                if (ShadowDialog.getShownDialogs().any { it.isShowing }) break
                if (shadowOf(context).peekNextStartedActivity() != null) break
                // The keyboard is on this field, which it may have been already.
                if (nodes[index].isFocusedField() || everythingVisible() != before) break
                assertWithMessage("$name has an effect")
                    .that(System.currentTimeMillis()).isLessThan(deadline)
                Thread.sleep(5)
            }
            scenario?.close()
            compose.mainClock.autoAdvance = true
            index++
        } while (index < count)
        // Fewer would mean the screen was not there yet.
        assertThat(count).isAtLeast(4)
    }

    @Test
    fun everyButtonInSettingsWorksWhenSignedOut() = assertEveryClickDoesSomething {
        walkTo(Screen.Settings)
        await("settings", signOf(Screen.Settings))
    }

    @Test
    fun everyButtonInSettingsWorksWhenSignedIn() {
        signIn()
        goOnline()
        assertEveryClickDoesSomething {
            walkTo(Screen.Settings)
            await("the weekly summary", hasText(text(R.string.digest_title)))
        }
    }

    @Test
    fun everyButtonOnTheSignInScreenWorks() = assertEveryClickDoesSomething {
        runBlocking { authRepository.get().signOut() }
        walkTo(Screen.SignIn)
        await("sign in", signOf(Screen.SignIn))
        compose.onAllNodes(hasSetTextAction()).filterToOne(hasText(text(R.string.email_label)))
            .performTextInput(EMAIL)
        compose.onAllNodes(hasSetTextAction()).filterToOne(hasText(text(R.string.password_label)))
            .performTextInput(PASSWORD)
        compose.waitForIdle()
    }

    @Test
    fun everyButtonOnANoteWorks() {
        signIn()
        joinHousehold()
        assertEveryClickDoesSomething {
            walkTo(Screen.Detail)
            await("the switch to share it", isToggleable())
        }
    }

    private companion object {
        const val WAIT_MS = 10_000L
        const val BAR_DP = 24f
        const val TOP_BAR_DP = 64f
        const val OFFLINE_BANNER_DP = 48f
        const val NOTE = "the key is behind the third pot"
        const val EMAIL = "ana@example.com"
        const val PASSWORD = "Correct-horse-9"

        /** Who [FakeAuthGateway] signs in. */
        const val USER = "auth-1"
        const val HOUSEHOLD = "The Millers"
        const val CALLBACK = AppConstants.AUTH_CALLBACK_URL
        val TABS = listOf(Screen.Map, Screen.LocusList, Screen.Settings)
    }
}
