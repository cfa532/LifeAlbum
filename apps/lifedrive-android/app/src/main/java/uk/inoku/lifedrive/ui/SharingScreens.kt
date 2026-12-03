@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package uk.inoku.lifedrive.ui

import uk.inoku.lifedrive.core.L

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.graphics.Color
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.*
import org.json.JSONObject
import uk.inoku.lifedrive.core.*
import uk.inoku.lifedrive.platform.*
import java.time.Instant

/**
 * Everything that connects this drive to someone outside the household, laid out
 * as on iOS: what was sent in and needs a decision on top, then request links with
 * the button that makes them, then the links you shared. Each link list shows two
 * links and scrolls the rest in its own container.
 */
@Composable fun SharingScreen(model: AppModel) {
    if (model.identity == null) {
        Column {
            PageBar(L("Sharing"))
            Box(Modifier.weight(1f)) { EmptyState(L("Not connected"), L("Connect to your node first."), Icons.Outlined.CloudOff, onClick = { model.pairing = true }) }
        }
        return
    }
    var revoke by remember { mutableStateOf<JSONObject?>(null) }; var discard by remember { mutableStateOf<JSONObject?>(null) }
    var keep by remember { mutableStateOf<JSONObject?>(null) }; var compose by remember { mutableStateOf(false) }
    // The first load of the links, shown for at most six seconds, as on iOS. A slow node
    // keeps loading past that, but the spinner goes.
    var loadingLinks by remember { mutableStateOf(false) }
    LaunchedEffect(model.identity?.scope) {
        if (model.sharesCheckedRecently) return@LaunchedEffect
        loadingLinks = true
        try { withTimeoutOrNull(6_000) { model.loadSharing(automatically = true)?.join() } } finally { loadingLinks = false }
    }
    fun operate(op: String, values: Map<String, String>) = model.exclusive { withContext(Dispatchers.IO) { model.client().call(op, values) }; model.loadSharing(); model.refresh() }
    val requests = model.shares.filter { it.optString("kind") == "upload" }
    val shared = model.shares.filter { it.optString("kind") != "upload" }
    Column { PageBar(L("Sharing"))
        PullToRefreshBox(isRefreshing = false, onRefresh = { model.refresh(); model.loadSharing() }, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 12.dp, bottom = 24.dp)) {
            CopySection(model)
            DownloadSection(model)
            val waiting = model.deliveries
            // Only shown while something waits, as on iOS.
            if (waiting.isNotEmpty()) InsetSection(L("Needs your approval ({0})", waiting.size), L("Anyone with an upload link can send a file. Nothing reaches your drive until you keep it."), separated = true) {
                // Keeps every delivery whose link still names a folder; one the node refuses, and one whose link is gone,
                // stays waiting for the owner to decide.
                if (waiting.size > 1) SettingsListRow(L("Approve all"), accent = true, action = { model.approveAll(waiting) })
                waiting.forEach { row -> Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(row.optString("display_name"), maxLines = 2, style = MaterialTheme.typography.titleSmall)
                    Text(deliveryCaption(model, row), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = {
                            // A delivery whose link is gone has no folder on record, so it asks where to put it.
                            if (row.optString("destination").isEmpty()) keep = row
                            else operate("pending_accept", mapOf("pending_path" to row.getString("pending_path"), "destination_parent" to ""))
                        }, enabled = !model.busy) { Text(L("Keep")) }
                        OutlinedButton(onClick = { discard = row }, enabled = !model.busy, colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text(L("Discard")) }
                    }
                } }
            }
            // Request links let others send files in, so they sit with the button that makes them.
            InsetSection(L("Request links"), L("Let anyone upload files to a folder using a link. Files are saved only after you approve them."), separated = true) {
                SettingsListRow(L("Ask someone to send you files"), accent = true, action = { compose = true })
                LinkList(model, requests) { revoke = it }
            }
            InsetSection(L("Links you shared")) {
                LinkList(model, shared) { revoke = it }
                if (shared.isEmpty()) {
                    if (loadingLinks) Box(Modifier.fillMaxWidth().padding(12.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) }
                    else SettingsListRow(L("No links yet"))
                }
            }
        } }
    }
    revoke?.let { row -> Confirm(L("Revoke this link?"), L("Anyone holding it stops being able to use it."), L("Revoke"), { operate("share_revoke", mapOf("token" to row.getString("token"))) }, { revoke = null }) }
    discard?.let { row -> Confirm(L("Discard this file?"), L("It is deleted rather than moved to the trash."), L("Discard"), { operate("pending_reject", mapOf("pending_path" to row.getString("pending_path"))) }, { discard = null }) }
    keep?.let { row ->
        var destination by remember { mutableStateOf(row.optString("destination").ifEmpty { "/" }) }
        AlertDialog(onDismissRequest = { keep = null }, title = { Text(L("Where should it go?")) }, text = {
            Column {
                SettingsHelp(L("Folder"), L("Choose the folder where this incoming file will be saved when you keep it. A folder is needed because its original request link no longer exists."))
                LazyColumn(Modifier.heightIn(max = 300.dp)) { items(listOf("/") + model.objects.filter { it.folder }.map { it.path }) { folder ->
                Row(Modifier.fillMaxWidth().clickable { destination = folder }, verticalAlignment = Alignment.CenterVertically) { RadioButton(folder == destination, { destination = folder }); Text(folder) }
            } }
            }
        }, confirmButton = { TextButton(onClick = { operate("pending_accept", mapOf("pending_path" to row.getString("pending_path"), "destination_parent" to destination)); keep = null }) { Text(L("Keep")) } }, dismissButton = { TextButton(onClick = { keep = null }) { Text(L("Cancel")) } })
    }
    if (compose) ShareComposer(model, null) { compose = false }
}

/**
 * Links in a container of their own: two show, and the rest scroll in place, so a
 * household that publishes links steadily does not push the rest of the page away.
 * The height is two of the tallest measured row rather than a constant, because
 * rows wrap differently at larger font scales.
 */
@Composable private fun LinkList(model: AppModel, links: List<JSONObject>, revoke: (JSONObject) -> Unit) {
    if (links.isEmpty()) return
    var rowHeight by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val scrolls = links.size > 2 && rowHeight > 0
    val listScroll = rememberScrollState()
    // Scroll only with the two-row height. The page's own scrolling column measures
    // this list with unbounded height, and a scroll container measured that way throws.
    Column(if (scrolls) Modifier.height(with(density) { (rowHeight * 2).toDp() }).verticalScroll(listScroll) else Modifier) {
        links.forEachIndexed { index, row ->
            if (index > 0) HorizontalDivider(Modifier.padding(start = 16.dp), 0.5.dp, MaterialTheme.colorScheme.outlineVariant)
            LinkRow(model, row, Modifier.onGloballyPositioned { if (it.size.height > rowHeight) rowHeight = it.size.height }, revoke)
        }
    }
}

@Composable private fun LinkRow(model: AppModel, row: JSONObject, modifier: Modifier, revoke: (JSONObject) -> Unit) {
    val upload = row.optString("kind") == "upload"
    val token = row.optString("token")
    // The same public link for both kinds, as on iOS: it opens the node's share page,
    // which offers the upload form for a request link.
    val url = "https://lepan.org/share/$token?n=${model.identity?.node}"
    var copied by remember(token) { mutableStateOf(false) }
    val secondary = MaterialTheme.colorScheme.onSurfaceVariant
    // Measured before the padding, so a row's height includes it.
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(if (upload) Icons.Outlined.MoveToInbox else Icons.Outlined.Link, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary); Spacer(Modifier.width(8.dp))
            Text(linkTitle(row), Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
            if (row.optBoolean("exhausted")) Text(L("Used up"), style = MaterialTheme.typography.labelSmall, color = Color(0xFFFF9500))
        }
        Text(url, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace, color = secondary)
        Text(linkDetail(row), style = MaterialTheme.typography.bodySmall, color = secondary)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = {
                model.context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText(L("LifeDrive link"), url))
                copied = true
            }, contentPadding = PaddingValues(horizontal = 12.dp)) {
                Icon(Icons.Outlined.ContentCopy, null, Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text(if (copied) L("Copied") else L("Copy link"))
            }
            OutlinedButton(onClick = { revoke(row) }, contentPadding = PaddingValues(horizontal = 12.dp),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                Icon(Icons.Outlined.Cancel, null, Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text(L("Revoke"))
            }
        }
    }
}

/** A link's path is a location, not a name: say what it is and where it leads. */
private fun linkTitle(row: JSONObject): String {
    val path = row.optString("path", "/")
    val name = if (path == "/") L("Files") else path.substringAfterLast('/')
    return if (row.optString("kind") == "upload") L("Into {0}", name) else name
}

private fun linkDetail(row: JSONObject): String {
    val upload = row.optString("kind") == "upload"
    // A file or folder share may have no limit (max_viewers 0) and never expire (empty expires_at).
    val limit = if (!upload && row.optInt("max_viewers") == 0) L("Unlimited opens")
        else L("{0} of {1} {2}", row.optInt("viewers_used"), row.optInt("max_viewers"), if (upload) L("files") else L("opens"))
    val password = if (row.optBoolean("password_protected")) L(" · password") else ""
    val expires = row.optString("expires_at")
    return (if (expires.isEmpty()) listOf(limit, L("Never expires")).joinToString(" · ") + password
        else L("{0} · expires {1}{2}", limit, expires.take(10), password)) +
        if (row.optBoolean("auto_approve")) " " + L("· approves automatically") else ""
}

private fun deliveryCaption(model: AppModel, row: JSONObject): String {
    val size = android.text.format.Formatter.formatShortFileSize(model.context, row.optLong("plaintext_size"))
    val destination = row.optString("destination")
    val origin = if (destination.isEmpty()) L("{0} · the link that sent it is gone", size) else L("{0} · for {1}", size, destination)
    val discardAt = row.optLong("discard_at")
    if (discardAt <= 0) return origin
    return L("{0} · discarded {1} unless kept", origin, java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM).format(java.util.Date(discardAt * 1000)))
}

private const val REQUEST_FILE_SIZE_LIMIT_MB = 20L * 1024

@Composable fun ShareComposer(model: AppModel, item: DriveObject?, initialDestination: String = "/", dismiss: () -> Unit) {
    val upload = item == null
    var destination by remember { mutableStateOf(item?.path ?: initialDestination) }
    var passwordEnabled by remember { mutableStateOf(false) }
    var password by remember { mutableStateOf(if (upload) newSharePassword() else "") }
    var days by remember { mutableStateOf("7") }
    var viewers by remember { mutableStateOf("10") }
    var maxMB by remember { mutableStateOf("100") }
    var autoApprove by remember { mutableStateOf(true) }
    var choosingFolder by remember { mutableStateOf(false) }
    var creating by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var createdURL by remember { mutableStateOf<String?>(null) }
    var createdShare by remember { mutableStateOf<JSONObject?>(null) }
    var createdPassword by remember { mutableStateOf("") }
    var copied by remember { mutableStateOf(false) }
    val needsPassword = upload || passwordEnabled
    val duration = days.toLongOrNull()
    val limit = viewers.toIntOrNull()
    val sizeMB = maxMB.toLongOrNull()
    val settingsValid = duration != null && duration >= (if (upload) 1L else 0L) &&
        limit != null && limit in (if (upload) 1 else 0)..10000 &&
        (!needsPassword || password.length in 4..64) &&
        (!upload || sizeMB != null && sizeMB in 1L..REQUEST_FILE_SIZE_LIMIT_MB)
    val focus = LocalFocusManager.current
    LaunchedEffect(item?.network) { if (item?.network == true) model.refreshStorage() }

    fun create() {
        if (model.busy || creating || !settingsValid) return
        focus.clearFocus()
        creating = true
        failure = null
        val linkPassword = if (needsPassword) password else ""
        model.exclusive {
            try {
                val token = b64(randomBytes(24))
                val values = mapOf("token" to token, "path" to destination,
                    "kind" to if (upload) "upload" else if (item.folder) "folder" else "file",
                    "expires_at" to if (duration == 0L) "" else Instant.now().plusSeconds(duration * 86400).toString(),
                    "max_viewers" to limit.toString(),
                    "password_hash" to if (linkPassword.isEmpty()) "" else hex(sha("$token:$linkPassword".toByteArray())),
                    "max_bytes" to if (upload) (sizeMB!! * 1024 * 1024).toString() else "0") +
                    if (upload && autoApprove) mapOf("auto_approve" to "1") else emptyMap()
                val result = withContext(Dispatchers.IO) {
                    if (item?.network == true) model.client().household.call("network.share_create", values + mapOf("id" to item.driveID))
                    else model.client(item?.area ?: "files").createShare(values)
                }
                val record = result.optJSONObject("share")
                check(record?.optString("token") == token) { L("The node did not confirm that the share link was created.") }
                createdShare = record
                createdPassword = linkPassword
                createdURL = "https://lepan.org/share/$token?n=${model.identity?.node}"
                model.loadSharing()
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { failure = e.message ?: L("The request could not be completed.") }
            finally { creating = false }
        }
    }

    Dialog(onDismissRequest = { if (!creating) dismiss() }, properties = DialogProperties(
        usePlatformDefaultWidth = false, decorFitsSystemWindows = false,
        dismissOnBackPress = !creating, dismissOnClickOutside = false)) {
        // Use Android's Material type scale here without changing the rest of the app.
        MaterialTheme(typography = Typography()) {
            val colors = MaterialTheme.colorScheme
            val surface = colors.surfaceContainer
            val url = createdURL
            Scaffold(modifier = Modifier.fillMaxSize().imePadding(), containerColor = surface,
                topBar = {
                    Column {
                        TopAppBar(title = {
                            Text(if (url != null) L("Share") else if (upload) L("Request files") else L("Create share link"),
                                maxLines = 2, overflow = TextOverflow.Ellipsis,
                                style = MaterialTheme.typography.titleMedium)
                        }, navigationIcon = {
                            IconButton(onClick = dismiss, enabled = !creating) {
                                Icon(if (url == null) Icons.AutoMirrored.Outlined.ArrowBack else Icons.Outlined.Close,
                                    if (url == null) L("Back") else L("Close"))
                            }
                        }, colors = TopAppBarDefaults.topAppBarColors(containerColor = surface))
                        if (NodeConnection.offline) ShareComposerNotice(L("Offline"), icon = Icons.Outlined.WifiOff)
                    }
                }) { padding ->
                Column(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)
                    .verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = if (url == null) 24.dp else 16.dp)) {
                    if (item != null) {
                        val origin = if (item.network) L("Network drives") else if (item.area == "backups") L("Synced") else L("Files")
                        val parent = parentOf(item.path).trim('/')
                        ShareComposerItem(item.name, if (parent.isEmpty()) origin else "$origin / $parent", item.folder, compact = url != null)
                    } else if (url != null) {
                        ShareComposerItem(if (destination == "/") L("Drive root") else destination.substringAfterLast('/'),
                            if (destination == "/") L("Files land in") else destination, folder = true, compact = true)
                    } else {
                        Text(L("Files land in"), style = MaterialTheme.typography.titleMedium)
                        Spacer(Modifier.height(12.dp))
                        Box {
                            OutlinedButton(onClick = { choosingFolder = true }, enabled = !creating,
                                modifier = Modifier.fillMaxWidth().heightIn(min = 72.dp), shape = RoundedCornerShape(12.dp),
                                contentPadding = PaddingValues(16.dp)) {
                                Icon(Icons.Outlined.Folder, null, Modifier.size(24.dp))
                                Spacer(Modifier.width(12.dp))
                                Text(if (destination == "/") L("Drive root") else destination, Modifier.weight(1f),
                                    maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                                Icon(Icons.Outlined.ExpandMore, null)
                            }
                            DropdownMenu(choosingFolder, { choosingFolder = false }, modifier = Modifier.heightIn(max = 320.dp)) {
                                val folders = (listOf("/", destination) + model.objects.filter { it.folder && it.area == "files" && !it.network }.map { it.path }).distinct().sorted()
                                folders.forEach { folder ->
                                    DropdownMenuItem(text = { Text(if (folder == "/") L("Drive root") else folder) }, onClick = {
                                        destination = folder
                                        choosingFolder = false
                                    })
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(if (url == null) 24.dp else 16.dp))
                    HorizontalDivider(color = colors.outlineVariant)
                    Spacer(Modifier.height(if (url == null) 24.dp else 16.dp))
                    if (url != null) {
                        val content = if (createdPassword.isEmpty()) url else "$url\n${L("Password: {0}", createdPassword)}"
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Icon(Icons.Outlined.CheckCircle, null, Modifier.size(20.dp), tint = colors.primary)
                            Text(L("Share link created"), style = MaterialTheme.typography.bodyMedium,
                                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                        }
                        createdShare?.let {
                            Spacer(Modifier.height(12.dp))
                            Text(linkDetail(it), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
                        }
                        Spacer(Modifier.height(16.dp))
                        OutlinedTextField(url, {}, modifier = Modifier.fillMaxWidth(), readOnly = true,
                            label = { Text(L("LifeDrive link")) }, textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                            shape = RoundedCornerShape(8.dp))
                        if (createdPassword.isNotEmpty()) {
                            Spacer(Modifier.height(16.dp))
                            OutlinedTextField(createdPassword, {}, modifier = Modifier.fillMaxWidth(), readOnly = true,
                                label = { Text(L("Password")) }, textStyle = MaterialTheme.typography.bodyMedium,
                                singleLine = true, shape = RoundedCornerShape(8.dp))
                        }
                        Spacer(Modifier.height(20.dp))
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Button(onClick = {
                                model.context.getSystemService(android.content.ClipboardManager::class.java)
                                    .setPrimaryClip(android.content.ClipData.newPlainText(L("LifeDrive link"), content))
                                copied = true
                            }, modifier = Modifier.weight(1f).heightIn(min = 48.dp), shape = RoundedCornerShape(24.dp)) {
                                Icon(if (copied) Icons.Outlined.Check else Icons.Outlined.ContentCopy, null, Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(if (copied) L("Copied") else L("Copy link"))
                            }
                            OutlinedButton(onClick = { shareText(model.context, content) },
                                modifier = Modifier.weight(1f).heightIn(min = 48.dp), shape = RoundedCornerShape(24.dp)) {
                                Icon(Icons.Outlined.Share, null, Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(L("Share"))
                            }
                        }
                    } else {
                        ShareValueField(L("Expires after"), days, { days = it }, !creating,
                            suffix = L("days"), supporting = if (upload) L("Enter a whole number of at least {0}.", 1) else L("Use 0 for no expiry"),
                            error = days.isNotEmpty() && (duration == null || duration < if (upload) 1L else 0L))
                        Spacer(Modifier.height(16.dp))
                        ShareValueField(if (upload) L("File limit") else L("Download limit"), viewers, { viewers = it }, !creating,
                            suffix = if (upload) L("files") else L("downloads"),
                            supporting = if (upload || limit == null || limit !in 0..10000) L("Enter a number from {0} to {1}.", if (upload) 1 else 0, 10000)
                                else L("Use 0 for unlimited downloads"),
                            error = viewers.isNotEmpty() && (limit == null || limit !in (if (upload) 1 else 0)..10000))
                        if (upload) {
                            Spacer(Modifier.height(16.dp))
                            ShareValueField(L("Maximum file size (MB)"), maxMB, { maxMB = it }, !creating,
                                supporting = L("Enter a number from {0} to {1}.", 1, REQUEST_FILE_SIZE_LIMIT_MB),
                                error = maxMB.isNotEmpty() && (sizeMB == null || sizeMB !in 1L..REQUEST_FILE_SIZE_LIMIT_MB))
                            Spacer(Modifier.height(24.dp))
                            ShareComposerToggle(L("Approve files automatically"), autoApprove, !creating,
                                if (autoApprove) L("Files from this link go straight into the folder without waiting for your approval. Anyone with the link and password can add files, within the limits you set.")
                                else L("Anyone with an upload link can send a file. Nothing reaches your drive until you keep it.")) { autoApprove = it }
                        }
                        Spacer(Modifier.height(24.dp))
                        if (!upload) ShareComposerToggle(L("Require a password"), passwordEnabled, !creating) { enabled ->
                            passwordEnabled = enabled
                            if (enabled && password.isEmpty()) password = newSharePassword()
                        }
                        if (needsPassword) {
                            if (!upload) Spacer(Modifier.height(16.dp))
                            OutlinedTextField(password, { password = it }, modifier = Modifier.fillMaxWidth(), enabled = !creating,
                                label = { Text(if (upload) L("Password (required)") else L("Password")) },
                                supportingText = { Text(L("4-64 characters")) },
                                isError = password.length !in 4..64, singleLine = true, shape = RoundedCornerShape(8.dp),
                                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
                                    keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                                keyboardActions = KeyboardActions(onDone = { focus.clearFocus() }),
                                trailingIcon = {
                                    IconButton(onClick = { password = newSharePassword() }, enabled = !creating) {
                                        Icon(Icons.Outlined.Refresh, L("Generate password"))
                                    }
                                })
                        }
                        val storage = model.storage
                        if (item?.network == true && storage != null && storage.has("https_downloads") && !storage.optBoolean("https_downloads") && storage.optLong("https_download_port") > 0) {
                            Spacer(Modifier.height(24.dp))
                            ShareComposerNotice(L("Without HTTPS, a folder from a network drive downloads as a ZIP of up to 4 GB. To lift this limit, forward TCP port {0} on your router to this node; LePan sets up HTTPS within a few minutes. Or copy the folder to Files and share it from there.", storage.optLong("https_download_port")), inset = false)
                        }
                        failure?.let {
                            Spacer(Modifier.height(24.dp))
                            Surface(color = colors.errorContainer, shape = RoundedCornerShape(12.dp),
                                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
                                Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    Icon(Icons.Outlined.ErrorOutline, null, tint = colors.onErrorContainer)
                                    Text(it, style = MaterialTheme.typography.bodyMedium, color = colors.onErrorContainer)
                                }
                            }
                        }
                        Spacer(Modifier.height(24.dp))
                        Button(onClick = ::create, enabled = !creating && !model.busy && settingsValid && model.identity != null,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp), shape = RoundedCornerShape(28.dp)) {
                            if (creating) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                            else Icon(Icons.Outlined.Link, null, Modifier.size(20.dp))
                            Spacer(Modifier.width(10.dp))
                            Text(if (creating) L("Creating share link…") else L("Create link"))
                        }
                    }
                }
            }
        }
    }
}

@Composable private fun ShareComposerItem(name: String, location: String, folder: Boolean, compact: Boolean = false) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Surface(Modifier.size(if (compact) 40.dp else 56.dp), color = MaterialTheme.colorScheme.primaryContainer,
            shape = RoundedCornerShape(if (compact) 12.dp else 16.dp)) {
            Box(contentAlignment = Alignment.Center) {
                Icon(if (folder) Icons.Outlined.Folder else Icons.Outlined.Description, null,
                    Modifier.size(if (compact) 24.dp else 30.dp), tint = MaterialTheme.colorScheme.primary)
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(name, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(location, style = if (compact) MaterialTheme.typography.bodySmall else MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** Material fields keep their label and constraints visible while editing. */
@Composable private fun ShareValueField(title: String, value: String, change: (String) -> Unit, enabled: Boolean,
    suffix: String = "", supporting: String = "", error: Boolean = false) {
    val focus = LocalFocusManager.current
    OutlinedTextField(value, change, modifier = Modifier.fillMaxWidth(), enabled = enabled,
        label = { Text(title) }, singleLine = true, isError = error, shape = RoundedCornerShape(8.dp),
        suffix = if (suffix.isEmpty()) null else ({ Text(suffix) }),
        supportingText = if (supporting.isEmpty()) null else ({ Text(supporting) }),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = { focus.clearFocus() }))
}

@Composable private fun ShareComposerToggle(title: String, checked: Boolean, enabled: Boolean, supporting: String = "", change: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 64.dp).toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = change)
        .padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (supporting.isNotEmpty()) Text(supporting, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked, onCheckedChange = null, enabled = enabled)
    }
}

@Composable private fun ShareComposerNotice(text: String, inset: Boolean = true,
    icon: androidx.compose.ui.graphics.vector.ImageVector = Icons.Outlined.Info) {
    Row(Modifier.fillMaxWidth().padding(horizontal = if (inset) 20.dp else 0.dp, vertical = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Top) {
        Icon(icon, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
        Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

private fun newSharePassword(): String {
    val upper = "ABCDEFGHJKLMNPQRSTUVWXYZ"
    val lower = "abcdefghijkmnopqrstuvwxyz"
    val digits = "23456789"
    val all = upper + lower + digits
    val random = java.security.SecureRandom()
    return listOf(upper[random.nextInt(upper.length)], lower[random.nextInt(lower.length)],
        digits[random.nextInt(digits.length)], all[random.nextInt(all.length)]).shuffled(random).joinToString("")
}

/**
 * What a share's error code means to the person holding the link, as the iOS app
 * says it. The node answers with a code such as lifedrive.share.not_found, which
 * is for troubleshooting and not for display. A code this does not know keeps the
 * node's own text.
 */
internal fun shareFailureText(error: Exception): String? {
    val code = error.message.orEmpty()
    return when {
        "password_required" in code -> L("This shared item is password protected. Ask whoever sent the link for its password.")
        "password_invalid" in code -> L("That password is incorrect. Passwords are case-sensitive.")
        "expired" in code -> L("This link has expired.")
        "exhausted" in code -> L("This link has reached its limit.")
        "not_found" in code -> L("This link is no longer available.")
        "share.busy" in code -> L("This shared drive is busy. Try again in a moment.")
        "node_unreachable" in code || "unavailable" in code -> L("The sender’s node can’t be reached right now. Try again later.")
        else -> error.message
    }
}

@Composable fun SharedLinkScreen(model: AppModel, input: Uri, dismiss: () -> Unit) {
    var name by remember(input) { mutableStateOf("") }; var cid by remember(input) { mutableStateOf("") }
    var token by remember(input) { mutableStateOf("") }; var node by remember(input) { mutableStateOf("") }
    var password by remember(input) { mutableStateOf("") }; var failure by remember { mutableStateOf<String?>(null) }
    var resolved by remember(input) { mutableStateOf(false) }; var busy by remember(input) { mutableStateOf(false) }
    var uploadURL by remember { mutableStateOf<String?>(null) }
    var publicShare by remember(input) { mutableStateOf<SharedMedia?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(input) {
        try {
            check(input.userInfo == null && input.port == -1)
            val uri = if (input.scheme == "lifedrive" && input.host in listOf("ipfs", "share")) Uri.parse("https://lepan.org/${input.host}${input.encodedPath}" + (input.encodedQuery?.let { "?$it" } ?: "")) else input
            check(uri.scheme == "https" && uri.host in listOf("lepan.org", "ledrive.org") && uri.pathSegments.size == 2 && uri.getQueryParameters("n").size <= 1) { L("This is not a LifeDrive share link.") }
            node = uri.getQueryParameter("n").orEmpty(); check(node.isEmpty() || node.matches(Regex("[A-Za-z0-9_-]{27}")))
            val id = uri.pathSegments[1]
            when (uri.pathSegments[0]) {
                "ipfs" -> { check(validCID(id)) { L("Invalid IPFS CID") }; cid = id; name = uri.getQueryParameter("name").orEmpty().ifEmpty { id }.take(255); resolved = true }
                "share" -> { check(node.isNotEmpty() && id.matches(Regex("[A-Za-z0-9_-]{22,64}"))); token = id }
                else -> error(L("Invalid shared link"))
            }
        } catch (e: Exception) { failure = e.message ?: L("Invalid shared link") }
    }
    fun resolve() {
        busy = true; failure = null
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val origin = NodeResolver(model.context, node).current()
                    val reply = Http.run(origin, "share_open", mapOf("token" to token, "viewer" to (model.preferences.getString("viewer", null) ?: b64(randomBytes(24)).also { model.preferences.edit().putString("viewer", it).apply() }),
                        "password_hash" to if (password.isEmpty()) "" else hex(sha("$token:$password".toByteArray()))))
                    reply.put("_share_origin", origin)
                    if (!validCID(reply.optString("content_id")) && reply.optJSONObject("share")?.optString("kind") != "upload" && reply.optJSONObject("share")?.optString("source") != "network") {
                        val mid = reply.optString("share_mid"); val filename = reply.optString("name")
                        check(mid.matches(Regex("[A-Za-z0-9_-]{27}"))) { L("This share no longer contains an available file.") }; validName(filename)
                        val stat = Http.rpc(origin, "FilesStat", listOf("", "mm://$mid:last/$filename")) as? JSONObject
                        val hash = stat?.optString("Hash", stat.optString("hash")).orEmpty()
                        if (validCID(hash)) reply.put("content_id", hash)
                    }
                    reply
                }
                name = result.optString("name", L("Shared file")); cid = result.optString("content_id").takeIf(::validCID).orEmpty()
                if (result.optJSONObject("share")?.optString("kind") == "upload") uploadURL = "http://drive.lepan.org/?n=$node#share=$token"
                if (result.optJSONObject("share")?.optString("kind") != "upload") {
                    publicShare = SharedMedia(model.context, result.getString("_share_origin"), token, password,
                        model.preferences.getString("viewer", "").orEmpty(), result)
                }
                resolved = true
            } catch (e: CancellationException) { throw e } catch (e: Exception) { failure = shareFailureText(e) }
            finally { busy = false }
        }
    }
    LaunchedEffect(token) { if (token.isNotEmpty()) resolve() }
    LaunchedEffect(resolved, cid, node) {
        if (resolved && token.isEmpty() && cid.isNotEmpty() && node.isNotEmpty() && publicShare == null) {
            try {
                val origin = withContext(Dispatchers.IO) { NodeResolver(model.context, node).current() }
                publicShare = SharedMedia(model.context, origin, "", "", model.preferences.getString("viewer", "").orEmpty(),
                    obj("name" to name, "_direct_cid" to cid, "share" to obj("kind" to "file")))
            } catch (e: CancellationException) { throw e } catch (_: Exception) { /* Saving the known CID remains available. */ }
        }
    }
    Dialog(onDismissRequest = dismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            if (publicShare != null) SharedMediaBrowser(publicShare!!, dismiss, save = if (cid.isNotEmpty() && model.identity != null) ({
                model.exclusive {
                    validName(name)
                    val response = withContext(Dispatchers.IO) { model.client().household.call("ipfs_pin", mapOf("cid" to cid, "name" to name)) }
                    check(response.optBoolean("pinned")); model.toast = L("Saved to your node"); model.refresh()
                }
            }) else null)
            else Column {
            PageBar(L("Shared file"), dismiss)
            Column(Modifier.padding(24.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(name.ifEmpty { L("A file shared with you") }, style = MaterialTheme.typography.headlineSmall)
                failure?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium) }
                if (!resolved && token.isNotEmpty()) {
                    SettingsHelp(L("Password"), L("Passwords are case-sensitive. The password and expiry control opening the link; copies already saved cannot be recalled."))
        OutlinedTextField(password, { password = it }, label = { Text(L("Password, if required")) }, visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation())
                    Button(onClick = ::resolve, enabled = !busy) { Text(L("Open shared file")) }
                }
                if (resolved && uploadURL != null) Button(onClick = { model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uploadURL)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }) { Text(L("Open upload link in browser")) }
                else if (resolved && cid.isNotEmpty()) {
                    OutlinedTextField(name, { name = it }, label = { Text(L("Save as")) }, singleLine = true)
                    if (model.identity == null) Button(onClick = { dismiss(); model.pairing = true }) { Text(L("Connect to your node")) }
                    else Button(onClick = {
                        model.exclusive {
                            validName(name)
                            val response = withContext(Dispatchers.IO) { model.client().household.call("ipfs_pin", mapOf("cid" to cid, "name" to name)) }
                            check(response.optBoolean("pinned")) { L("The node did not confirm that this file was pinned.") }
                            model.toast = L("Saved to your node"); model.refresh(); dismiss()
                        }
                    }, enabled = !model.busy) { Text(L("Save to my node")) }
                } else if (resolved) {
                    Text(L("This link did not return a shareable CID. Open it in your browser to download the file."))
                    TextButton(onClick = { model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("http://drive.lepan.org/?n=$node#share=$token")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }) { Text(L("Open in browser")) }
                }
                if (busy || model.busy) CircularProgressIndicator()
            }
        } }
    }
}

@Composable private fun DownloadSection(model: AppModel) {
    val scope = model.identity?.scope
    val revision by NetworkDownloads.changes.collectAsState()
    val downloads = remember(scope, revision) {
        scope?.let { NetworkDownloads.jobs(model.context, it) }.orEmpty()
            .filter { it.optString("state") in listOf("queued", "running", "paused", "failed") }
    }
    if (downloads.isEmpty()) return
    InsetSection(L("Downloads")) {
        downloads.forEach { job -> key(job.getString("id")) {
            val id = job.getString("id"); val item = job.getJSONObject("item"); val state = job.optString("state")
            val size = item.optLong("plaintext_size").coerceAtLeast(0)
            val offset = job.optLong("offset").coerceIn(0, size)
            val progress = if (size == 0L) 0f else offset.toFloat() / size
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(item.optString("display_name"), maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
                if (job.optBoolean("toDevice")) Text("Downloads/LifeDrive", style = MaterialTheme.typography.bodySmall)
                Text(L(when (state) { "paused" -> "Paused"; "failed" -> "Stopped"; else -> "Downloading…" }) + " · " +
                    "${(progress * 100).toInt()}% · ${sizeLabel(offset)} / ${sizeLabel(size)}", style = MaterialTheme.typography.bodySmall)
                LinearProgressIndicator(progress = { progress.coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                Row {
                    if (state in listOf("paused", "failed")) TextButton(onClick = { if (scope != null) model.work {
                        NetworkDownloads.resume(model.context, scope, id)
                        if (model.identity?.scope == scope) model.showTransferStarted(L("Downloading in the background. View progress in Share & receive."))
                    } }) { Text(L("Resume")) }
                    if (state in listOf("queued", "running")) TextButton(onClick = { if (scope != null) model.work { NetworkDownloads.control(model.context, scope, id, cancel = false) } }) { Text(L("Pause")) }
                    TextButton(onClick = { if (scope != null) model.work { NetworkDownloads.control(model.context, scope, id, cancel = true) } }) { Text(L("Cancel")) }
                }
            }
        } }
    }
}

@Composable private fun CopySection(model: AppModel) {
    val scope = model.identity?.scope ?: return
    val revision by FileCopies.changes.collectAsState()
    val copies = remember(scope, revision) { FileCopies.jobs(model.context, scope).filter { it.optString("state") in listOf("queued", "running") } }
    if (copies.isEmpty()) return
    InsetSection(L("Copy to Files")) {
        copies.forEach { copy -> key(copy.getString("id")) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(copy.getString("name"), maxLines = 2, style = MaterialTheme.typography.titleSmall)
                val total = copy.optLong("total"); val offset = copy.optLong("offset")
                if (copy.optBoolean("convert")) {
                    // The node reports a share of the video's length; until it has one, show activity.
                    Text(L("Converting {0} to MP4…", DriveObject(copy.getJSONObject("item"), copy.optString("area")).name), style = MaterialTheme.typography.bodySmall)
                    if (offset > 0) LinearProgressIndicator(progress = { (offset.toFloat() / total).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                    else LinearProgressIndicator(Modifier.fillMaxWidth())
                } else Text(L("Copying {0} to {1}…", copy.optString("current_name"), copy.getString("destination").let { if (it == "/") L("Files") else it }), style = MaterialTheme.typography.bodySmall)
                if (!copy.optBoolean("convert") && total > 0) {
                    LinearProgressIndicator(progress = { (offset.toDouble() / total).toFloat().coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                    Text("${sizeLabel(offset)} / ${sizeLabel(total)}", style = MaterialTheme.typography.bodySmall)
                }
            }
        } }
    }
}
