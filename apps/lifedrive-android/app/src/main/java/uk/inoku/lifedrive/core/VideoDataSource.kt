package uk.inoku.lifedrive.core

import android.content.Context
import android.media.MediaDataSource
import kotlinx.coroutines.*
import java.io.IOException

/** Keep aligned ranges across audio/video seeks, and fetch the next range while decoding. */
class VideoDataSource(
    private val context: Context,
    private val identity: Credential,
    private val item: DriveObject,
    private val waiting: (Boolean) -> Unit,
) : MediaDataSource() {
    private val client = DriveClient(context, identity, item.area)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()
    private val cached = LinkedHashMap<Long, ByteArray>(8, 0.75f, true)
    private val pending = mutableMapOf<Long, Deferred<ByteArray>>()
    @Volatile private var closed = false
    private val chunk = 1024 * 1024L

    private fun request(start: Long): Deferred<ByteArray> = synchronized(lock) {
        check(!closed) { "Playback closed" }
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

    private suspend fun fetch(start: Long): ByteArray = withTimeout(30_000) {
        repeat(8) { attempt ->
            currentCoroutineContext().ensureActive()
            try {
                return@withTimeout client.range(item, start, minOf(chunk, item.size - start).toInt())
            } catch (e: IOException) {
                if (attempt == 7) throw e
                delay(minOf(1000L shl attempt, 4000L))
            }
        }
        error("Unreachable")
    }

    @Synchronized override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (closed || position >= item.size) return -1
        try {
            // No identity check here: this runs for every small demuxer read, and a
            // Keystore decrypt per read starved the decoder. fetch() goes through
            // DriveClient.range, which checks the active identity per chunk.
            check(position >= 0)
            val start = position / chunk * chunk
            val requested = request(start)
            if (!requested.isCompleted) waiting(true)
            val bytes = try { runBlocking { requested.await() } } finally { waiting(false) }
            val within = (position - start).toInt()
            val count = minOf(size, bytes.size - within)
            check(count > 0) { "Incomplete video range" }
            bytes.copyInto(buffer, offset, within, within + count)
            // At most one speculative range, even after a distant seek.
            val next = start + chunk
            if (!closed && next < item.size && synchronized(lock) { pending.isEmpty() }) request(next)
            return count
        } catch (e: Exception) {
            if (closed) return -1
            throw IOException("Video data could not be loaded", e)
        }
    }

    override fun getSize() = item.size
    override fun close() {
        closed = true
        scope.cancel()
        synchronized(lock) { cached.clear() }
    }
}
