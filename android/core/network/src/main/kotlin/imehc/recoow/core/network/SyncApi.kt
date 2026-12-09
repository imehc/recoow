package imehc.recoow.core.network

import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.ResponseBody
import retrofit2.Response
import retrofit2.Retrofit
import retrofit2.http.*

class SyncHttpException(val status: Int, val resetRequired: Boolean = false, val deviceTokenInvalid: Boolean = false) : IOException("HTTP $status")
class SyncEndpointException : IllegalArgumentException("Invalid server address")

/** 不使用全局凭据或可变拦截器：一个 API 实例只属于一条连接。 */
interface SyncApi {
    suspend fun get(path: String, query: Map<String, String> = emptyMap()): ByteArray
    suspend fun delete(path: String): ByteArray
    suspend fun post(path: String, body: JsonObject): ByteArray
    suspend fun put(path: String, body: JsonObject): ByteArray = throw UnsupportedOperationException("PUT is unavailable")
    suspend fun upload(key: String, checksum: String, type: String, file: File): ByteArray
    suspend fun mediaExists(key: String, checksum: String, size: Long): Boolean = false
    suspend fun download(key: String, file: File, limit: Long)
}

internal interface RetrofitEndpoints {
    @HEAD suspend fun head(@Url path: String): Response<Unit>
    @GET @Streaming suspend fun get(@Url path: String, @QueryMap query: Map<String, String>): Response<ResponseBody>
    @DELETE @Streaming suspend fun delete(@Url path: String): Response<ResponseBody>
    @POST @Streaming suspend fun post(@Url path: String, @Body body: RequestBody): Response<ResponseBody>
    @PUT @Streaming suspend fun put(@Url path: String, @QueryMap query: Map<String, String>, @Body body: RequestBody): Response<ResponseBody>
}

interface SyncApiProvider {
    fun endpoint(value: String): String
    fun create(endpoint: String, token: String? = null): SyncApi
}

class SyncApiFactory(private val allowLocalHttp: Boolean = false, private val profile: JsonObject? = null) : SyncApiProvider {
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .connectTimeout(20, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS)
        .callTimeout(120, TimeUnit.SECONDS).build()

    override fun endpoint(value: String): String {
        try {
            val url = value.trim().toHttpUrl()
            require(url.username.isEmpty() && url.password.isEmpty() && url.query == null && url.fragment == null)
            val local = url.host in setOf("localhost", "127.0.0.1", "10.0.2.2", "::1")
            require(url.isHttps || allowLocalHttp && local)
            return url.newBuilder().encodedPath(url.encodedPath.trimEnd('/') + "/").build().toString()
        } catch (_: IllegalArgumentException) {
            // URL 解析错误信息可能带出地址中的凭据。
            throw SyncEndpointException()
        }
    }

    override fun create(endpoint: String, token: String?): SyncApi {
        val base = endpoint(endpoint).toHttpUrl()
        val scoped = client.newBuilder().addInterceptor { chain ->
            val original = chain.request()
            check(original.url.scheme == base.scheme && original.url.host == base.host && original.url.port == base.port)
            val request = original.newBuilder().header("Accept", "application/json")
            if (profile != null) {
                for ((key, header) in mapOf("client" to "X-Recoow-Client", "os" to "X-Recoow-OS", "appVersion" to "X-Recoow-App-Version", "osVersion" to "X-Recoow-OS-Version", "localDeviceId" to "X-Recoow-Device-Id")) {
                    profile[key]?.jsonPrimitive?.contentOrNull?.takeIf { it.isNotBlank() }?.let { request.header(header, it) }
                }
            }
            if (token != null) request.header("Authorization", "Bearer $token")
            chain.proceed(request.build())
        }.build()
        val retrofit = Retrofit.Builder().baseUrl(base).client(scoped).build().create(RetrofitEndpoints::class.java)
        return object : SyncApi {
            override suspend fun get(path: String, query: Map<String, String>) = read(retrofit.get(path, query.mapKeys { APIFields.name(it.key) }))
            override suspend fun delete(path: String) = read(retrofit.delete(path))
            override suspend fun post(path: String, body: JsonObject) = read(retrofit.post(path, APIFields.rename(body, false).toString().toRequestBody("application/json".toMediaType())))
            override suspend fun put(path: String, body: JsonObject) =
                read(retrofit.put(path, emptyMap(), APIFields.rename(body, false).toString().toRequestBody("application/json".toMediaType())))
            override suspend fun upload(key: String, checksum: String, type: String, file: File) =
                read(retrofit.put("api/media/objects/$key", mapOf("checksum" to checksum, "content_type" to type), file.asRequestBody(type.toMediaType())))
            override suspend fun mediaExists(key: String, checksum: String, size: Long): Boolean {
                val response = retrofit.head("api/media/objects/$key")
                if (response.code() == 404) { response.errorBody()?.close(); return false }
                if (!response.isSuccessful) failure(response)
                require(response.headers()["ETag"] == "\"$checksum\"" && response.headers()["Content-Length"]?.toLongOrNull() == size) { "Invalid media identity" }
                return true
            }
            override suspend fun download(key: String, file: File, limit: Long) {
                val body = checked(retrofit.get("api/media/objects/$key", emptyMap()))
                withContext(Dispatchers.IO) {
                    body.use {
                        require(it.contentLength() <= limit) { "Media exceeds declared size" }
                        // v2 允许相同字节配不同 MIME 元数据复用，因此身份由 SHA-256 加大小确定。
                        require(it.contentType() != null) { "Invalid media content type" }
                        it.byteStream().use { input -> file.outputStream().use { output ->
                            val buffer = ByteArray(64 * 1024); var count = 0L
                            while (true) {
                                currentCoroutineContext().ensureActive()
                                val read = input.read(buffer); if (read < 0) break
                                count += read; require(count <= limit) { "Media exceeds declared size" }
                                output.write(buffer, 0, read)
                            }
                            output.fd.sync()
                        } }
                    }
                }
            }
        }
    }

    private suspend fun read(response: Response<ResponseBody>): ByteArray = withContext(Dispatchers.IO) {
        checked(response).use { body ->
            // 大分页包含完整快照，需限制内存分配，但不能截断已接受的数据。
            val max = 64L * 1024 * 1024
            require(body.contentLength() <= max) { "Sync response too large" }
            body.byteStream().use { stream ->
                val out = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val count = stream.read(buffer); if (count < 0) break
                    require(out.size().toLong() + count <= max) { "Sync response too large" }
                    out.write(buffer, 0, count)
                }
                out.toByteArray()
            }
        }
    }

    private fun checked(response: Response<ResponseBody>): ResponseBody {
        if (response.isSuccessful) return requireNotNull(response.body())
        failure(response)
    }

    private fun failure(response: Response<*>): Nothing {
        // 响应体可能含凭据或用户记录，绝不能输出到日志或界面。
        val error = response.errorBody()?.use { it.byteStream().readBytesLimited(4096).decodeToString() }
        val status = response.code()
        val deviceTokenInvalid = status == 401 && response.raw().request.header("Authorization")?.startsWith("Bearer ") == true &&
            runCatching { Json.parseToJsonElement(error.orEmpty()).jsonObject["code"]?.jsonPrimitive?.content }
                .getOrNull() == "device_token_invalid"
        throw SyncHttpException(status, status == 409 && error?.contains("reset_required") == true, deviceTokenInvalid)
    }

    private fun java.io.InputStream.readBytesLimited(limit: Int): ByteArray {
        val buffer = ByteArray(limit); var count = 0
        while (count < limit) { val size = read(buffer, count, limit - count); if (size < 0) break; count += size }
        return buffer.copyOf(count)
    }
}
