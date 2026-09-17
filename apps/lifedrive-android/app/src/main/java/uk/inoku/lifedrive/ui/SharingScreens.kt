@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package uk.inoku.lifedrive.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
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
@Composable fun SharingScreen(model: AppModel, back: () -> Unit) {
    var revoke by remember { mutableStateOf<JSONObject?>(null) }; var discard by remember { mutableStateOf<JSONObject?>(null) }
    var keep by remember { mutableStateOf<JSONObject?>(null) }; var compose by remember { mutableStateOf(false) }
    LaunchedEffect(model.identity?.scope) { model.loadSharing() }
    fun operate(op: String, values: Map<String, String>) = model.exclusive { withContext(Dispatchers.IO) { model.client().call(op, values) }; model.loadSharing(); model.refresh() }
    val requests = model.shares.filter { it.optString("kind") == "upload" }
    val shared = model.shares.filter { it.optString("kind") != "upload" }
    Column { PageBar("Sharing", back)
        PullToRefreshBox(isRefreshing = false, onRefresh = model::loadSharing, modifier = Modifier.fillMaxSize()) { Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            val waiting = model.deliveries
            // Only shown while something waits, as on iOS.
            if (waiting.isNotEmpty()) Group("Needs your approval (${waiting.size})",
                footer = "Anyone with an upload link can send a file. Nothing reaches your drive until you keep it.") {
                waiting.forEach { row -> Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(row.optString("display_name"), maxLines = 2, style = MaterialTheme.typography.titleSmall)
                    Text(deliveryCaption(model, row), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = {
                            // A delivery whose link is gone has no folder on record, so it asks where to put it.
                            if (row.optString("destination").isEmpty()) keep = row
                            else operate("pending_accept", mapOf("pending_path" to row.getString("pending_path"), "destination_parent" to ""))
                        }, enabled = !model.busy) { Text("Keep") }
                        OutlinedButton(onClick = { discard = row }, enabled = !model.busy, colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("Discard") }
                    }
                } }
            }
            // Request links let others send files in, so they sit with the button that makes them.
            Group("Request links", "A request link lets someone with no LifeDrive account send files into one folder. It always needs a password. What they send waits above until you keep it.") {
                ActionRow("Ask someone to send you files", Icons.Outlined.MoveToInbox) { compose = true }
                LinkList(model, requests) { revoke = it }
            }
            Group("Links you shared") {
                LinkList(model, shared) { revoke = it }
                if (shared.isEmpty()) Note("No links yet. Hold a file or folder and choose Share.")
            }
        } }
    }
    revoke?.let { row -> Confirm("Revoke this link?", "Anyone holding it stops being able to use it.", "Revoke", { operate("share_revoke", mapOf("token" to row.getString("token"))) }, { revoke = null }) }
    discard?.let { row -> Confirm("Discard this file?", "It is deleted rather than moved to the trash.", "Discard", { operate("pending_reject", mapOf("pending_path" to row.getString("pending_path"))) }, { discard = null }) }
    keep?.let { row ->
        var destination by remember { mutableStateOf(row.optString("destination").ifEmpty { "/" }) }
        AlertDialog(onDismissRequest = { keep = null }, title = { Text("Where should it go?") }, text = {
            LazyColumn(Modifier.heightIn(max = 300.dp)) { items(listOf("/") + model.objects.filter { it.folder }.map { it.path }) { folder ->
                Row(Modifier.fillMaxWidth().clickable { destination = folder }, verticalAlignment = Alignment.CenterVertically) { RadioButton(folder == destination, { destination = folder }); Text(folder) }
            } }
        }, confirmButton = { TextButton(onClick = { operate("pending_accept", mapOf("pending_path" to row.getString("pending_path"), "destination_parent" to destination)); keep = null }) { Text("Keep") } }, dismissButton = { TextButton(onClick = { keep = null }) { Text("Cancel") } })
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
    val url = "https://inoku.uk/share/$token?n=${model.identity?.node}"
    var copied by remember(token) { mutableStateOf(false) }
    val secondary = MaterialTheme.colorScheme.onSurfaceVariant
    // Measured before the padding, so a row's height includes it.
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(if (upload) Icons.Outlined.MoveToInbox else Icons.Outlined.Link, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary); Spacer(Modifier.width(8.dp))
            Text(linkTitle(row), Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
            if (row.optBoolean("exhausted")) Text("Used up", style = MaterialTheme.typography.labelSmall, color = Color(0xFFFF9500))
        }
        Text(url, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace, color = secondary)
        Text(linkDetail(row), style = MaterialTheme.typography.bodySmall, color = secondary)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = {
                model.context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("LifeDrive link", url))
                copied = true
            }, contentPadding = PaddingValues(horizontal = 12.dp)) {
                Icon(Icons.Outlined.ContentCopy, null, Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text(if (copied) "Copied" else "Copy link")
            }
            OutlinedButton(onClick = { revoke(row) }, contentPadding = PaddingValues(horizontal = 12.dp),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                Icon(Icons.Outlined.Cancel, null, Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text("Revoke")
            }
        }
    }
}

/** A link's path is a location, not a name: say what it is and where it leads. */
private fun linkTitle(row: JSONObject): String {
    val path = row.optString("path", "/")
    val name = if (path == "/") "Files" else path.substringAfterLast('/')
    return if (row.optString("kind") == "upload") "Into $name" else name
}

private fun linkDetail(row: JSONObject): String {
    val upload = row.optString("kind") == "upload"
    val limit = "${row.optInt("viewers_used")} of ${row.optInt("max_viewers")} ${if (upload) "files" else "opens"}"
    return "$limit · expires ${row.optString("expires_at").take(10)}${if (row.optBoolean("password_protected")) " · password" else ""}"
}

private fun deliveryCaption(model: AppModel, row: JSONObject): String {
    val size = android.text.format.Formatter.formatShortFileSize(model.context, row.optLong("plaintext_size"))
    val destination = row.optString("destination")
    val origin = if (destination.isEmpty()) "$size · the link that sent it is gone" else "$size · for $destination"
    val discardAt = row.optLong("discard_at")
    if (discardAt <= 0) return origin
    return "$origin · discarded ${java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM).format(java.util.Date(discardAt * 1000))} unless kept"
}

@Composable fun ShareComposer(model: AppModel, item: DriveObject?, dismiss: () -> Unit) {
    var destination by remember { mutableStateOf(item?.path ?: "/") }; var password by remember { mutableStateOf(if (item == null) b64(randomBytes(9)) else "") }
    var days by remember { mutableStateOf("7") }; var viewers by remember { mutableStateOf(if (item == null) "5" else "10") }; var maxMB by remember { mutableStateOf("100") }
    var createdURL by remember { mutableStateOf<String?>(null) }
    if (createdURL != null) {
        AlertDialog(onDismissRequest = dismiss, title = { Text("Share link created") }, text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(item?.name ?: destination)
            Text("Expires in $days days · $viewers ${if (item == null) "files" else "downloads"}")
            Text(createdURL!!, style = MaterialTheme.typography.bodySmall)
            TextButton(onClick = { model.context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("LifeDrive link", createdURL)); model.toast = "Copied" }) { Text("Copy link") }
            if (password.isNotEmpty()) {
                Text("Password: $password")
                TextButton(onClick = { model.context.getSystemService(android.content.ClipboardManager::class.java).setPrimaryClip(android.content.ClipData.newPlainText("LifeDrive password", password)); model.toast = "Copied" }) { Text("Copy password") }
            }
            Text("Anyone with the link${if (password.isNotEmpty()) " and password" else ""} can open it until its expiry or opening limit. Copies already saved cannot be recalled.", style = MaterialTheme.typography.bodySmall)
        } }, confirmButton = { TextButton(onClick = { shareText(model.context, createdURL!!) }) { Text("Share link") } }, dismissButton = { TextButton(onClick = dismiss) { Text("Done") } })
        return
    }
    AlertDialog(onDismissRequest = dismiss, title = { Text(if (item == null) "Create upload link" else "Share ${item.name}") }, text = { Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (item == null) OutlinedTextField(destination, { destination = it }, label = { Text("Destination folder") }, singleLine = true)
        OutlinedTextField(password, { password = it }, label = { Text(if (item == null) "Password (required)" else "Password (optional)") }, singleLine = true, visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation())
        OutlinedTextField(days, { days = it }, label = { Text("Expires in days") }, singleLine = true)
        OutlinedTextField(viewers, { viewers = it }, label = { Text(if (item == null) "Maximum files" else "Maximum downloads") }, singleLine = true)
        if (item == null) OutlinedTextField(maxMB, { maxMB = it }, label = { Text("Maximum upload size in MB") }, singleLine = true)
    } }, confirmButton = { TextButton(onClick = {
        model.exclusive {
            val duration = days.toLongOrNull() ?: error("Enter a number of days"); check(duration in 1..365)
            val limit = viewers.toIntOrNull() ?: error("Enter an opening limit"); check(limit in 1..10000) { "Choose an opening limit from 1 to 10000." }
            val mb = maxMB.toLongOrNull() ?: error("Enter a size limit"); check(mb in 1..2048) { "Choose a size limit from 1 to 2048 MB." }; val bytes = mb * 1024 * 1024
            if (item == null || password.isNotEmpty()) check(password.length in 4..64) { "Use a password from 4 to 64 characters." }
            val token = b64(randomBytes(24))
            withContext(Dispatchers.IO) { model.client(item?.area ?: "files").call("share_create", mapOf("token" to token, "path" to destination, "kind" to if (item == null) "upload" else if (item.folder) "folder" else "file",
                "expires_at" to Instant.now().plusSeconds(duration * 86400).toString(), "max_viewers" to limit.toString(), "password_hash" to if (password.isEmpty()) "" else hex(sha("$token:$password".toByteArray())), "max_bytes" to bytes.toString())) }
            createdURL = if (item == null) "http://drive.inoku.uk/?n=${model.identity?.node}#share=$token" else "https://inoku.uk/share/$token?n=${model.identity?.node}"
            model.loadSharing()
        }
    }, enabled = !model.busy) { Text("Create link") } }, dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } })
}

@Composable fun SharedLinkScreen(model: AppModel, input: Uri, dismiss: () -> Unit) {
    var name by remember(input) { mutableStateOf("") }; var cid by remember(input) { mutableStateOf("") }
    var token by remember(input) { mutableStateOf("") }; var node by remember(input) { mutableStateOf("") }
    var password by remember { mutableStateOf("") }; var failure by remember { mutableStateOf<String?>(null) }
    var resolved by remember { mutableStateOf(false) }; var busy by remember { mutableStateOf(false) }
    var uploadURL by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(input) {
        try {
            check(input.userInfo == null && input.port == -1)
            val uri = if (input.scheme == "lifedrive" && input.host in listOf("ipfs", "share")) Uri.parse("https://inoku.uk/${input.host}${input.encodedPath}" + (input.encodedQuery?.let { "?$it" } ?: "")) else input
            check(uri.scheme == "https" && uri.host == "inoku.uk" && uri.pathSegments.size == 2 && uri.getQueryParameters("n").size <= 1) { "This is not a LifeDrive share link." }
            node = uri.getQueryParameter("n").orEmpty(); check(node.isEmpty() || node.matches(Regex("[A-Za-z0-9_-]{27}")))
            val id = uri.pathSegments[1]
            when (uri.pathSegments[0]) {
                "ipfs" -> { check(validCID(id)) { "Invalid IPFS CID" }; cid = id; name = uri.getQueryParameter("name").orEmpty().ifEmpty { id }.take(255); resolved = true }
                "share" -> { check(node.isNotEmpty() && id.matches(Regex("[A-Za-z0-9_-]{22,64}"))); token = id }
                else -> error("Invalid shared link")
            }
        } catch (e: Exception) { failure = e.message ?: "Invalid shared link" }
    }
    fun resolve() {
        busy = true; failure = null
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    val origin = NodeResolver(model.context, node).current()
                    val reply = Http.run(origin, "share_open", mapOf("token" to token, "viewer" to (model.preferences.getString("viewer", null) ?: b64(randomBytes(24)).also { model.preferences.edit().putString("viewer", it).apply() }),
                        "password_hash" to if (password.isEmpty()) "" else hex(sha("$token:$password".toByteArray()))))
                    if (!validCID(reply.optString("content_id")) && reply.optJSONObject("share")?.optString("kind") != "upload") {
                        val mid = reply.optString("share_mid"); val filename = reply.optString("name")
                        check(mid.matches(Regex("[A-Za-z0-9_-]{27}"))) { "This share no longer contains an available file." }; validName(filename)
                        val stat = Http.rpc(origin, "FilesStat", listOf("", "mm://$mid:last/$filename")) as? JSONObject
                        val hash = stat?.optString("Hash", stat.optString("hash")).orEmpty()
                        if (validCID(hash)) reply.put("content_id", hash)
                    }
                    reply
                }
                name = result.optString("name", "Shared file"); cid = result.optString("content_id").takeIf(::validCID).orEmpty()
                if (result.optJSONObject("share")?.optString("kind") == "upload") uploadURL = "http://drive.inoku.uk/?n=$node#share=$token"
                resolved = true
            } catch (e: CancellationException) { throw e } catch (e: Exception) { failure = e.message }
            finally { busy = false }
        }
    }
    Dialog(onDismissRequest = dismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) { Column {
            PageBar("Shared file", dismiss)
            Column(Modifier.padding(24.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(name.ifEmpty { "A file shared with you" }, style = MaterialTheme.typography.headlineSmall)
                failure?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium) }
                if (!resolved && token.isNotEmpty()) {
                    OutlinedTextField(password, { password = it }, label = { Text("Password, if required") }, visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation())
                    Button(onClick = ::resolve, enabled = !busy) { Text("Open shared file") }
                }
                if (resolved && uploadURL != null) Button(onClick = { model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(uploadURL)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }) { Text("Open upload link in browser") }
                else if (resolved && cid.isNotEmpty()) {
                    OutlinedTextField(name, { name = it }, label = { Text("Save as") }, singleLine = true)
                    if (model.identity == null) Button(onClick = { dismiss(); model.pairing = true }) { Text("Connect to your node") }
                    else Button(onClick = {
                        model.exclusive {
                            validName(name)
                            val response = withContext(Dispatchers.IO) { model.client().household.call("ipfs_pin", mapOf("cid" to cid, "name" to name)) }
                            check(response.optBoolean("pinned")) { "The node did not confirm that this file was pinned." }
                            model.toast = "Saved to your node"; model.refresh(); dismiss()
                        }
                    }, enabled = !model.busy) { Text("Save to my node") }
                } else if (resolved) {
                    Text("This link did not return a shareable CID. Open it in your browser to download the file.")
                    TextButton(onClick = { model.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("http://drive.inoku.uk/?n=$node#share=$token")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }) { Text("Open in browser") }
                }
                if (busy || model.busy) CircularProgressIndicator()
            }
        } }
    }
}
