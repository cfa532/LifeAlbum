package uk.inoku.lifedrive.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject
import java.util.Base64

/**
 * The node's thumbnail answer, one shape for personal (IPFS) files and shared
 * drives, photos and videos alike. The node makes it once, on first view, from
 * bounded ranges of the original, and keeps it; the phone never downloads a
 * whole file for a cover while the node can make one.
 */
sealed interface NodeThumbnail {
    class Ready(val bytes: ByteArray) : NodeThumbnail
    /** The node is making it. Ask again after [retryAfter] seconds. */
    class Pending(val retryAfter: Int) : NodeThumbnail
    /** The node cannot make this one (format, no FFmpeg, backing off): use the phone's own decoder. */
    object Unavailable : NodeThumbnail
}

/** Reads a `video_poster` or `network.preview` reply; both carry `status`, `bytes` and `media_type`. */
fun parseNodeThumbnail(reply: JSONObject, contentID: String? = null): NodeThumbnail {
    when (reply.optString("status")) {
        "ready" -> {}
        "pending" -> return NodeThumbnail.Pending(reply.optInt("retry_after", 3).coerceIn(3, 300))
        else -> return NodeThumbnail.Unavailable
    }
    check(contentID == null || reply.optString("content_id") == contentID) { L("This file’s contents have changed.") }
    val bytes = Base64.getDecoder().decode(reply.getString("bytes"))
    check(bytes.size in 1..(128 * 1024)) { L("The node returned an invalid thumbnail.") }
    return NodeThumbnail.Ready(bytes)
}

fun decodeNodeThumbnail(bytes: ByteArray): Bitmap? = decodeSampled(COVER_MAX_EDGE) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, it) }

/**
 * Ask the node for a file's thumbnail, wherever the file lives. Every request from the phone
 * passes through the node's interpreter one at a time, so covers asked for within a few
 * milliseconds travel together as one request, for one drive or share, and come back in order.
 */
suspend fun DriveClient.nodeThumbnail(item: DriveObject): NodeThumbnail = ThumbnailBatcher.request(this, item)

object ThumbnailBatcher {
    private class Waiting(val item: DriveObject, val answer: CompletableDeferred<NodeThumbnail>)
    private class Open(val client: DriveClient) { val waiting = mutableListOf<Waiting>() }
    private const val MAXIMUM = 8
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val open = mutableMapOf<String, Open>()
    @Volatile private var legacy = false

    suspend fun request(client: DriveClient, item: DriveObject): NodeThumbnail {
        if (legacy) return single(client, item)
        val answer = CompletableDeferred<NodeThumbnail>()
        val group = "${client.identity.scope}:${item.area}"
        var batch: Open? = null
        synchronized(open) {
            val current = open.getOrPut(group) { Open(client).also { created -> scope.launch { delay(40); send(group, created) } } }
            current.waiting += Waiting(item, answer)
            // A full batch goes now; a request after it starts the next one.
            if (current.waiting.size >= MAXIMUM) { open.remove(group); batch = current }
        }
        batch?.let { scope.launch { transmit(it) } }
        return answer.await()
    }

    private suspend fun send(group: String, batch: Open) {
        synchronized(open) { if (open[group] === batch) open.remove(group) else return }
        transmit(batch)
    }

    private suspend fun transmit(batch: Open) {
        val waiting = synchronized(open) { batch.waiting.toList() }
        val client = batch.client
        try {
            val first = waiting.first().item
            val items = JSONArray(waiting.map { obj("path" to it.item.path, "content_id" to it.item.cid, "version" to it.item.cid) }).toString()
            val rows = if (first.network) client.household.call("network.previews", mapOf("id" to first.driveID, "items" to items)).rows("thumbnails")
                else client.call("thumbnails", mapOf("items" to items)).rows("thumbnails")
            waiting.forEachIndexed { index, entry ->
                val row = rows.getOrNull(index)
                try {
                    entry.answer.complete(if (row == null || row.optString("path") != entry.item.path) NodeThumbnail.Unavailable
                        else parseNodeThumbnail(row, if (entry.item.network) null else entry.item.cid))
                } catch (e: Exception) { entry.answer.completeExceptionally(e) }
            }
        } catch (e: CancellationException) { waiting.forEach { it.answer.cancel() }; throw e }
        catch (e: Exception) {
            if (e.message.orEmpty().contains("is not available in household mode")) {
                // A node without batching: ask for each file on its own.
                legacy = true
                waiting.forEach { entry -> scope.launch { try { entry.answer.complete(single(client, entry.item)) } catch (e: Exception) { entry.answer.completeExceptionally(e) } } }
            } else waiting.forEach { it.answer.completeExceptionally(e) }
        }
    }

    private suspend fun single(client: DriveClient, item: DriveObject): NodeThumbnail =
        if (item.network) parseNodeThumbnail(NetworkMedia.call(client.household, "network.preview", item))
        // The operation is named for the videos it first served; it makes photo thumbnails too.
        else parseNodeThumbnail(client.call("video_poster", mapOf("path" to item.readPath, "content_id" to item.cid)), item.cid)
}
