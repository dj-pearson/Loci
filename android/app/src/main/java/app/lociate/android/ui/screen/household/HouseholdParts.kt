package app.lociate.android.ui.screen.household

import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import app.lociate.android.R
import app.lociate.android.data.remote.api.HouseholdError

@Composable
internal fun HouseholdSignIn(onSignInClick: () -> Unit) {
    Text(
        text = stringResource(R.string.household_sign_in_body),
        style = MaterialTheme.typography.bodyLarge
    )
    Button(onClick = onSignInClick) { Text(stringResource(R.string.sign_in)) }
}

@Composable
internal fun HouseholdErrorText(error: HouseholdError?) {
    if (error == null) return
    Text(
        text = stringResource(error.text),
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.error,
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
    )
}

internal val HouseholdError.text: Int
    get() = when (this) {
        HouseholdError.INVALID_CODE -> R.string.household_error_invalid_code
        HouseholdError.EXPIRED_CODE -> R.string.household_error_expired_code
        HouseholdError.HOUSEHOLD_FULL -> R.string.household_error_full
        HouseholdError.ALREADY_IN_HOUSEHOLD -> R.string.household_error_already_in
        HouseholdError.OWNER_PLAN_INACTIVE -> R.string.household_error_owner_plan
        HouseholdError.FAMILY_PLAN_NEEDED -> R.string.household_error_family_needed
        HouseholdError.PLAN_PENDING -> R.string.household_error_plan_pending
        HouseholdError.INVALID_NAME -> R.string.household_error_name
        HouseholdError.NOT_OWNER -> R.string.household_error_not_owner
        HouseholdError.OFFLINE -> R.string.household_error_offline
        HouseholdError.SESSION_ENDED -> R.string.auth_error_session_invalid
        HouseholdError.RATE_LIMITED -> R.string.auth_error_rate_limited
        HouseholdError.FAILED -> R.string.household_error_failed
    }
