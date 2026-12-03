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
    suspend fun enqueue(c: Context, credential: Credential, item: DriveObject, destination: String, name: String) = withContext(Dispatchers.IO) {
        validName(name)
        val id = UUID.randomUUID().toString()
        val row = obj("id" to id, "created" to System.currentTimeMillis(), "generation" to ContentReset.generation(c, credential),
            "item" to JSONObject(item.raw.toString()), "area" to item.area, "destination" to destination, "name" to name,
            "current_name" to name, "offset" to 0L, "total" to 0L, "state" to "queued")
        save(c, credential.scope, row)
        val request = OneTimeWorkRequestBuilder<FileCopyWorker>().setInputData(workDataOf("scope" to credential.scope, "job" to id))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .addTag(credential.scope).build()
        try {
            WorkManager.getInstance(c).enqueueUniqueWork("file-copies-${credential.scope}", ExistingWorkPolicy.APPEND_OR_REPLACE, request).result.get()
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
            setForeground(ForegroundInfo(notificationID, notice(L("Copying {0} to {1}…", file, destination), true), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC))
        }
        suspend fun call(op: String, values: Map<String, String> = emptyMap()): JSONObject {
            currentCoroutineContext().ensureActive(); current()
            val response = client.call(op, values)
            currentCoroutineContext().ensureActive(); current(); return response
        }
        var uploadID: String? = null
        try {
            current()
            notifications.createNotificationChannel(NotificationChannel("file-copies", L("Copy to Files"), NotificationManager.IMPORTANCE_LOW))
            row.put("state", "running"); report(name)
            if (!item.network) {
                val source = DriveClient(c, credential, if (item.area == "backups") "files" else item.area)
                val expectation = if (item.raw.has("revision")) mapOf("logical_id" to item.raw.getString("logical_id"), "expected_revision" to item.raw.getString("revision")) else emptyMap()
                source.call(if (item.area == "backups") "backup_copy_to_files" else "object_copy",
                    mapOf("source_path" to item.readPath, "destination_parent" to destination, "name" to name) + expectation)
                currentCoroutineContext().ensureActive(); current()
            } else {
                val capabilities = call("network.list")
                check(capabilities.optBoolean("import_to_files")) { L("Upgrade this node before copying files from a network drive.") }
                if (capabilities.optBoolean("import_folder")) {
                    // The node copies the tree itself; this worker only watches,
                    // so the copy continues even if Android stops the app.
                    val begun = call("network.import_folder", mapOf("id" to item.driveID, "path" to item.path,
                        "destination_parent" to destination, "name" to name))
                    val jobID = begun.optString("job_id")
                    check(jobID.isNotEmpty()) { L("The node refused this request.") }
                    report(name)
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
                } else {
                val occupied = client.list().map { it.path }.toMutableSet(); current()
                val visited = mutableSetOf<String>()
                suspend fun copy(source: DriveObject, parent: String, targetName: String, depth: Int) {
                    currentCoroutineContext().ensureActive(); current(); validName(targetName)
                    check(depth <= 128) { "Network folder nesting is too deep" }
                    val target = childOf(parent, targetName)
                    check(occupied.add(target)) { L("An item with that name already exists in the destination folder.") }
                    if (source.folder) {
                        check(visited.add(source.path)) { "Repeated network folder" }; report(source.name)
                        val children = call("network.browse", mapOf("id" to source.driveID, "path" to source.path)).rows("entries").map { networkEntry(source.driveID, it) }
                        val made = call("folder_create", mapOf("parent_path" to parent, "name" to targetName))
                        check(made.has("object") && made.optBoolean("changed", true)) { L("An item with that name already exists in the destination folder.") }
                        for (child in children) { check(child.parent == source.path) { "Invalid network path" }; copy(child, target, child.name, depth + 1) }
                    } else {
                        report(source.name, 0, source.size)
                        val begun = call("network.import", mapOf("id" to source.driveID, "path" to source.path, "version" to source.cid,
                            "size" to source.size.toString(), "destination_parent" to parent, "name" to targetName))
                        uploadID = begun.optString("upload_id").also { check(it.isNotEmpty()) { L("The node refused this request.") } }
                        while (true) {
                            val result = call("network.import_step", mapOf("upload_id" to uploadID!!))
                            report(source.name, result.optLong("next_offset").coerceIn(0, source.size), source.size)
                            if (result.optString("storage_state") == "committed" && result.optJSONObject("object")?.optString("content_id").orEmpty().isNotEmpty()) break
                            if (result.optString("storage_state") != "receiving") delay(1000)
                        }
                        uploadID = null
                    }
                }
                copy(item, destination, name, 0)
                }
            }
            row.put("state", "complete"); FileCopies.save(c, account, row)
            val message = L("Copied to {0}", destination)
            // One notice per finished copy: the in-app one. Failures below also go to the tray.
            TransferNotices.add(c, account, id, message)
            Result.success()
        } catch (e: Exception) {
            uploadID?.let { upload -> withContext(NonCancellable) {
                if (IdentityStore(c).load()?.scope == account && ContentReset.generation(c, credential) == row.getLong("generation")) runCatching { client.call("upload_abort", mapOf("upload_id" to upload)) }
            } }
            val failure = if (e is CancellationException) L("Copying was interrupted. Try Copy to Files again.") else e.message ?: L("The request could not be completed.")
            row.put("state", "failed"); FileCopies.save(c, account, row)
            FileCopies.failures(c, account).edit().putString(id, "$name\n$failure").commit(); FileCopies.changes.update { it + 1 }
            runCatching { notifications.notify(notificationID xor 0x40000000, notice(failure, false)) }
            if (e is CancellationException) throw e
            Result.success() // A failed copy must not cancel later queued copies.
        }
    }
}
