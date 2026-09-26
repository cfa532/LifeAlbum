package uk.inoku.lifedrive.platform

import android.app.Activity
import android.app.DownloadManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import androidx.core.content.edit
import org.json.JSONObject
import uk.inoku.lifedrive.core.L
import java.io.File
import java.security.MessageDigest

class UpdateDownloadReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != DownloadManager.ACTION_DOWNLOAD_COMPLETE) return
        val id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1L)
        if (UpdateDownloadState.isTracked(context, id)) UpdateDownloadState.markCompleted(context, id)
    }
}

data class UpdateDownloadSnapshot(val status: Int, val progress: Float)

object UpdateDownloadState {
    const val MISSING = -100
    private const val PREFS = "app-update-download"
    private const val DOWNLOAD_ID = "download-id"
    private const val STARTED_VERSION = "started-version"
    private const val RELEASE = "release"
    private const val COMPLETED_ID = "completed-id"
    private const val LAST_INSTALL_ATTEMPT = "last-install-attempt"
    private const val INSTALL_DEBOUNCE = 5_000L

    fun enqueue(context: Context, release: AppUpdateRelease): Long {
        discard(context)
        target(context, release.versionCode).delete()
        val request = DownloadManager.Request(Uri.parse(release.downloadURL))
            .setMimeType("application/vnd.android.package-archive")
            .setDestinationInExternalFilesDir(context, Environment.DIRECTORY_DOWNLOADS, fileName(release.versionCode))
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setTitle(L("Downloading LifeDrive update {0}", release.versionName))
        val id = manager(context).enqueue(request)
        prefs(context).edit {
            putLong(DOWNLOAD_ID, id)
            putLong(STARTED_VERSION, currentVersion(context))
            putString(RELEASE, JSONObject().apply {
                put("versionCode", release.versionCode); put("versionName", release.versionName)
                put("packageID", release.packageID); put("size", release.size); put("sha256", release.sha256)
                put("mission", release.mission); put("downloadURL", release.downloadURL)
            }.toString())
            remove(COMPLETED_ID); remove(LAST_INSTALL_ATTEMPT)
        }
        return id
    }

    fun trackedID(context: Context) = prefs(context).getLong(DOWNLOAD_ID, -1L)
    fun isTracked(context: Context, id: Long) = id != -1L && trackedID(context) == id
    fun markCompleted(context: Context, id: Long) {
        if (isTracked(context, id)) prefs(context).edit { putLong(COMPLETED_ID, id) }
    }

    fun snapshot(context: Context, id: Long): UpdateDownloadSnapshot {
        manager(context).query(DownloadManager.Query().setFilterById(id)).use { cursor ->
            if (!cursor.moveToFirst()) return UpdateDownloadSnapshot(MISSING, 0f)
            val status = cursor.getInt(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
            val done = cursor.getLong(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val total = cursor.getLong(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
            return UpdateDownloadSnapshot(status, if (total > 0) (done.toFloat() / total.toFloat()).coerceIn(0f, 1f) else 0f)
        }
    }

    fun clearIfAppWasUpgraded(context: Context) {
        val started = prefs(context).getLong(STARTED_VERSION, -1L)
        if (started != -1L && started != currentVersion(context)) discard(context)
    }

    fun installCompleted(context: Context, fromForeground: Boolean): Boolean {
        clearIfAppWasUpgraded(context)
        val id = prefs(context).getLong(COMPLETED_ID, trackedID(context))
        if (id == -1L || snapshot(context, id).status != DownloadManager.STATUS_SUCCESSFUL) return false
        markCompleted(context, id)
        val now = System.currentTimeMillis()
        if (now - prefs(context).getLong(LAST_INSTALL_ATTEMPT, 0L) < INSTALL_DEBOUNCE) return false
        val release = release(context) ?: error(L("The downloaded update metadata is missing."))
        val file = target(context, release.versionCode)
        check(file.isFile && file.length() == release.size) { L("The downloaded update has another size.") }
        check(file.sha256() == release.sha256) { L("The downloaded update did not match the server checksum.") }
        val archive = context.packageManager.getPackageArchiveInfo(file.absolutePath, 0)
        check(archive != null && archive.packageName == context.packageName && archive.longVersionCode == release.versionCode.toLong()) {
            L("The downloaded file is not the expected LifeDrive update.")
        }
        val uri = manager(context).getUriForDownloadedFile(id) ?: error(L("Android could not open the downloaded update."))
        prefs(context).edit { putLong(LAST_INSTALL_ATTEMPT, now) }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            if (!fromForeground || context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
        if (fromForeground) prefs(context).edit { clear() }
        return true
    }

    fun discard(context: Context) {
        val id = trackedID(context)
        val release = release(context)
        if (id != -1L) manager(context).remove(id)
        release?.let { target(context, it.versionCode).delete() }
        prefs(context).edit { clear() }
    }

    private fun release(context: Context): AppUpdateRelease? = prefs(context).getString(RELEASE, null)?.let { text ->
        runCatching {
            JSONObject(text).let { value -> AppUpdateRelease(value.getInt("versionCode"), value.getString("versionName"),
                value.getString("packageID"), value.getLong("size"), value.getString("sha256"),
                value.getString("mission"), value.getString("downloadURL")) }
        }.getOrNull()
    }
    private fun currentVersion(context: Context) = context.packageManager.getPackageInfo(context.packageName, 0).longVersionCode
    private fun manager(context: Context) = context.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    private fun fileName(versionCode: Int) = "LifeDrive-update-$versionCode.apk"
    private fun target(context: Context, versionCode: Int): File {
        val directory = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            ?: error(L("Android could not prepare the update download folder."))
        return File(directory, fileName(versionCode))
    }
    private fun File.sha256(): String = inputStream().use { input ->
        val digest = MessageDigest.getInstance("SHA-256"); val buffer = ByteArray(64 * 1024)
        while (true) { val count = input.read(buffer); if (count < 0) break; digest.update(buffer, 0, count) }
        digest.digest().joinToString("") { "%02x".format(it) }
    }
}
