@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package uk.inoku.lifedrive.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.pager.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import java.io.File

@Composable fun SharedMediaBrowser(share: SharedMedia, dismiss: () -> Unit, save: (() -> Unit)? = null) {
    var path by remember(share) { mutableStateOf("/") }
    var refresh by remember { mutableIntStateOf(0) }
    var entries by remember(share) { mutableStateOf(emptyList<DriveObject>()) }
    var loading by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var grid by remember { mutableStateOf(true) }
    var selected by remember { mutableStateOf<DriveObject?>(null) }
    val ordered = remember(entries) { entries.sortedWith(compareByDescending<DriveObject> { it.folder }.thenBy(String.CASE_INSENSITIVE_ORDER) { it.name }) }
    val media = ordered.filter { !it.folder }
    DisposableEffect(share) { onDispose { share.close() } }
    LaunchedEffect(share, path, refresh) {
        loading = true; failure = null
        try { entries = if (share.folder) share.browse(path) else listOf(share.single()) }
        catch (e: CancellationException) { throw e } catch (e: Exception) { failure = shareFailureText(e) }
        finally { loading = false }
    }
    Column(Modifier.fillMaxSize()) {
        PageBar(share.name, dismiss)
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            if (share.folder) IconButton(onClick = { path = parentOf(path) }, enabled = path != "/" && !loading) { Icon(Icons.Outlined.ArrowBack, L("Back")) }
            Text(if (path == "/") share.name else path.substringAfterLast('/'), Modifier.weight(1f), maxLines = 1)
            save?.let { TextButton(onClick = it) { Text(L("Save to my node")) } }
            IconButton(onClick = { grid = !grid }) { Icon(if (grid) Icons.Outlined.ViewList else Icons.Outlined.GridView, L(if (grid) "List view" else "Grid view")) }
            IconButton(onClick = { refresh++ }, enabled = !loading) { Icon(Icons.Outlined.Refresh, L("Refresh")) }
        }
        if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
        failure?.let { Text(it, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.error) }
        LazyVerticalGrid(columns = if (grid) GridCells.Adaptive(112.dp) else GridCells.Fixed(1), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(ordered, key = { it.id }) { entry ->
                // The player cannot open these containers at all, so the viewer never
                // opens; the notice points at the share's own download action.
                val open = {
                    if (entry.folder) path = entry.path
                    else if (needsExternalVideoPlayer(entry.name))
                        android.widget.Toast.makeText(share.context, L("This video could not be played. Try again or download it to open it in another app."), android.widget.Toast.LENGTH_LONG).show()
                    else selected = entry
                }
                if (grid) Column(Modifier.fillMaxWidth().clickable(onClick = open).padding(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    SharedCover(share, entry, Modifier.size(96.dp))
                    Text(entry.name, style = MaterialTheme.typography.labelMedium, maxLines = 2)
                } else Row(Modifier.fillMaxWidth().clickable(onClick = open).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    SharedCover(share, entry, Modifier.size(44.dp)); Spacer(Modifier.width(12.dp))
                    Column { Text(entry.name, maxLines = 1); if (!entry.folder) Text(android.text.format.Formatter.formatShortFileSize(share.context, entry.size), style = MaterialTheme.typography.bodySmall) }
                }
            }
        }
    }
    selected?.let { initial ->
        DisposableEffect(share) { onDispose { share.pin(null) } }
        FullscreenMediaDialog(dismiss = { selected = null }) { close, transitioning ->
            val pager = rememberPagerState(initialPage = media.indexOfFirst { it.id == initial.id }.coerceAtLeast(0), pageCount = { media.size })
            val scope = rememberCoroutineScope()
            val current = media.getOrNull(pager.settledPage)
            LaunchedEffect(current?.id) { current?.let(share::pin) }
            Column(Modifier.fillMaxSize().dragDownToClose(close).background(Color.Black)) {
                Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(current?.name.orEmpty(), Modifier.weight(1f), color = Color.White, maxLines = 1)
                    IconButton(onClick = close) { Icon(Icons.Outlined.Close, L("Close preview"), tint = Color.White) }
                }
                HorizontalPager(state = pager, modifier = Modifier.weight(1f), key = { media[it].id }, userScrollEnabled = !transitioning) { page ->
                    SharedMediaPage(share, media[page], page == pager.settledPage)
                }
                Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { scope.launch { pager.animateScrollToPage((pager.settledPage - 1 + media.size) % media.size) } }, enabled = media.size > 1) { Icon(Icons.Outlined.ChevronLeft, L("Previous file"), tint = Color.White) }
                    Text("${pager.settledPage + 1} / ${media.size}", Modifier.weight(1f), color = Color.White)
                    IconButton(onClick = { scope.launch { pager.animateScrollToPage((pager.settledPage + 1) % media.size) } }, enabled = media.size > 1) { Icon(Icons.Outlined.ChevronRight, L("Next file"), tint = Color.White) }
                }
            }
        }
    }
}

@Composable private fun SharedCover(share: SharedMedia, entry: DriveObject, modifier: Modifier) {
    val revision by share.coverRevision.collectAsState()
    val image by produceState<Bitmap?>(share.cover(entry), share.id, entry.id, revision) {
        if (entry.folder || !(entry.mime.startsWith("image/") || entry.mime.startsWith("video/"))) return@produceState
        share.originalCover(entry)?.let { value = it; return@produceState }
        if (entry.mime.startsWith("image/")) {
            withContext(Dispatchers.IO) { share.completedOriginal(entry)?.let(::decodedCover) }?.let {
                value = it; share.keepCover(entry, it, original = true); return@produceState
            }
        }
        share.cover(entry)?.let { value = it; return@produceState }
        try {
            value = withContext(Dispatchers.IO) {
                var image: Bitmap? = null
                var waiting = true
                while (waiting) {
                    when (val thumbnail = share.nodeThumbnail(entry)) {
                        is NodeThumbnail.Ready -> { image = decodeNodeThumbnail(thumbnail.bytes); waiting = false }
                        is NodeThumbnail.Pending -> delay(thumbnail.retryAfter * 1000L)
                        NodeThumbnail.Unavailable -> waiting = false
                    }
                    ensureActive()
                }
                image?.also { share.keepCover(entry, it) }
            }
        } catch (e: CancellationException) { throw e } catch (_: Exception) {}
    }
    Box(modifier, contentAlignment = Alignment.Center) {
        image?.let { Image(it.asImageBitmap(), entry.name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            ?: Icon(if (entry.folder) Icons.Outlined.Folder else if (entry.mime.startsWith("image/")) Icons.Outlined.Image else if (entry.mime.startsWith("video/")) Icons.Outlined.PlayCircle else Icons.Outlined.Description, entry.name, Modifier.size(36.dp))
    }
}

@Composable private fun SharedMediaPage(share: SharedMedia, entry: DriveObject, active: Boolean) {
    var prepared by remember(entry.id) { mutableStateOf<Pair<File, Bitmap?>?>(null) }
    var failure by remember(entry.id) { mutableStateOf<String?>(null) }
    val streaming = entry.mime.startsWith("video/") || entry.mime.startsWith("audio/")
    var preparing by remember(share,entry.id) { mutableStateOf(false) }
    var streamPreparing by remember(share,entry.id) { mutableStateOf(true) }
    val progress by remember(share,entry.id) { share.downloadProgress(entry) }.collectAsState()
    val cover = remember(share,entry.id) { share.cover(entry) }
    LaunchedEffect(share, entry.id, active) {
        if (!active || streaming || prepared != null) return@LaunchedEffect
        preparing=true
        try { prepared = withContext(Dispatchers.IO) {
            val file = share.original(entry)
            val image = if (entry.mime.startsWith("image/")) decodeGalleryImage(file) else null
            if (image != null) share.keepCover(entry, coverFromImage(image), original = true)
            file to image
        } }
        catch (e: CancellationException) { throw e } catch (e: Exception) { failure = e.message }
        finally { preparing=false }
    }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (failure != null) Text(failure.orEmpty(), color = Color.White, modifier = Modifier.padding(24.dp))
        // The format cannot stream, so no player starts; the notice points at
        // the share's own download action.
        else if (streaming && needsExternalVideoPlayer(entry.name)) {
            if (active) LaunchedEffect(share.id, entry.id) {
                android.widget.Toast.makeText(share.context, L("This video could not be played. Try again or download it to open it in another app."), android.widget.Toast.LENGTH_LONG).show()
            }
        }
        else if (streaming && active) AndroidView(factory = { SharedNativePlayer(it, share, entry, failure = { message -> failure = message }, preparation = { streamPreparing = it }) }, modifier = Modifier.fillMaxSize(), onRelease = { it.close() })
        else if (prepared == null && cover != null) Image(cover.asImageBitmap(),entry.name,Modifier.fillMaxSize(),contentScale=ContentScale.Fit)
        else if (prepared == null) Unit
        else if (prepared?.second != null) ZoomableImage(entry.name, prepared!!.second!!, me.saket.telephoto.zoomable.rememberZoomableState(), {})
        else if (entry.mime == "application/pdf") PDFPreview(prepared!!.first)
        else Text(L("This file type does not have a preview."), color = Color.White)
        if (active && failure == null && (preparing || streaming && streamPreparing)) {
            if (entry.mime.startsWith("video/")) VideoLoadingSpinner()
            else MediaPreparationProgress(if (streaming) 1f else progress ?: 1f, Modifier.align(Alignment.BottomCenter))
        }
    }
}
