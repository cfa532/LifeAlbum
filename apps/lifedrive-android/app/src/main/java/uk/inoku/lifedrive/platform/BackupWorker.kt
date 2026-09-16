package uk.inoku.lifedrive.platform

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentUris
import android.content.Context
import android.net.Uri
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.documentfile.provider.DocumentFile
import androidx.work.*
import kotlinx.coroutines.*
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.io.File
import java.util.concurrent.TimeUnit

object Backups {
    private fun tag(scope: String) = "backups-$scope"
    fun schedule(context: Context, credential: Credential, now: Boolean = false) {
        val prefs = context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)
        val manager = WorkManager.getInstance(context)
        for (source in listOf("Photos", "Files")) {
            val name = "backup-${credential.scope}-$source"
            if (!prefs.getBoolean(source, false)) { manager.cancelUniqueWork(name); manager.cancelUniqueWork("$name-now"); continue }
            val constraints = Constraints.Builder().setRequiredNetworkType(if (prefs.getBoolean("wifi", true)) NetworkType.UNMETERED else NetworkType.CONNECTED).setRequiresStorageNotLow(true).build()
            val data = workDataOf("scope" to credential.scope, "source" to source)
            manager.enqueueUniquePeriodicWork(name, ExistingPeriodicWorkPolicy.UPDATE,
                PeriodicWorkRequestBuilder<BackupWorker>(6, TimeUnit.HOURS).setInitialDelay(6, TimeUnit.HOURS)
                    .setInputData(data).setConstraints(constraints).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                    .addTag(credential.scope).addTag(tag(credential.scope)).build())
            if (now) manager.enqueueUniqueWork("$name-now", ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<BackupWorker>().setInputData(data).setConstraints(constraints)
                    .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                    .addTag(credential.scope).addTag(tag(credential.scope)).build())
        }
    }
    fun stop(context: Context, credential: Credential) {
        // Backup preferences must never pause manual Files uploads.
        val manager = WorkManager.getInstance(context)
        for (source in listOf("Photos", "Files")) {
            manager.cancelUniqueWork("backup-${credential.scope}-$source")
            manager.cancelUniqueWork("backup-${credential.scope}-$source-now")
        }
    }
}

private data class SourceFile(val uri: Uri, val name: String, val date: Long, val relativeParent: String)

class BackupWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    private val source = inputData.getString("source") ?: ""
    private val account = inputData.getString("scope") ?: ""
    private val prefs = context.getSharedPreferences("sync-$account", Context.MODE_PRIVATE)
    private val notificationID get() = (account + source).hashCode()
    private fun validate(): Credential {
        check(!isStopped && prefs.getBoolean(source, false)) { "Sync stopped" }
        return IdentityStore(applicationContext).load()?.takeIf { it.scope == account } ?: error("The active identity changed")
    }
    private fun notification(text: String, progress: Int): android.app.Notification {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("backup", "LifeDrive backups", NotificationManager.IMPORTANCE_LOW))
        val note = NotificationCompat.Builder(applicationContext, "backup").setSmallIcon(R.drawable.ic_lifedrive)
            .setContentTitle("LifeDrive · $source").setContentText(text).setOngoing(true).setOnlyAlertOnce(true)
            .setProgress(100, progress, progress == 0).addAction(0, "Cancel", WorkManager.getInstance(applicationContext).createCancelPendingIntent(id)).build()
        return note
    }
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        // Periodic and explicit requests for the same source must not upload twice.
        val lockFile = File(applicationContext.filesDir, "backup-$account-$source.lock")
        java.io.RandomAccessFile(lockFile, "rw").use { handle ->
            val lock = try { handle.channel.tryLock() } catch (_: java.nio.channels.OverlappingFileLockException) { null }
            if (lock == null) return@withContext Result.success()
            try { lock.use {
                withTimeoutOrNull(8 * 60_000L) { performPass() } ?: run {
                    prefs.edit().putString("status-$source", "Backup saved its progress and will continue in the background.").apply()
                    Result.retry()
                }
            } }
            catch (e: CancellationException) { prefs.edit().putString("status-$source", "Sync paused. Tap Sync now to resume.").apply(); throw e }
            catch (e: Exception) {
                val retry = runAttemptCount < 5 && e !is SecurityException && runCatching { validate() }.isSuccess
                prefs.edit().putString("status-$source", if (retry) "Sync interrupted. Retrying automatically…" else "Sync needs attention. Tap Sync now to retry.")
                    .putString("error-$source", e.message ?: "Sync could not finish").apply()
                if (retry) Result.retry() else Result.failure()
            } finally { applicationContext.getSystemService(NotificationManager::class.java).cancel(notificationID) }
        }
    }
    private suspend fun performPass(): Result {
        val credential = validate()
        prefs.edit().putString("status-$source", "Preparing background backup…").apply()
        postTransferNotification(applicationContext, notificationID, notification("Preparing backup…", 0))
        val client = DriveClient(applicationContext, credential, "backups")
        val root = prefs.getString("root", null) ?: "/Phone sync ${account.take(16)}".also { prefs.edit().putString("root", it).commit() }
        client.household.call("devices.set_sync_root", mapOf("path" to root))
        val remote = client.list().associateBy { it.path }.toMutableMap()
        val sources = if (source == "Photos") photos() else folders()
        var failed = 0; var copied = 0
        sources.sortedBy { it.date }.forEach { item ->
            currentCoroutineContext().ensureActive(); validate()
            var staged: File? = null
            try {
                staged = stageUri(applicationContext, item.uri)
                val digest = hex(staged.readBytesDigest())
                val sourceID = hex(sha(item.uri.toString().toByteArray())).take(12)
                val extension = item.name.substringAfterLast('.', "").takeIf { item.name.contains('.') }.orEmpty()
                val base = if (extension.isEmpty()) item.name else item.name.substringBeforeLast('.')
                val name = "${base.take(100)}-$sourceID-${digest.take(16)}" + if (extension.isEmpty()) "" else ".${extension.take(20)}"
                val parent = root + "/$source" + item.relativeParent
                val target = childOf(parent, name)
                val receiptKey = "receipt-$source-${hex(sha(item.uri.toString().toByteArray()))}"
                val receipt = prefs.getString(receiptKey, null)
                if (receipt != "$digest:$target" || remote[target]?.size != staged.length()) {
                    val result = client.upload(staged, parent, name, checkpointKey = "$sourceID:$digest") { done, total ->
                        validate()
                        val status = if (done == total) "Saving ${item.name}…" else "${item.name} · ${percent(done, total)}% · $done / $total bytes"
                        prefs.edit().putString("status-$source", status).apply()
                        postTransferNotification(applicationContext, notificationID, notification(status, percent(done, total)))
                    }
                    validate(); remote[result.path] = result
                    check(prefs.edit().putString(receiptKey, "$digest:$target").commit()) { "Could not save the backup receipt" }
                }
                copied++
                prefs.edit().putLong("latest-$source", maxOf(prefs.getLong("latest-$source", 0), item.date)).apply()
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { failed++; prefs.edit().putString("error-$source", "${item.name}: ${e.message}").apply() }
            finally { staged?.parentFile?.deleteRecursively() }
        }
        validate()
        prefs.edit().putInt("copies-$source", prefs.all.keys.count { it.startsWith("receipt-$source-") })
            .putString("status-$source", if (failed == 0) "$copied copies checked. Up to date." else if (runAttemptCount < 5) "$copied copies checked; retrying $failed automatically…" else "$copied copies checked; $failed could not sync. Tap Sync now to retry.")
            .apply()
        if (failed == 0) prefs.edit().putLong("completed-$source", System.currentTimeMillis()).remove("error-$source").apply()
        return if (failed == 0) Result.success() else if (runAttemptCount < 5) Result.retry() else Result.failure()
    }
    private fun photos(): List<SourceFile> {
        val files = mutableListOf<SourceFile>()
        var accessible = false
        for (collection in listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)) {
            if (android.os.Build.VERSION.SDK_INT >= 33) {
                val permission = if (collection == MediaStore.Images.Media.EXTERNAL_CONTENT_URI) android.Manifest.permission.READ_MEDIA_IMAGES else android.Manifest.permission.READ_MEDIA_VIDEO
                val selected = android.os.Build.VERSION.SDK_INT >= 34 && androidx.core.content.ContextCompat.checkSelfPermission(applicationContext, android.Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == android.content.pm.PackageManager.PERMISSION_GRANTED
                if (!selected && androidx.core.content.ContextCompat.checkSelfPermission(applicationContext, permission) != android.content.pm.PackageManager.PERMISSION_GRANTED) continue
            }
            accessible = true
            applicationContext.contentResolver.query(collection, arrayOf("_id", "_display_name", "datetaken", "date_modified"), null, null, null)?.use { rows ->
                while (rows.moveToNext()) {
                    val date = rows.getLong(2).takeIf { it > 0 } ?: rows.getLong(3) * 1000
                    files += SourceFile(ContentUris.withAppendedId(collection, rows.getLong(0)), validName(rows.getString(1)), date, "")
                }
            } ?: error("Photo access is unavailable. Enable Photos access in Android Settings.")
        }
        check(accessible) { "Photo access was removed. Enable photo sync again after allowing access." }
        return files
    }
    private fun folders(): List<SourceFile> {
        val files = mutableListOf<SourceFile>()
        val roots = prefs.getStringSet("folders", emptySet()).orEmpty()
        check(roots.isNotEmpty()) { "Choose a folder to start Files sync." }
        val visited = mutableSetOf<String>()
        fun walk(folder: DocumentFile, path: String, depth: Int) {
            validate()
            check(depth <= 64 && files.size < 100000) { "The selected folder is too large to enumerate safely." }
            check(folder.canRead()) { "Folder access was removed. Choose the folder again." }
            if (!visited.add(folder.uri.toString())) return
            val children = android.provider.DocumentsContract.buildChildDocumentsUriUsingTree(folder.uri, android.provider.DocumentsContract.getDocumentId(folder.uri))
            applicationContext.contentResolver.query(children, arrayOf("document_id", "_display_name", "mime_type", "last_modified"), null, null, null)?.use { rows ->
                while (rows.moveToNext()) {
                    val name = validName(rows.getString(1) ?: error("A file has no name"))
                    val uri = android.provider.DocumentsContract.buildDocumentUriUsingTree(folder.uri, rows.getString(0))
                    if (rows.getString(2) == android.provider.DocumentsContract.Document.MIME_TYPE_DIR) {
                        walk(DocumentFile.fromSingleUri(applicationContext, uri) ?: error("A folder could not be opened"), "$path/$name", depth + 1)
                    } else files += SourceFile(uri, name, rows.getLong(3), path)
                }
            } ?: error("The folder provider returned an incomplete listing. Try again when it is available.")
        }
        for (value in roots) {
            val uri = Uri.parse(value)
            check(uri.authority != "${applicationContext.packageName}.documents") { "LifeDrive cannot back up its own Files location." }
            val folder = DocumentFile.fromTreeUri(applicationContext, uri) ?: error("Folder access was removed")
            walk(folder, "/${validName(folder.name ?: "Folder")}-${hex(sha(value.toByteArray())).take(8)}", 0)
        }
        return files
    }
}
