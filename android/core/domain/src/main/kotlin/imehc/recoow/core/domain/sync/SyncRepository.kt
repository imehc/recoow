package imehc.recoow.core.domain.sync

import kotlinx.coroutines.flow.StateFlow

enum class ConnectionMethod { CREATE, PAIR, RECOVER, LOGIN }
interface DeviceIdentity { val id: String }
enum class SyncProblem { SERVER_ADDRESS, CONNECTION, AUTHENTICATION, INCOMPATIBLE, STORAGE, RESET, ACCOUNT_REPLACEMENT, MEDIA, PENDING, RATE_LIMIT }
data class SyncConnection(val endpoint: String, val accountId: String, val serverDeviceId: String, val canPair: Boolean = false)
data class ConflictValue(val chineseLabel: String, val englishLabel: String, val local: String, val remote: String)
data class RecordConflict(val table: String, val id: String, val localSnapshot: String, val remoteSnapshot: String, val remoteVersion: Long,
    val values: List<ConflictValue> = emptyList(), val localDeleted: Boolean = false, val remoteDeleted: Boolean = false)
enum class SyncStage { IDLE, PREPARING, UPLOADING, DOWNLOADING, APPLYING }
data class SyncDevice(val id: String, val name: String, val owner: Boolean, val lastSeenAt: String)
data class SyncLastChange(val deviceId: String, val deviceName: String, val client: String, val acceptedAtMs: Long)
data class SyncState(val loaded: Boolean = false, val connection: SyncConnection? = null, val running: Boolean = false,
    val pending: Int = 0, val conflicts: List<RecordConflict> = emptyList(), val waitingRows: Int = 0,
    val pendingMedia: Int = 0, val notificationJobs: Int = 0, val problem: SyncProblem? = null,
    val recoveryKey: String? = null, val pairingCode: String? = null,
    val enabled: Boolean = false, val lastSuccessAt: Long? = null, val stage: SyncStage = SyncStage.IDLE,
    val devices: List<SyncDevice> = emptyList(), val reconnectEndpoint: String? = null,
    /** 服务端在 receivedCursor 之后尚未同步到本端的记录数；未读取到或旧服务端时为 null。 */
    val serverPending: Int? = null, val lastChange: SyncLastChange? = null)

interface SyncRepository {
    /** 本地数据集原子操作期间，禁止网络写入。 */
    suspend fun <T> localMaintenance(clearCredentials: Boolean = false, action: suspend () -> T): T = action()
    val state: StateFlow<SyncState>
    suspend fun setEnabled(enabled: Boolean)
    suspend fun refreshDevices()
    suspend fun revokeDevice(id: String)
    suspend fun refresh()
    /** 仅为协议不兼容的暂停连接重新校验能力，不开启同步。 */
    suspend fun refreshCompatibilityIfPaused()
    suspend fun connect(endpoint: String, method: ConnectionMethod, secret: String, deviceName: String, username: String = "")
    suspend fun confirmCloudReset()
    suspend fun disconnect()
    suspend fun sync(manual: Boolean = true): Boolean
    /** 网络恢复或回到前台时清除退避，立即允许同步。 */
    suspend fun resetRetry() {}
    /** 当前同步目标建议的退避等待时间（毫秒）。 */
    suspend fun nextRetryDelayMillis(): Long = 0
    suspend fun resolve(table: String, id: String, remoteVersion: Long, keepLocal: Boolean)
    suspend fun acknowledgeRecoveryKey()
    suspend fun generatePairingCode()
    suspend fun dismissPairingCode()
}
