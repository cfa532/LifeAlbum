@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.ExperimentalFoundationApi::class)
package uk.inoku.lifedrive.ui

import uk.inoku.lifedrive.core.L

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.text.format.DateUtils
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.animation.core.animate
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.IntOffset
import kotlin.math.roundToInt
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.*
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Layers
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.SelectAll
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.Dp
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import uk.inoku.lifedrive.platform.*
import java.io.File

@Composable fun LifeDriveUI(model: AppModel) {
    key(model.identity?.scope, model.contentGeneration) { LifeDriveContent(model) }
}

@Composable private fun NetworkDownloadStatus(model: AppModel) {
    val scope = model.identity?.scope ?: return
    val revision by NetworkDownloads.changes.collectAsState()
    val errors = remember(scope, revision) { NetworkDownloads.failures(model.context, scope).all.toSortedMap() }
    val copyRevision by FileCopies.changes.collectAsState()
    val copyErrors = remember(scope, copyRevision) { FileCopies.failures(model.context, scope).all.toSortedMap() }
    val noticeRevision by TransferNotices.changes.collectAsState()
    val notice = remember(scope, noticeRevision) { TransferNotices.pending(model.context, scope).entries.firstOrNull() }
    LaunchedEffect(scope) { NetworkDownloads.recover(model.context, scope) }
    LaunchedEffect(scope, notice?.key, model.isForeground) {
        if (!model.isForeground) return@LaunchedEffect
        notice?.let {
            if (model.mediaPreview != null) android.widget.Toast.makeText(model.context, it.value.toString(), android.widget.Toast.LENGTH_LONG).show()
            else model.toast = it.value.toString()
            // A finished background job changed files or, for Approve all, incoming files.
            model.refresh(); model.loadSharing()
            delay(3500)
            TransferNotices.dismiss(model.context, scope, it.key)
        }
    }
    if (errors.isEmpty()) copyErrors.entries.firstOrNull()?.let { failure ->
        AlertDialog(onDismissRequest = {}, title = { Text(L("Copy to Files")) }, text = { Text(failure.value.toString()) },
            confirmButton = { TextButton(onClick = { FileCopies.dismiss(model.context, scope, failure.key) }) { Text(L("OK")) } },
            properties = androidx.compose.ui.window.DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false))
    }
    errors.entries.firstOrNull()?.let { failure ->
        AlertDialog(onDismissRequest = {}, title = { Text(L("Download")) },
            text = { Text(failure.value.toString()) },
            confirmButton = { TextButton(onClick = { NetworkDownloads.dismiss(model.context, scope, failure.key) }) { Text(L("OK")) } },
            properties = androidx.compose.ui.window.DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false))
    }
}

@Composable private fun LifeDriveContent(model: AppModel) {
    val colors = MaterialTheme.colorScheme
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var route by rememberSaveable(model.identity?.scope) { mutableStateOf("") }
    // After pairing, Auto sync opens once and asks to sync photos and videos.
    LaunchedEffect(model.offerPhotoSync, model.identity?.scope) { if (model.offerPhotoSync && model.identity != null) route = "sync" }
    var syncedNavigationID by rememberSaveable { mutableIntStateOf(0) }
    var syncedRoute by rememberSaveable { mutableStateOf("") }
    val syncedState = rememberSaveableStateHolder()
    // Tapping Files while it is already showing returns the screen to its
    // home, as tapping the Files tab does on iOS.
    var filesNavigationID by rememberSaveable { mutableIntStateOf(0) }
    val filesState = rememberSaveableStateHolder()
    val snackbar = remember { SnackbarHostState() }
    var showingUploads by remember { mutableStateOf(false) }
    var approving by remember { mutableStateOf<org.json.JSONObject?>(null) }
    var previewActionItem by remember { mutableStateOf<DriveObject?>(null) }
    var previewAction by remember { mutableStateOf("") }
    // The first device waiting for approval, when this device may approve it.
    val pendingApproval = model.pendingDevices.firstOrNull()?.takeIf { model.identity?.manager == true && !model.pairing }
    LaunchedEffect(model.toast) { model.toast?.let { snackbar.showSnackbar(it); model.toast = null } }
    fun selectTab(index: Int) {
        if (tab == 1) syncedRoute = route
        if (index == 1 && tab == 1) {
            syncedState.removeState(syncedNavigationID)
            syncedNavigationID++
            syncedRoute = ""
        }
        if (index == 0 && tab == 0) {
            filesState.removeState(filesNavigationID)
            filesNavigationID++
        }
        route = if (index == 1) syncedRoute else ""
        tab = index
    }
    BackHandler(route.isNotEmpty()) { route = "" }
    Scaffold(containerColor = colors.background, snackbarHost = { SnackbarHost(snackbar) }, bottomBar = {
        NavigationBar(containerColor = colors.surfaceContainer) {
            listOf(Triple(L("Files"), Icons.Filled.Folder, Icons.Outlined.Folder), Triple(L("Synced devices"), Icons.Filled.Layers, Icons.Outlined.Layers),
                Triple(L("Sharing"), Icons.Filled.SwapHoriz, Icons.Outlined.SwapHoriz),
                Triple(L("Settings"), Icons.Filled.Settings, Icons.Outlined.Settings)).forEachIndexed { index, (name, selectedIcon, icon) ->
                // One line, as the iOS tab bar: a wrapped label made its item taller,
                // and the bar centres each item, so the icons stopped lining up.
                NavigationBarItem(selected = tab == index, onClick = {
                    selectTab(index)
                }, icon = {
                    // Files waiting for approval, counted on the Sharing tab as on iOS.
                    val waiting = if (index == 2) model.deliveries.size else 0
                    BadgedBox(badge = { if (waiting > 0) Badge { Text("$waiting") } }) { Icon(if (tab == index) selectedIcon else icon, name) }
                }, label = {
                    Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        autoSize = TextAutoSize.StepBased(minFontSize = 8.sp, maxFontSize = MaterialTheme.typography.labelMedium.fontSize))
                })
            }
        }
    }) { insets ->
        // Page bars must not add the status-bar inset a second time.
        Box(Modifier.padding(insets).consumeWindowInsets(insets).fillMaxSize()) {
            when (route) {
                "devices" -> DevicesScreen(model, { route = "" }, { route = "browser" })
                "browser" -> BrowserScreen(model) { route = "devices" }
                "sync" -> AutoSyncScreen(model) { route = "" }
                else -> when (tab) {
                    0 -> filesState.SaveableStateProvider(filesNavigationID) { FilesScreen(model) }
                    1 -> syncedState.SaveableStateProvider(syncedNavigationID) { SyncedScreen(model) { route = "sync" } }
                    2 -> SharingScreen(model)
                    3 -> SettingsScreen(model) { route = it }
                }
            }
            if ((model.busy && model.transfer.isNotEmpty()) || model.uploadItems.isNotEmpty()) Surface(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(12.dp),
                shape = MaterialTheme.shapes.large, color = colors.surfaceContainerHigh, shadowElevation = 6.dp) {
                val foreground = model.busy && model.transfer.isNotEmpty()
                val upload = model.uploadItems.maxByOrNull { it.phase.priority }
                Row(Modifier.padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (foreground) {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text(model.transfer, Modifier.weight(1f).padding(horizontal = 12.dp), style = MaterialTheme.typography.bodySmall)
                        IconButton(onClick = model::cancel) { Icon(Icons.Outlined.Close, L("Cancel")) }
                    } else if (upload != null) {
                        Column(Modifier.weight(1f).clickable(role = Role.Button, onClickLabel = L("Upload details")) { showingUploads = true }
                            .padding(end = 12.dp)) {
                            Text(upload.name, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            // Give status/percentage its own line: a long name
                            // must never push actual progress out of the banner.
                            Text(upload.status, style = MaterialTheme.typography.bodySmall)
                            if (upload.phase == UploadPhase.SENDING) {
                                LinearProgressIndicator(progress = { upload.percent.coerceIn(0, 100) / 100f },
                                    modifier = Modifier.fillMaxWidth().padding(top = 6.dp))
                            } else if (upload.phase.active) {
                                LinearProgressIndicator(Modifier.fillMaxWidth().padding(top = 6.dp))
                            }
                            if (model.uploadItems.size > 1) Text(L("{0} files remaining", model.uploadItems.size),
                                style = MaterialTheme.typography.labelSmall, color = colors.onSurfaceVariant)
                        }
                        if (upload.cancellable) TextButton(onClick = { model.cancelUpload(upload.id) }) { Text(L("Cancel")) }
                    }
                }
            }
            // Floated over every page so a device manager sees the request wherever the app is, as on iOS.
            pendingApproval?.let { request -> ApprovalButton(request, Modifier.align(Alignment.BottomCenter)) { approving = request } }
        }
    }
    NetworkDownloadStatus(model)
    if (showingUploads) AlertDialog(onDismissRequest = { showingUploads = false },
        title = { Text(L("Uploads")) },
        text = {
            LazyColumn(Modifier.fillMaxWidth().heightIn(max = 400.dp)) {
                items(model.uploadItems, key = { it.id }) { upload ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
                            Text(upload.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(upload.status, style = MaterialTheme.typography.bodySmall)
                            if (upload.detail.isNotBlank()) Text(upload.detail, style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (upload.cancellable) TextButton(onClick = { model.cancelUpload(upload.id) }) { Text(L("Cancel")) }
                    }
                }
            }
        },
        dismissButton = { if (model.uploadsNeedRetry) TextButton(onClick = model::resumeUploads, enabled = !model.busy) { Text(L("Retry uploads")) } },
        confirmButton = { TextButton(onClick = { showingUploads = false }) { Text(L("Close")) } })
    approving?.let { request ->
        AlertDialog(onDismissRequest = { approving = null }, title = { Text(L("Approve this device?")) },
            text = { Text(L("“{0}” is asking to use your drive. Approve only if it shows the match code {1}.", request.optString("label", L("New device")), request.optString("verification_code"))) },
            confirmButton = { TextButton(onClick = { approving = null; model.approveDevice(request) }, enabled = !model.busy) { Text(L("Approve")) } },
            dismissButton = { TextButton(onClick = { approving = null }) { Text(L("Not now")) } })
    }
    if (model.pairing) ModalBottomSheet(onDismissRequest = { if (!model.busy) model.pairing = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) { PairingScreen(model) }
    if (model.message != null && model.mediaPreview == null) AlertDialog(onDismissRequest = { model.message = null },
        title = { Text(L("LifeDrive")) }, text = { Text(model.message!!) },
        confirmButton = { TextButton(onClick = { model.message = null }) { Text(L("OK")) } })
    else if (model.mediaPreview == null) model.conversionFailures.firstOrNull()?.let { failure ->
        AlertDialog(onDismissRequest = {}, title = { Text(L("Convert to MP4")) },
            text = { Text(L("Your node could not convert {0} to MP4.", failure.optString("name")) + "\n\n" + L(failure.optString("error"))) },
            confirmButton = { TextButton(onClick = { model.dismissConversionFailure(failure) }) { Text(L("OK")) } },
            properties = androidx.compose.ui.window.DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false))
    }
    model.incomingLink?.let { SharedLinkScreen(model, it) { model.incomingLink = null } }
    model.appUpdater.available?.takeIf { !model.appUpdater.downloading }?.let { update ->
        val context = androidx.compose.ui.platform.LocalContext.current
        AlertDialog(onDismissRequest = model.appUpdater::dismiss,
            title = { Text(L("Update available")) },
            text = { Text(L("LifeDrive {0} is available. Download and install it now?", update.versionName)) },
            confirmButton = { TextButton(onClick = { model.appUpdater.startDownload(context) }) { Text(L("Update")) } },
            dismissButton = { TextButton(onClick = model.appUpdater::dismiss) { Text(L("Not now")) } })
    }
    previewActionItem?.let { item ->
        key(item.id) { FileActionDialogs(model, item, previewAction) { previewAction = "" } }
    }
    model.mediaPreview?.let { session ->
        key(session) {
            PreviewScreen(model, session, model::closePreview) { item, action ->
                previewActionItem = item
                previewAction = action
                model.closePreview()
            }
        }
    }
}

@Composable fun PageBar(title: String, back: (() -> Unit)? = null, container: Color = MaterialTheme.colorScheme.background, leading: (@Composable () -> Unit)? = null, actions: @Composable RowScope.() -> Unit = {}) {
    Column {
    CenterAlignedTopAppBar(title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium) },
        navigationIcon = { if (leading != null) leading() else if (back != null) IconButton(onClick = back) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, L("Back")) } }, actions = actions,
        colors = TopAppBarDefaults.centerAlignedTopAppBarColors(containerColor = container, scrolledContainerColor = container))
    if (NodeConnection.offline) Row(
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
            .background(MaterialTheme.colorScheme.surfaceContainerLow)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Icons.Outlined.WifiOff, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
        Text(L("Offline"), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
    }
    }
}

/** An iOS-style inset grouped section: optional header and footer, rows separated by hairlines. */
@Composable fun Group(title: String = "", footer: String = "", busy: Boolean = false, help: (() -> Unit)? = null, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        if (title.isNotEmpty()) Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            if (busy) CircularProgressIndicator(Modifier.padding(start = 8.dp).size(12.dp), strokeWidth = 1.5.dp)
            // Keep explanations behind the same info icon used on iOS.
            if (help != null) IconButton(onClick = help) {
                Icon(Icons.Outlined.Info, L("About {0}", title), Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceContainerLow) { Separated(content = content) }
        if (footer.isNotEmpty()) Text(footer, Modifier.padding(start = 16.dp, end = 16.dp, top = 6.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
    }
}

/** Stacks rows and draws a separator between each pair that has height, inset like iOS lists. */
@Composable internal fun Separated(endInset: Dp = 0.dp, content: @Composable () -> Unit) {
    val line = MaterialTheme.colorScheme.outlineVariant
    var edges by remember { mutableStateOf(IntArray(0)) }
    Layout(content, Modifier.drawWithContent {
        drawContent()
        val stroke = 0.5.dp.toPx().coerceAtLeast(1f); val inset = 16.dp.toPx()
        val end = endInset.toPx()
        val (from, to) = if (layoutDirection == LayoutDirection.Rtl) end to size.width - inset else inset to size.width - end
        edges.forEach { y -> drawLine(line, Offset(from, y - stroke / 2), Offset(to, y - stroke / 2), stroke) }
    }) { measurables, constraints ->
        val rows = measurables.map { it.measure(constraints.copy(minHeight = 0)) }
        layout(constraints.maxWidth, rows.sumOf { it.height }) {
            var y = 0; val next = mutableListOf<Int>()
            rows.forEach { row -> if (row.height > 0 && y > 0) next += y; row.placeRelative(0, y); y += row.height }
            val found = next.toIntArray()
            if (!found.contentEquals(edges)) edges = found
        }
    }
}

/** A row that shows a value, or opens something when [action] is set. [editable] rows show their value in the accent color, as iOS does. */
@Composable fun SettingRow(title: String, value: String = "", icon: ImageVector? = null, detail: String = "", editable: Boolean = false, valueLines: Int = 1, middleEllipsis: Boolean = false, action: (() -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).then(if (action != null) Modifier.clickable(onClick = action) else Modifier).padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = if (value.isEmpty()) Arrangement.Start else Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) { Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(24.dp)); Spacer(Modifier.width(14.dp)) }
        // With a value, title and value each get up to half the row, and the
        // space either leaves unused goes between them, so the value sits at the end.
        // A fixed value width squeezed long titles onto three lines.
        Column(Modifier.weight(1f, fill = value.isEmpty()), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (value.isNotEmpty()) Text(value, Modifier.weight(1f, fill = false).padding(start = 12.dp), maxLines = valueLines, overflow = if (middleEllipsis) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis, textAlign = TextAlign.End,
            style = MaterialTheme.typography.bodyLarge, color = if (editable) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
        if (action != null && !editable) Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.padding(start = 4.dp), tint = MaterialTheme.colorScheme.outline)
    }
}
/** A button inside a group: accent (or error) text with no chevron, because it acts rather than navigates. */
@Composable fun ActionRow(title: String, icon: ImageVector? = null, destructive: Boolean = false, enabled: Boolean = true, action: () -> Unit) {
    val color = (if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary).let { if (enabled) it else it.copy(alpha = .38f) }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = enabled, role = Role.Button, onClick = action).padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) { Icon(icon, null, tint = color, modifier = Modifier.size(24.dp)); Spacer(Modifier.width(14.dp)) }
        Text(title, style = MaterialTheme.typography.bodyLarge, color = color)
    }
}
@Composable fun ToggleRow(title: String, checked: Boolean, enabled: Boolean = true, help: (() -> Unit)? = null, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = onChange).padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyLarge)
            if (help != null) Box(
                Modifier.padding(start = 4.dp).size(28.dp).clickable(role = Role.Button, onClick = help),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Outlined.Info, L("About {0}", title), Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
            }
        }
        Switch(checked, null, enabled = enabled)
    }
}
/** An iOS-style trailing swipe action: drag the row toward the start to reveal a destructive button behind it. */
@Composable fun SwipeToReveal(action: String, onAction: () -> Unit, enabled: Boolean = true, content: @Composable () -> Unit) {
    val width = with(LocalDensity.current) { 88.dp.toPx() }
    val direction = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f
    var offset by remember { mutableFloatStateOf(0f) }
    val scope = rememberCoroutineScope()
    Box(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
        // Drawn only while open; a closed row's antialiased corners otherwise showed a red edge.
        if (offset != 0f) Box(Modifier.align(Alignment.CenterEnd).fillMaxHeight().width(88.dp).background(MaterialTheme.colorScheme.error)
            .clickable(enabled = enabled, role = Role.Button) { scope.launch { animate(offset, 0f) { value, _ -> offset = value } }; onAction() },
            contentAlignment = Alignment.Center) { Text(action, color = MaterialTheme.colorScheme.onError, style = MaterialTheme.typography.labelLarge) }
        Box(Modifier.offset { IntOffset(offset.roundToInt(), 0) }.background(MaterialTheme.colorScheme.surfaceContainerLow)
            .draggable(rememberDraggableState { delta -> offset = (offset + delta * direction).coerceIn(-width, 0f) }, Orientation.Horizontal, enabled = enabled,
                onDragStopped = { velocity -> animate(offset, if (offset < -width / 2 || velocity * direction < -1000f) -width else 0f) { value, _ -> offset = value } })) { content() }
    }
}
/** Explanatory or error text inside a group. */
@Composable fun Note(text: String, error: Boolean = false) {
    Text(text, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), style = MaterialTheme.typography.bodySmall,
        color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
}
@Composable fun EmptyState(title: String, detail: String, icon: ImageVector = Icons.Outlined.FolderOpen, onClick: (() -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier).padding(horizontal = 32.dp, vertical = 64.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(icon, null, Modifier.size(52.dp).padding(bottom = 4.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(title, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
        Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
    }
}
@Composable fun EditDialog(title: String, initial: String, hint: String = "", save: (String) -> Unit,
    dismiss: () -> Unit, supportingText: String? = null) {
    var value by remember { mutableStateOf(initial) }
    AlertDialog(onDismissRequest = dismiss, title = { Text(L(title)) }, text = {
        OutlinedTextField(value, { value = it }, label = { Text(L(hint.ifEmpty { title })) }, singleLine = true,
            supportingText = supportingText?.let { message -> { Text(message) } })
    }, confirmButton = { TextButton(onClick = { save(value); dismiss() }, enabled = value.isNotBlank()) { Text(L("Save")) } }, dismissButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
}
@Composable fun Confirm(title: String, message: String, action: String, confirm: () -> Unit, dismiss: () -> Unit) {
    AlertDialog(onDismissRequest = dismiss, title = { Text(L(title)) }, text = { Text(message) },
        confirmButton = { TextButton(onClick = { confirm(); dismiss() }, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text(L(action)) } },
        dismissButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
}
fun sizeLabel(size: Long): String = when { size >= 1_000_000_000 -> "%.1f GB".format(size / 1e9); size >= 1_000_000 -> "%.1f MB".format(size / 1e6); size >= 1000 -> "%.1f KB".format(size / 1e3); else -> L("{0} bytes", size) }

@Composable private fun PairingScreen(model: AppModel) {
    var name by rememberSaveable { mutableStateOf(model.pairingName) }
    var label by rememberSaveable { mutableStateOf(defaultPairingDeviceName()) }
    var instructions by rememberSaveable { mutableStateOf(false) }
    var scanning by remember { mutableStateOf(false) }
    val canPair = !model.busy && name.isNotBlank()
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) model.work {
        val text = withContext(Dispatchers.IO) { model.context.contentResolver.openInputStream(uri)?.use { it.readBounded(65537).toString(Charsets.UTF_8) } ?: error(L("The invitation could not be read")) }
        model.pair(text, name, label)
    } }
    if (instructions) SetupInstructionsScreen { instructions = false }
    if (scanning) androidx.compose.ui.window.Dialog(
        onDismissRequest = { scanning = false },
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(Modifier.fillMaxSize()) {
            Column {
                Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(L("Scan QR code"), modifier = Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    TextButton(onClick = { scanning = false }) { Text(L("Cancel")) }
                }
                Box(Modifier.weight(1f)) {
                    Scanner { text ->
                        if (scanning && !model.busy) {
                            scanning = false
                            model.pair(text, name, label)
                        }
                    }
                }
            }
        }
    }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 24.dp, end = 24.dp, bottom = 32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Icon(Icons.Outlined.Shield, null, Modifier.size(48.dp), tint = MaterialTheme.colorScheme.primary)
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(L("Connect to LifeDrive"), style = MaterialTheme.typography.headlineSmall)
            Text(L("Your private Cloud Drive."), style = MaterialTheme.typography.bodyMedium.copy(fontStyle = androidx.compose.ui.text.font.FontStyle.Italic),
                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        }
        Text(L("Setup Instructions"), modifier = Modifier.clickable(role = Role.Button) { instructions = true }.padding(4.dp),
            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary,
            textDecoration = androidx.compose.ui.text.style.TextDecoration.Underline)
        OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth(), enabled = !model.busy,
            label = { Text(L("Your name")) }, singleLine = true, isError = name.isBlank(),
            supportingText = { if (name.isBlank()) Text(L("Enter your name before pairing.")) })
        OutlinedTextField(label, { label = it }, Modifier.fillMaxWidth(), enabled = !model.busy, label = { Text(L("This device’s name")) }, singleLine = true)
        Button(onClick = { scanning = true }, enabled = canPair, modifier = Modifier.fillMaxWidth()) {
            Icon(Icons.Outlined.QrCodeScanner, null, Modifier.size(ButtonDefaults.IconSize)); Spacer(Modifier.width(ButtonDefaults.IconSpacing)); Text(L("Scan QR code"))
        }
        Button(onClick = { importer.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) }, enabled = canPair, modifier = Modifier.fillMaxWidth()) {
            Icon(Icons.Outlined.NoteAdd, null, Modifier.size(ButtonDefaults.IconSize)); Spacer(Modifier.width(ButtonDefaults.IconSpacing)); Text(L("Choose identity file"))
        }
        OutlinedButton(onClick = {
            val text = model.context.getSystemService(ClipboardManager::class.java).primaryClip?.getItemAt(0)?.coerceToText(model.context)?.toString()
            if (text.isNullOrBlank()) model.message = L("Copy a LifeDrive invitation first.") else model.pair(text, name, label)
        }, enabled = canPair, modifier = Modifier.fillMaxWidth()) {
            Icon(Icons.Outlined.ContentPaste, null, Modifier.size(ButtonDefaults.IconSize)); Spacer(Modifier.width(ButtonDefaults.IconSpacing)); Text(L("Paste invitation"))
        }
        if (model.busy) Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
            if (model.verificationCode.isEmpty()) Text(L("Connecting…"), style = MaterialTheme.typography.bodyMedium)
            else {
                Text(L("Match code"), style = MaterialTheme.typography.titleSmall)
                Text(model.verificationCode, style = MaterialTheme.typography.headlineSmall.copy(fontFamily = FontFamily.Monospace))
                SettingsHelp(L("Waiting for approval"), L("Ask the person who invited you to confirm on their device. They will see this match code. This screen continues on its own."))
            }
            TextButton(onClick = model::cancel) { Text(L("Cancel")) }
        }
    }
}

@Composable private fun SetupInstructionsScreen(dismiss: () -> Unit) {
    androidx.compose.ui.window.Dialog(
        onDismissRequest = dismiss,
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
    ) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Scaffold(topBar = {
                CenterAlignedTopAppBar(
                    title = { Text(L("Setup Instructions"), style = MaterialTheme.typography.titleMedium) },
                    navigationIcon = { IconButton(onClick = dismiss) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, L("Back")) } }
                )
            }) { padding ->
                LazyColumn(
                    Modifier.fillMaxSize().padding(padding),
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 12.dp, bottom = 32.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    item { Text(L("Get started in three steps"), style = MaterialTheme.typography.titleLarge) }
                    item {
                        SetupStep(
                            1,
                            L("Install LifeDrive on a computer"),
                            L("Linux or Mac: install Node.js 18 or later and run the command below."),
                            linkIntro = L("Windows or Mac: Download setup package from"),
                            linkText = "https://lepan.org/download",
                            linkUrl = "https://lepan.org/download/",
                            command = "npx --yes @inoku/lepan"
                        )
                    }
                    item {
                        SetupStep(
                            2,
                            L("Connect this device"),
                            L("Scan the QR code shown after installation or open its saved PNG on your computer. You can also paste the private invitation or import the identity file.")
                        )
                    }
                    item {
                        SetupStep(
                            3,
                            L("Add devices and people"),
                            L("After this device connects, open Settings → My devices. Add another device for the same person, or invite another person to create a separate private drive.")
                        )
                    }
                    item {
                        HorizontalDivider(Modifier.padding(vertical = 8.dp), color = MaterialTheme.colorScheme.outlineVariant)
                        Text(L("How LifeDrive works"), style = MaterialTheme.typography.titleLarge)
                    }
                    item {
                        SetupDetail(
                            Icons.Outlined.FolderOpen,
                            L("Where your files live"),
                            L("Files are stored on the hard drive of the computer running LifeDrive. They are not copied to a third-party cloud.")
                        )
                    }
                    item {
                        SetupDetail(
                            Icons.Outlined.Wifi,
                            L("Home and remote access"),
                            L("On the same Wi-Fi or local network, devices connect directly. For access away from home, forward the Leither port (4800 by default) on your router and allow it through the computer’s firewall. Windows and Mac setup configure the firewall automatically.")
                        )
                    }
                    item {
                        SetupDetail(
                            Icons.Outlined.Shield,
                            L("Keep the computer on"),
                            L("The computer running LifeDrive must stay powered on and connected to the network. Keep invitations and identity files private; anyone who has one may be able to access that personal drive.")
                        )
                    }
                }
            }
        }
    }
}

@Composable private fun SetupStep(
    number: Int,
    title: String,
    detail: String,
    linkIntro: String? = null,
    linkText: String? = null,
    linkUrl: String? = null,
    command: String? = null
) {
    val uriHandler = androidx.compose.ui.platform.LocalUriHandler.current
    val context = androidx.compose.ui.platform.LocalContext.current
    var copied by remember { mutableStateOf(false) }
    Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Top) {
            Surface(Modifier.size(32.dp), shape = CircleShape, color = MaterialTheme.colorScheme.primary) {
                Box(contentAlignment = Alignment.Center) {
                    Text(number.toString(), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onPrimary)
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, style = MaterialTheme.typography.titleMedium)
                if (linkIntro != null) Text(linkIntro, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (linkText != null && linkUrl != null) {
                    Text(
                        linkText,
                        modifier = Modifier.clickable(role = Role.Button) { uriHandler.openUri(linkUrl) }.padding(vertical = 2.dp),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.primary,
                        textDecoration = androidx.compose.ui.text.style.TextDecoration.Underline
                    )
                }
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (command != null) Surface(
                    Modifier.fillMaxWidth().clickable(role = Role.Button) {
                        context.getSystemService(ClipboardManager::class.java)
                            .setPrimaryClip(android.content.ClipData.newPlainText("LePan setup command", command))
                        copied = true
                    },
                    shape = MaterialTheme.shapes.small,
                    color = MaterialTheme.colorScheme.surfaceContainerHighest
                ) {
                    Row(
                        Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(command, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace))
                        Icon(if (copied) Icons.Outlined.Check else Icons.Outlined.ContentCopy, if (copied) L("Copied") else L("Copy"), Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }
    }
}

@Composable private fun SetupDetail(icon: ImageVector, title: String, detail: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.Top) {
        Icon(icon, null, Modifier.size(24.dp), tint = MaterialTheme.colorScheme.primary)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** Select all for a selection: an outline, filled and tinted only while everything is selected (tapping it then deselects), as on iOS. */
@Composable private fun SelectAllButton(visible: List<DriveObject>, chosen: Set<String>, choose: (Set<String>) -> Unit) {
    val all = visible.isNotEmpty() && visible.all { it.id in chosen }
    IconButton(onClick = { choose(if (all) emptySet() else visible.map { it.id }.toSet()) }) {
        if (all) Icon(Icons.Filled.SelectAll, L("Deselect all"), tint = MaterialTheme.colorScheme.primary) else Icon(Icons.Outlined.SelectAll, L("Select all"))
    }
}

@Composable fun FilesScreen(model: AppModel, initialPath: String = "/", area: String = "files", initialTrash: Boolean = false, back: (() -> Unit)? = null) {
    LaunchedEffect(model.identity?.scope, area, initialTrash) {
        if (area == "backups") model.refreshBackups(automatically = !initialTrash)
    }
    var path by rememberSaveable(initialPath, area) { mutableStateOf(initialPath) }
    val gridState = rememberLazyGridState()
    val listState = rememberLazyListState()
    var deleted by rememberSaveable(initialTrash) { mutableStateOf(initialTrash) }
    // Trash keeps its own layout, so changing it leaves Files as it was.
    val showGrid = if (deleted) model.trashGrid else model.grid
    var menu by remember { mutableStateOf(false) }; var sortMenu by remember { mutableStateOf(false) }
    var searchDialog by remember { mutableStateOf(false) }; var query by rememberSaveable { mutableStateOf("") }
    var contentMatches by remember { mutableStateOf<Set<String>>(emptySet()) }; var searching by remember { mutableStateOf(false) }; var skipped by remember { mutableIntStateOf(0) }
    var snapshotContents by remember { mutableStateOf(false) }
    var folderDialog by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf<DriveObject?>(null) }
    var selecting by remember { mutableStateOf(false) }; val chosenState = remember { mutableStateOf<Set<String>>(emptySet()) }; var chosen by chosenState
    var batchAction by remember { mutableStateOf("") }
    // Items awaiting permanent deletion, and whether that is the whole trash (Empty Trash).
    var purging by remember { mutableStateOf<Pair<List<DriveObject>, Boolean>?>(null) }
    var legacyScan by remember { mutableStateOf(false) }
    var legacyCode by remember { mutableStateOf<String?>(null) }
    var action by remember { mutableStateOf("") }; var selected by remember { mutableStateOf<DriveObject?>(null) }
    // Linked network drives open from the Files home, listed before its folders and files.
    var openDriveID by rememberSaveable { mutableStateOf<String?>(null) }
    val connectionActions = remember(model) { NetworkConnectionActions(model) }
    val household = model.identity?.transport?.let { it != "legacy" } == true
    LaunchedEffect(model.identity?.scope, model.contentGeneration, area, initialTrash) {
        if (area == "files" && !initialTrash && back == null) model.loadNetworkDrives()
    }
    val uploadNotifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    fun uploadSelected(uris: List<Uri>) {
        if (uris.isEmpty()) return
        model.upload(uris, path)
        if (android.os.Build.VERSION.SDK_INT >= 33 && androidx.core.content.ContextCompat.checkSelfPermission(model.context, android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            uploadNotifications.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    val uploader = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments(), ::uploadSelected)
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
    val fileSort = model.fileSort(path, area, deleted)
    val homeDrives = if (area == "files" && back == null && path == "/" && !deleted && query.isEmpty() && household) model.networkDrives else emptyList()
    val visible = all.filter { item ->
        if (query.isNotBlank()) !item.folder && (path == "/" || item.path.startsWith("$path/")) && (item.name.contains(query, true) || item.id in contentMatches)
        else deleted || item.parent == path
    }.sortedWith(Comparator { a, b -> model.compareFiles(a, b, fileSort) })
    val viewerTarget = model.mediaPreview?.let { it.items.getOrNull(it.page)?.id } ?: model.mediaReturnTarget
    LaunchedEffect(viewerTarget, visible.map { it.id }, showGrid, model.mediaPreview == null) {
        val target = viewerTarget ?: return@LaunchedEffect
        // Network drives occupy the first slots of the list.
        val index = visible.indexOfFirst { it.id == target }.let { if (it >= 0) it + homeDrives.size else it }
        if (index >= 0) {
            val alreadyVisible = if (showGrid) gridState.layoutInfo.visibleItemsInfo.any { it.index == index }
            else listState.layoutInfo.visibleItemsInfo.any { it.index == index }
            if (!alreadyVisible) {
                if (showGrid) gridState.animateScrollToItem(index)
                else listState.animateScrollToItem(index)
            }
        }
        if (model.mediaPreview == null) model.consumeMediaReturnTarget(target)
    }
    fun endSelection() { selecting = false; chosen = emptySet() }
    // Back leaves selection first. Leaving the trash or a folder while still selecting
    // carried the selection to the next screen, where Empty Trash stayed disabled.
    fun goBack() { if (selecting) endSelection() else if (query.isNotEmpty()) query = "" else if (deleted && !initialTrash) deleted = false else if (path != initialPath) path = parentOf(path) else back?.invoke() }
    BackHandler(selecting || query.isNotEmpty() || path != initialPath || (deleted && !initialTrash)) { goBack() }
    // A removed or renamed connection is looked up again, so a deleted drive closes its screen.
    model.networkDrives.firstOrNull { it.id == openDriveID }?.let { drive ->
        NetworkDriveScreen(model, drive) { openDriveID = null }
        return
    }
    // Browsing sits on the plain background, as the iOS file list does; grouped
    // screens keep the tinted one.
    val page = MaterialTheme.colorScheme.surfaceContainerLowest
    androidx.compose.material3.pulltorefresh.PullToRefreshBox(
        isRefreshing = if (area == "backups") model.refreshingBackups else model.refreshing,
        onRefresh = { if (area == "backups") model.refreshBackups() else { model.refresh(); model.loadNetworkDrives() } },
        modifier = Modifier.fillMaxSize().background(page)) {
    Column(Modifier.fillMaxSize()) {
        // Selecting in the trash swaps the bar's contents in place, under the Select the
        // user just tapped: Select all where Back was, then the selection's actions and
        // Done, as on iOS. Folders keep their bottom bar, which has more actions to fit.
        if (deleted && selecting) PageBar(if (chosen.isEmpty()) L("Select items") else L("{0} selected", chosen.size), container = page,
            leading = { SelectAllButton(visible, chosen) { chosen = it } }) {
            val ready = chosen.isNotEmpty() && !model.busy
            IconButton(onClick = { model.mutateMany("Restore", visible.filter { it.id in chosen }, ""); endSelection() }, enabled = ready) { Icon(Icons.Outlined.Restore, L("Restore")) }
            IconButton(onClick = { purging = visible.filter { it.id in chosen } to false }, enabled = ready,
                colors = IconButtonDefaults.iconButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Icon(Icons.Outlined.DeleteForever, L("Delete permanently")) }
            TextButton(onClick = ::endSelection) { Text(L("Done")) }
        } else PageBar(if (deleted) { if (area == "backups") L("Backup Trash") else L("Files Trash") } else if (path == "/") L("Files") else path.substringAfterLast('/'),
            if (back != null || path != initialPath || deleted || query.isNotEmpty()) ::goBack else null, page,
            leading = if (area == "files" && path == "/" && !deleted && query.isEmpty() && back == null) ({ ProfileAvatar(model) }) else null) {
            // Only content search shows a spinner here. The quiet revalidation
            // refresh that runs when the app comes forward works silently;
            // pull-to-refresh already has its own indicator.
            if (searching) CircularProgressIndicator(Modifier.padding(12.dp).size(20.dp), strokeWidth = 2.dp)
            // As on iOS, the trash's own action sits in the bar beside its menu.
            if (deleted) TextButton(onClick = { purging = visible to true }, enabled = visible.isNotEmpty() && !model.busy,
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text(L("Empty Trash")) }
            if (!deleted && area == "files") {
                IconButton(onClick = { uploader.launch(arrayOf("*/*")) }, enabled = model.identity != null && !model.busy) { Icon(Icons.Outlined.Add, L("Add files")) }
            }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, L("File options")) }
                // Tapping the row that already orders the list flips its direction.
                DropdownMenu(sortMenu, { sortMenu = false }) {
                    listOf("Date" to Icons.Outlined.Schedule, "Original date" to Icons.Outlined.Event, "Name" to Icons.Outlined.SortByAlpha, "Size" to Icons.Outlined.Straighten, "Type" to Icons.Outlined.Category).forEach { (sort, icon) ->
                        DropdownMenuItem(text = { Text(L(if (sort == "Date") "Modified date" else if (sort == "Original date") "Date" else sort)) }, leadingIcon = { Icon(icon, null) },
                            trailingIcon = { if (fileSort.field == sort) Icon(if (fileSort.ascending) Icons.Outlined.ArrowUpward else Icons.Outlined.ArrowDownward, if (fileSort.ascending) L("Ascending") else L("Descending")) },
                            onClick = {
                                // A deliberate reorder keeps the viewport's index and offset,
                                // overriding key-based anchoring for this remeasure only.
                                // Normal listing refreshes still follow stable file keys.
                                if (showGrid) gridState.requestScrollToItem(gridState.firstVisibleItemIndex, gridState.firstVisibleItemScrollOffset)
                                else listState.requestScrollToItem(listState.firstVisibleItemIndex, listState.firstVisibleItemScrollOffset)
                                model.chooseFileSort(path, area, deleted, sort)
                                sortMenu = false
                            })
                    }
                }
                DropdownMenu(menu, { menu = false }) {
                    if (!deleted) {
                        DropdownMenuItem(text = { Text(L("Search")) }, onClick = { menu = false; searchDialog = true }, leadingIcon = { Icon(Icons.Outlined.Search, null) })
                        HorizontalDivider()
                    }
                    // The same sectioning as iOS: Sort opens its own menu (iOS caps a menu's
                    // height, so the five rows inline pushed the folder actions out of view
                    // there), then view and selection together, then the folder actions.
                    DropdownMenuItem(text = { Text(L("Sort")) }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Sort, null) },
                        trailingIcon = { Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null) }, onClick = { menu = false; sortMenu = true })
                    HorizontalDivider()
                    DropdownMenuItem(text = { Text(if (showGrid) L("List view") else L("Grid view")) },
                        leadingIcon = { Icon(if (showGrid) Icons.AutoMirrored.Outlined.List else Icons.Outlined.GridView, null) },
                        onClick = { if (deleted) model.trashGrid = !model.trashGrid else model.grid = !model.grid; model.setDisplay(); menu = false })
                    DropdownMenuItem(text = { Text(L("Select")) }, leadingIcon = { Icon(Icons.Outlined.CheckBox, null) }, enabled = visible.isNotEmpty(), onClick = { selecting = true; menu = false })
                    if (!deleted && area == "files") {
                        HorizontalDivider()
                        DropdownMenuItem(text = { Text(L("New folder")) }, leadingIcon = { Icon(Icons.Outlined.CreateNewFolder, null) }, enabled = model.identity != null && !model.busy, onClick = { menu = false; folderDialog = true })
                        if (household && back == null) DropdownMenuItem(text = { Text(L("Add Shared Drive")) }, leadingIcon = { Icon(Icons.Outlined.AddLink, null) },
                            enabled = model.identity?.manager == true && !model.busy, onClick = { menu = false; model.openNetworkConnector() })
                        DropdownMenuItem(text = { Text(L("Trash")) }, leadingIcon = { Icon(Icons.Outlined.DeleteOutline, null) }, onClick = { menu = false; endSelection(); deleted = true; query = "" })
                        if (model.identity?.transport == "legacy") DropdownMenuItem(text = { Text(L("Sign a browser in")) }, leadingIcon = { Icon(Icons.Outlined.QrCodeScanner, null) }, onClick = { menu = false; legacyScan = true })
                    }
                }
            }
        }
        if (query.isNotEmpty()) Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(L("Results for “{0}”", query), maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                    Text(L("{0} matching file{1} · This folder and subfolders", visible.size, if (visible.size == 1) "" else "s"), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (skipped > 0) Text(L("{0} files could not be searched by contents.", skipped), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                TextButton(onClick = { query = "" }) { Text(L("Clear")) }
            }
        }
        if (model.identity == null) Box(Modifier.weight(1f)) { EmptyState(L("Not connected"), L("Tap here to connect to your node and see your files."), Icons.Outlined.CloudOff, onClick = { model.pairing = true }) }
        else if (visible.isEmpty() && homeDrives.isEmpty()) Box(Modifier.weight(1f)) {
            EmptyState(if (query.isNotEmpty()) L("No results") else if (deleted) L("Trash is empty") else L("No files"), if (query.isNotEmpty()) L("Try another keyword.") else if (deleted) L("Deleted items will appear here.") else L("Files saved on your node appear here."),
                if (query.isNotEmpty()) Icons.Outlined.Search else if (deleted) Icons.Outlined.DeleteOutline else Icons.Outlined.Inbox)
        }
        else {
            val toggle: (DriveObject) -> Unit = { chosen = if (it.id in chosen) chosen - it.id else chosen + it.id }
            // While selecting, a file still opens; its checkbox, here or in the viewer, selects it.
            // A folder is ticked, since opening it would leave the selection behind.
            val open: (DriveObject) -> Unit = {
                if (!it.folder) model.openPreview(it, visible.filter(Covers::kind), chosenState.takeIf { selecting })
                else if (selecting) toggle(it)
                else if (!deleted) { path = it.path; query = "" }
            }
            val choose: (DriveObject, String) -> Unit = { item, choice -> selected = item; action = choice }
            // Covers fill their column. A fixed 104 dp cover (the iOS size) left two
            // columns with wide gutters on 360 dp phones, where three did not fit.
            if (showGrid) {
                val state = gridState
                NeighborCovers(model, visible) { state.layoutInfo.visibleItemsInfo.map { it.index - homeDrives.size }.filter { it >= 0 } }
                FileBrowserGrid(state, Modifier.weight(1f)) {
                items(homeDrives, key = { "network-drive-${it.id}" }) { drive ->
                    NetworkDriveTile(drive, true, model.identity?.manager == true, !selecting && !connectionActions.working, { openDriveID = drive.id },
                        { connectionActions.rename(drive) }, { connectionActions.remove(drive) })
                }
                items(visible, key = { it.id }) { item -> Box { FileTile(model, item, true, deleted, { open(item) }) { choose(item, it) }; if (selecting) Checkbox(item.id in chosen, { toggle(item) }, Modifier.align(Alignment.TopEnd)) } }
                }
            } else {
                val state = listState
                NeighborCovers(model, visible) { state.layoutInfo.visibleItemsInfo.map { it.index - homeDrives.size }.filter { it >= 0 } }
                LazyColumn(Modifier.weight(1f), state, contentPadding = PaddingValues(horizontal = 16.dp)) {
                items(homeDrives, key = { "network-drive-${it.id}" }) { drive ->
                    NetworkDriveTile(drive, false, model.identity?.manager == true, !selecting && !connectionActions.working, { openDriveID = drive.id },
                        { connectionActions.rename(drive) }, { connectionActions.remove(drive) })
                    HorizontalDivider(Modifier.padding(start = 50.dp), 0.5.dp, MaterialTheme.colorScheme.outlineVariant)
                }
                items(visible, key = { it.id }) { item ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (selecting) Checkbox(item.id in chosen, { toggle(item) })
                        Box(Modifier.weight(1f)) { FileTile(model, item, false, deleted, { open(item) }) { choose(item, it) } }
                    }
                    HorizontalDivider(Modifier.padding(start = if (selecting) 98.dp else 50.dp), 0.5.dp, MaterialTheme.colorScheme.outlineVariant)
                }
                }
            }
        }
        // A folder's selection actions sit in their own bar above the tabs, as on iOS.
        if (selecting && !deleted) Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (chosen.isEmpty()) L("Select items") else L("{0} selected", chosen.size), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                SelectAllButton(visible, chosen) { chosen = it }
                val ready = chosen.isNotEmpty() && !model.busy
                val danger = IconButtonDefaults.iconButtonColors(contentColor = MaterialTheme.colorScheme.error)
                // A link covers one file or folder, so Share needs exactly one.
                IconButton(onClick = { visible.firstOrNull { it.id in chosen }?.let { selected = it; action = "Share" }; endSelection() }, enabled = chosen.size == 1 && !model.busy) { Icon(Icons.Outlined.Share, L("Share")) }
                IconButton(onClick = { batchAction = "Move" }, enabled = ready) { Icon(Icons.AutoMirrored.Outlined.DriveFileMove, L("Move")) }
                val copy = if (area == "backups") "Copy to Files" else "Copy"
                IconButton(onClick = { batchAction = copy }, enabled = ready) { Icon(Icons.Outlined.ContentCopy, L("Copy to")) }
                IconButton(onClick = { batchAction = "Delete" }, enabled = ready, colors = danger) { Icon(Icons.Outlined.DeleteOutline, L("Delete")) }
                TextButton(onClick = ::endSelection) { Text(L("Done")) }
            }
        }
    }
    }
    if (searchDialog) {
        var text by remember { mutableStateOf(query) }
        AlertDialog(onDismissRequest = { searchDialog = false }, text = { Column {
            OutlinedTextField(text, { text = it }, placeholder = { Text(L("Keywords")) }, singleLine = true)
            if (area == "files" && !deleted) Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(model.searchContents, { model.searchContents = it; model.setDisplay() }); Text(L("Search file contents"))
            }
        } }, confirmButton = { TextButton(onClick = { snapshotContents = model.searchContents; query = text.trim(); searchDialog = false }) { Text(L("Search")) } }, dismissButton = { TextButton(onClick = { searchDialog = false }) { Text(L("Cancel")) } })
    }
    if (folderDialog) EditDialog(L("New folder"), "", "Name", { model.mutate("folder_create", area, mapOf("parent_path" to path, "name" to it)) }, { folderDialog = false })
    selected?.let { item ->
        key(item.id) { FileActionDialogs(model, item, action) { action = "" } }
    }
    sharing?.let { ShareComposer(model, it) { sharing = null } }
    NetworkConnectionDialogs(connectionActions)
    model.networkConnector?.let { NetworkConnectionSheet(model, it) }
    // Emptying the trash and deleting a selection share one confirmation, worded as on iOS.
    purging?.let { (items, everything) ->
        val trashName = if (area == "backups") L("Backup Trash") else L("Files Trash")
        Confirm(if (everything) L("Empty {0}?", trashName) else L("Delete permanently"),
            L("These items and everything inside their folders will be deleted from {0}. You cannot restore them from Trash afterwards.", trashName),
            L("Delete {0} item{1}", items.size, if (items.size == 1) "" else "s"),
            { model.mutateMany("Delete permanently", items, ""); endSelection() }, { purging = null })
    }
    if (batchAction.isNotEmpty()) BatchDialog(model, all.filter { it.id in chosen }, batchAction) { batchAction = ""; endSelection() }
    if (legacyScan) androidx.compose.ui.window.Dialog(onDismissRequest = { legacyScan = false }, properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) { Column { PageBar(L("Sign a browser in"), { legacyScan = false }); Scanner { legacyCode = it; legacyScan = false } } }
    }
    legacyCode?.let { code -> AlertDialog(onDismissRequest = { legacyCode = null }, title = { Text(L("Sign this browser in?")) }, text = { Text(L("Only approve a browser whose code you are scanning yourself. This session lasts 15 minutes.")) },
        confirmButton = { TextButton(onClick = { legacyCode = null; model.exclusive {
            val envelope = LegacySession.qrEnvelope(code, model.identity!!)
            withContext(Dispatchers.IO) { model.client().call("qr_login_deposit", mapOf("token" to envelope.first, "sealed" to envelope.second)) }
            model.toast = L("Sent to that browser — it should sign in right away.")
        } }) { Text(L("Sign in")) } }, dismissButton = { TextButton(onClick = { legacyCode = null }) { Text(L("Cancel")) } }) }
}

@Composable internal fun FileTile(model: AppModel, item: DriveObject, grid: Boolean, deleted: Boolean, open: () -> Unit, action: (String) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val icon = when { item.folder -> Icons.Outlined.Folder; item.mime.startsWith("image/") -> Icons.Outlined.Image; item.mime.startsWith("video/") -> Icons.Outlined.PlayCircle; item.mime.startsWith("audio/") -> Icons.Outlined.MusicNote; else -> Icons.Outlined.Description }
    Box {
        // Opening cached folders and previews does not mutate the drive. Keep
        // browsing available while another item is being saved or deleted.
        // Network entries can be shared without changing the read-only source.
        val actionable = true
        val modifier = Modifier.fillMaxWidth().combinedClickable(onClick = open, onLongClickLabel = L("Actions for {0}", item.name), onLongClick = { if (!model.busy && actionable) menu = true })
        val secondary = MaterialTheme.colorScheme.onSurfaceVariant
        if (grid) Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            FileCover(model, item, icon, Modifier.fillMaxWidth().aspectRatio(1f).clip(MaterialTheme.shapes.medium), textPreview = true)
            Text(item.name, Modifier.fillMaxWidth(), minLines = 2, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center, style = MaterialTheme.typography.labelMedium)
            if (deleted) Text(item.originalPath, Modifier.fillMaxWidth(), minLines = 2, maxLines = 2,
                overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center, style = MaterialTheme.typography.labelSmall, color = secondary)
        } else Row(modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            FileCover(model, item, icon, Modifier.size(38.dp).clip(MaterialTheme.shapes.extraSmall))
            Column(Modifier.weight(1f).padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(item.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
                val date = (item.modified ?: item.created)?.let {
                    DateUtils.formatDateTime(model.context, it, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_YEAR or DateUtils.FORMAT_ABBREV_MONTH)
                }
                val detail = listOfNotNull(if (item.folder) null else sizeLabel(item.size), date).joinToString(" · ")
                if (detail.isNotEmpty()) Text(detail, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium, color = secondary)
                if (deleted) Text(item.originalPath, maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
                    style = MaterialTheme.typography.labelMedium, color = secondary)
            }
        }
        FileItemContextMenu(model, item, menu, { menu = false }, action)
    }
}

/** One action list for file tiles and the item shown full screen. */
@Composable fun FileItemContextMenu(model: AppModel, item: DriveObject, expanded: Boolean, dismiss: () -> Unit, action: (String) -> Unit) {
    val deleted = item.trash != null
    DropdownMenu(expanded, dismiss) {
        val choices = if (item.network) buildList {
            add("Share" to Icons.Outlined.Share)
            add("Copy to Files" to Icons.Outlined.ContentCopy)
            if (!item.folder) {
                add("Download" to Icons.Outlined.FileDownload)
            }
            add("Details" to Icons.Outlined.Info)
        }
        else if (deleted) listOf("Restore" to Icons.Outlined.Restore, "Delete permanently" to Icons.Outlined.DeleteForever) else buildList {
            add("Share" to Icons.Outlined.Share)
            if (item.folder && item.area == "files") add("Request files" to Icons.Outlined.FileUpload)
            if (!item.folder) {
                add("Download" to Icons.Outlined.FileDownload)
            }
            add("Rename" to Icons.Outlined.Edit)
            add("Move" to Icons.Outlined.Folder)
            // One copy command per item: a backup copies into Files, anything else within its area.
            add((if (item.area == "backups") "Copy to Files" else "Copy") to Icons.Outlined.ContentCopy)
            // The node saves an MP4 beside the original, for browsers and other players.
            if (model.canConvertVideo(item)) add("Convert to MP4" to Icons.Outlined.SmartDisplay)
            add("Details" to Icons.Outlined.Info)
            add("Delete" to Icons.Outlined.DeleteOutline)
        }
        choices.forEach { (choice, icon) ->
            val destructive = choice.startsWith("Delete")
            DropdownMenuItem(text = { Text(L(when (choice) { "Delete" -> "Move to Trash"; "Copy", "Copy to Files" -> "Copy to"; else -> choice })) }, leadingIcon = { Icon(icon, null) },
                colors = if (destructive) MenuDefaults.itemColors(textColor = MaterialTheme.colorScheme.error, leadingIconColor = MaterialTheme.colorScheme.error) else MenuDefaults.itemColors(),
                enabled = !model.busy, onClick = { dismiss(); action(choice) })
        }
    }
}

/** Reuse the Files dialogs, confirmations and download handling from any viewer. */
@Composable internal fun FileActionDialogs(model: AppModel, item: DriveObject, action: String,
                                          onDeleteStarted: () -> Unit = {}, onDeleteFailed: () -> Unit = {}, dismiss: () -> Unit) {
    val deleted = item.trash != null
    var sharing by remember { mutableStateOf<DriveObject?>(null) }
    when (action) {
        "Rename" -> EditDialog(L("Rename"), item.name, save = { model.mutate("object_move", item.area, mapOf("source_path" to item.path, "destination_parent" to item.parent, "name" to it), item) }, dismiss = { dismiss() })
        "Move", "Copy", "Copy to Files" -> DestinationDialog(model, item, action, { dismiss() })
        "Details" -> FileDetailsDialog(model, item, dismiss)
        "Convert to MP4" -> LaunchedEffect(item.id) { dismiss(); model.convertToMp4(item) }
        "Restore" -> LaunchedEffect(item.id) {
            dismiss()
            model.mutate("trash_restore", item.area, mapOf("trash_path" to item.readPath, "destination_parent" to parentOf(item.originalPath), "name" to item.name), item)
        }
        "Delete", "Delete permanently" -> Confirm(action, if (deleted) L("Permanently delete {0}? This cannot be undone.", item.name) else L("Move {0} to Trash?", item.name), action, {
            model.mutate(if (deleted) "object_purge" else "object_trash", item.area, mapOf((if (deleted) "trash_path" else "path") to item.readPath), item, onOptimistic = onDeleteStarted, onRollback = onDeleteFailed)
        }, { dismiss() })
        "Download" -> LaunchedEffect(item.id) {
            dismiss()
            val held = model.identity
            if (held == null) model.message = L("Connect to your node first.")
            else model.work {
                if (NetworkDownloads.enqueue(model.context, held, item) && model.identity?.scope == held.scope) {
                    model.showTransferStarted(L("Downloading in the background. View progress in Share & receive."))
                }
            }
        }
        "Share" -> if (item.folder) LaunchedEffect(item.id) {
            // A folder has no bytes to hand over; only its link can be shared.
            dismiss(); sharing = item
        }
    }
    if (action == "Request files" && item.folder && item.area == "files") {
        ShareComposer(model, null, initialDestination = item.path, dismiss = dismiss)
    }
    if (action == "Share" && !item.folder) {
        ShareItemDialog(model, item, onLink = { sharing = item; dismiss() }, dismiss = dismiss)
    }
    sharing?.let { ShareComposer(model, it) { sharing = null } }
}

/** The same facts as the web client's details drawer. */
@Composable private fun FileDetailsDialog(model: AppModel, item: DriveObject, dismiss: () -> Unit) {
    val kind = when {
        item.folder -> "folder"; item.mime.startsWith("image/") -> "image"; item.mime.startsWith("video/") -> "video"
        item.mime.startsWith("audio/") -> "audio"; item.mime == "application/pdf" -> "pdf"; else -> "file"
    }
    // A network item's path starts at its drive, so the drive's name goes in front.
    val location = if (item.network) model.networkDrives.firstOrNull { it.id == item.driveID }?.name.orEmpty() + item.parent.takeIf { it != "/" }.orEmpty()
        else if (item.parent == "/") L("Files") else item.parent
    val rows = listOfNotNull(
        L("Kind") to L(kind),
        if (item.folder) null else L("Size") to sizeLabel(item.size),
        (item.modified ?: item.created)?.let {
            L("Modified") to java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT).format(java.util.Date(it))
        },
        L("Location") to location,
    )
    AlertDialog(onDismissRequest = dismiss, title = { Text(L("Details")) },
        text = { Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(item.name, style = MaterialTheme.typography.titleMedium)
            rows.forEach { (label, value) -> Column {
                Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(value, style = MaterialTheme.typography.bodyMedium)
            } }
        } },
        confirmButton = { TextButton(onClick = dismiss) { Text(L("Done")) } })
}

/** One Share entry covering both ways: a link through the composer, or the
 *  file itself through the system share sheet (nearby shares, apps, etc.). */
@Composable private fun ShareItemDialog(model: AppModel, item: DriveObject, onLink: () -> Unit, dismiss: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    var stage by remember { mutableStateOf("choose") }
    var received by remember(item.id) { mutableLongStateOf(0L) }
    var failed by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(stage, item.id) {
        if (stage != "prepare") return@LaunchedEffect
        failed = null; received = 0
        val held = model.identity
        if (held == null) { failed = L("Connect to your node first."); stage = "fail"; return@LaunchedEffect }
        try {
            val local = model.localCopy(item) { done, _ -> received = done }
            if (model.identity?.scope == held.scope) {
                uk.inoku.lifedrive.platform.shareAttachment(context, uk.inoku.lifedrive.platform.exportCopy(context, local), item.mime)
                dismiss()
            }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { failed = e.message ?: e.toString(); stage = "fail" }
    }
    when (stage) {
        "choose" -> AlertDialog(onDismissRequest = dismiss, title = { Text(L("Share")) }, text = {
            Column {
                Row(Modifier.fillMaxWidth().clickable { onLink() }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Icon(Icons.Outlined.Link, null); Text(L("Share a link"))
                }
                Row(Modifier.fillMaxWidth().clickable { stage = "prepare" }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Icon(Icons.Outlined.Share, null); Text(L("Send a copy"))
                }
            }
        }, confirmButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
        "prepare" -> AlertDialog(onDismissRequest = dismiss, title = { Text(L("Share")) }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(L("Preparing {0}…", item.name))
                LinearProgressIndicator(progress = { if (item.size == 0L) 0f else (received.toDouble() / item.size).toFloat() }, Modifier.fillMaxWidth())
                Text(android.text.format.Formatter.formatShortFileSize(context, received) + " / " + android.text.format.Formatter.formatShortFileSize(context, item.size),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }, confirmButton = {})
        else -> AlertDialog(onDismissRequest = dismiss, title = { Text(L("Share")) }, text = { Text(failed.orEmpty()) },
            confirmButton = { TextButton(onClick = { stage = "prepare" }) { Text(L("Retry")) } },
            dismissButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
    }
}

@Composable private fun BatchDialog(model: AppModel, items: List<DriveObject>, action: String, dismiss: () -> Unit) {
    var destination by remember { mutableStateOf("/") }
    val area = if (action == "Copy to Files") "files" else items.firstOrNull()?.area ?: "files"
    val deleting = action.startsWith("Delete")
    val folders = listOf("/") + model.listing(area).filter { it.folder && (action != "Move" || items.none { selected -> it.path == selected.path || it.path.startsWith(selected.path + "/") }) }.map { it.path }.sorted()
    AlertDialog(onDismissRequest = dismiss, title = { Text(L("{0} {1} items?", L(action), items.size)) }, text = {
        if (deleting) Text(L("These items will move to Trash."))
        else LazyColumn(Modifier.heightIn(max = 320.dp)) { items(folders) { path -> Row(Modifier.fillMaxWidth().clickable { destination = path }, verticalAlignment = Alignment.CenterVertically) { RadioButton(destination == path, { destination = path }); Text(if (path == "/") L("Files") else path) } } }
    }, confirmButton = { TextButton(onClick = { model.mutateMany(action, items, destination); dismiss() }) { Text(L(if (action == "Copy" || action == "Copy to Files") "Paste" else action)) } }, dismissButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
}

@Composable private fun DestinationDialog(model: AppModel, item: DriveObject, action: String, dismiss: () -> Unit) {
    val area = if (action == "Copy to Files") "files" else item.area
    var destination by remember { mutableStateOf("/") }
    var name by remember { mutableStateOf(item.name) }
    val folders = listOf("/") + model.listing(area).filter { it.folder && (action != "Move" || (it.path != item.path && !it.path.startsWith(item.path + "/"))) }.map { it.path }.sorted()
    AlertDialog(onDismissRequest = dismiss, title = { Text(L(action)) }, text = { Column {
        OutlinedTextField(name, { name = it }, label = { Text(L("Name")) }, singleLine = true)
        LazyColumn(Modifier.heightIn(max = 300.dp)) { items(folders) { folder -> Row(Modifier.fillMaxWidth().clickable { destination = folder }.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) { RadioButton(destination == folder, { destination = folder }); Text(if (folder == "/") L("Files") else folder) } } }
    } }, confirmButton = { TextButton(onClick = {
        if (action == "Copy" || action == "Copy to Files") model.copyToFiles(item, destination, name)
        else model.mutate("object_move", item.area, mapOf("source_path" to item.readPath, "destination_parent" to destination, "name" to name), item)
        dismiss()
    }, enabled = name.isNotBlank()) { Text(L(if (action == "Move") action else "Paste")) } }, dismissButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
}

/** A device waiting for approval, as a prominent floating button with its match code. */
@Composable private fun ApprovalButton(request: org.json.JSONObject, modifier: Modifier, onClick: () -> Unit) {
    Surface(onClick = onClick, modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), shape = CircleShape,
        color = MaterialTheme.colorScheme.primary, contentColor = MaterialTheme.colorScheme.onPrimary, shadowElevation = 8.dp) {
        Row(Modifier.padding(horizontal = 18.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.VerifiedUser, null, Modifier.size(28.dp))
            Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
                Text(L("Approve {0}", request.optString("label", L("new device"))), style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(L("Match code {0}", request.optString("verification_code")), style = MaterialTheme.typography.bodyMedium, fontFamily = FontFamily.Monospace)
            }
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null)
        }
    }
}

@Composable fun HelpGroup(title: String, message: String, content: @Composable () -> Unit) {
    var showing by remember { mutableStateOf(false) }
    Group(title, help = { showing = true }, content = content)
    if (showing) AlertDialog(onDismissRequest = { showing = false }, title = { Text(title) },
        text = { Text(message) }, confirmButton = { TextButton(onClick = { showing = false }) { Text(L("OK")) } })
}

@Composable fun SettingsHelp(title: String, message: String, modifier: Modifier = Modifier) {
    var showing by remember { mutableStateOf(false) }
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.bodyMedium)
        IconButton(onClick = { showing = true }) { Icon(Icons.Outlined.Info, L("About {0}", title)) }
    }
    if (showing) AlertDialog(onDismissRequest = { showing = false }, title = { Text(title) },
        text = { Text(message) }, confirmButton = { TextButton(onClick = { showing = false }) { Text(L("OK")) } })
}
