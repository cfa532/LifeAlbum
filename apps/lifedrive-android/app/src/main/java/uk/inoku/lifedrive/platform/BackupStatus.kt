package uk.inoku.lifedrive.platform

import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject
import uk.inoku.lifedrive.core.L
import uk.inoku.lifedrive.core.Localization

/** Persist the message and arguments, so language changes also update saved progress. */
fun SharedPreferences.Editor.putBackupStatus(source: String, key: String, vararg args: Any?): SharedPreferences.Editor =
    putString("status-$source", JSONObject().put("key", key).put("args", JSONArray(args.toList())).toString())

fun backupStatus(prefs: SharedPreferences, source: String): String {
    val saved = prefs.getString("status-$source", null) ?: return L("Sync is off.")
    val message = runCatching { JSONObject(saved) }.getOrNull()
    if (message != null && message.has("key")) {
        val args = message.optJSONArray("args") ?: JSONArray()
        return L(message.getString("key"), *Array(args.length()) { args.opt(it).takeUnless { value -> value == JSONObject.NULL } })
    }
    return Localization.savedText(saved)
}
