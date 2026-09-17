@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package uk.inoku.lifedrive.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.documentfile.provider.DocumentFile
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import uk.inoku.lifedrive.platform.*
import java.io.File
import java.text.DateFormat
import java.util.Date

@Composable fun SettingsScreen(model: AppModel, navigate: (String) -> Unit) {
    var editor by remember { mutableStateOf("") }; var forget by remember { mutableStateOf(false) }
    LaunchedEffect(model.identity?.scope) { model.loadSettings() }
    Column { PageBar("Settings")
        // Pull to reload profile, storage and version, as on iOS.
        PullToRefreshBox(isRefreshing = false, onRefresh = model::loadSettings, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Group { if (model.identity != null && model.identity?.transport != "legacy") SettingRow("My devices", icon = Icons.Outlined.Devices, action = { navigate("devices") }) else if (model.identity == null) SettingRow("Set up users", icon = Icons.Outlined.PersonAdd, action = { model.pairing = true }) }
            Group("This phone") {
                SettingRow("Device name", model.identity?.label ?: "—", editable = model.identity != null, action = if (model.identity != null) {{ editor = "Device name" }} else null)
                SettingRow("Node", model.identity?.node ?: "—")
                SettingRow("LifeDrive", model.serverVersion.ifEmpty { "—" })
            }
            if (model.identity != null) {
                Group {
                    if (model.identity?.transport != "legacy") SettingRow("Auto sync", icon = Icons.Outlined.Sync, action = { navigate("sync") })
                    SettingRow("Sharing", icon = Icons.Outlined.Link, action = { navigate("sharing") })
                }
                if (model.uploadStatus.isNotEmpty()) Group { Note(model.uploadStatus) }
                Group("Storage") {
                    SettingRow("Username", model.profile.optString("display_name", "Add username"), editable = true, action = { editor = "Username" })
                    if (model.storage.optBoolean("usage_available")) SettingRow("Used", android.text.format.Formatter.formatShortFileSize(model.context, model.storage.optLong("used_bytes")))
                    SettingRow("Limit", "${model.storage.optLong("storage_max_gb")} GB", editable = true, action = { editor = "Storage limit" })
                    if (model.storage.optBoolean("restart_required")) Note("Restart Leither to apply the new limit", error = true)
                }
                Group { ActionRow("Forget this identity", destructive = true) { forget = true } }
            }
        } }
    }
    if (forget) Confirm("Forget this identity?", "Remove this phone’s saved identity and stop backups. Files on the node stay there. Copies exported to other apps stay on this phone.", "Forget", { model.work { model.forget() } }, { forget = false })
    if (editor.isNotEmpty()) EditDialog(editor, when (editor) { "Device name" -> model.identity?.label.orEmpty(); "Username" -> model.profile.optString("display_name"); else -> model.storage.optLong("storage_max_gb").toString() }, save = { value ->
        when (editor) {
            "Device name" -> if (value.toByteArray().size <= 240 && value.none { it == '\n' || it == '\r' || it == '\u0000' }) model.manage("devices.rename", mapOf("device_id" to model.identity!!.device, "label" to value)) else model.message = "Enter a shorter device name on one line."
            "Username" -> model.saveSetting("profile_set", mapOf("display_name" to value, "bio" to model.profile.optString("bio"), "avatar_action" to "keep"))
            else -> if ((value.toLongOrNull() ?: 0) in 1..9_223_372_036L) model.saveSetting("storage_set_limit", mapOf("storage_max_gb" to value)) else model.message = "Enter a whole number from 1 to 9223372036 GB."
        }
    }, dismiss = { editor = "" })
}

@Composable fun DevicesScreen(model: AppModel, back: () -> Unit, browser: () -> Unit) {
    var rename by remember { mutableStateOf<org.json.JSONObject?>(null) }; var remove by remember { mutableStateOf<org.json.JSONObject?>(null) }
    var forget by remember { mutableStateOf<org.json.JSONObject?>(null) }
    val now = System.currentTimeMillis() / 1000
    // A device that has just lost access still belongs here -- removing access
    // has to visibly change something -- so keep it for a day, then drop it
    // from the screen. A browser session that timed out is "expired" rather
    // than "revoked" and counts the same way, from the moment it died.
    val currentDevices = model.devices.filter { row ->
        val lostAccessAt = row.optLong("revoked_at").takeIf { it > 0 }
            ?: row.optLong("expires_at").takeIf { it > 0 }
        row.optString("state") == "active" ||
            (lostAccessAt != null && now - lostAccessAt <= 24 * 60 * 60)
    }
    val deviceRow: @Composable (org.json.JSONObject) -> Unit = { row ->
        Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 12.dp, bottom = 4.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(row.optString("label", "Device"), Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyLarge)
                if (row.optString("id") == model.identity?.device) Text("This device", Modifier.padding(start = 8.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
            }
            Text("${row.optString("platform")} · ${row.optString("state")}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (model.identity?.manager != true) Spacer(Modifier.height(8.dp)) // No action buttons below to pad the row.
            if (row.optString("state") == "active") {
                if (model.identity?.manager == true) Row {
                    TextButton(onClick = { rename = row }, enabled = !model.busy) { Text("Rename") }
                    if (row.optString("id") != model.identity?.device) {
                        TextButton(onClick = { remove = row }, enabled = !model.busy, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("Remove access") }
                    }
                }
                if (model.identity?.manager == true && !row.optBoolean("manage_devices") && row.optString("platform") != "browser") TextButton(onClick = { model.manage("devices.promote", mapOf("device_id" to row.optString("id"))) }, enabled = !model.busy) { Text("Allow device management") }
            } else if (model.identity?.manager == true) {
                // Deleting the record of a device that already lost access. The
                // node keeps that record otherwise, and it is the history, not
                // the active devices, that fills its 256-device limit.
                TextButton(onClick = { forget = row }, enabled = !model.busy) { Text("Forget") }
            }
        }
    }
    // Loaded when the screen opens and on pull, as on iOS. Polling for as long
    // as the screen stayed open sent two node requests every ten seconds.
    var invitedAt by remember { mutableStateOf<Long?>(null) }
    LaunchedEffect(model.identity?.scope) { model.loadDevices() }
    // After inviting a device, watch for its approval request until one shows
    // or the node's ten-minute invitation window closes.
    LaunchedEffect(invitedAt) {
        val since = invitedAt ?: return@LaunchedEffect
        while (model.pendingDevices.isEmpty() && System.currentTimeMillis() < since + 600_000) {
            delay(4000)
            model.loadDevices()
        }
    }
    fun invite(op: String) = model.exclusive {
        val result = withContext(Dispatchers.IO) { model.client().household.call(op) }
        if (op == "devices.invite") invitedAt = System.currentTimeMillis()
        val file = withContext(Dispatchers.IO) {
            val dir = File(model.context.cacheDir, "exports/${b64(randomBytes(12))}").apply { mkdirs() }
            File(dir, "LifeDrive-invitation.json").apply { writeText((result.optJSONObject("file") ?: result).toString(2)) }
        }
        shareAttachment(model.context, file, "application/json")
    }
    Column { PageBar("My devices", back)
        PullToRefreshBox(isRefreshing = false, onRefresh = model::loadDevices, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            Group(footer = "Pair your own devices with your drive, or invite another person to create their own private drive on this node.") {
                SettingRow("Pair a browser", icon = Icons.Outlined.Computer, action = browser)
                if (model.identity?.manager == true) ActionRow("Pair another device", Icons.Outlined.AddToHomeScreen, enabled = !model.busy) { invite("devices.invite") }
                if (model.identity?.admin == true) ActionRow("Invite another user", Icons.Outlined.PersonAdd, enabled = !model.busy) { invite("household.invite") }
            }
            if (model.pendingDevices.isNotEmpty()) Group("Waiting for approval") {
                model.pendingDevices.forEach { row -> Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(row.optString("label", "New device"), style = MaterialTheme.typography.bodyLarge)
                    Text("Match code: ${row.optString("verification_code")}", style = MaterialTheme.typography.titleMedium.copy(fontFamily = FontFamily.Monospace))
                    Button(onClick = { model.manage("devices.approve", mapOf("request_id" to row.optString("request_id"), "verification_code" to row.optString("verification_code"))) }, enabled = !model.busy) { Text("Approve this device") }
                } }
            }
            Group("My devices") { currentDevices.forEach { deviceRow(it) } }
            if (model.identity?.admin == true) Group("People on this node") { model.members.forEach { SettingRow(it.optString("display_name", "User"), it.optString("state")) } }
            if (model.busy) Surface(Modifier.fillMaxWidth().padding(16.dp), shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                Row(Modifier.padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp); Text("Preparing…", Modifier.weight(1f).padding(horizontal = 12.dp)); TextButton(onClick = model::cancel) { Text("Cancel") }
                }
            }
        } }
    }
    rename?.let { row -> EditDialog("Device name", row.optString("label"), save = { model.manage("devices.rename", mapOf("device_id" to row.optString("id"), "label" to it)) }, dismiss = { rename = null }) }
    remove?.let { row -> Confirm("Remove access?", "It will stop receiving new files and updates. Copies already downloaded stay on that device.", "Remove access", { model.manage("devices.revoke", mapOf("device_id" to row.optString("id"))) }, { remove = null }) }
    forget?.let { row -> Confirm("Forget this device?", "It already has no access. This removes it from the list for good.", "Forget", { model.manage("devices.forget", mapOf("device_id" to row.optString("id"))) }, { forget = null }) }
}

@Composable fun BrowserScreen(model: AppModel, back: () -> Unit) {
    var address by remember { mutableStateOf("") }; var scanning by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf<Map<String, String>?>(null) }
    LaunchedEffect(model.identity?.scope) {
        try { address = withContext(Dispatchers.IO) { model.client().household.resolver.current() } + "/mm/$APP_ID:last/?household=1&n=${model.identity?.node}" }
        catch (e: CancellationException) { throw e } catch (e: Exception) { model.message = e.message }
    }
    Column { PageBar(if (scanning) "Scan browser code" else "Pair a browser", { if (scanning) scanning = false else back() })
        if (scanning) Scanner { text ->
            try { code = browserCode(text, model.identity ?: error("Pair this phone first")); scanning = false }
            catch (e: Exception) { scanning = false; model.message = e.message }
        } else Column(Modifier.verticalScroll(rememberScrollState())) {
            Group("Open LifeDrive on your computer") {
                if (address.isEmpty()) Note("Finding your node…") else {
                    Text(address, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace))
                    ActionRow("Copy browser URL", Icons.Outlined.ContentCopy) { model.context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("LifeDrive", address)); model.toast = "Copied" }
                    ActionRow("Share browser URL", Icons.Outlined.Share) { shareText(model.context, address) }
                }
            }
            Button(onClick = { scanning = true }, Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 8.dp)) {
                Icon(Icons.Outlined.QrCodeScanner, null, Modifier.size(ButtonDefaults.IconSize)); Spacer(Modifier.width(ButtonDefaults.IconSpacing)); Text("Scan browser QR code")
            }
            Text("Open the address in your browser, then scan its QR code here and approve. The browser receives its own removable session for your personal drive.", Modifier.padding(horizontal = 32.dp, vertical = 8.dp),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    code?.let { values -> AlertDialog(onDismissRequest = { code = null }, title = { Text("Pair ${values["label"]}?") },
        text = { Text("Keep this browser paired until it has been inactive for seven days. You can remove its access from My devices at any time.") },
        confirmButton = { TextButton(onClick = { code = null; model.exclusive { withContext(Dispatchers.IO) { model.client().household.call("devices.pair_browser", values) }; model.toast = "Browser paired. Your drive will open automatically."; back() } }) { Text("Approve browser") } },
        dismissButton = { TextButton(onClick = { code = null }) { Text("Cancel") } }) }
}

@Composable fun SyncedScreen(model: AppModel, settings: () -> Unit) {
    var source by rememberSaveable { mutableStateOf("") }; var archive by rememberSaveable { mutableStateOf("") }; var trash by rememberSaveable { mutableStateOf(false) }
    var discard by remember { mutableStateOf<DriveObject?>(null) }
    if (trash) { FilesScreen(model, area = "backups", initialTrash = true, back = { trash = false }); return }
    if (archive.isNotEmpty()) { FilesScreen(model, initialPath = archive, area = "backups", back = { archive = "" }); return }
    BackHandler(source.isNotEmpty()) { source = "" }
    val folders = model.backups.filter { it.folder }
    val roots = folders.filter { it.parent == "/" }.map { it.path }.toSet()
    val archives = folders.filter { it.parent in roots && it.name != "iOS" || (it.parent.endsWith("/iOS") && parentOf(it.parent) in roots && it.name in listOf("Photos", "Files")) }
    val sources = (listOf("Photos", "Files") + archives.map { it.name }.filter { it !in listOf("Photos", "Files") }.sorted()).distinct()
    Column { PageBar(source.ifEmpty { "Synced" }, if (source.isNotEmpty()) {{ source = "" }} else null) {
        if (source.isEmpty()) { IconButton(onClick = { trash = true }) { Icon(Icons.Outlined.DeleteOutline, "Backup Trash") }; IconButton(onClick = settings) { Icon(Icons.Outlined.Settings, "Auto sync settings") } }
        else TextButton(onClick = { model.identity?.let { Backups.schedule(model.context, it, true) } }) { Text("Sync now") }
    }
        if (model.identity == null) EmptyState("Not connected", "Tap here to connect to your node and browse your synced files.", Icons.Outlined.CloudOff, onClick = { model.pairing = true })
        // Pull to refresh, as on iOS, instead of a toolbar button.
        else PullToRefreshBox(isRefreshing = model.refreshing, onRefresh = model::refresh, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            if (source.isEmpty()) Group { sources.forEach { name -> SettingRow(name, icon = if (name == "Photos") Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder, detail = archives.count { it.name == name }.let { if (it == 0) "No backups listed" else "$it backup folder${if (it == 1) "" else "s"}" }, action = { source = name; model.loadDevices() }) } }
            else {
                SyncedSourceStatus(model, source)
                val selected = archives.filter { it.name == source }
                if (selected.isEmpty()) EmptyState("No $source backups listed", "Pull to refresh copies saved on your node. To start copying from this phone, open Auto sync in Settings.", if (source == "Photos") Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder)
                else Group { selected.forEach { folder ->
                    val root = if (folder.parent.endsWith("/iOS")) parentOf(folder.parent) else folder.parent
                    val device = model.devices.firstOrNull { it.optString("sync_root") == root }?.optString("label") ?: root.substringAfterLast('/')
                    // A phone that is gone should be able to take its backups
                    // with it. Revoking its access deliberately does not,
                    // because the copies belong to the person rather than to
                    // the phone that sent them -- so this is where they go, on
                    // the same trash-then-purge terms as any other delete.
                    SwipeToReveal("Delete", { discard = folder }, enabled = !model.busy) {
                        SettingRow(device, icon = Icons.Outlined.Folder, detail = if (root == model.settings().getString("root", "")) "This device" else source, action = { archive = folder.path })
                    }
                } }
            }
        } }
    }
    discard?.let { folder ->
        val root = if (folder.parent.endsWith("/iOS")) parentOf(folder.parent) else folder.parent
        SyncedFolderDelete(model, folder, root == model.settings().getString("root", "")) { discard = null }
    }
}

@Composable private fun SyncedFolderDelete(model: AppModel, folder: DriveObject, thisDevice: Boolean, dismiss: () -> Unit) {
    Confirm("Delete this backup folder?",
        if (thisDevice) "Everything this phone has backed up here goes to Backup Trash, and Auto sync starts the folder again on its next pass. Emptying that trash is what frees the space on your node."
        else "Everything in it goes to Backup Trash. Emptying that trash is what frees the space on your node.",
        "Move to Backup Trash", { model.mutate("object_trash", "backups", mapOf("path" to folder.path), folder) }, dismiss)
}

/** The top of a Synced source page, laid out as on iOS: the overall sync state heads one section holding this source's latest backup and status. */
@Composable private fun SyncedSourceStatus(model: AppModel, source: String) {
    val credential = model.identity ?: return
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(source) { while (true) { delay(1000); tick++ } }
    val prefs = remember(tick, credential.scope) { model.settings() }
    val running by remember(credential.scope) { androidx.work.WorkManager.getInstance(model.context).getWorkInfosByTagFlow(Backups.tag(credential.scope)) }
        .collectAsState(emptyList())
    val syncing = running.any { it.state == androidx.work.WorkInfo.State.RUNNING }
    val latest = prefs.getLong("latest-$source", 0)
    Group(if (syncing) "Syncing…" else if (prefs.getBoolean("Photos", false) || prefs.getBoolean("Files", false)) "Auto sync is on." else "Auto sync is off.",
        footer = "Your node commits new backups overnight. Your other nodes receive them after that, or right away when you commit now.", busy = syncing) {
        SettingRow(if (source == "Photos") "Latest photo backed up" else "Latest file backed up",
            if (latest == 0L) "Nothing yet" else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(latest)), valueLines = 2)
        SettingRow("Status", prefs.getString("status-$source", "Sync is off.").orEmpty(), valueLines = 4)
        prefs.getString("error-$source", null)?.let { Note(it, error = true) }
        ActionRow("Commit now", enabled = !model.busy) { model.commitBackupsNow() }
    }
}

/**
 * A source's status rows, inside its own section as on iOS: what it is doing
 * (with a spinner while a pass runs), the newest item backed up, how many copies
 * are saved, and when a pass last completed.
 */
@Composable private fun SourceStatus(model: AppModel, source: String, enabled: Boolean) {
    val credential = model.identity ?: return
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(source) { while (true) { delay(1000); tick++ } }
    val prefs = remember(tick, credential.scope) { model.settings() }
    val jobs by remember(credential.scope) { androidx.work.WorkManager.getInstance(model.context).getWorkInfosByTagFlow(Backups.tag(credential.scope)) }
        .collectAsState(emptyList())
    val running = enabled && jobs.any { it.state == androidx.work.WorkInfo.State.RUNNING }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Text("Status", style = MaterialTheme.typography.bodyLarge)
        Spacer(Modifier.width(16.dp).weight(1f))
        if (running) { CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp); Spacer(Modifier.width(8.dp)) }
        Text(prefs.getString("status-$source", "Sync is off.").orEmpty(), color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyLarge, textAlign = androidx.compose.ui.text.style.TextAlign.End, maxLines = 4)
    }
    val latest = prefs.getLong("latest-$source", 0)
    SettingRow(if (source == "Photos") "Latest photo backed up" else "Latest file backed up",
        if (latest == 0L) "Nothing yet" else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(latest)), valueLines = 2)
    SettingRow("Saved", prefs.getInt("copies-$source", 0).toString())
    val completed = prefs.getLong("completed-$source", 0)
    if (completed != 0L) SettingRow("Last completed", android.text.format.DateUtils.getRelativeTimeSpanString(completed, System.currentTimeMillis(), android.text.format.DateUtils.MINUTE_IN_MILLIS).toString())
    prefs.getString("error-$source", null)?.let { Note(it, error = true) }
}

/** Laid out as iOS's Auto sync: each source's switch, access and status in one section, then network and Files, then where copies go. */
@Composable fun AutoSyncScreen(model: AppModel, back: () -> Unit) {
    val credential = model.identity ?: return
    val prefs = remember(credential.scope) { model.settings() }
    var photos by remember { mutableStateOf(prefs.getBoolean("Photos", false)) }
    var files by remember { mutableStateOf(prefs.getBoolean("Files", false)) }
    var wifi by remember { mutableStateOf(prefs.getBoolean("wifi", true)) }
    var folders by remember { mutableStateOf(prefs.getStringSet("folders", emptySet()).orEmpty().toSet()) }
    var consent by remember { mutableStateOf("") }
    var help by remember { mutableStateOf("") }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    fun schedule() { Backups.schedule(model.context, credential, true) }
    var locations by remember { mutableStateOf(ContextCompat.checkSelfPermission(model.context, Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED) }
    val photoPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
        photos = grants.filterKeys { it != Manifest.permission.ACCESS_MEDIA_LOCATION }.any { it.value }
        locations = grants[Manifest.permission.ACCESS_MEDIA_LOCATION] == true
        prefs.edit().putBoolean("Photos", photos).commit()
        if (photos) { if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS); schedule() }
        else model.message = "Photo access is off. Allow access in Android Settings to enable photo sync."
    }
    val locationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { locations = it; if (it) schedule() }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri -> if (uri != null) {
        if (uri.authority == "${model.context.packageName}.documents") model.message = "LifeDrive cannot back up its own Files location."
        else try {
            model.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            folders = folders + uri.toString(); prefs.edit().putStringSet("folders", folders).commit(); schedule()
        } catch (e: Exception) { model.message = e.message }
    } }
    val root = prefs.getString("root", "/Phone sync ${credential.scope.take(16)}").orEmpty()
    Column { PageBar("Auto sync", back) { TextButton(onClick = ::schedule, enabled = photos || files) { Text("Sync now") } }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Group("Photos", help = { help = "Photos" }) {
                ToggleRow("Sync photos and videos", photos) { if (it) consent = "Photos" else { photos = false; prefs.edit().putBoolean("Photos", false).commit(); Backups.schedule(model.context, credential) } }
                if (Build.VERSION.SDK_INT >= 34 && photos && ContextCompat.checkSelfPermission(model.context, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == android.content.pm.PackageManager.PERMISSION_GRANTED && ContextCompat.checkSelfPermission(model.context, Manifest.permission.READ_MEDIA_IMAGES) != android.content.pm.PackageManager.PERMISSION_GRANTED) Note("Only selected photos can sync", error = true)
                if (photos && !locations) {
                    Note("Photo locations are removed from backups until LifeDrive may read them.", error = true)
                    ActionRow("Allow photo locations") { locationPermission.launch(Manifest.permission.ACCESS_MEDIA_LOCATION) }
                }
                ActionRow("Photo access in Android Settings") { model.context.startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${model.context.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                SourceStatus(model, "Photos", photos)
            }
            Group("Android Files", help = { help = "Files" }) {
                ToggleRow("Sync selected folders", files) { if (it) consent = "Files" else { files = false; prefs.edit().putBoolean("Files", false).commit(); Backups.schedule(model.context, credential) } }
                folders.forEach { uri -> Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Folder, null, Modifier.size(24.dp), tint = MaterialTheme.colorScheme.primary); Spacer(Modifier.width(14.dp))
                    Text(DocumentFile.fromTreeUri(model.context, Uri.parse(uri))?.name ?: "Folder", Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                    IconButton(onClick = { folders = folders - uri; prefs.edit().putStringSet("folders", folders).commit(); Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }) { Icon(Icons.Outlined.RemoveCircleOutline, "Stop syncing this folder", tint = MaterialTheme.colorScheme.error) }
                } }
                ActionRow("Choose folders…") { picker.launch(null) }
                SourceStatus(model, "Files", files)
            }
            Group {
                ToggleRow("Wi-Fi only", wifi) { wifi = it; prefs.edit().putBoolean("wifi", it).commit(); Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }
                // Adds LifeDrive as a location in the system Files picker, where iOS puts its Apple Files switch.
                var enabled by remember(model.identity?.scope) { mutableStateOf(model.settings().getBoolean("provider", false)) }
                ToggleRow("Show LifeDrive in Files", enabled, enabled = !model.busy) { next -> model.exclusive {
                    if (next) { val health = withContext(Dispatchers.IO) { model.client().household.call("health") }; check(health.optInt("file_provider_writes") == 1) { "Update your LifeDrive node before enabling Files integration." } }
                    model.settings().edit().putBoolean("provider", next).commit(); enabled = next
                    model.context.contentResolver.notifyChange(DocumentsContract.buildRootsUri("${model.context.packageName}.documents"), null)
                } }
                val providerError = model.settings().getString("provider-error", null)
                if (providerError != null) {
                    Note(providerError, error = true)
                    ActionRow("Retry Files saves") { model.exclusive { retryProviderSaves(model.context, model.identity!!); model.toast = "Files saved" } }
                }
            }
            Group("Destination") {
                SettingRow("User", model.profile.optString("display_name").ifEmpty { "—" })
                SettingRow("This device", credential.label)
                // Truncated in the middle, as on iOS: the ends of an ID or a path are what tell them apart.
                SettingRow("Node", credential.node, middleEllipsis = true)
                SettingRow("Photos", "$root/Photos", middleEllipsis = true)
                SettingRow("Files", "$root/Files", middleEllipsis = true)
            }
            Spacer(Modifier.height(16.dp))
        }
    }
    if (help.isNotEmpty()) AlertDialog(onDismissRequest = { help = "" }, title = { Text(if (help == "Photos") "Photos" else "Android Files") },
        text = { Text(if (help == "Photos") "Copies existing and future allowed photos and videos, with their originals. Original media may include location metadata."
            else "Includes files in selected folders and their subfolders. Android does not give LifeDrive access to other apps’ private storage.") },
        confirmButton = { TextButton(onClick = { help = "" }) { Text("OK") } })
    if (consent.isNotEmpty()) AlertDialog(onDismissRequest = { consent = "" }, title = { Text(if (consent == "Photos") "Enable photo sync?" else "Enable folder sync?") },
        text = { Text(if (consent == "Photos") "Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node ${credential.node} in $root/Photos. Sync never deletes originals. You can turn this off anytime."
            else "Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node ${credential.node} in $root/Files. Sync never deletes originals. You can remove folders or turn this off anytime.") },
        confirmButton = { TextButton(onClick = {
            if (consent == "Photos") photoPermission.launch(arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION) + if (Build.VERSION.SDK_INT >= 34) arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) else if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO) else arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE))
            else {
                if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS); files = true; prefs.edit().putBoolean("Files", true).commit(); schedule()
                if (folders.isEmpty()) picker.launch(null)
            }
            consent = ""
        }) { Text("Agree and enable") } }, dismissButton = { TextButton(onClick = { consent = "" }) { Text("Cancel") } })
}
