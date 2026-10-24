package uk.inoku.lifedrive.core

import android.content.Context
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.util.Base64

/**
 * Network drives are read-only SMB connections made by the node, so browsing,
 * previews, streaming and downloads use the same authenticated household
 * requests on Wi-Fi and mobile data. The phone never reaches the SMB server.
 *
 * A network entry is carried as a [DriveObject] whose area is "network:<drive>",
 * its content ID is the node's file version (size:modification-nanoseconds) and
 * its read path is the share path. That lets Files' tiles, covers, gallery and
 * player show it unchanged, as iOS reuses the same Files components.
 */
data class NetworkDrive(val id: String, val name: String, val host: String, val share: String, val addedAt: Long) {
    val location get() = "$host / $share"
    fun toJson(): JSONObject = obj("id" to id, "name" to name, "host" to host, "share" to share, "added_at" to addedAt)
    companion object {
        fun of(row: JSONObject) = NetworkDrive(row.optString("id"), row.optString("name"), row.optString("host"), row.optString("share"), row.optLong("added_at"))
        /** Newest connection first, as on the node. */
        fun ordered(drives: List<NetworkDrive>) = drives.sortedWith(compareByDescending<NetworkDrive> { it.addedAt }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name })
    }
}

const val NETWORK_AREA = "network:"
val DriveObject.network get() = area.startsWith(NETWORK_AREA)
val DriveObject.driveID get() = area.removePrefix(NETWORK_AREA)

fun networkEntry(drive: String, row: JSONObject): DriveObject {
    val path = row.optString("path"); val version = row.optString("version")
    val raw = JSONObject().put("path", path).put("display_name", row.optString("name")).put("parent_path", parentOf(path))
        .put("kind", if (row.optBoolean("folder")) "folder" else "file").put("plaintext_size", row.optLong("size")).put("content_id", version)
    // The node's version is size:modification-time-in-nanoseconds.
    version.substringAfter(':', "").toLongOrNull()?.takeIf { it > 0 }?.let { raw.put("modified_at", java.time.Instant.ofEpochSecond(0, it).toString()) }
    listOf("taken_at", "captured_at", "original_date", "created_at").forEach { key -> if (!row.isNull(key)) raw.put(key, row.get(key)) }
    return DriveObject(raw, NETWORK_AREA + drive)
}

private fun hash(value: String) = hex(sha(value.toByteArray()))
private fun JSONObject.spans(): List<LongArray> = optJSONArray("spans")?.let { a -> (0 until a.length()).map { a.getJSONArray(it).let { s -> longArrayOf(s.getLong(0), s.getLong(1)) } } } ?: emptyList()

/** Modification dates on cache entries are explicit last-access timestamps. */
internal object CacheRetention {
    const val lifetime = 14L * 24 * 60 * 60 * 1000
    fun accessed(file: File): Long = if (file.isDirectory) maxOf(file.lastModified(), file.listFiles().orEmpty().maxOfOrNull { it.lastModified() } ?: 0L) else file.lastModified()
    fun expired(file: File, now: Long = System.currentTimeMillis()) = file.exists() && now - accessed(file) > lifetime
    fun touch(file: File) { file.setLastModified(System.currentTimeMillis()) }
    fun size(file: File): Long = if (file.isFile) file.length() else file.walkTopDown().filter { it.isFile }.sumOf { it.length() }
}

/**
 * Sparse bytes and the cover share one versioned entry. Incomplete files are
 * readable only through recorded ranges, never advertised as full copies.
 * Downloaded copies and listings share one 8 GB budget and expire after 14
 * idle days; a streaming read is never evicted within a minute of its last use.
 */
object NetworkContentCache {
    @Volatile var generation = 0L
        private set
    private const val limit = 8_000_000_000L
    private var written = 0L
    private var knownSize = 0L
    private var lastSweep = 0L

    data class Key(val scope: String, val drive: String, val path: String, val version: String, val size: Long, val name: String)
    fun key(scope: String, item: DriveObject) = Key(scope, item.driveID, item.path, item.cid, item.size, item.name)

    private fun root(context: Context) = File(context.cacheDir, "network-content-v1")
    fun downloads(context: Context, scope: String) = File(context.cacheDir, "network-downloads-v1/$scope")
    fun driveFolder(drive: String) = hash(drive)
    private fun listings(context: Context) = File(context.filesDir, "network-listings-v1")
    private fun directory(context: Context, key: Key) = File(root(context), "${key.scope}/${driveFolder(key.drive)}/${hash(listOf(key.path, key.version, key.size.toString()).joinToString("\u0000"))}")
    private fun payload(directory: File, key: Key) = File(directory, "content." + key.name.substringAfterLast('.', "").filter { it.isLetterOrDigit() }.take(12))

    private fun record(context: Context, key: Key): List<LongArray>? {
        val directory = directory(context, key)
        if (CacheRetention.expired(directory)) { directory.deleteRecursively(); return null }
        return runCatching {
            val saved = JSONObject(File(directory, "ranges.json").readText())
            if (saved.optString("scope") != key.scope || saved.optString("drive") != key.drive || saved.optString("path") != key.path ||
                saved.optString("version") != key.version || saved.optLong("size", -1) != key.size) return null
            saved.spans().takeIf { spans -> spans.all { it[0] >= 0 && it[1] > it[0] && it[1] <= key.size } }
        }.getOrNull()
    }
    private fun saveRecord(directory: File, key: Key, spans: List<LongArray>) {
        val temporary = File(directory, "ranges.json.tmp")
        temporary.writeText(obj("scope" to key.scope, "drive" to key.drive, "path" to key.path, "version" to key.version, "size" to key.size,
            "spans" to JSONArray(spans.map { JSONArray(it.toList()) })).toString())
        check(temporary.renameTo(File(directory, "ranges.json")))
    }

    @Synchronized fun read(context: Context, key: Key, offset: Long, count: Int): ByteArray? {
        if (offset < 0 || count <= 0) return null
        val spans = record(context, key) ?: return null
        val span = spans.firstOrNull { it[0] <= offset && offset < it[1] } ?: return null
        val directory = directory(context, key)
        return runCatching {
            RandomAccessFile(payload(directory, key), "r").use { file ->
                val length = minOf(count.toLong(), span[1] - offset).toInt()
                val bytes = ByteArray(length)
                file.seek(offset); file.readFully(bytes)
                CacheRetention.touch(directory)
                bytes
            }
        }.getOrNull()
    }

    @Synchronized fun write(context: Context, data: ByteArray, key: Key, offset: Long, expected: Long) {
        if (generation != expected || offset < 0 || offset > key.size || data.size.toLong() > key.size - offset || (data.isEmpty() && key.size != 0L)) return
        // Cache failures must not interrupt delivery of downloaded bytes.
        runCatching {
            val directory = directory(context, key).apply { mkdirs() }
            val file = payload(directory, key)
            var spans = record(context, key).orEmpty()
            if (!file.exists()) { file.createNewFile(); spans = emptyList() }
            RandomAccessFile(file, "rw").use { it.seek(offset); it.write(data); it.fd.sync() }
            if (data.isNotEmpty()) {
                val merged = mutableListOf<LongArray>()
                for (span in (spans + longArrayOf(offset, offset + data.size)).sortedBy { it[0] }) {
                    val last = merged.lastOrNull()
                    if (last != null && span[0] <= last[1]) last[1] = maxOf(last[1], span[1]) else merged += longArrayOf(span[0], span[1])
                }
                spans = merged
            }
            saveRecord(directory, key, spans)
            CacheRetention.touch(directory)
            wrote(context, data.size.toLong())
        }
    }

    @Synchronized fun preview(context: Context, key: Key): ByteArray? {
        if (record(context, key) == null) return null
        val directory = directory(context, key)
        return runCatching { File(directory, "preview.jpg").readBytes().also { CacheRetention.touch(directory) } }.getOrNull()
    }
    @Synchronized fun savePreview(context: Context, key: Key, bytes: ByteArray, expected: Long) {
        if (generation != expected) return
        runCatching {
            val directory = directory(context, key).apply { mkdirs() }
            val spans = record(context, key).orEmpty()
            val temporary = File(directory, "preview.tmp")
            temporary.writeBytes(bytes)
            check(temporary.renameTo(File(directory, "preview.jpg")))
            saveRecord(directory, key, spans)
            CacheRetention.touch(directory)
            wrote(context, bytes.size.toLong())
        }
    }

    @Synchronized fun touch(context: Context, key: Key) {
        val directory = directory(context, key)
        if (CacheRetention.expired(directory)) directory.deleteRecursively() else if (directory.exists()) CacheRetention.touch(directory)
    }

    @Synchronized fun forget(context: Context, scope: String, drive: String? = null) {
        generation++
        val suffix = drive?.let { "/" + driveFolder(it) }.orEmpty()
        File(root(context), scope + suffix).deleteRecursively()
        File(downloads(context, scope), suffix.removePrefix("/")).deleteRecursively()
    }
    @Synchronized fun clear(context: Context): Boolean {
        generation++
        return listOf(root(context), File(context.cacheDir, "network-downloads-v1")).all { !it.exists() || it.deleteRecursively() }
    }

    @Synchronized fun wrote(context: Context, bytes: Long = 0) {
        written += maxOf(0, bytes)
        if (knownSize + written > limit || written >= 32L * 1024 * 1024 || System.currentTimeMillis() - lastSweep > 60_000) sweep(context)
    }

    /** One shared budget across content, downloaded copies and listings. Never visits uploads, exports or personal-file caches. */
    private fun sweep(context: Context) {
        val now = System.currentTimeMillis()
        lastSweep = now; written = 0
        val entries = mutableListOf<Triple<File, Long, Long>>()
        fun add(file: File) { entries += Triple(file, CacheRetention.accessed(file), CacheRetention.size(file)) }
        for (base in listOf(root(context), File(context.cacheDir, "network-downloads-v1"))) {
            for (scope in base.listFiles().orEmpty()) for (drive in scope.listFiles().orEmpty()) drive.listFiles().orEmpty().forEach(::add)
        }
        listings(context).walkTopDown().filter { it.isFile && !it.name.startsWith('.') }.forEach(::add)
        var total = entries.sumOf { it.third }
        for ((file, accessed, bytes) in entries.sortedBy { it.second }) {
            if (!(now - accessed > CacheRetention.lifetime || total > limit)) continue
            // A reader may have just been handed this entry; give it time to open it.
            if (now - accessed <= 60_000 || CacheRetention.accessed(file) != accessed) continue
            if (file.deleteRecursively()) total -= bytes
        }
        knownSize = total
    }
}

/**
 * Last successful metadata only, scoped to an account and share. Disk I/O runs
 * on callers' IO threads, never the UI thread; the node still authorizes every read.
 */
object NetworkListingCache {
    @Volatile var generation = 0L
        private set
    private class Folder(val scope: String, val drive: String, val path: String, val entries: List<DriveObject>)
    private val folders = LinkedHashMap<String, Folder>(32, 0.75f, true)
    private val connections = mutableMapOf<String, List<NetworkDrive>>()

    private fun root(context: Context) = File(context.filesDir, "network-listings-v1")
    private fun directory(context: Context, scope: String) = File(root(context), scope)
    private fun driveDirectory(context: Context, scope: String, drive: String) = File(directory(context, scope), NetworkContentCache.driveFolder(drive))
    private fun file(context: Context, scope: String, drive: String, path: String) = File(driveDirectory(context, scope, drive), hash(path) + ".json")
    private fun key(scope: String, drive: String, path: String) = listOf(scope, drive, path).joinToString("\u0000")
    private fun write(context: Context, bytes: ByteArray, target: File) {
        // Cache availability never prevents browsing.
        runCatching {
            target.parentFile!!.mkdirs()
            val temporary = File.createTempFile(".listing-", ".tmp", target.parentFile)
            try { temporary.writeBytes(bytes); check(temporary.renameTo(target)) } finally { temporary.delete() }
            bound(context)
            NetworkContentCache.wrote(context, bytes.size.toLong())
        }
    }
    /** On disk: at most 128 snapshots / 32 MiB; the oldest go first. */
    private fun bound(context: Context) {
        val files = root(context).walkTopDown().filter { it.isFile && it.name != "drives.json" && !it.name.startsWith('.') }.sortedBy { it.lastModified() }.toMutableList()
        var bytes = files.sumOf { it.length() }
        while (files.isNotEmpty() && (files.size > 128 || bytes > 32L * 1024 * 1024)) { val old = files.removeAt(0); bytes -= old.length(); old.delete() }
    }
    private fun remember(folder: Folder) {
        folders[key(folder.scope, folder.drive, folder.path)] = folder
        while (folders.size > 24 || folders.values.sumOf { it.entries.size } > 40_000) { val eldest = folders.keys.first(); folders.remove(eldest) }
    }

    @Synchronized fun folder(context: Context, scope: String, drive: String, path: String): List<DriveObject>? {
        val key = key(scope, drive, path); val target = file(context, scope, drive, path)
        if (CacheRetention.expired(target)) { folders.remove(key); target.delete(); return null }
        if (target.exists()) CacheRetention.touch(target)
        folders[key]?.let { return it.entries }
        return runCatching {
            if (target.length() > 8L * 1024 * 1024) return null
            val saved = JSONObject(target.readText())
            if (saved.optString("scope") != scope || saved.optString("drive") != drive || saved.optString("path") != path) return null
            Folder(scope, drive, path, saved.rows("entries").map { DriveObject(it, NETWORK_AREA + drive) }).also(::remember).entries
        }.getOrNull()
    }
    @Synchronized fun saveFolder(context: Context, entries: List<DriveObject>, scope: String, drive: String, path: String, expected: Long) {
        if (generation != expected) return
        val bytes = obj("scope" to scope, "drive" to drive, "path" to path, "entries" to JSONArray(entries.map { it.raw })).toString().toByteArray()
        if (bytes.size > 8 * 1024 * 1024) return
        remember(Folder(scope, drive, path, entries))
        write(context, bytes, file(context, scope, drive, path))
    }

    private fun drivesFile(context: Context, scope: String) = File(directory(context, scope), "drives.json")
    @Synchronized fun drives(context: Context, scope: String): List<NetworkDrive>? {
        val target = drivesFile(context, scope)
        if (CacheRetention.expired(target)) { connections.remove(scope); target.delete(); return null }
        if (target.exists()) CacheRetention.touch(target)
        connections[scope]?.let { return it }
        return runCatching {
            val saved = JSONObject(target.readText())
            if (saved.optString("scope") != scope) return null
            saved.rows("drives").map(NetworkDrive::of).also { connections[scope] = it }
        }.getOrNull()
    }
    @Synchronized fun saveDrives(context: Context, drives: List<NetworkDrive>, scope: String, expected: Long) {
        if (generation != expected) return
        val removed = drives(context, scope).orEmpty().map { it.id }.toSet() - drives.map { it.id }.toSet()
        if (removed.isNotEmpty()) { generation++; removed.forEach { purge(context, scope, it) } }
        persist(context, drives, scope)
        removed.forEach { NetworkContentCache.forget(context, scope, it) }
    }
    @Synchronized fun updateDrive(context: Context, original: NetworkDrive, updated: NetworkDrive?, scope: String) {
        generation++
        val drives = drives(context, scope).orEmpty().filterNot { it.id == original.id }
        if (updated == null) purge(context, scope, original.id)
        persist(context, if (updated != null) drives + updated else drives, scope)
        if (updated == null) NetworkContentCache.forget(context, scope, original.id)
    }
    private fun persist(context: Context, drives: List<NetworkDrive>, scope: String) {
        connections[scope] = drives
        write(context, obj("scope" to scope, "drives" to JSONArray(drives.map { it.toJson() })).toString().toByteArray(), drivesFile(context, scope))
    }
    @Synchronized fun forgetFolder(context: Context, scope: String, drive: String, path: String) {
        generation++
        folders.remove(key(scope, drive, path))
        file(context, scope, drive, path).delete()
    }
    @Synchronized fun forget(context: Context, scope: String) {
        generation++
        folders.keys.filter { it.startsWith(scope + "\u0000") }.forEach(folders::remove)
        connections.remove(scope)
        directory(context, scope).deleteRecursively()
        NetworkContentCache.forget(context, scope)
    }
    private fun purge(context: Context, scope: String, drive: String) {
        folders.keys.filter { it.startsWith(scope + "\u0000" + drive + "\u0000") }.forEach(folders::remove)
        driveDirectory(context, scope, drive).deleteRecursively()
    }
}

object NetworkMedia {
    /**
     * How much one read may carry, as the node announces it (`max_read` in its list and browse replies).
     * Every request passes through the node's interpreter one at a time, so fewer, larger reads are what
     * makes a file fast. Until the node has said, reads keep to 512 KiB.
     */
    @Volatile var maxRead = 524288
        private set
    fun learn(reply: JSONObject) { reply.optInt("max_read").takeIf { it >= 65536 }?.let { maxRead = minOf(it, 16 * 1024 * 1024) } }
    private val unavailable = mutableSetOf<String>()
    /** A cover the node cannot make is not asked for again this session. */
    @Synchronized fun isUnavailable(key: String) = key in unavailable
    @Synchronized fun markUnavailable(key: String) { unavailable += key }
    @Synchronized fun clearUnavailable() = unavailable.clear()

    suspend fun call(household: HouseholdClient, op: String, item: DriveObject, extra: Map<String, String> = emptyMap()): JSONObject =
        household.call(op, extra + mapOf("id" to item.driveID, "path" to item.path, "version" to item.cid))

    /**
     * Reads of at most 512 KiB reach the node; a larger request is assembled. A retained reader keeps
     * every range on disk for streaming and covers. Whole-file downloads do not: they are kept as a
     * download, not twice. File versions and account scope are checked on every range.
     */
    fun reader(context: Context, identity: Credential, item: DriveObject, retain: Boolean): suspend (Long, Int) -> ByteArray {
        val household = HouseholdClient(identity, context)
        val key = NetworkContentCache.key(identity.scope, item)
        var checkedIdentity = false
        val changed = L("The file changed. Refresh the folder and download again.")
        return { start, count ->
            check(start >= 0 && count in 1..(16 * 1024 * 1024) && start <= item.size && count <= item.size - start) { changed }
            if (!checkedIdentity) {
                check(IdentityStore(context).load()?.scope == identity.scope) { L("This file belongs to another identity.") }
                checkedIdentity = true
            }
            val out = ByteArrayOutputStream(count)
            while (out.size() < count) {
                currentCoroutineContext().ensureActive()
                val offset = start + out.size()
                val length = minOf(count - out.size(), maxRead)
                val bytes = (if (retain) withContext(Dispatchers.IO) { NetworkContentCache.read(context, key, offset, length) } else null) ?: run {
                    val generation = NetworkContentCache.generation
                    val reply = call(household, "network.read", item, mapOf("offset" to offset.toString(), "count" to length.toString()))
                    val data = runCatching { Base64.getDecoder().decode(reply.optString("data")) }.getOrNull()
                    check(data != null && reply.optLong("size", -1) == item.size && data.isNotEmpty() && data.size <= length) { changed }
                    if (retain) withContext(Dispatchers.IO) { NetworkContentCache.write(context, data, key, offset, generation) }
                    data
                }
                out.write(bytes)
            }
            out.toByteArray()
        }
    }
}

/** Folder contents of one connection: the saved listing first, then a refresh that never clears it. */
class NetworkBrowser(private val model: AppModel, val driveID: String) {
    var path by mutableStateOf("/"); private set
    var entries by mutableStateOf<List<DriveObject>>(emptyList()); private set
    var hasListing by mutableStateOf(false); private set
    var refreshing by mutableStateOf(false); private set
    /** True only while the user pulled to refresh; a quiet revalidation shows no pull indicator. */
    var pulling by mutableStateOf(false); private set
    var error by mutableStateOf(""); private set
    private var token = 0L
    private var job: Job? = null

    fun navigate(destination: String) {
        if (path != destination) { path = destination; entries = emptyList(); hasListing = false; error = "" }
        refresh()
    }
    fun refresh(visible: Boolean = false) {
        job?.cancel()
        if (visible) pulling = true
        job = model.scope.launch { load() }
    }
    fun stop() { job?.cancel(); token++; refreshing = false; pulling = false }

    private suspend fun load() {
        val held = model.identity ?: run { pulling = false; return }
        val scope = held.scope; val requested = path; val mine = ++token
        refreshing = true; error = ""
        fun current() = mine == token && model.identity?.scope == scope && path == requested
        try {
            val generation = NetworkListingCache.generation
            if (!hasListing) {
                val cached = withContext(Dispatchers.IO) { NetworkListingCache.folder(model.context, scope, driveID, requested) }
                if (!current()) return
                if (cached != null) { entries = cached; hasListing = true }
            }
            val result = withContext(Dispatchers.IO) { model.client().household.call("network.browse", mapOf("id" to driveID, "path" to requested)) }
            if (NetworkListingCache.generation != generation || !current()) return
            if (!result.has("entries")) throw IllegalStateException(L("Cannot list this folder."))
            NetworkMedia.learn(result)
            val fresh = result.rows("entries").map { networkEntry(driveID, it) }.filter { !it.name.startsWith(".") }
            // An unchanged listing does not replace the list, so scroll position is kept.
            if (entries.map { it.raw.toString() } != fresh.map { it.raw.toString() }) entries = fresh
            hasListing = true
            withContext(Dispatchers.IO) { NetworkListingCache.saveFolder(model.context, fresh, scope, driveID, requested, generation) }
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            if (!current()) return
            // NodeConnection already retried and updates the Offline row, as on the Files page; the saved listing stays.
            if (NodeConnection.connectionFailure(e)) return
            val reason = e.message.orEmpty()
            val drive = model.networkDrives.firstOrNull { it.id == driveID }
            if ("revoked" in reason || "not enrolled" in reason) {
                withContext(Dispatchers.IO) { NetworkListingCache.forget(model.context, scope) }
                if (!current()) return
                entries = emptyList(); hasListing = false; model.forgetNetworkDrives()
            } else if (reason == "Network drive not found." && drive != null) {
                withContext(Dispatchers.IO) { NetworkListingCache.updateDrive(model.context, drive, null, scope) }
                if (!current()) return
                entries = emptyList(); hasListing = false
                model.networkConnectionChanged(drive, null)
            } else if (reason in setOf("This path is unavailable or is a symbolic link.", "Cannot open this file or folder on the share.", "Cannot open this share. Check its name and permissions.")) {
                withContext(Dispatchers.IO) { NetworkListingCache.forgetFolder(model.context, scope, driveID, requested) }
                if (!current()) return
                entries = emptyList(); hasListing = false
            }
            error = L(reason.ifEmpty { "The node refused this request." })
        } finally { if (mine == token) { refreshing = false; pulling = false } }
    }
}

/** Rename and remove for linked drives. Both need a native device manager; the node enforces that. */
class NetworkConnectionActions(private val model: AppModel) {
    var renaming by mutableStateOf<NetworkDrive?>(null); private set
    var removing by mutableStateOf<NetworkDrive?>(null); private set
    var alias by mutableStateOf("")
    var working by mutableStateOf(false); private set
    var failure by mutableStateOf("")

    val validAlias get() = alias.trim().let { it.isNotEmpty() && it.toByteArray().size <= 240 && it.none { c -> c == '\n' || c == '\r' || c == '\u0000' } }
    fun rename(drive: NetworkDrive) { if (working) return; failure = ""; alias = drive.name; renaming = drive }
    fun remove(drive: NetworkDrive) { if (working) return; failure = ""; removing = drive }
    fun reset() { renaming = null; removing = null; failure = ""; alias = "" }
    fun apply(op: String, drive: NetworkDrive) {
        val held = model.identity ?: return
        if (working) return
        working = true; failure = ""
        val name = alias.trim()
        model.scope.launch {
            try {
                val result = withContext(Dispatchers.IO) { model.client().household.call(op, mapOf("id" to drive.id, "name" to name)) }
                if (model.identity?.scope != held.scope) return@launch
                if (op == "network.rename") {
                    val updated = NetworkDrive.of(result)
                    check(updated.id == drive.id) { L("The node refused this request.") }
                    withContext(Dispatchers.IO) { NetworkListingCache.updateDrive(model.context, drive, updated, held.scope) }
                    if (model.identity?.scope != held.scope) return@launch
                    model.networkConnectionChanged(drive, updated)
                } else {
                    check(result.optBoolean("removed")) { L("The node refused this request.") }
                    withContext(Dispatchers.IO) { NetworkListingCache.updateDrive(model.context, drive, null, held.scope) }
                    if (model.identity?.scope != held.scope) return@launch
                    model.networkConnectionChanged(drive, null)
                }
                reset()
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { if (model.identity?.scope == held.scope) failure = L(e.message ?: "The node refused this request.") }
            finally { working = false }
        }
    }
}

class NetworkServer(val host: String, val name: String)

/** Setup state. Discovery runs on the node's LAN, so shortcuts remain useful when this phone is away from home. */
class NetworkConnector(private val model: AppModel) {
    val owner = model.identity?.scope
    var servers by mutableStateOf<List<NetworkServer>>(emptyList()); private set
    var shares by mutableStateOf<List<String>>(emptyList()); private set
    var searching by mutableStateOf(false); private set
    var discoveryError by mutableStateOf(""); private set
    var partialDiscovery by mutableStateOf(false); private set
    var working by mutableStateOf(false); private set
    var listingShares by mutableStateOf(false); private set
    var error by mutableStateOf(""); private set
    var showingError by mutableStateOf(false)
    var name by mutableStateOf("")
    var host by mutableStateOf(""); private set
    var share by mutableStateOf(""); private set
    var enteringShareManually by mutableStateOf(false)
    var isGuest by mutableStateOf(true); private set
    var choosingShare by mutableStateOf(false)
    private var connectAfterChoosingShare = false
    var username by mutableStateOf(""); private set
    var password by mutableStateOf(""); private set
    var domain by mutableStateOf(""); private set
    private var suggestedName = ""
    private var connectionID = java.util.UUID.randomUUID().toString()
    private var discoveryJob: Job? = null
    private var operation: Job? = null
    /** Set once a connection is saved, so the sheet can close and open the new drive's list. */
    var connected by mutableStateOf<NetworkDrive?>(null); private set

    val authenticationReady get() = isGuest || username.isNotBlank()
    val connectionReady get() = !working && host.isNotBlank() && authenticationReady

    fun start() { discoveryJob = model.scope.launch { discover() } }
    fun searchAgain() { discoveryJob?.cancel(); searching = false; discoveryJob = model.scope.launch { discover() } }
    fun close() { discoveryJob?.cancel(); operation?.cancel(); password = "" }

    private fun resetServerSelection() {
        password = ""; share = ""; shares = emptyList(); error = ""
        enteringShareManually = false; choosingShare = false; connectAfterChoosingShare = false
        connectionID = java.util.UUID.randomUUID().toString()
    }
    fun enterHost(value: String) { if (host != value) resetServerSelection(); host = value }
    fun chooseGuest(value: Boolean) {
        if (isGuest == value) return
        isGuest = value
        password = ""; shares = emptyList(); error = ""; connectionID = java.util.UUID.randomUUID().toString()
    }
    /** A server that refuses guest access cannot be reached as a guest, so show the account fields at once. */
    private fun showFailure(message: String) {
        if (isGuest && (message == "Cannot open this share. Check its name and permissions." || message.startsWith("Guest access was refused."))) {
            chooseGuest(false)
            showError(L("This shared folder does not allow this guest connection. Choose Registered user and enter an account allowed to access it."))
        } else {
            // The node's reply is an English diagnostic, often long; the user needs only the outcome.
            showError(L("The connection failed. Check the server and sign-in details, then try again."))
        }
    }
    fun enterUsername(value: String) { username = value; shares = emptyList() }
    fun enterPassword(value: String) { password = value; shares = emptyList() }
    fun enterDomain(value: String) { domain = value; shares = emptyList() }
    fun choose(server: NetworkServer) {
        if (working) return
        if (host != server.host) resetServerSelection()
        host = server.host
        if (name.isEmpty() || name == suggestedName) name = server.name
        suggestedName = server.name
        error = ""
        if (authenticationReady) operation = model.scope.launch { findShares() }
    }
    fun chooseShare(value: String) {
        enteringShareManually = false
        share = value
        if (name.isEmpty() || name == suggestedName) { name = value; suggestedName = value }
        error = ""
    }
    fun enterShare(value: String) { share = value }
    fun chooseShareThenConnect(value: String) {
        chooseShare(value)
        if (connectAfterChoosingShare) { connectAfterChoosingShare = false; connect() }
    }
    fun cancelChoosingShare() { choosingShare = false; connectAfterChoosingShare = false }
    /** Stops the share search; the node is unchanged by it, so nothing needs undoing. */
    fun cancelSearch() { operation?.cancel() }
    fun findSharesNow() { operation = model.scope.launch { findShares() } }
    fun connect() { operation = model.scope.launch { connectNow() } }

    private suspend fun call(op: String, values: Map<String, String> = emptyMap()): JSONObject {
        val held = model.identity
        if (owner == null || held?.scope != owner) throw CancellationException("The active identity changed")
        val result = withContext(Dispatchers.IO) { model.client().household.call(op, values) }
        if (model.identity?.scope != owner) throw CancellationException("The active identity changed")
        return result
    }
    private suspend fun discover() {
        if (searching) return
        searching = true; discoveryError = ""
        try {
            val result = call("network.discover")
            if (!result.has("servers")) throw IllegalStateException(L("Network discovery is unavailable. You can still enter a server manually."))
            servers = result.rows("servers").mapNotNull { row -> row.optString("host").takeIf { it.isNotEmpty() }?.let { NetworkServer(it, row.optString("name")) } }
            partialDiscovery = result.optBoolean("partial")
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { discoveryError = L("Network discovery is unavailable. You can still enter a server manually.") }
        finally { searching = false }
    }
    private val credentials get() = if (isGuest) mapOf("host" to host, "auth_mode" to "guest")
        else mapOf("host" to host, "auth_mode" to "account", "username" to username, "password" to password, "domain" to domain)

    private suspend fun loadShares() {
        listingShares = true; shares = emptyList()
        try {
            val result = call("network.shares", credentials)
            val values = result.optJSONArray("shares") ?: throw IllegalStateException(L("Cannot list shared folders. You can still enter a share name manually."))
            shares = (0 until values.length()).mapNotNull { values.optString(it).takeIf { v -> v.isNotEmpty() } }.distinct().sortedWith(String.CASE_INSENSITIVE_ORDER)
            if (shares.isEmpty()) error = L("No shared folders found. Enter the share name manually.")
            else if (result.optBoolean("truncated")) error = L("Some shared folders are not shown. You can enter a share name manually.")
            else if (shares.size == 1 && share.isBlank()) chooseShare(shares[0])
        } finally { listingShares = false }
    }
    private fun showError(message: String) { error = message; showingError = true }
    private suspend fun findShares() {
        if (working) return
        working = true; listingShares = true; error = ""; shares = emptyList(); connectAfterChoosingShare = false
        try {
            loadShares()
            if (shares.isEmpty()) showError(error) else if (share.isBlank()) choosingShare = true
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { showFailure(e.message ?: L("The node refused this request.")) }
        finally { working = false; listingShares = false; operation = null }
    }
    private suspend fun connectNow() {
        if (working) return
        working = true; error = ""
        try {
            if (share.isBlank()) {
                // Reuse the visible results instead of silently searching again.
                if (shares.isEmpty()) loadShares()
                if (share.isBlank()) {
                    if (shares.size == 1) chooseShare(shares[0])
                    else {
                        if (shares.isEmpty()) showError(error) else { connectAfterChoosingShare = true; choosingShare = true }
                        return
                    }
                }
            }
            val values = credentials + mapOf("id" to connectionID, "share" to share, "name" to name.trim().ifEmpty { share })
            val result = call("network.add", values)
            val drive = NetworkDrive.of(result)
            check(drive.id.isNotEmpty()) { L("The node refused this request.") }
            withContext(Dispatchers.IO) { NetworkListingCache.updateDrive(model.context, drive, drive, owner!!) }
            if (model.identity?.scope != owner) throw CancellationException("The active identity changed")
            password = ""
            model.networkDriveConnected(drive)
            connected = drive
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { showFailure(e.message ?: L("The node refused this request.")) }
        finally { working = false; operation = null }
    }
}
