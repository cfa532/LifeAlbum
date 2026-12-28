package uk.inoku.lifedrive.core

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.provider.DocumentsContract
import androidx.compose.runtime.*
import androidx.work.WorkManager
import androidx.work.WorkInfo
import uk.inoku.lifedrive.platform.Uploads
import uk.inoku.lifedrive.platform.Backups
import uk.inoku.lifedrive.platform.AppUpdater
import uk.inoku.lifedrive.platform.FileCopies
import uk.inoku.lifedrive.platform.DriveChanges
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** Retains only file metadata across Activity recreation, never a View or bitmap. */
class MediaPreviewSession(items: List<DriveObject>, initialPage: Int,
                          /** The list's ticked items while it is selecting; null otherwise. */
                          val chosen: MutableState<Set<String>>? = null) {
    private val originalItems = items.toList()
    var items by mutableStateOf(originalItems)
        private set
    var page by mutableIntStateOf(initialPage)
    var message by mutableStateOf<String?>(null)

    /** False means there is no following item and the viewer should close. */
    fun removeOptimistically(item: DriveObject): Boolean {
        val position = items.indexOfFirst { it.id == item.id }
        if (position < 0 || position == items.lastIndex) return false
        page = position
        items = items.filterNot { it.id == item.id }
        return true
    }

    fun restore(item: DriveObject) {
        if (items.any { it.id == item.id }) return
        val currentID = items.getOrNull(page)?.id
        val retained = items.map { it.id }.toSet() + item.id
        val restored = originalItems.filter { it.id in retained }
        page = restored.indexOfFirst { it.id == currentID }.coerceAtLeast(0)
        items = restored
    }
}

data class FileSort(val field: String, val ascending: Boolean)

class AppModel(val context: Context) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val store = IdentityStore(context)
    val appUpdater = AppUpdater(this)
    val preferences = context.getSharedPreferences("display", Context.MODE_PRIVATE)
    var identity by mutableStateOf<Credential?>(null); private set
    var weChatVisible by mutableStateOf(false); private set
    /** The user's WeChat backup shows on every client they pair; this phone's switch only
     *  shows the setup (and adds the guides) before the first backup. The ingester writes
     *  /WeChat/status.json after each backup; the archive files themselves sit too deep
     *  for the capped backup listing. */
    val hasWeChatArchive get() = backups.any { !it.folder && it.path == "/WeChat/status.json" }
    val weChatShown get() = weChatVisible || hasWeChatArchive
    var lineVisible by mutableStateOf(false); private set
    /** LINE is a Tier-2 chat archive pushed by the computer; this phone's switch
     *  only reveals it in Synced before the first backup. The ingester writes
     *  /LINE/status.json after each backup, as for WeChat. */
    val hasLineArchive get() = backups.any { !it.folder && it.path == "/LINE/status.json" }
    val lineShown get() = lineVisible || hasLineArchive
    var objects by mutableStateOf<List<DriveObject>>(emptyList()); private set
    var backups by mutableStateOf<List<DriveObject>>(emptyList()); private set
    var trash by mutableStateOf<List<DriveObject>>(emptyList()); private set
    var backupTrash by mutableStateOf<List<DriveObject>>(emptyList()); private set
    var devices by mutableStateOf<List<JSONObject>>(emptyList()); private set
    var pendingDevices by mutableStateOf<List<JSONObject>>(emptyList()); private set
    var members by mutableStateOf<List<JSONObject>>(emptyList()); private set
    var shares by mutableStateOf<List<JSONObject>>(emptyList()); private set
    /** When the links last came from the node; reopening Sharing within 30 seconds does not ask again, as on iOS. */
    private var sharesCheckedAt = 0L
    val sharesCheckedRecently get() = sharesCheckedAt != 0L && android.os.SystemClock.elapsedRealtime() - sharesCheckedAt < 30_000
    var deliveries by mutableStateOf<List<JSONObject>>(emptyList()); private set
    /** Conversions the node accepted and then failed, kept by the node until the person dismisses each. */
    var conversionFailures by mutableStateOf<List<JSONObject>>(emptyList()); private set
    var profile by mutableStateOf(JSONObject()); private set
    var storage by mutableStateOf<JSONObject?>(null); private set
    private var storageRefreshJob: Job? = null
    var serverVersion by mutableStateOf(""); private set
    /** Leither's name for the node, shown in place of its ID. */
    var nodeName by mutableStateOf(""); private set
    val nodeLabel: String? get() = identity?.let { nodeName.ifEmpty { it.node } }
    var message by mutableStateOf<String?>(null)
    var toast by mutableStateOf<String?>(null)
    var busy by mutableStateOf(false); private set
    var clearingCache by mutableStateOf(false); private set

    fun clearCache() {
        if (clearingCache) return
        clearingCache = true
        ChatPageCache.invalidate()
        work {
            try {
                val cleared = withContext(Dispatchers.IO) {
                    // Evaluate every store even if one removal fails.
                    listOf(CoverCache.clear(context), TextPeek.clear(context), MediaLocalFiles.clear(context), NetworkContentCache.clear(context), ChatPageCache.clearFiles(context)).all { it }
                }
                NetworkMedia.clearUnavailable()
                check(cleared) { L("Some cached files could not be removed. Try again.") }
                toast = L("Cache cleared.")
            } finally { clearingCache = false }
        }
    }

    var refreshing by mutableStateOf(false); private set
    /** Linked network drives (read-only SMB shares reached through the node), newest first. */
    var networkDrives by mutableStateOf<List<NetworkDrive>>(emptyList()); private set
    private var networkJob: Job? = null
    var pairing by mutableStateOf(false)
    var verificationCode by mutableStateOf(""); private set
    /** Set by a completed pairing: open Auto sync once and ask to sync photos and videos. */
    var offerPhotoSync by mutableStateOf(false)
    /** The name last typed on the pairing screen, so a retry or a later pairing starts from it. */
    val pairingName: String get() = preferences.getString("pairing-name", null)?.takeIf { it.isNotBlank() } ?: DEFAULT_PAIRING_USER_NAME
    var transfer by mutableStateOf(""); private set
    val uploadStatus: String get() = uploadItems.maxByOrNull { it.phase.priority }
        ?.let { "${it.name} · ${it.status}" }.orEmpty()
    var uploadsRunning by mutableStateOf(false); private set
    val uploadsNeedRetry: Boolean get() = uploadItems.any { it.phase == UploadPhase.STOPPED || it.phase == UploadPhase.RETRYING }
    var uploadItems by mutableStateOf<List<UploadItem>>(emptyList()); private set
    private var uploadObserver: Job? = null
    private var deviceNameRevision = 0
    private val renamingDevices = mutableSetOf<String>()
    var backupsRunning by mutableStateOf(false); private set
    var refreshingBackups by mutableStateOf(false); private set
    private var backupObserver: Job? = null
    private var backupRefreshJob: Job? = null
    private var backupChangeJob: Job? = null
    private var backupPreferences: SharedPreferences? = null
    private var backupPreferenceListener: SharedPreferences.OnSharedPreferenceChangeListener? = null
    private var hasBackupListing = false
    private var backupCatalogToken = ""
    private var refreshBackupsAgain = false
    private var refreshBackupsAgainVisible = false
    var incomingLink by mutableStateOf<Uri?>(null)
    var mediaPreview by mutableStateOf<MediaPreviewSession?>(null); private set
    var mediaReturnTarget by mutableStateOf<String?>(null); private set
    fun openPreview(item: DriveObject, siblings: List<DriveObject>, chosen: MutableState<Set<String>>? = null) {
        val items = siblings.takeIf { it.any { entry -> entry.id == item.id } }?.toList() ?: listOf(item)
        mediaReturnTarget = null
        mediaPreview = MediaPreviewSession(items, items.indexOfFirst { it.id == item.id }, chosen)
    }
    fun closePreview() {
        mediaReturnTarget = mediaPreview?.let { it.items.getOrNull(it.page)?.id }
        mediaPreview = null
    }
    fun consumeMediaReturnTarget(id: String) {
        if (mediaReturnTarget == id) mediaReturnTarget = null
    }
    private fun discardPreview() { mediaReturnTarget = null; mediaPreview = null }
    var grid by mutableStateOf(preferences.getBoolean("grid", true))
    /** Trash's own layout. It starts as the shared setting was, so nothing changes until it is used. */
    var trashGrid by mutableStateOf(preferences.getBoolean("trash-grid", preferences.getBoolean("grid", true)))
    private val folderSorts = mutableStateMapOf<String, FileSort>()
    var searchContents by mutableStateOf(preferences.getBoolean("searchContents", false))
    var pendingPaths by mutableStateOf<Set<String>>(emptySet()); private set
    var contentGeneration by mutableLongStateOf(0L); private set
    private var generation = 0L
    private var revision = 0L
    private var activeJob: Job? = null
    private var refreshJob: Job? = null
    var refreshInFlight by mutableStateOf(false); private set
    private var refreshAgain = false
    private var refreshAgainVisible = false
    private var hasFilesListing = false
    private var foregroundRefresh: Job? = null
    private var approvalWatch: Job? = null
    // Observable so covers load only while the app is on screen, as iOS gates them on scenePhase.
    var isForeground by mutableStateOf(false); private set
    private val writeMutex = Mutex()
    // Cache restoration runs in init, so its timestamp store must exist first.
    private val seenPreferences = context.getSharedPreferences("observed-times", Context.MODE_PRIVATE)
    private var firstSeen = mutableMapOf<String, Long>()
    init {
        ContentReset.changed = { credential, mode -> reconcileReset(credential, mode) }
        loadFolderSorts()
        loadObservedTimes()
        try { identity = store.load(); weChatVisible = settings().getBoolean("wechat-visible", false); lineVisible = settings().getBoolean("line-visible", false); pairing = identity == null; restoreCache() }
        catch (_: Exception) { message = L("The saved identity could not be opened. Its Android Keystore key is unavailable.") }
        configureNodeConnection()
        identity?.takeIf { it.transport != "legacy" }?.let { Backups.appRestarted(context, it) }
        observeUploads(); observeBackups(); resumeUploads()
    }
    private fun reconcileReset(credential: Credential, mode: String) {
        if (identity?.scope != credential.scope) return
        discardPreview()
        contentGeneration = ContentReset.generation(context, credential)
        generation++; revision++
        storageRefreshJob?.cancel()
        activeJob?.cancel(); refreshJob?.cancel()
        backupRefreshJob?.cancel(); backupRefreshJob = null; refreshingBackups = false
        backupChangeJob?.cancel()
        refreshBackupsAgain = false; refreshBackupsAgainVisible = false
        hasBackupListing = false; backupCatalogToken = ""
        refreshInFlight = false; refreshing = false
        pendingPaths = emptySet(); objects = emptyList(); backups = emptyList(); trash = emptyList(); backupTrash = emptyList()
        shares = emptyList(); sharesCheckedAt = 0L; deliveries = emptyList(); hasFilesListing = false
        firstSeen.clear(); persistObservedTimes()
        toast = if (mode == "empty") L("Drive reset. Tap Sync now to rebuild backups.") else L("Drive reset. Refreshing files and rebuilding enabled backups.")
        context.contentResolver.notifyChange(DocumentsContract.buildRootsUri("${context.packageName}.documents"), null)
        scope.launch { delay(100); refreshListings(visible = true) }
    }
    private fun configureNodeConnection() {
        val held = identity ?: return
        val connection = HouseholdClient(held, context)
        NodeConnection.configure(held.scope) { connection.probeNode() }
        NodeConnection.recovered = {
            if (isForeground) { refreshListings(visible = false); loadSettings(automatically = true); loadDevices(automatically = true) }
        }
    }
    /** Saved links first, then the node's list. A transport failure keeps this account's saved links. */
    fun loadNetworkDrives() {
        val held = identity?.takeIf { it.transport != "legacy" } ?: return
        networkJob?.cancel()
        networkJob = scope.launch {
            val generation = NetworkListingCache.generation
            if (networkDrives.isEmpty()) {
                val cached = withContext(Dispatchers.IO) { NetworkListingCache.drives(context, held.scope) }
                if (identity?.scope != held.scope) return@launch
                if (cached != null) networkDrives = NetworkDrive.ordered(cached)
            }
            try {
                val result = withContext(Dispatchers.IO) { client().household.call("network.list") }
                if (NetworkListingCache.generation != generation || identity?.scope != held.scope || !result.has("drives")) return@launch
                NetworkMedia.learn(result)
                networkDrives = NetworkDrive.ordered(result.rows("drives").map(NetworkDrive::of))
                withContext(Dispatchers.IO) { NetworkListingCache.saveDrives(context, networkDrives, held.scope, generation) }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (identity?.scope != held.scope) return@launch
                val reason = e.message.orEmpty()
                if ("revoked" in reason || "not enrolled" in reason) {
                    withContext(Dispatchers.IO) { NetworkListingCache.forget(context, held.scope) }
                    if (identity?.scope == held.scope) networkDrives = emptyList()
                }
            }
        }
    }
    fun forgetNetworkDrives() {
        networkJob?.cancel(); networkDrives = emptyList()
        networkBrowsers.values.forEach { it.stop() }; networkBrowsers.clear()
        closeNetworkConnector()
    }
    // Kept here, not in composition, so rotating the phone keeps the folder shown and the form typed.
    private val networkBrowsers = mutableMapOf<String, NetworkBrowser>()
    fun networkBrowser(driveID: String) = networkBrowsers.getOrPut(driveID) { NetworkBrowser(this, driveID) }
    fun closeNetworkBrowser(driveID: String) { networkBrowsers.remove(driveID)?.stop() }
    var networkConnector by mutableStateOf<NetworkConnector?>(null); private set
    fun openNetworkConnector() { if (networkConnector == null) networkConnector = NetworkConnector(this).also { it.start() } }
    fun closeNetworkConnector() { networkConnector?.close(); networkConnector = null }
    fun networkConnectionChanged(original: NetworkDrive, updated: NetworkDrive?) {
        if (updated == null) closeNetworkBrowser(original.id)
        networkDrives = if (updated != null) networkDrives.map { if (it.id == original.id) updated else it } else networkDrives.filterNot { it.id == original.id }
        loadNetworkDrives()
    }
    fun networkDriveConnected(drive: NetworkDrive) {
        networkDrives = listOf(drive) + networkDrives.filterNot { it.id == drive.id }
        loadNetworkDrives()
    }
    fun client(area: String = "files") = DriveClient(context, identity ?: error(L("Connect to your node first.")), area)
    fun settings() = context.getSharedPreferences("sync-${identity?.scope ?: "unpaired"}", Context.MODE_PRIVATE)
    fun setDisplay() { preferences.edit().putBoolean("grid", grid).putBoolean("trash-grid", trashGrid).putBoolean("searchContents", searchContents).apply() }

    private fun fileSortKey(path: String, area: String, deleted: Boolean) =
        listOf(identity?.scope ?: "unpaired", area, if (deleted) "trash" else "folder", path).joinToString("\u001f")

    // A folder with no saved choice: Files and network drives by name, A to Z; backups and
    // both trashes by modified date, newest first. The same defaults as iOS.
    private fun defaultFileSort(area: String, deleted: Boolean) =
        if (area == "backups" || deleted) FileSort("Date", false) else FileSort("Name", true)

    fun fileSort(path: String, area: String, deleted: Boolean): FileSort =
        folderSorts[fileSortKey(path, area, deleted)] ?: defaultFileSort(area, deleted)

    fun chooseFileSort(path: String, area: String, deleted: Boolean, field: String) {
        if (field !in setOf("Date", "Original date", "Name", "Size", "Type")) return
        val key = fileSortKey(path, area, deleted)
        val current = folderSorts[key] ?: defaultFileSort(area, deleted)
        folderSorts[key] = if (current.field == field) current.copy(ascending = !current.ascending)
        else current.copy(field = field)
        persistFolderSorts()
    }

    private fun loadFolderSorts() {
        val stored = runCatching { JSONObject(preferences.getString("folderSorts", "{}")!!) }.getOrDefault(JSONObject())
        for (key in stored.keys()) {
            val value = stored.optJSONObject(key) ?: continue
            val field = value.optString("field")
            if (field in setOf("Date", "Original date", "Name", "Size", "Type")) {
                folderSorts[key] = FileSort(field, value.optBoolean("ascending", false))
            }
        }
    }

    private fun persistFolderSorts() {
        val stored = JSONObject()
        folderSorts.forEach { (key, value) ->
            stored.put(key, JSONObject().put("field", value.field).put("ascending", value.ascending))
        }
        preferences.edit().putString("folderSorts", stored.toString()).apply()
    }

    // The date order mirrors iOS: Leither listings carry no modification
    // times, so recency is this phone's own record of when a path first
    // appeared, advanced when one of this phone's changes lands on it.
    // Anything never seen counts as the oldest. Keys carry the storage area
    // so the backup tree and the files tree never share a stamp.
    private fun observedKey(item: DriveObject) = "${if (item.area == "backups") "backups:" else "files:"}${item.path}"
    private fun observedTime(item: DriveObject) = firstSeen[observedKey(item)] ?: Long.MIN_VALUE
    private fun loadObservedTimes() {
        firstSeen = runCatching {
            val stored = JSONObject(seenPreferences.getString("times", "{}")!!)
            stored.keys().asSequence().associateWith { stored.getLong(it) }.toMutableMap()
        }.getOrDefault(mutableMapOf())
    }
    private fun persistObservedTimes() {
        seenPreferences.edit().putString("times", JSONObject(firstSeen.toMap()).toString()).apply()
    }
    /** First-seen only: restamping every listing would reshuffle the order on each refresh. */
    private fun noteSeen(items: List<DriveObject>) {
        val now = System.currentTimeMillis()
        var touched = false
        for (item in items) {
            val key = observedKey(item)
            if (key !in firstSeen) { firstSeen[key] = now; touched = true }
        }
        if (touched) persistObservedTimes()
    }
    /** A change of ours just landed, so its results are the newest things on the drive from this phone's point of view. */
    private fun noteChanged(items: List<DriveObject>) {
        val now = System.currentTimeMillis()
        items.forEach { firstSeen[observedKey(it)] = now }
        persistObservedTimes()
    }

    /** The Files ordering, as on iOS: folders first, then the chosen key in
     * the chosen direction, with a case-insensitive name tiebreak. */
    fun compareFiles(left: DriveObject, right: DriveObject, sort: FileSort): Int {
        if (left.folder != right.folder) return if (left.folder) -1 else 1
        val ascending = when (sort.field) {
            "Size" -> if (left.size != right.size) left.size.compareTo(right.size) else left.name.compareTo(right.name, true)
            "Type" -> { val leftKind = kind(left.name); val rightKind = kind(right.name); if (leftKind != rightKind) leftKind.compareTo(rightKind) else left.name.compareTo(right.name, true) }
            "Date", "Original date" -> { val leftTime = (if (sort.field == "Original date") left.originalDate else left.modified ?: left.created) ?: if (left.network) Long.MIN_VALUE else observedTime(left); val rightTime = (if (sort.field == "Original date") right.originalDate else right.modified ?: right.created) ?: if (right.network) Long.MIN_VALUE else observedTime(right); if (leftTime != rightTime) leftTime.compareTo(rightTime) else left.name.compareTo(right.name, true) }
            else -> left.name.compareTo(right.name, true)
        }
        return if (sort.ascending) ascending else -ascending
    }
    fun work(reportFailure: Boolean = true, block: suspend () -> Unit): Job = scope.launch {
        val expected = generation
        val preview = mediaPreview
        try { block() } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            // Offline, the Offline row says so and clears itself on recovery, and a change has already
            // rolled its rows back. One the node answered the check after is unexpected: report it.
            if (reportFailure && generation == expected && !NodeConnection.offlineExplains(e)) {
                val failure = e.message ?: L("The request could not be completed.")
                if (preview != null && mediaPreview === preview) preview.message = failure else message = failure
            }
        }
    }
    fun exclusive(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        activeJob = work { try { block() } finally { busy = false; transfer = ""; verificationCode = "" } }
    }
    fun cancel() { activeJob?.cancel() }
    fun pair(text: String, name: String, label: String) = exclusive {
        check(identity == null) { L("Forget the current identity before importing another invitation.") }
        preferences.edit().putString("pairing-name", name.trim()).apply()
        val paired = withContext(Dispatchers.IO) { HouseholdClient.pair(context, text, name, label) { code -> withContext(Dispatchers.Main) { verificationCode = code } } }
        identity = paired; weChatVisible = settings().getBoolean("wechat-visible", false); lineVisible = settings().getBoolean("line-visible", false); generation++; pairing = false; configureNodeConnection(); restoreCache(); refresh(); loadSettings(); observeUploads(); observeBackups(); resumeUploads()
        offerPhotoSync = true
        if (paired.transport == "legacy") nameLegacyOwner(name.trim())
        placeGuide()
    }
    /** Revealing the section drops the backup's user guide in Files; turning
     *  capture on in Synced refreshes it (placeChatGuide), so the guide tracks the
     *  current app version. Showing or hiding on one phone must not pause another
     *  phone's backups. */
    suspend fun setWeChatVisible(visible: Boolean) {
        val expected = identity ?: error(L("Not connected"))
        if (visible) placeChatGuide("WeChat")
        if (identity?.scope != expected.scope) return
        check(settings().edit().putBoolean("wechat-visible", visible).commit())
        weChatVisible = visible
        refresh(); refreshBackups()
    }

    /** Revealing LINE drops its user guide in Files, as WeChat's does; turning
     *  capture on refreshes it. */
    suspend fun setLineVisible(visible: Boolean) {
        val expected = identity ?: error(L("Not connected"))
        if (visible) placeChatGuide("LINE")
        if (identity?.scope != expected.scope) return
        check(settings().edit().putBoolean("line-visible", visible).commit())
        lineVisible = visible
        refresh(); refreshBackups()
    }

    /** Drop a chat backup's user guide into the drive's Files when that backup is
     *  turned on, overwriting a copy already at the root so an app update refreshes
     *  the guide. English always, plus the phone's language when the app is
     *  translated. Best effort: a failure here never blocks the switch. */
    suspend fun placeChatGuide(app: String) {
        val expected = identity ?: return
        val files = client()
        runCatching {
            withContext(Dispatchers.IO) {
                val present = files.list().filter { !it.folder && it.parent == "/" }
                val folder = File(context.cacheDir, "chat-guide-${System.nanoTime()}").apply { mkdirs() }
                try {
                    for (guide in ChatGuide.files(context, app)) {
                        check(identity?.scope == expected.scope) { L("This request belongs to another identity.") }
                        val existing = present.firstOrNull { it.name == guide.name }?.cid.orEmpty()
                        files.upload(File(folder, guide.name).apply { writeBytes(guide.text) }, "/", replacing = existing)
                    }
                } finally { folder.deleteRecursively() }
            }
            if (identity?.scope == expected.scope) refresh()
        }
    }

    /** First pairing leaves the user guide in the drive's Files: English, and the phone's language when it is translated.
     *  A file already there is left alone, so pairing a second device does not add duplicates. */
    private suspend fun placeGuide() {
        val expected = generation; val c = client()
        withContext(Dispatchers.IO) {
            val present = c.list().filter { it.parent == "/" }.map { it.name }.toSet()
            val folder = File(context.cacheDir, "guide-${System.nanoTime()}").apply { mkdirs() }
            try {
                for (guide in WelcomeGuide.files(context)) {
                    if (guide.name in present) continue
                    c.upload(File(folder, guide.name).apply { writeBytes(guide.text) }, "/")
                }
            } finally { folder.deleteRecursively() }
        }
        if (expected == generation) refresh()
    }
    /** A key-auth identity has no account to carry the name typed while pairing, so it was dropped and Settings showed "Add username".
     *  The node's profile is where that name lives. Only an empty name is filled; one set from another device of this owner is kept. */
    private suspend fun nameLegacyOwner(name: String) {
        val expected = generation; val c = client()
        val current = withContext(Dispatchers.IO) { c.call("profile_get").optJSONObject("profile") } ?: JSONObject()
        if (current.optString("display_name").isNotEmpty() || expected != generation) return
        withContext(Dispatchers.IO) { c.call("profile_set", mapOf("display_name" to name, "bio" to current.optString("bio"), "avatar_action" to "keep")) }
        loadSettings()
    }
    /** Asks the node to remove this phone from the account, so the inviting phone's list does not keep it as
     *  active. The node refuses when this is its last manager or last phone, and may be out of reach; forgetting
     *  goes ahead either way, because the key is gone regardless. */
    private suspend fun removeThisDeviceFromNode() {
        val held = identity?.takeIf { it.transport != "legacy" && it.device.isNotEmpty() } ?: return
        try {
            withTimeoutOrNull(8_000) {
                withContext(Dispatchers.IO) { HouseholdClient(held, context).call("devices.revoke", mapOf("device_id" to held.device)) }
            }
        } catch (e: CancellationException) { throw e } catch (_: Exception) { }
    }
    suspend fun forget() {
        removeThisDeviceFromNode()
        ChatPageCache.invalidate()
        withContext(Dispatchers.IO){ChatPageCache.clearFiles(context)}
        ChatKeyStore(context).forget()
        discardPreview()
        generation++; revision++
        storageRefreshJob?.cancel()
        refreshJob?.cancel(); refreshJob = null; refreshInFlight = false; refreshing = false
        foregroundRefresh?.cancel()
        refreshAgain = false; refreshAgainVisible = false; hasFilesListing = false
        uploadObserver?.cancel(); uploadsRunning = false; uploadItems = emptyList()
        backupObserver?.cancel(); backupChangeJob?.cancel(); backupRefreshJob?.cancel()
        backupRefreshJob = null; backupsRunning = false; refreshingBackups = false
        backupPreferenceListener?.let { backupPreferences?.unregisterOnSharedPreferenceChangeListener(it) }
        backupPreferenceListener = null; backupPreferences = null
        hasBackupListing = false; backupCatalogToken = ""
        refreshBackupsAgain = false; refreshBackupsAgainVisible = false
        activeJob?.cancelAndJoin()
        identity?.let { held ->
            WorkManager.getInstance(context).cancelAllWorkByTag(held.scope)
            context.getSharedPreferences("sync-${held.scope}", Context.MODE_PRIVATE).edit().clear().commit()
            // The workers cancelled above leave their rows as they were; nothing will finish them.
            context.getSharedPreferences("file-copies-${held.scope}", Context.MODE_PRIVATE).edit().clear().commit()
            context.getSharedPreferences("metadata-${held.scope}", Context.MODE_PRIVATE).edit().clear().commit()
            File(context.cacheDir, "drive-${held.scope}").deleteRecursively()
            File(context.cacheDir, "video-${held.scope}").deleteRecursively()
            CoverCache.forget(context, held.scope)
            TextPeek.forget(context, held.scope)
            NetworkListingCache.forget(context, held.scope)
            File(context.filesDir, "upload-queue/${held.scope}").deleteRecursively()
            seenPreferences.edit().clear().commit(); firstSeen.clear()
            if (held.transport == "legacy") withContext(Dispatchers.IO) { LegacySession.close(held, NodeResolver(context, held.node)) }
        }
        store.forget(); identity = null; weChatVisible = false; lineVisible = false; appUpdater.clear(); NodeConnection.reset()
        forgetNetworkDrives()
        objects = emptyList(); backups = emptyList(); trash = emptyList(); backupTrash = emptyList()
        devices = emptyList(); pendingDevices = emptyList(); members = emptyList(); shares = emptyList(); sharesCheckedAt = 0L; deliveries = emptyList()
        profile = JSONObject(); storage = null; serverVersion = ""; nodeName = ""; pendingPaths = emptySet(); busy = false
        context.contentResolver.notifyChange(DocumentsContract.buildRootsUri("${context.packageName}.documents"), null)
        pairing = true
    }
    private fun cache() = context.getSharedPreferences("metadata-${identity?.scope}", Context.MODE_PRIVATE)
    private fun restoreCache() {
        val held = identity ?: return
        contentGeneration = ContentReset.generation(context, held)
        val canReadStorage = held.transport == "legacy" || held.admin
        val preferences = cache()
        storage = if (canReadStorage) runCatching {
            preferences.getString("storage", null)?.let { JSONObject(it) }
        }.getOrNull() else null
        runCatching {
            val cached = JSONObject(preferences.getString("snapshot", "{}")!!)
            // Migrate the old snapshot's storage independently of the listing generation.
            if (canReadStorage && storage == null) {
                cached.optJSONObject("storage")?.takeIf { it.has("storage_max_gb") }?.let(::saveStorage)
            }
            if (cached.optLong("generation", 0) != contentGeneration) return
            // Older snapshots can contain duplicate paths from paged backup
            // listings. Repair them before any keyed grid or list sees them,
            // even when automatic refresh reuses the saved listing offline.
            objects = cached.rows("files").map { DriveObject(it) }.distinctBy { it.id }
            backups = cached.rows("backups").map { DriveObject(it, "backups") }.distinctBy { it.id }
            noteSeen(objects); noteSeen(backups)
            trash = cached.rows("trash").map { DriveObject(it) }.distinctBy { it.id }
            backupTrash = cached.rows("backupTrash").map { DriveObject(it, "backups") }.distinctBy { it.id }
            hasFilesListing = cached.optBoolean("hasFilesListing", objects.isNotEmpty())
            hasBackupListing = cached.optBoolean("hasBackupListing", backups.isNotEmpty())
            backupCatalogToken = cached.optString("backupCatalogToken")
            devices = cached.rows("devices"); members = cached.rows("members")
            profile = cached.optJSONObject("profile") ?: JSONObject(); serverVersion = cached.optString("version"); nodeName = cached.optString("nodeName")
        }
    }
    private fun saveStorage(value: JSONObject) {
        val cached = storage
        if (!value.optBoolean("usage_available") && cached?.optBoolean("usage_available") == true) {
            value.put("usage_available", true)
            value.put("used_bytes", cached.optLong("used_bytes"))
            value.put("object_count", cached.optLong("object_count"))
        }
        storage = value
        cache().edit().putString("storage", value.toString()).apply()
    }

    private fun saveCache() {
        if (identity == null || pendingPaths.isNotEmpty()) return
        cache().edit().putString("snapshot", obj("generation" to contentGeneration, "files" to JSONArray(objects.map { it.raw }), "backups" to JSONArray(backups.map { it.raw }),
            "trash" to JSONArray(trash.map { it.raw }), "backupTrash" to JSONArray(backupTrash.map { it.raw }),
            "hasFilesListing" to hasFilesListing,
            "hasBackupListing" to hasBackupListing, "backupCatalogToken" to backupCatalogToken,
            "devices" to JSONArray(devices), "members" to JSONArray(members), "profile" to profile, "version" to serverVersion, "nodeName" to nodeName).toString()).apply()
    }
    fun setForegroundActive(active: Boolean) {
        if (isForeground == active) return
        isForeground = active
        NodeConnection.setActive(active)
        if (active) identity?.takeIf { it.transport != "legacy" }?.let { Backups.resume(context, it) }
        foregroundRefresh?.cancel()
        if (active) foregroundRefresh = scope.launch {
            // Match iOS: display the cached list immediately, then give the
            // connection a moment to recover before silently revalidating it.
            // Startup stays quiet even when no saved listing is available yet.
            delay(1_000)
            if (isForeground && !NodeConnection.offline && !refreshInFlight) refreshListings(visible = false)
            // A request made with an invitation from another device shows up
            // when this device manager comes back to the app.
            if (isForeground && !NodeConnection.offline && identity?.manager == true && identity?.transport != "legacy") loadDevices(automatically = true)
            if (isForeground && !NodeConnection.offline) {
                work(reportFailure = false) { refreshProfile() }
                appUpdater.check()
            }
        }
    }
    fun refresh() {
        foregroundRefresh?.cancel()
        refreshListings(visible = true)
    }
    private fun refreshListings(visible: Boolean, forceBackups: Boolean = false) {
        if (identity == null) return
        refreshBackups(automatically = !visible, force = forceBackups)
        if (refreshInFlight) {
            refreshAgain = true; refreshAgainVisible = refreshAgainVisible || visible
            if (visible) refreshing = true
            return
        }
        val expected = generation; val before = revision; val files = client()
        refreshInFlight = true; refreshing = visible
        refreshJob = scope.launch {
            try {
                val listed = withContext(Dispatchers.IO) { files.list() }
                if (expected != generation || before != revision || pendingPaths.isNotEmpty()) return@launch
                objects = listed; hasFilesListing = true; noteSeen(listed); saveCache()
                val deleted = withContext(Dispatchers.IO) { files.list(true) }
                if (expected == generation && before == revision && pendingPaths.isEmpty()) {
                    trash = deleted
                    saveCache()
                    context.contentResolver.notifyChange(DocumentsContract.buildRootsUri("${context.packageName}.documents"), null)
                }
                // Files waiting for approval come with every foreground refresh, as on iOS,
                // so the Sharing tab shows their count without the page being opened.
                if (visible || isForeground) {
                    val waiting = try { withContext(Dispatchers.IO) { files.call("pending_list") }.rows("deliveries") }
                        catch (e: CancellationException) { throw e } catch (_: Exception) { null }
                    if (waiting != null && expected == generation) deliveries = waiting
                    // Nobody watches a conversion, so the node keeps a failed one until an app
                    // shows it; it comes with the same refresh, as on iOS and the web.
                    val failed = try { withContext(Dispatchers.IO) { files.call("video.convert_failures") }.rows("failures") }
                        catch (e: CancellationException) { throw e } catch (_: Exception) { null }
                    if (failed != null && expected == generation) conversionFailures = failed
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                // Automatic reads stay quiet even without a saved listing.
                // NodeConnection already retried and updates the Offline row.
                if (expected == generation && refreshing) {
                    if (e is ListingChangedException) toast = e.message
                    else if (!NodeConnection.offlineExplains(e)) message = e.message ?: L("The file list could not be refreshed.")
                }
            }
            finally {
                if (expected == generation) {
                    refreshing = false; refreshInFlight = false
                    if (refreshAgain) {
                        val show = refreshAgainVisible
                        refreshAgain = false; refreshAgainVisible = false
                        refreshListings(show)
                    }
                }
            }
        }
    }
    private fun currentBackupCatalogToken(): String = settings().let {
        it.getString("catalog-Photos", "").orEmpty() + ":" + it.getString("catalog-Files", "").orEmpty()
    }

    /** Navigation uses saved rows, including an empty listing. A confirmed
     * upload invalidates the cache; browsing alone never does. */
    fun refreshBackups(automatically: Boolean = false, force: Boolean = false) {
        if (identity == null) return
        val token = currentBackupCatalogToken()
        // Only this phone's uploads make its saved listing stale, but the WeChat
        // backup is written by another device: list again once its status file
        // is on the node, so WeChat shows on every client.
        val saved = !force && automatically && hasBackupListing && backupCatalogToken == token
        if (saved && hasWeChatArchive) return
        if (backupRefreshJob?.isActive == true) {
            refreshBackupsAgain = true
            refreshBackupsAgainVisible = refreshBackupsAgainVisible || !automatically
            return
        }
        val expected = generation; val before = revision; val c = client("backups")
        refreshingBackups = !automatically
        backupRefreshJob = scope.launch {
            try {
                if (saved && withContext(Dispatchers.IO) { runCatching { c.backupObject("/WeChat/status.json") }.getOrNull() } == null) return@launch
                val listed = withContext(Dispatchers.IO) { c.list() }
                if (expected != generation || before != revision || pendingPaths.isNotEmpty()) return@launch
                backups = listed; hasBackupListing = true; backupCatalogToken = token
                noteSeen(listed); saveCache()
                val deleted = withContext(Dispatchers.IO) { c.list(true) }
                if (expected == generation && before == revision && pendingPaths.isEmpty()) {
                    backupTrash = deleted; saveCache()
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                // Uploads may change the catalog while it is being paged.
                // Keep the last complete list quietly until a later refresh;
                // do not mark the new catalog token as successfully loaded.
                if (expected == generation && !automatically && !NodeConnection.offlineExplains(e)) {
                    message = e.message ?: L("The backup list could not be refreshed.")
                }
            } finally {
                if (expected == generation) {
                    backupRefreshJob = null; refreshingBackups = false
                    if (refreshBackupsAgain) {
                        val show = refreshBackupsAgainVisible
                        refreshBackupsAgain = false; refreshBackupsAgainVisible = false
                        // This request was already admitted before being queued.
                        // A confirmed deletion must bypass an unchanged sync token.
                        refreshBackups(automatically = !show, force = true)
                    }
                }
            }
        }
    }

    private fun observeBackups() {
        backupObserver?.cancel(); backupChangeJob?.cancel()
        backupPreferenceListener?.let { backupPreferences?.unregisterOnSharedPreferenceChangeListener(it) }
        val held = identity ?: return
        backupObserver = scope.launch {
            WorkManager.getInstance(context).getWorkInfosByTagFlow(Backups.tag(held.scope)).collect { jobs ->
                if (identity?.scope == held.scope) backupsRunning = jobs.any { it.state == WorkInfo.State.RUNNING }
            }
        }
        backupPreferences = settings()
        backupPreferenceListener = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            if (key?.startsWith("catalog-") == true && identity?.scope == held.scope && backupChangeJob?.isActive != true) {
                backupChangeJob = scope.launch {
                    // Coalesce simultaneous Photos/Files completions. Changes
                    // made with the UI closed are detected from the saved token.
                    delay(1_000)
                    if (isForeground && identity?.scope == held.scope) refreshBackups(automatically = true)
                }
            }
        }
        backupPreferenceListener?.let { backupPreferences?.registerOnSharedPreferenceChangeListener(it) }
    }

    fun syncNow() { identity?.let { Backups.schedule(context, it, true) } }
    fun stopSync() { identity?.let { Backups.pause(context, it) } }

    private val profileRefreshLock = Mutex()
    private var profileRevision = 0L

    suspend fun refreshProfile(force: Boolean = false) {
        val held = identity ?: return
        if (!profileRefreshLock.tryLock()) return
        try {
            val key = "profile.last-check." + held.scope
            val now = System.currentTimeMillis()
            val last = preferences.getLong(key, 0L)
            if (!force && now >= last && now - last < 300_000L) return
            val expected = generation
            val revision = profileRevision
            val c = client()
            val latest = withContext(Dispatchers.IO) { c.call("profile_get").getJSONObject("profile") }
            if (expected == generation && revision == profileRevision) {
                preferences.edit().putLong(key, System.currentTimeMillis()).apply()
                if (latest.toString() != profile.toString()) {
                    profile = latest
                    saveCache()
                }
            }
        } finally { profileRefreshLock.unlock() }
    }

    suspend fun saveAvatar(bytes: ByteArray) {
        require(bytes.isNotEmpty() && bytes.size <= 1_500_000)
        val expected = generation
        profileRevision++
        val c = client()
        val result = withContext(Dispatchers.IO) {
            val current = c.call("profile_get").getJSONObject("profile")
            val fields = mapOf("display_name" to current.optString("display_name"), "bio" to current.optString("bio"), "mime_type" to "image/jpeg")
            if (c.identity.transport != "legacy") c.call("profile_avatar_set", fields, bytes)
            else {
                var handle = ""
                try {
                    val token = b64(randomBytes(24))
                    var offset = 0
                    while (offset < bytes.size) {
                        val end = minOf(bytes.size, offset + 128 * 1024)
                        val reply = c.call("profile_avatar_upload", mapOf("upload_id" to handle, "upload_token" to token, "offset" to offset.toString()), bytes.copyOfRange(offset, end))
                        handle = reply.getString("upload_id")
                        check(reply.getInt("next_offset") == end)
                        offset = end
                    }
                    c.call("profile_avatar_upload", fields + mapOf("upload_id" to handle, "finished" to "true", "size" to bytes.size.toString()))
                } catch (error: Exception) {
                    if (handle.isNotEmpty()) withContext(NonCancellable) { runCatching { c.call("profile_avatar_abort", mapOf("upload_id" to handle)) } }
                    throw error
                }
            }
        }
        check(expected == generation) { L("This request belongs to another identity.") }
        profileRevision++
        profile = result.getJSONObject("profile")
        saveCache()
    }

    /** Settings and the share composer (whether a network-drive folder stops at a 4 GB ZIP). */
    fun refreshStorage(automatically: Boolean = true) {
        val held = identity ?: return
        if (!(held.transport == "legacy" || held.admin) || storageRefreshJob?.isActive == true) return
        val expected = generation; val c = client()
        storageRefreshJob = work(reportFailure = !automatically) {
            val value = withContext(Dispatchers.IO) { c.call("storage_get") }
            if (expected == generation) saveStorage(value)
        }
    }

    fun loadSettings(automatically: Boolean = false) {
        val held = identity ?: return
        appUpdater.check()
        if (held.transport != "legacy") loadDevices(automatically)
        val expected = generation; val c = client()
        work(reportFailure = !automatically) { refreshProfile() }
        refreshStorage(automatically)
        work(reportFailure = !automatically) {
            val result = withContext(Dispatchers.IO) { c.call("health") }
            if (expected == generation) {
                serverVersion = result.optString("server_version")
                saveCache()
            }
        }
        work(reportFailure = !automatically) {
            val name = withContext(Dispatchers.IO) { c.household.nodeName() }
            if (expected == generation) { nodeName = name; saveCache() }
        }
    }
    fun loadDevices(automatically: Boolean = false) {
        val held = identity ?: return
        if (held.transport == "legacy") return
        val expected = generation; val names = deviceNameRevision; val c = client().household
        work(reportFailure = !automatically) {
            val result = withContext(Dispatchers.IO) { c.call("devices.list") }
            if (expected != generation || names != deviceNameRevision || renamingDevices.isNotEmpty()) return@work
            devices = result.rows("devices"); pendingDevices = result.rows("pending")
            devices.firstOrNull { it.optString("id") == held.device }?.optString("label")?.takeIf { it.isNotBlank() }?.let {
                synchronizeDeviceName(held, it)
            }
            saveCache()
            if (identity?.admin == true) {
                val group = withContext(Dispatchers.IO) { c.call("household.members") }
                if (expected == generation) { members = group.rows("members"); saveCache() }
            }
        }
    }
    /** Loads the links, as iOS loadShares; files waiting for approval come with refresh().
     * Returns the load, so the Sharing screen can show a spinner while it runs. */
    fun loadSharing(automatically: Boolean = false): Job? {
        if (identity == null) return null
        val expected = generation; val c = client()
        return work(reportFailure = !automatically) { val result = withContext(Dispatchers.IO) { c.call("share_list") }; if (expected == generation) { shares = result.rows("shares"); sharesCheckedAt = android.os.SystemClock.elapsedRealtime() } }
    }
    /**
     * Watches for the approval request a device invitation brings, whatever
     * page is showing, so the floating approve button can appear. Bounded by
     * the node's ten-minute invitation window and stopped once a request is
     * listed, as on iOS: every check is a round trip to the node.
     */
    fun watchForApprovalRequests() {
        approvalWatch?.cancel()
        val expected = identity?.scope ?: return
        val until = System.currentTimeMillis() + 600_000
        approvalWatch = scope.launch {
            while (pendingDevices.isEmpty() && identity?.scope == expected && System.currentTimeMillis() < until) {
                delay(4000)
                if (isForeground && !NodeConnection.offline) loadDevices(automatically = true)
            }
            // No toast when the request arrives: the approve dialog appears on whatever
            // page this phone is on, and a toast only repeated it.
        }
    }
    /** Approves a device waiting in the queue, from the floating button or from My devices. */
    fun approveDevice(request: JSONObject) = manage("devices.approve",
        mapOf("request_id" to request.optString("request_id"), "verification_code" to request.optString("verification_code")))
    private fun synchronizeDeviceName(expected: Credential, name: String) {
        val current = identity?.takeIf { it.scope == expected.scope } ?: return
        if (current.label == name && store.load()?.label == name) return
        val saved = Credential(JSONObject(current.json.toString()).put("label", name))
        store.save(saved)
        identity = saved
    }
    /** Return failures to the editor so a rejected save never discards its draft. */
    suspend fun renameDevice(deviceID: String, value: String): String? {
        val held = identity ?: return L("This phone is not paired.")
        val name = value.trim()
        if (name.isEmpty() || name.toByteArray().size > 240 || name.any { it == '\n' || it == '\r' || it == '\u0000' })
            return L("Enter a shorter device name on one line.")
        if (!renamingDevices.add(deviceID)) return L("This device name is already being saved.")
        val expected = generation
        deviceNameRevision++
        var committed = false
        try {
            if (held.transport != "legacy") {
                withContext(Dispatchers.IO) { HouseholdClient(held, context).call("devices.rename", mapOf("device_id" to deviceID, "label" to name)) }
                committed = true
            } else check(deviceID == held.device) { L("Pair a household node to manage devices.") }
            check(expected == generation && identity?.scope == held.scope) { L("The active identity changed") }
            if (deviceID == held.device) synchronizeDeviceName(held, name)
            devices = devices.map { if (it.optString("id") == deviceID) JSONObject(it.toString()).put("label", name) else it }
            saveCache()
            return null
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            return if (committed && expected == generation) L("The name was saved on the node, but could not be saved on this phone. Reopen Settings to sync it.")
                else e.message ?: L("The request could not be completed.")
        } finally {
            renamingDevices.remove(deviceID)
            deviceNameRevision++
            if (expected == generation) loadDevices(automatically = true)
        }
    }
    fun manage(op: String, values: Map<String, String>) = exclusive {
        val current = identity ?: return@exclusive
        check(current.transport != "legacy") { L("Pair a household node to manage devices.") }
        withContext(Dispatchers.IO) { HouseholdClient(current, context).call(op, values) }
        if (identity?.scope == current.scope) loadDevices()
    }
    fun saveSetting(op: String, values: Map<String, String>) = exclusive {
        val expected = generation
        val c = client()
        val value = withContext(Dispatchers.IO) { c.call(op, values) }
        if (expected != generation) return@exclusive
        if (op == "storage_set_limit") {
            storageRefreshJob?.cancel()
            saveStorage(value)
        } else {
            loadSettings()
        }
    }
    fun listing(area: String, deleted: Boolean = false): List<DriveObject> = if (area == "backups") { if (deleted) backupTrash else backups } else { if (deleted) trash else objects }
    private fun setListing(area: String, values: List<DriveObject>, deleted: Boolean = false) {
        if (area == "backups") { if (deleted) backupTrash = values else backups = values } else { if (deleted) trash = values else objects = values }
    }
    private fun objectExpectation(item: DriveObject?): Map<String,String> = if (item?.raw?.has("revision") == true) mapOf("logical_id" to item.raw.getString("logical_id"), "expected_revision" to item.raw.getString("revision")) else emptyMap()
    /** A short notice stays visible above a full-screen viewer without blocking it.
     *  Android shows nothing of its own when a background copy or download starts. */
    fun showTransferStarted(text: String) {
        if (!isForeground) return
        if (mediaPreview != null) android.widget.Toast.makeText(context, text, android.widget.Toast.LENGTH_LONG).show()
        else toast = text
    }
    /** The node converts the containers libVLC plays here (see video_convert.go), and only what it
     *  can resolve and write in Files: not a read-only network drive's file or one in Trash. libVLC
     *  plays them on this phone either way; the MP4 is for browsers and other players. */
    fun canConvertVideo(item: DriveObject) = !item.folder && playsWithVlc(item.name) && item.area == "files" && !item.network && item.trash == null
    /** The node converts the video and saves the MP4 beside it; this phone only places the order.
     *  The node answers it at once: a refusal goes to [message], which the person dismisses, and a
     *  failure after the node accepted it comes back with a later refresh ([conversionFailures]). */
    fun convertToMp4(item: DriveObject) = work {
        val expected = generation; val files = client()
        val answer = withContext(Dispatchers.IO) { files.call("video.convert", mapOf("path" to item.path, "operation_id" to UUID.randomUUID().toString())) }
        check(answer.optString("job_id").isNotEmpty()) { L("The node refused this request.") }
        if (generation == expected) showTransferStarted(L("The conversion will be executed on the server. {0} will appear in this folder when it is done.", mp4Name(item.name)))
    }
    fun dismissConversionFailure(failure: JSONObject) {
        conversionFailures = conversionFailures.filter { it.optString("id") != failure.optString("id") }
        // Not dismissed on the node (offline), it shows again with a later refresh.
        work(reportFailure = false) { withContext(Dispatchers.IO) { client().call("video.convert_dismiss", mapOf("id" to failure.optString("id"))) } }
    }
    /** WorkManager owns copies after the picker closes, without the global busy state. */
    fun copyToFiles(item: DriveObject, destination: String, name: String) = work {
        val held = identity ?: error(L("Connect to your node first."))
        val expected = generation
        FileCopies.enqueue(context, held, item, destination, name)
        if (generation == expected && identity?.scope == held.scope) {
            showTransferStarted(L("Copying in the background. View progress in Share & receive."))
        }
    }

    fun mutate(op: String, area: String, values: Map<String, String>, item: DriveObject? = null,
               onOptimistic: () -> Unit = {}, onRollback: () -> Unit = {}) = exclusive {
        writeMutex.withLock {
            val c = client(if (op == "backup_copy_to_files") "files" else area); val expected = generation
            val original = listing(area); val deleted = listing(area, true)
            var committed = false
            val deleting = op == "object_trash" || op == "object_purge"
            values["name"]?.let(::validName)
            val relocation = if (op == "object_move") childOf(values.getValue("destination_parent"), values.getValue("name")) else null
            if (item?.folder == true && relocation != null) check(relocation != item.path && !relocation.startsWith(item.path + "/")) { L("A folder cannot be moved into itself.") }
            revision++; pendingPaths = setOfNotNull(item?.id)
            val source = item?.path.orEmpty()
            fun subtree(path: String) = path == source || path.startsWith("$source/")
            if (item != null) when (op) {
                "object_trash" -> setListing(area, original.filterNot { subtree(it.path) })
                "object_move" -> {
                    val target = relocation!!
                    setListing(area, original.map { if (subtree(it.path)) it.moved(target + it.path.removePrefix(source)) else it })
                }
                "trash_restore", "object_purge" -> setListing(area, deleted.filterNot { it.id == item.id }, true)
            }
            try {
                onOptimistic()
                withContext(Dispatchers.IO) { c.call(op, values + objectExpectation(item)) }
                committed = true
                if (expected == generation && !deleting) {
                    val listingClient = client(area)
                    val updated = withContext(Dispatchers.IO) { listingClient.list() }
                    val updatedTrash = withContext(Dispatchers.IO) { listingClient.list(true) }
                    if (expected == generation) { setListing(area, updated); setListing(area, updatedTrash, true); noteSeen(updated); if (op == "trash_restore" && item != null) noteChanged(listOf(item)); saveCache() }
                    if (op in listOf("object_copy", "backup_copy_to_files")) toast = L("Copied to {0}", values["destination_parent"])
                }
            } catch (e: Exception) {
                if (!committed && expected == generation) {
                    setListing(area, original); setListing(area, deleted, true)
                    onRollback()
                }
                if (committed && e !is CancellationException) throw IllegalStateException(L("The change was saved, but its refreshed listing could not be loaded. Tap Refresh."), e)
                throw e
            } finally {
                revision++; pendingPaths = emptySet(); saveCache()
                if (committed && expected == generation) {
                    // The optimistic deletion is now confirmed. Reloading a
                    // large backup catalog must not hold the global action lock.
                    if (deleting && area == "backups") refreshBackups(automatically = true, force = true)
                    else if (deleting) refreshListings(visible = false, forceBackups = true)
                    else if (op == "backup_copy_to_files") refresh()
                }
            }
        }
    }
    fun mutateMany(action: String, items: List<DriveObject>, destination: String) {
        if (action == "Copy" || action == "Copy to Files") {
            items.filter { item -> items.none { it.folder && it.id != item.id && item.path.startsWith(it.path + "/") } }
                .forEach { copyToFiles(it, destination, it.name) }
        } else changeInBackground(action, items, destination)
    }
    /** A selection's change runs in WorkManager (DriveChangeWorker), so it keeps going in the
     *  background. Its rows change before the job is queued, and return if it cannot be; the
     *  job's completion notice refreshes. */
    private fun changeInBackground(action: String, items: List<DriveObject>, destination: String) = work {
        val held = identity ?: error(L("Connect to your node first."))
        val expected = generation
        val area = items.firstOrNull()?.area ?: return@work
        // A selected folder already includes its selected descendants. Trashed items
        // are separate entries even when one came from inside another, so each counts.
        val selected = items.filter { item -> item.trash != null || items.none { it.folder && it.id != item.id && item.path.startsWith(it.path + "/") } }
        if (action == "Move") selected.forEach { item -> check(destination != item.path && !destination.startsWith(item.path + "/")) { L("A folder cannot be moved into itself.") } }
        val op = when (action) { "Move" -> "object_move"; "Restore" -> "trash_restore"; "Delete permanently" -> "object_purge"; else -> "object_trash" }
        val key = when (op) { "object_trash" -> "path"; "trash_restore", "object_purge" -> "trash_path"; else -> "source_path" }
        val calls = selected.map { item ->
            // Restore returns each item to where it was, as iOS and the web client do.
            val parent = if (op == "trash_restore") parentOf(item.originalPath) else destination
            op to mapOf(key to item.readPath, "destination_parent" to parent, "name" to item.name) + objectExpectation(item)
        }
        val inTrash = op == "trash_restore" || op == "object_purge"
        val before = listing(area, inTrash)
        val ids = selected.map { it.id }.toSet()
        // A listing already on its way must not bring the rows back.
        revision++
        setListing(area, if (inTrash) before.filterNot { it.id in ids } else before.filterNot { row -> selected.any { row.path == it.path || row.path.startsWith(it.path + "/") } }, inTrash)
        try { DriveChanges.enqueue(context, held, action, area, calls) }
        catch (e: Exception) { if (generation == expected) setListing(area, before, inTrash); throw e }
        if (op == "trash_restore") noteChanged(selected)
    }
    /** Keeps every delivery whose link still names a folder, in the background like a selection change.
     *  One the node refuses, and one whose link is gone, stays waiting for the owner to decide. */
    fun approveAll(waiting: List<JSONObject>) = work {
        val held = identity ?: error(L("Connect to your node first."))
        val approvable = waiting.filter { it.optString("destination").isNotEmpty() }
        if (approvable.isEmpty()) return@work
        DriveChanges.enqueue(context, held, "Approve all", "files",
            approvable.map { "pending_accept" to mapOf("pending_path" to it.getString("pending_path"), "destination_parent" to "") })
        val paths = approvable.map { it.getString("pending_path") }.toSet()
        deliveries = deliveries.filterNot { it.optString("pending_path") in paths }
    }
    suspend fun downloadMedia(item: DriveObject) {
        val held = identity ?: error(L("Connect to your node first"))
        transfer = L("Downloading {0} · 0%", item.name)
        uk.inoku.lifedrive.platform.saveMedia(context, item, DriveClient(context, held, item.area)) { done, total ->
            withContext(Dispatchers.Main) { transfer = L("Downloading {0} · {1}%", item.name, percent(done, total)) }
        }
        if (identity?.scope == held.scope) toast = L("Saved {0}", item.name)
    }
    /** Where a file's finished local copy is kept, whether or not it is there yet. */
    fun localCopyFile(held: Credential, item: DriveObject) = MediaLocalFiles.file(context, held, item)
    suspend fun localCopy(item: DriveObject, reportProgress: Boolean = true, progress: (suspend (Long, Long) -> Unit)? = null): File = withContext(Dispatchers.IO) {
        val cacheGeneration = MediaLocalFiles.generation
        val held = identity ?: error(L("Connect to your node first"))
        MediaLocalFiles.lock(held, item).withLock {
            val file = localCopyFile(held, item)
            val dir = file.parentFile!!.apply { mkdirs() }
            if (!file.exists() || file.length() != item.size) {
                val partial = File(dir, ".download-${b64(randomBytes(8))}")
                try {
                    DriveClient(context, held, item.area).download(item, partial) { done, total ->
                        progress?.invoke(done,total)
                        if (reportProgress) withContext(Dispatchers.Main) { transfer = L("Downloading {0} · {1}%", item.name, percent(done, total)) }
                    }
                    check(store.load()?.scope == held.scope) { L("This file belongs to another identity") }
                    if (cacheGeneration != MediaLocalFiles.generation) throw CancellationException("Cache cleared")
                    check(partial.renameTo(file)) { L("Could not keep the downloaded file") }
                    NetworkContentCache.wrote(context, item.size)
                } finally { partial.delete() }
            }
            file.setLastModified(System.currentTimeMillis())
            file
        }
    }
    fun upload(uris: List<Uri>, parent: String) = work {
        val held = identity ?: error(L("Connect to your node first"))
        Uploads.add(context, held, uris, parent)
    }
    fun cancelUpload(id: String) {
        val held = identity ?: return
        scope.launch {
            try {
                val result = Uploads.cancel(context, held, id)
                if (identity?.scope == held.scope) {
                    when (result) {
                        UploadCancellation.CANCELLED -> {
                            uploadItems = uploadItems.filterNot { it.id == id }
                        }
                        UploadCancellation.SAVING -> {
                            uploadItems = uploadItems.map { if (it.id == id) it.copy(phase = UploadPhase.SAVING, cancellable = false) else it }
                            message = L("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled.")
                        }
                        UploadCancellation.PENDING -> {
                            uploadItems = uploadItems.map { if (it.id == id) it.copy(phase = UploadPhase.CANCELLING, cancellable = false) else it }
                            message = L("Cancellation pending. It will retry when you reopen the app.")
                        }
                    }
                    revision++
                    refreshListings(visible = false)
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { message = e.message }
        }
    }
    fun resumeUploads() {
        val held = identity ?: return
        work {
            uk.inoku.lifedrive.platform.PendingShares.drain(context, held)
            Uploads.resume(context, held)
        }
    }
    private fun observeUploads() {
        uploadObserver?.cancel()
        val held = identity ?: return
        uploadObserver = scope.launch {
            val metadata = context.getSharedPreferences("metadata-${held.scope}", Context.MODE_PRIVATE)
            var completed = metadata.getStringSet("observedUploads", emptySet()).orEmpty().toSet()
            combine(WorkManager.getInstance(context).getWorkInfosByTagFlow(Uploads.tag(held.scope)), Uploads.changes) { jobs, _ -> jobs }.collect { jobs ->
                if (identity?.scope != held.scope) return@collect
                val pending = withContext(Dispatchers.IO) {
                    Uploads.queue(context, held.scope).listFiles().orEmpty()
                        .filter { File(it, ".metadata.json").exists() }
                        .sortedBy { File(it, ".metadata.json").lastModified() }
                        .associate { directory ->
                            val name = runCatching { JSONObject(File(directory, ".metadata.json").readText()).getString("name") }.getOrDefault("File")
                            val error = runCatching { File(directory, ".last-error").readText().take(300) }.getOrDefault("")
                            "upload-job-${directory.name}" to Triple(name, error, File(directory, ".cancelled").exists())
                        }
                }
                if (identity?.scope != held.scope) return@collect
                val relevant = jobs.filter { job -> job.tags.any { it in pending } }
                uploadItems = pending.map { (tag, info) ->
                    val work = relevant.firstOrNull { tag in it.tags && !it.state.isFinished }
                    val phase = when {
                        info.third -> UploadPhase.CANCELLING
                        work?.state == WorkInfo.State.RUNNING ->
                            runCatching { UploadPhase.valueOf(work.progress.getString("phase").orEmpty()) }.getOrDefault(UploadPhase.WAITING)
                        work != null && work.runAttemptCount > 0 -> UploadPhase.RETRYING
                        work != null -> UploadPhase.WAITING
                        info.second.isNotBlank() || relevant.any { tag in it.tags && it.state.isFinished } -> UploadPhase.STOPPED
                        else -> UploadPhase.WAITING
                    }
                    UploadItem(tag.removePrefix("upload-job-"), info.first, phase,
                        percent = work?.progress?.getInt("percent", 0) ?: 0,
                        detail = if (phase == UploadPhase.STOPPED || phase == UploadPhase.RETRYING) info.second else "",
                        cancellable = phase != UploadPhase.CANCELLING && phase != UploadPhase.SAVING
                            && work?.progress?.getBoolean("cancellable", true) != false)
                }
                uploadsRunning = uploadItems.any { it.phase.active }
                val finished = jobs.filter { it.state == WorkInfo.State.SUCCEEDED && it.outputData.getBoolean("uploaded", false) }
                    .map { it.id.toString() }.toSet()
                if ((finished - completed).isNotEmpty()) {
                    // A read begun before this upload committed must not erase it.
                    revision++
                    refreshListings(visible = false)
                }
                metadata.edit().putStringSet("observedUploads", finished).apply()
                completed = finished
            }
        }
    }

}
fun percent(done: Long, total: Long) = if (total == 0L) 100 else (done.toDouble() / total * 100).toInt()
fun File.readBytesDigest(): ByteArray = inputStream().use { input -> val md = java.security.MessageDigest.getInstance("SHA-256"); val buffer = ByteArray(65536); while (true) { val n = input.read(buffer); if (n < 0) break; md.update(buffer, 0, n) }; md.digest() }
fun stageUri(context: Context, uri: Uri): File {
    var name = "File"
    context.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) name = it.getString(0) }
    val dir = File(context.cacheDir, "staging/${b64(randomBytes(12))}").apply { mkdirs() }
    val target = File(dir, validName(name))
    try { context.contentResolver.openInputStream(uri)?.use { input -> target.outputStream().use { input.copyTo(it) } } ?: error(L("The selected file could not be opened")) }
    catch (e: Exception) { dir.deleteRecursively(); throw e }
    return target
}
