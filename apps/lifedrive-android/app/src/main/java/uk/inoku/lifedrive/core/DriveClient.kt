package uk.inoku.lifedrive.core

import android.content.Context
import android.net.Uri
import android.webkit.MimeTypeMap
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.io.OutputStream

data class DriveObject(val raw: JSONObject, val area: String = "files") {
    val path get() = raw.getString("path")
    val name get() = raw.optString("display_name", path.substringAfterLast('/'))
    val parent get() = raw.optString("parent_path", "root").let { if (it == "root") "/" else it }
    val folder get() = raw.optString("kind") == "folder"
    val mime get() = raw.optString("media_type", mime(name))
    val size get() = raw.optLong("plaintext_size")
    val cid get() = raw.optString("content_id")
    val trash get() = raw.optString("trash_path").takeIf { it.isNotEmpty() }
    val readPath get() = trash ?: path
    val id get() = "$area:$readPath"
    fun moved(destination: String): DriveObject = DriveObject(JSONObject(raw.toString()).apply {
        put("path", destination); put("display_name", destination.substringAfterLast('/')); put("parent_path", parentOf(destination))
    }, area)
}
fun parentOf(path: String) = path.substringBeforeLast('/', "").ifEmpty { "/" }
fun childOf(parent: String, name: String) = parent.trimEnd('/') + "/" + validName(name)
fun validName(name: String): String {
    check(name.isNotBlank() && name !in listOf(".", "..") && name.toByteArray().size <= 255 && name.none { it == '/' || it == '\\' || it.code < 32 }) { "Enter a valid filename without slashes." }
    return name
}
fun mime(name: String) = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
fun kind(name: String) = when { mime(name).startsWith("image/") -> "image"; mime(name).startsWith("video/") -> "video"; mime(name).startsWith("audio/") -> "audio"; mime(name).startsWith("text/") -> "text"; else -> "file" }

class ListingChangedException : IllegalStateException("Files are still changing. Pull to refresh again shortly.")

class DriveClient(private val context: Context, val identity: Credential, val area: String = "files") {
    private val objectVersions = java.util.concurrent.ConcurrentHashMap<String, Map<String, String>>()
    val household = HouseholdClient(identity, context)
    suspend fun call(op: String, values: Map<String, String> = emptyMap(), chunk: ByteArray? = null): JSONObject {
        check(IdentityStore(context).load()?.scope == identity.scope) { "This request belongs to another identity." }
        if (identity.transport == "legacy") check(area == "files") { "Pair a household node to use separate backup storage." }
        val path = values["source_path"] ?: values["trash_path"] ?: values["path"]
        val expected = if (op in listOf("object_move", "object_copy", "object_trash", "object_purge", "trash_restore")) path?.let { objectVersions[it] }.orEmpty() else emptyMap()
        val result = household.call(op, values + expected + mapOf("storage_area" to area, "operation_id" to (values["operation_id"] ?: java.util.UUID.randomUUID().toString())), chunk)
        (result.rows("objects") + listOfNotNull(result.optJSONObject("object"))).forEach { row ->
            if (row.has("logical_id") && row.has("revision")) objectVersions[row.optString("trash_path", row.optString("path"))] = mapOf("logical_id" to row.getString("logical_id"), "expected_revision" to row.getString("revision"))
        }
        if (identity.transport != "legacy" && (area == "backups" || op in listOf("drive_open", "drive_list", "access_check", "trash_list", "upload_begin", "upload_complete"))) {
            check(result.optString("storage_area") == area) { "Update your LifeDrive node to use separate Files and backup storage." }
        }
        return result
    }
    suspend fun list(trash: Boolean = false): List<DriveObject> {
        if (identity.transport == "legacy" && area == "backups") return emptyList()
        repeat(3) { attempt ->
            // A cursor belongs to one catalog revision. After a concurrent
            // upload or backup, discard every old page and restart from page one.
            val objects = mutableListOf<DriveObject>(); val seen = mutableSetOf<String>(); var cursor = ""
            try {
                do {
                    val result = call(if (trash) "trash_list" else "drive_list", if (cursor.isEmpty()) emptyMap() else mapOf("cursor" to cursor))
                    check(result.has("objects")) { "The node did not return a file listing." }
                    objects += result.rows("objects").map { DriveObject(it, area) }
                    cursor = result.optString("next_cursor")
                    check(cursor.isNotEmpty() || !result.optBoolean("truncated")) { "The node returned an incomplete listing." }
                    check(cursor.isEmpty() || seen.add(cursor)) { "The node repeated a listing page." }
                } while (cursor.isNotEmpty())
                return objects
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (e.message != "catalog_cursor_changed: restart listing") throw e
                if (attempt < 2) delay(250L * (attempt + 1))
            }
        }
        throw ListingChangedException()
    }
    suspend fun range(item: DriveObject, start: Long, count: Int): ByteArray {
        check(start >= 0 && count in 1..(1024 * 1024))
        if (identity.transport == "legacy") {
            val out = java.io.ByteArrayOutputStream()
            while (out.size() < count) {
                val amount = minOf(524288, count - out.size())
                val reply = call("file_read", mapOf("path" to item.readPath, "start" to (start + out.size()).toString(), "count" to amount.toString()))
                val bytes = java.util.Base64.getDecoder().decode(reply.getString("bytes")); check(bytes.size == amount) { "Incomplete file range" }; out.write(bytes)
            }
            return out.toByteArray()
        }
        val started = android.os.SystemClock.elapsedRealtime()
        val url = fileURL(item)
        val authorized = android.os.SystemClock.elapsedRealtime()
        val data = fetch(url, start, count)
        if (uk.inoku.lifedrive.BuildConfig.DEBUG) android.util.Log.d("LifeDriveRange", "Read $start+$count: ticket ${authorized - started}ms, data ${android.os.SystemClock.elapsedRealtime() - authorized}ms")
        return data
    }
    /** A ticketed address for the file's bytes. The node honors the ticket for five minutes. */
    private suspend fun fileURL(item: DriveObject): Uri {
        check(IdentityStore(context).load()?.scope == identity.scope) { "This file belongs to another identity." }
        val issued = household.call("file.ticket", mapOf("path" to item.readPath, "storage_area" to area))
        return if (identity.transport != "leither" && issued.optString("url").isNotEmpty()) {
            val supplied = Uri.parse(issued.getString("url")); val origin = Uri.parse(identity.endpoint)
            check(supplied.scheme == origin.scheme && supplied.host == origin.host && supplied.port == origin.port) { "Invalid file ticket origin" }; supplied
        } else Uri.parse(household.resolver.current() + "/entry").buildUpon().appendQueryParameter("aid", APP_ID)
            .appendQueryParameter("ver", "last").appendQueryParameter("entry", "household_file").appendQueryParameter("ticket", issued.getString("ticket")).build()
    }
    private suspend fun fetch(url: Uri, start: Long, count: Int): ByteArray {
        val data = Http.request(url.toString(), headers = mapOf("Range" to "bytes=$start-${start + count - 1}"),
            fingerprint = if (identity.transport == "leither") null else identity.fingerprint, maxBytes = count)
        check(data.size == count) { "Incomplete file range" }
        return data
    }
    suspend fun download(item: DriveObject, target: File, progress: suspend (Long, Long) -> Unit = { _, _ -> }) {
        target.parentFile?.mkdirs()
        try { target.outputStream().use { downloadTo(item, it, progress) } }
        catch (e: Exception) { target.delete(); throw e }
    }
    /**
     * Fetches the whole file as iOS does: one ticket, reused until shortly
     * before it expires, and the listing's size as the length. There is no
     * separate file_get_info and no confirming listing afterwards; each was a
     * trip through the node's interpreter, and together they made opening a
     * 165 KB photo take about three seconds.
     */
    suspend fun downloadTo(item: DriveObject, output: OutputStream, progress: suspend (Long, Long) -> Unit = { _, _ -> }) {
        check(!item.folder)
        val size = item.size; check(size >= 0)
        progress(0, size)
        val reader = ranges(item)
        var offset = 0L
        while (offset < size) {
            currentCoroutineContext().ensureActive()
            val bytes = reader(offset, minOf(1024 * 1024L, size - offset).toInt())
            output.write(bytes); offset += bytes.size; progress(offset, size)
        }
    }
    /**
     * Reads ranges of one file with one ticket, renewed shortly before its five
     * minutes run out. A ticket per range was a trip through the node's
     * interpreter for every megabyte.
     */
    fun ranges(item: DriveObject): suspend (Long, Int) -> ByteArray {
        if (identity.transport == "legacy") return { start, count -> range(item, start, count) }
        val lock = kotlinx.coroutines.sync.Mutex()
        var url: Uri? = null
        var issuedAt = 0L
        return { start, count ->
            check(start >= 0 && count in 1..(1024 * 1024))
            val current = lock.withLock {
                if (url == null || android.os.SystemClock.elapsedRealtime() - issuedAt > 240_000) {
                    url = fileURL(item); issuedAt = android.os.SystemClock.elapsedRealtime()
                }
                url!!
            }
            fetch(current, start, count)
        }
    }
    suspend fun upload(file: File, parent: String, name: String = file.name, checkpointKey: String? = null,
                       replacing: String = "", progress: suspend (Long, Long) -> Unit = { _, _ -> }): DriveObject {
        validName(name)
        val target = childOf(parent, name); val size = file.length()
        val prefs = context.getSharedPreferences("uploads-${identity.scope}-$area-g${household.contentGeneration}", Context.MODE_PRIVATE)
        var begun: JSONObject? = null
        if (checkpointKey != null) prefs.getString(checkpointKey, null)?.let { text ->
            val saved = JSONObject(text)
            if (identity.transport != "legacy" && saved.optString("target_path") == target && saved.optLong("size") == size) {
                try {
                    val status = household.call("upload_status", mapOf("upload_id" to saved.getString("upload_id"), "storage_area" to area))
                    check(status.getLong("size") == size && status.getLong("next_offset") in 0..size) { "Invalid upload progress" }
                    if (area != "backups" || status.optBoolean("node_staging")) begun = saved.put("next_offset", status.getLong("next_offset"))
                } catch (e: CancellationException) { throw e } catch (e: Exception) {
                    if (e.message != "upload expired or belongs to another device") throw e
                    prefs.edit().remove(checkpointKey).commit()
                }
            }
        }
        val handle = begun ?: run {
            // Shares can name a folder that has never been used on this drive.
            // folder_create ensures its ancestors too and accepts existing folders.
            // Do this only before a new upload: a resumed handle already binds
            // its destination, even if that folder has since been renamed.
            if (area == "files" && (parent == "/Shared" || parent.startsWith("/Shared/"))) {
                call("folder_create", mapOf("parent_path" to parentOf(parent), "name" to validName(parent.substringAfterLast('/'))))
            }
            call("upload_begin", mapOf("parent_path" to parent, "name" to name, "size" to size.toString(),
                "expected_content_id" to replacing, "upload_token" to b64(randomBytes(24)), "node_staging" to if (area == "backups") "1" else "0"))
        }
        val uploadID = handle.getString("upload_id")
        if (checkpointKey != null) check(prefs.edit().putString(checkpointKey, JSONObject(handle.toString()).put("target_path", target).put("size", size).toString()).commit())
        var offset = handle.optLong("next_offset"); check(offset in 0..size)
        val maximum = handle.optInt("max_chunk_size", 4 * 1024 * 1024).coerceIn(262144, 4 * 1024 * 1024)
        var chunkSize = if (area == "backups" || size <= maximum) maximum else 1024 * 1024
        try {
            RandomAccessFile(file, "r").use { input ->
                progress(offset, size)
                while (offset < size) {
                    currentCoroutineContext().ensureActive(); input.seek(offset)
                    val bytes = ByteArray(minOf(chunkSize.toLong(), size - offset).toInt()); input.readFully(bytes)
                    val started = System.nanoTime()
                    val written = call("upload_write", mapOf("upload_id" to uploadID, "offset" to offset.toString(), "kind" to kind(name), "finish_upload" to "0"), bytes)
                    val next = written.getLong("next_offset"); check(next == offset + bytes.size && next <= size) { "Invalid confirmed upload offset" }; offset = next
                    val elapsed = (System.nanoTime() - started) / 1_000_000
                    if (elapsed < 500) chunkSize = minOf(maximum, chunkSize * 2) else if (elapsed > 3000) chunkSize = maxOf(262144, chunkSize / 2)
                    progress(offset, size)
                }
            }
            var pause = 250L
            val result = withTimeout(30 * 60_000L) {
                var completed: JSONObject
                do {
                    completed = call("upload_complete", mapOf("upload_id" to uploadID, "scratch_mid" to handle.optString("scratch_mid"),
                        "target_path" to handle.optString("target_path", target), "size" to size.toString(), "mime_type" to mime(name),
                        "kind" to kind(name), "expected_content_id" to replacing, "defer_finalize" to "1"))
                    if (completed.optString("state") == "finalizing") { delay(pause); pause = minOf(2000, pause * 2) }
                } while (completed.optString("state") == "finalizing")
                val item = DriveObject(completed.getJSONObject("object"), area)
                check((item.path == target || (handle.optString("target_parent_id").isNotEmpty() && item.raw.optString("logical_parent_id") == handle.optString("target_parent_id") && item.name == name)) && item.size == size) { "The node did not confirm the saved file" }; item
            }
            if (checkpointKey != null) prefs.edit().remove(checkpointKey).commit()
            return result
        } catch (e: Exception) {
            if (checkpointKey == null) withContext(NonCancellable) { runCatching { call("upload_abort", mapOf("upload_id" to uploadID, "scratch_mid" to handle.optString("scratch_mid"))) } }
            throw e
        }
    }
}
