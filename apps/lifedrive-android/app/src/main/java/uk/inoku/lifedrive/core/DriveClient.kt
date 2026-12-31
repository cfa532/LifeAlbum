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

enum class UploadCancellation { CANCELLED, SAVING, PENDING }

data class DriveObject(val raw: JSONObject, val area: String = "files") {
    val path get() = raw.getString("path")
    val name get() = raw.optString("display_name", path.substringAfterLast('/'))
    val parent get() = raw.optString("parent_path", "root").let { if (it == "root") "/" else it }
    val folder get() = raw.optString("kind") == "folder"
    val mime get(): String {
        val declared = raw.optString("media_type")
        val inferred = mime(name)
        // A generic or mislabeled node MIME type must not hide recognized media.
        return if (inferred.startsWith("image/") || inferred.startsWith("video/") || declared.isBlank() || declared == "application/octet-stream") inferred else declared
    }
    val size get() = raw.optLong("plaintext_size")
    val cid get() = raw.optString("content_id")
    /** When the node last committed this object, in milliseconds. Nodes that keep no times, and objects staged but not yet committed, report none. */
    val modified: Long? get() = raw.takeUnless { it.isNull("modified_at") }
        ?.let { runCatching { java.time.Instant.parse(it.getString("modified_at")).toEpochMilli() }.getOrNull() }
    val created: Long? get() = dateField("created_at")
    val originalDate: Long? get() = sequenceOf("taken_at", "captured_at", "original_date", "created_at", "modified_at").mapNotNull { dateField(it) }.firstOrNull()
    private fun dateField(key: String): Long? = runCatching { java.time.Instant.parse(raw.getString(key)).toEpochMilli() }.getOrNull()
    val trash get() = raw.optString("trash_path").takeIf { it.isNotEmpty() }
    val readPath get() = trash ?: path
    /** Where a trashed item came from, which is where Restore puts it back. */
    val originalPath get() = raw.optString("original_path").ifEmpty { path }
    val id get() = "$area:$readPath"
    fun moved(destination: String): DriveObject = DriveObject(JSONObject(raw.toString()).apply {
        put("path", destination); put("display_name", destination.substringAfterLast('/')); put("parent_path", parentOf(destination))
    }, area)
}
fun parentOf(path: String) = path.substringBeforeLast('/', "").ifEmpty { "/" }
fun childOf(parent: String, name: String) = parent.trimEnd('/') + "/" + validName(name)
fun validName(name: String): String {
    check(name.isNotBlank() && name !in listOf(".", "..") && name.toByteArray().size <= 255 && name.none { it == '/' || it == '\\' || it.code < 32 }) { L("Enter a valid filename without slashes.") }
    return name
}
fun mime(name: String): String {
    val extension = name.substringAfterLast('.', "").lowercase()
    when (extension) {
        "flv" -> return "video/x-flv"
        "m4v" -> return "video/x-m4v"
        "mpg", "mpeg", "vob" -> return "video/mpeg"
    }
    val rawMime = when (extension) {
        "arw" -> "image/x-sony-arw"
        "sr2" -> "image/x-sony-sr2"
        "srf" -> "image/x-sony-srf"
        "dng" -> "image/x-adobe-dng"
        "cr2" -> "image/x-canon-cr2"
        "cr3" -> "image/x-canon-cr3"
        "crw" -> "image/x-canon-crw"
        "nef" -> "image/x-nikon-nef"
        "nrw" -> "image/x-nikon-nrw"
        "raf" -> "image/x-fuji-raf"
        "orf" -> "image/x-olympus-orf"
        "rw2" -> "image/x-panasonic-rw2"
        "pef" -> "image/x-pentax-pef"
        "srw" -> "image/x-samsung-srw"
        "raw" -> "image/x-panasonic-raw"
        "rwl" -> "image/x-leica-rwl"
        "3fr" -> "image/x-hasselblad-3fr"
        "fff" -> "image/x-hasselblad-fff"
        "iiq" -> "image/x-phaseone-iiq"
        "x3f" -> "image/x-sigma-x3f"
        "mos" -> "image/x-leaf-mos"
        "kdc" -> "image/x-kodak-kdc"
        "dcr" -> "image/x-kodak-dcr"
        else -> null
    }
    if (rawMime != null) return rawMime
    return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream"
}
fun kind(name: String) = when { mime(name).startsWith("image/") -> "image"; mime(name).startsWith("video/") -> "video"; mime(name).startsWith("audio/") -> "audio"; mime(name).startsWith("text/") -> "text"; else -> "file" }

/** Android's built-in player has no demuxer at all for these containers, whatever
 * codecs they hold, so libVLC plays them (VlcVideoPlayer), as VLCVideoView does on iOS. */
fun playsWithVlc(name: String): Boolean =
    name.substringAfterLast('.', "").lowercase() in setOf("wmv", "avi", "flv", "mpg", "mpeg", "vob")
/** The name the node gives a video it converts: the same name with an .mp4 extension. */
fun mp4Name(name: String) = name.substringBeforeLast('.') + ".mp4"

fun validContentID(cid: String): Boolean {
    val base58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    return when {
        cid.startsWith("Qm") -> cid.length == 46 && cid.all { it in base58 }
        cid.startsWith("b") -> cid.length in 10..128 && cid.drop(1).all { it in "abcdefghijklmnopqrstuvwxyz234567" }
        cid.startsWith("z") -> cid.length in 10..128 && cid.drop(1).all { it in base58 }
        else -> false
    }
}

class ListingChangedException : IllegalStateException(L("Files are still changing. Pull to refresh again shortly."))

class DriveClient(internal val context: Context, val identity: Credential, val area: String = "files") {
    private val objectVersions = java.util.concurrent.ConcurrentHashMap<String, Map<String, String>>()
    val household = HouseholdClient(identity, context)
    suspend fun call(op: String, values: Map<String, String> = emptyMap(), chunk: ByteArray? = null, binaryChunk: Boolean = false): JSONObject {
        check(IdentityStore(context).load()?.scope == identity.scope) { L("This request belongs to another identity.") }
        if (identity.transport == "legacy") check(area == "files") { L("Pair a household node to use separate backup storage.") }
        val path = values["source_path"] ?: values["trash_path"] ?: values["path"]
        val expected = if (op in listOf("object_move", "object_copy", "object_trash", "object_purge", "trash_restore")) path?.let { objectVersions[it] }.orEmpty() else emptyMap()
        val result = household.call(op, values + expected + mapOf("storage_area" to area, "operation_id" to (values["operation_id"] ?: java.util.UUID.randomUUID().toString())), chunk, binaryChunk)
        (result.rows("objects") + listOfNotNull(result.optJSONObject("object"))).forEach { row ->
            if (row.has("logical_id") && row.has("revision")) objectVersions[row.optString("trash_path", row.optString("path"))] = mapOf("logical_id" to row.getString("logical_id"), "expected_revision" to row.getString("revision"))
        }
        if (identity.transport != "legacy" && (area == "backups" || op in listOf("drive_open", "drive_list", "access_check", "trash_list", "upload_begin", "upload_complete"))) {
            check(result.optString("storage_area") == area) { L("Update your LifeDrive node to use separate Files and backup storage.") }
        }
        return result
    }

    /** A folder snapshot can take minutes. Submit once and poll its receipt;
     *  never repeat publication after the bridge loses its response. */
    suspend fun createShare(values: Map<String, String>): JSONObject {
        if (identity.transport == "legacy" || values["kind"] == "upload") return call("share_create", values)
        val token = values.getValue("token")
        val statusValues = mapOf("token" to token)
        val completed = withTimeoutOrNull(15 * 60_000L) {
            var legacyRecovery = false
            var result = try { call("share_create", values + mapOf("async" to "1")) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (!NodeConnection.connectionFailure(e) && !e.message.orEmpty().contains("household service: context deadline exceeded")) throw e
                try { call("share_status", statusValues) }
                catch (statusError: CancellationException) { throw statusError }
                catch (statusError: Exception) {
                    // Older nodes continue the original request after the bridge's
                    // deadline. Its completed journal entry is the receipt.
                    if (!statusError.message.orEmpty().contains("operation share_status is not available")) throw statusError
                    legacyRecovery = true
                    JSONObject().put("status", "creating")
                }
            }
            while (result.optString("status") == "creating") {
                delay(2000)
                result = if (legacyRecovery) {
                    val share = call("share_list").rows("shares").firstOrNull { it.optString("token") == token }
                    if (share == null) JSONObject().put("status", "creating") else JSONObject().put("share", share)
                } else call("share_status", statusValues)
            }
            if (result.optString("status") == "failed") error(result.optString("error").ifEmpty { L("The node did not confirm that the share link was created.") })
            check(result.optJSONObject("share")?.optString("token") == token) { L("The node did not confirm that the share link was created.") }
            result
        }
        return checkNotNull(completed) { L("The node did not confirm that the share link was created.") }
    }

    suspend fun prepareBackupUploads() {
        check(area == "backups" && identity.transport != "legacy") { L("Pair a household node to use separate backup storage.") }
        check(call("health").optInt("node_staging") == 1) { L("Update your LifeDrive node to enable upload-first backups.") }
    }

    /** Recover a lost receipt by indexed path, including accepted staged uploads. */
    suspend fun backupObject(path: String): DriveObject? {
        val record = try { call("file_get_info", mapOf("path" to path)) }
        catch (e: CancellationException) { throw e }
        catch (e: IllegalStateException) {
            if (e.message == "lifedrive.file.not_found") return null
            throw e
        }
        if (!record.has("parent_path")) record.put("parent_path", parentOf(path))
        return DriveObject(record, area).also { check(it.path == path && !it.folder) { L("The node did not confirm the saved file") } }
    }

    suspend fun list(trash: Boolean = false): List<DriveObject> {
        return pagedObjects(if (trash) "trash_list" else "drive_list")
    }

    suspend fun chatArchives(app: ChatApp): List<ChatArchive> {
        val files = mutableListOf<DriveObject>()
        for (index in pagedObjects("drive_search", mapOf("query" to "index.json.enc"))) {
            val parts = index.path.split('/')
            if (parts.size != 5 || parts[2] != app.folder || index.name != "index.json.enc") continue
            val current=backupObject(index.path)?:continue
            backupObject(index.parent + "/key.json")?.let { files += listOf(current, it) }
        }
        return ChatArchives.archives(app, files)
    }

    private suspend fun pagedObjects(operation: String, values: Map<String, String> = emptyMap()): List<DriveObject> {
        if (identity.transport == "legacy" && area == "backups") return emptyList()
        repeat(3) { attempt ->
            // A cursor belongs to one catalog revision. After a concurrent
            // upload or backup, discard every old page and restart from page one.
            val objects = linkedMapOf<String, DriveObject>(); val seen = mutableSetOf<String>(); var cursor = ""
            try {
                do {
                    val result = call(operation, values + if (cursor.isEmpty()) emptyMap() else mapOf("cursor" to cursor))
                    check(result.has("objects")) { L("The node did not return a file listing.") }
                    // The final page can include staged-upload parent folders
                    // already returned by an earlier catalog page. Keep the
                    // first (catalog) row and its revision metadata; the UI
                    // and file actions identify one object by area/read path.
                    result.rows("objects").forEach { row ->
                        val item = DriveObject(row, area)
                        objects.putIfAbsent(item.id, item)
                    }
                    cursor = result.optString("next_cursor")
                    check(cursor.isNotEmpty() || !result.optBoolean("truncated")) { L("The node returned an incomplete listing.") }
                    check(cursor.isEmpty() || seen.add(cursor)) { L("The node repeated a listing page.") }
                } while (cursor.isNotEmpty())
                return objects.values.toList()
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (e.message != "catalog_cursor_changed: restart listing") throw e
                if (attempt < 2) delay(250L * (attempt + 1))
            }
        }
        throw ListingChangedException()
    }
    suspend fun range(item: DriveObject, start: Long, count: Int): ByteArray = ranges(item)(start, count)

    suspend fun previewRange(item: DriveObject, start: Long, count: Int): ByteArray {
        check(count in 1..524288)
        return ranges(item)(start, count)
    }

    private suspend fun signedRange(item: DriveObject, start: Long, count: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream(count)
        while (out.size() < count) {
            val amount = minOf(524288, count - out.size())
            val reply = call("file_read", mapOf("path" to item.readPath, "content_id" to item.cid,
                "start" to (start + out.size()).toString(), "count" to amount.toString()))
            val bytes = java.util.Base64.getDecoder().decode(reply.getString("bytes"))
            check(bytes.size == amount) { L("Incomplete file range") }
            out.write(bytes)
        }
        return out.toByteArray()
    }

    private suspend fun contentRange(item: DriveObject, start: Long, count: Int): ByteArray {
        return readContent(item) { url ->
            Http.request(url, headers = mapOf("Range" to "bytes=$start-${start + count - 1}"),
                maxBytes = count, expectedRange = start..(start + count - 1), onResponse = { NodeConnection.responded(identity.scope) })
        }
    }
    suspend fun download(item: DriveObject, target: File, progress: suspend (Long, Long) -> Unit = { _, _ -> }) {
        target.parentFile?.mkdirs()
        try {
            // Like iOS, take node content in one request. 1 MiB ranges each cost a connection
            // and a TCP slow start, which made a few-megabyte photo take seconds.
            if (directContent(item)) downloadWhole(item, target, progress)
            else target.outputStream().use { downloadTo(item, it, progress) }
        }
        catch (e: Exception) { target.delete(); throw e }
    }
    private fun directContent(item: DriveObject) = !item.network && identity.transport == "leither" && validContentID(item.cid)

    /** Encrypted chat indexes and months reuse the immutable local file, including
     * across app launches. The first fetch is a single HTTP transfer. */
    suspend fun readCachedContents(item: DriveObject, version: String? = null): ByteArray = withContext(Dispatchers.IO) {
        check(item.size in 0..Int.MAX_VALUE.toLong()) { L("Invalid file range.") }
        val cacheGeneration = MediaLocalFiles.generation
        val cacheItem = if (version == null) item else DriveObject(JSONObject(item.raw.toString()).put("content_id", "chat-tag:$version"), item.area)
        val cacheable = item.cid.isNotEmpty() || version != null
        MediaLocalFiles.lock(identity, cacheItem).withLock {
            check(IdentityStore(context).load()?.scope == identity.scope) { L("This file belongs to another identity.") }
            if (household.contentGeneration != ContentReset.generation(context, identity)) throw ContentResetException()
            val file = MediaLocalFiles.file(context, identity, cacheItem)
            if (cacheable && file.isFile && file.length() == item.size) {
                CacheRetention.touch(file)
                return@withLock file.readBytes()
            }
            file.parentFile?.mkdirs()
            val temporary = File(file.parentFile, ".chat-${java.util.UUID.randomUUID()}")
            try {
                download(item, temporary)
                currentCoroutineContext().ensureActive()
                check(IdentityStore(context).load()?.scope == identity.scope) { L("This file belongs to another identity.") }
                if (household.contentGeneration != ContentReset.generation(context, identity)) throw ContentResetException()
                if (cacheGeneration != MediaLocalFiles.generation) throw kotlinx.coroutines.CancellationException("Cache cleared")
                if (!cacheable) return@withLock temporary.readBytes()
                check(temporary.length() == item.size && temporary.renameTo(file)) { L("Incomplete file range") }
                CacheRetention.touch(file)
                NetworkContentCache.wrote(context, item.size)
                file.readBytes()
            } finally { temporary.delete() }
        }
    }
    suspend fun discardCachedContents(item:DriveObject,version:String?=null)=withContext(Dispatchers.IO){
        val cacheItem=if(version==null)item else DriveObject(JSONObject(item.raw.toString()).put("content_id","chat-tag:$version"),item.area)
        MediaLocalFiles.lock(identity,cacheItem).withLock{MediaLocalFiles.file(context,identity,cacheItem).delete()}
    }
    /** Each try goes to the address the node has now, so a retry does not repeat a dead one. */
    private suspend fun <T> readContent(item: DriveObject, action: suspend (String) -> T): T =
        NodeConnection.request(identity.scope, true) {
            household.resolver.attempt { origin ->
                action(Uri.parse(origin).buildUpon().appendPath("ipfs").appendPath(item.cid).build().toString())
            }
        }
    private suspend fun downloadWhole(item: DriveObject, target: File, progress: suspend (Long, Long) -> Unit) = coroutineScope {
        check(!item.folder)
        val size = item.size; check(size >= 0)
        check(IdentityStore(context).load()?.scope == identity.scope) { L("This file belongs to another identity.") }
        if (household.contentGeneration != ContentReset.generation(context, identity)) throw ContentResetException()
        progress(0, size)
        // The transfer runs on an I/O thread; a conflated channel carries its byte count back to the suspend callback.
        val ticks = kotlinx.coroutines.channels.Channel<Long>(kotlinx.coroutines.channels.Channel.CONFLATED)
        launch { for (done in ticks) progress(done, size) }
        try {
            readContent(item) { url ->
                Http.download(url, target, size, progress = { ticks.trySend(it) },
                    onResponse = { NodeConnection.responded(identity.scope) })
            }
        } finally { ticks.close() }
    }
    /** Reads immutable content directly from the node, without a ticket or metadata probe. */
    suspend fun downloadTo(item: DriveObject, output: OutputStream, progress: suspend (Long, Long) -> Unit = { _, _ -> }) {
        check(!item.folder)
        val size = item.size; check(size >= 0)
        progress(0, size)
        // A network file is kept as this download; its ranges are not also cached.
        val reader = if (item.network) NetworkMedia.reader(context, identity, item, retain = false) else ranges(item)
        var offset = 0L
        while (offset < size) {
            currentCoroutineContext().ensureActive()
            val bytes = reader(offset, minOf(if (item.network) NetworkMedia.maxRead.toLong() else 1024 * 1024L, size - offset).toInt())
            output.write(bytes); offset += bytes.size; progress(offset, size)
        }
    }
    /** CID reads bypass the application interpreter; pending ingress still uses signed reads. */
    fun ranges(item: DriveObject): suspend (Long, Int) -> ByteArray {
        // Shared-drive bytes come from the node's SMB connection, never from the drive's own content.
        if (item.network) return NetworkMedia.reader(context, identity, item, retain = true)
        val direct = directContent(item)
        val lock = kotlinx.coroutines.sync.Mutex()
        var checkedIdentity = false
        return { start, count ->
            check(start >= 0 && count in 1..(1024 * 1024) && start <= item.size && count <= item.size - start)
            currentCoroutineContext().ensureActive()
            lock.withLock {
                if (!checkedIdentity) {
                    check(IdentityStore(context).load()?.scope == identity.scope) { L("This file belongs to another identity.") }
                    checkedIdentity = true
                }
            }
            if (household.contentGeneration != ContentReset.generation(context, identity)) throw ContentResetException()
            val started = android.os.SystemClock.elapsedRealtime()
            val bytes = if (direct) {
                contentRange(item, start, count)
            } else signedRange(item, start, count)
            if (uk.inoku.lifedrive.BuildConfig.DEBUG) android.util.Log.d("LifeDriveRange",
                "Read $start+$count: ${if (direct) "CID" else "signed"} ${android.os.SystemClock.elapsedRealtime() - started}ms")
            bytes
        }
    }
    suspend fun abortQueuedUpload(checkpointKey: String): UploadCancellation {
        val prefs = context.getSharedPreferences("uploads-${identity.scope}-$area-g${household.contentGeneration}", Context.MODE_PRIVATE)
        val saved = prefs.getString(checkpointKey, null) ?: return UploadCancellation.CANCELLED
        val handle = JSONObject(saved)
        val reply = try {
            call("upload_abort", mapOf("upload_id" to handle.getString("upload_id"),
                "scratch_mid" to handle.optString("scratch_mid")))
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            if (e.message != "upload expired or belongs to another device") throw e
            if (handle.optBoolean("completion_requested", true)) {
                // A retired upload can still have a durable catalog receipt.
                val status = call("upload_status", mapOf("upload_id" to handle.getString("upload_id")))
                check(status.getLong("next_offset") == handle.getLong("size"))
                prefs.edit().remove(checkpointKey).commit()
                return UploadCancellation.SAVING
            }
            prefs.edit().remove(checkpointKey).commit()
            return UploadCancellation.CANCELLED
        }
        // Accepted bytes belong to the server's save queue. An abort reply is
        // not necessarily a cancellation acknowledgement.
        val result = when (reply.optString("state")) {
            "aborted" -> UploadCancellation.CANCELLED
            "staged", "committed" -> UploadCancellation.SAVING
            else -> UploadCancellation.PENDING
        }
        if (result != UploadCancellation.PENDING) prefs.edit().remove(checkpointKey).commit()
        return result
    }

    suspend fun upload(file: File, parent: String, name: String = file.name, checkpointKey: String? = null,
                       replacing: String = "", validateUpload: () -> Unit = {},
                       beforeComplete: suspend () -> Unit = {},
                       progress: suspend (Long, Long) -> Unit = { _, _ -> }): DriveObject {
        currentCoroutineContext().ensureActive()
        validateUpload()
        validName(name)
        val target = childOf(parent, name); val size = file.length()
        val prefs = context.getSharedPreferences("uploads-${identity.scope}-$area-g${household.contentGeneration}", Context.MODE_PRIVATE)
        var begun: JSONObject? = null
        if (checkpointKey != null) prefs.getString(checkpointKey, null)?.let { text ->
            val saved = JSONObject(text)
            if (identity.transport != "legacy" && saved.optString("target_path") == target && saved.optLong("size") == size) {
                try {
                    val status = household.call("upload_status", mapOf("upload_id" to saved.getString("upload_id"), "storage_area" to area))
                    check(status.getLong("size") == size && status.getLong("next_offset") in 0..size) { L("Invalid upload progress") }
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
        if (checkpointKey != null) check(prefs.edit().putString(checkpointKey, JSONObject(handle.toString()).put("target_path", target).put("size", size)
            .put("completion_requested", begun?.optBoolean("completion_requested", true) ?: false).toString()).commit())
        var offset = handle.optLong("next_offset"); check(offset in 0..size)
        val maximum = handle.optInt("max_chunk_size", 4 * 1024 * 1024).coerceIn(262144, 4 * 1024 * 1024)
        // A node that takes binary chunks advertises how large one may be. Files then start at 4 MiB and
        // adapt within [256 KiB, that limit]: double after a request under 1.5 s, halve after one over 4 s.
        // The earlier rule wanted a reply under 500 ms, which no request achieves, so large files stayed
        // small. Other nodes keep a fixed 2 MiB for Files, as TweetWeb's attachment upload sends, and
        // backups keep their own adaptive 4 MiB.
        val binaryMaximum = if (handle.optInt("binary_chunks") == 1) handle.optInt("binary_max_chunk_size", 4 * 1024 * 1024).coerceIn(262144, 16 * 1024 * 1024) else 0
        val adaptsFiles = area != "backups" && binaryMaximum > 0
        var chunkSize = if (adaptsFiles) minOf(binaryMaximum, 4 * 1024 * 1024) else if (area == "backups" || size <= maximum) maximum else minOf(maximum, 2 * 1024 * 1024)
        try {
            RandomAccessFile(file, "r").use { input ->
                progress(offset, size)
                while (offset < size) {
                    currentCoroutineContext().ensureActive(); validateUpload(); input.seek(offset)
                    val bytes = ByteArray(minOf(chunkSize.toLong(), size - offset).toInt()); input.readFully(bytes)
                    val started = System.nanoTime()
                    // A node that advertises binary_chunks takes the chunk as a binary argument instead of
                    // base64 inside the sealed packet, which was 1.8x the chunk on the wire.
                    currentCoroutineContext().ensureActive(); validateUpload()
                    val written = call("upload_write", mapOf("upload_id" to uploadID, "offset" to offset.toString(), "kind" to kind(name), "finish_upload" to "0"), bytes, handle.optInt("binary_chunks") == 1)
                    val next = written.getLong("next_offset"); check(next == offset + bytes.size && next <= size) { L("Invalid confirmed upload offset") }; offset = next
                    val elapsed = (System.nanoTime() - started) / 1_000_000
                    if (area == "backups") { if (elapsed < 500) chunkSize = minOf(maximum, chunkSize * 2) else if (elapsed > 3000) chunkSize = maxOf(262144, chunkSize / 2) }
                    else if (adaptsFiles) { if (bytes.size == chunkSize && elapsed < 1500) chunkSize = minOf(binaryMaximum, chunkSize * 2) else if (elapsed > 4000) chunkSize = maxOf(262144, chunkSize / 2) }
                    progress(offset, size)
                }
            }
            currentCoroutineContext().ensureActive()
            validateUpload()
            beforeComplete()
            if (checkpointKey != null) {
                val saved = JSONObject(prefs.getString(checkpointKey, null) ?: error("Missing upload checkpoint"))
                check(prefs.edit().putString(checkpointKey, saved.put("completion_requested", true).toString()).commit())
            }
            var pause = 250L
            val result = withTimeout(30 * 60_000L) {
                var completed: JSONObject
                do {
                    currentCoroutineContext().ensureActive(); validateUpload()
                    completed = call("upload_complete", mapOf("upload_id" to uploadID, "scratch_mid" to handle.optString("scratch_mid"),
                        "target_path" to handle.optString("target_path", target), "size" to size.toString(), "mime_type" to mime(name),
                        "kind" to kind(name), "expected_content_id" to replacing, "defer_finalize" to "1"))
                    if (completed.optString("state") == "finalizing") { delay(pause); pause = minOf(2000, pause * 2) }
                } while (completed.optString("state") == "finalizing")
                val item = DriveObject(completed.getJSONObject("object"), area)
                check((item.path == target || (handle.optString("target_parent_id").isNotEmpty() && item.raw.optString("logical_parent_id") == handle.optString("target_parent_id") && item.name == name)) && item.size == size) { L("The node did not confirm the saved file") }; item
            }
            if (checkpointKey != null) prefs.edit().remove(checkpointKey).commit()
            return result
        } catch (e: Exception) {
            if (checkpointKey == null) withContext(NonCancellable) { runCatching { call("upload_abort", mapOf("upload_id" to uploadID, "scratch_mid" to handle.optString("scratch_mid"))) } }
            throw e
        }
    }
}
