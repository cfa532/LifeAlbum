@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
package uk.inoku.lifedrive.ui

import uk.inoku.lifedrive.core.L

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*

/** A linked location occupies the same slot as a regular folder, with a drive icon so it is recognizable without a separate section. */
@Composable internal fun NetworkDriveTile(drive: NetworkDrive, grid: Boolean, canManage: Boolean, enabled: Boolean,
                                         open: () -> Unit, rename: () -> Unit, remove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val accent = MaterialTheme.colorScheme.primary
    Box {
        val modifier = Modifier.fillMaxWidth().combinedClickable(enabled = enabled, onClick = open,
            onLongClickLabel = L("Actions for {0}", drive.name), onLongClick = { if (canManage) menu = true })
        if (grid) Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(MaterialTheme.shapes.medium).background(accent.copy(alpha = 0.08f)), contentAlignment = Alignment.Center) {
                Icon(Icons.Outlined.Storage, null, Modifier.fillMaxSize(0.42f), tint = accent)
            }
            Text(drive.name, Modifier.fillMaxWidth(), minLines = 2, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center, style = MaterialTheme.typography.labelMedium)
        } else Row(modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.Storage, null, Modifier.size(38.dp).padding(7.dp), tint = accent)
            Column(Modifier.weight(1f).padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(drive.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                Text(drive.location, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (canManage) IconButton(onClick = { menu = true }, enabled = enabled) {
                Icon(Icons.Outlined.MoreVert, L("Actions for {0}", drive.name), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem(text = { Text(L("Rename")) }, leadingIcon = { Icon(Icons.Outlined.Edit, null) }, onClick = { menu = false; rename() })
            DropdownMenuItem(text = { Text(L("Delete Connection")) }, leadingIcon = { Icon(Icons.Outlined.DeleteOutline, null) },
                colors = MenuDefaults.itemColors(textColor = MaterialTheme.colorScheme.error, leadingIconColor = MaterialTheme.colorScheme.error),
                onClick = { menu = false; remove() })
        }
    }
}

/** Rename and delete confirmations for linked drives. */
@Composable internal fun NetworkConnectionDialogs(actions: NetworkConnectionActions) {
    actions.renaming?.let { drive ->
        AlertDialog(onDismissRequest = { if (!actions.working) actions.reset() }, title = { Text(L("Rename connection")) }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(actions.alias, { actions.alias = it }, label = { Text(L("Alias")) }, singleLine = true, enabled = !actions.working)
                Text(L("Changes only the name shown in Files."), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (actions.failure.isNotEmpty()) Text(actions.failure, color = MaterialTheme.colorScheme.error)
                if (actions.working) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
        }, confirmButton = { TextButton(onClick = { actions.apply("network.rename", drive) }, enabled = !actions.working && actions.validAlias) { Text(L("Save")) } },
            dismissButton = { TextButton(onClick = actions::reset, enabled = !actions.working) { Text(L("Cancel")) } })
    }
    actions.removing?.let { drive ->
        AlertDialog(onDismissRequest = { if (!actions.working) actions.reset() }, title = { Text(L("Delete connection?")) },
            text = { Text(drive.name + "\n" + L("The files on the original share will remain unchanged.")) },
            confirmButton = { TextButton(onClick = { actions.apply("network.remove", drive) }, enabled = !actions.working,
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text(L("Delete Connection")) } },
            dismissButton = { TextButton(onClick = actions::reset, enabled = !actions.working) { Text(L("Cancel")) } })
    }
    if (actions.failure.isNotEmpty() && actions.renaming == null) AlertDialog(onDismissRequest = { actions.failure = "" }, title = { Text(L("Network drive connection")) },
        text = { Text(actions.failure) }, confirmButton = { TextButton(onClick = { actions.failure = "" }) { Text(L("OK")) } })
}

/** Browse one linked drive with Files' tiles, covers and gallery. The page title is always the connection alias. */
@Composable fun NetworkDriveScreen(model: AppModel, drive: NetworkDrive, back: () -> Unit) {
    val browser = model.networkBrowser(drive.id)
    val area = NETWORK_AREA + drive.id
    val gridState = rememberLazyGridState()
    val listState = rememberLazyListState()
    var menu by remember { mutableStateOf(false) }
    var action by remember { mutableStateOf("") }; var selected by remember { mutableStateOf<DriveObject?>(null) }
    // Opening, returning to the app and Refresh revalidate the saved listing; none of them clears it.
    LaunchedEffect(browser, model.isForeground) { if (model.isForeground && model.mediaPreview == null) browser.refresh() }
    DisposableEffect(browser) { onDispose { browser.stop() } }
    val fileSort = model.fileSort(browser.path, area, false)
    val visible = browser.entries.sortedWith { a, b -> model.compareFiles(a, b, fileSort) }
    val viewerTarget = model.mediaPreview?.let { it.items.getOrNull(it.page)?.id } ?: model.mediaReturnTarget
    LaunchedEffect(viewerTarget, visible.map { it.id }, model.grid, model.mediaPreview == null) {
        val index = visible.indexOfFirst { it.id == viewerTarget }
        if (index < 0) return@LaunchedEffect
        val shown = if (model.grid) gridState.layoutInfo.visibleItemsInfo.any { it.index == index } else listState.layoutInfo.visibleItemsInfo.any { it.index == index }
        if (!shown) { if (model.grid) gridState.animateScrollToItem(index) else listState.animateScrollToItem(index) }
    }
    // Covers for the visible window plus one screen further in the scroll direction, in
    // display order and named as a window: the node makes these before the folder's warmed
    // listing, and a later window replaces the previous one's unfinished covers.
    val warmScope = rememberCoroutineScope()
    var warmedWindow by remember { mutableStateOf("") }
    var warmJob by remember { mutableStateOf<Job?>(null) }
    val currentEntries by rememberUpdatedState(visible)
    val currentIdentity by rememberUpdatedState(model.identity)
    fun warmWindowAt(first: Int, count: Int, direction: Int) {
        val entries = currentEntries
        if (count <= 0 || entries.isEmpty()) return
        val id = "${drive.id}|${browser.path}|$first|$count|${if (direction < 0) "up" else "down"}"
        if (id == warmedWindow) return
        warmedWindow = id
        val indexes = (first until minOf(entries.size, first + count)).toMutableList()
        if (direction < 0) indexes += maxOf(0, first - count) until first
        else indexes += first + count until minOf(entries.size, first + 2 * count)
        // Video posters decode frames and read many megabytes; warming them four-wide
        // saturates the share and starves the folder's own listing. They are made
        // when their tile is actually visible.
        val windowed = indexes.mapNotNull(entries::getOrNull)
            .filter { Covers.kind(it) && !it.mime.startsWith("video/") && !it.mime.startsWith("audio/") }
        val identity = currentIdentity ?: return
        warmJob?.cancel()
        // Scrolling reports a new window with every row it passes. The node serves this
        // phone's requests one at a time, so asking for each would queue the visible tiles'
        // own cover re-asks behind a stream of windows already left. Only the window
        // scrolling settles on is asked.
        if (windowed.isNotEmpty()) warmJob = warmScope.launch {
            delay(250)
            ThumbnailBatcher.warm(DriveClient(model.context, identity, area), windowed)
        }
    }
    LaunchedEffect(model.grid) {
        var previous = -1
        snapshotFlow {
            if (model.grid) {
                val shown = gridState.layoutInfo.visibleItemsInfo
                if (shown.isEmpty()) null else shown.first().index to shown.last().index
            } else {
                val shown = listState.layoutInfo.visibleItemsInfo
                if (shown.isEmpty()) null else shown.first().index to shown.last().index
            }
        }.collect { window ->
            if (window == null) return@collect
            val (first, last) = window
            val direction = if (first >= previous) 1 else -1
            val changed = previous != first
            previous = first
            if (changed) warmWindowAt(first, last - first + 1, direction)
        }
    }
    // The top-left Back moves up one folder and leaves the drive from its root.
    fun goBack() { if (browser.path != "/") browser.navigate(parentOf(browser.path)) else { model.closeNetworkBrowser(drive.id); back() } }
    BackHandler(true) { goBack() }
    val page = MaterialTheme.colorScheme.surfaceContainerLowest
    Column(Modifier.fillMaxSize().background(page)) {
        PageBar(drive.name, ::goBack, page) {
            if (browser.refreshing && browser.hasListing && !browser.pulling) CircularProgressIndicator(Modifier.padding(12.dp).size(20.dp), strokeWidth = 2.dp)
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, L("File options")) }
                DropdownMenu(menu, { menu = false }) {
                    // Choosing the active sort again reverses its direction. Ordering is saved per account, connection and folder.
                    listOf("Date" to Icons.Outlined.Schedule, "Original date" to Icons.Outlined.Event, "Name" to Icons.Outlined.SortByAlpha, "Size" to Icons.Outlined.Straighten, "Type" to Icons.Outlined.Category).forEach { (sort, icon) ->
                        DropdownMenuItem(text = { Text(L(if (sort == "Date") "Modified date" else if (sort == "Original date") "Date" else sort)) }, leadingIcon = { Icon(icon, null) },
                            trailingIcon = { if (fileSort.field == sort) Icon(if (fileSort.ascending) Icons.Outlined.ArrowUpward else Icons.Outlined.ArrowDownward, if (fileSort.ascending) L("Ascending") else L("Descending")) },
                            onClick = {
                                if (model.grid) gridState.requestScrollToItem(gridState.firstVisibleItemIndex, gridState.firstVisibleItemScrollOffset)
                                else listState.requestScrollToItem(listState.firstVisibleItemIndex, listState.firstVisibleItemScrollOffset)
                                model.chooseFileSort(browser.path, area, false, sort)
                                menu = false
                            })
                    }
                    HorizontalDivider()
                    DropdownMenuItem(text = { Text(if (model.grid) L("List view") else L("Grid view")) },
                        leadingIcon = { Icon(if (model.grid) Icons.AutoMirrored.Outlined.List else Icons.Outlined.GridView, null) },
                        onClick = { model.grid = !model.grid; model.setDisplay(); menu = false })
                    HorizontalDivider()
                    DropdownMenuItem(text = { Text(L("Refresh")) }, leadingIcon = { Icon(Icons.Outlined.Refresh, null) }, onClick = { menu = false; browser.refresh() })
                }
            }
        }
        // A pinned, left-aligned path whose segments each jump there. At the root it is hidden.
        if (browser.path != "/") PathBar(drive, browser.path) { browser.navigate(it) }
        if (browser.error.isNotEmpty()) Text(browser.error, Modifier.fillMaxWidth().padding(16.dp), color = MaterialTheme.colorScheme.error)
        PullToRefreshBox(isRefreshing = browser.pulling, onRefresh = { browser.refresh(visible = true) }, modifier = Modifier.weight(1f).fillMaxWidth()) {
            val open: (DriveObject) -> Unit = { if (it.folder) browser.navigate(it.path) else model.openPreview(it, visible.filter(Covers::kind)) }
            val choose: (DriveObject, String) -> Unit = { item, choice -> selected = item; action = choice }
            if (browser.refreshing && !browser.hasListing) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    CircularProgressIndicator(); Text(L("Connecting…"), style = MaterialTheme.typography.bodyMedium)
                }
            } else if (browser.entries.isEmpty() && browser.hasListing && browser.error.isEmpty()) EmptyState(L("Nothing here yet"), "", Icons.Outlined.Inbox)
            else if (model.grid) FileBrowserGrid(gridState, Modifier.fillMaxSize()) {
                itemsIndexed(visible, key = { _, it -> it.id }) { index, item ->
                    CompositionLocalProvider(LocalCoverRank provides index) { FileTile(model, item, true, false, { open(item) }) { choose(item, it) } }
                }
            } else LazyColumn(Modifier.fillMaxSize(), listState, contentPadding = PaddingValues(horizontal = 16.dp)) {
                itemsIndexed(visible, key = { _, it -> it.id }) { index, item ->
                    CompositionLocalProvider(LocalCoverRank provides index) { FileTile(model, item, false, false, { open(item) }) { choose(item, it) } }
                    HorizontalDivider(Modifier.padding(start = 50.dp), 0.5.dp, MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
    }
    selected?.let { item -> key(item.id) { FileActionDialogs(model, item, action) { action = "" } } }
}

@Composable private fun PathBar(drive: NetworkDrive, path: String, navigate: (String) -> Unit) {
    val segments = remember(path) { buildList { add("/" to "/"); var parent = ""; path.split('/').filter { it.isNotEmpty() }.forEach { parent += "/$it"; add(it to parent) } } }
    val scroll = rememberScrollState()
    // Long paths scroll horizontally, showing the current folder.
    LaunchedEffect(path, scroll.maxValue) { scroll.scrollTo(scroll.maxValue) }
    Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer).horizontalScroll(scroll).heightIn(min = 44.dp).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        segments.forEachIndexed { index, (name, target) ->
            if (index >= 2) Text("/", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            val current = target == path
            // A long folder name is cut with an ellipsis so one segment cannot fill the bar.
            Text(name, Modifier.widthIn(max = 160.dp).clickable { navigate(target) }.padding(horizontal = 4.dp, vertical = 12.dp)
                .semantics { if (target == "/") contentDescription = drive.name },
                color = if (current) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.primary,
                fontWeight = if (current) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
        }
    }
}

/** Setup: servers found on the node's LAN, sign-in, shared folder and alias. Connections are checked by the node before saving. */
@Composable fun NetworkConnectionSheet(model: AppModel, connector: NetworkConnector) {
    val dismiss = model::closeNetworkConnector
    val connected = connector.connected
    LaunchedEffect(connected) { if (connected != null) dismiss() }
    LaunchedEffect(model.identity?.scope) { if (model.identity?.scope != null && model.identity?.scope != connector.owner) dismiss() }
    val working = connector.working
    Dialog(onDismissRequest = { if (!working) dismiss() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false, dismissOnBackPress = !working, dismissOnClickOutside = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Scaffold(topBar = {
                CenterAlignedTopAppBar(title = { Text(L("New connection"), style = MaterialTheme.typography.titleMedium) },
                    navigationIcon = { IconButton(onClick = dismiss, enabled = !working) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, L("Cancel")) } },
                    actions = {
                        TextButton(onClick = connector::connect, enabled = connector.connectionReady) { Text(L("Connect")) }
                    })
            }) { padding ->
                ConnectionForm(connector, Modifier.padding(padding).imePadding())
            }
        }
    }
    // Progress is a centred dialog rather than a top-bar label, which clips long text. Only the share
    // search can be cancelled: it changes nothing on the node, while Connect saves a drive.
    if (working) AlertDialog(onDismissRequest = { if (connector.listingShares) connector.cancelSearch() },
        text = { Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
            Text(if (connector.listingShares) L("Finding shared folders…") else L("Connecting…"))
        } },
        confirmButton = { if (connector.listingShares) TextButton(onClick = connector::cancelSearch) { Text(L("Cancel")) } })
    if (connector.choosingShare) AlertDialog(onDismissRequest = connector::cancelChoosingShare, title = { Text(L("Choose a shared folder")) },
        text = { LazyColumn(Modifier.heightIn(max = 320.dp)) { items(connector.shares) { value ->
            Row(Modifier.fillMaxWidth().clickable { connector.choosingShare = false; connector.chooseShareThenConnect(value) }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.Folder, null, Modifier.padding(end = 12.dp)); Text(value)
            }
        } } }, confirmButton = {}, dismissButton = { TextButton(onClick = connector::cancelChoosingShare) { Text(L("Cancel")) } })
    if (connector.showingError) AlertDialog(onDismissRequest = { connector.showingError = false }, title = { Text(L("Network drive connection")) },
        text = { Text(connector.error) }, confirmButton = { TextButton(onClick = { connector.showingError = false }) { Text(L("OK")) } })
}

@Composable private fun ConnectionForm(connector: NetworkConnector, modifier: Modifier) {
    val field = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)
    val plain = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false)
    Column(modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 32.dp)) {
        Group(L("Available servers"), footer = (if (connector.partialDiscovery) L("Some devices may not appear. Enter their server address manually.")
            else L("Searches your node’s local network. Select a server or enter its address below.")) + "\n\n" +
            L("Read shared files over Wi-Fi or mobile data through your node. Your node must be reachable and able to connect to the server.")) {
            if (connector.searching) Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp); Text(L("Searching for network drives…"))
            }
            connector.servers.forEach { server ->
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = !connector.working) { connector.choose(server) }.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Dns, null, Modifier.padding(end = 14.dp), tint = MaterialTheme.colorScheme.primary)
                    Column(Modifier.weight(1f)) {
                        Text(server.name, style = MaterialTheme.typography.bodyLarge)
                        if (server.name != server.host) Text(server.host, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (connector.host == server.host && connector.share.isNotEmpty()) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Icon(Icons.Outlined.Folder, null, Modifier.size(14.dp)); Text(connector.share, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    if (connector.host == server.host) Icon(Icons.Outlined.Check, null, tint = MaterialTheme.colorScheme.primary)
                }
            }
            if (!connector.searching && connector.servers.isEmpty() && connector.discoveryError.isEmpty()) Note(L("No servers found. Enter a server address below."))
            if (connector.discoveryError.isNotEmpty()) Note(connector.discoveryError)
            ActionRow(L("Search again"), Icons.Outlined.Refresh, enabled = !connector.searching && !connector.working, action = connector::searchAgain)
        }
        Group(L("Server")) {
            OutlinedTextField(connector.host, connector::enterHost, field, label = { Text(L("Server name or LAN IP")) }, singleLine = true, enabled = !connector.working,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
            Column(field) {
                Text(L("Connect as"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(bottom = 4.dp))
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    listOf(false to L("Registered user"), true to L("Guest")).forEachIndexed { index, (guest, label) ->
                        SegmentedButton(connector.isGuest == guest, { connector.chooseGuest(guest) }, SegmentedButtonDefaults.itemShape(index, 2), enabled = !connector.working) { Text(label) }
                    }
                }
            }
            if (connector.isGuest) Note(L("Connect without a username or password. The server must allow guest access."))
            else {
                OutlinedTextField(connector.username, connector::enterUsername, field, label = { Text(L("Username")) }, singleLine = true, enabled = !connector.working, keyboardOptions = plain)
                OutlinedTextField(connector.password, connector::enterPassword, field, label = { Text(L("Password")) }, singleLine = true, enabled = !connector.working,
                    visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, keyboardType = KeyboardType.Password))
                OutlinedTextField(connector.domain, connector::enterDomain, field, label = { Text(L("Domain (optional)")) }, singleLine = true, enabled = !connector.working, keyboardOptions = plain)
            }
        }
        Group(L("Shared folder"), footer = L("Choose a shared folder. Alias is the name shown in Files. Files remain read-only.")) {
            ActionRow(L("Find shared folders"), Icons.Outlined.FolderOpen,
                enabled = !connector.working && connector.host.isNotBlank() && connector.authenticationReady, action = connector::findSharesNow)
            connector.shares.forEach { value ->
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = !connector.working) { connector.chooseShare(value) }.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Folder, null, Modifier.padding(end = 14.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(value, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                    if (connector.share == value) Icon(Icons.Outlined.Check, null, tint = MaterialTheme.colorScheme.primary)
                }
            }
            ToggleRow(L("Enter share manually"), connector.enteringShareManually, enabled = !connector.working) { connector.enteringShareManually = it }
            if (connector.enteringShareManually) OutlinedTextField(connector.share, connector::enterShare, field, label = { Text(L("Share name")) }, singleLine = true, enabled = !connector.working, keyboardOptions = plain)
            else if (connector.share.isNotEmpty() && connector.share !in connector.shares) SettingRow(L("Shared folder"), connector.share)
            OutlinedTextField(connector.name, { connector.name = it }, field, label = { Text(L("Alias")) }, singleLine = true, enabled = !connector.working)
        }
        if (connector.error.isNotEmpty() && !connector.showingError) Group { Note(connector.error, error = true) }
    }
}
