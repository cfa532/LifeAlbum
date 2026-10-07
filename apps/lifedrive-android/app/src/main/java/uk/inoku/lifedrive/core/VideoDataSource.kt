package uk.inoku.lifedrive.core

import android.content.Context
import android.media.MediaDataSource
import kotlinx.coroutines.*
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile

/**
 * Keep aligned ranges across audio/video seeks, and fetch the next range while decoding.
 *
 * Every range fetched is also written to disk, as iOS's VideoStream does, so a
 * video opened again plays what was already seen without waiting on the node,
 * and fetches only what it has not. A video downloaded whole is played from
 * that copy and never touches the node.
 */
class VideoDataSource(
    context: Context,
    identity: Credential,
    private val item: DriveObject,
    complete: File?,
    private val waiting: (Boolean) -> Unit,
) : MediaDataSource() {
    private val read = DriveClient(context, identity, item.area).ranges(item)
    private val local = complete?.takeIf { it.isFile && it.length() == item.size }?.let { RandomAccessFile(it, "r") }
    private val pieces = VideoPieces.directory(context, identity, item)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()
    private val cached = LinkedHashMap<Long, ByteArray>(8, 0.75f, true)
    private val pending = mutableMapOf<Long, Deferred<ByteArray>>()
    @Volatile private var closed = false
    // A shared drive reads as much per trip as the node allows, up to 2 MiB so playback still starts quickly.
    private val chunk = if (item.network) minOf(NetworkMedia.maxRead.toLong(), 2L * 1024 * 1024) else 1024 * 1024L

    private fun request(start: Long): Deferred<ByteArray> = synchronized(lock) {
        check(!closed) { L("Playback closed") }
        cached[start]?.let { return@synchronized CompletableDeferred(it) }
        pending[start]?.let { return@synchronized it }
        // Lazy start keeps completion from racing insertion into pending.
        scope.async(start = CoroutineStart.LAZY) {
            try {
                val bytes = fetch(start)
                synchronized(lock) {
                    if (!closed) {
                        cached[start] = bytes
                        while (cached.size > 8) cached.remove(cached.keys.first())
                    }
                }
                bytes
            } finally { synchronized(lock) { pending.remove(start) } }
        }.also { pending[start] = it; it.start() }
    }

    private suspend fun fetch(start: Long): ByteArray = MediaReadPriority.read {
        val count = minOf(chunk, item.size - start).toInt()
        VideoPieces.read(pieces, start, count)?.let { return@read it }
        val bytes = withTimeout(30_000) {
            repeat(8) { attempt ->
                currentCoroutineContext().ensureActive()
                try {
                    return@withTimeout read(start, count)
                } catch (e: IOException) {
                    if (attempt == 7) throw e
                    delay(minOf(1000L shl attempt, 4000L))
                }
            }
            error(L("Unreachable"))
        }
        VideoPieces.write(pieces, start, bytes)
        bytes
    }

    @Synchronized override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (closed || position >= item.size) return -1
        local?.let { file ->
            file.seek(position)
            return file.read(buffer, offset, minOf(size.toLong(), item.size - position).toInt())
        }
        try {
            // No identity check here: this runs for every small demuxer read, and a
            // Keystore decrypt per read starved the decoder. The range reader checks
            // the active identity when opening the content reader.
            check(position >= 0)
            val start = position / chunk * chunk
            val requested = request(start)
            if (!requested.isCompleted) waiting(true)
            val bytes = try { runBlocking { requested.await() } } finally { waiting(false) }
            val within = (position - start).toInt()
            val count = minOf(size, bytes.size - within)
            check(count > 0) { L("Incomplete video range") }
            bytes.copyInto(buffer, offset, within, within + count)
            // At most one speculative range, even after a distant seek.
            val next = start + chunk
            if (!closed && next < item.size && synchronized(lock) { pending.isEmpty() }) request(next)
            return count
        } catch (e: Exception) {
            if (closed) return -1
            throw IOException(L("Video data could not be loaded"), e)
        }
    }

    override fun getSize() = item.size
    override fun close() {
        closed = true
        scope.cancel()
        runCatching { local?.close() }
        synchronized(lock) { cached.clear() }
    }
}

/**
 * Streamed video ranges kept on disk, one file per megabyte, named by offset.
 * Content-addressed by the file's CID, so a piece is never stale. Least
 * recently used pieces go first once the store passes its budget, the same
 * 512 MB iOS allows its file cache.
 */
object VideoPieces {
    private const val budget = 512L * 1024 * 1024

    fun directory(context: Context, identity: Credential, item: DriveObject): File? =
        // Shared-drive ranges are kept by the network cache, once.
        if (item.cid.isEmpty() || item.network) null
        else File(root(context, identity), hex(sha("${item.area}:${item.readPath}:${item.cid}".toByteArray())))

    private fun root(context: Context, identity: Credential) = File(context.cacheDir, "video-${identity.scope}")

    fun read(directory: File?, start: Long, count: Int): ByteArray? {
        val piece = File(directory ?: return null, start.toString())
        if (piece.length() != count.toLong()) return null
        return runCatching { piece.readBytes().also { piece.setLastModified(System.currentTimeMillis()) } }.getOrNull()?.takeIf { it.size == count }
    }

    fun write(directory: File?, start: Long, bytes: ByteArray) {
        directory ?: return
        runCatching {
            directory.mkdirs()
            val temporary = File.createTempFile(".piece-", null, directory)
            try {
                temporary.writeBytes(bytes)
                check(temporary.renameTo(File(directory, start.toString())))
            } finally { temporary.delete() }
            prune(directory.parentFile!!)
        }
    }

    private fun prune(root: File) {
        val pieces = root.listFiles().orEmpty().flatMap { it.listFiles().orEmpty().filter { piece -> !piece.name.startsWith('.') } }.sortedBy { it.lastModified() }
        var bytes = pieces.sumOf { it.length() }
        for (old in pieces) {
            if (bytes <= budget) break
            val length = old.length()
            if (old.delete()) bytes -= length
        }
    }
}
