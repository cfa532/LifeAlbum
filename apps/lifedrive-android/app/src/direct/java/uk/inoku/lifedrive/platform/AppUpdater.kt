package uk.inoku.lifedrive.platform

import android.app.DownloadManager
import android.content.Context
import android.net.Uri
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import uk.inoku.lifedrive.BuildConfig
import uk.inoku.lifedrive.core.*

/** Tweet-style update discovery and persistent downloading for direct builds. */
class AppUpdater(private val model: AppModel) {
    val supported = true
    var checking by mutableStateOf(false); private set
    var downloading by mutableStateOf(false); private set
    var progress by mutableFloatStateOf(0f); private set
    var available by mutableStateOf<AppUpdateRelease?>(null); private set
    var status by mutableStateOf<String?>(null); private set
    private var dismissedVersion = 0
    private var watcher: Job? = null

    init {
        UpdateDownloadState.clearIfAppWasUpgraded(model.context)
        UpdateDownloadState.trackedID(model.context).takeIf { it != -1L }?.let {
            downloading = true
            observe(it)
        }
    }

    fun check() {
        val credential = model.identity ?: run { available = null; return }
        if (credential.transport !in listOf("leither", "legacy")) { clear(); return }
        if (checking || downloading) return
        checking = true
        model.work(reportFailure = false) {
            try {
                val origin = HouseholdClient(credential, model.context).resolver.current()
                val info = withContext(Dispatchers.IO) {
                    Http.run(origin, "android_update_info", onResponse = { NodeConnection.responded(credential.scope) })
                }
                if (model.identity?.scope != credential.scope) return@work
                val release = info.takeIf { it.optBoolean("enabled") }?.let {
                    val code = it.optLong("version_code")
                    val name = it.optString("version_name")
                    val packageID = it.optString("package_id")
                    val bytes = it.optLong("size")
                    val digest = it.optString("sha256").lowercase()
                    val mission = it.optString("mission")
                    check(code in 1..Int.MAX_VALUE && name.isNotBlank() && name.length <= 64)
                    check(packageID.matches(Regex("[A-Za-z0-9_-]{27}")))
                    check(bytes in 1..MAX_PACKAGE_BYTES && digest.matches(Regex("[a-f0-9]{64}")))
                    check(mission in listOf("minor", "major", "critical"))
                    if (code <= BuildConfig.VERSION_CODE) null else {
                        val providers = withContext(Dispatchers.IO) {
                            Http.run(origin, "android_update_providers", mapOf("package_id" to packageID))
                        }.optJSONArray("providers")
                        val downloadURL = (0 until (providers?.length() ?: 0)).asSequence()
                            .mapNotNull { providers?.optString(it)?.let { address -> packageURL(address, packageID) } }
                            .firstOrNull() ?: error(L("No server is currently providing the update package."))
                        AppUpdateRelease(code.toInt(), name, packageID, bytes, digest, mission, downloadURL)
                    }
                }
                available = release?.takeIf { it.versionCode != dismissedVersion }
                status = null
            } catch (error: CancellationException) { throw error }
            catch (_: Exception) {
                // Like Tweet, update discovery is best-effort and never blocks startup.
                available = null
            } finally { checking = false }
        }
    }

    fun dismiss() {
        dismissedVersion = available?.versionCode ?: dismissedVersion
        available = null
    }

    fun startDownload(context: Context) {
        val release = available ?: return
        if (downloading) return
        try {
            val id = UpdateDownloadState.enqueue(context, release)
            available = null; status = L("Downloading update…"); progress = 0f; downloading = true
            observe(id)
        } catch (error: Exception) {
            status = error.message ?: L("The update download could not be started.")
        }
    }

    fun installCompletedUpdate(context: Context, fromForeground: Boolean) {
        try {
            if (UpdateDownloadState.installCompleted(context, fromForeground)) {
                downloading = false; progress = 1f; available = null
                status = L("Update downloaded. Complete the installation in Android.")
            }
        } catch (error: Exception) {
            UpdateDownloadState.discard(context)
            downloading = false; progress = 0f
            status = error.message ?: L("The downloaded update could not be installed.")
        }
    }

    fun clear() {
        available = null; status = null
    }

    private fun observe(downloadID: Long) {
        watcher?.cancel()
        watcher = model.scope.launch {
            while (isActive) {
                val snapshot = withContext(Dispatchers.IO) { UpdateDownloadState.snapshot(model.context, downloadID) }
                progress = snapshot.progress
                when (snapshot.status) {
                    DownloadManager.STATUS_SUCCESSFUL -> {
                        UpdateDownloadState.markCompleted(model.context, downloadID)
                        downloading = false
                        installCompletedUpdate(model.context, fromForeground = false)
                        return@launch
                    }
                    DownloadManager.STATUS_FAILED -> {
                        UpdateDownloadState.discard(model.context)
                        downloading = false; progress = 0f
                        status = L("The update download failed.")
                        return@launch
                    }
                    UpdateDownloadState.MISSING -> {
                        UpdateDownloadState.discard(model.context)
                        downloading = false; progress = 0f
                        return@launch
                    }
                }
                delay(1_000)
            }
        }
    }

    private fun packageURL(address: String, packageID: String): String? {
        val base = if (address.startsWith("http://") || address.startsWith("https://")) address else "http://$address"
        val uri = Uri.parse(base)
        if (uri.scheme !in listOf("http", "https") || uri.host == null || uri.userInfo != null || uri.query != null || uri.fragment != null || uri.path.orEmpty() !in listOf("", "/")) return null
        return base.trimEnd('/') + "/mm/$packageID"
    }

    companion object { private const val MAX_PACKAGE_BYTES = 512L * 1024L * 1024L }
}
