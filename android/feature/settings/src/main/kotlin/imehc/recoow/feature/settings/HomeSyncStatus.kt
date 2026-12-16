package imehc.recoow.feature.settings

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import imehc.recoow.core.designsystem.*
import imehc.recoow.core.designsystem.R as DesignR
import imehc.recoow.core.domain.sync.*

/** 由应用层装配到首页，避免首页依赖设置模块。 */
@Composable
fun HomeSyncStatusAction(state: SyncState, onSynchronize: () -> Unit, onAccount: () -> Unit,
    onResolve: (RecordConflict, Boolean) -> Unit, onRefresh: () -> Unit = {}) {
    var expanded by rememberSaveable { mutableStateOf(false) }
    var conflicts by rememberSaveable { mutableStateOf(false) }
    val needsLogin = state.connection == null && state.reconnectEndpoint != null
    if (state.connection == null && !needsLogin) return
    val status = if (needsLogin) stringResource(R.string.account_login) else syncStatusText(state)
    val label = stringResource(R.string.home_sync_accessibility, status)
    val color = if (needsLogin || state.conflicts.isNotEmpty() || state.problem != null)
        RecoowPalette.warningColor(MaterialTheme.colorScheme.background.luminance() < .5f)
        else if (!state.enabled) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary
    val icon = when {
        needsLogin || state.problem == SyncProblem.AUTHENTICATION -> R.drawable.ic_sync_attention
        state.problem == SyncProblem.INCOMPATIBLE || state.problem == SyncProblem.RESET -> DesignR.drawable.ic_pause
        state.conflicts.isNotEmpty() -> R.drawable.ic_sync_attention
        !state.enabled -> R.drawable.ic_sync_off
        state.problem != null -> R.drawable.ic_sync_retry
        state.pending > 0 || state.pendingMedia > 0 || state.waitingRows > 0 || state.notificationJobs > 0 || (state.serverPending ?: 0) > 0 || state.lastSuccessAt == null -> R.drawable.ic_sync_pending
        else -> R.drawable.ic_sync_done
    }
    IconButton(onClick = { expanded = true }, modifier = Modifier.size(48.dp)
        .testTag("home_sync_status").semantics { contentDescription = label }) {
        if (state.synchronizing) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = color)
        else Icon(painterResource(icon), null, Modifier.size(24.dp), tint = color)
    }
    if (expanded) RecoowBottomSheet(onDismissRequest = { expanded = false; conflicts = false }, skipPartiallyExpanded = true) {
        LaunchedEffect(Unit) { onRefresh() }
        if (needsLogin) {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())
                .padding(horizontal = RecoowLayout.pagePadding).padding(bottom = RecoowLayout.sectionGap),
                verticalArrangement = Arrangement.spacedBy(RecoowLayout.compactSectionGap)) {
                RecoowSheetHeader(stringResource(R.string.account_sync_status))
                SettingsBanner(stringResource(R.string.sync_error_device_token_invalid), error = true)
                SettingsPrimaryButton(stringResource(R.string.home_sync_account), modifier = Modifier.testTag("home_sync_account")) {
                    expanded = false
                    conflicts = false
                    onAccount()
                }
            }
        } else if (conflicts) {
            Box(Modifier.fillMaxHeight(.9f)) {
                SyncConflictsScreen(state, { conflicts = false }, onResolve)
            }
        } else Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())
            .padding(horizontal = RecoowLayout.pagePadding).padding(bottom = RecoowLayout.sectionGap),
            verticalArrangement = Arrangement.spacedBy(RecoowLayout.compactSectionGap)) {
            RecoowSheetHeader(stringResource(R.string.account_sync_status))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (state.synchronizing) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text(if (state.synchronizing) syncStageText(state.stage) else status, style = MaterialTheme.typography.bodyLarge)
            }
            Text(stringResource(if (state.enabled) R.string.home_sync_local_hint else R.string.sync_disabled_hint),
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            val localUnsynced = state.pending > 0 || state.pendingMedia > 0 || state.waitingRows > 0 || state.notificationJobs > 0
            val serverUnsynced = (state.serverPending ?: 0) > 0
            val confirmedUpToDate = state.enabled && state.problem == null && state.conflicts.isEmpty() && !localUnsynced && !serverUnsynced &&
                (state.serverPending == 0 || state.lastSuccessAt != null)
            RecoowGroup {
                if (localUnsynced || serverUnsynced) {
                    RecoowTextValueRow(stringResource(R.string.home_sync_local_pending), state.pending.toString())
                    if (state.pendingMedia > 0) {
                        RecoowDivider()
                        RecoowTextValueRow(stringResource(R.string.settings_pending_photos), state.pendingMedia.toString())
                    }
                    if (state.waitingRows > 0) {
                        RecoowDivider()
                        RecoowTextValueRow(stringResource(R.string.settings_waiting_relations), state.waitingRows.toString())
                    }
                    if (state.serverPending != null) {
                        RecoowDivider()
                        RecoowTextValueRow(stringResource(R.string.home_sync_server_pending), state.serverPending.toString())
                    }
                } else if (confirmedUpToDate) {
                    RecoowTextValueRow(stringResource(R.string.account_sync_status), stringResource(R.string.home_sync_up_to_date))
                    RecoowDivider()
                    RecoowTextValueRow(stringResource(R.string.home_sync_last_change),
                        lastChangeText(state.lastChange, state.connection?.serverDeviceId))
                }
                RecoowDivider()
                RecoowTextValueRow(stringResource(R.string.settings_last_sync), state.lastSuccessAt?.let { recordDateTime(it) }
                    ?: stringResource(R.string.settings_not_synced))
            }
            state.problem?.let { SettingsBanner(syncProblemText(it), error = true) }
            if (state.conflicts.isNotEmpty()) RecoowGroup {
                RecoowRow(stringResource(R.string.settings_conflicts), trailingText = state.conflicts.size.toString(),
                    showChevron = true, onClick = { conflicts = true }, modifier = Modifier.testTag("home_sync_conflicts"))
            }
            SettingsPrimaryButton(stringResource(R.string.sync_now), enabled = state.enabled && !state.running,
                modifier = Modifier.testTag("home_sync_now"), onClick = onSynchronize)
            TextButton(onClick = { expanded = false; onAccount() }, modifier = Modifier.align(Alignment.CenterHorizontally)
                .testTag("home_sync_account")) { Text(stringResource(R.string.home_sync_account)) }
        }
    }
}

@Composable
private fun lastChangeText(change: SyncLastChange?, currentDeviceId: String?): String {
    if (change == null) return stringResource(R.string.home_sync_no_changes)
    val device = when {
        change.deviceId.isNotBlank() && change.deviceId == currentDeviceId -> stringResource(R.string.home_sync_this_device)
        change.deviceName.isNotBlank() -> change.deviceName
        else -> stringResource(R.string.home_sync_other_device)
    }
    return if (change.acceptedAtMs > 0) stringResource(R.string.home_sync_device_at, device, recordDateTime(change.acceptedAtMs))
    else device
}

// 账号与设备操作也会设置 running，只有实际同步阶段才显示同步进度。
internal val SyncState.synchronizing: Boolean get() = running && stage != SyncStage.IDLE

@Composable
internal fun syncStageText(stage: SyncStage): String = stringResource(when (stage) {
    SyncStage.PREPARING -> R.string.sync_preparing
    SyncStage.UPLOADING -> R.string.sync_uploading
    SyncStage.DOWNLOADING -> R.string.sync_downloading
    SyncStage.APPLYING -> R.string.sync_applying
    SyncStage.IDLE -> R.string.sync_working
})
