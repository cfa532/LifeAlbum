package uk.inoku.lifedrive.core

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

class ContentResetException : java.io.IOException(L("The drive was reset. Refreshing its contents; local files are safe."))

/** This fence is shared by the UI, document provider and background workers. */
object ContentReset {
    private fun prefs(context: Context) = context.getSharedPreferences("content-generations", Context.MODE_PRIVATE)
    @Synchronized fun generation(context: Context, credential: Credential) = prefs(context).getLong(credential.scope, 0)
    var changed: ((Credential, String) -> Unit)? = null // Called only on Main.
    suspend fun accept(context: Context, credential: Credential, sent: Long, reply: JSONObject) {
        // Replies that carry no generation (refusals before the device is
        // identified, such as a revoked device) are not fenced; their own
        // error is what the caller must see.
        if (credential.user.isEmpty() || !reply.has("content_generation")) return
        val received = reply.optString("content_generation").toLongOrNull()?.takeIf { it >= 0 }
            ?: error(L("Invalid drive generation"))
        var mode: String? = null
        synchronized(this) {
            val current = generation(context, credential)
            if (received > current) {
                mode = reply.optString("content_reset_mode", "rebuild")
                // Clear only derived metadata. Upload queues, grants, downloaded
                // bytes and backup consent live elsewhere and remain intact.
                check(context.getSharedPreferences("metadata-${credential.scope}", Context.MODE_PRIVATE).edit().remove("snapshot").commit())
                val sync = context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)
                val edit = sync.edit().putBoolean("reset-paused", mode == "empty")
                sync.all.keys.filter { it.startsWith("receipt-") || it.startsWith("completed-") || it.startsWith("latest-") }.forEach { edit.remove(it) }
                check(edit.commit())
                check(prefs(context).edit().putLong(credential.scope, received).putString("${credential.scope}.mode", mode).commit())
            }
        }
        mode?.let { value -> withContext(Dispatchers.Main.immediate) { changed?.invoke(credential, value) } }
        if (mode != null || sent != generation(context, credential) || received != sent) throw ContentResetException()
    }
}
