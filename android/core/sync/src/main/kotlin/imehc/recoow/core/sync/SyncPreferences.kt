package imehc.recoow.core.sync

import android.content.Context

/** 连接偏好只属于本机安装，键为归一化服务器地址加账户。 */
interface SyncPreferences {
    fun clear() {}
    var reconnectEndpoint: String?
    fun enabled(connection: Credentials): Boolean
    fun setEnabled(connection: Credentials, value: Boolean)
    fun compatibilityPaused(connection: Credentials): Boolean
    fun pauseForCompatibility(connection: Credentials)
    fun lastSuccess(connection: Credentials): Long?
    fun setLastSuccess(connection: Credentials, value: Long)
}
class StoredSyncPreferences(context: Context) : SyncPreferences {
    private val store = context.getSharedPreferences("sync-preferences", Context.MODE_PRIVATE)
    override fun clear() { check(store.edit().clear().commit()) }
    override var reconnectEndpoint: String?
        get() = store.getString("reconnect_endpoint", null)
        set(value) { check(store.edit().putString("reconnect_endpoint", value).commit()) }
    private fun key(c: Credentials) = SyncEngine.endpointHash(c.endpoint + "\n" + c.account)
    override fun enabled(connection: Credentials) = store.getBoolean("enabled:${key(connection)}", false)
    override fun setEnabled(connection: Credentials, value: Boolean) {
        check(store.edit().putBoolean("enabled:${key(connection)}", value).remove("incompatible:${key(connection)}").commit())
    }
    override fun compatibilityPaused(connection: Credentials) = store.getBoolean("incompatible:${key(connection)}", false)
    override fun pauseForCompatibility(connection: Credentials) {
        check(store.edit().putBoolean("enabled:${key(connection)}", false).putBoolean("incompatible:${key(connection)}", true).commit())
    }
    override fun lastSuccess(connection: Credentials) = store.getLong("success:${key(connection)}", 0).takeIf { it > 0 }
    override fun setLastSuccess(connection: Credentials, value: Long) { check(store.edit().putLong("success:${key(connection)}", value).commit()) }
}
