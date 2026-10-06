package uk.inoku.lifedrive.core

import android.content.Context
import android.util.LruCache
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.currentCoroutineContext
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64

/** A bounded, plain-text opening for document cards, matching the iOS preview. */
object TextPeek {
    @Volatile private var generation = 0L
    @Synchronized fun clear(context: Context): Boolean {
        generation++
        memory.evictAll()
        return File(context.filesDir, "text-peeks").let { !it.exists() || it.deleteRecursively() }
    }

    private val memory = LruCache<String, String>(256)
    private val extensions = setOf("txt", "md", "markdown", "csv", "tsv", "log", "json", "xml", "yml", "yaml", "ini", "conf", "swift", "kt", "go", "py", "js", "ts")
    fun reads(item: DriveObject) = !item.folder && (item.mime.startsWith("text/") || item.mime == "application/json" || item.name.substringAfterLast('.', "").lowercase() in extensions)
    private fun directory(context: Context, scope: String) = File(context.filesDir, "text-peeks/$scope")

    // Run on Dispatchers.IO. A large document costs at most its first 2 KiB.
    suspend fun snippet(context: Context, identity: Credential, item: DriveObject): String? {
        val expectedGeneration = generation
        if (!reads(item) || item.size <= 0) return null
        val key = "${identity.scope}:${hex(sha("text-v1:${item.area}:${item.readPath}:${item.cid}".toByteArray()))}"
        val target = File(directory(context, identity.scope), key.substringAfter(':'))
        synchronized(this) { if (item.cid.isNotEmpty()) {
            memory.get(key)?.let { return it }
            runCatching { if (target.isFile && target.length() <= 2048) target.readText() else null }.getOrNull()?.let {
                memory.put(key, it); target.setLastModified(System.currentTimeMillis()); return it
            }
        } }
        val bytes = if (item.network) DriveClient(context, identity, item.area).range(item, 0, minOf(item.size, 2048L).toInt())
        else Base64.getDecoder().decode(DriveClient(context, identity, item.area).call("file_read", mapOf("path" to item.readPath, "start" to "0", "count" to minOf(item.size, 2048).toString())).getString("bytes"))
        check(bytes.size <= 2048) { L("Text preview exceeded its size limit") }
        val text = opening(bytes) ?: return null
        currentCoroutineContext().ensureActive()
        check(IdentityStore(context).load()?.scope == identity.scope) { L("The active identity changed") }
        synchronized(this) { if (item.cid.isNotEmpty()) {
            if (generation != expectedGeneration) return null
            memory.put(key, text)
            runCatching {
                target.parentFile!!.mkdirs()
                val temporary = File.createTempFile(".peek-", ".tmp", target.parentFile)
                try { temporary.writeText(text); check(temporary.renameTo(target)) } finally { temporary.delete() }
                // Each entry is at most 2 KiB; keep at most 1,024 on disk.
                target.parentFile!!.listFiles().orEmpty().filter { !it.name.startsWith('.') }
                    .sortedByDescending { it.lastModified() }.drop(1024).forEach { it.delete() }
            }
        } }
        return text
    }

    private fun opening(bytes: ByteArray): String? {
        // A range may end partway through a UTF-8 character. Trim only that tail;
        // malformed/binary content keeps the ordinary document icon.
        for (trim in 0..minOf(3, bytes.size)) {
            val text = runCatching {
                Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes, 0, bytes.size - trim)).toString()
            }.getOrNull() ?: continue
            if (text.any { it.isISOControl() && it !in "\n\r\t" }) return null
            return text.removePrefix("\uFEFF").replace("\r\n", "\n").replace('\r', '\n')
                .lineSequence().take(6).joinToString("\n").trim().takeIf { it.isNotEmpty() }
        }
        return null
    }

    fun forget(context: Context, scope: String) {
        memory.snapshot().keys.filter { it.startsWith("$scope:") }.forEach(memory::remove)
        directory(context, scope).deleteRecursively()
    }
}
