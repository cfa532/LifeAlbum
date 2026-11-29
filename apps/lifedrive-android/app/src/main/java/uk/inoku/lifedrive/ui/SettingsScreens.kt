@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package uk.inoku.lifedrive.ui

import uk.inoku.lifedrive.core.L
import uk.inoku.lifedrive.BuildConfig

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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.core.content.ContextCompat
import androidx.documentfile.provider.DocumentFile
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import uk.inoku.lifedrive.platform.*
import java.io.File
import java.text.DateFormat
import java.util.Date

// Mainland reviewers require the always-available policy entry to open the
// ICP-filed Chinese site; the global English site stays for other languages,
// matching the first-launch consent link in PrivacyConsent.
private fun siteUrl(path: String) =
    if (Localization.language() == "zh-Hans") "https://lepan.org.cn$path" else "https://lepan.org$path"

@Composable fun SettingsScreen(model: AppModel, navigate: (String) -> Unit) {
    var editor by remember { mutableStateOf("") }; var forget by remember { mutableStateOf(false) }
    LaunchedEffect(model.identity?.scope) { model.loadSettings(automatically = true) }
    Column { PageBar(L("Settings"))
        PullToRefreshBox(isRefreshing = false, onRefresh = model::loadSettings, modifier = Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 24.dp)) {
                val identity = model.identity
                if (identity == null) {
                    InsetSection(L("Set up users"), L("Connect this phone to your node to use files, backups, and device settings. Choose an identity file or paste an invitation in Set up users.")) {
                        SettingsListRow(L("Set up users"), accent = true, action = { model.pairing = true })
                    }
                } else if (identity.transport != "legacy") {
                    InsetSection { SettingsListRow(L("My devices"), navigation = true, action = { navigate("devices") }) }
                }
                InsetSection {
                    SettingsListRow(L("Device name"), identity?.label ?: "—", action = if (identity != null) {{ editor = "Device name" }} else null)
                    InsetDivider()
                    NodeIdentityRow(model, identity?.node)
                    if (identity != null) {
                        if (identity.transport != "legacy") {
                            InsetDivider()
                            SettingsListRow(L("Auto sync"), navigation = true, action = { navigate("sync") })
                        }
                    }
                }
                if (identity != null) {
                    if (model.uploadStatus.isNotEmpty()) InsetSection { Note(model.uploadStatus) }
                    InsetSection(L("Storage")) {
                        SettingsListRow(L("Username"), model.profile.optString("display_name").ifBlank { L("Add username") }, action = { editor = "Username" })
                        model.storage?.let { storage ->
                            InsetDivider()
                            SettingsListRow(L("Limit"), "${storage.optLong("storage_max_gb")} GB", action = { editor = "Storage limit" })
                            if (storage.optBoolean("usage_available")) {
                                InsetDivider()
                                SettingsListRow(L("Used"), android.text.format.Formatter.formatShortFileSize(model.context, storage.optLong("used_bytes")))
                            }
                            if (storage.optBoolean("restart_required")) Note(L("Restart Leither to apply the new limit"), error = true)
                            // Same row and place as iOS's Storage section.
                            storage.optLong("leither_port").takeIf { it > 0 }?.let { port ->
                                var showingPortHelp by remember { mutableStateOf(false) }
                                InsetDivider()
                                SettingsListRow(L("Leither port"), port.toString(), help = { showingPortHelp = true })
                                if (showingPortHelp) AlertDialog(onDismissRequest = { showingPortHelp = false }, title = { Text(L("Leither port")) },
                                    text = { Text(L("To reach LePan from outside, forward TCP port {0} on your router to port {0} on the Leither service. Without it, LePan works on your home network only, which is safer.", port)) },
                                    confirmButton = { TextButton(onClick = { showingPortHelp = false }) { Text(L("OK")) } })
                            }
                        }
                    }
                    if (identity.transport != "legacy") FilesIntegrationSettings(model)
                }
                if (model.appUpdater.supported && identity != null &&
                    (model.appUpdater.available != null || model.appUpdater.status != null)) InsetSection(L("Updates")) {
                    // Checking and download progress stay silent; only actionable states are shown.
                    val update = model.appUpdater.available
                    if (!model.appUpdater.downloading && update != null)
                        SettingsListRow(L("Download update {0}", update.versionName), accent = true,
                            action = { model.appUpdater.startDownload(model.context) })
                    model.appUpdater.status?.let { Note(it) }
                }
                InsetSection {
                    SettingsListRow(L(if (model.clearingCache) "Clearing cache…" else "Clear cache"), accent = true,
                        enabled = !model.clearingCache, action = { model.clearCache() })
                    if (model.clearingCache) LinearProgressIndicator(Modifier.fillMaxWidth())
                    InsetDivider()
                    SettingsListRow(L("Support"), accent = true, action = {
                        model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(siteUrl("/support"))).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    })
                    InsetDivider()
                    SettingsListRow(L("Privacy policy"), accent = true, action = {
                        model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(siteUrl("/privacy"))).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    })
                    InsetDivider()
                    SettingsListRow(L("Delete your data"), accent = true, action = {
                        model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(siteUrl("/delete-data"))).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    })
                }
                if (identity != null) InsetSection {
                    SettingsListRow(L("Forget this device"), destructive = true, action = { forget = true })
                }
                Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("${L("LifeDrive")} ${model.serverVersion.ifEmpty { "—" }}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("${L("App version")} ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
    if (forget) Confirm(L("Forget this device?"), L("Remove this phone’s saved identity and stop backups. Files on the node stay there. Copies exported to other apps stay on this phone."), L("Forget"), { model.work { model.forget() } }, { forget = false })
    if (editor == "Device name") model.identity?.let { held ->
        DeviceNameDialog(model, held.device, held.label) { editor = "" }
    }
    else if (editor.isNotEmpty()) EditDialog(editor, when (editor) { "Username" -> model.profile.optString("display_name"); else -> model.storage?.optLong("storage_max_gb")?.toString().orEmpty() }, save = { value ->
        when (editor) {
            "Username" -> model.saveSetting("profile_set", mapOf("display_name" to value, "bio" to model.profile.optString("bio"), "avatar_action" to "keep"))
            else -> if ((value.toLongOrNull() ?: 0) in 1..9_223_372_036L) model.saveSetting("storage_set_limit", mapOf("storage_max_gb" to value)) else model.message = L("Enter a whole number from 1 to 9223372036 GB.")
        }
    }, dismiss = { editor = "" }, supportingText = if (editor == "Storage limit") L("After changing the storage limit, you must restart the Leither service.") else null)
}

/** Shows the node's name; a long press still copies the complete ID. */
@Composable private fun NodeIdentityRow(model: AppModel, node: String?) {
    SettingsListRow(L("Node"), model.nodeLabel?.takeIf { it.isNotBlank() } ?: "—", middleEllipsis = true,
        onLongClick = if (!node.isNullOrBlank()) {{
            model.context.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newPlainText(L("Node"), node))
        }} else null)
}

/** Settings uses plain labels, trailing values and inset separators like the iOS form. */
@Composable internal fun SettingsListRow(title: String, value: String = "", navigation: Boolean = false,
    accent: Boolean = false, destructive: Boolean = false, enabled: Boolean = true,
    middleEllipsis: Boolean = false, onLongClick: (() -> Unit)? = null, icon: ImageVector? = null,
    help: (() -> Unit)? = null, action: (() -> Unit)? = null) {
    val titleColor = when {
        destructive -> MaterialTheme.colorScheme.error
        accent -> MaterialTheme.colorScheme.primary
        else -> MaterialTheme.colorScheme.onSurface
    }.let { if (enabled) it else it.copy(alpha = 0.38f) }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
        .then(when {
            onLongClick != null -> Modifier.combinedClickable(enabled = enabled, onLongClickLabel = L("Copy"), onLongClick = onLongClick, onClick = { action?.invoke() })
            action != null -> Modifier.clickable(enabled = enabled, onClick = action)
            else -> Modifier
        })
        .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        if (icon != null) Icon(icon, null, Modifier.size(24.dp), tint = titleColor)
        if (help == null) Text(title, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge, color = titleColor)
        // The same info button as ToggleRow's, right after the title.
        // Unweighted, so the title keeps its width and the value takes the rest.
        else Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = titleColor)
            Box(Modifier.padding(start = 4.dp).size(28.dp).clickable(role = androidx.compose.ui.semantics.Role.Button, onClick = help), contentAlignment = Alignment.Center) {
                Icon(Icons.Outlined.Info, L("About {0}", title), Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
            }
        }
        if (value.isNotEmpty()) {
            Text(value, Modifier.weight(1.4f), textAlign = TextAlign.End, style = MaterialTheme.typography.bodyLarge,
                color = if (action != null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = if (middleEllipsis) 1 else 2,
                overflow = if (middleEllipsis) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis)
        }
        if (navigation) Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.outline)
    }
}

@Composable private fun DeviceNameDialog(model: AppModel, deviceID: String, initial: String, dismiss: () -> Unit) {
    var value by rememberSaveable(deviceID) { mutableStateOf(initial) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(onDismissRequest = { if (!saving) dismiss() }, title = { Text(L("Device name")) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(value, { value = it; error = null }, label = { Text(L("Device name")) }, singleLine = true,
                enabled = !saving, isError = error != null)
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (saving) LinearProgressIndicator(Modifier.fillMaxWidth())
        }
    }, confirmButton = {
        TextButton(enabled = !saving && value.isNotBlank(), onClick = {
            saving = true
            scope.launch {
                try {
                    error = model.renameDevice(deviceID, value)
                    if (error == null) dismiss()
                } finally { saving = false }
            }
        }) { Text(L("Save")) }
    }, dismissButton = { TextButton(enabled = !saving, onClick = dismiss) { Text(L("Cancel")) } })
}

@Composable private fun DeviceAction(title: String, enabled: Boolean, destructive: Boolean = false, action: () -> Unit) {
    TextButton(
        onClick = action,
        enabled = enabled,
        contentPadding = PaddingValues(0.dp),
        colors = ButtonDefaults.textButtonColors(contentColor = if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary)
    ) { Text(title, style = MaterialTheme.typography.bodyLarge) }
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
        Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(row.optString("label", L("Device")), Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
                if (row.optString("id") == model.identity?.device) Surface(Modifier.padding(start = 8.dp), shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.primary) {
                    Text(L("This device"), Modifier.padding(horizontal = 7.dp, vertical = 3.dp), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onPrimary)
                }
            }
            Text("${row.optString("platform")} · ${L(row.optString("state"))}", style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            val lastSeen = row.optLong("last_seen")
            if (lastSeen > 0) Text(
                L("Last active: {0}", android.text.format.DateUtils.getRelativeTimeSpanString(
                    lastSeen * 1000, System.currentTimeMillis(), android.text.format.DateUtils.MINUTE_IN_MILLIS
                ).toString()),
                style = MaterialTheme.typography.bodySmall
            )
            if (row.optString("state") == "active") {
                if (model.identity?.manager == true) FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    DeviceAction(L("Rename"), !model.busy) { rename = row }
                    if (!row.optBoolean("manage_devices") && row.optString("platform") != "browser")
                        DeviceAction(L("Allow device management"), !model.busy) {
                            model.manage("devices.promote", mapOf("device_id" to row.optString("id")))
                        }
                    if (row.optString("id") != model.identity?.device)
                        DeviceAction(L("Remove access"), !model.busy, destructive = true) { remove = row }
                }
            } else if (model.identity?.manager == true) {
                DeviceAction(L("Forget"), !model.busy) { forget = row }
            }
        }
    }
    // Loaded when the screen opens and on pull, as on iOS. Polling for as long
    // as the screen stayed open sent two node requests every ten seconds.
    LaunchedEffect(model.identity?.scope) { model.loadDevices(automatically = true) }
    // What the other device scans, and the file behind "Send invitation".
    var invitation by remember { mutableStateOf<Pair<String, File>?>(null) }
    fun invite(op: String) = model.exclusive {
        val result = withContext(Dispatchers.IO) { model.client().household.call(op) }
        // Watched from the model, so the approve button appears on any page.
        if (op == "devices.invite") model.watchForApprovalRequests()
        val body = result.optJSONObject("file") ?: result
        val file = withContext(Dispatchers.IO) {
            val dir = File(model.context.cacheDir, "exports/${b64(randomBytes(12))}").apply { mkdirs() }
            File(dir, "LifeDrive-invitation.json").apply { writeText(body.toString(2)) }
        }
        invitation = invitationQrPayload(body) to file
    }
    // The other device scanned the code and is waiting: the dialog would cover the approve button.
    LaunchedEffect(model.pendingDevices.size, invitation) {
        if (invitation != null && model.pendingDevices.isNotEmpty()) invitation = null
    }
    invitation?.let { (payload, file) ->
        InvitationQrDialog(payload, onSend = { shareAttachment(model.context, file, "application/json") }, onDone = { invitation = null })
    }
    Column { PageBar(L("My devices"), back)
        PullToRefreshBox(isRefreshing = false, onRefresh = model::loadDevices, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 24.dp)) {
            if (model.identity?.admin == true && model.members.isNotEmpty()) InsetSection(L("People on this node"), separated = true) { model.members.forEach { SettingsListRow(it.optString("display_name", L("User")), L(it.optString("state"))) } }
            InsetSection(separated = true) {
                SettingsListRow(L("Pair a browser"), navigation = true, accent = true, action = browser)
                if (model.identity?.manager == true) SettingsListRow(L("Pair another device"), accent = true, enabled = !model.busy, action = { invite("devices.invite") })
                if (model.identity?.admin == true) SettingsListRow(L("Invite another user"), accent = true, enabled = !model.busy, action = { invite("household.invite") })
            }
            if (model.pendingDevices.isNotEmpty()) InsetSection(L("Waiting for approval"), separated = true) {
                model.pendingDevices.forEach { row -> Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(row.optString("label", L("New device")), style = MaterialTheme.typography.bodyLarge)
                    Text(L("Match code: {0}", row.optString("verification_code")), style = MaterialTheme.typography.titleMedium.copy(fontFamily = FontFamily.Monospace))
                    Button(onClick = { model.approveDevice(row) }, enabled = !model.busy) { Text(L("Approve this device")) }
                } }
            }
            InsetSection(separated = true) { currentDevices.forEach { deviceRow(it) } }
            if (model.busy) Surface(Modifier.fillMaxWidth().padding(16.dp), shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                Row(Modifier.padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp); Text(L("Preparing…"), Modifier.weight(1f).padding(horizontal = 12.dp)); TextButton(onClick = model::cancel) { Text(L("Cancel")) }
                }
            }
        } }
    }
    rename?.let { row -> DeviceNameDialog(model, row.optString("id"), row.optString("label")) { rename = null } }
    remove?.let { row -> Confirm(L("Remove access?"), L("It will stop receiving new files and updates. Copies already downloaded stay on that device."), L("Remove access"), { model.manage("devices.revoke", mapOf("device_id" to row.optString("id"))) }, { remove = null }) }
    forget?.let { row -> Confirm(L("Forget this device?"), L("It already has no access. This removes it from the list for good."), L("Forget"), { model.manage("devices.forget", mapOf("device_id" to row.optString("id"))) }, { forget = null }) }
}

@Composable fun BrowserScreen(model: AppModel, back: () -> Unit) {
    var address by remember { mutableStateOf("") }; var scanning by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf<Map<String, String>?>(null) }
    LaunchedEffect(model.identity?.scope) {
        try { address = withContext(Dispatchers.IO) { model.client().household.resolver.current() } + "/mm/$APP_ID:last/?household=1&n=${model.identity?.node}" }
        catch (e: CancellationException) { throw e } catch (e: Exception) { model.message = e.message }
    }
    Column { PageBar(if (scanning) L("Scan browser code") else L("Pair a browser"), { if (scanning) scanning = false else back() })
        if (scanning) Scanner { text ->
            try { code = browserCode(text, model.identity ?: error(L("Pair this phone first"))); scanning = false }
            catch (e: Exception) { scanning = false; model.message = e.message }
        } else Column(Modifier.verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 24.dp)) {
            InsetSection(L("Open LifeDrive on your computer"), separated = true) {
                if (address.isEmpty()) Note(L("Finding your node…")) else {
                    Text(address, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace))
                    SettingsListRow(L("Copy browser URL"), accent = true, icon = Icons.Outlined.ContentCopy, action = { model.context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(L("LifeDrive"), address)); model.toast = L("Copied") })
                    SettingsListRow(L("Share browser URL"), accent = true, icon = Icons.Outlined.Share, action = { shareText(model.context, address) })
                }
            }
            Button(onClick = { scanning = true }, Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 8.dp)) {
                Icon(Icons.Outlined.QrCodeScanner, null, Modifier.size(ButtonDefaults.IconSize)); Spacer(Modifier.width(ButtonDefaults.IconSpacing)); Text(L("Scan browser QR code"))
            }
        }
    }
    code?.let { values -> AlertDialog(onDismissRequest = { code = null }, title = { Text(L("Pair {0}?", values["label"])) },
        text = { Text(L("Keep this browser paired until it has been inactive for seven days. You can remove its access from My devices at any time.")) },
        confirmButton = { TextButton(onClick = { code = null; model.exclusive { withContext(Dispatchers.IO) { model.client().household.call("devices.pair_browser", values) }; model.toast = L("Browser paired. Your drive will open automatically."); back() } }) { Text(L("Approve browser")) } },
        dismissButton = { TextButton(onClick = { code = null }) { Text(L("Cancel")) } }) }
}

@Composable fun SyncedScreen(model: AppModel, settings: () -> Unit) {
    LaunchedEffect(model.identity?.scope) { model.refreshBackups(automatically = true) }
    var source by rememberSaveable { mutableStateOf("") }; var archive by rememberSaveable { mutableStateOf("") }; var trash by rememberSaveable { mutableStateOf(false) }
    var chatApp by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(model.weChatShown) {
        if (!model.weChatShown && chatApp == ChatApp.WeChat.folder) chatApp = ""
    }
    LaunchedEffect(model.lineShown) {
        if (!model.lineShown && chatApp == ChatApp.Line.folder) chatApp = ""
    }
    var discard by remember { mutableStateOf<DriveObject?>(null) }
    var contextItem by remember { mutableStateOf<DriveObject?>(null) }
    var actionItem by remember { mutableStateOf<DriveObject?>(null) }
    var itemAction by remember { mutableStateOf("") }
    if (trash) { FilesScreen(model, area = "backups", initialTrash = true, back = { trash = false }); return }
    if (archive.isNotEmpty()) { FilesScreen(model, initialPath = archive, area = "backups", back = { archive = "" }); return }
    ChatApp.byFolder(chatApp)?.takeIf { (it != ChatApp.WeChat || model.weChatShown) && (it != ChatApp.Line || model.lineShown) }?.let { app -> ChatListScreen(model, app) { chatApp = "" }; return }
    BackHandler(source.isNotEmpty()) { source = "" }
    val folders = model.backups.filter { it.folder }
    val roots = folders.filter { it.parent == "/" }.map { it.path }.toSet()
    // Chat app folders appear in the Chat backup section instead. "LINE Media"
    // is the retired Tier-1 media bucket; LINE now lives in the chat-apps
    // section, so it is not listed as a sync source.
    val archives = folders.filter { it.parent in roots && it.name != "iOS" && it.name != "LINE Media" && ChatApp.byFolder(it.name) == null || (it.parent.endsWith("/iOS") && parentOf(it.parent) in roots && it.name in listOf("Photos", "Files")) }
    val sources = (listOf("Photos", "Files") + archives.map { it.name }.filter { it !in listOf("Photos", "Files") }.sorted()).distinct()
    Column { PageBar(if (source.isEmpty()) L("Synced devices") else syncedSourceName(source), if (source.isNotEmpty()) {{ source = "" }} else null,
        leading = if (source.isEmpty()) {{ IconButton(onClick = { trash = true }) { Icon(Icons.Outlined.DeleteOutline, L("Backup Trash")) } }} else null) {
        if (source.isEmpty()) { IconButton(onClick = settings) { Icon(Icons.Outlined.Settings, L("Auto sync settings")) } }
        else if (source in listOf("Photos", "Files")) SyncedSourceControl(model, source)
        else SyncControl(model)
    }
        if (model.identity == null) EmptyState(L("Not connected"), L("Tap here to connect to your node and browse your synced files."), Icons.Outlined.CloudOff, onClick = { model.pairing = true })
        // Pull to refresh, as on iOS, instead of a toolbar button.
        else PullToRefreshBox(isRefreshing = model.refreshingBackups, onRefresh = { model.refreshBackups() }, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 24.dp)) {
            if (source.isEmpty()) InsetSection { sources.forEachIndexed { index, name ->
                if (index > 0) InsetDivider(start = 52)
                SyncedNavigationRow(syncedSourceName(name), icon = when (name) { "Photos" -> Icons.Outlined.PhotoLibrary; "Files" -> Icons.Outlined.Folder; else -> Icons.Outlined.Layers }, detail = archives.count { it.name == name }.let { if (it == 0) L("No backups listed") else L("{0} backup folder{1}", it, if (it == 1) "" else "s") }, action = { source = name; model.loadDevices(automatically = true) }) }
                }
            if (source.isEmpty() && model.weChatShown) WeChatBackupSection(model) { chatApp = it.folder }
            if (source.isEmpty() && model.lineShown) LineBackupSection(model) { chatApp = it.folder }
            if (source.isNotEmpty()) {
                SyncedSourceStatus(model, source)
                val selected = archives.filter { it.name == source }
                if (selected.isEmpty()) EmptyState(L("No {0} backups listed", syncedSourceName(source)), L("Pull to refresh copies saved on your node. To start copying from this phone, open Auto sync in Settings."), if (source == "Photos") Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder)
                else InsetSection { selected.sortedWith(compareBy<DriveObject> {
                    val root = if (it.parent.endsWith("/iOS")) parentOf(it.parent) else it.parent
                    root != model.settings().getString("root", "")
                }.thenBy { it.parent.endsWith("/iOS") }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.path }).forEachIndexed { index, folder ->
                    if (index > 0) InsetDivider(start = 52)
                    val root = if (folder.parent.endsWith("/iOS")) parentOf(folder.parent) else folder.parent
                    val thisDevice = root == model.settings().getString("root", "")
                    val device = if (thisDevice) model.identity?.label.orEmpty() else model.devices.firstOrNull { it.optString("sync_root") == root }?.optString("label").orEmpty()
                    val deviceName = device.ifBlank { root.substringAfterLast('/') }
                    val detail = when {
                        thisDevice -> L("This device")
                        folder.parent.endsWith("/iOS") -> L("Earlier backup · iOS/{0}", L(source))
                        source in listOf("Photos", "Files") -> syncedSourceName(source)
                        else -> source
                    }
                    // A phone that is gone should be able to take its backups
                    // with it. Revoking its access deliberately does not,
                    // because the copies belong to the person rather than to
                    // the phone that sent them -- so this is where they go, on
                    // the same trash-then-purge terms as any other delete.
                    SwipeToReveal(L("Delete"), { discard = folder }, enabled = !model.busy) {
                        Box {
                            SyncedNavigationRow(deviceName, icon = Icons.Outlined.Folder, detail = detail,
                                longPress = { contextItem = folder }, action = { archive = folder.path })
                            FileItemContextMenu(model, folder, contextItem?.id == folder.id, { contextItem = null }) { choice ->
                                actionItem = folder; itemAction = choice
                            }
                        }
                    }
                } }
            }
        } }
    }
    actionItem?.let { folder -> key(folder.id) { FileActionDialogs(model, folder, itemAction) { itemAction = "" } } }
    discard?.let { folder ->
        val root = if (folder.parent.endsWith("/iOS")) parentOf(folder.parent) else folder.parent
        SyncedFolderDelete(model, folder, root == model.settings().getString("root", "")) { discard = null }
    }
}

@Composable private fun SyncedSourceControl(model: AppModel, source: String) {
    val credential = model.identity ?: return
    val prefs = remember(credential.scope) { model.settings() }
    var autoSync by remember(credential.scope, source) { mutableStateOf(prefs.getBoolean(source, false)) }
    var hasFolders by remember(credential.scope) { mutableStateOf(prefs.getStringSet("folders", emptySet()).orEmpty().isNotEmpty()) }
    DisposableEffect(prefs, source) {
        val listener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { settings, key ->
            if (key == source || key == null) autoSync = settings.getBoolean(source, false)
            if (key == "folders" || key == null) hasFolders = settings.getStringSet("folders", emptySet()).orEmpty().isNotEmpty()
        }
        prefs.registerOnSharedPreferenceChangeListener(listener)
        autoSync = prefs.getBoolean(source, false)
        hasFolders = prefs.getStringSet("folders", emptySet()).orEmpty().isNotEmpty()
        onDispose { prefs.unregisterOnSharedPreferenceChangeListener(listener) }
    }
    val chooseFolder = rememberSyncEnableAction(model)
    if (autoSync && source == "Files" && !hasFolders) {
        TextButton(onClick = { chooseFolder("Files") }, enabled = !model.busy) { Text(L("Sync now")) }
    } else if (autoSync) SyncControl(model, enabled = true)
    else TextButton(onClick = {}, enabled = false) {
        Text(L("Sync now"))
    }
}

@Composable private fun SyncControl(model: AppModel, enabled: Boolean = model.settings().let { it.getBoolean("Photos", false) || it.getBoolean("Files", false) }) {
    TextButton(onClick = { if (model.backupsRunning) model.stopSync() else model.syncNow() },
        enabled = model.backupsRunning || enabled) {
        Text(if (model.backupsRunning) L("Stop sync") else L("Sync now"))
    }
}

@Composable private fun SyncedFolderDelete(model: AppModel, folder: DriveObject, thisDevice: Boolean, dismiss: () -> Unit) {
    Confirm(L("Delete this backup folder?"),
        if (thisDevice) L("Everything this phone has backed up here goes to Backup Trash, and Auto sync starts the folder again on its next pass. Emptying that trash is what frees the space on your node.")
        else L("Everything in it goes to Backup Trash. Emptying that trash is what frees the space on your node."),
        L("Move to Backup Trash"), { model.mutate("object_trash", "backups", mapOf("path" to folder.path), folder) }, dismiss)
}

private fun syncedSourceName(source: String): String = when (source) {
    "Photos" -> L("Photos")
    "Files" -> L("Android Files")
    else -> source
}

/** Source state stays above the card; progress belongs in the Status row. */
@Composable private fun SyncedSourceStatus(model: AppModel, source: String) {
    val credential = model.identity ?: return
    if (source !in listOf("Photos", "Files")) return
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(source) { while (true) { delay(1000); tick++ } }
    val prefs = remember(tick, credential.scope) { model.settings() }
    var errorsReady by remember(credential.scope, source) { mutableStateOf(false) }
    LaunchedEffect(credential.scope, source) {
        // Opening this page dismisses the previous error; later failures remain visible.
        prefs.edit().remove("error-$source").apply()
        errorsReady = true
    }
    val latest = prefs.getLong("latest-$source", 0)
    val enableSync = rememberSyncEnableAction(model) { tick++ }
    InsetSection {
        ToggleRow(L("Auto sync"), prefs.getBoolean(source, false)) { enabled ->
            if (enabled) enableSync(source)
            else {
                prefs.edit().putBoolean(source, false).putBackupStatus(source, "Sync is off.").remove("error-$source").commit()
                Backups.schedule(model.context, credential)
                tick++
            }
        }
    }
    if (source == "Files") InsetSection(separated = true) {
        prefs.getStringSet("folders", emptySet()).orEmpty().forEach { uri ->
            SettingsListRow(DocumentFile.fromTreeUri(model.context, Uri.parse(uri))?.name ?: L("Folder"))
        }
        SettingsListRow(L("Choose folders…"), accent = true, enabled = !model.busy,
            action = { enableSync("Files") })
    }
    InsetSection {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(if (source == "Photos") L("Latest photo backed up") else L("Latest file backed up"), style = MaterialTheme.typography.bodyLarge)
            Text(if (latest == 0L) L("Nothing yet") else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(latest)),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        InsetDivider()
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(L("Status"), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
            Text(backupStatus(prefs, source).trimEnd().removeSuffix(".").removeSuffix("。"), Modifier.weight(2f), style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.End)
        }
        if (errorsReady) prefs.getString("error-$source", null)?.let { Note(it, error = true) }
    }
}

/** Shared inset section geometry for Settings and Synced. */
@Composable internal fun InsetSection(title: String = "", helpMessage: String? = null, separated: Boolean = false, emphasizedHeader: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    var showingHelp by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 24.dp)) {
        if (title.isNotEmpty()) Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = if (emphasizedHeader) MaterialTheme.typography.titleMedium else MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (helpMessage != null) Icon(Icons.Outlined.Info, L("About {0}", title),
                Modifier.padding(start = 2.dp).size(28.dp).clickable(role = androidx.compose.ui.semantics.Role.Button) { showingHelp = true }.padding(5.dp),
                tint = MaterialTheme.colorScheme.primary)
        }
        Surface(shape = RoundedCornerShape(if (emphasizedHeader) 20.dp else 16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Column(Modifier.fillMaxWidth()) {
                if (separated) Separated(endInset = 16.dp) { content() } else content()
            }
        }
    }
    if (showingHelp && helpMessage != null) AlertDialog(onDismissRequest = { showingHelp = false }, title = { Text(title) },
        text = { Text(helpMessage) }, confirmButton = { TextButton(onClick = { showingHelp = false }) { Text(L("OK")) } })
}

@Composable private fun InsetDivider(start: Int = 16) {
    HorizontalDivider(Modifier.padding(start = start.dp, end = 16.dp), thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
}

@Composable private fun SyncedNavigationRow(title: String, icon: ImageVector, detail: String, longPress: (() -> Unit)? = null, action: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 64.dp).combinedClickable(onClick = action, onLongClick = longPress).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Icon(icon, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.primary)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.outline)
    }
}

/**
 * A source's status rows, inside its own section as on iOS: what it is doing
 * (with a spinner while a pass runs), the newest item backed up, how many copies
 * are saved, and when a pass last completed.
 */
/** Match SwiftUI's adaptive labeled rows: long values move below their label. */
@Composable private fun AutoSyncValueRow(title: String, value: String, running: Boolean = false, path: Boolean = false, stacked: Boolean = false) {
    val style = MaterialTheme.typography.bodyLarge
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    BoxWithConstraints(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 12.dp)) {
        val titleWidth = measurer.measure(AnnotatedString(title), style = style, softWrap = false).size.width
        val valueWidth = measurer.measure(AnnotatedString(value), style = style, softWrap = false).size.width
        val available = with(density) { maxWidth.toPx() }
        val gap = with(density) { (if (running) 40.dp else 16.dp).toPx() }
        val secondary = MaterialTheme.colorScheme.onSurfaceVariant
        if (stacked || titleWidth + valueWidth + gap > available) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(title, style = style)
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (running) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    Text(value, style = style, color = secondary, maxLines = if (path) 1 else Int.MAX_VALUE,
                        overflow = if (path) TextOverflow.MiddleEllipsis else TextOverflow.Clip)
                }
            }
        } else {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(title, style = style)
                Spacer(Modifier.weight(1f))
                if (running) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(value, style = style, color = secondary, textAlign = TextAlign.End)
            }
        }
    }
}

@Composable private fun SourceStatus(model: AppModel, source: String, enabled: Boolean) {
    val credential = model.identity ?: return
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(source) { while (true) { delay(1000); tick++ } }
    val prefs = remember(tick, credential.scope) { model.settings() }
    var errorsReady by remember(credential.scope, source) { mutableStateOf(false) }
    LaunchedEffect(credential.scope, source) {
        // Dismiss the previous error on entry, as on the Synced source page.
        prefs.edit().remove("error-$source").apply()
        errorsReady = true
    }
    AutoSyncValueRow(L("Status"), backupStatus(prefs, source), running = enabled && model.backupsRunning)
    val latest = prefs.getLong("latest-$source", 0)
    AutoSyncValueRow(if (source == "Photos") L("Latest photo backed up") else L("Latest file backed up"),
        if (latest == 0L) L("Nothing yet") else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(latest)), stacked = true)
    val receiptPrefix = "receipt-g${ContentReset.generation(model.context, credential)}-$source-"
    AutoSyncValueRow(L("Saved"), prefs.all.keys.count { it.startsWith(receiptPrefix) }.toString())
    val completed = prefs.getLong("completed-$source", 0)
    if (completed != 0L) AutoSyncValueRow(L("Last completed"), android.text.format.DateUtils.getRelativeTimeSpanString(completed, System.currentTimeMillis(), android.text.format.DateUtils.MINUTE_IN_MILLIS).toString())
    if (errorsReady) prefs.getString("error-$source", null)?.let { Note(it, error = true) }
}

/** Each source's switch, access and status, followed by network conditions and destinations. */
@Composable fun AutoSyncScreen(model: AppModel, back: () -> Unit) {
    val credential = model.identity ?: return
    val prefs = remember(credential.scope) { model.settings() }
    var photos by remember { mutableStateOf(prefs.getBoolean("Photos", false)) }
    var files by remember { mutableStateOf(prefs.getBoolean("Files", false)) }
    var wifi by remember { mutableStateOf(prefs.getBoolean("wifi", true)) }
    var folders by remember { mutableStateOf(prefs.getStringSet("folders", emptySet()).orEmpty().toSet()) }
    fun schedule() { Backups.schedule(model.context, credential, true) }
    var locations by remember { mutableStateOf(ContextCompat.checkSelfPermission(model.context, Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED) }
    val enableSync = rememberSyncEnableAction(model) {
        photos = prefs.getBoolean("Photos", false)
        files = prefs.getBoolean("Files", false)
        folders = prefs.getStringSet("folders", emptySet()).orEmpty().toSet()
        locations = ContextCompat.checkSelfPermission(model.context, Manifest.permission.ACCESS_MEDIA_LOCATION) == android.content.pm.PackageManager.PERMISSION_GRANTED
    }
    // Opened by a completed pairing: ask once, with the usual consent, to sync photos and videos.
    LaunchedEffect(credential.scope) {
        if (model.offerPhotoSync) { model.offerPhotoSync = false; if (!photos) enableSync("Photos") }
    }
    val locationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { locations = it; if (it) schedule() }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri -> if (uri != null) {
        if (uri.authority == "${model.context.packageName}.documents") model.message = L("LifeDrive cannot back up its own Files location.")
        else try {
            model.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            folders = folders + uri.toString(); prefs.edit().putStringSet("folders", folders).commit(); schedule()
        } catch (e: Exception) { model.message = e.message }
    } }
    val root = prefs.getString("root", "/Phone sync ${credential.scope.take(16)}").orEmpty()
    Column { PageBar(L("Auto sync"), back)
        Column(Modifier.verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 24.dp)) {
            InsetSection(L("Photos"), L("Copies existing and future allowed photos and videos, with their originals. Original media may include location metadata."), separated = true, emphasizedHeader = true) {
                ToggleRow(L("Sync photos and videos"), photos) { if (it) enableSync("Photos") else { photos = false; prefs.edit().putBoolean("Photos", false).putBackupStatus("Photos", "Sync is off.").remove("error-Photos").commit(); Backups.schedule(model.context, credential) } }
                if (Build.VERSION.SDK_INT >= 34 && photos && ContextCompat.checkSelfPermission(model.context, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == android.content.pm.PackageManager.PERMISSION_GRANTED && ContextCompat.checkSelfPermission(model.context, Manifest.permission.READ_MEDIA_IMAGES) != android.content.pm.PackageManager.PERMISSION_GRANTED) Note(L("Only selected photos can sync"), error = true)
                if (photos && !locations) {
                    Note(L("Photo locations are removed from backups until LifeDrive may read them."), error = true)
                    SettingsListRow(L("Allow photo locations"), accent = true, action = { locationPermission.launch(Manifest.permission.ACCESS_MEDIA_LOCATION) })
                }
                SettingsListRow(L("Photo access in Android Settings"), accent = true, action = { model.context.startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${model.context.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) })
                SourceStatus(model, "Photos", photos)
            }
            InsetSection(L("Android Files"), L("Includes files in selected folders and their subfolders. Android does not give LifeDrive access to other apps’ private storage."), separated = true, emphasizedHeader = true) {
                ToggleRow(L("Sync selected folders"), files) { if (it) enableSync("Files") else { files = false; prefs.edit().putBoolean("Files", false).putBackupStatus("Files", "Sync is off.").remove("error-Files").commit(); Backups.schedule(model.context, credential) } }
                folders.forEach { uri -> Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Folder, null, Modifier.size(24.dp), tint = MaterialTheme.colorScheme.primary); Spacer(Modifier.width(14.dp))
                    Text(DocumentFile.fromTreeUri(model.context, Uri.parse(uri))?.name ?: L("Folder"), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                    IconButton(onClick = { folders = folders - uri; prefs.edit().putStringSet("folders", folders).commit(); Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }) { Icon(Icons.Outlined.RemoveCircleOutline, L("Stop syncing this folder"), tint = MaterialTheme.colorScheme.error) }
                } }
                SettingsListRow(L("Choose folders…"), accent = true, action = { picker.launch(null) })
                SourceStatus(model, "Files", files)
            }
            var changingWeChat by remember(credential.scope) { mutableStateOf(false) }
            var changingLine by remember(credential.scope) { mutableStateOf(false) }
            val weChatScope = rememberCoroutineScope()
            InsetSection(L("Chat backup"), L("Show WeChat in Synced and add setup guides to Files. Backup stays off until you enable it in Synced."), emphasizedHeader = true) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(L("WeChat"), Modifier.weight(1f))
                    Switch(checked = model.weChatShown, enabled = !changingWeChat && !model.hasWeChatArchive && credential.transport != "legacy", onCheckedChange = { visible ->
                        changingWeChat = true
                        weChatScope.launch {
                            try { model.setWeChatVisible(visible) }
                            catch (e: kotlinx.coroutines.CancellationException) { throw e }
                            catch (e: Exception) { model.message = e.message }
                            finally { changingWeChat = false }
                        }
                    })
                }
                InsetDivider()
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(L("LINE"), Modifier.weight(1f))
                    Switch(checked = model.lineShown, enabled = !changingLine && !model.hasLineArchive && credential.transport != "legacy", onCheckedChange = { visible ->
                        changingLine = true
                        weChatScope.launch {
                            try { model.setLineVisible(visible) }
                            catch (e: kotlinx.coroutines.CancellationException) { throw e }
                            catch (e: Exception) { model.message = e.message }
                            finally { changingLine = false }
                        }
                    })
                }
            }
            InsetSection(L("Auto sync on"), emphasizedHeader = true) {
                ToggleRow(L("Wi-Fi only"), wifi) { wifi = it; prefs.edit().putBoolean("wifi", it).commit(); Backups.stop(model.context, credential); Backups.schedule(model.context, credential) }
            }
            InsetSection(L("Destination"), separated = true, emphasizedHeader = true) {
                AutoSyncValueRow(L("User"), model.profile.optString("display_name").ifEmpty { "—" })
                AutoSyncValueRow(L("This device"), credential.label)
                // Truncated in the middle, as on iOS: the ends of an ID or a path are what tell them apart.
                NodeIdentityRow(model, credential.node)
                AutoSyncValueRow(L("Photos"), "$root/Photos", path = true)
                AutoSyncValueRow(L("Android Files"), "$root/Files", path = true)
            }
            Spacer(Modifier.height(16.dp))
        }
    }
}

@Composable private fun FilesIntegrationSettings(model: AppModel) {
    var showingHelp by remember { mutableStateOf(false) }
    InsetSection(L("Files integration")) {
        var enabled by remember(model.identity?.scope) { mutableStateOf(model.settings().getBoolean("provider", false)) }
        ToggleRow(L("Show LifeDrive in Files"), enabled, enabled = !model.busy, help = { showingHelp = true }) { next -> model.exclusive {
            if (next) {
                val health = withContext(Dispatchers.IO) { model.client().household.call("health") }
                check(health.optInt("file_provider_writes") == 1) { L("Update your LifeDrive node before enabling Files integration.") }
            }
            model.settings().edit().putBoolean("provider", next).commit()
            enabled = next
            model.context.contentResolver.notifyChange(DocumentsContract.buildRootsUri("${model.context.packageName}.documents"), null)
        } }
        val providerError = model.settings().getString("provider-error", null)
        if (providerError != null) {
            Note(providerError, error = true)
            ActionRow(L("Retry Files saves")) { model.exclusive { retryProviderSaves(model.context, model.identity!!); model.toast = L("Files saved") } }
        }
    }
    if (showingHelp) AlertDialog(onDismissRequest = { showingHelp = false }, title = { Text(L("Files integration")) },
        text = { Text(L("Adds LePan as a location in Android's file picker, where you can browse, open and save files on your drive. It works independently of Auto sync.")) },
        confirmButton = { TextButton(onClick = { showingHelp = false }) { Text(L("OK")) } })

}

/** The switch writes the shared backup intent, rather than a phone preference. */
@Composable private fun WeChatBackupSection(model: AppModel, open: (ChatApp) -> Unit) {
    val identity = model.identity ?: return
    val controlScope = "${identity.scope}:${model.contentGeneration}"
    val scope = rememberCoroutineScope()
    var enabled by remember(controlScope) { mutableStateOf(ChatBackup.cachedEnabled(model.context, identity)) }
    var saving by remember(controlScope) { mutableStateOf(false) }
    var controlRevision by remember(controlScope) { mutableIntStateOf(0) }
    var summary by remember(controlScope) { mutableStateOf(ChatBackup.cachedSummary(model.context,identity)) }
    val backupTime=summary?.optString("last_backup")?.let {value->runCatching {
        java.time.OffsetDateTime.parse(value).atZoneSameInstant(java.time.ZoneId.systemDefault())
            .format(java.time.format.DateTimeFormatter.ofLocalizedDateTime(java.time.format.FormatStyle.SHORT))
    }.getOrDefault("")}.orEmpty()
    val computer=summary?.optString("computer").orEmpty()
    var failure by remember(controlScope) { mutableStateOf<String?>(null) }
    val revision = model.backups.filter { it.parent == "/WeChat" }.joinToString("|") { it.path + ":" + it.cid }
    LaunchedEffect(controlScope, revision) {
        if (model.identity?.transport == "legacy" || saving) return@LaunchedEffect
        val requestedControlRevision=controlRevision
        fun current()=model.identity?.scope==identity.scope && controlScope=="${identity.scope}:${model.contentGeneration}" && requestedControlRevision==controlRevision && !saving
        try {
            val client = model.client("backups")
            val value = ChatBackup.json(client, "control")?.getBoolean("backup") ?: false
            currentCoroutineContext().ensureActive()
            if(!current())return@LaunchedEffect
            enabled=value
            ChatBackup.rememberEnabled(model.context, identity, enabled == true)
            val status = ChatBackup.json(client, "status")?:org.json.JSONObject().put("version",1)
            status.put("accounts",ChatArchives.accountLabels(model.context,client))
            currentCoroutineContext().ensureActive()
            if(!current())return@LaunchedEffect
            summary=status
            ChatBackup.rememberSummary(model.context,identity,status)
            failure = null
        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (e: Exception) { if(current())failure = e.message }
    }
    val accounts=summary?.optJSONArray("accounts")?.let{list->(0 until list.length()).map{list.getJSONObject(it)}}.orEmpty()
    InsetSection(L("Chat backup"), L("Your configured computer backs up WeChat hourly while this switch is on. Keep the computer connected to your node. Chats are encrypted with your chat backup password.")) {
        val detail=backupTime.ifEmpty { if(summary==null)L("Loading…") else L("No WeChat backup yet.") }
        // Each unlocked account is named by its own name (else its WeChat ID)
        // and avatar; the generic WeChat row remains until one is known. As iOS.
        if(accounts.isEmpty())SyncedNavigationRow(L("WeChat"), Icons.Outlined.Forum, detail = detail, action = { open(ChatApp.WeChat) })
        accounts.forEachIndexed{i,account->
            if(i>0)InsetDivider()
            val avatar=remember(account.optString("avatar")){ChatArchives.decodeAvatar(account.optString("avatar"))?.let(ChatAvatarImages::image)}
            Row(Modifier.fillMaxWidth().heightIn(min = 64.dp).clickable { open(ChatApp.WeChat) }.padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                if(avatar!=null)Image(avatar.asImageBitmap(),null,Modifier.size(28.dp).clip(RoundedCornerShape(6.dp)),contentScale=ContentScale.Crop)
                else Icon(Icons.Outlined.Forum, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.primary)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(account.optString("name").ifEmpty{account.optString("wechat_id")}, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.outline)
            }
        }
        InsetDivider()
        // Keep navigation available even when the control endpoint is unavailable.
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(L("Back up WeChat"))
                if (saving) {
                    Spacer(Modifier.width(8.dp))
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                }
            }
            if (enabled != null) Switch(checked = enabled == true, enabled = !saving, onCheckedChange = { value ->
                controlRevision++
                saving = true
                scope.launch {
                    try {
                        ChatBackup.set(model.client("backups"), value, model.context.cacheDir)
                        if(model.identity?.scope!=identity.scope || controlScope!="${identity.scope}:${model.contentGeneration}")return@launch
                        enabled = value; failure = null
                        ChatBackup.rememberEnabled(model.context, identity, value)
                        if (value) model.placeChatGuide("WeChat")
                    } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                    catch (e: Exception) { failure = e.message }
                    finally { saving = false }
                }
            }) else if (failure == null) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        }
        if (backupTime.isNotEmpty()) SettingsListRow(L("Last backup"), backupTime)
        if (computer.isNotEmpty()) SettingsListRow(L("Computer"), computer)
        failure?.let { Note(it, error = true) }
    }
}

/** LINE's Tier-2 chat archive in Synced: no capture switch (the computer pushes
 *  the chats), just navigation into them once a backup exists. Revealed by the
 *  LINE switch in settings before the first backup arrives. */
@Composable private fun LineBackupSection(model: AppModel, open: (ChatApp) -> Unit) {
    val identity = model.identity ?: return
    val controlScope = "${identity.scope}:${model.contentGeneration}"
    val scope = rememberCoroutineScope()
    var enabled by remember(controlScope) { mutableStateOf(ChatBackup.cachedEnabled(model.context, identity, "LINE")) }
    var saving by remember(controlScope) { mutableStateOf(false) }
    var controlRevision by remember(controlScope) { mutableIntStateOf(0) }
    var summary by remember(controlScope) { mutableStateOf(ChatBackup.cachedSummary(model.context, identity, "LINE")) }
    val backupTime = summary?.optString("last_backup")?.let { value -> runCatching {
        java.time.OffsetDateTime.parse(value).atZoneSameInstant(java.time.ZoneId.systemDefault())
            .format(java.time.format.DateTimeFormatter.ofLocalizedDateTime(java.time.format.FormatStyle.SHORT))
    }.getOrDefault("") }.orEmpty()
    val computer = summary?.optString("computer").orEmpty()
    var failure by remember(controlScope) { mutableStateOf<String?>(null) }
    val revision = model.backups.filter { it.parent == "/LINE" }.joinToString("|") { it.path + ":" + it.cid }
    LaunchedEffect(controlScope, revision) {
        if (model.identity?.transport == "legacy" || saving) return@LaunchedEffect
        val requestedControlRevision = controlRevision
        fun current() = model.identity?.scope == identity.scope && controlScope == "${identity.scope}:${model.contentGeneration}" && requestedControlRevision == controlRevision && !saving
        try {
            val client = model.client("backups")
            val value = ChatBackup.json(client, "control", "LINE")?.getBoolean("backup") ?: false
            currentCoroutineContext().ensureActive()
            if (!current()) return@LaunchedEffect
            enabled = value
            ChatBackup.rememberEnabled(model.context, identity, enabled == true, "LINE")
            val status = ChatBackup.json(client, "status", "LINE") ?: org.json.JSONObject().put("version", 1)
            currentCoroutineContext().ensureActive()
            if (!current()) return@LaunchedEffect
            summary = status
            ChatBackup.rememberSummary(model.context, identity, status, "LINE")
            failure = null
        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (e: Exception) { if (current()) failure = e.message }
    }
    InsetSection {
        SyncedNavigationRow(L("LINE"), Icons.Outlined.Forum,
            detail = backupTime.ifEmpty { if (summary == null) L("Loading…") else L("No LINE backup yet.") },
            action = { open(ChatApp.Line) })
        InsetDivider()
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(L("Back up LINE"))
                if (saving) { Spacer(Modifier.width(8.dp)); CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp) }
            }
            if (enabled != null) Switch(checked = enabled == true, enabled = !saving, onCheckedChange = { value ->
                controlRevision++
                saving = true
                scope.launch {
                    try {
                        ChatBackup.set(model.client("backups"), value, model.context.cacheDir, "LINE")
                        if (model.identity?.scope != identity.scope || controlScope != "${identity.scope}:${model.contentGeneration}") return@launch
                        enabled = value; failure = null
                        ChatBackup.rememberEnabled(model.context, identity, value, "LINE")
                        if (value) model.placeChatGuide("LINE")
                    } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                    catch (e: Exception) { failure = e.message }
                    finally { saving = false }
                }
            }) else if (failure == null) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        }
        if (computer.isNotEmpty()) SettingsListRow(L("Computer"), computer)
        failure?.let { Note(it, error = true) }
    }
}
