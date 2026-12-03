package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.net.Uri
import android.os.BatteryManager
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.documentfile.provider.DocumentFile
import androidx.work.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.io.File
import java.util.concurrent.TimeUnit

object Backups {
    private val scheduling = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val queueLock = Mutex()
    fun tag(scope: String) = "backups-$scope"
    private fun constraintsBuilder(prefs: android.content.SharedPreferences) = Constraints.Builder()
        .setRequiredNetworkType(if (prefs.getBoolean("wifi", true)) NetworkType.UNMETERED else NetworkType.CONNECTED)
        .setRequiresBatteryNotLow(true).setRequiresStorageNotLow(true)
    private fun constraints(prefs: android.content.SharedPreferences) = constraintsBuilder(prefs).build()
    private fun continuationDelay(context: Context): Long =
        if (context.getSystemService(BatteryManager::class.java).isCharging) 10 else 15 * 60
    private fun request(context: Context, credential: Credential, source: String, delaySeconds: Long = 0): OneTimeWorkRequest =
        OneTimeWorkRequestBuilder<BackupWorker>()
            .setInputData(workDataOf("scope" to credential.scope, "source" to source))
            .setConstraints(constraints(context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)))
            .setInitialDelay(delaySeconds, TimeUnit.SECONDS)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 5, TimeUnit.HOURS)
            .addTag(credential.scope).addTag(tag(credential.scope)).build()

    fun resume(context: Context, credential: Credential) = schedule(context, credential, resume = true)

    fun appRestarted(context: Context, credential: Credential) {
        context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)
            .edit().remove("user-paused").remove("pause-until")
            .remove("error-Photos").remove("error-Files").commit()
        WorkManager.getInstance(context).cancelUniqueWork("backup-${credential.scope}-resume")
        resume(context, credential)
    }

    fun schedule(context: Context, credential: Credential, now: Boolean = false, resume: Boolean = false) {
        val prefs = context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)
        val pauseUntil = prefs.getLong("pause-until", 0)
        if (now || (prefs.getBoolean("user-paused", false) && pauseUntil <= System.currentTimeMillis())) {
            prefs.edit().remove("user-paused").remove("pause-until").commit()
            WorkManager.getInstance(context).cancelUniqueWork("backup-${credential.scope}-resume")
        } else if (prefs.getBoolean("user-paused", false)) return
        if (now && prefs.getBoolean("reset-paused", false)) prefs.edit().putBoolean("reset-resume-requested", true).commit()
        val manager = WorkManager.getInstance(context)
        for (source in listOf("Photos", "Files")) {
            val name = "backup-${credential.scope}-$source"
            if (!prefs.getBoolean(source, false) ||
                (source == "Files" && prefs.getStringSet("folders", emptySet()).orEmpty().isEmpty())) {
                manager.cancelUniqueWork(name); manager.cancelUniqueWork("$name-now"); manager.cancelUniqueWork("$name-watch"); continue
            }
            val data = workDataOf("scope" to credential.scope, "source" to source)
            manager.enqueueUniquePeriodicWork(name, ExistingPeriodicWorkPolicy.UPDATE,
                PeriodicWorkRequestBuilder<BackupWorker>(6, TimeUnit.HOURS).setInitialDelay(6, TimeUnit.HOURS)
                    .setInputData(data).setConstraints(constraints(prefs)).setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 5, TimeUnit.HOURS)
                    .addTag(credential.scope).addTag(tag(credential.scope)).build())
            if (source == "Photos") watch(context, credential.scope, successor = false)
            if (now || resume) scheduling.launch {
                try { queueLock.withLock {
                    if (!prefs.getBoolean(source, false) || prefs.getBoolean("user-paused", false) ||
                        (prefs.getBoolean("reset-paused", false) && !prefs.getBoolean("reset-resume-requested", false)) ||
                        IdentityStore(context).load()?.scope != credential.scope) return@withLock
                    val work = manager.getWorkInfosForUniqueWork("$name-now").get()
                    val periodic = manager.getWorkInfosForUniqueWork(name).get()
                    // Opening the app or tapping Sync now can recover old backoff,
                    // but must not interrupt a pass that is already uploading.
                    if ((work + periodic).any { it.state == WorkInfo.State.RUNNING }) return@withLock
                    val retryWaiting = work.any { it.state == WorkInfo.State.ENQUEUED && it.runAttemptCount > 0 }
                    manager.enqueueUniqueWork("$name-now", if (retryWaiting) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
                        request(context, credential, source)).result.get()
                } } catch (e: CancellationException) { throw e }
                catch (e: Exception) { prefs.edit().putString("error-$source", e.message ?: L("Sync could not finish")).apply() }
            }
        }
    }

    /**
     * A new photo or video starts a Photos pass about a minute later, once Wi-Fi and battery allow.
     * Files folders have no change signal and stay on the periodic check. A content trigger fires
     * once, so each watcher run queues its successor; any other run only makes sure one is waiting.
     * The index finds what changed, so a pass started by media churn that holds nothing new is cheap.
     */
    internal fun watch(context: Context, scope: String, successor: Boolean) {
        val prefs = context.getSharedPreferences("sync-$scope", Context.MODE_PRIVATE)
        WorkManager.getInstance(context).enqueueUniqueWork("backup-$scope-Photos-watch",
            if (successor) ExistingWorkPolicy.APPEND_OR_REPLACE else ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<BackupWorker>()
                .setInputData(workDataOf("scope" to scope, "source" to "Photos", "watch" to true))
                .setConstraints(constraintsBuilder(prefs)
                    .addContentUriTrigger(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true)
                    .addContentUriTrigger(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
                    .setTriggerContentUpdateDelay(1, TimeUnit.MINUTES).setTriggerContentMaxDelay(10, TimeUnit.MINUTES).build())
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 5, TimeUnit.HOURS)
                .addTag(scope).addTag(tag(scope)).build())
    }

    // Reaching the normal time budget is successful partial work, not a failed
    // attempt. Persist a fresh successor before finishing this worker so each
    // slice starts with zero failure backoff, even after process recreation.
    // Continue quickly on external power, but yield on battery so a large
    // initial library cannot keep the phone busy almost continuously.
    internal suspend fun continuePass(context: Context, credential: Credential, source: String) = queueLock.withLock {
        val prefs = context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)
        check(prefs.getBoolean(source, false) && !prefs.getBoolean("user-paused", false) &&
            IdentityStore(context).load()?.scope == credential.scope) { L("Sync stopped") }
        WorkManager.getInstance(context).enqueueUniqueWork("backup-${credential.scope}-$source-now",
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            request(context, credential, source, delaySeconds = continuationDelay(context))).result.get()
    }
    fun stop(context: Context, credential: Credential) {
        // Backup preferences must never pause manual Files uploads.
        val manager = WorkManager.getInstance(context)
        for (source in listOf("Photos", "Files")) {
            manager.cancelUniqueWork("backup-${credential.scope}-$source")
            manager.cancelUniqueWork("backup-${credential.scope}-$source-now")
            manager.cancelUniqueWork("backup-${credential.scope}-$source-watch")
        }
    }

    fun pause(context: Context, credential: Credential) {
        val prefs = context.getSharedPreferences("sync-${credential.scope}", Context.MODE_PRIVATE)
        val edit = prefs.edit().putBoolean("user-paused", true)
            .putLong("pause-until", System.currentTimeMillis() + TimeUnit.MINUTES.toMillis(30))
        for (source in listOf("Photos", "Files")) {
            if (prefs.getBoolean(source, false)) edit.putBackupStatus(source, "Sync paused for 30 minutes or until the app restarts.")
        }
        edit.commit()
        stop(context, credential)
        WorkManager.getInstance(context).enqueueUniqueWork("backup-${credential.scope}-resume", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<ResumeBackupsWorker>()
                .setInputData(workDataOf("scope" to credential.scope))
                .setInitialDelay(30, TimeUnit.MINUTES).build())
    }
}

class ResumeBackupsWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val credential = IdentityStore(applicationContext).load() ?: return Result.success()
        if (credential.scope != inputData.getString("scope")) return Result.success()
        Backups.resume(applicationContext, credential)
        return Result.success()
    }
}

class BackupWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    private val source = inputData.getString("source") ?: ""
    private val account = inputData.getString("scope") ?: ""
    private val prefs = context.getSharedPreferences("sync-$account", Context.MODE_PRIVATE)
    private val notificationID get() = (account + source).hashCode()
    private fun validate(): Credential {
        check(!isStopped && !prefs.getBoolean("user-paused", false) && prefs.getBoolean(source, false)) { L("Sync stopped") }
        return IdentityStore(applicationContext).load()?.takeIf { it.scope == account } ?: error(L("The active identity changed"))
    }
    private fun notification(text: String, progress: Int): android.app.Notification {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("backup", L("LifeDrive backups"), NotificationManager.IMPORTANCE_LOW))
        val note = NotificationCompat.Builder(applicationContext, "backup").setSmallIcon(R.drawable.ic_lifedrive)
            .setContentTitle("${L("LifeDrive")} · ${L(source)}").setContentText(text).setOngoing(true).setOnlyAlertOnce(true)
            .setProgress(100, progress, progress == 0).addAction(0, L("Cancel"), WorkManager.getInstance(applicationContext).createCancelPendingIntent(id)).build()
        return note
    }
    override suspend fun doWork(): Result = withContext(Dispatchers.IO + NodeConnection.BackgroundWork) {
        // Periodic and explicit requests for the same source must not upload twice.
        val lockFile = File(applicationContext.filesDir, "backup-$account-$source.lock")
        java.io.RandomAccessFile(lockFile, "rw").use { handle ->
            val lock = try { handle.channel.tryLock() } catch (_: java.nio.channels.OverlappingFileLockException) { null }
            if (lock == null) { keepWatching(); return@withContext Result.success() }
            try { lock.use {
                withTimeoutOrNull(8 * 60_000L) { withContext(BackgroundBackup()) { performPass() } } ?: run {
                    Backups.continuePass(applicationContext, validate(), source)
                    prefs.edit().putBackupStatus(source, "Backup saved its progress and will continue in the background.").commit()
                    Result.success()
                }
            } }
            catch (e: CancellationException) {
                // WorkManager cancels a pass when network constraints change, too.
                // Only an explicit user stop requires manual resumption.
                val message = when {
                    !prefs.getBoolean(source, false) -> "Sync is off."
                    prefs.getBoolean("user-paused", false) -> "Sync paused for 30 minutes or until the app restarts."
                    else -> "Sync interrupted. Retrying automatically…"
                }
                prefs.edit().putBackupStatus(source, message).apply()
                throw e
            }
            catch (e: ContentResetException) { return@withContext Result.retry() }
            catch (e: Exception) {
                // The pause preference can reach validate() before WorkManager
                // delivers cancellation. That is a user stop, not a failure.
                if (prefs.getBoolean("user-paused", false) || !prefs.getBoolean(source, false)) {
                    prefs.edit().putBackupStatus(source, if (prefs.getBoolean(source, false))
                        "Sync paused for 30 minutes or until the app restarts." else "Sync is off.").remove("error-$source").apply()
                    return@withContext Result.success()
                }
                val retry = runAttemptCount < 5 && e !is SecurityException && runCatching { validate() }.isSuccess
                prefs.edit().putBackupStatus(source, if (retry) "Sync interrupted. Retrying automatically…" else "Sync needs attention. Tap Sync now to retry.")
                    .putString("error-$source", e.message ?: L("Sync could not finish")).apply()
                if (retry) Result.retry() else Result.failure()
            } finally { applicationContext.getSystemService(NotificationManager::class.java).cancel(notificationID) }
        }
    }
    private fun receiptKey(generation: Long, item: SourceFile) =
        "receipt-g$generation-$source-${hex(sha(item.uri.toString().toByteArray()))}"
    private fun stamp(item: SourceFile, original: Boolean) =
        "${item.size}:${item.modified}:${if (original) "original" else "shared"}"
    private fun unchanged(item: SourceFile, original: Boolean, lines: List<String>): Boolean {
        // Provider redaction can change the exported byte count; the source
        // stamp, rather than that count, describes the unchanged library item.
        if (item.size <= 0 || item.modified <= 0 || lines.size != 3 || lines[2].toLongOrNull()?.takeIf { it >= 0 } == null) return false
        val legacy = stamp(item, original)
        return lines[1] == legacy + item.revision.takeIf { it.isNotEmpty() }?.let { ":$it" }.orEmpty() ||
            (item.allowLegacyReceipt && lines[1] == legacy)
    }
    /** Queued before the pass starts, so a photo taken during it is not missed. */
    private fun keepWatching() {
        if (source == "Photos") Backups.watch(applicationContext, account, successor = inputData.getBoolean("watch", false))
    }
    private suspend fun performPass(): Result {
        val credential = validate()
        keepWatching()
        val generation = ContentReset.generation(applicationContext, credential)
        val index = if (source == "Photos") PhotoChangeIndex(applicationContext, account, generation) else null
        return index.use { performIndexedPass(credential, generation, it) }
    }
    private suspend fun performIndexedPass(credential: Credential, generation: Long, index: PhotoChangeIndex?): Result {
        if (prefs.getBoolean("reset-paused", false) && !prefs.getBoolean("reset-resume-requested", false)) {
            prefs.edit().putBackupStatus(source, "Drive reset. Tap Sync now to rebuild backups.").apply()
            return Result.success()
        }
        // An error describes the pass that hit it. Cleared here, a file that fails once
        // and then backs up no longer leaves its message behind until a perfect pass.
        prefs.edit().putBackupStatus(source, "Preparing background backup…").remove("error-$source").apply()
        val original = source == "Photos" && androidx.core.content.ContextCompat.checkSelfPermission(applicationContext,
            android.Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED
        // Idle checks are local. Only queued changes or an explicit reset resume
        // justify node requests; unchanged Files still need provider metadata.
        val sources = withTimeoutOrNull(45_000L) {
            val discovered = index?.refresh() ?: folders()
            val (completed, pending) = discovered.partition { item ->
                // Not validate(): it decrypts the saved identity from the Keystore, about
                // 18 ms per call on a Mate 30, so an 11,000-photo library could never finish
                // inside this budget. Stopping, pausing and identity changes cancel the worker.
                currentCoroutineContext().ensureActive()
                val lines = prefs.getString(receiptKey(generation, item), null)?.split('\n').orEmpty()
                // Empty MediaStore entries can be unfinished captures or test
                // placeholders whose backing file no longer exists. Acknowledge
                // this revision so it cannot retry forever; the index queues it
                // again when its size or other source metadata changes.
                (index != null && item.size == 0L) || unchanged(item, original, lines)
            }
            index?.acknowledge(completed)
            pending
        } ?: error(L("Local backup discovery exceeded its time limit"))
        if (sources.isEmpty() && !prefs.getBoolean("reset-resume-requested", false)) {
            validate()
            prefs.edit().putBackupStatus(source, "{0} copies checked. Up to date.", 0)
                .putLong("completed-$source", System.currentTimeMillis()).remove("error-$source").apply()
            return Result.success()
        }
        val client = DriveClient(applicationContext, credential, "backups")
        if (client.household.contentGeneration != generation) throw ContentResetException()
        val root = prefs.getString("root", null) ?: "/Phone sync ${account.take(16)}".also { prefs.edit().putString("root", it).commit() }
        val prepared = withTimeoutOrNull(45_000L) {
            client.household.call("content.state")
            if (prefs.getBoolean("reset-paused", false)) {
                if (!prefs.getBoolean("reset-resume-requested", false)) return@withTimeoutOrNull false
                client.household.call("backups.resume")
                check(prefs.edit().putBoolean("reset-paused", false).remove("reset-resume-requested").commit())
            }
            if (sources.isNotEmpty()) {
                client.prepareBackupUploads()
                client.household.call("devices.set_sync_root", mapOf("path" to root))
            }
            true
        }
        check(prepared != null) { "Backup preparation exceeded its time limit" }
        if (!prepared) {
            prefs.edit().putBackupStatus(source, "Drive reset. Tap Sync now to rebuild backups.").apply()
            return Result.success()
        }
        var failed = 0; var copied = 0
        sources.sortedBy { it.date }.forEach { item ->
            currentCoroutineContext().ensureActive(); validate()
            MediaReadPriority.awaitBackgroundTurn()
            val receiptKey = receiptKey(generation, item)
            val receipt = prefs.getString(receiptKey, null)
            val stamp = stamp(item, original) + item.revision.takeIf { it.isNotEmpty() }?.let { ":$it" }.orEmpty()
            val lines = receipt?.split('\n').orEmpty()
            var staged: File? = null
            try {
                if (index != null && !index.available(item)) {
                    index.acknowledge(item)
                    return@forEach
                }
                staged = stageUri(applicationContext, if (original) MediaStore.setRequireOriginal(item.uri) else item.uri)
                val digest = hex(staged.readBytesDigest())
                val sourceID = hex(sha(item.uri.toString().toByteArray())).take(12)
                val extension = item.name.substringAfterLast('.', "").takeIf { item.name.contains('.') }.orEmpty()
                val base = if (extension.isEmpty()) item.name else item.name.substringBeforeLast('.')
                val name = "${base.take(100)}-$sourceID-${digest.take(16)}" + if (extension.isEmpty()) "" else ".${extension.take(20)}"
                // New photos go into year/month folders so no single directory
                // grows with the whole library; every commit rewrites the
                // directories on the changed path. A copy already saved under an
                // earlier layout, recognised by its content digest, stays where it is.
                val previous = lines.firstOrNull()?.takeIf { it.substringBefore(':') == digest }?.substringAfter(':')
                val target = previous ?: childOf(root + "/$source" + (if (source == "Photos") datedFolder(item.date) else item.relativeParent), name)
                val parent = parentOf(target)
                // Receipts confirm existing copies. With no receipt, recover
                // only this deterministic path through the node's catalog index.
                val confirmed = previous != null && lines.getOrNull(2)?.toLongOrNull() == staged.length()
                if (!confirmed && client.backupObject(target)?.size != staged.length()) {
                    client.upload(staged, parent, target.substringAfterLast('/'), checkpointKey = "$sourceID:$digest") { done, total ->
                        validate()
                        val status = if (done == total) L("Saving {0}…", item.name) else L("{0} · {1}% · {2} / {3} bytes", item.name, percent(done, total), done, total)
                        val edit = prefs.edit()
                        if (done == total) edit.putBackupStatus(source, "Saving {0}…", item.name)
                        else edit.putBackupStatus(source, "{0} · {1}% · {2} / {3} bytes", item.name, percent(done, total), done, total)
                        edit.apply()
                        postTransferNotification(applicationContext, notificationID, notification(status, percent(done, total)))
                    }
                    // Invalidate only after the node confirms a saved file.
                    // The persisted token also covers a UI opened after this
                    // background worker has finished or been cancelled.
                    prefs.edit().putString("catalog-$source", java.util.UUID.randomUUID().toString()).commit()
                    validate()
                }
                val record = "$digest:$target\n$stamp\n${staged.length()}"
                if (receipt != record) check(prefs.edit().putString(receiptKey, record).commit()) { L("Could not save the backup receipt") }
                index?.acknowledge(item)
                copied++
                prefs.edit().putLong("latest-$source", maxOf(prefs.getLong("latest-$source", 0), item.date)).apply()
            } catch (e: CancellationException) { throw e }
            catch (e: ContentResetException) { throw e }
            catch (e: Exception) { failed++; prefs.edit().putString("error-$source", "${item.name}: ${e.message}").apply() }
            finally { staged?.parentFile?.deleteRecursively() }
        }
        validate()
        prefs.edit()
            .putBackupStatus(source, if (failed == 0) "{0} copies checked. Up to date." else if (runAttemptCount < 5) "{0} copies checked; retrying {1} automatically…" else "{0} copies checked; {1} could not sync. Tap Sync now to retry.", copied, failed)
            .apply()
        if (failed == 0) prefs.edit().putLong("completed-$source", System.currentTimeMillis()).remove("error-$source").apply()
        return if (failed == 0) Result.success() else if (runAttemptCount < 5) Result.retry() else Result.failure()
    }
    private fun folders(): List<SourceFile> {
        val files = mutableListOf<SourceFile>()
        val roots = prefs.getStringSet("folders", emptySet()).orEmpty()
        check(roots.isNotEmpty()) { L("Choose a folder to start Files sync.") }
        val visited = mutableSetOf<String>()
        fun walk(folder: DocumentFile, path: String, depth: Int) {
            validate()
            check(depth <= 64 && files.size < 100000) { L("The selected folder is too large to enumerate safely.") }
            check(folder.canRead()) { L("Folder access was removed. Choose the folder again.") }
            if (!visited.add(folder.uri.toString())) return
            val children = android.provider.DocumentsContract.buildChildDocumentsUriUsingTree(folder.uri, android.provider.DocumentsContract.getDocumentId(folder.uri))
            applicationContext.contentResolver.query(children, arrayOf("document_id", "_display_name", "mime_type", "last_modified", "_size"), null, null, null)?.use { rows ->
                while (rows.moveToNext()) {
                    val name = validName(rows.getString(1) ?: error(L("A file has no name")))
                    val uri = android.provider.DocumentsContract.buildDocumentUriUsingTree(folder.uri, rows.getString(0))
                    if (rows.getString(2) == android.provider.DocumentsContract.Document.MIME_TYPE_DIR) {
                        walk(DocumentFile.fromSingleUri(applicationContext, uri) ?: error(L("A folder could not be opened")), "$path/$name", depth + 1)
                    } else files += SourceFile(uri, name, rows.getLong(3), path, rows.getLong(4), rows.getLong(3))
                }
            } ?: error(L("The folder provider returned an incomplete listing. Try again when it is available."))
        }
        for (value in roots) {
            val uri = Uri.parse(value)
            check(uri.authority != "${applicationContext.packageName}.documents") { L("LifeDrive cannot back up its own Files location.") }
            val folder = DocumentFile.fromTreeUri(applicationContext, uri) ?: error(L("Folder access was removed"))
            walk(folder, "/${validName(folder.name ?: "Folder")}-${hex(sha(value.toByteArray())).take(8)}", 0)
        }
        return files
    }
}

/** "/YYYY/MM" in local time for a capture time in milliseconds, or "" when unknown. */
internal fun datedFolder(millis: Long): String {
    if (millis <= 0) return ""
    val date = java.time.Instant.ofEpochMilli(millis).atZone(java.time.ZoneId.systemDefault())
    return "/%04d/%02d".format(date.year, date.monthValue)
}
