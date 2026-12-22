package app.lociate.android.ui.screen.household

import android.content.Context
import android.content.Intent
import android.text.format.DateUtils
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.ui.component.PermissionDialog
import app.lociate.android.ui.component.ScrollingScreen
import app.lociate.android.ui.component.alignTextButton

/** Something that cannot be undone, waiting for a yes. */
private sealed interface Confirmation {
    data object Leave : Confirmation
    data object Delete : Confirmation
    data class Remove(val member: HouseholdMemberEntity) : Confirmation
}

@Composable
fun HouseholdMembersScreen(
    onBack: () -> Unit,
    onCreateClick: () -> Unit,
    onJoinClick: () -> Unit,
    onSignInClick: () -> Unit,
    viewModel: HouseholdViewModel = hiltViewModel()
) {
    val state by viewModel.uiState.collectAsState()
    var confirmation by remember { mutableStateOf<Confirmation?>(null) }

    LaunchedEffect(Unit) { viewModel.refresh() }
    LaunchedEffect(state.action.isDone) {
        if (state.action.isDone) onBack()
    }

    confirmation?.let {
        ConfirmationDialog(
            confirmation = it,
            onConfirm = {
                confirmation = null
                when (it) {
                    Confirmation.Leave -> viewModel.leaveHousehold()
                    Confirmation.Delete -> viewModel.deleteHousehold()
                    is Confirmation.Remove -> viewModel.removeMember(it.member)
                }
            },
            onDismiss = { confirmation = null }
        )
    }

    val household = state.household
    ScrollingScreen(
        title = household?.name ?: stringResource(R.string.household_title),
        onBack = onBack
    ) {
        when {
            state.account == HouseholdAccount.LOADING -> Unit
            state.account == HouseholdAccount.SIGNED_OUT -> HouseholdSignIn(onSignInClick)
            household == null -> {
                Text(
                    text = stringResource(R.string.household_none_title),
                    style = MaterialTheme.typography.headlineSmall,
                    modifier = Modifier.semantics { heading() }
                )
                Text(
                    text = stringResource(R.string.household_none_body),
                    style = MaterialTheme.typography.bodyLarge
                )
                Button(onClick = onCreateClick, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.household_create))
                }
                OutlinedButton(onClick = onJoinClick, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.household_join))
                }
            }
            else -> {
                HouseholdErrorText(state.action.error)
                MemberList(state, onRemove = { confirmation = Confirmation.Remove(it) })
                if (state.isOwner) {
                    InviteSection(state, household, onCreateInvite = viewModel::createInvite)
                }
                TextButton(
                    onClick = {
                        confirmation =
                            if (state.isOwner) Confirmation.Delete else Confirmation.Leave
                    },
                    enabled = !state.action.isBusy,
                    modifier = Modifier.alignTextButton(),
                    colors = ButtonDefaults.textButtonColors(
                        contentColor = MaterialTheme.colorScheme.error
                    )
                ) {
                    Text(
                        stringResource(
                            if (state.isOwner) {
                                R.string.household_delete
                            } else {
                                R.string.household_leave
                            }
                        )
                    )
                }
            }
        }
    }
}

@Composable
private fun MemberList(state: HouseholdUiState, onRemove: (HouseholdMemberEntity) -> Unit) {
    Column {
        state.members.forEachIndexed { index, member ->
            if (index > 0) HorizontalDivider()
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 56.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = if (state.isMe(member)) {
                            stringResource(R.string.household_member_you, member.displayName)
                        } else {
                            member.displayName
                        },
                        style = MaterialTheme.typography.bodyLarge
                    )
                    if (member.userId == state.household?.ownerId) {
                        Text(
                            text = stringResource(R.string.household_owner),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                if (state.isOwner && !state.isMe(member)) {
                    val label = stringResource(R.string.household_remove_member, member.displayName)
                    TextButton(
                        onClick = { onRemove(member) },
                        enabled = !state.action.isBusy,
                        modifier = Modifier.semantics { contentDescription = label }
                    ) {
                        Text(stringResource(R.string.household_remove))
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun InviteSection(
    state: HouseholdUiState,
    household: HouseholdEntity,
    onCreateInvite: () -> Unit
) {
    val context = LocalContext.current
    val hasInvite = household.inviteCode.isNotEmpty() &&
        household.inviteExpiresAt > System.currentTimeMillis()

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = stringResource(R.string.household_invite_title),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() }
        )
        if (!state.canInvite) {
            Text(
                text = stringResource(R.string.household_error_full),
                style = MaterialTheme.typography.bodyMedium
            )
            return@Column
        }
        if (hasInvite) {
            Text(text = household.inviteCode, style = MaterialTheme.typography.headlineMedium)
            Text(
                text = stringResource(
                    R.string.household_invite_expires,
                    DateUtils.formatDateTime(
                        context,
                        household.inviteExpiresAt,
                        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or
                            DateUtils.FORMAT_SHOW_WEEKDAY
                    )
                ),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        } else {
            Text(
                text = stringResource(R.string.household_invite_none),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (hasInvite) {
                Button(onClick = { context.shareInvite(household) }) {
                    Text(stringResource(R.string.household_invite_share))
                }
            }
            OutlinedButton(onClick = onCreateInvite, enabled = !state.action.isBusy) {
                Text(
                    stringResource(
                        if (hasInvite) {
                            R.string.household_invite_replace
                        } else {
                            R.string.household_invite_create
                        }
                    )
                )
            }
        }
    }
}

internal fun Context.shareInvite(household: HouseholdEntity) {
    val message = Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(
            Intent.EXTRA_TEXT,
            getString(R.string.household_invite_message, household.name, household.inviteCode)
        )
    }
    startActivity(Intent.createChooser(message, getString(R.string.household_invite_share)))
}

@Composable
private fun ConfirmationDialog(
    confirmation: Confirmation,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit
) {
    val (title, body, confirm) = when (confirmation) {
        Confirmation.Leave -> Triple(
            stringResource(R.string.household_leave_title),
            stringResource(R.string.household_leave_body),
            stringResource(R.string.household_leave)
        )
        Confirmation.Delete -> Triple(
            stringResource(R.string.household_delete_title),
            stringResource(R.string.household_delete_body),
            stringResource(R.string.household_delete)
        )
        is Confirmation.Remove -> Triple(
            stringResource(R.string.household_remove_title, confirmation.member.displayName),
            stringResource(R.string.household_remove_body),
            stringResource(R.string.household_remove)
        )
    }
    PermissionDialog(
        title = title,
        body = body,
        confirmLabel = confirm,
        dismissLabel = stringResource(R.string.cancel),
        onConfirm = onConfirm,
        onDismiss = onDismiss
    )
}
