package uk.inoku.lifedrive.core

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

/** An anonymous share session never borrows the recipient's paired identity. */
class SharedMedia(val context: Context, val origin: String, val token: String, password: String, val viewer: String, val record: JSONObject) {
    val id = UUID.randomUUID().toString()
    val name = record.optString("name")
    val folder = record.optJSONObject("share")?.optString("kind") == "folder"
    private val network = record.optJSONObject("share")?.optString("source") == "network"
    private val passwordHash = if (password.isEmpty()) "" else hex(sha("$token:$password".toByteArray()))
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val permits = Semaphore(2)
    private val jobs = mutableMapOf<String, Deferred<File>>()
    private val waiters = mutableMapOf<Deferred<File>, Int>()
    private val directory = File(context.cacheDir, "shared-preview-$id").apply { mkdirs() }
    private val covers = object : android.util.LruCache<String, Bitmap>(16 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }
    @Volatile private var pinnedFile = ""
    fun pin(item: DriveObject?) {
        pinnedFile = item?.let { fileFor(it).name }.orEmpty()
        synchronized(jobs) {
            jobs.filterKeys { it != item?.id }.values.filter { !it.isCompleted }.forEach { it.cancel() }
        }
    }
    private fun fileFor(item: DriveObject) = File(directory, hex(sha((item.path + item.cid).toByteArray())) + "." + item.name.substringAfterLast('.', "dat").filter { it.isLetterOrDigit() }.take(12))
    suspend fun call(op: String, values: Map<String, String> = emptyMap()): JSONObject = Http.run(origin, "network_share",
        mapOf("op" to op, "token" to token, "viewer" to viewer, "password_hash" to passwordHash) + values)
    suspend fun nodeThumbnail(item: DriveObject): NodeThumbnail {
        if (token.isEmpty()) return NodeThumbnail.Unavailable // Direct CID links use the local decoder.
        return try {
            ThumbnailBatcher.request(this, item).also { currentCoroutineContext().ensureActive() }
        } catch (e: CancellationException) { throw e }
        catch (e: IllegalStateException) {
            // An older node has no share-preview operation. Access and transport
            // failures must not turn into a download of the original.
            if (e.message == "lifedrive.share.invalid_path") NodeThumbnail.Unavailable else throw e
        }
    }
    suspend fun browse(path: String): List<DriveObject> = withContext(Dispatchers.IO) {
        val rows = call(if (network) "browse" else "snapshot_browse", mapOf("path" to path)).getJSONArray("entries")
        (0 until rows.length()).map { entry(rows.getJSONObject(it)) }
    }
    private fun entry(row: JSONObject): DriveObject {
        val path = row.getString("path")
        return DriveObject(obj("path" to path, "display_name" to row.getString("name"), "parent_path" to parentOf(path),
            "kind" to if (row.optBoolean("folder")) "folder" else kind(row.getString("name")),
            "plaintext_size" to row.optLong("size"), "content_id" to row.optString("version")), "public:$id")
    }
    suspend fun single(): DriveObject = withContext(Dispatchers.IO) {
        val stat = if (network) call("stat", mapOf("path" to "/")) else {
            val connection = URL(url("/")).openConnection() as HttpURLConnection
            try { connection.requestMethod = "HEAD"; connection.connectTimeout = 15000; connection.readTimeout = 15000
                check(connection.responseCode == 200 && connection.contentLengthLong >= 0)
                obj("size" to connection.contentLengthLong)
            } finally { connection.disconnect() }
        }
        entry(obj("name" to name, "path" to "/", "size" to stat.optLong("size"), "version" to stat.optString("version")))
    }
    private fun url(path: String): String {
        val direct = record.optString("_direct_cid")
        if (direct.isNotEmpty()) {
            check(validContentID(direct))
            return origin.trimEnd('/') + "/ipfs/" + Uri.encode(direct)
        }
        val mid = record.optString("share_mid")
        check(mid.matches(Regex("[A-Za-z0-9_-]{27}"))) { L("This share no longer contains an available file.") }
        validName(name)
        return origin.trimEnd('/') + "/mm/$mid:last/" + Uri.encode(name) +
            if (folder) path.split('/').filter { it.isNotEmpty() }.joinToString("/", prefix = "/") { Uri.encode(it) } else ""
    }
    suspend fun read(item: DriveObject, offset: Long, count: Int): ByteArray = withContext(Dispatchers.IO) {
        require(offset >= 0 && offset < item.size && count > 0)
        val length = minOf(count.toLong(), 4 * 1024 * 1024L, item.size - offset).toInt()
        if (network) {
            val reply = call("read", mapOf("path" to item.path, "version" to item.cid, "offset" to "$offset", "count" to "$length"))
            val bytes = android.util.Base64.decode(reply.getString("data"), android.util.Base64.DEFAULT)
            check(reply.optLong("size") == item.size && bytes.size == length) { L("The file changed. Refresh the folder and download again.") }
            bytes
        } else {
            if (token.isNotEmpty()) Http.run(origin, "share_open", mapOf("token" to token, "viewer" to viewer, "password_hash" to passwordHash))
            val connection = URL(url(item.path)).openConnection() as HttpURLConnection
            try {
                connection.connectTimeout = 15000; connection.readTimeout = 30000
                connection.setRequestProperty("Range", "bytes=$offset-${offset + length - 1}")
                check(connection.responseCode == 206 || connection.responseCode == 200 && offset == 0L && item.size == length.toLong())
                val bytes = ByteArray(length)
                connection.inputStream.use { input ->
                    var done = 0
                    while (done < length) { ensureActive(); val n = input.read(bytes, done, length - done); check(n > 0); done += n }
                }
                bytes
            } finally { connection.disconnect() }
        }
    }
    fun cover(item: DriveObject): Bitmap? = covers.get(item.path + item.cid)
    private val originalCovers = mutableSetOf<String>()
    private val coverChanges = MutableStateFlow(0L)
    val coverRevision: StateFlow<Long> = coverChanges
    fun completedOriginal(item: DriveObject): File? = fileFor(item).takeIf { it.isFile && it.length() == item.size }
    @Synchronized fun originalCover(item: DriveObject): Bitmap? = if (item.path + item.cid in originalCovers) cover(item) else null
    @Synchronized fun keepCover(item: DriveObject, bitmap: Bitmap, original: Boolean = false) {
        val key = item.path + item.cid
        if (!original && key in originalCovers) return
        covers.put(key, bitmap)
        if (original) { originalCovers += key; coverChanges.value++ }
    }
    private val progress = java.util.concurrent.ConcurrentHashMap<String, MutableStateFlow<Float?>>()
    fun downloadProgress(item: DriveObject): StateFlow<Float?> = progress.getOrPut(item.id) { MutableStateFlow(null) }
    suspend fun original(item: DriveObject): File {
        val task = synchronized(jobs) {
            jobs[item.id]?.takeIf { !it.isCancelled && (!it.isCompleted || fileFor(item).isFile) } ?: scope.async(start = CoroutineStart.LAZY) {
                val state=progress.getOrPut(item.id) { MutableStateFlow(null) };state.value=0f
                try { permits.withPermit {
                    check(item.size in 0..128L * 1024 * 1024) { L("This file is too large to preview.") }
                    val file = fileFor(item)
                    val partial = File.createTempFile(".shared-", ".partial", directory)
                    try {
                        partial.outputStream().use { output ->
                            var offset = 0L
                            while (offset < item.size) { ensureActive(); val bytes = read(item, offset, minOf(4 * 1024 * 1024L, item.size - offset).toInt()); output.write(bytes); offset += bytes.size;state.value=if(item.size>0)(offset.toDouble()/item.size).toFloat() else 1f }
                        }
                        if (network) check(call("stat", mapOf("path" to item.path)).optString("version") == item.cid) { L("The file changed. Refresh the folder and download again.") }
                        ensureActive()
                        check(partial.renameTo(file)); file.setLastModified(System.currentTimeMillis())
                        var size = directory.listFiles().orEmpty().sumOf { it.length() }
                        for (old in directory.listFiles().orEmpty().filter { it != file && !it.name.endsWith(".partial") }.sortedBy { it.lastModified() }) {
                            if (size <= 384L * 1024 * 1024) break
                            // Keep the current fullscreen original while browsing neighboring photos.
                            if (old.name == pinnedFile) continue
                            size -= old.length(); old.delete()
                        }
                        file
                    } finally { partial.delete() }
                } } finally { state.value=null }
            }.also { jobs[item.id] = it; it.start() }
        }
        synchronized(jobs) { waiters[task] = (waiters[task] ?: 0) + 1 }
        try { return task.await() }
        finally {
            synchronized(jobs) {
                val remaining = (waiters[task] ?: 1) - 1
                if (remaining == 0) {
                    waiters.remove(task)
                    if (!task.isCompleted && fileFor(item).name != pinnedFile) task.cancel()
                } else waiters[task] = remaining
            }
        }
    }
    fun close() { scope.cancel(); covers.evictAll(); scope.coroutineContext[Job]?.invokeOnCompletion { directory.deleteRecursively() } }
}
