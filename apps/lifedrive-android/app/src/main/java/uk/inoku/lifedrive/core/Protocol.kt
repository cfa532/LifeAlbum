package uk.inoku.lifedrive.core

import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import kotlinx.coroutines.*
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager
import java.security.cert.X509Certificate
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

const val APP_ID = "FKI2uZtAp6ZjUeecxQ4PvBq4bvK"
fun b64(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
fun un64(value: String): ByteArray = Base64.getUrlDecoder().decode(value)
fun randomBytes(n: Int) = ByteArray(n).also { SecureRandom().nextBytes(it) }
fun java.io.InputStream.readBounded(limit: Int): ByteArray {
    val out = ByteArrayOutputStream(); val buffer = ByteArray(minOf(limit, 32768))
    while (out.size() < limit) { val n = read(buffer, 0, minOf(buffer.size, limit - out.size())); if (n < 0) break; out.write(buffer, 0, n) }
    return out.toByteArray()
}
fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
private const val HEX_DIGITS = "0123456789abcdef"

/** Hash/cache keys are ASCII, independent of locale. String.format per byte
 * repeatedly initialized Android's ICU formatters on the chat UI thread. */
fun hex(bytes: ByteArray): String {
    val chars = CharArray(bytes.size * 2)
    for (i in bytes.indices) {
        val value = bytes[i].toInt() and 0xff
        chars[i * 2] = HEX_DIGITS[value ushr 4]
        chars[i * 2 + 1] = HEX_DIGITS[value and 0x0f]
    }
    return String(chars)
}
fun obj(vararg pairs: Pair<String, Any?>) = JSONObject().apply { pairs.forEach { put(it.first, it.second ?: JSONObject.NULL) } }
fun JSONObject.rows(key: String): List<JSONObject> = optJSONArray(key)?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } } ?: emptyList()
fun checked(reply: JSONObject): JSONObject {
    check(reply.optBoolean("success")) { reply.optJSONObject("error")?.optString("code") ?: L("The node refused this request.") }
    return reply.optJSONObject("data") ?: error(L("The node returned an unreadable reply."))
}

/** Hprose 2: UTF-16 string lengths and reference slots match the iOS codec. */
object Hprose {
    fun call(method: String, args: List<Any?>): ByteArray {
        val out = ByteArrayOutputStream()
        fun raw(s: String) { out.write(s.toByteArray()) }
        fun write(v: Any?) {
            when (v) {
                null, JSONObject.NULL -> raw("n")
                is Boolean -> raw(if (v) "t" else "f")
                is Number -> raw(if (v is Float || v is Double) "d$v;" else "l$v;")
                is String -> { raw("s${v.length}\""); raw(v); raw("\"") }
                is ByteArray -> { raw("b${v.size}\""); out.write(v); raw("\"") }
                is JSONObject -> { val keys = v.keys().asSequence().toList(); raw("m${keys.size}{"); keys.forEach { write(it); write(v.get(it)) }; raw("}") }
                is Map<*, *> -> { raw("m${v.size}{"); v.forEach { (k, value) -> write(k.toString()); write(value) }; raw("}") }
                is List<*> -> { raw("a${v.size}{"); v.forEach { write(it) }; raw("}") }
                else -> error(L("Unsupported RPC value"))
            }
        }
        raw("C"); write(method); write(args); raw("z")
        return out.toByteArray()
    }
    fun result(data: ByteArray): Any? = Reader(data).result()
    private class Reader(val data: ByteArray) {
        var p = 0
        val refs = mutableListOf<Any?>()
        // A Go struct crosses as a class definition (c) naming its fields, then objects (o) that cite it by index.
        val classes = mutableListOf<List<String>>()
        fun byte(): Int { check(p < data.size) { L("Incomplete RPC reply") }; return data[p++].toInt() and 255 }
        fun expect(c: Char) { check(byte() == c.code) { L("Invalid RPC reply") } }
        fun until(c: Char): String { val start = p; while (p < data.size && data[p].toInt() != c.code) p++; check(p < data.size); val s = data.copyOfRange(start, p).toString(Charsets.UTF_8); p++; return s }
        fun count(c: Char) = until(c).let { if (it.isEmpty()) 0 else it.toInt() }.also { check(it in 0..16_777_216) }
        fun utf16(n: Int): String {
            val start = p; var units = 0
            while (units < n) {
                val first = byte(); val bytes = when { first < 128 -> 1; first and 224 == 192 -> 2; first and 240 == 224 -> 3; first and 248 == 240 -> 4; else -> error(L("Invalid UTF-8")) }
                repeat(bytes - 1) { check(byte() and 192 == 128) }
                units += if (bytes == 4) 2 else 1
            }
            check(units == n)
            return data.copyOfRange(start, p).toString(Charsets.UTF_8)
        }
        fun value(depth: Int = 0): Any? {
            check(depth < 64) { L("RPC nesting limit exceeded") }
            return when (val tag = byte().toChar()) {
                in '0'..'9' -> tag.digitToInt()
                'n' -> null
                'e' -> ""
                't' -> true
                'f' -> false
                'i', 'l' -> until(';').toLong()
                'd' -> until(';').toDouble()
                'u' -> utf16(1)
                's' -> utf16(count('"')).also { expect('"'); refs.add(it) }
                'b' -> { val n = count('"'); check(p + n <= data.size); data.copyOfRange(p, p + n).also { p += n; expect('"'); refs.add(it) } }
                'r' -> refs[until(';').toInt()]
                'a' -> { val n = count('{'); val a = JSONArray(); refs.add(a); repeat(n) { a.put(value(depth + 1) ?: JSONObject.NULL) }; expect('}'); a }
                'm' -> { val n = count('{'); val m = JSONObject(); refs.add(m); repeat(n) { val key = value(depth + 1).toString(); val v = value(depth + 1); m.put(key, if (v is ByteArray) Base64.getEncoder().encodeToString(v) else v ?: JSONObject.NULL) }; expect('}'); m }
                'c' -> { utf16(count('"')); expect('"'); val n = count('{'); classes.add(List(n) { value(depth + 1).toString() }); expect('}'); value(depth) }
                'o' -> {
                    val fields = classes.getOrNull(count('{')) ?: error(L("Invalid RPC reply"))
                    val m = JSONObject(); refs.add(m)
                    fields.forEach { key -> val v = value(depth + 1); m.put(key, if (v is ByteArray) Base64.getEncoder().encodeToString(v) else v ?: JSONObject.NULL) }
                    expect('}'); m
                }
                else -> error(L("Unsupported RPC reply tag: {0}", tag))
            }
        }
        fun result(): Any? = when (byte().toChar()) {
            'R' -> value().also { expect('z') }
            'E' -> error(value()?.toString() ?: L("RPC failed"))
            else -> error(L("Unreadable RPC response"))
        }
    }
}

class HttpStatusException(val status: Int) : IllegalStateException(L("The node returned HTTP {0}.", status))

/** A warm-ahead cover request (`warm=1`) waits behind the screen's own cover requests: it
 * only prepares covers nobody is looking at yet. */
fun coverPriority(operation: String, values: Map<String, String>): Int =
    if (values["warm"] == "1") -2 else mediaRequestPriority(operation)

fun mediaRequestPriority(operation: String): Int = when (operation) {
    "network.read", "file_read", "file.ticket", "file_ticket", "drive_download", "read", "download", "stat" -> 1
    "network.preview", "network.previews", "video_poster", "thumbnails", "preview", "previews" -> -1
    else -> 0
}

/** One invocation per node/app, with opened-file reads ahead of queued covers. */
private class MAppCalls {
    private class Waiting(val priority: Int, val turn: CompletableDeferred<Unit> = CompletableDeferred())
    private var active = false
    private val waiting = mutableListOf<Waiting>()
    suspend fun <T> withTurn(priority: Int, block: suspend () -> T): T {
        val call = Waiting(priority)
        synchronized(this) {
            if (!active) { active = true; call.turn.complete(Unit) } else waiting += call
        }
        try { call.turn.await(); currentCoroutineContext().ensureActive(); return block() }
        finally {
            synchronized(this) {
                // Cancellation before admission removes just this waiter; after admission it hands off the slot.
                if (!waiting.remove(call)) {
                    val next = waiting.maxByOrNull { it.priority }
                    if (next == null) active = false
                    else { waiting.remove(next); next.turn.complete(Unit) }
                }
            }
        }
    }
}

object Http {
    private val appCalls=java.util.concurrent.ConcurrentHashMap<String,MAppCalls>()
    private val requests = java.util.concurrent.Executors.newFixedThreadPool(12)
    suspend fun request(url: String, body: ByteArray? = null, headers: Map<String, String> = emptyMap(),
                        fingerprint: String? = null, timeout: Int = 60_000, maxBytes: Int = 16 * 1024 * 1024,
                        expectedRange: LongRange? = null, onResponse: (suspend () -> Unit)? = null): ByteArray = withContext(Dispatchers.IO) {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.instanceFollowRedirects = false
        connection.connectTimeout = minOf(timeout, 15_000); connection.readTimeout = timeout
        connection.useCaches = false
        if (fingerprint != null) {
            check(connection is HttpsURLConnection && fingerprint.matches(Regex("[a-f0-9]{64}"))) { L("Invalid pinned node address") }
            val trust = object : X509TrustManager {
                override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
                override fun checkClientTrusted(chain: Array<X509Certificate>, auth: String) { error(L("Client certificates are not used")) }
                override fun checkServerTrusted(chain: Array<X509Certificate>, auth: String) {
                    if (chain.isEmpty() || hex(sha(chain[0].encoded)) != fingerprint) throw java.security.cert.CertificateException(L("Node certificate changed"))
                }
            }
            connection.sslSocketFactory = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }.socketFactory
            // The invitation pins the exact leaf certificate, including self-signed LAN nodes.
            connection.hostnameVerifier = javax.net.ssl.HostnameVerifier { _, _ -> true }
        }
        val received = java.util.concurrent.atomic.AtomicBoolean(false)
        try { suspendCancellableCoroutine<ByteArray> { continuation ->
        val future = requests.submit {
        try {
            if (!continuation.isActive) return@submit
            headers.forEach { (k, v) -> connection.setRequestProperty(k, v) }
            if (body != null) { connection.requestMethod = "POST"; connection.doOutput = true; connection.setFixedLengthStreamingMode(body.size); connection.outputStream.use { it.write(body) } }
            val status = connection.responseCode
            received.set(true)
            if (status !in 200..299) throw HttpStatusException(status)
            if (expectedRange != null) {
                val range = connection.getHeaderField("Content-Range").orEmpty()
                check(status == 206 && range.substringBefore('/') == "bytes ${expectedRange.first}-${expectedRange.last}" &&
                    (range.substringAfter('/', "").toLongOrNull() ?: 0) > expectedRange.last) { L("The node returned another file range") }
            }
            val result = connection.inputStream.use { input ->
                val out = ByteArrayOutputStream(); val buffer = ByteArray(32768)
                while (true) { if (!continuation.isActive) throw CancellationException(); val n = input.read(buffer); if (n < 0) break; check(out.size() + n <= maxBytes) { L("Node response exceeded its size limit") }; out.write(buffer, 0, n) }
                out.toByteArray()
            }
            if (expectedRange != null) check(result.size.toLong() == expectedRange.last - expectedRange.first + 1) { L("Incomplete file range") }
            continuation.resume(result)
        } catch (e: Exception) { if (continuation.isActive) continuation.resumeWithException(e) }
        finally { connection.disconnect() }
        }
        continuation.invokeOnCancellation { connection.disconnect(); future.cancel(true) }
        } } finally { if (received.get()) onResponse?.invoke() }
    }
    /** One GET streamed to a file, for immutable content of known size. A retry starts the file over. */
    suspend fun download(url: String, target: java.io.File, expectedSize: Long, timeout: Int = 60_000,
                         progress: ((Long) -> Unit)? = null, onResponse: (suspend () -> Unit)? = null): Unit = withContext(Dispatchers.IO) {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.instanceFollowRedirects = false
        connection.connectTimeout = minOf(timeout, 15_000); connection.readTimeout = timeout
        connection.useCaches = false
        val received = java.util.concurrent.atomic.AtomicBoolean(false)
        try { suspendCancellableCoroutine<Unit> { continuation ->
        val future = requests.submit {
        try {
            if (!continuation.isActive) return@submit
            val status = connection.responseCode
            received.set(true)
            if (status != 200) throw HttpStatusException(status)
            var total = 0L
            connection.inputStream.use { input -> target.outputStream().use { out ->
                val buffer = ByteArray(65536)
                while (true) {
                    if (!continuation.isActive) throw CancellationException()
                    val n = input.read(buffer); if (n < 0) break
                    total += n; check(total <= expectedSize) { L("Node response exceeded its size limit") }
                    out.write(buffer, 0, n); progress?.invoke(total)
                }
            } }
            check(total == expectedSize) { L("Incomplete file range") }
            continuation.resume(Unit)
        } catch (e: Exception) { if (continuation.isActive) continuation.resumeWithException(e) }
        finally { connection.disconnect() }
        }
        continuation.invokeOnCancellation { connection.disconnect(); future.cancel(true) }
        } } finally { if (received.get()) onResponse?.invoke() }
    }
    suspend fun rpc(origin: String, method: String, args: List<Any?>, timeout: Int = 60_000, onResponse: (suspend () -> Unit)? = null): Any? = Hprose.result(request(origin.trimEnd('/') + "/webapi/", Hprose.call(method, args), mapOf("Content-Type" to "application/hprose"), timeout = timeout, onResponse = onResponse))
    suspend fun run(origin: String, entry: String, values: Map<String, String> = emptyMap(), arguments: List<Any> = emptyList(), onResponse: (suspend () -> Unit)? = null,
                    priority: Int = mediaRequestPriority(values["op"] ?: entry)): JSONObject =
        run(origin, entry, arguments, onResponse, priority) { values }

    /** [prepare] builds the request only once this call holds the application's turn. A
     * household request carries the time it was signed and the node refuses it 90 s later;
     * signed before queueing behind this phone's other calls, it could reach a busy node
     * already expired. */
    suspend fun run(origin: String, entry: String, arguments: List<Any>, onResponse: (suspend () -> Unit)?,
                    priority: Int, prepare: () -> Map<String, String>): JSONObject =
        appCalls.computeIfAbsent(origin.trimEnd('/')+"|"+APP_ID){MAppCalls()}.withTurn(priority) {
            val request=mapOf("aid" to APP_ID,"ver" to "last","api_version" to "v1","request_id" to "android_${b64(randomBytes(12))}")+prepare()
            repeat(4){attempt->
                try{return@withTurn checked(rpc(origin,"RunMApp",listOf(entry,request,arguments),onResponse=onResponse) as? JSONObject?:error(L("Invalid node response")))}
                catch(e:CancellationException){throw e}
                catch(e:Exception){
                    if(e.message?.startsWith("app busy: another request is still running for this app")!=true || attempt==3)throw e
                    delay(250L*(attempt+1))
                }
            }
            error(L("The node refused this request."))
        }

}
