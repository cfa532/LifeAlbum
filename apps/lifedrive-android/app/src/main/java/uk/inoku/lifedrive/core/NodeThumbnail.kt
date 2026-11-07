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
    /** The node cannot make this one. Browsing keeps an icon and never downloads an original. */
    object Unavailable : NodeThumbnail
}

/** Reads a `video_poster` or `network.preview` reply; both carry `status`, `bytes` and `media_type`. */
fun parseNodeThumbnail(reply: JSONObject, contentID: String? = null): NodeThumbnail {
    when (reply.optString("status")) {
        "ready" -> {}
        // The node paces cover completion, so a pending re-ask after one second
        // renders each cover as it finishes instead of in clumps.
        "pending" -> return NodeThumbnail.Pending(reply.optInt("retry_after", 1).coerceIn(1, 300))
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
    private class Open(
        val send: suspend (List<DriveObject>) -> List<JSONObject>,
        val single: suspend (DriveObject) -> NodeThumbnail,
        val checksContentID: Boolean
    ) { val waiting = mutableListOf<Waiting>() }
    private const val MAXIMUM = 128
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val open = mutableMapOf<String, Open>()
    @Volatile private var legacy = false

    /** One ask, together and in this list's order, for covers of files not on screen yet: the
     * visible window first, then one screen further in the scroll direction. It travels as a
     * warm ask, so the node makes these behind the covers on screen and never drops them when
     * the window moves. Pending answers are ignored; tiles that scroll into view ask again. */
    suspend fun warm(client: DriveClient, items: List<DriveObject>) {
        if (items.isEmpty()) return
        try {
            client.household.call("network.previews", mapOf("id" to items.first().driveID, "items" to json(items), "warm" to "1"))
        } catch (_: Exception) {}
    }

    suspend fun request(client: DriveClient, item: DriveObject): NodeThumbnail {
        return request("${client.identity.scope}:${item.area}", item, !item.network,
            send = { list ->
                if (item.network) client.household.call("network.previews", mapOf("id" to item.driveID, "items" to json(list))).rows("thumbnails")
                else client.call("thumbnails", mapOf("items" to json(list))).rows("thumbnails")
            }, single = { single(client, it) })
    }

    suspend fun request(share: SharedMedia, item: DriveObject): NodeThumbnail =
        request("public:${share.id}", item, false,
            send = { share.call("previews", mapOf("items" to json(it))).rows("thumbnails") },
            single = { parseNodeThumbnail(share.call("preview", mapOf("path" to it.path, "version" to it.cid))) })

    private fun json(items: List<DriveObject>) = JSONArray(items.map { obj("path" to it.path, "content_id" to it.cid, "version" to it.cid) }).toString()

    private suspend fun request(group: String, item: DriveObject, checksContentID: Boolean,
                                send: suspend (List<DriveObject>) -> List<JSONObject>,
                                single: suspend (DriveObject) -> NodeThumbnail): NodeThumbnail {
        if (legacy) return single(item)
        val answer = CompletableDeferred<NodeThumbnail>()
        var batch: Open? = null
        synchronized(open) {
            val current = open.getOrPut(group) { Open(send, single, checksContentID).also { created -> scope.launch { delay(40); flush(group, created) } } }
            current.waiting += Waiting(item, answer)
            // A full batch goes now; a request after it starts the next one.
            if (current.waiting.size >= MAXIMUM) { open.remove(group); batch = current }
        }
        batch?.let { scope.launch { transmit(it) } }
        return answer.await()
    }

    private suspend fun flush(group: String, batch: Open) {
        synchronized(open) { if (open[group] === batch) open.remove(group) else return }
        transmit(batch)
    }

    private suspend fun transmit(batch: Open) {
        val waiting = synchronized(open) { batch.waiting.toList() }
        try {
            val rows = batch.send(waiting.map { it.item })
            waiting.forEachIndexed { index, entry ->
                val row = rows.getOrNull(index)
                try {
                    entry.answer.complete(if (row == null || row.optString("path") != entry.item.path) NodeThumbnail.Unavailable
                        else parseNodeThumbnail(row, if (batch.checksContentID) entry.item.cid else null))
                } catch (e: Exception) { entry.answer.completeExceptionally(e) }
            }
        } catch (e: CancellationException) { waiting.forEach { it.answer.cancel() }; throw e }
        catch (e: Exception) {
            if (e.message.orEmpty().contains("is not available in household mode")) {
                // A node without batching: ask for each file on its own.
                legacy = true
                waiting.forEach { entry -> scope.launch { try { entry.answer.complete(batch.single(entry.item)) } catch (e: Exception) { entry.answer.completeExceptionally(e) } } }
            } else waiting.forEach { it.answer.completeExceptionally(e) }
        }
    }

    private suspend fun single(client: DriveClient, item: DriveObject): NodeThumbnail =
        if (item.network) parseNodeThumbnail(NetworkMedia.call(client.household, "network.preview", item))
        // The operation is named for the videos it first served; it makes photo thumbnails too.
        else parseNodeThumbnail(client.call("video_poster", mapOf("path" to item.readPath, "content_id" to item.cid)), item.cid)
}
