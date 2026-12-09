package imehc.recoow.feature.settings

import android.content.ClipData
import android.os.PersistableBundle
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.SecureFlagPolicy
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import imehc.recoow.core.designsystem.*
import imehc.recoow.core.designsystem.R as DesignR
import imehc.recoow.core.domain.sync.*
import java.time.Instant
import kotlinx.coroutines.launch

@Composable internal fun syncStatusText(state: SyncState): String = stringResource(when {
    state.synchronizing -> R.string.account_sync_running
    state.problem == SyncProblem.AUTHENTICATION -> R.string.account_login
    state.problem == SyncProblem.INCOMPATIBLE || state.problem == SyncProblem.RESET -> R.string.home_sync_paused
    state.conflicts.isNotEmpty() -> R.string.account_sync_conflicts
    !state.enabled -> R.string.home_sync_disabled
    state.problem != null -> R.string.home_sync_retry
    state.pending > 0 || state.pendingMedia > 0 || state.waitingRows > 0 || state.notificationJobs > 0 -> R.string.account_sync_waiting
    state.lastSuccessAt != null -> R.string.account_sync_done
    else -> R.string.account_sync_waiting
})

@Composable internal fun syncProblemText(problem: SyncProblem): String = stringResource(when (problem) {
    SyncProblem.SERVER_ADDRESS -> R.string.sync_error_endpoint
    SyncProblem.AUTHENTICATION -> R.string.sync_error_auth
    SyncProblem.INCOMPATIBLE -> R.string.sync_error_contract
    SyncProblem.STORAGE -> R.string.sync_error_storage
    SyncProblem.RESET -> R.string.sync_error_reset
    SyncProblem.ACCOUNT_REPLACEMENT -> R.string.sync_error_account
    SyncProblem.MEDIA -> R.string.sync_error_media
    SyncProblem.PENDING -> R.string.sync_error_pending
    SyncProblem.CONNECTION -> R.string.sync_error_connection
    SyncProblem.RATE_LIMIT -> R.string.account_error_rate
})

@Composable internal fun SyncDetailsScreen(state: SyncState, onBack: () -> Unit, onReset: () -> Unit) {
    var reset by rememberSaveable { mutableStateOf(false) }
    BackHandler { onBack() }
    RecoowPage(stringResource(R.string.settings_sync_details), navigationIcon = { SettingsBack(onBack) },
        contentSpacing = RecoowLayout.compactSectionGap) {
        if (state.synchronizing) item("progress") { SettingsProgress(syncStageText(state.stage)) }
        item("state") { RecoowGroup {
            RecoowTextValueRow(stringResource(R.string.account_sync_status), syncStatusText(state))
            RecoowDivider()
            RecoowTextValueRow(stringResource(R.string.settings_last_sync), state.lastSuccessAt?.let {
                java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.SHORT, java.text.DateFormat.SHORT).format(java.util.Date(it))
            } ?: stringResource(R.string.settings_not_synced))
        } }
        item("pending") { SettingsSection(stringResource(R.string.sync_pending_title)) { RecoowGroup {
            RecoowMetricStrip(listOf(RecoowMetric(stringResource(R.string.settings_pending_records), state.pending.toString(), icon = DesignR.drawable.ic_tool_diary),
                RecoowMetric(stringResource(R.string.settings_pending_photos), state.pendingMedia.toString(), icon = DesignR.drawable.ic_photo)))
            if (state.waitingRows > 0) { RecoowDivider(); RecoowTextValueRow(stringResource(R.string.settings_waiting_relations), state.waitingRows.toString()) }
        } } }
        state.problem?.let { problem -> item("problem") { SettingsBanner(syncProblemText(problem), error = true) } }
        if (state.problem == SyncProblem.RESET) item("reset") { SettingsPrimaryButton(stringResource(R.string.sync_remerge), enabled = !state.running) { reset = true } }
        if (!state.enabled) item("hint") { SettingsFooter(stringResource(R.string.sync_disabled_hint)) }
    }
    if (reset) AlertDialog(onDismissRequest = { reset = false }, title = { Text(stringResource(R.string.sync_remerge)) },
        text = { Text(stringResource(R.string.sync_remerge_detail)) },
        confirmButton = { TextButton(onClick = { reset = false; onReset() }) { Text(stringResource(R.string.sync_remerge)) } },
        dismissButton = { TextButton(onClick = { reset = false }) { Text(stringResource(R.string.cancel)) } })
}

@Composable internal fun SyncDevicesScreen(state: SyncState, onBack: () -> Unit, onRefresh: () -> Unit,
    onRevoke: (String) -> Unit, onPair: () -> Unit) {
    var revoke by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { onRefresh() }
    BackHandler { onBack() }
    RecoowPage(stringResource(R.string.settings_devices), navigationIcon = { SettingsBack(onBack) },
        action = { IconButton(onClick = onRefresh, enabled = !state.running, modifier = Modifier.testTag("sync_devices_refresh")) {
            Icon(androidx.compose.ui.res.painterResource(DesignR.drawable.ic_setting_sync), stringResource(R.string.sync_devices))
        } }, contentSpacing = RecoowLayout.compactSectionGap) {
        item("devices") { SettingsSection(stringResource(R.string.sync_section_devices), state.devices.size.toString()) { RecoowGroup {
            if (state.devices.isEmpty()) RecoowEmptyState(stringResource(R.string.settings_no_devices), icon = DesignR.drawable.ic_setting_sync)
            // 吊销是主设备的管理动作，非主设备只看列表，连本机也不提供移除入口。
            val canManage = state.connection?.canPair == true
            state.devices.forEachIndexed { index, device ->
                val connection = state.connection
                val revocable = canManage && device.id != connection?.serverDeviceId
                val actions = if (revocable) listOf(RecoowAction(stringResource(R.string.sync_revoke), enabled = !state.running) { revoke = device.id }) else emptyList()
                RecoowRow(device.name, subtitle = listOfNotNull(stringResource(if (device.owner) R.string.sync_owner else R.string.sync_member),
                    if (device.id == connection?.serverDeviceId) stringResource(R.string.sync_this_device) else null, deviceLastSeenText(device.lastSeenAt)).joinToString(" · "),
                    icon = { SettingsIcon(DesignR.drawable.ic_setting_sync) }, trailing = if (actions.isNotEmpty()) ({ RecoowOverflowMenu(actions) }) else null)
                if (index < state.devices.lastIndex) RecoowDivider(RecoowLayout.dividerInset)
            }
        } } }
        if (state.connection?.canPair == true) item("pair") { SettingsPrimaryButton(stringResource(R.string.sync_pair_device), enabled = !state.running,
            modifier = Modifier.testTag("sync_pair_device"), onClick = onPair) }
        state.problem?.let { item("problem") { SettingsFooter(syncProblemText(it), error = true) } }
    }
    revoke?.let { id -> AlertDialog(onDismissRequest = { revoke = null }, title = { Text(stringResource(R.string.sync_revoke)) },
        text = { Text(stringResource(R.string.sync_revoke_hint)) }, confirmButton = { TextButton(onClick = { revoke = null; onRevoke(id) }, enabled = !state.running) {
            Text(stringResource(R.string.sync_revoke), color = MaterialTheme.colorScheme.error)
        } }, dismissButton = { TextButton(onClick = { revoke = null }) { Text(stringResource(R.string.cancel)) } }) }
}

/** 设备时间是服务端的 RFC 3339 原文：能解析就按系统语言显示，解析失败保留原文，避免丢掉时间信息。 */
@Composable private fun deviceLastSeenText(value: String): String? {
    if (value.isBlank()) return null
    val timestamp = runCatching { Instant.parse(value).toEpochMilli() }.getOrNull() ?: return value
    return stringResource(R.string.sync_last_seen, recordDateTime(timestamp))
}

@Composable internal fun SyncConflictsScreen(state: SyncState, onBack: () -> Unit, onResolve: (RecordConflict, Boolean) -> Unit) {
    val chinese = LocalConfiguration.current.locales[0].language == "zh"
    BackHandler { onBack() }
    RecoowPage(stringResource(R.string.settings_conflicts), navigationIcon = { SettingsBack(onBack) }, contentSpacing = RecoowLayout.compactSectionGap) {
        item("hint") { SettingsFooter(stringResource(R.string.sync_conflict_merge_detail)) }
        if (state.conflicts.isEmpty()) item("empty") { RecoowGroup { RecoowEmptyState(stringResource(R.string.settings_no_conflicts), icon = DesignR.drawable.ic_check) } }
        state.conflicts.forEach { conflict -> item("${conflict.table}:${conflict.id}") { RecoowGroup {
            Column(Modifier.padding(RecoowLayout.rowHorizontal), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(conflict.id, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(stringResource(R.string.sync_conflict_status, stringResource(if (conflict.localDeleted) R.string.sync_deleted else R.string.sync_retained),
                    stringResource(if (conflict.remoteDeleted) R.string.sync_deleted else R.string.sync_retained)), style = MaterialTheme.typography.bodyMedium)
                conflict.values.forEach { field ->
                    Text(if (chinese) field.chineseLabel else field.englishLabel, style = MaterialTheme.typography.labelLarge)
                    SelectionContainer { Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text(stringResource(R.string.sync_local_value, field.local), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                        Text(stringResource(R.string.sync_remote_value, field.remote), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                    } }
                }
                if (conflict.values.isEmpty()) Text(stringResource(R.string.sync_conflict_metadata), style = MaterialTheme.typography.bodyMedium)
                Row(Modifier.fillMaxWidth()) {
                    TextButton(onClick = { onResolve(conflict, true) }, enabled = !state.running, modifier = Modifier.weight(1f)) { Text(stringResource(R.string.sync_keep_local)) }
                    TextButton(onClick = { onResolve(conflict, false) }, enabled = !state.running, modifier = Modifier.weight(1f)) { Text(stringResource(R.string.sync_use_remote)) }
                }
            }
        } } }
    }
}

@Composable internal fun SyncCredentialDialogs(state: SyncState, onRecoverySaved: () -> Unit, onDismissPair: () -> Unit,
    authenticate: DeviceAuthentication, pairingAuthorized: Boolean = false): (() -> Unit)? {
    val recovery = state.recoveryKey
    val pairing = state.pairingCode
    var recoveryPostponed by rememberSaveable(recovery != null) { mutableStateOf(false) }
    var recoveryVisible by remember(recovery) { mutableStateOf(false) }
    var pairingVisible by remember(pairing) { mutableStateOf(false) }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        recoveryVisible = false
        pairingVisible = false
    }
    if (recovery != null && !recoveryPostponed) {
        val title = stringResource(R.string.sync_recovery_key)
        AlertDialog(onDismissRequest = { recoveryPostponed = true; recoveryVisible = false },
            properties = DialogProperties(securePolicy = SecureFlagPolicy.SecureOn),
            title = { Text(title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(stringResource(R.string.sync_recovery_detail))
                    if (recoveryVisible) CredentialValue(title, recovery)
                }
            },
            confirmButton = {
                if (recoveryVisible) TextButton(onClick = onRecoverySaved) { Text(stringResource(R.string.sync_recovery_saved)) }
                else TextButton(onClick = { authenticate.verify(title) { recoveryVisible = true } }) {
                    Text(stringResource(R.string.sync_recovery_show))
                }
            },
            dismissButton = { TextButton(onClick = { recoveryPostponed = true; recoveryVisible = false }) {
                Text(stringResource(R.string.sync_recovery_later))
            } })
    } else if (pairing != null) {
        val title = stringResource(R.string.sync_pairing_code)
        val visible = pairingAuthorized || pairingVisible
        AlertDialog(onDismissRequest = onDismissPair,
            properties = DialogProperties(securePolicy = SecureFlagPolicy.SecureOn),
            title = { Text(title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(stringResource(R.string.sync_pair_detail))
                    if (visible) CredentialValue(title, pairing)
                }
            },
            confirmButton = {
                if (visible) TextButton(onClick = onDismissPair) { Text(stringResource(R.string.sync_close)) }
                else TextButton(onClick = { authenticate.verify(title) { pairingVisible = true } }) {
                    Text(stringResource(R.string.sync_pair_show))
                }
            },
            dismissButton = if (visible) null else ({ TextButton(onClick = onDismissPair) { Text(stringResource(R.string.sync_close)) } }))
    }
    return if (recovery != null && recoveryPostponed) ({ recoveryPostponed = false }) else null
}

@Composable private fun CredentialValue(label: String, value: String) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var copied by remember(value) { mutableStateOf(false) }
    Text(value, style = MaterialTheme.typography.bodyLarge)
    TextButton(onClick = {
        scope.launch {
            val clip = ClipData.newPlainText(label, value)
            // 标记敏感剪贴板内容，避免系统在复制时预览密钥。
            clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
            clipboard.setClipEntry(ClipEntry(clip))
            copied = true
        }
    }) {
        Text(stringResource(if (copied) R.string.account_copied else R.string.sync_copy_credential))
    }
}
