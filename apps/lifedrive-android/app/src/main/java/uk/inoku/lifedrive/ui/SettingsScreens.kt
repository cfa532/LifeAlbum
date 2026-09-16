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
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Group { if (model.identity != null && model.identity?.transport != "legacy") SettingRow("My devices", action = { navigate("devices") }) else if (model.identity == null) SettingRow("Set up users", action = { model.pairing = true }) }
            Group("This phone") {
                SettingRow("Device name", model.identity?.label ?: "—", action = if (model.identity != null) {{ editor = "Device name" }} else null)
                SettingRow("Node", model.identity?.node ?: "—")
                SettingRow("LifeDrive", model.serverVersion.ifEmpty { "—" })
            }
            if (model.identity != null) {
                Group {
                    if (model.identity?.transport != "legacy") SettingRow("Auto sync", action = { navigate("sync") })
                    SettingRow("Sharing", action = { navigate("sharing") })
                    SettingRow("Resume uploads", action = { model.resumeUploads(retry = true) })
                    if (model.uploadStatus.isNotEmpty()) Text(model.uploadStatus, Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall)
                }
                if (model.identity?.transport != "legacy") Group("Files integration") {
                    var enabled by remember(model.identity?.scope) { mutableStateOf(model.settings().getBoolean("provider", false)) }
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Show LifeDrive in Files", Modifier.weight(1f))
                        Switch(enabled, { next -> model.exclusive {
                            if (next) { val health = withContext(Dispatchers.IO) { model.client().household.call("health") }; check(health.optInt("file_provider_writes") == 1) { "Update your LifeDrive node before enabling Files integration." } }
                            model.settings().edit().putBoolean("provider", next).commit(); enabled = next
                            model.context.contentResolver.notifyChange(DocumentsContract.buildRootsUri("${model.context.packageName}.documents"), null)
                        } }, enabled = !model.busy)
                    }
                    val providerError = model.settings().getString("provider-error", null)
                    if (providerError != null) {
                        Text(providerError, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error)
                        SettingRow("Retry Files saves", action = { model.exclusive { retryProviderSaves(model.context, model.identity!!); model.toast = "Files saved" } })
                    }
                }
                Group("Storage") {
                    SettingRow("Username", model.profile.optString("display_name", "Add username"), action = { editor = "Username" })
                    if (model.storage.optBoolean("usage_available")) SettingRow("Used", android.text.format.Formatter.formatShortFileSize(model.context, model.storage.optLong("used_bytes")))
                    SettingRow("Limit", "${model.storage.optLong("storage_max_gb")} GB", action = { editor = "Storage limit" })
                    if (model.storage.optBoolean("restart_required")) Text("Restart Leither to apply the new limit", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error)
                    SettingRow("Refresh", action = model::loadSettings)
                }
                Group { SettingRow("Forget this identity", destructive = true, action = { forget = true }) }
            }
        }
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
        Column(Modifier.fillMaxWidth().padding(16.dp)) {
            Text(row.optString("label", "Device"), style = MaterialTheme.typography.titleMedium)
            if (row.optString("id") == model.identity?.device) Text("This device", color = MaterialTheme.colorScheme.primary)
            Text("${row.optString("platform")} · ${row.optString("state")}", style = MaterialTheme.typography.bodySmall)
            if (row.optString("state") == "active") {
                if (model.identity?.manager == true) Row {
                    TextButton(onClick = { rename = row }, enabled = !model.busy) { Text("Rename") }
                    if (row.optString("id") != model.identity?.device) {
                        TextButton(onClick = { remove = row }, enabled = !model.busy) { Text("Remove access") }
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
    LaunchedEffect(model.identity?.scope) {
        while (true) { model.loadDevices(); delay(10000) }
    }
    fun invite(op: String) = model.exclusive {
        val result = withContext(Dispatchers.IO) { model.client().household.call(op) }
        val file = withContext(Dispatchers.IO) {
            val dir = File(model.context.cacheDir, "exports/${b64(randomBytes(12))}").apply { mkdirs() }
            File(dir, "LifeDrive-invitation.json").apply { writeText((result.optJSONObject("file") ?: result).toString(2)) }
        }
        shareAttachment(model.context, file, "application/json")
    }
    Column { PageBar("My devices", back) { IconButton(onClick = model::loadDevices) { Icon(Icons.Outlined.Refresh, "Refresh") } }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Group {
                SettingRow("Pair a browser", action = browser)
                if (model.identity?.manager == true) SettingRow("Pair another device", action = { if (!model.busy) invite("devices.invite") })
                if (model.identity?.admin == true) SettingRow("Invite another user", action = { if (!model.busy) invite("household.invite") })
            }
            Text("Pair your own devices with your drive, or invite another person to create their own private drive on this node.", Modifier.padding(horizontal = 32.dp), style = MaterialTheme.typography.bodySmall)
            if (model.pendingDevices.isNotEmpty()) Group("Waiting for approval") {
                model.pendingDevices.forEach { row -> Column(Modifier.padding(16.dp)) {
                    Text(row.optString("label", "New device")); Text("Match code: ${row.optString("verification_code")}", style = MaterialTheme.typography.titleMedium)
                    TextButton(onClick = { model.manage("devices.approve", mapOf("request_id" to row.optString("request_id"), "verification_code" to row.optString("verification_code"))) }, enabled = !model.busy) { Text("Approve this device") }
                } }
            }
            Group("My devices") { currentDevices.forEach { deviceRow(it) } }
            if (model.identity?.admin == true) Group("People on this node") { model.members.forEach { SettingRow(it.optString("display_name", "User"), it.optString("state")) } }
            if (model.busy) Row(Modifier.padding(24.dp), verticalAlignment = Alignment.CenterVertically) { CircularProgressIndicator(Modifier.size(22.dp)); Text("Preparing…", Modifier.weight(1f).padding(12.dp)); TextButton(onClick = model::cancel) { Text("Cancel") } }
        }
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
                if (address.isEmpty()) Text("Finding your node…", Modifier.padding(16.dp)) else {
                    Text(address, Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall)
                    SettingRow("Copy browser URL", action = { model.context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("LifeDrive", address)); model.toast = "Copied" })
                    SettingRow("Share browser URL", action = { shareText(model.context, address) })
                }
            }
            Button(onClick = { scanning = true }, Modifier.fillMaxWidth().padding(16.dp)) { Icon(Icons.Outlined.QrCodeScanner, null); Spacer(Modifier.width(8.dp)); Text("Scan browser QR code") }
            Text("Open the address in your browser, then scan its QR code here and approve. The browser receives its own removable session for your personal drive.", Modifier.padding(24.dp))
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
        IconButton(onClick = model::refresh) { Icon(Icons.Outlined.Refresh, "Refresh") }
    }
        if (model.identity == null) EmptyState("Not connected", "Tap here to connect to your node and browse your synced files.", onClick = { model.pairing = true })
        else Column(Modifier.verticalScroll(rememberScrollState())) {
            if (source.isEmpty()) Group { sources.forEach { name -> SettingRow(name, "${archives.count { it.name == name }} backup folders", if (name == "Photos") Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder, action = { source = name; model.loadDevices() }) } }
            else {
                SourceStatus(model, source)
                val selected = archives.filter { it.name == source }
                if (selected.isEmpty()) EmptyState("No $source backups listed", "Pull copies from your node with Refresh. To start copying from this phone, open Auto sync in Settings.")
                else Group { selected.forEach { folder ->
                    val root = if (folder.parent.endsWith("/iOS")) parentOf(folder.parent) else folder.parent
                    val device = model.devices.firstOrNull { it.optString("sync_root") == root }?.optString("label") ?: root.substringAfterLast('/')
                    // A phone that is gone should be able to take its backups
                    // with it. Revoking its access deliberately does not,
                    // because the copies belong to the person rather than to
                    // the phone that sent them -- so this is where they go, on
                    // the same trash-then-purge terms as any other delete.
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f)) { SettingRow(device, if (root == model.settings().getString("root", "")) "This device" else source, Icons.Outlined.Folder, action = { archive = folder.path }) }
                        IconButton(onClick = { discard = folder }, enabled = !model.busy) { Icon(Icons.Outlined.DeleteOutline, "Delete this backup folder") }
                    }
                } }
            }
        }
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

@Composable private fun SourceStatus(model: AppModel, source: String) {
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(source) { while (true) { delay(1000); tick++ } }
    val prefs = remember(tick, model.identity?.scope) { model.settings() }
    fun date(key: String) = prefs.getLong("$key-$source", 0).let { if (it == 0L) "Nothing yet" else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it)) }
    Group {
        Text(prefs.getString("status-$source", "Sync is off.").orEmpty(), Modifier.padding(16.dp))
        SettingRow("Saved copies", prefs.getInt("copies-$source", 0).toString())
        SettingRow("Latest backed up", date("latest"))
        SettingRow("Last completed", date("completed"))
        prefs.getString("error-$source", null)?.let { Text(it, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
    }
}

@Composable fun AutoSyncScreen(model: AppModel, back: () -> Unit) {
    val credential = model.identity ?: return
    val prefs = remember(credential.scope) { model.settings() }
    var photos by remember { mutableStateOf(prefs.getBoolean("Photos", false)) }
    var files by remember { mutableStateOf(prefs.getBoolean("Files", false)) }
    var wifi by remember { mutableStateOf(prefs.getBoolean("wifi", true)) }
    var folders by remember { mutableStateOf(prefs.getStringSet("folders", emptySet()).orEmpty().toSet()) }
    var consent by remember { mutableStateOf("") }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    fun schedule() { Backups.schedule(model.context, credential, true) }
    val photoPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
        photos = grants.any { it.value }
        prefs.edit().putBoolean("Photos", photos).commit()
        if (photos) { if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS); schedule() }
        else model.message = "Photo access is off. Allow access in Android Settings to enable photo sync."
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri -> if (uri != null) {
        if (uri.authority == "${model.context.packageName}.documents") model.message = "LifeDrive cannot back up its own Files location."
        else try {
            model.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            folders = folders + uri.toString(); prefs.edit().putStringSet("folders", folders).commit(); schedule()
        } catch (e: Exception) { model.message = e.message }
    } }
    Column { PageBar("Auto sync", back) { TextButton(onClick = ::schedule, enabled = photos || files) { Text("Sync now") } }
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Group("Photos") {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) { Text("Sync photos and videos", Modifier.weight(1f)); Switch(photos, { if (it) consent = "Photos" else { photos = false; prefs.edit().putBoolean("Photos", false).commit(); Backups.schedule(model.context, credential) } }) }
                if (Build.VERSION.SDK_INT >= 34 && photos && ContextCompat.checkSelfPermission(model.context, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == android.content.pm.PackageManager.PERMISSION_GRANTED && ContextCompat.checkSelfPermission(model.context, Manifest.permission.READ_MEDIA_IMAGES) != android.content.pm.PackageManager.PERMISSION_GRANTED) Text("Only selected photos can sync", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error)
                SettingRow("Photo access in Android Settings", action = { model.context.startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${model.context.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) })
            }
            SourceStatus(model, "Photos")
            Group("Android Files") {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) { Text("Sync selected folders", Modifier.weight(1f)); Switch(files, { if (it) consent = "Files" else { files = false; prefs.edit().putBoolean("Files", false).commit(); Backups.schedule(model.context, credential) } }) }
                folders.forEach { uri -> Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(DocumentFile.fromTreeUri(model.context, Uri.parse(uri))?.name ?: "Folder", Modifier.weight(1f))
                    IconButton(onClick = { folders = folders - uri; prefs.edit().putStringSet("folders", folders).commit(); Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }) { Icon(Icons.Outlined.Close, "Stop syncing this folder") }
                } }
                SettingRow("Choose folders…", action = { picker.launch(null) })
            }
            SourceStatus(model, "Files")
            Group("Network") { Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) { Text("Wi-Fi only", Modifier.weight(1f)); Switch(wifi, { wifi = it; prefs.edit().putBoolean("wifi", it).commit(); Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }) } }
            Group("Destination") { SettingRow("Node", credential.node); SettingRow("Folder", prefs.getString("root", "/Phone sync ${credential.scope.take(16)}").orEmpty()) }
            Text("Originals copy directly to your node, oldest first. Photos and Files run independently. Android controls background scheduling; Sync now resumes interrupted copies. Synced copies stay on the node if you delete the originals.", Modifier.padding(24.dp), style = MaterialTheme.typography.bodySmall)
            TextButton(onClick = { Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }, Modifier.padding(horizontal = 16.dp)) { Text("Stop current sync") }
        }
    }
    if (consent.isNotEmpty()) AlertDialog(onDismissRequest = { consent = "" }, title = { Text("Enable $consent sync?") }, text = { Text(if (consent == "Photos") "Allow LifeDrive to read your selected photos and videos and copy their originals to your node. It will check for new items in the background." else "Allow LifeDrive to read the folders you choose and copy their files to your node. Other apps’ private storage is not accessible.") },
        confirmButton = { TextButton(onClick = {
            if (consent == "Photos") photoPermission.launch(if (Build.VERSION.SDK_INT >= 34) arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) else if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO) else arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE))
            else { if (Build.VERSION.SDK_INT >= 33) notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS); files = true; prefs.edit().putBoolean("Files", true).commit(); schedule() }
            consent = ""
        }) { Text("Agree and enable") } }, dismissButton = { TextButton(onClick = { consent = "" }) { Text("Cancel") } })
}
