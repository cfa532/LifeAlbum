package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.os.*
import android.os.storage.StorageManager
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import android.system.ErrnoException
import android.system.OsConstants
import kotlinx.coroutines.*
import org.json.JSONObject
import uk.inoku.lifedrive.core.*
import java.io.File
import java.io.FileNotFoundException
import java.io.RandomAccessFile

/** Scoped document IDs cannot silently start using a replacement account. */
class DriveDocumentsProvider : DocumentsProvider() {
    private val rootColumns = arrayOf(Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID, Root.COLUMN_TITLE, Root.COLUMN_FLAGS, Root.COLUMN_MIME_TYPES, Root.COLUMN_ICON)
    private val documentColumns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS, Document.COLUMN_SIZE)
    private val io = HandlerThread(L("LifeDrive documents")).apply { start() }
    override fun onCreate() = true
    private fun credential(): Credential {
        val held = IdentityStore(context!!).load() ?: throw FileNotFoundException(L("LifeDrive is not connected"))
        if (!context!!.getSharedPreferences("sync-${held.scope}", Context.MODE_PRIVATE).getBoolean("provider", false)) throw FileNotFoundException(L("LifeDrive Files integration is disabled"))
        return held
    }
    private fun identifier(scope: String, path: String) = b64(obj("scope" to scope, "path" to path).toString().toByteArray())
    private fun decode(id: String): Pair<Credential, String> {
        val held = credential(); val parsed = JSONObject(un64(id).toString(Charsets.UTF_8))
        if (parsed.getString("scope") != held.scope) throw FileNotFoundException(L("This document belongs to another identity"))
        return held to parsed.getString("path")
    }
    private fun <T> network(block: suspend () -> T): T = try { runBlocking(Dispatchers.IO) { block() } }
        catch (e: Exception) { throw FileNotFoundException(e.message ?: L("LifeDrive node unavailable")).apply { initCause(e) } }
    override fun queryRoots(projection: Array<out String>?): Cursor {
        val cursor = MatrixCursor(projection ?: rootColumns)
        val held = runCatching { credential() }.getOrNull() ?: return cursor
        cursor.newRow().add(Root.COLUMN_ROOT_ID, held.scope).add(Root.COLUMN_DOCUMENT_ID, identifier(held.scope, "/"))
            .add(Root.COLUMN_TITLE, L("LifeDrive")).add(Root.COLUMN_FLAGS, Root.FLAG_SUPPORTS_CREATE or Root.FLAG_SUPPORTS_IS_CHILD)
            .add(Root.COLUMN_MIME_TYPES, "*/*").add(Root.COLUMN_ICON, uk.inoku.lifedrive.R.drawable.ic_lifedrive)
        return cursor
    }
    private fun row(cursor: MatrixCursor, held: Credential, item: DriveObject) {
        cursor.newRow().add(Document.COLUMN_DOCUMENT_ID, identifier(held.scope, item.path))
            .add(Document.COLUMN_DISPLAY_NAME, item.name).add(Document.COLUMN_MIME_TYPE, if (item.folder) Document.MIME_TYPE_DIR else item.mime)
            .add(Document.COLUMN_SIZE, if (item.folder) null else item.size)
            .add(Document.COLUMN_FLAGS, if (item.folder) Document.FLAG_DIR_SUPPORTS_CREATE else Document.FLAG_SUPPORTS_WRITE)
    }
    private fun root() = DriveObject(obj("path" to "/", "display_name" to L("LifeDrive"), "kind" to "folder", "parent_path" to "root"))
    private fun info(held: Credential, path: String): DriveObject = if (path == "/") root() else network {
        DriveClient(context!!, held).list().firstOrNull { it.path == path } ?: error(L("This file no longer exists"))
    }
    override fun queryDocument(documentId: String, projection: Array<out String>?): Cursor {
        val (held, path) = decode(documentId)
        return MatrixCursor(projection ?: documentColumns).also { row(it, held, info(held, path)) }
    }
    override fun queryChildDocuments(parentDocumentId: String, projection: Array<out String>?, sortOrder: String?): Cursor {
        val (held, path) = decode(parentDocumentId)
        val objects = network { DriveClient(context!!, held).list() }
        decode(parentDocumentId)
        return MatrixCursor(projection ?: documentColumns).also { cursor -> objects.filter { it.parent == path }.sortedWith(compareBy<DriveObject> { !it.folder }.thenBy { it.name.lowercase() }).forEach { row(cursor, held, it) } }
    }
    override fun isChildDocument(parentDocumentId: String, documentId: String): Boolean {
        val (_, parent) = decode(parentDocumentId); val (_, child) = decode(documentId)
        return child != parent && child.startsWith(parent.trimEnd('/') + "/")
    }
    override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
        val (held, parent) = decode(parentDocumentId); validName(displayName)
        val client = DriveClient(context!!, held)
        val item = network {
            if (mimeType == Document.MIME_TYPE_DIR) DriveObject(client.call("folder_create", mapOf("parent_path" to parent, "name" to displayName)).getJSONObject("object"))
            else {
                val temp = File.createTempFile("provider-empty-", ".tmp", context!!.cacheDir)
                try { client.upload(temp, parent, displayName) } finally { temp.delete() }
            }
        }
        return identifier(held.scope, item.path)
    }
    override fun openDocument(documentId: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor {
        val (held, path) = decode(documentId); val item = info(held, path)
        if (item.folder) throw FileNotFoundException(L("Cannot open a folder"))
        val client = DriveClient(context!!, held)
        val writable = mode.contains('w')
        if (writable && item.cid.isEmpty()) throw FileNotFoundException(L("This file has no confirmed content version yet"))
        val directory = if (writable) File(context!!.filesDir, "provider-pending/${b64(randomBytes(12))}").apply { mkdirs() } else null
        val local = directory?.let { File(File(it, "payload").apply { mkdirs() }, validName(item.name)) }
        var expected = item.cid
        var dirty = writable && (mode == "w" || mode.contains('t'))
        var closed = false
        var cachedStart = -1L; var cached = ByteArray(0)
        if (local != null) {
            if (mode.contains('r') && !mode.contains('t')) network { client.download(item, local) } else local.writeBytes(ByteArray(0))
            File(directory, ".metadata.json").writeText(obj("scope" to held.scope, "path" to path, "name" to item.name, "expected" to expected).toString())
        }
        val random = local?.let { RandomAccessFile(it, "rw") }
        fun validate() {
            if (closed || signal?.isCanceled == true || runCatching { decode(documentId) }.isFailure) throw ErrnoException(L("LifeDrive access ended"), OsConstants.EACCES)
        }
        fun commit() {
            if (!dirty || local == null) return
            validate(); random?.fd?.sync()
            val result = network { client.upload(local, item.parent, item.name, replacing = expected) }
            expected = result.cid; dirty = false
            File(directory, ".metadata.json").writeText(obj("scope" to held.scope, "path" to path, "name" to item.name, "expected" to expected).toString())
        }
        val callback = object : ProxyFileDescriptorCallback() {
            override fun onGetSize(): Long { validate(); return random?.length() ?: item.size }
            override fun onRead(offset: Long, size: Int, data: ByteArray): Int {
                validate()
                if (random != null) { random.seek(offset); return random.read(data, 0, size).coerceAtLeast(0) }
                if (offset >= item.size) return 0
                try {
                    if (offset < cachedStart || offset >= cachedStart + cached.size) {
                        val current = info(held, path); check(current.cid == item.cid && current.size == item.size) { L("File changed during read") }
                        cachedStart = offset; cached = network { client.range(item, offset, minOf(1024 * 1024L, item.size - offset).toInt()) }
                    }
                    val start = (offset - cachedStart).toInt(); val count = minOf(size, cached.size - start)
                    cached.copyInto(data, 0, start, start + count); return count
                } catch (_: Exception) { throw ErrnoException(L("LifeDrive read failed"), OsConstants.EIO) }
            }
            override fun onWrite(offset: Long, size: Int, data: ByteArray): Int {
                validate(); if (random == null) throw ErrnoException(L("Read only"), OsConstants.EBADF)
                random.seek(offset); random.write(data, 0, size); dirty = true; return size
            }
            override fun onFsync() { try { commit() } catch (_: Exception) { throw ErrnoException(L("LifeDrive could not save"), OsConstants.EIO) } }
            override fun onRelease() {
                try { if (dirty) commit(); random?.close(); directory?.deleteRecursively() }
                catch (e: Exception) { context!!.getSharedPreferences("sync-${held.scope}", Context.MODE_PRIVATE).edit().putString("provider-error", L("{0}: {1}. Your edited copy is retained on this phone. Tap Retry Files saves in Settings.", item.name, e.message)).commit() }
                finally { closed = true; random?.close(); cached = ByteArray(0) }
            }
        }
        return context!!.getSystemService(StorageManager::class.java).openProxyFileDescriptor(ParcelFileDescriptor.parseMode(mode), callback, Handler(io.looper))
    }
}

suspend fun retryProviderSaves(context: Context, credential: Credential) = withContext(Dispatchers.IO) {
    val root = File(context.filesDir, "provider-pending")
    for (directory in root.listFiles().orEmpty()) {
        val metadata = File(directory, ".metadata.json"); if (!metadata.exists()) continue
        val record = JSONObject(metadata.readText()); if (record.optString("scope") != credential.scope) continue
        check(IdentityStore(context).load()?.scope == credential.scope) { L("Identity changed") }
        val file = File(File(directory, "payload"), validName(record.getString("name")))
        DriveClient(context, credential).upload(file, parentOf(record.getString("path")), file.name, replacing = record.getString("expected"))
        directory.deleteRecursively()
    }
    context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE).edit().remove("provider-error").commit()
}
