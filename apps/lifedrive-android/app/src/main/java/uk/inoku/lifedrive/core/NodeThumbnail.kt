package uk.inoku.lifedrive.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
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

/** Ask the node for a file's thumbnail, wherever the file lives. */
suspend fun DriveClient.nodeThumbnail(item: DriveObject): NodeThumbnail =
    if (item.network) parseNodeThumbnail(NetworkMedia.call(household, "network.preview", item))
    // The operation is named for the videos it first served; it makes photo thumbnails too.
    else parseNodeThumbnail(call("video_poster", mapOf("path" to item.readPath, "content_id" to item.cid)), item.cid)
