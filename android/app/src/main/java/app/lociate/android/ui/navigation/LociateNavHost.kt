package app.lociate.android.ui.navigation

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.navigation.NavDestination.Companion.hierarchy
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import app.lociate.android.R
import app.lociate.android.data.remote.api.EmailLink
import app.lociate.android.data.remote.api.EmailLinkResult
import app.lociate.android.ui.LaunchViewModel
import app.lociate.android.ui.screen.archive.ArchivedScreen
import app.lociate.android.ui.screen.auth.AuthMessage
import app.lociate.android.ui.screen.auth.ForgotPasswordScreen
import app.lociate.android.ui.screen.auth.NewPasswordScreen
import app.lociate.android.ui.screen.auth.SignInScreen
import app.lociate.android.ui.screen.auth.SignUpScreen
import app.lociate.android.ui.screen.data.DataScreen
import app.lociate.android.ui.screen.detail.LocusDetailScreen
import app.lociate.android.ui.screen.household.CreateHouseholdScreen
import app.lociate.android.ui.screen.household.HouseholdMembersScreen
import app.lociate.android.ui.screen.household.JoinHouseholdScreen
import app.lociate.android.ui.screen.map.ListScreen
import app.lociate.android.ui.screen.map.MapScreen
import app.lociate.android.ui.screen.onboarding.OnboardingScreen
import app.lociate.android.ui.screen.paywall.PaywallScreen
import app.lociate.android.ui.screen.record.RecordingScreen
import app.lociate.android.ui.screen.reminders.RemindersScreen
import app.lociate.android.ui.screen.search.SearchScreen
import app.lociate.android.ui.screen.settings.LicensesScreen
import app.lociate.android.ui.screen.settings.SecurityAuditLogScreen
import app.lociate.android.ui.screen.settings.SettingsScreen
import app.lociate.android.util.DeepLinkValidator

sealed class Screen(val route: String) {
    data object Onboarding : Screen("onboarding")
    data object SignIn : Screen("sign_in")
    data object SignUp : Screen("sign_up")
    data object ForgotPassword : Screen("forgot_password")
    data object NewPassword : Screen("new_password")

    /** US-314: permission setup for proximity reminders. */
    data object Reminders : Screen("reminders")
    data object Map : Screen("map")
    data object LocusList : Screen("list")
    data object Settings : Screen("settings")
    data object Recording : Screen("recording")
    data object Detail : Screen("detail/{locusId}") {
        fun createRoute(locusId: String) = "detail/$locusId"
    }
    data object Search : Screen("search")
    data object CreateHousehold : Screen("household/create")
    data object JoinHousehold : Screen("household/join")
    data object HouseholdMembers : Screen("household/members")
    data object Paywall : Screen("paywall")

    /** US-330: export, and account deletion. */
    data object Data : Screen("data")

    /** US-333: archived notes, with the way back. */
    data object Archived : Screen("archived")
    data object Licenses : Screen("licenses")

    /** US-216: read-only security audit log, matching the iOS view. */
    data object SecurityAuditLog : Screen("security/audit-log")
}

data class BottomNavItem(
    val screen: Screen,
    @StringRes val label: Int,
    val icon: ImageVector
)

val bottomNavItems = listOf(
    BottomNavItem(Screen.Map, R.string.nav_map, Icons.Default.Map),
    BottomNavItem(Screen.LocusList, R.string.nav_list, Icons.AutoMirrored.Filled.List),
    BottomNavItem(Screen.Settings, R.string.nav_settings, Icons.Default.Settings)
)

@Composable
fun LociateNavHost(
    launchViewModel: LaunchViewModel,
    navController: NavHostController = rememberNavController()
) {
    val navBackStackEntry by navController.currentBackStackEntryAsState()
    val currentDestination = navBackStackEntry?.destination

    val showBottomBar = currentDestination?.route in listOf(
        Screen.Map.route, Screen.LocusList.route, Screen.Settings.route
    )

    val emailLinkResult by launchViewModel.emailLinkResult.collectAsState()
    EmailLinkOutcome(
        // Without a destination there is no graph yet, and nowhere to lead to. The answer can be
        // there first: from a fast server, or when it arrived while the app was locked.
        result = emailLinkResult.takeIf { currentDestination != null },
        onChooseNewPassword = {
            navController.navigate(Screen.NewPassword.route) { launchSingleTop = true }
        },
        onHandled = launchViewModel::onEmailLinkHandled
    )

    val destination by launchViewModel.destination.collectAsState()
    val currentRoute = currentDestination?.route
    LaunchedEffect(destination, currentRoute) {
        // No route yet means the graph is not set. Onboarding goes first on a new install.
        if (currentRoute != null && currentRoute != Screen.Onboarding.route) {
            destination?.let {
                navController.open(it)
                launchViewModel.onDestinationHandled()
            }
        }
    }

    Scaffold(
        // Only the bottom bar is laid out here. The app draws behind the system bars and each
        // screen pads its own content, so that no inset is applied twice or not at all.
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        bottomBar = {
            if (showBottomBar) {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                    bottomNavItems.forEach { item ->
                        NavigationBarItem(
                            icon = { Icon(item.icon, contentDescription = null) },
                            label = { Text(stringResource(item.label)) },
                            selected = currentDestination?.hierarchy?.any {
                                it.route == item.screen.route
                            } == true,
                            onClick = {
                                navController.navigate(item.screen.route) {
                                    // Not the graph's start destination: on the first launch that
                                    // is onboarding, which is no longer on the back stack.
                                    popUpTo(Screen.Map.route) {
                                        saveState = true
                                    }
                                    launchSingleTop = true
                                    restoreState = true
                                }
                            }
                        )
                    }
                }
            }
        }
    ) { innerPadding ->
        NavHost(
            navController = navController,
            startDestination = launchViewModel.startRoute,
            modifier = Modifier.padding(innerPadding).consumeWindowInsets(innerPadding)
        ) {
            composable(Screen.Onboarding.route) {
                fun finishOnboarding() {
                    launchViewModel.completeOnboarding()
                    navController.navigate(Screen.Map.route) {
                        popUpTo(Screen.Onboarding.route) { inclusive = true }
                    }
                }
                OnboardingScreen(
                    onComplete = ::finishOnboarding,
                    onRecordFirstNote = {
                        finishOnboarding()
                        navController.navigate(Screen.Recording.route)
                    },
                    onLocationGranted = launchViewModel::onLocationGranted
                )
            }

            composable(Screen.SignIn.route) {
                SignInScreen(
                    onSignInSuccess = { navController.popBackStack() },
                    onSignUpClick = { navController.navigate(Screen.SignUp.route) },
                    onForgotPasswordClick = {
                        navController.navigate(Screen.ForgotPassword.route)
                    },
                    onBack = { navController.popBackStack() }
                )
            }

            composable(Screen.SignUp.route) {
                SignUpScreen(
                    onSignedUp = {
                        navController.popBackStack(Screen.SignIn.route, inclusive = true)
                    },
                    onSignInClick = { navController.popBackStack() }
                )
            }

            composable(Screen.ForgotPassword.route) {
                ForgotPasswordScreen(onBack = { navController.popBackStack() })
            }

            composable(Screen.NewPassword.route) {
                NewPasswordScreen(onDone = { navController.popBackStack() })
            }

            composable(Screen.Reminders.route) {
                RemindersScreen(onBack = { navController.popBackStack() })
            }

            composable(Screen.Map.route) {
                MapScreen(
                    onRecordClick = { navController.navigate(Screen.Recording.route) },
                    onLocusClick = { id -> navController.navigate(Screen.Detail.createRoute(id)) },
                    onSearchClick = { navController.navigate(Screen.Search.route) }
                )
            }

            composable(Screen.LocusList.route) {
                ListScreen(
                    onLocusClick = { id -> navController.navigate(Screen.Detail.createRoute(id)) },
                    onSearchClick = { navController.navigate(Screen.Search.route) },
                    onArchivedClick = { navController.navigate(Screen.Archived.route) }
                )
            }

            composable(Screen.Settings.route) {
                SettingsScreen(
                    onSignInClick = { navController.navigate(Screen.SignIn.route) },
                    onRemindersClick = { navController.navigate(Screen.Reminders.route) },
                    onCreateHouseholdClick = { navController.navigate(Screen.CreateHousehold.route) },
                    onJoinHouseholdClick = { navController.navigate(Screen.JoinHousehold.route) },
                    onHouseholdMembersClick = { navController.navigate(Screen.HouseholdMembers.route) },
                    onUpgradeClick = { navController.navigate(Screen.Paywall.route) },
                    onSecurityActivityClick = {
                        navController.navigate(Screen.SecurityAuditLog.route)
                    },
                    onDataClick = { navController.navigate(Screen.Data.route) },
                    onArchivedClick = { navController.navigate(Screen.Archived.route) },
                    onLicensesClick = { navController.navigate(Screen.Licenses.route) }
                )
            }

            composable(Screen.Archived.route) {
                ArchivedScreen(
                    onBack = { navController.popBackStack() },
                    onLocusClick = { id -> navController.navigate(Screen.Detail.createRoute(id)) },
                    onUpgradeClick = { navController.navigate(Screen.Paywall.route) }
                )
            }

            composable(Screen.Licenses.route) {
                LicensesScreen(onBack = { navController.popBackStack() })
            }

            composable(Screen.Data.route) {
                DataScreen(
                    onBack = { navController.popBackStack() },
                    onDeleted = { navController.popBackStack() }
                )
            }

            composable(Screen.SecurityAuditLog.route) {
                SecurityAuditLogScreen(onBack = { navController.popBackStack() })
            }

            composable(Screen.Recording.route) {
                RecordingScreen(
                    onDismiss = { navController.popBackStack() },
                    onUpgradeClick = { navController.navigate(Screen.Paywall.route) },
                    onSaved = {
                        navController.popBackStack()
                        if (launchViewModel.shouldOfferReminders()) {
                            navController.navigate(Screen.Reminders.route)
                        }
                    }
                )
            }

            composable(
                route = Screen.Detail.route,
                arguments = listOf(navArgument("locusId") { type = NavType.StringType })
            ) {
                LocusDetailScreen(
                    onBack = { navController.popBackStack() },
                    onUpgradeClick = { navController.navigate(Screen.Paywall.route) }
                )
            }

            composable(Screen.Search.route) {
                SearchScreen(
                    onLocusClick = { id -> navController.navigate(Screen.Detail.createRoute(id)) },
                    onBack = { navController.popBackStack() },
                    onUpgradeClick = { navController.navigate(Screen.Paywall.route) }
                )
            }

            composable(Screen.CreateHousehold.route) {
                CreateHouseholdScreen(
                    onBack = { navController.popBackStack() },
                    onCreated = navController::openNewHousehold,
                    onUpgradeClick = { navController.navigate(Screen.Paywall.route) },
                    onSignInClick = { navController.navigate(Screen.SignIn.route) }
                )
            }

            composable(Screen.JoinHousehold.route) {
                JoinHouseholdScreen(
                    onBack = { navController.popBackStack() },
                    onJoined = navController::openNewHousehold,
                    onSignInClick = { navController.navigate(Screen.SignIn.route) }
                )
            }

            composable(Screen.HouseholdMembers.route) {
                HouseholdMembersScreen(
                    onBack = { navController.popBackStack() },
                    onCreateClick = { navController.navigate(Screen.CreateHousehold.route) },
                    onJoinClick = { navController.navigate(Screen.JoinHousehold.route) },
                    onSignInClick = { navController.navigate(Screen.SignIn.route) }
                )
            }

            composable(Screen.Paywall.route) {
                PaywallScreen(
                    onBack = { navController.popBackStack() }
                )
            }
        }
    }
}

/** Back from a new household leads to settings, not to the form that is done. */
private fun NavHostController.openNewHousehold() {
    navigate(Screen.HouseholdMembers.route) { popUpTo(Screen.Settings.route) }
}

/**
 * Opens a deep link on top of whatever is showing, so Back returns there and a recording in
 * progress is not lost.
 */
private fun NavHostController.open(destination: DeepLinkValidator.Destination) {
    val route = when (destination) {
        is DeepLinkValidator.Destination.Locus -> Screen.Detail.createRoute(destination.id)
        DeepLinkValidator.Destination.UnknownLocus -> Screen.Detail.createRoute(UNKNOWN_LOCUS_ID)
        DeepLinkValidator.Destination.Paywall -> Screen.Paywall.route
    }
    val current = currentBackStackEntry
    val isAlreadyOpen = when (destination) {
        is DeepLinkValidator.Destination.Locus ->
            current?.destination?.route == Screen.Detail.route &&
                current.arguments?.getString("locusId").equals(destination.id, ignoreCase = true)
        else -> current?.destination?.route == route
    }
    if (!isAlreadyOpen) navigate(route)
}

/** Matches no note, so the detail screen shows its not-found state. */
private const val UNKNOWN_LOCUS_ID = "unknown"

/** Shows what came of an e-mail link, on whichever screen the app happens to be. */
@Composable
private fun EmailLinkOutcome(
    result: EmailLinkResult?,
    onChooseNewPassword: () -> Unit,
    onHandled: () -> Unit
) {
    val message = when (result) {
        null -> return
        is EmailLinkResult.Completed -> {
            if (result.link == EmailLink.PASSWORD_RESET) {
                // In an effect, which runs after the NavHost below has set its graph.
                LaunchedEffect(result) {
                    onChooseNewPassword()
                    onHandled()
                }
                return
            }
            R.string.email_confirmed_title to R.string.email_confirmed_body
        }
        is EmailLinkResult.Failed ->
            R.string.email_link_failed_title to AuthMessage.textFor(result.reason)
    }
    AlertDialog(
        onDismissRequest = onHandled,
        title = { Text(stringResource(message.first)) },
        text = { Text(stringResource(message.second)) },
        confirmButton = { TextButton(onClick = onHandled) { Text(stringResource(R.string.ok)) } }
    )
}
