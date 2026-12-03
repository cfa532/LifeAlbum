package uk.inoku.lifedrive.platform

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import androidx.core.app.NotificationCompat
import androidx.work.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONObject
import uk.inoku.lifedrive.MainActivity
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.util.UUID

/** Durable, account-scoped completion notices shared by background transfers. */
object TransferNotices {
    val changes = MutableStateFlow(0L)
    private fun store(c: Context, scope: String) = c.getSharedPreferences("transfer-notices-$scope", Context.MODE_PRIVATE)
    fun pending(c: Context, scope: String) = store(c, scope).all.toSortedMap()
    fun add(c: Context, scope: String, id: String, message: String) {
        store(c, scope).edit().putString(id, message).commit(); changes.update { it + 1 }
    }
    fun dismiss(c: Context, scope: String, id: String) { store(c, scope).edit().remove(id).commit(); changes.update { it + 1 } }
}

/** Copies happen on the node; no source bytes pass through the phone. */
object FileCopies {
    val changes = MutableStateFlow(0L)
    private fun store(c: Context, scope: String) = c.getSharedPreferences("file-copies-$scope", Context.MODE_PRIVATE)
    fun jobs(c: Context, scope: String): List<JSONObject> = store(c, scope).all.values.mapNotNull {
        runCatching { JSONObject(it.toString()) }.getOrNull()
    }.sortedBy { it.optLong("created") }
    fun failures(c: Context, scope: String) = c.getSharedPreferences("file-copy-errors-$scope", Context.MODE_PRIVATE)
    fun dismiss(c: Context, scope: String, id: String) { failures(c, scope).edit().remove(id).commit(); changes.update { it + 1 } }
    internal fun save(c: Context, scope: String, row: JSONObject) {
        check(store(c, scope).edit().putString(row.getString("id"), row.toString()).commit()) { L("The request could not be completed.") }
        changes.update { it + 1 }
    }
    /** A conversion's ID says so, which is how its failure notice gets its own title. */
    fun isConversion(id: String) = id.startsWith("convert-")
    /** [convert] orders the node to convert [item] to an MP4 named [name] in [destination] instead of copying it. */
    suspend fun enqueue(c: Context, credential: Credential, item: DriveObject, destination: String, name: String, convert: Boolean = false) = withContext(Dispatchers.IO) {
        validName(name)
        val id = (if (convert) "convert-" else "") + UUID.randomUUID().toString()
        val row = obj("id" to id, "created" to System.currentTimeMillis(), "generation" to ContentReset.generation(c, credential),
            "item" to JSONObject(item.raw.toString()), "area" to item.area, "destination" to destination, "name" to name,
            "current_name" to name, "offset" to 0L, "total" to 0L, "state" to "queued", "convert" to convert)
        save(c, credential.scope, row)
        val request = OneTimeWorkRequestBuilder<FileCopyWorker>().setInputData(workDataOf("scope" to credential.scope, "job" to id))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .addTag(credential.scope).build()
        try {
            // In-Files copies run one after another. A network-drive copy or a video
            // conversion only watches the node's own job, which can take hours, so it
            // waits for no other copy and holds none up.
            val work = WorkManager.getInstance(c)
            if (item.network || convert) work.enqueueUniqueWork("file-copy-${credential.scope}-$id", ExistingWorkPolicy.KEEP, request).result.get()
            else work.enqueueUniqueWork("file-copies-${credential.scope}", ExistingWorkPolicy.APPEND_OR_REPLACE, request).result.get()
        } catch (e: Exception) {
            row.put("state", "failed"); save(c, credential.scope, row); throw e
        }
    }
}

class FileCopyWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO + NodeConnection.BackgroundWork) {
        val c = applicationContext
        val account = inputData.getString("scope") ?: return@withContext Result.failure()
        val id = inputData.getString("job") ?: return@withContext Result.failure()
        val credential = IdentityStore(c).load()?.takeIf { it.scope == account } ?: return@withContext Result.failure()
        val row = FileCopies.jobs(c, account).firstOrNull { it.optString("id") == id } ?: return@withContext Result.failure()
        if (row.optString("state") == "complete") return@withContext Result.success()
        val item = DriveObject(row.getJSONObject("item"), row.getString("area"))
        val destination = row.getString("destination"); val name = row.getString("name")
        val convert = row.optBoolean("convert")
        val client = DriveClient(c, credential, "files")
        val notifications = c.getSystemService(NotificationManager::class.java)
        val notificationID = id.hashCode()
        fun current() {
            check(IdentityStore(c).load()?.scope == account && ContentReset.generation(c, credential) == row.getLong("generation")) {
                L("The drive changed. Refresh it before retrying; local files are preserved.")
            }
        }
        fun notice(text: String, active: Boolean) = NotificationCompat.Builder(c, "file-copies")
            .setSmallIcon(R.drawable.ic_lifedrive).setContentTitle(name).setContentText(text).setOnlyAlertOnce(true).setOngoing(active)
            .setContentIntent(PendingIntent.getActivity(c, notificationID, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .apply { if (active && row.optLong("total") > 0) setProgress(100, (row.optLong("offset").toDouble() / row.getLong("total") * 100).toInt().coerceIn(0, 100), false) }.build()
        suspend fun report(file: String, offset: Long = 0, total: Long = 0) {
            row.put("current_name", file).put("offset", offset).put("total", total); FileCopies.save(c, account, row)
            val text = if (convert) L("Converting {0} to MP4…", item.name) else L("Copying {0} to {1}…", file, destination)
            setForeground(ForegroundInfo(notificationID, notice(text, true), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC))
        }
        suspend fun call(op: String, values: Map<String, String> = emptyMap()): JSONObject {
            currentCoroutineContext().ensureActive(); current()
            val response = client.call(op, values)
            currentCoroutineContext().ensureActive(); current(); return response
        }
        try {
            current()
            notifications.createNotificationChannel(NotificationChannel("file-copies", L("Copy to Files"), NotificationManager.IMPORTANCE_LOW))
            row.put("state", "running"); report(name)
            if (convert) {
                // The node converts the video with its own FFmpeg and saves the MP4
                // beside it. As with a network copy, this worker places the order once,
                // keeps the node's job ID with the row and then only watches; the order
                // carries the row's ID, so a rerun gets the node's existing job.
                var jobID = row.optString("node_job")
                if (jobID.isEmpty()) {
                    jobID = call("video.convert", mapOf("path" to item.path, "operation_id" to id)).optString("job_id")
                    check(jobID.isNotEmpty()) { L("The node refused this request.") }
                    row.put("node_job", jobID); FileCopies.save(c, account, row)
                }
                while (true) {
                    currentCoroutineContext().ensureActive(); current()
                    val status = call("video.convert_status", mapOf("id" to jobID))
                    // Progress is a share of the video's length, kept in thousandths; zero
                    // means waiting for another conversion or a length the node could not read.
                    report(name, (status.optDouble("progress", 0.0) * 1000).toLong().coerceIn(0, 1000), 1000)
                    when (status.optString("state")) {
                        "complete" -> break
                        "failed" -> throw IllegalStateException(status.optString("error").ifEmpty { L("The request could not be completed.") })
                    }
                    delay(3000)
                }
            } else if (!item.network) {
                val source = DriveClient(c, credential, if (item.area == "backups") "files" else item.area)
                val expectation = if (item.raw.has("revision")) mapOf("logical_id" to item.raw.getString("logical_id"), "expected_revision" to item.raw.getString("revision")) else emptyMap()
                // One operation ID per job: when Android runs this worker again, the
                // node answers the repeat from its receipt instead of copying twice.
                source.call(if (item.area == "backups") "backup_copy_to_files" else "object_copy",
                    mapOf("source_path" to item.readPath, "destination_parent" to destination, "name" to name, "operation_id" to "copy-$id") + expectation)
                currentCoroutineContext().ensureActive(); current()
            } else {
                // The node copies the tree itself. This worker places the order once,
                // keeps the node's job ID with the row, and from then on only watches,
                // so a rerun after Android stopped it watches the same copy. The order
                // carries the job's operation ID, so a rerun that never saw the reply
                // gets the node's existing job rather than a second copy.
                var jobID = row.optString("node_job")
                if (jobID.isEmpty()) {
                    check(call("network.list").optBoolean("import_folder")) { L("Upgrade this node before copying files from a network drive.") }
                    jobID = call("network.import_folder", mapOf("id" to item.driveID, "path" to item.path,
                        "destination_parent" to destination, "name" to name, "operation_id" to "copy-$id")).optString("job_id")
                    check(jobID.isNotEmpty()) { L("The node refused this request.") }
                    row.put("node_job", jobID); FileCopies.save(c, account, row)
                }
                while (true) {
                    currentCoroutineContext().ensureActive(); current()
                    val status = call("network.import_status", mapOf("id" to jobID))
                    report(status.optString("current", name), status.optLong("bytes_done"), maxOf(1L, status.optLong("bytes_total")))
                    when (status.optString("state")) {
                        "complete" -> break
                        "failed" -> throw IllegalStateException(status.optString("error").ifEmpty { L("The request could not be completed.") })
                    }
                    delay(3000)
                }
            }
            row.put("state", "complete"); FileCopies.save(c, account, row)
            val message = if (convert) L("Converted to {0}", name) else L("Copied to {0}", destination)
            // One notice per finished copy: the in-app one. Failures below also go to the tray.
            TransferNotices.add(c, account, id, message)
            Result.success()
        } catch (e: Exception) {
            // Android stopped the worker (constraints, quota, process): WorkManager runs
            // it again and it carries on. That is the app's own business, not a failure.
            if (e is CancellationException) throw e
            // A lost connection is not the end of the copy either: the node holds the
            // order, and the rerun repeats or watches it without copying twice.
            if (NodeConnection.connectionFailure(e)) {
                row.put("state", "queued"); FileCopies.save(c, account, row)
                return@withContext Result.retry()
            }
            val failure = e.message ?: L("The request could not be completed.")
            row.put("state", "failed"); FileCopies.save(c, account, row)
            FileCopies.failures(c, account).edit().putString(id, "$name\n$failure").commit(); FileCopies.changes.update { it + 1 }
            runCatching { notifications.notify(notificationID xor 0x40000000, notice(failure, false)) }
            Result.success() // A failed copy must not cancel later queued copies.
        }
    }
}
