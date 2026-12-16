package imehc.recoow.core.sync

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.work.*
import dagger.Module
import dagger.Provides
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import imehc.recoow.core.data.records.ReceivedRecordStore
import imehc.recoow.core.database.DatabaseHost
import imehc.recoow.core.domain.sync.SyncProblem
import imehc.recoow.core.domain.sync.SyncRepository
import imehc.recoow.core.network.SyncApiFactory
import java.io.File
import java.util.concurrent.TimeUnit
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

@Module
@InstallIn(SingletonComponent::class)
object SyncModule {
    @Provides @Singleton fun deviceIdentity(@ApplicationContext context: Context): imehc.recoow.core.domain.sync.DeviceIdentity =
        object : imehc.recoow.core.domain.sync.DeviceIdentity { override val id: String get() = CredentialVault(context).localDeviceId }

    @Provides @Singleton fun engine(@ApplicationContext context: Context, host: DatabaseHost, received: ReceivedRecordStore): SyncEngine {
        val vault = CredentialVault(context)
        val store = SyncStore(host, received, vault)
        val debug = context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
        return SyncEngine(vault, SyncApiFactory(allowLocalHttp = debug, profile = host.clientSource?.profile()), store, received,
            MediaTransfer(store, File(context.cacheDir, "sync-transfer")), CredentialVault(context, "pending-sync-credentials"), StoredSyncPreferences(context))
    }
    @Provides fun repository(engine: SyncEngine): SyncRepository = engine
    @Provides fun accountRepository(engine: SyncEngine): imehc.recoow.core.domain.sync.AccountSecurityRepository = engine
}

@EntryPoint
@InstallIn(SingletonComponent::class)
interface SyncWorkerEntryPoint { fun repository(): SyncRepository }

class SyncWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val repository = EntryPointAccessors.fromApplication(applicationContext, SyncWorkerEntryPoint::class.java).repository()
        return try {
            if (repository.sync(manual = false)) Result.success() else {
                when (repository.state.value.problem) {
                    SyncProblem.SERVER_ADDRESS, SyncProblem.AUTHENTICATION, SyncProblem.INCOMPATIBLE, SyncProblem.ACCOUNT_REPLACEMENT -> Result.failure()
                    else -> Result.retry()
                }
            }
        } catch (cancelled: CancellationException) { throw cancelled
        } catch (_: Exception) { Result.retry() }
    }
}

@Singleton
class SyncRuntime @Inject constructor(@param:ApplicationContext private val context: Context,
    private val host: DatabaseHost, private val repository: SyncRepository) : DefaultLifecycleObserver {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var started = false
    private var syncJob: Job? = null
    private var retryJob: Job? = null
    @Volatile private var syncRequested = false
    private val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
    private val permanentProblems = setOf(SyncProblem.SERVER_ADDRESS, SyncProblem.AUTHENTICATION,
        SyncProblem.INCOMPATIBLE, SyncProblem.ACCOUNT_REPLACEMENT)

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        private var lastNetwork: Pair<Network, Boolean>? = null
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            if (!capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return
            val validated = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            val next = network to validated
            if (next == lastNetwork) return
            lastNetwork = next
            scope.launch {
                repository.refreshCompatibilityIfPaused()
                if (validated && repository.state.value.enabled && repository.state.value.connection != null) {
                    // 网络恢复后清除退避并立即请求同步，避免等待下一轮周期任务。
                    repository.resetRetry()
                    request()
                }
            }
        }
        override fun onLost(network: Network) {
            if (lastNetwork?.first == network) lastNetwork = null
        }
    }

    @OptIn(FlowPreview::class)
    fun start() {
        if (started) return
        started = true
        ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        context.getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(networkCallback)
        scope.launch { repository.refreshCompatibilityIfPaused() }
        scope.launch {
            try { repository.refresh() } catch (cancelled: CancellationException) { throw cancelled } catch (_: Exception) { /* Retry on foreground. */ }
            host.observe { it.records().observeLocalChanges() }.distinctUntilChanged().debounce(750)
                .catch { error -> if (error is CancellationException) throw error; repository.refresh() }
                .collect {
                    // 保存后直接在进程内发起单飞同步，WorkManager 仅作为后台/进程被杀后的兜底。
                    request()
                    // 联网约束或关闭同步会延后任务，首页仍需反映刚保存的本地修改。
                    repository.refresh()
                }
        }
        scope.launch {
            repository.state.map { it.connection != null && it.enabled }.distinctUntilChanged().collect { enabled ->
                val work = WorkManager.getInstance(context)
                if (enabled) request()
                else {
                    syncRequested = false
                    retryJob?.cancel(); retryJob = null
                    syncJob?.cancel(); syncJob = null
                    work.cancelUniqueWork("sync-on-demand")
                }
            }
        }
    }

    override fun onStart(owner: LifecycleOwner) {
        scope.launch {
            repository.refreshCompatibilityIfPaused()
            repository.refresh()
        }
        request()
    }

    /**
     * 自动同步入口：进程内单飞，同步运行期间的新请求会在当前同步结束后补跑一次。
     * 失败后按同步引擎的退避时间重试，跨进程兜底交给一次性 WorkManager。
     */
    fun request() {
        val state = repository.state.value
        if (!state.enabled || state.connection == null) return
        syncRequested = true
        retryJob?.cancel(); retryJob = null
        if (syncJob?.isActive == true) return
        syncJob = scope.launch {
            var ranSuccess = false
            try {
                while (syncRequested && isActive) {
                    syncRequested = false
                    val ok = try { repository.sync(manual = false) }
                        catch (cancelled: CancellationException) { throw cancelled }
                        catch (_: Exception) { false }
                    if (ok) { ranSuccess = true; continue }
                    val current = repository.state.value
                    if (current.problem in permanentProblems) break
                    val delayMs = repository.nextRetryDelayMillis()
                    if (current.enabled && delayMs > 0) scheduleRetry(delayMs)
                    else enqueueFallback()
                    break
                }
                if (ranSuccess) {
                    WorkManager.getInstance(context).cancelUniqueWork("sync-on-demand")
                    if (!syncRequested) repository.refresh()
                }
            } finally {
                syncJob = null
            }
        }
    }

    private fun scheduleRetry(delayMs: Long) {
        retryJob?.cancel()
        retryJob = scope.launch {
            delay(delayMs)
            retryJob = null
            request()
        }
        // 进程可能在等待期间被杀，保底任务仍由 WorkManager 接管。
        enqueueFallback(delayMs)
    }

    private fun enqueueFallback(delayMs: Long = 0) {
        if (!repository.state.value.enabled || repository.state.value.connection == null) return
        val builder = OneTimeWorkRequestBuilder<SyncWorker>().setConstraints(constraints)
        if (delayMs > 0) builder.setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
        WorkManager.getInstance(context).enqueueUniqueWork("sync-on-demand", ExistingWorkPolicy.REPLACE, builder.build())
    }
}
