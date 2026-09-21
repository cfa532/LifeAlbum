package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.app.NotificationCompat
import androidx.work.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import uk.inoku.lifedrive.MainActivity
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.io.File
import java.util.concurrent.TimeUnit

object Uploads {
    private val queueLock = Mutex()
    internal val transferLock = Mutex()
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

    // Every queued job restarts when LifeDrive comes to the foreground, as on iOS,
    // including jobs that were paused or exhausted their retries. A failed job
    // waiting in backoff gets a fresh attempt; active and newly queued work stays.
    suspend fun resume(context: Context, credential: Credential) = withContext(Dispatchers.IO) {
        queueLock.withLock {
            val manager = WorkManager.getInstance(context)
            for (directory in queue(context, credential.scope).listFiles().orEmpty().sortedBy { it.lastModified() }) {
                if (!File(directory, ".metadata.json").exists()) continue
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

    private fun notification(status: String, progress: Int): android.app.Notification {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("uploads", L("LifeDrive uploads"), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(applicationContext, 0, Intent(applicationContext, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val note = NotificationCompat.Builder(applicationContext, "uploads").setSmallIcon(R.drawable.ic_lifedrive)
            .setContentTitle("${L("LifeDrive")} · ${L("Uploads")}").setContentText(status).setContentIntent(open)
            .setOngoing(true).setOnlyAlertOnce(true).setProgress(100, progress, progress == 0)
            .addAction(0, L("Pause"), WorkManager.getInstance(applicationContext).createCancelPendingIntent(id)).build()
        return note
    }
    private suspend fun report(status: String, progress: Int = 0) {
        setProgress(workDataOf("status" to status))
        postTransferNotification(applicationContext, id.hashCode(), notification(status, progress))
    }

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        if (!account.matches(Regex("[a-f0-9]{64}")) || !jobID.matches(Regex("[A-Za-z0-9_-]+"))) return@withContext Result.failure()
        val directory = File(Uploads.queue(applicationContext, account), jobID)
        val metadata = File(directory, ".metadata.json")
        if (!metadata.exists()) return@withContext Result.success()
        try {
            val held = credential()
            report(L("Waiting to upload…"))
            val finished = withTimeoutOrNull(8 * 60_000L) { Uploads.transferLock.withLock {
                // A replaced retry can finish before cancellation reaches it.
                // Its successor must not reopen a payload already uploaded.
                if (!metadata.exists()) return@withLock
                File(directory, ".last-error").delete()
                val job = JSONObject(metadata.readText())
                report("Preparing ${job.getString("name")}…")
                val file = Uploads.preparePayload(applicationContext, directory, job)
                Uploads.releaseCopiedGrants(applicationContext, account)
                credential()
                DriveClient(applicationContext, held).upload(file, job.getString("parent"), checkpointKey = directory.name) { done, total ->
                    credential()
                    report(if (done == total) "Saving ${file.name}…" else L("Uploading {0} · {1}%", file.name, percent(done, total)), percent(done, total))
                }
                credential()
                directory.deleteRecursively()
                applicationContext.contentResolver.notifyChange(android.provider.DocumentsContract.buildRootsUri("${applicationContext.packageName}.documents"), null)
            }; true }
            if (finished == true) Result.success() else Result.retry()
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            val retry = runAttemptCount < 5 && e !is SecurityException && e !is IllegalArgumentException && runCatching { credential() }.isSuccess
            val reason = e.message.orEmpty().take(300)
            val status = if (retry) L("Retrying upload automatically. {0}", reason) else L("Upload stopped. It retries when you next open LifeDrive. {0}", reason)
            // Keep the reason when WorkManager clears transient progress between retries.
            if (directory.exists()) runCatching { File(directory, ".last-error").writeText(reason) }
            setProgress(workDataOf("status" to status))
            if (retry) Result.retry() else Result.failure(workDataOf("status" to status))
        } finally { applicationContext.getSystemService(NotificationManager::class.java).cancel(id.hashCode()) }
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
