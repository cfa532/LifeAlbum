package uk.inoku.lifedrive.platform

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import uk.inoku.lifedrive.core.*
import java.io.Closeable
import java.io.File
import java.util.UUID

internal data class SourceFile(
    val uri: Uri, val name: String, val date: Long, val relativeParent: String,
    val size: Long, val modified: Long, val revision: String = "",
    val marker: String = "", val volume: String = "", val allowLegacyReceipt: Boolean = false
)

/** The worker's source lock serializes refresh and acknowledgment. SQLite commits
 * the change cursor and pending work together before any upload can start. */
internal class PhotoChangeIndex(private val context: Context, scope: String, generation: Long) : Closeable {
    private val db = SQLiteDatabase.openOrCreateDatabase(
        File(context.noBackupFilesDir, "photo-index-${hex(sha("$scope:$generation".toByteArray()))}.db"), null)

    init {
        db.execSQL("CREATE TABLE IF NOT EXISTS volumes (volume TEXT PRIMARY KEY, version TEXT NOT NULL, generation INTEGER NOT NULL, access TEXT NOT NULL)")
        db.execSQL("CREATE TABLE IF NOT EXISTS media (uri TEXT PRIMARY KEY, volume TEXT NOT NULL, payload TEXT NOT NULL, marker TEXT)")
        db.execSQL("CREATE INDEX IF NOT EXISTS media_volume ON media(volume)")
        db.execSQL("CREATE INDEX IF NOT EXISTS media_pending ON media(volume) WHERE marker IS NOT NULL")
    }

    private fun granted(permission: String) = ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED
    private fun access() = listOf(
        granted(Manifest.permission.READ_EXTERNAL_STORAGE),
        Build.VERSION.SDK_INT >= 33 && granted(Manifest.permission.READ_MEDIA_IMAGES),
        Build.VERSION.SDK_INT >= 33 && granted(Manifest.permission.READ_MEDIA_VIDEO),
        Build.VERSION.SDK_INT >= 34 && granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED),
        granted(Manifest.permission.ACCESS_MEDIA_LOCATION)
    ).joinToString(":")

    suspend fun refresh(): List<SourceFile> {
        val access = access()
        val selected = Build.VERSION.SDK_INT >= 34 && granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        val images = if (Build.VERSION.SDK_INT >= 33) granted(Manifest.permission.READ_MEDIA_IMAGES) else granted(Manifest.permission.READ_EXTERNAL_STORAGE)
        val videos = if (Build.VERSION.SDK_INT >= 33) granted(Manifest.permission.READ_MEDIA_VIDEO) else granted(Manifest.permission.READ_EXTERNAL_STORAGE)
        check(images || videos || selected) { L("Photo access was removed. Enable photo sync again after allowing access.") }
        val mounted = MediaStore.getExternalVolumeNames(context)
        for (volume in mounted) {
            currentCoroutineContext().ensureActive()
            // Selection grants can change without changing a media generation.
            // Android 10 has no generation API; both need metadata reconciliation.
            val incremental = Build.VERSION.SDK_INT >= 30 && (!selected || (images && videos))
            val version = if (Build.VERSION.SDK_INT >= 30) MediaStore.getVersion(context, volume) else MediaStore.getVersion(context)
            check(!version.isNullOrEmpty()) { "Photo storage is unavailable" }
            val generation = if (incremental) MediaStore.getGeneration(context, volume) else -1L
            var previousVersion: String? = null; var previousGeneration = -1L; var previousAccess: String? = null
            db.rawQuery("SELECT version, generation, access FROM volumes WHERE volume = ?", arrayOf(volume)).use {
                if (it.moveToFirst()) { previousVersion = it.getString(0); previousGeneration = it.getLong(1); previousAccess = it.getString(2) }
            }
            val baseline = previousVersion != version || previousAccess != access || previousGeneration < 0 || generation < previousGeneration
            if (incremental && !baseline && generation == previousGeneration) continue
            val old = mutableMapOf<String, String>()
            if (!incremental) db.rawQuery("SELECT uri, payload FROM media WHERE volume = ?", arrayOf(volume)).use {
                while (it.moveToNext()) old[it.getString(0)] = it.getString(1)
            }
            val seen = mutableSetOf<String>()
            db.beginTransaction()
            try {
                if (baseline && incremental) db.delete("media", "volume = ?", arrayOf(volume))
                for (isImage in listOf(true, false)) {
                    if (!(if (isImage) images else videos) && !selected) continue
                    val collection = if (isImage) MediaStore.Images.Media.getContentUri(volume) else MediaStore.Video.Media.getContentUri(volume)
                    // Keep the original aggregate URI identity so existing upload
                    // receipts and deterministic destination names still match.
                    val aggregate = if (isImage) MediaStore.Images.Media.EXTERNAL_CONTENT_URI else MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    val columns = mutableListOf("_id", "_display_name", "datetaken", "date_modified", "_size")
                    if (Build.VERSION.SDK_INT >= 30) columns += MediaStore.MediaColumns.GENERATION_MODIFIED
                    val selection = mutableListOf("is_pending = 0")
                    if (Build.VERSION.SDK_INT >= 30) selection += "is_trashed = 0"
                    val args = if (incremental && !baseline) {
                        selection += "generation_modified > ? AND generation_modified <= ?"
                        arrayOf(previousGeneration.toString(), generation.toString())
                    } else null
                    context.contentResolver.query(collection, columns.toTypedArray(), selection.joinToString(" AND "), args, null)?.use { rows ->
                        while (rows.moveToNext()) {
                            currentCoroutineContext().ensureActive()
                            val uri = ContentUris.withAppendedId(aggregate, rows.getLong(0)).toString()
                            seen += uri
                            val modified = rows.getLong(3) * 1000
                            val payload = JSONObject().put("name", validName(rows.getString(1)))
                                .put("date", rows.getLong(2).takeIf { it > 0 } ?: modified)
                                .put("size", rows.getLong(4)).put("modified", modified)
                                .put("revision", if (Build.VERSION.SDK_INT >= 30) "$version:${rows.getLong(5)}:$access" else "$version:$access")
                            val previous = old[uri]?.let(::JSONObject)
                            // A fallback scan only enqueues changed metadata. It
                            // does not rewrite the index or receipts for each photo.
                            if (previous != null && previous.optString("revision") == payload.getString("revision") &&
                                previous.getString("name") == payload.getString("name") && previous.getLong("date") == payload.getLong("date") &&
                                previous.getLong("size") == payload.getLong("size") && previous.getLong("modified") == modified) continue
                            payload.put("legacy", previousVersion == null)
                            db.insertWithOnConflict("media", null, ContentValues().apply {
                                put("uri", uri); put("volume", volume); put("payload", payload.toString()); put("marker", UUID.randomUUID().toString())
                            }, SQLiteDatabase.CONFLICT_REPLACE).also { check(it != -1L) { "Could not save photo changes" } }
                        }
                    } ?: error(L("Photo access is unavailable. Enable Photos access in Android Settings."))
                }
                if (!incremental) for (removed in old.keys - seen) db.delete("media", "uri = ?", arrayOf(removed))
                currentCoroutineContext().ensureActive()
                check(access() == access) { "Photo access changed during discovery" }
                val finalVersion = if (Build.VERSION.SDK_INT >= 30) MediaStore.getVersion(context, volume) else MediaStore.getVersion(context)
                check(finalVersion == version) { "Photo storage changed during discovery" }
                db.insertWithOnConflict("volumes", null, ContentValues().apply {
                    put("volume", volume); put("version", version); put("generation", generation); put("access", access)
                }, SQLiteDatabase.CONFLICT_REPLACE).also { check(it != -1L) { "Could not save photo checkpoint" } }
                db.setTransactionSuccessful()
            } finally { db.endTransaction() }
        }
        val pending = mutableListOf<SourceFile>()
        db.rawQuery("SELECT uri, volume, payload, marker FROM media WHERE marker IS NOT NULL", null).use { rows ->
            while (rows.moveToNext()) {
                currentCoroutineContext().ensureActive()
                if (rows.getString(1) !in mounted) continue // Removable media can return later.
                val payload = JSONObject(rows.getString(2))
                pending += SourceFile(Uri.parse(rows.getString(0)), payload.getString("name"), payload.getLong("date"), "",
                    payload.getLong("size"), payload.getLong("modified"), payload.getString("revision"),
                    rows.getString(3), rows.getString(1), payload.optBoolean("legacy"))
            }
        }
        return pending
    }

    /** Only queued items need this lookup. Deleted/trashed items leave no remote deletion. */
    fun available(item: SourceFile): Boolean {
        check(item.volume in MediaStore.getExternalVolumeNames(context)) { "Photo storage was disconnected" }
        val selection = "is_pending = 0" + if (Build.VERSION.SDK_INT >= 30) " AND is_trashed = 0" else ""
        return context.contentResolver.query(item.uri, arrayOf("_id"), selection, null, null)?.use { it.moveToFirst() }
            ?: error(L("Photo storage is unavailable"))
    }

    fun acknowledge(item: SourceFile) {
        db.execSQL("UPDATE media SET marker = NULL WHERE uri = ? AND marker = ?", arrayOf(item.uri.toString(), item.marker))
    }

    fun acknowledge(items: List<SourceFile>) {
        if (items.isEmpty()) return
        db.beginTransaction()
        try { items.forEach(::acknowledge); db.setTransactionSuccessful() }
        finally { db.endTransaction() }
    }

    override fun close() = db.close()
}
