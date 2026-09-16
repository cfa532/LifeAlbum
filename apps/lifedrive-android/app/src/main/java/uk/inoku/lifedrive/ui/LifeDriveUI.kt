@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
package uk.inoku.lifedrive.ui

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.PickVisualMediaRequest
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import uk.inoku.lifedrive.platform.*
import java.io.File

@Composable fun LifeDriveUI(model: AppModel) {
    val dark = isSystemInDarkTheme()
    val colors = if (dark) darkColorScheme(primary = Color(0xFF0A84FF), background = Color(0xFF000000), surface = Color(0xFF1C1C1E))
        else lightColorScheme(primary = Color(0xFF007AFF), background = Color(0xFFF2F2F7), surface = Color.White)
    MaterialTheme(colorScheme = colors) {
        var tab by rememberSaveable { mutableIntStateOf(0) }
        var route by rememberSaveable(model.identity?.scope) { mutableStateOf("") }
        val snackbar = remember { SnackbarHostState() }
        LaunchedEffect(model.toast) { model.toast?.let { snackbar.showSnackbar(it); model.toast = null } }
        BackHandler(route.isNotEmpty()) { route = "" }
        Scaffold(containerColor = colors.background, snackbarHost = { SnackbarHost(snackbar) }, bottomBar = {
            NavigationBar(containerColor = colors.surface, tonalElevation = 0.dp) {
                listOf("Files" to Icons.Outlined.Folder, "Synced" to Icons.Outlined.Layers, "Settings" to Icons.Outlined.Settings).forEachIndexed { index, (name, icon) ->
                    NavigationBarItem(selected = tab == index, onClick = { tab = index; route = "" }, icon = { Icon(icon, name) }, label = { Text(name) },
                        colors = NavigationBarItemDefaults.colors(indicatorColor = Color.Transparent, selectedIconColor = colors.primary, selectedTextColor = colors.primary))
                }
            }
        }) { insets ->
            // Page bars must not add the status-bar inset a second time.
            Box(Modifier.padding(insets).consumeWindowInsets(insets).fillMaxSize()) {
                when (route) {
                    "devices" -> DevicesScreen(model, { route = "" }, { route = "browser" })
                    "browser" -> BrowserScreen(model) { route = "devices" }
                    "sync" -> AutoSyncScreen(model) { route = "" }
                    "sharing" -> SharingScreen(model) { route = "" }
                    else -> when (tab) {
                        0 -> FilesScreen(model)
                        1 -> SyncedScreen(model) { route = "sync" }
                        2 -> SettingsScreen(model) { route = it }
                    }
                }
                if ((model.busy && model.transfer.isNotEmpty()) || model.uploadsRunning) Surface(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(12.dp), shape = RoundedCornerShape(16.dp), shadowElevation = 5.dp) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                        val foreground = model.busy && model.transfer.isNotEmpty()
                        Text(if (foreground) model.transfer else model.uploadStatus, Modifier.weight(1f).padding(horizontal = 12.dp), style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = { if (foreground) model.cancel() else model.pauseUploads() }) { Text(if (foreground) "Cancel" else "Pause") }
                    }
                }
            }
        }
        if (model.pairing) ModalBottomSheet(onDismissRequest = { if (!model.busy) model.pairing = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) { PairingScreen(model) }
        if (model.message != null) AlertDialog(onDismissRequest = { model.message = null }, title = { Text("LifeDrive") }, text = { Text(model.message!!) }, confirmButton = { TextButton(onClick = { model.message = null }) { Text("OK") } })
        model.incomingLink?.let { SharedLinkScreen(model, it) { model.incomingLink = null } }
    }
}

@Composable fun PageBar(title: String, back: (() -> Unit)? = null, actions: @Composable RowScope.() -> Unit = {}) {
    CenterAlignedTopAppBar(title = { Text(title, fontSize = 18.sp, fontWeight = FontWeight.SemiBold) },
        navigationIcon = { if (back != null) IconButton(onClick = back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } }, actions = actions,
        colors = TopAppBarDefaults.centerAlignedTopAppBarColors(containerColor = MaterialTheme.colorScheme.background))
}
@Composable fun Group(title: String = "", content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        if (title.isNotEmpty()) Text(title, Modifier.padding(start = 16.dp, bottom = 7.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelLarge)
        Surface(modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(12.dp)) { Column(content = content) }
    }
}
@Composable fun SettingRow(title: String, value: String = "", icon: ImageVector? = null, destructive: Boolean = false, action: (() -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().then(if (action != null) Modifier.clickable(onClick = action) else Modifier).padding(horizontal = 16.dp, vertical = 15.dp), verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) { Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(24.dp)); Spacer(Modifier.width(12.dp)) }
        Text(title, Modifier.weight(1f), color = if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface)
        if (value.isNotEmpty()) Text(value, Modifier.widthIn(max = 180.dp).padding(start = 12.dp), maxLines = 1, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (action != null && !destructive) Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
@Composable fun EmptyState(title: String, detail: String, icon: ImageVector = Icons.Outlined.FolderOpen, onClick: (() -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().padding(32.dp).then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Spacer(Modifier.height(45.dp)); Icon(icon, null, Modifier.size(56.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(title, fontSize = 21.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
    }
}
@Composable fun EditDialog(title: String, initial: String, hint: String = "", save: (String) -> Unit, dismiss: () -> Unit) {
    var value by remember { mutableStateOf(initial) }
    AlertDialog(onDismissRequest = dismiss, title = { Text(title) }, text = {
        OutlinedTextField(value, { value = it }, label = { Text(hint.ifEmpty { title }) }, singleLine = true)
    }, confirmButton = { TextButton(onClick = { save(value); dismiss() }, enabled = value.isNotBlank()) { Text("Save") } }, dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } })
}
@Composable fun Confirm(title: String, message: String, action: String, confirm: () -> Unit, dismiss: () -> Unit) {
    AlertDialog(onDismissRequest = dismiss, title = { Text(title) }, text = { Text(message) },
        confirmButton = { TextButton(onClick = { confirm(); dismiss() }) { Text(action, color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } })
}
fun sizeLabel(size: Long): String = when { size >= 1_000_000_000 -> "%.1f GB".format(size / 1e9); size >= 1_000_000 -> "%.1f MB".format(size / 1e6); size >= 1000 -> "%.1f KB".format(size / 1e3); else -> "$size bytes" }

@Composable private fun PairingScreen(model: AppModel) {
    var name by rememberSaveable { mutableStateOf("") }; var label by rememberSaveable { mutableStateOf("My Android") }
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) model.work {
        val text = withContext(Dispatchers.IO) { model.context.contentResolver.openInputStream(uri)?.use { it.readBounded(65537).toString(Charsets.UTF_8) } ?: error("The invitation could not be read") }
        model.pair(text, name, label)
    } }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Icon(Icons.Outlined.Shield, null, Modifier.size(48.dp), tint = MaterialTheme.colorScheme.primary)
        Text("Set up your LifeDrive", fontSize = 24.sp, fontWeight = FontWeight.SemiBold)
        Text("Paste the invitation from your node to create your personal drive, or import an invitation from another person or one of your devices.", textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth(), placeholder = { Text("Your name") }, singleLine = true)
        OutlinedTextField(label, { label = it }, Modifier.fillMaxWidth(), placeholder = { Text("This device’s name") }, singleLine = true)
        Button(onClick = { importer.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) }, enabled = !model.busy, modifier = Modifier.fillMaxWidth()) { Text("Choose identity file") }
        OutlinedButton(onClick = {
            val text = model.context.getSystemService(ClipboardManager::class.java).primaryClip?.getItemAt(0)?.coerceToText(model.context)?.toString()
            if (text.isNullOrBlank()) model.message = "Copy a LifeDrive invitation first." else model.pair(text, name, label)
        }, enabled = !model.busy, modifier = Modifier.fillMaxWidth()) { Text("Paste invitation") }
        if (model.busy) { CircularProgressIndicator(); Text(if (model.verificationCode.isEmpty()) "Connecting…" else "Match code: ${model.verificationCode}\nApprove this device from My devices on your other device. If no request is listed there, refresh that list.", textAlign = TextAlign.Center); TextButton(onClick = model::cancel) { Text("Cancel") } }
        Text("Need help recovering access? Contact your node operator.", style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
    }
}

@Composable fun FilesScreen(model: AppModel, initialPath: String = "/", area: String = "files", initialTrash: Boolean = false, back: (() -> Unit)? = null) {
    var path by rememberSaveable(initialPath, area) { mutableStateOf(initialPath) }
    var deleted by rememberSaveable(initialTrash) { mutableStateOf(initialTrash) }
    var menu by remember { mutableStateOf(false) }
    var searchDialog by remember { mutableStateOf(false) }; var query by rememberSaveable { mutableStateOf("") }
    var contentMatches by remember { mutableStateOf<Set<String>>(emptySet()) }; var searching by remember { mutableStateOf(false) }; var skipped by remember { mutableIntStateOf(0) }
    var snapshotContents by remember { mutableStateOf(false) }
    var folderDialog by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf<DriveObject?>(null) }
    var selecting by remember { mutableStateOf(false) }; var chosen by remember { mutableStateOf<Set<String>>(emptySet()) }
    var batchAction by remember { mutableStateOf("") }
    var legacyScan by remember { mutableStateOf(false) }
    var legacyCode by remember { mutableStateOf<String?>(null) }
    var action by remember { mutableStateOf("") }; var selected by remember { mutableStateOf<DriveObject?>(null) }
    var preview by remember { mutableStateOf<DriveObject?>(null) }
    var export by remember { mutableStateOf<File?>(null) }
    val uploadNotifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    fun uploadSelected(uris: List<Uri>) {
        if (uris.isEmpty()) return
        model.upload(uris, path)
        if (android.os.Build.VERSION.SDK_INT >= 33 && androidx.core.content.ContextCompat.checkSelfPermission(model.context, android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            uploadNotifications.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    val uploader = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments(), ::uploadSelected)
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(), ::uploadSelected)
    val saver = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        val file = export
        if (uri != null && file != null) model.exclusive {
            withContext(Dispatchers.IO) { model.context.contentResolver.openOutputStream(uri)?.use { out -> file.inputStream().use { it.copyTo(out) } } ?: error("Could not open the destination") }
            model.toast = "Saved ${file.name}"; file.parentFile?.deleteRecursively(); export = null
        }
    }
    val all = model.listing(area, deleted)
    LaunchedEffect(query, snapshotContents, path, area, all) {
        contentMatches = emptySet(); skipped = 0
        if (query.isBlank() || !snapshotContents || area != "files" || deleted) return@LaunchedEffect
        searching = true
        try {
            val matches = mutableSetOf<String>()
            for (item in all.filter { !it.folder && (path == "/" || it.path.startsWith("$path/")) && !it.name.contains(query, true) }) {
                try { when (contentMatch(model, item, query)) { true -> { matches += item.id; contentMatches = matches.toSet() }; null -> skipped++; false -> {} } }
                catch (e: CancellationException) { throw e } catch (_: Exception) { skipped++ }
            }
        } finally { searching = false }
    }
    val visible = all.filter { item ->
        if (query.isNotBlank()) !item.folder && (path == "/" || item.path.startsWith("$path/")) && (item.name.contains(query, true) || item.id in contentMatches)
        else deleted || item.parent == path
    }.sortedWith(compareBy<DriveObject> { !it.folder }.thenComparator { a, b -> when (model.sort) { "Size" -> b.size.compareTo(a.size).takeIf { it != 0 } ?: a.name.compareTo(b.name, true); "Type" -> a.mime.compareTo(b.mime).takeIf { it != 0 } ?: a.name.compareTo(b.name, true); else -> a.name.compareTo(b.name, true) } })
    fun goBack() { if (query.isNotEmpty()) query = "" else if (deleted && !initialTrash) deleted = false else if (path != initialPath) path = parentOf(path) else back?.invoke() }
    BackHandler(query.isNotEmpty() || path != initialPath || (deleted && !initialTrash)) { goBack() }
    androidx.compose.material3.pulltorefresh.PullToRefreshBox(isRefreshing = model.refreshing, onRefresh = model::refresh, modifier = Modifier.fillMaxSize()) {
    Column(Modifier.fillMaxSize()) {
        PageBar(if (deleted) { if (area == "backups") "Backup Trash" else "Trash" } else if (path == "/") "Files" else path.substringAfterLast('/'),
            if (back != null || path != initialPath || deleted || query.isNotEmpty()) ::goBack else null) {
            if ((model.refreshInFlight && !model.refreshing) || searching) CircularProgressIndicator(Modifier.padding(12.dp).size(20.dp), strokeWidth = 2.dp)
            if (!deleted && area == "files") {
                IconButton(onClick = { photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) }, enabled = model.identity != null && !model.busy) { Icon(Icons.Outlined.AddPhotoAlternate, "Upload photos and videos") }
                IconButton(onClick = { uploader.launch(arrayOf("*/*")) }, enabled = model.identity != null && !model.busy) { Icon(Icons.Outlined.NoteAdd, "Upload files") }
            }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreHoriz, "File options") }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(text = { Text("Search") }, onClick = { menu = false; searchDialog = true }, leadingIcon = { Icon(Icons.Outlined.Search, null) })
                    DropdownMenuItem(text = { Text(if (model.grid) "List view" else "Grid view") },
                        leadingIcon = { Icon(if (model.grid) Icons.AutoMirrored.Outlined.List else Icons.Outlined.GridView, null) },
                        onClick = { model.grid = !model.grid; model.setDisplay(); menu = false })
                    listOf("Name" to Icons.Outlined.SortByAlpha, "Size" to Icons.Outlined.Straighten, "Type" to Icons.Outlined.Category).forEach { (sort, icon) ->
                        DropdownMenuItem(text = { Text("Sort by $sort${if (model.sort == sort) " ✓" else ""}") },
                            leadingIcon = { Icon(icon, null) }, onClick = { model.sort = sort; model.setDisplay(); menu = false })
                    }
                    DropdownMenuItem(text = { Text("Select") }, leadingIcon = { Icon(Icons.Outlined.CheckBox, null) }, enabled = visible.isNotEmpty(), onClick = { selecting = true; menu = false })
                    if (!deleted && area == "files") {
                        HorizontalDivider()
                        DropdownMenuItem(text = { Text("New folder") }, leadingIcon = { Icon(Icons.Outlined.CreateNewFolder, null) }, enabled = model.identity != null && !model.busy, onClick = { menu = false; folderDialog = true })
                        DropdownMenuItem(text = { Text("Trash") }, leadingIcon = { Icon(Icons.Outlined.DeleteOutline, null) }, onClick = { menu = false; deleted = true; query = "" })
                        if (model.identity?.transport == "legacy") DropdownMenuItem(text = { Text("Sign a browser in") }, leadingIcon = { Icon(Icons.Outlined.QrCodeScanner, null) }, onClick = { menu = false; legacyScan = true })
                    }
                }
            }
        }
        if (query.isNotEmpty()) Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) { Text("Results for “$query”", Modifier.weight(1f)); TextButton(onClick = { query = "" }) { Text("Clear") } }
        if (skipped > 0) Text("$skipped files could not be searched by contents.", Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall)
        if (selecting) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { chosen = visible.map { it.id }.toSet() }) { Text("Select all") }
            Text("${chosen.size} selected", style = MaterialTheme.typography.bodySmall)
            (if (deleted) listOf("Restore", "Delete permanently") else listOf("Move", if (area == "backups") "Copy to Files" else "Copy", "Delete")).forEach { label -> TextButton(onClick = { batchAction = label }, enabled = chosen.isNotEmpty() && !model.busy) { Text(label) } }
            TextButton(onClick = { selecting = false; chosen = emptySet() }) { Text("Done") }
        }
        if (model.identity == null) EmptyState("Not connected", "Tap here to connect to your node and see your files.", onClick = { model.pairing = true })
        else if (visible.isEmpty()) EmptyState(if (query.isNotEmpty()) "No results" else if (deleted) "Trash is empty" else "No files", if (query.isNotEmpty()) "Try another keyword." else if (deleted) "Deleted items will appear here." else "Files saved on your node appear here.")
        else {
            val open: (DriveObject) -> Unit = { if (selecting) chosen = if (it.id in chosen) chosen - it.id else chosen + it.id else if (it.folder && !deleted) { path = it.path; query = "" } else if (!it.folder) preview = it }
            val choose: (DriveObject, String) -> Unit = { item, choice -> selected = item; action = choice }
            if (model.grid) LazyVerticalGrid(GridCells.Adaptive(104.dp), Modifier.weight(1f), contentPadding = PaddingValues(16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                items(visible, key = { it.id }) { item -> Box { FileTile(model, item, true, deleted, { open(item) }) { choose(item, it) }; if (selecting) Checkbox(item.id in chosen, { open(item) }, Modifier.align(Alignment.TopEnd)) } }
            } else LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(horizontal = 16.dp)) {
                items(visible, key = { it.id }) { item ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (selecting) Checkbox(item.id in chosen, { open(item) })
                        Box(Modifier.weight(1f)) { FileTile(model, item, false, deleted, { open(item) }) { choose(item, it) } }
                    }
                    HorizontalDivider(Modifier.padding(start = 66.dp), color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = .3f))
                }
            }
        }
    }
    }
    if (searchDialog) {
        var text by remember { mutableStateOf(query) }
        AlertDialog(onDismissRequest = { searchDialog = false }, text = { Column {
            OutlinedTextField(text, { text = it }, placeholder = { Text("Keywords") }, singleLine = true)
            if (area == "files" && !deleted) Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(model.searchContents, { model.searchContents = it; model.setDisplay() }); Text("Search file contents")
            }
        } }, confirmButton = { TextButton(onClick = { snapshotContents = model.searchContents; query = text.trim(); searchDialog = false }) { Text("Search") } }, dismissButton = { TextButton(onClick = { searchDialog = false }) { Text("Cancel") } })
    }
    if (folderDialog) EditDialog("New folder", "", "Name", { model.mutate("folder_create", area, mapOf("parent_path" to path, "name" to it)) }, { folderDialog = false })
    selected?.let { item ->
        when (action) {
            "Rename" -> EditDialog("Rename", item.name, save = { model.mutate("object_move", area, mapOf("source_path" to item.path, "destination_parent" to item.parent, "name" to it), item) }, dismiss = { action = "" })
            "Move", "Copy", "Copy to Files", "Restore" -> DestinationDialog(model, item, action, { action = "" })
            "Delete", "Delete permanently" -> Confirm(action, if (deleted) "Permanently delete ${item.name}? This cannot be undone." else "Move ${item.name} to Trash?", action, {
                model.mutate(if (deleted) "object_purge" else "object_trash", area, mapOf((if (deleted) "trash_path" else "path") to item.readPath), item)
            }, { action = "" })
            "Download" -> LaunchedEffect(item.id) {
                action = ""
                model.exclusive {
                    if (item.mime.startsWith("image/") || item.mime.startsWith("video/")) model.downloadMedia(item)
                    else { export = exportCopy(model.context, model.localCopy(item)); saver.launch(item.name) }
                }
            }
            "Share" -> LaunchedEffect(item.id) {
                action = ""; sharing = item
            }
        }
    }
    preview?.let { PreviewScreen(model, it) { preview = null } }
    sharing?.let { ShareComposer(model, it) { sharing = null } }
    if (batchAction.isNotEmpty()) BatchDialog(model, all.filter { it.id in chosen }, batchAction) { batchAction = ""; chosen = emptySet(); selecting = false }
    if (legacyScan) androidx.compose.ui.window.Dialog(onDismissRequest = { legacyScan = false }, properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) { Column { PageBar("Sign a browser in", { legacyScan = false }); Scanner { legacyCode = it; legacyScan = false } } }
    }
    legacyCode?.let { code -> AlertDialog(onDismissRequest = { legacyCode = null }, title = { Text("Sign this browser in?") }, text = { Text("Only approve a browser whose code you are scanning yourself. This session lasts 15 minutes.") },
        confirmButton = { TextButton(onClick = { legacyCode = null; model.exclusive {
            val envelope = LegacySession.qrEnvelope(code, model.identity!!)
            withContext(Dispatchers.IO) { model.client().call("qr_login_deposit", mapOf("token" to envelope.first, "sealed" to envelope.second)) }
            model.toast = "Sent to that browser — it should sign in right away."
        } }) { Text("Sign in") } }, dismissButton = { TextButton(onClick = { legacyCode = null }) { Text("Cancel") } }) }
}

@Composable private fun FileTile(model: AppModel, item: DriveObject, grid: Boolean, deleted: Boolean, open: () -> Unit, action: (String) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val icon = when { item.folder -> Icons.Outlined.Folder; item.mime.startsWith("image/") -> Icons.Outlined.Image; item.mime.startsWith("video/") -> Icons.Outlined.PlayCircle; item.mime.startsWith("audio/") -> Icons.Outlined.MusicNote; else -> Icons.Outlined.Description }
    Box {
        val modifier = Modifier.fillMaxWidth().combinedClickable(enabled = !model.busy, onClick = open, onLongClickLabel = "Actions for ${item.name}", onLongClick = { menu = true })
        // Match iOS caption metrics; overriding only fontSize inherited the
        // body text's much taller line height and letter spacing.
        val caption = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp, lineHeight = 14.sp, letterSpacing = 0.sp)
        val smallCaption = caption.copy(fontSize = 11.sp, lineHeight = 13.sp)
        if (grid) Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Surface(Modifier.size(104.dp), shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surface) {
                Box(contentAlignment = Alignment.Center) { FileCover(model, item, icon, Modifier.size(104.dp), textPreview = true) }
            }
            Text(item.name, Modifier.fillMaxWidth(), minLines = 2, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center, style = caption)
            Text(if (item.folder) " " else sizeLabel(item.size), minLines = 1, maxLines = 1, style = smallCaption, color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (deleted) Text(item.raw.optString("original_path", item.path), Modifier.fillMaxWidth(), minLines = 2, maxLines = 2,
                overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center, style = smallCaption, color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else Row(modifier.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            FileCover(model, item, icon, Modifier.size(38.dp))
            Column(Modifier.weight(1f).padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(item.name, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.bodyLarge.copy(fontSize = 17.sp, lineHeight = 22.sp, letterSpacing = 0.sp))
                if (!item.folder) Text(sizeLabel(item.size), maxLines = 1, style = caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (deleted) Text(item.raw.optString("original_path", item.path), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreHoriz, "Actions for ${item.name}") }
        }
        DropdownMenu(menu, { menu = false }) {
            val choices = if (deleted) listOf("Restore" to Icons.Outlined.Restore, "Delete permanently" to Icons.Outlined.DeleteForever) else buildList {
                if (!item.folder) add("Download" to Icons.Outlined.FileDownload)
                add("Rename" to Icons.Outlined.Edit)
                add("Move" to Icons.Outlined.Folder)
                add("Copy" to Icons.Outlined.ContentCopy)
                if (item.area == "backups") add("Copy to Files" to Icons.Outlined.ContentCopy)
                add("Share" to Icons.Outlined.Link)
                add("Delete" to Icons.Outlined.DeleteOutline)
            }
            choices.forEach { (choice, icon) ->
                DropdownMenuItem(text = { Text(choice) }, leadingIcon = { Icon(icon, null) },
                    enabled = !model.busy, onClick = { menu = false; action(choice) })
            }
        }
    }
}

@Composable private fun BatchDialog(model: AppModel, items: List<DriveObject>, action: String, dismiss: () -> Unit) {
    var destination by remember { mutableStateOf("/") }
    val area = if (action == "Copy to Files") "files" else items.firstOrNull()?.area ?: "files"
    val deleting = action.startsWith("Delete")
    val folders = listOf("/") + model.listing(area).filter { it.folder && (action != "Move" || items.none { selected -> it.path == selected.path || it.path.startsWith(selected.path + "/") }) }.map { it.path }.sorted()
    AlertDialog(onDismissRequest = dismiss, title = { Text("$action ${items.size} items?") }, text = {
        if (deleting) Text(if (action == "Delete permanently") "These items will be permanently deleted. This cannot be undone." else "These items will move to Trash.")
        else LazyColumn(Modifier.heightIn(max = 320.dp)) { items(folders) { path -> Row(Modifier.fillMaxWidth().clickable { destination = path }, verticalAlignment = Alignment.CenterVertically) { RadioButton(destination == path, { destination = path }); Text(path) } } }
    }, confirmButton = { TextButton(onClick = { model.mutateMany(action, items, destination); dismiss() }) { Text(action) } }, dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } })
}

@Composable private fun DestinationDialog(model: AppModel, item: DriveObject, action: String, dismiss: () -> Unit) {
    val area = if (action == "Copy to Files") "files" else item.area
    var destination by remember { mutableStateOf("/") }
    var name by remember { mutableStateOf(item.name) }
    val folders = listOf("/") + model.listing(area).filter { it.folder && (action != "Move" || (it.path != item.path && !it.path.startsWith(item.path + "/"))) }.map { it.path }.sorted()
    AlertDialog(onDismissRequest = dismiss, title = { Text(action) }, text = { Column {
        OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true)
        LazyColumn(Modifier.heightIn(max = 300.dp)) { items(folders) { folder -> Row(Modifier.fillMaxWidth().clickable { destination = folder }.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) { RadioButton(destination == folder, { destination = folder }); Text(folder) } } }
    } }, confirmButton = { TextButton(onClick = {
        val op = when (action) { "Move" -> "object_move"; "Restore" -> "trash_restore"; "Copy to Files" -> "backup_copy_to_files"; else -> "object_copy" }
        model.mutate(op, item.area, mapOf((if (action == "Restore") "trash_path" else "source_path") to item.readPath, "destination_parent" to destination, "name" to name), item); dismiss()
    }, enabled = name.isNotBlank()) { Text(action) } }, dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } })
}
