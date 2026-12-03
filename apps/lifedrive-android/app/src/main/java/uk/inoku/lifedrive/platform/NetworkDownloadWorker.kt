package uk.inoku.lifedrive.platform

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.work.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.ConcurrentHashMap
import org.json.JSONObject
import uk.inoku.lifedrive.MainActivity
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.util.UUID

/** One durable queue for Files, synced files and network drives. */
object NetworkDownloads {
    internal val guard = Any()
    private val locks = ConcurrentHashMap<String, Mutex>()
    internal fun lock(scope: String, id: String) = locks.getOrPut("$scope:$id") { Mutex() }
    val changes = MutableStateFlow(0L)
    private const val CHANNEL = "network-downloads"
    fun failures(context: Context, scope: String) = context.getSharedPreferences("download-errors-$scope", Context.MODE_PRIVATE)
    internal fun destinations(context: Context) = context.getSharedPreferences("download-destinations", Context.MODE_PRIVATE)
    private fun store(context: Context, scope: String) = context.getSharedPreferences("download-jobs-$scope", Context.MODE_PRIVATE)
    fun jobs(context: Context, scope: String): List<JSONObject> = synchronized(guard) {
        store(context, scope).all.values.mapNotNull { value -> runCatching { JSONObject(value as String) }.getOrNull() }
            .filter { it.optString("state") != "cancelled" }.sortedBy { it.optLong("created") }
    }
    internal fun job(context: Context, scope: String, id: String): JSONObject? = synchronized(guard) {
        store(context, scope).getString(id, null)?.let(::JSONObject)
    }
    internal fun update(context: Context, scope: String, id: String, change: (JSONObject) -> Unit) = synchronized(guard) {
        val job = job(context, scope, id) ?: throw CancellationException()
        change(job)
        check(store(context, scope).edit().putString(id, job.toString()).commit()) { L("The request could not be completed.") }
        changes.update { it + 1 }
    }
    fun dismiss(context: Context, scope: String, id: String) {
        failures(context, scope).edit().remove(id).commit()
        changes.update { it + 1 }
    }
    internal fun failed(context: Context, scope: String, id: String, name: String, failure: String) {
        failures(context, scope).edit().putString(id, "$name\n$failure").commit()
        changes.update { it + 1 }
    }
    private fun workName(scope: String, job: String) = "download-$scope-$job"
    private fun schedule(context: Context, scope: String, job: JSONObject) {
        val request = OneTimeWorkRequestBuilder<NetworkDownloadWorker>()
            .setInputData(workDataOf("scope" to scope, "job" to job.getString("id")))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .addTag(scope).addTag("network-downloads").build()
        WorkManager.getInstance(context).enqueueUniqueWork(workName(scope, job.getString("id")), ExistingWorkPolicy.KEEP, request).result.get()
    }
    suspend fun recover(context: Context, scope: String) = withContext(Dispatchers.IO) {
        jobs(context, scope).filter { it.optString("state") in listOf("queued", "running") }.forEach { schedule(context, scope, it) }
    }
    suspend fun enqueue(context: Context, credential: Credential, item: DriveObject) = withContext(Dispatchers.IO) {
        val id = UUID.randomUUID().toString()
        try {
            check(!item.folder)
            val existing = jobs(context, credential.scope).firstOrNull { row ->
                val source = row.getJSONObject("item")
                row.optString("area") == item.area && source.optString("path") == item.path &&
                    source.optString("content_id") == item.cid && row.optBoolean("toDevice") && row.optString("state") != "complete"
            }
            if (existing != null) {
                if (existing.optString("state") in listOf("paused", "failed")) resume(context, credential.scope, existing.getString("id"))
                return@withContext true
            }
            val raw = JSONObject(item.raw.toString())
            val job = obj("id" to id, "created" to System.currentTimeMillis(), "item" to raw, "area" to item.area,
                "generation" to ContentReset.generation(context, credential), "offset" to 0L, "state" to "queued", "toDevice" to true)
            check(store(context, credential.scope).edit().putString(id, job.toString()).commit()) { L("The request could not be completed.") }
            changes.update { it + 1 }
            schedule(context, credential.scope, job)
            true
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            failed(context, credential.scope, id, item.name, e.message ?: L("The request could not be completed.")); false
        }
    }
    suspend fun resume(context: Context, scope: String, id: String) = withContext(Dispatchers.IO) {
        update(context, scope, id) { row ->
            check(row.optString("state") in listOf("paused", "failed"))
            row.put("state", "queued")
        }
        dismiss(context, scope, id)
        schedule(context, scope, job(context, scope, id)!!)
    }
    suspend fun control(context: Context, scope: String, id: String, cancel: Boolean) = withContext(Dispatchers.IO) {
        synchronized(guard) {
            val row = job(context, scope, id) ?: return@synchronized
            if (row.optString("state") == "complete") return@synchronized
            update(context, scope, id) { it.put("state", if (cancel) "cancelled" else "paused") }
            if (cancel) discardPending(context, id)
        }
        WorkManager.getInstance(context).cancelUniqueWork(workName(scope, id)).result.get()
        if (cancel) dismiss(context, scope, id)
    }
    internal fun discardPending(context: Context, id: String) {
        destinations(context).getString(id, null)?.let { address -> runCatching {
            val uri = Uri.parse(address)
            val pending = context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.IS_PENDING), null, null, null)?.use {
                it.moveToFirst() && it.getInt(0) == 1
            } ?: false
            if (pending) context.contentResolver.delete(uri, null, null)
        } }
        destinations(context).edit().remove(id).commit()
    }
    internal fun notification(context: Context, scope: String, id: String, name: String, status: String, progress: Int? = null) =
        NotificationCompat.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_lifedrive).setContentTitle(name).setContentText(status)
            .setContentIntent(PendingIntent.getActivity(context, id.hashCode(), Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .setOnlyAlertOnce(true).setOngoing(progress != null)
            .apply {
                if (progress != null) {
                    setProgress(100, progress, false)
                    val intent = Intent(context, DownloadControlReceiver::class.java)
                        .setData(Uri.parse("lifedrive://cancel-download/$id")).putExtra("scope", scope).putExtra("job", id)
                    addAction(android.R.drawable.ic_menu_close_clear_cancel, L("Cancel"), PendingIntent.getBroadcast(context,
                        id.hashCode(), intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
                }
            }.build()
    internal fun channel(context: Context) {
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, L("Download"), NotificationManager.IMPORTANCE_LOW))
    }
}

class DownloadControlReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val scope = intent.getStringExtra("scope") ?: return
        val job = intent.getStringExtra("job") ?: return
        val pending = goAsync()
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try { NetworkDownloads.control(context, scope, job, cancel = true) } finally { pending.finish() }
        }
    }
}

class NetworkDownloadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val account = inputData.getString("scope") ?: return Result.failure()
        val job = inputData.getString("job") ?: id.toString()
        return NetworkDownloads.lock(account, job).withLock { download() }
    }
    private suspend fun download(): Result = withContext(Dispatchers.IO + NodeConnection.BackgroundWork) {
        val context = applicationContext
        val account = inputData.getString("scope") ?: return@withContext Result.failure()
        val credential = IdentityStore(context).load()?.takeIf { it.scope == account } ?: return@withContext Result.failure()
        val job = inputData.getString("job") ?: id.toString()
        // Retain compatibility with work queued by the first network-only build.
        var record = NetworkDownloads.job(context, account, job)
        if (record == null && inputData.getString("item") != null) {
            val item = DriveObject(JSONObject(inputData.getString("item")!!), inputData.getString("area")!!)
            NetworkDownloads.discardPending(context, job)
            NetworkDownloads.enqueue(context, credential, item)
            return@withContext Result.success()
        }
        record ?: return@withContext Result.failure()
        val item = DriveObject(record.getJSONObject("item"), record.getString("area"))
        val destinations = NetworkDownloads.destinations(context)
        var destination = destinations.getString(job, null)?.let(Uri::parse)
        val notifications = context.getSystemService(NotificationManager::class.java)
        val notificationID = job.hashCode()
        val expectedGeneration = record.getLong("generation")
        fun current() {
            val state = NetworkDownloads.job(context, account, job)?.optString("state")
            if (state in listOf(null, "paused", "cancelled")) throw CancellationException()
            check(IdentityStore(context).load()?.scope == account && ContentReset.generation(context, credential) == expectedGeneration) {
                L("The drive changed. Refresh it before retrying; local files are preserved.")
            }
        }
        try {
            current()
            NetworkDownloads.channel(context)
            NetworkDownloads.update(context, account, job) { current(); it.put("state", "running") }
            var offset = record.optLong("offset")
            check(offset in 0..item.size)
            suspend fun report() {
                val percent = if (item.size <= 0) 100 else (offset.toDouble() / item.size * 100).toInt().coerceIn(0, 100)
                setForeground(ForegroundInfo(notificationID, NetworkDownloads.notification(context, account, job, item.name,
                    L("Downloading {0} · {1}%", item.name, percent), percent), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC))
            }
            report()
            destination?.let { old ->
                val published = context.contentResolver.query(old, arrayOf(MediaStore.MediaColumns.IS_PENDING), null, null, null)?.use {
                    it.moveToFirst() && it.getInt(0) == 0
                } ?: false
                if (published) {
                    NetworkDownloads.update(context, account, job) { it.put("state", "complete").put("offset", item.size) }
                    return@withContext Result.success()
                }
            }
            if (destination == null) {
                check(offset == 0L) { L("Could not keep the downloaded file") }
                val video = !record.optBoolean("toDevice") && item.mime.startsWith("video/")
                val image = !record.optBoolean("toDevice") && item.mime.startsWith("image/")
                val collection = if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else if (image) MediaStore.Images.Media.EXTERNAL_CONTENT_URI else MediaStore.Downloads.EXTERNAL_CONTENT_URI
                val directory = if (video) Environment.DIRECTORY_MOVIES else if (image) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS
                destination = context.contentResolver.insert(collection, ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, validName(item.name)); put(MediaStore.MediaColumns.MIME_TYPE, item.mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "$directory/LifeDrive"); put(MediaStore.MediaColumns.IS_PENDING, 1)
                }) ?: error(L("Android could not open the destination"))
                check(destinations.edit().putString(job, destination.toString()).commit()) { L("The request could not be completed.") }
            }
            val uri = destination
            val client = DriveClient(context, credential, item.area)
            val reader = if (item.network) NetworkMedia.reader(context, credential, item, retain = false) else client.ranges(item)
            val descriptor = context.contentResolver.openFileDescriptor(uri, "rw") ?: error(L("Android could not open the destination"))
            ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
                check(output.channel.size() >= offset) { L("Could not keep the downloaded file") }
                output.channel.truncate(offset); output.channel.position(offset)
                var lastReport = 0L
                while (offset < item.size) {
                    currentCoroutineContext().ensureActive(); current()
                    val count = minOf(item.size - offset, if (item.network) minOf(NetworkMedia.maxRead, 1024 * 1024).toLong() else 1024 * 1024L).toInt()
                    val bytes = reader(offset, count)
                    currentCoroutineContext().ensureActive(); current()
                    check(bytes.isNotEmpty() && bytes.size <= count) { L("The file changed. Refresh the folder and download again.") }
                    output.write(bytes); output.fd.sync(); offset += bytes.size
                    NetworkDownloads.update(context, account, job) { it.put("offset", offset) }
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (now - lastReport >= 1000 || offset == item.size) { lastReport = now; report() }
                }
            }
            currentCoroutineContext().ensureActive()
            synchronized(NetworkDownloads.guard) {
                current()
                check(context.contentResolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null) == 1) {
                    L("Android could not finish saving")
                }
                NetworkDownloads.update(context, account, job) { it.put("state", "complete") }
            }
            val saved = if (record.optBoolean("toDevice")) L("Saved {0} to {1}", item.name, "Downloads/LifeDrive") else L("Saved {0}", item.name)
            // One notice per finished download: the in-app one. Failures below also go to the tray.
            TransferNotices.add(context, account, job, saved)
            Result.success()
        } catch (e: CancellationException) {
            if (NetworkDownloads.job(context, account, job)?.optString("state") == "cancelled") NetworkDownloads.discardPending(context, job)
            // Constraints/process interruption retain the durable prefix. Pause and
            // explicit Cancel are recorded before stopping WorkManager.
            throw e
        } catch (e: Exception) {
            if (NetworkDownloads.job(context, account, job)?.optString("state") == "cancelled") {
                NetworkDownloads.discardPending(context, job); return@withContext Result.failure()
            }
            if (NetworkDownloads.job(context, account, job)?.optString("state") == "paused") return@withContext Result.failure()
            // A lost connection is not the end of the download: the durable prefix stays and
            // WorkManager runs the job again with backoff, as it does after its own interruptions.
            if (NodeConnection.connectionFailure(e)) {
                NetworkDownloads.update(context, account, job) { it.put("state", "queued") }
                return@withContext Result.retry()
            }
            val failure = e.message ?: L("The request could not be completed.")
            NetworkDownloads.update(context, account, job) { it.put("state", "failed") }
            NetworkDownloads.failed(context, account, job, item.name, failure)
            runCatching { notifications.notify(notificationID xor 0x40000000,
                NetworkDownloads.notification(context, account, job, item.name, failure)) }
            Result.failure()
        }
    }
}
