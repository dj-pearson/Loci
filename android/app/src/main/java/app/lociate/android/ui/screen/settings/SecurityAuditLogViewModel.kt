package app.lociate.android.ui.screen.settings

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.AuditLogEntity
import app.lociate.android.service.SecurityAuditLogger
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn

@HiltViewModel
class SecurityAuditLogViewModel @Inject constructor(
    securityAuditLogger: SecurityAuditLogger
) : ViewModel() {

    val entries: StateFlow<List<AuditLogEntity>> = securityAuditLogger
        .observeRecent()
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())
}
