package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.app.NotificationCompat
import androidx.work.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import uk.inoku.lifedrive.MainActivity
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.concurrent.ConcurrentHashMap

object Uploads {
    private val queueLock = Mutex()
    private val phaseLock = Any()
    private val finalizing = mutableMapOf<String, String>()
    val changes = MutableStateFlow(0L)
    internal val transferLock = Mutex()
    private val jobLocks = ConcurrentHashMap<String, Mutex>()
    internal fun jobLock(scope: String, job: String) = jobLocks.getOrPut(name(scope, job)) { Mutex() }
    fun tag(scope: String) = "uploads-$scope"
    private fun name(scope: String, job: String) = "upload-$scope-$job"
    internal fun queue(context: Context, scope: String) = File(context.filesDir, "upload-queue/$scope")

    suspend fun add(context: Context, credential: Credential, uris: List<Uri>, parent: String) = withContext(Dispatchers.IO) {
        queueLock.withLock {
            for (uri in uris) {
                check(IdentityStore(context).load()?.scope == credential.scope) { L("The active identity changed") }
                var filename = "File"
                context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                    if (it.moveToFirst()) filename = it.getString(0)
                }
                filename = validName(filename)
                val directory = File(queue(context, credential.scope), b64(randomBytes(16))).apply { mkdirs() }
                try {
                    // Both Android pickers offer persistent grants. Providers without one
                    // must be copied before acknowledging that the upload is durable.
                    val alreadyGranted = context.contentResolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
                    val persistent = try {
                        context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION); true
                    } catch (_: SecurityException) { false }
                    if (persistent && !alreadyGranted) context.getSharedPreferences("upload-grants-${credential.scope}", Context.MODE_PRIVATE)
                        .edit().putString(hex(sha(uri.toString().toByteArray())), uri.toString()).commit()
                    val job = obj("name" to filename, "parent" to parent, "uri" to uri.toString())
                    if (!persistent) preparePayload(context, directory, job)
                    val metadata = File(directory, ".metadata.json")
                    val pending = File(directory, ".metadata.tmp").apply { writeText(job.toString()) }
                    check(pending.renameTo(metadata)) { L("Could not save the upload job") }
                    check(IdentityStore(context).load()?.scope == credential.scope) { L("The active identity changed") }
                    enqueue(context, credential.scope, directory.name)
                } catch (e: Exception) {
                    if (!File(directory, ".metadata.json").exists()) directory.deleteRecursively()
                    throw e
                }
            }
        }
    }

    private fun enqueue(context: Context, scope: String, job: String, policy: ExistingWorkPolicy = ExistingWorkPolicy.KEEP) {
        WorkManager.getInstance(context).enqueueUniqueWork(name(scope, job), policy,
            OneTimeWorkRequestBuilder<UploadWorker>()
                .setInputData(workDataOf("scope" to scope, "job" to job))
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .addTag(scope).addTag(tag(scope)).addTag("upload-job-$job").build()).result.get()
    }

    // Persist cancellation before stopping WorkManager. A killed process must
    // never turn an explicit Cancel into an automatic retry on the next launch.
    suspend fun cancel(context: Context, credential: Credential, job: String): UploadCancellation {
        if (!requestCancellation(context, credential, job)) return UploadCancellation.SAVING
        return cleanCancelled(context, credential, job)
    }

    internal suspend fun requestCancellation(context: Context, credential: Credential, job: String): Boolean = withContext(NonCancellable + Dispatchers.IO) {
        require(job.matches(Regex("[A-Za-z0-9_-]+")))
        val directory = File(queue(context, credential.scope), job)
        val requested = synchronized(phaseLock) {
            if (!directory.exists() || name(credential.scope, job) in finalizing) false
            else { File(directory, ".cancelled").writeText(""); true }
        }
        if (!requested) return@withContext false
        changes.update { it + 1 }
        // Do not wait for queueLock: adding a batch can hold it while copying
        // large files, letting this upload finish before Cancel takes effect.
        WorkManager.getInstance(context).cancelUniqueWork(name(credential.scope, job)).result.get()
        true
    }

    internal fun beginFinalizing(context: Context, scope: String, job: String, attempt: String) = synchronized(phaseLock) {
        checkNotCancelled(context, scope, job)
        finalizing[name(scope, job)] = attempt
        Unit
    }

    internal fun endFinalizing(scope: String, job: String, attempt: String) = synchronized(phaseLock) {
        if (finalizing[name(scope, job)] == attempt) finalizing.remove(name(scope, job))
        Unit
    }

    internal fun checkNotCancelled(context: Context, scope: String, job: String) {
        if (File(File(queue(context, scope), job), ".cancelled").exists()) throw CancellationException("Upload cancelled")
    }

    internal suspend fun cleanCancelled(context: Context, credential: Credential, job: String): UploadCancellation = withContext(NonCancellable + Dispatchers.IO) {
        val directory = File(queue(context, credential.scope), job)
        val lock = jobLock(credential.scope, job)
        val result = lock.withLock {
            if (!directory.exists()) return@withLock UploadCancellation.SAVING
            val result = try {
                withTimeoutOrNull(10000) { DriveClient(context, credential).abortQueuedUpload(job) } ?: UploadCancellation.PENDING
            } catch (_: Exception) { UploadCancellation.PENDING }
            if (result != UploadCancellation.PENDING) directory.deleteRecursively()
            // Keep the tombstone and server handle after an uncertain reply.
            // Foregrounding retries cancellation, never the upload itself.
            result
        }
        jobLocks.remove(name(credential.scope, job), lock)
        changes.update { it + 1 }
        releaseCopiedGrants(context, credential.scope)
        result
    }

    // Every queued job restarts when LifeDrive comes to the foreground, as on iOS,
    // including jobs that were paused or exhausted their retries. A failed job
    // waiting in backoff gets a fresh attempt; active and newly queued work stays.
    suspend fun resume(context: Context, credential: Credential) = withContext(Dispatchers.IO) {
        for (directory in queue(context, credential.scope).listFiles().orEmpty()) {
            if (File(directory, ".cancelled").exists()) cancel(context, credential, directory.name)
        }
        queueLock.withLock {
            val manager = WorkManager.getInstance(context)
            for (directory in queue(context, credential.scope).listFiles().orEmpty().sortedBy { it.lastModified() }) {
                if (!File(directory, ".metadata.json").exists() || File(directory, ".cancelled").exists()) continue
                check(IdentityStore(context).load()?.scope == credential.scope) { L("The active identity changed") }
                val work = manager.getWorkInfosForUniqueWork(name(credential.scope, directory.name)).get()
                val retryWaiting = work.none { it.state == WorkInfo.State.RUNNING } &&
                    work.any { it.state == WorkInfo.State.ENQUEUED && it.runAttemptCount > 0 }
                enqueue(context, credential.scope, directory.name,
                    if (retryWaiting) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP)
            }
        }
    }


    internal suspend fun releaseCopiedGrants(context: Context, scope: String) = queueLock.withLock {
        val needed = queue(context, scope).listFiles().orEmpty().mapNotNull { directory ->
            runCatching {
                val job = JSONObject(File(directory, ".metadata.json").readText())
                if (File(File(directory, "payload"), validName(job.getString("name"))).exists()) null else job.optString("uri")
            }.getOrNull()
        }.toSet()
        val grants = context.getSharedPreferences("upload-grants-$scope", Context.MODE_PRIVATE)
        for ((key, value) in grants.all) {
            if (value !is String || value in needed) continue
            runCatching { context.contentResolver.releasePersistableUriPermission(Uri.parse(value), Intent.FLAG_GRANT_READ_URI_PERMISSION) }
            grants.edit().remove(key).commit()
        }
    }

    internal suspend fun preparePayload(context: Context, directory: File, job: JSONObject): File {
        val payload = File(directory, "payload").apply { mkdirs() }
        val file = File(payload, validName(job.getString("name")))
        if (file.exists()) return file // Also supports the earlier on-device upload queue.
        val partial = File(directory, ".copying")
        try {
            context.contentResolver.openInputStream(Uri.parse(job.getString("uri")))?.use { input ->
                partial.outputStream().use { out ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val count = input.read(buffer); if (count < 0) break
                        out.write(buffer, 0, count)
                    }
                }
            } ?: error(L("The selected file could not be opened. Select it again to upload."))
            check(partial.renameTo(file)) { L("Could not keep the selected file") }
            return file
        } finally { partial.delete() }
    }
}

class UploadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    private val account = inputData.getString("scope").orEmpty()
    private val jobID = inputData.getString("job").orEmpty()
    private fun credential() = IdentityStore(applicationContext).load()?.takeIf { it.scope == account }
        ?: error(L("The active identity changed"))

    private var saving = false
    private var filename = L("File")
    private fun notification(phase: UploadPhase, progress: Int): android.app.Notification {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("uploads", L("LifeDrive uploads"), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(applicationContext, 0, Intent(applicationContext, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val note = NotificationCompat.Builder(applicationContext, "uploads").setSmallIcon(R.drawable.ic_lifedrive)
            .setContentTitle(filename).setContentText(phase.status(progress)).setContentIntent(open)
            .setOngoing(true).setOnlyAlertOnce(true).setProgress(100, progress, phase != UploadPhase.SENDING)
        if (!saving) note.addAction(0, L("Cancel"), PendingIntent.getBroadcast(applicationContext, id.hashCode(),
                Intent(applicationContext, CancelUploadReceiver::class.java)
                    .setData(Uri.parse("lifedrive://cancel-upload/$account/$jobID"))
                    .putExtra("scope", account).putExtra("job", jobID),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        return note.build()
    }
    private suspend fun report(phase: UploadPhase, progress: Int = 0) {
        setProgress(workDataOf("phase" to phase.name, "percent" to progress, "cancellable" to !saving))
        // Waiting workers do not each post a spinning notification. Only the
        // worker holding the transfer lock is preparing/sending/saving a file.
        if (phase.active) postTransferNotification(applicationContext, id.hashCode(), notification(phase, progress))
    }

    override suspend fun doWork(): Result = withContext(Dispatchers.IO + NodeConnection.BackgroundWork) {
        if (!account.matches(Regex("[a-f0-9]{64}")) || !jobID.matches(Regex("[A-Za-z0-9_-]+"))) return@withContext Result.failure()
        val directory = File(Uploads.queue(applicationContext, account), jobID)
        val metadata = File(directory, ".metadata.json")
        if (!metadata.exists() || File(directory, ".cancelled").exists()) return@withContext Result.success()
        try {
            val held = credential()
            report(UploadPhase.WAITING)
            var uploaded = false
            val finished = withTimeoutOrNull(8 * 60_000L) { Uploads.transferLock.withLock {
                Uploads.jobLock(account, jobID).withLock job@ {
                    // A replaced retry can finish before cancellation reaches it.
                    // Its successor must not reopen a payload already uploaded.
                    if (!metadata.exists() || File(directory, ".cancelled").exists()) return@job
                    File(directory, ".last-error").delete()
                    val job = JSONObject(metadata.readText())
                    filename = job.getString("name")
                    report(UploadPhase.PREPARING)
                    val file = Uploads.preparePayload(applicationContext, directory, job)
                    Uploads.releaseCopiedGrants(applicationContext, account)
                    credential()
                    DriveClient(applicationContext, held).upload(file, job.getString("parent"), checkpointKey = directory.name,
                        validateUpload = { Uploads.checkNotCancelled(applicationContext, account, jobID) },
                        beforeComplete = {
                            Uploads.beginFinalizing(applicationContext, account, jobID, id.toString())
                            saving = true
                            report(UploadPhase.SAVING)
                        }) { done, total ->
                        credential()
                        if (File(directory, ".cancelled").exists()) throw CancellationException("Upload cancelled")
                        report(UploadPhase.SENDING, percent(done, total))
                    }
                    credential()
                    uploaded = true
                    directory.deleteRecursively()
                    applicationContext.contentResolver.notifyChange(android.provider.DocumentsContract.buildRootsUri("${applicationContext.packageName}.documents"), null)
                }
            }; true }
            if (finished == true) Result.success(workDataOf("uploaded" to uploaded)) else Result.retry()
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            val retry = runAttemptCount < 5 && e !is SecurityException && e !is IllegalArgumentException && runCatching { credential() }.isSuccess
            val reason = e.message.orEmpty().take(300)
            // Keep the reason when WorkManager clears transient progress between retries.
            if (directory.exists()) runCatching { File(directory, ".last-error").writeText(reason) }
            setProgress(workDataOf("phase" to if (retry) UploadPhase.RETRYING.name else UploadPhase.STOPPED.name))
            if (retry) Result.retry() else Result.failure()
        } finally {
            Uploads.endFinalizing(account, jobID, id.toString())
            applicationContext.getSystemService(NotificationManager::class.java).cancel(id.hashCode())
        }
    }
}

// Normal WorkManager jobs can start in the background on modern Android.
// Bounded passes yield before Android's time limit and retain server offsets;
// progress notifications do not require starting a foreground service.
internal fun postTransferNotification(context: Context, id: Int, notification: android.app.Notification) {
    if (android.os.Build.VERSION.SDK_INT < 33 || androidx.core.content.ContextCompat.checkSelfPermission(context, android.Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED) {
        context.getSystemService(NotificationManager::class.java).notify(id, notification)
    }
}

/** Notification cancellation uses the same durable removal as the in-app list. */
class CancelUploadReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val credential = IdentityStore(context).load() ?: return
        if (intent.getStringExtra("scope") != credential.scope) return
        val job = intent.getStringExtra("job") ?: return
        if (!job.matches(Regex("[A-Za-z0-9_-]+"))) return
        val pending = goAsync()
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            val requested = try {
                runCatching { Uploads.requestCancellation(context.applicationContext, credential, job) }.getOrNull()
            } finally { pending.finish() }
            // The durable marker is enough to prevent restart. Cleanup can
            // finish separately, or be recovered next launch if Android stops us.
            val result = when (requested) {
                true -> runCatching { Uploads.cleanCancelled(context.applicationContext, credential, job) }.getOrDefault(UploadCancellation.PENDING)
                false -> UploadCancellation.SAVING
                null -> UploadCancellation.PENDING
            }
            val status = when (result) {
                UploadCancellation.CANCELLED -> L("Upload cancelled.")
                UploadCancellation.SAVING -> L("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled.")
                UploadCancellation.PENDING -> L("Cancellation pending. It will retry when you reopen the app.")
            }
            val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val notice = NotificationCompat.Builder(context, "uploads").setSmallIcon(R.drawable.ic_lifedrive)
                .setContentTitle(L("Uploads")).setContentText(status).setStyle(NotificationCompat.BigTextStyle().bigText(status))
                .setContentIntent(open).setAutoCancel(true).build()
            postTransferNotification(context, ("cancel-result-$job").hashCode(), notice)
        }
    }
}
