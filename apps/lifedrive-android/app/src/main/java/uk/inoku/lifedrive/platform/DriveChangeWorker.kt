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
import org.json.JSONArray
import org.json.JSONObject
import uk.inoku.lifedrive.MainActivity
import uk.inoku.lifedrive.R
import uk.inoku.lifedrive.core.*
import java.util.UUID

/**
 * A change to many items -- moving a selection, moving it to Trash, restoring it,
 * deleting it permanently (Empty Trash), or approving every incoming file -- as a
 * foreground job, so it keeps going after LePan leaves the screen. iOS runs the same
 * changes in a continued-processing task. Each item is one node call. The job records
 * how far it got, so a run the system restarts does not repeat calls already made.
 */
object DriveChanges {
    private fun store(c: Context, scope: String) = c.getSharedPreferences("drive-changes-$scope", Context.MODE_PRIVATE)
    internal fun job(c: Context, scope: String, id: String): JSONObject? =
        store(c, scope).getString(id, null)?.let { runCatching { JSONObject(it) }.getOrNull() }
    internal fun save(c: Context, scope: String, row: JSONObject) { store(c, scope).edit().putString(row.getString("id"), row.toString()).commit() }
    internal fun finish(c: Context, scope: String, id: String) { store(c, scope).edit().remove(id).commit() }

    /** [kind] is the action ("Move", "Delete", "Restore", "Delete permanently" or "Approve all");
     *  [calls] are the node operations, one per item, in order. */
    suspend fun enqueue(c: Context, credential: Credential, kind: String, area: String, calls: List<Pair<String, Map<String, String>>>) = withContext(Dispatchers.IO) {
        val id = UUID.randomUUID().toString()
        val row = obj("id" to id, "generation" to ContentReset.generation(c, credential), "kind" to kind, "area" to area, "done" to 0,
            "calls" to JSONArray(calls.map { (op, values) -> obj("op" to op, "values" to JSONObject(values)) }))
        check(store(c, credential.scope).edit().putString(id, row.toString()).commit()) { L("The request could not be completed.") }
        val request = OneTimeWorkRequestBuilder<DriveChangeWorker>().setInputData(workDataOf("scope" to credential.scope, "job" to id))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .addTag(credential.scope).build()
        try {
            WorkManager.getInstance(c).enqueueUniqueWork("drive-changes-${credential.scope}", ExistingWorkPolicy.APPEND_OR_REPLACE, request).result.get()
        } catch (e: Exception) {
            finish(c, credential.scope, id); throw e
        }
    }
}

class DriveChangeWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO + NodeConnection.BackgroundWork) {
        val c = applicationContext
        val account = inputData.getString("scope") ?: return@withContext Result.failure()
        val id = inputData.getString("job") ?: return@withContext Result.failure()
        val credential = IdentityStore(c).load()?.takeIf { it.scope == account } ?: return@withContext Result.failure()
        val row = DriveChanges.job(c, account, id) ?: return@withContext Result.failure()
        val kind = row.getString("kind")
        val area = row.getString("area")
        val calls = row.getJSONArray("calls").let { rows -> (0 until rows.length()).map { rows.getJSONObject(it) } }
        val trashName = if (area == "backups") L("Backup Trash") else L("Files Trash")
        val title = when (kind) { "Move" -> L("Move items"); "Delete" -> L("Move to Trash"); "Restore" -> L("Restore"); "Delete permanently" -> L("Empty Trash"); else -> L("Approve all") }
        val client = DriveClient(c, credential, area)
        val notifications = c.getSystemService(NotificationManager::class.java)
        val notificationID = id.hashCode()
        fun notice(text: String?, done: Int? = null) = NotificationCompat.Builder(c, "drive-changes")
            .setSmallIcon(R.drawable.ic_lifedrive).setContentTitle(title).setContentText(text).setOnlyAlertOnce(true).setOngoing(done != null)
            .setContentIntent(PendingIntent.getActivity(c, notificationID, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .apply { if (done != null) setProgress(calls.size, done, false) }.build()
        notifications.createNotificationChannel(NotificationChannel("drive-changes", L("LifeDrive"), NotificationManager.IMPORTANCE_LOW))
        var done = row.optInt("done")
        var completed = row.optInt("completed")
        var failure: String? = row.optString("failure").ifEmpty { null }
        fun report() {
            val n = calls.size; val s = if (n == 1) "" else "s"
            val message = when (kind) {
                "Move" -> L("{0} of {1} item{2} moved.", completed, n, s)
                "Delete" -> L("{0} of {1} item{2} moved to Trash.", completed, n, s)
                "Restore" -> L("{0} of {1} items restored.", completed, n)
                "Delete permanently" -> if (completed == n) L("Deleted {0} item{1} from {2}.", completed, if (completed == 1) "" else "s", trashName)
                    else L("Deleted {0} of {1} items. The remaining items were not confirmed deleted.", completed, n)
                else -> if (completed == n) L("Approved {0} files.", completed) else L("Approved {0} files. {1} still need your attention.", completed, n - completed)
            } + (failure?.takeIf { completed < n && kind != "Approve all" }?.let { " $it" } ?: "")
            DriveChanges.finish(c, account, id)
            TransferNotices.add(c, account, id, message)
            // One notice per finished job: the in-app one. Only a shortfall also goes to the tray.
            if (completed < calls.size) runCatching { notifications.notify(notificationID xor 0x40000000, notice(message)) }
        }
        try {
            while (done < calls.size) {
                currentCoroutineContext().ensureActive()
                check(IdentityStore(c).load()?.scope == account && ContentReset.generation(c, credential) == row.getLong("generation")) {
                    L("The drive changed. Refresh it before retrying; local files are preserved.")
                }
                setForeground(ForegroundInfo(notificationID, notice(if (kind == "Delete permanently") L("Deleting items from Trash…") else null, done),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC))
                val call = calls[done]
                val values = call.getJSONObject("values").let { v -> v.keys().asSequence().associateWith { v.getString(it) } }
                // One refusal does not stop the rest, as on iOS; the report gives the count.
                try { client.call(call.getString("op"), values); completed++ }
                catch (e: CancellationException) { throw e }
                catch (e: Exception) { failure = e.message }
                done++
                row.put("done", done).put("completed", completed).put("failure", failure.orEmpty()); DriveChanges.save(c, account, row)
            }
            report()
            Result.success()
        } catch (e: CancellationException) {
            // The system stopped the job. WorkManager may run it again from "done";
            // until then nothing is reported as finished.
            throw e
        } catch (e: Exception) {
            failure = e.message
            report()
            Result.success()
        }
    }
}
