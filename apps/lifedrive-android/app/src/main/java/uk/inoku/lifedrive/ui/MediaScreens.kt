@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
package uk.inoku.lifedrive.ui

import uk.inoku.lifedrive.core.L

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.graphics.SurfaceTexture
import android.view.Surface
import android.view.TextureView
import android.view.Gravity
import android.widget.FrameLayout
import android.widget.ProgressBar
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.*
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerDefaults
import androidx.compose.foundation.pager.PagerSnapDistance
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.VectorConverter
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BinaryBitmap
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.MultiFormatReader
import com.google.zxing.DecodeHintType
import com.google.zxing.BarcodeFormat
import com.google.zxing.common.HybridBinarizer
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.sync.withLock
import me.saket.telephoto.zoomable.zoomable
import uk.inoku.lifedrive.core.*
import uk.inoku.lifedrive.platform.*
import java.io.File
import java.util.Base64
import java.util.concurrent.Executors
import kotlin.math.roundToInt
import kotlin.math.abs

@Composable fun FileCover(model: AppModel, item: DriveObject, fallback: ImageVector, modifier: Modifier, textPreview: Boolean = false) {
    if (textPreview && TextPeek.reads(item)) {
        val snippet by produceState<String?>(null, item.id, item.cid, model.identity?.scope, model.mediaPreview != null) {
            if (model.mediaPreview != null) return@produceState
            val held = model.identity ?: return@produceState
            try {
                value = withContext(Dispatchers.IO) { TextPeek.snippet(model.context, held, item) }
                    .takeIf { model.identity?.scope == held.scope }
            } catch (e: CancellationException) { throw e } catch (_: Exception) { }
        }
        if (snippet != null) Box(modifier.background(MaterialTheme.colorScheme.onSurface.copy(alpha = CoverWash)).padding(6.dp)) {
            Text(snippet!!, color = MaterialTheme.colorScheme.onSurfaceVariant, fontFamily = FontFamily.Monospace,
                fontSize = 8.sp, lineHeight = 12.sp, maxLines = 6, overflow = TextOverflow.Ellipsis)
        } else CoverIcon(item, fallback, modifier)
        return
    }
    val bitmap by produceState<Bitmap?>(null, item.id, item.cid, model.identity?.scope, model.isForeground, model.mediaPreview != null) {
        if (!Covers.kind(item)) return@produceState
        val held = model.identity ?: return@produceState
        withContext(Dispatchers.IO) { CoverCache.load(model.context, held.scope, item) }?.let { value = it; return@produceState }
        if (!model.isForeground || model.mediaPreview != null) return@produceState
        // A tile flicked past is disposed before this ends, so it starts no download.
        delay(150)
        // Asking again also picks up a video poster the node finishes later.
        while (true) {
            Covers.load(model, item, prefetch = false)?.let { value = it; return@produceState }
            delay(3000)
        }
    }
    BoxWithConstraints(modifier, contentAlignment = Alignment.Center) {
        if (bitmap != null) Image(bitmap!!.asImageBitmap(), item.name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else CoverIcon(item, fallback, Modifier.fillMaxSize())
        if (item.mime.startsWith("video/")) Icon(Icons.Filled.PlayCircle, L("Video"),
            Modifier.size((maxWidth * 0.28f).coerceAtLeast(20.dp)).background(Color.Black.copy(alpha = 0.35f), androidx.compose.foundation.shape.CircleShape), tint = Color.White)
    }
}

/**
 * Fetches covers the way iOS's ThumbnailStore does, so a folder with many files
 * does not start a download for every tile at once: at most two remote covers
 * at a time (one while uploads run), one video poster at a time, a failed
 * cover is not asked for again for a minute, and speculative neighbors wait
 * until no visible tile and no upload needs the lane.
 */
object Covers {
    private val lock = Any()
    private var active = 0
    private var videos = 0
    private var visibleRequests = 0
    private val loading = mutableSetOf<String>()
    private val retries = mutableMapOf<String, Long>()

    fun kind(item: DriveObject) = !item.folder && (item.mime.startsWith("image/") || item.mime.startsWith("video/"))

    suspend fun load(model: AppModel, item: DriveObject, prefetch: Boolean): Bitmap? {
        val cacheGeneration = CoverCache.generation
        if (!kind(item)) return null
        val held = model.identity ?: return null
        withContext(Dispatchers.IO) { CoverCache.load(model.context, held.scope, item) }?.let { return it }
        val key = "${held.scope}:${item.area}:${item.readPath}:${item.cid}"
        val video = item.mime.startsWith("video/")
        // A shared-drive cover the node cannot make is not asked for again this session.
        if (item.network && NetworkMedia.isUnavailable(key)) return null
        synchronized(lock) {
            if (key in loading || (retries[key] ?: 0L) > System.currentTimeMillis()) return null
            loading += key
            if (!prefetch) visibleRequests++
        }
        var claimed = false
        var nodeTried = false
        try {
            if (!prefetch) {
                // A visible tile asks the node, batched with its neighbours, before it waits for
                // a download lane: the answer is one small reply, not a transfer.
                val attempt = try { nodeCover(DriveClient(model.context, held, item.area), item) }
                    catch (e: CancellationException) { throw e }
                    catch (_: Exception) { synchronized(lock) { retries[key] = System.currentTimeMillis() + 60_000 }; return null }
                attempt.bitmap?.let { cover ->
                    if (model.identity?.scope != held.scope) return null
                    CoverCache.save(model.context, held.scope, item, cover, expectedGeneration = cacheGeneration)
                    return cover
                }
                if (attempt.pending) return null
                // A video has no other source.
                if (video) { if (item.network) NetworkMedia.markUnavailable(key); return null }
                nodeTried = true
            }
            while (true) {
                synchronized(lock) {
                    val busy = active >= (if (model.uploadsRunning) 1 else 4) || (video && videos >= 1) ||
                        (prefetch && (model.uploadsRunning || visibleRequests > 0))
                    if (!busy) { active++; if (video) videos++; claimed = true }
                }
                if (claimed) break
                delay(100)
            }
            return withContext(Dispatchers.IO) {
                CoverCache.load(model.context, held.scope, item)?.let { return@withContext it }
                var failed = false
                val cover = try { fetch(model, held, item, prefetch, nodeTried) } catch (e: CancellationException) { throw e } catch (_: Exception) {
                    failed = true
                    if (!prefetch) synchronized(lock) { retries[key] = System.currentTimeMillis() + 60_000 }
                    null
                }
                ensureActive()
                if (cover == null || model.identity?.scope != held.scope) {
                    if (cover == null && !failed && item.network) NetworkMedia.markUnavailable(key)
                    return@withContext null
                }
                CoverCache.save(model.context, held.scope, item, cover, expectedGeneration = cacheGeneration)
                cover
            }
        } finally {
            synchronized(lock) {
                loading -= key
                if (!prefetch) visibleRequests--
                if (claimed) { active--; if (video) videos-- }
            }
        }
    }

    /** A thumbnail the node has not made yet returns null without counting as a failure. */
    private suspend fun fetch(model: AppModel, held: Credential, item: DriveObject, prefetch: Boolean, nodeTried: Boolean): Bitmap? {
        val c = DriveClient(model.context, held, item.area)
        if (item.mime.startsWith("video/")) return nodeCover(c, item).bitmap
        return imageCover(model, held, c, item, prefetch, nodeTried)
    }
}

/** The step every file source shares: ask the node. A null bitmap with [pending] set means ask again; otherwise the phone decodes it itself. */
internal class CoverAttempt(val bitmap: Bitmap?, val pending: Boolean = false)
internal suspend fun nodeCover(client: DriveClient, item: DriveObject): CoverAttempt = when (val thumbnail = client.nodeThumbnail(item)) {
    is NodeThumbnail.Ready -> CoverAttempt(decodeNodeThumbnail(thumbnail.bytes))
    is NodeThumbnail.Pending -> CoverAttempt(null, pending = true)
    NodeThumbnail.Unavailable -> CoverAttempt(null)
}

/**
 * Once scrolling has settled for 300 ms, loads covers for up to eight photos
 * and videos within four places of a visible item, nearest first, as iOS does.
 */
@Composable fun NeighborCovers(model: AppModel, items: List<DriveObject>, visibleIndices: () -> List<Int>) {
    LaunchedEffect(items, model.identity?.scope, model.isForeground, model.mediaPreview != null) {
        if (!model.isForeground || model.mediaPreview != null) return@LaunchedEffect
        snapshotFlow { visibleIndices() }.collectLatest { visible ->
            delay(300)
            val shown = visible.toSet()
            val distances = mutableMapOf<Int, Int>()
            for (position in visible) for (offset in -4..4) {
                val index = position + offset
                if (offset == 0 || index !in items.indices || index in shown) continue
                distances[index] = minOf(distances[index] ?: Int.MAX_VALUE, kotlin.math.abs(offset))
            }
            distances.keys.sortedWith(compareBy({ distances[it] }, { it }))
                .map { items[it] }.filter(Covers::kind).take(8)
                .forEach { Covers.load(model, it, prefetch = true) }
        }
    }
}

private const val CoverWash = 0.06f

/** The stand-in for a missing cover, drawn as iOS does: a faint card with a centered symbol, accent for folders. */
@Composable private fun CoverIcon(item: DriveObject, icon: ImageVector, modifier: Modifier) {
    BoxWithConstraints(modifier, contentAlignment = Alignment.Center) {
        val card = maxWidth > 60.dp
        if (card) Box(Modifier.matchParentSize().background(MaterialTheme.colorScheme.onSurface.copy(alpha = CoverWash)))
        Icon(icon, null, Modifier.size(if (card) maxWidth * 0.34f else 24.dp),
            tint = if (item.folder) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** The largest original the phone downloads to make a cover itself, after the node could not. */
private const val COVER_FALLBACK_LIMIT = 128L * 1024 * 1024

/**
 * A photo cover, for personal files and shared drives alike: the node's thumbnail,
 * made once on first view and kept (it uses the original's embedded preview when
 * there is one). Only a format the node cannot decode is read here: the embedded
 * EXIF thumbnail from the first bytes, then the whole original. A truncated JPEG decodes without error
 * into a partly blank picture, so a prefix is never decoded as the image.
 */
private suspend fun imageCover(model: AppModel, held: Credential, client: DriveClient, item: DriveObject, prefetch: Boolean, nodeTried: Boolean = false): Bitmap? {
    if (item.size <= 0) return null
    val target = model.localCopyFile(held, item)
    if (target.isFile && target.length() == item.size) {
        target.setLastModified(System.currentTimeMillis())
        return decodedCover(target)
    }
    // The node first: a stored thumbnail costs one small reply, and the node reads the
    // original's embedded preview itself. Only a format it cannot decode is read here.
    if (!nodeTried) {
        val attempt = nodeCover(client, item)
        attempt.bitmap?.let { return it }
        if (attempt.pending) return null
    }
    val read = client.ranges(item)
    // Small photos need one read. Larger camera originals usually contain an
    // EXIF thumbnail in their first 64 KiB.
    val first = if (item.size <= 256 * 1024) item.size else 64L * 1024
    val prefix = read(0, first.toInt())
    if (first == item.size) return wholeCover(model, held, item, target, prefix)
    exifThumbnail(prefix)?.let { return it }
    if (item.size > COVER_FALLBACK_LIMIT || (prefetch && item.size > 512 * 1024)) return null
    // Kept as the download, so opening the picture reuses it.
    return decodedCover(model.localCopy(item, reportProgress = false))
}

/** A photo small enough to have been read whole: decode it, and keep it for the viewer when its identity is stable. */
private suspend fun wholeCover(model: AppModel, held: Credential, item: DriveObject, target: File, bytes: ByteArray): Bitmap? {
    val cacheGeneration = MediaLocalFiles.generation
    return MediaLocalFiles.lock(held, item).withLock {
        target.parentFile!!.mkdirs()
        val temporary = File.createTempFile(".preview-", null, target.parentFile)
        try {
            temporary.writeBytes(bytes)
            val cover = decodedCover(temporary) ?: return@withLock null
            currentCoroutineContext().ensureActive()
            if (model.identity?.scope != held.scope || cacheGeneration != MediaLocalFiles.generation) return@withLock null
            if (item.network || validContentID(item.cid)) {
                check(temporary.renameTo(target)) { L("Could not keep the preview's original") }
                if (item.network) NetworkContentCache.wrote(model.context, item.size) else MediaLocalFiles.prune(model.context, held, target)
            }
            cover
        } finally { temporary.delete() }
    }
}

internal fun decodedCover(file: File): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, bounds)
    val image = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply {
        inSampleSize = maxOf(1, maxOf(bounds.outWidth, bounds.outHeight) / 240)
    }) ?: return null
    val orientation = runCatching { android.media.ExifInterface(file.path)
        .getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1) }.getOrDefault(1)
    return oriented(image, orientation)
}

/**
 * The file's EXIF segment as a JPEG of its own (start, APP1, end), or null when
 * the prefix holds none. ExifInterface reads on through later segments, so given
 * a bare prefix it fails when a camera writes a large segment after APP1.
 */
private fun exifSegment(prefix: ByteArray): ByteArray? {
    if (prefix.size < 4 || prefix[0] != 0xFF.toByte() || prefix[1] != 0xD8.toByte()) return null
    var i = 2
    while (i + 4 <= prefix.size && prefix[i] == 0xFF.toByte()) {
        val marker = prefix[i + 1].toInt() and 0xFF
        val length = ((prefix[i + 2].toInt() and 0xFF) shl 8) or (prefix[i + 3].toInt() and 0xFF)
        if (marker == 0xDA || i + 2 + length > prefix.size) return null
        if (marker == 0xE1 && length >= 8 && String(prefix, i + 4, 4, Charsets.US_ASCII) == "Exif") {
            return byteArrayOf(0xFF.toByte(), 0xD8.toByte()) + prefix.copyOfRange(i, i + 2 + length) + byteArrayOf(0xFF.toByte(), 0xD9.toByte())
        }
        i += 2 + length
    }
    return null
}

/** The oriented thumbnail embedded in a photo's first bytes, when its EXIF segment is there. */
internal fun exifThumbnail(prefix: ByteArray): Bitmap? {
    val exif = exifSegment(prefix)?.let { runCatching { android.media.ExifInterface(it.inputStream()) }.getOrNull() } ?: return null
    val orientation = exif.getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1)
    return runCatching { exif.thumbnailBitmap }.getOrNull()?.let { oriented(it, orientation) }
}

/** Applies an EXIF orientation. */
private fun oriented(image: Bitmap, orientation: Int): Bitmap {
    if (orientation == 1) return image
    val matrix = android.graphics.Matrix()
    when (orientation) { 2 -> matrix.setScale(-1f, 1f); 3 -> matrix.setRotate(180f); 4 -> matrix.setScale(1f, -1f); 5 -> { matrix.setRotate(90f); matrix.postScale(-1f, 1f) }; 6 -> matrix.setRotate(90f); 7 -> { matrix.setRotate(270f); matrix.postScale(-1f, 1f) }; 8 -> matrix.setRotate(270f) }
    return Bitmap.createBitmap(image, 0, 0, image.width, image.height, matrix, true)
}

@Composable fun PreviewScreen(model: AppModel, session: MediaPreviewSession, dismiss: () -> Unit,
                              action: (DriveObject, String) -> Unit) {
    // The application model retains the snapshot and settled photo across rotation.
    // Do not save a potentially huge photo listing in Android's saved-state Bundle.
    val items = session.items
    val pager = key(items) { rememberPagerState(initialPage = session.page, pageCount = { items.size }) }
    val index by remember(pager) { derivedStateOf { pager.settledPage } }
    LaunchedEffect(pager, session) {
        snapshotFlow { pager.settledPage }.collect {
            // A retiring pager must not overwrite the next snapshot's selection.
            if (session.items === items) session.page = it
        }
    }
    val zoomStates = remember(items) { mutableStateMapOf<Int, me.saket.telephoto.zoomable.ZoomableState>() }
    val dismissViewer by rememberUpdatedState(dismiss)
    var menuItem by remember { mutableStateOf<DriveObject?>(null) }
    var menuPosition by remember { mutableStateOf(Offset.Zero) }
    var deletingItem by remember { mutableStateOf<DriveObject?>(null) }
    var dragOffset by remember { mutableStateOf(Offset.Zero) }
    var settling by remember { mutableStateOf(false) }
    var draggingToDismiss by remember { mutableStateOf(false) }
    var backdropAlpha by remember { mutableFloatStateOf(1f) }
    var viewerHeight by remember { mutableFloatStateOf(1f) }
    val scope = rememberCoroutineScope()
    // The exit button and file information appear together: briefly on opening,
    // and on each tap. A swipe, sideways or down, hides them until the next tap.
    var controlsVisible by remember(session) { mutableStateOf(true) }
    var controlsInteraction by remember(session) { mutableIntStateOf(0) }
    LaunchedEffect(controlsInteraction) {
        controlsVisible = true
        delay(2000)
        controlsVisible = false
    }
    LaunchedEffect(pager) {
        snapshotFlow { pager.isScrollInProgress }.collect { if (it) controlsVisible = false }
    }
    var loadedItem by remember(session) { mutableStateOf<String?>(null) }
    val prefetcher = remember(model, session, model.identity?.scope) { GalleryPreloader(model, scope) }
    LaunchedEffect(prefetcher, items, index, loadedItem, model.isForeground) {
        if (!model.isForeground) loadedItem = null
        prefetcher.update(items, index, loadedItem, model.isForeground)
    }
    DisposableEffect(prefetcher) { onDispose { prefetcher.stop() } }
    val finishDrag: (Boolean) -> Unit = { exit ->
        settling = true
        scope.launch {
            try {
                val motion = Animatable(dragOffset, Offset.VectorConverter)
                if (exit) {
                    coroutineScope {
                        launch { Animatable(backdropAlpha).animateTo(0f, tween(180)) { backdropAlpha = value } }
                        motion.animateTo(Offset(0f, viewerHeight), tween(180)) { dragOffset = value }
                    }
                    dismissViewer()
                } else {
                    coroutineScope {
                        launch { Animatable(backdropAlpha).animateTo(1f, tween(200)) { backdropAlpha = value } }
                        motion.animateTo(Offset.Zero, spring(dampingRatio = 0.85f, stiffness = 500f)) { dragOffset = value }
                    }
                    draggingToDismiss = false
                }
            } finally { settling = false }
        }
    }
    Dialog(onDismissRequest = dismiss, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val view = LocalView.current
        DisposableEffect(view) {
            // Own only the dialog window; dismissing restores the activity's normal bars.
            val window = (view.parent as DialogWindowProvider).window
            // Reveal the live activity under the dialog, without a dim scrim or
            // a second window animation after the media has moved offscreen.
            window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT))
            window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            window.setDimAmount(0f)
            window.setWindowAnimations(0)
            val controller = WindowCompat.getInsetsController(window, view)
            controller.isAppearanceLightStatusBars = false
            controller.isAppearanceLightNavigationBars = false
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
            onDispose { }
        }
        uk.inoku.lifedrive.ui.theme.LifeDriveTheme(dark = true) {
            Surface(Modifier.fillMaxSize(), color = Color.Transparent, contentColor = Color.White) {
                // Observe touches in fixed screen coordinates while the media layer moves.
                Box(Modifier.fillMaxSize().clipToBounds().onSizeChanged { viewerHeight = it.height.toFloat() }
                    .observeViewerTap { controlsInteraction++ }
                    .swipeDownToDismiss(
                        enabled = { !settling && deletingItem == null && menuItem == null && !pager.isScrollInProgress && (zoomStates[index]?.zoomFraction ?: 0f) <= 0.001f },
                        onDrag = {
                            draggingToDismiss = true
                            controlsVisible = false
                            // Match Tweet-iOS's dim layer: 100% to 80% over
                            // the first 35% of the viewport's downward travel.
                            val progress = (it.y / (viewerHeight * 0.35f).coerceAtLeast(1f)).coerceIn(0f, 1f)
                            backdropAlpha = 1f - 0.2f * progress
                            dragOffset = it
                        }, onFinish = finishDrag,
                    )) {
                    // One stationary backdrop supplies black during normal viewing;
                    // all media pages stay transparent around the actual image/video.
                    Box(Modifier.matchParentSize().graphicsLayer { alpha = backdropAlpha }.background(Color.Black))
                    // The lazy pager and its state must share a lifetime. Otherwise,
                    // deletion can combine the old page count with new item keys.
                    key(pager) {
                        HorizontalPager(
                            state = pager,
                            modifier = Modifier.fillMaxSize().graphicsLayer {
                                translationX = 0f
                                translationY = dragOffset.y
                                val scale = 1f - (dragOffset.y / (viewerHeight * 0.65f).coerceAtLeast(1f)).coerceIn(0f, 1f) * 0.25f
                                scaleX = scale
                                scaleY = scale
                            },
                            beyondViewportPageCount = 1,
                            key = { items[it].id },
                            flingBehavior = PagerDefaults.flingBehavior(pager, pagerSnapDistance = PagerSnapDistance.atMost(1)),
                            userScrollEnabled = !settling && dragOffset == Offset.Zero && deletingItem == null && menuItem == null && items.size > 1 && (zoomStates[index]?.zoomFraction ?: 0f) <= 0.001f,
                        ) { page ->
                            val zoom = me.saket.telephoto.zoomable.rememberZoomableState(me.saket.telephoto.zoomable.ZoomSpec(maxZoomFactor = 6f))
                            DisposableEffect(items, page, zoom) {
                                zoomStates[page] = zoom
                                onDispose { zoomStates.remove(page) }
                            }
                            PreviewContent(model, items[page], prefetcher, active = page == index && model.isForeground, zoom = zoom,
                                onLoaded = { if (page == pager.settledPage) loadedItem = items[page].id }) { position ->
                                if (page == index && !settling && dragOffset == Offset.Zero && !pager.isScrollInProgress && !model.busy) {
                                    menuPosition = position
                                    menuItem = items[page]
                                }
                            }
                        }
                    }
                    menuItem?.let { item ->
                        // A small anchor puts the same Files popup beside the held point.
                        Box(Modifier.offset { IntOffset(menuPosition.x.roundToInt(), menuPosition.y.roundToInt()) }.size(1.dp)) {
                            FileItemContextMenu(model, item, true, { menuItem = null }) { choice ->
                                if (choice == "Delete" || choice == "Delete permanently") deletingItem = item
                                else action(item, choice)
                            }
                        }
                    }
                    deletingItem?.let { item ->
                        FileActionDialogs(model, item, if (item.trash != null) "Delete permanently" else "Delete",
                            onDeleteStarted = {
                                if (model.mediaPreview === session && !session.removeOptimistically(item)) dismissViewer()
                            }, onDeleteFailed = {
                                // A dismissed or replaced viewer must not reopen on refusal.
                                // The model separately restores the file in the Files list.
                                if (model.mediaPreview === session) session.restore(item)
                            }) { deletingItem = null }
                    }
                    // Only actions started in this viewer may interrupt it.
                    // A listing/settings request from the underlying screen
                    // must not turn a displayed photo into a timeout dialog.
                    if (session.message != null) AlertDialog(onDismissRequest = { session.message = null },
                        title = { Text(L("LifeDrive")) }, text = { Text(session.message!!) },
                        confirmButton = { TextButton(onClick = { session.message = null }) { Text(L("OK")) } })
                    if (!draggingToDismiss && controlsVisible) Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().displayCutoutPadding().padding(5.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = dismiss, modifier = Modifier.size(60.dp)) {
                            Icon(Icons.Filled.Cancel, L("Close viewer"), Modifier.size(30.dp)
                                .background(Color.Black.copy(alpha = 0.35f), CircleShape), tint = Color.White.copy(alpha = 0.9f))
                        }
                        items.getOrNull(index)?.let { ViewerInfo(it, Modifier.weight(1f, fill = false)) }
                    }
                }
            }
        }
    }
}

/** Name, size and date of the photo or video on screen, beside the exit button. The date is absent when the node reports none. */
@Composable private fun ViewerInfo(item: DriveObject, modifier: Modifier = Modifier) {
    val details = listOfNotNull(sizeLabel(item.size), item.modified?.let {
        java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT).format(java.util.Date(it))
    }).joinToString(" · ")
    Column(modifier.background(Color.Black.copy(alpha = 0.45f), RoundedCornerShape(10.dp)).padding(horizontal = 10.dp, vertical = 6.dp)
        .semantics(mergeDescendants = true) { }) {
        Text(item.name, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(details, style = MaterialTheme.typography.bodySmall, color = Color.White)
    }
}

/** Observe taps without consuming the photo's zoom or the player's controls. */
private fun Modifier.observeViewerTap(onTap: () -> Unit): Modifier = composed {
    val tapped by rememberUpdatedState(onTap)
    pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            var isTap = true
            do {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                val change = event.changes.firstOrNull { it.id == down.id }
                if (event.changes.size != 1 || change == null ||
                    (change.position - down.position).getDistance() > viewConfiguration.touchSlop ||
                    change.uptimeMillis - down.uptimeMillis >= viewConfiguration.longPressTimeoutMillis) isTap = false
                val pressed = event.changes.any { it.pressed }
                if (!pressed && isTap) tapped()
            } while (pressed)
        }
    }
}

/** Claim only a single-finger downward drag; children keep zoom, paging and scrolling. */
private fun Modifier.swipeDownToDismiss(enabled: () -> Boolean, onDrag: (Offset) -> Unit,
                                       onFinish: (Boolean) -> Unit): Modifier = composed {
    val isEnabled by rememberUpdatedState(enabled)
    val moved by rememberUpdatedState(onDrag)
    val finished by rememberUpdatedState(onFinish)
    pointerInput(Unit) {
        val distance = 96.dp.toPx()
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            if (!isEnabled()) return@awaitEachGesture
            var claimed = false
            var exit = false
            try {
                while (true) {
                    // Once claimed, consume before child tap/zoom handlers see movement.
                    val event = awaitPointerEvent(if (claimed) PointerEventPass.Initial else PointerEventPass.Main)
                    if (event.changes.size != 1) break
                    val change = event.changes.single()
                    if (change.id != down.id || change.isConsumed || !isEnabled()) break
                    val delta = change.position - down.position
                    if (!change.pressed) {
                        if (claimed) {
                            change.consume()
                            exit = delta.y >= distance && delta.y > abs(delta.x) * 1.25f
                        }
                        break
                    }
                    if (!claimed && delta.getDistance() > viewConfiguration.touchSlop) {
                        if (delta.y <= abs(delta.x) * 1.25f) break
                        claimed = true
                    }
                    if (claimed) {
                        change.consume()
                        moved(Offset(0f, delta.y.coerceAtLeast(0f)))
                    } else if (awaitPointerEvent(PointerEventPass.Final).changes.any { it.isConsumed }) break
                }
            } finally {
                if (claimed) finished(exit)
            }
        }
    }
}

/** Fixed bounds keep the indicator centered while the window changes shape. */
@Composable private fun PreviewLoading() {
    Box(Modifier.fillMaxSize().clipToBounds(), contentAlignment = Alignment.Center) {
        CircularProgressIndicator(Modifier.requiredSize(36.dp), color = Color.White, strokeWidth = 3.dp)
    }
}

@Composable private fun PreviewContent(model: AppModel, item: DriveObject, prefetcher: GalleryPreloader, active: Boolean, zoom: me.saket.telephoto.zoomable.ZoomableState,
                                      onLoaded: () -> Unit,
                                      onLongClick: (Offset) -> Unit) {
    val showActions by rememberUpdatedState(onLongClick)
    val mediaLoaded by rememberUpdatedState(onLoaded)
    // Observe completed preloads even while this pager page is offscreen. A disk
    // existence check alone never reruns when a preload finishes.
    var loaded by remember(prefetcher, item.id, item.cid) { mutableStateOf<PreparedMedia?>(null) }
    val prepared = prefetcher.ready(item) ?: loaded
    val file = prepared?.file
    var error by remember(item.id, item.cid) { mutableStateOf<String?>(null) }
    val streaming = item.mime.startsWith("video/") || item.mime.startsWith("audio/")
    // A photo's or video's cover, when this phone already has one, shows at once
    // while the file itself loads; only without a cover is there a spinner. A
    // failure with the cover showing keeps it and says so in a toast.
    var cover by remember(item.id, item.cid) { mutableStateOf<Bitmap?>(null) }
    var coverChecked by remember(item.id, item.cid) { mutableStateOf(!Covers.kind(item)) }
    val context = LocalContext.current
    val failed: (String) -> Unit = { message ->
        if (cover != null) android.widget.Toast.makeText(context, message, android.widget.Toast.LENGTH_LONG).show() else error = message
    }
    LaunchedEffect(prefetcher, item.id, item.cid, model.isForeground) {
        if (!model.isForeground) return@LaunchedEffect
        if (Covers.kind(item)) {
            // Prefer the original on disk even for an inactive/backward page.
            // Do not flash a thumbnail while a cached full image is decoding.
            if (item.mime.startsWith("image/")) {
                try {
                    prefetcher.loadCached(item)?.let { loaded = it; return@LaunchedEffect }
                } catch (e: CancellationException) { throw e } catch (_: Exception) { }
            }
            cover = model.identity?.let { held -> withContext(Dispatchers.IO) { CoverCache.load(model.context, held.scope, item) } }
            coverChecked = true
        }
    }
    LaunchedEffect(prefetcher, item.id, item.cid, active) {
        if (active) error = null
        if (streaming || !active) return@LaunchedEffect
        try {
            // Join the gallery's download AND decode instead of decoding again
            // on selection or cancelling the download when a page leaves view.
            loaded = prefetcher.load(item)
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            if (active) failed(if (cover != null) L("The full picture could not be loaded from your node.") else e.message ?: L("The file could not be loaded."))
        }
    }
    Box(Modifier.fillMaxSize().clipToBounds().pointerInput(item.id) {
        // Loading, failed and document previews have no media gesture handler.
        // Zoomable images and playback handle their own long press below.
        detectTapGestures(onLongPress = { showActions(it) })
    }) {
        when {
            error != null -> EmptyState(L("Couldn’t open file"), error!!)
            // Waits for the cover check, a local read, so a poster is known before playback is laid out.
            streaming -> if (active && coverChecked) {
                MediaPlayback(model, item, cover, failed, onLongClick, onLoaded = { mediaLoaded() })
            } else {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    cover?.let { Image(it.asImageBitmap(), item.name, Modifier.fillMaxSize(), contentScale = ContentScale.Fit) }
                }
            }
            file == null && cover != null -> ZoomableImage(item, cover!!, zoom, onLongClick)
            file == null -> if (active) PreviewLoading()
            item.mime.startsWith("image/") -> {
                val bitmap = prepared.bitmap
                LaunchedEffect(active, bitmap) {
                    if (active && bitmap != null) mediaLoaded()
                }
                bitmap?.let { ZoomableImage(item, it, zoom, onLongClick) }
                if (bitmap == null) Column(Modifier.padding(24.dp)) {
                    Text(L("Android could not preview this image format."))
                    TextButton(onClick = { model.exclusive { openExternal(model.context, exportCopy(model.context, file), item.mime) } }) { Text(L("Open in another app")) }
                }
            }
            item.mime == "application/pdf" -> PDFPreview(file)
            item.mime.startsWith("text/") || item.name.substringAfterLast('.').lowercase() in listOf("json", "md", "xml", "log", "yaml", "yml", "swift", "kt", "go", "py", "js", "ts") -> {
                val text by produceState("", file) { value = withContext(Dispatchers.IO) { file.inputStream().use { it.readBounded(1024 * 1024).toString(Charsets.UTF_8) } } }
                Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp)) { if (item.size > 1024 * 1024) Text(L("Showing the first 1 MiB."), color = MaterialTheme.colorScheme.onSurfaceVariant); androidx.compose.foundation.text.selection.SelectionContainer { Text(text) } }
            }
            else -> Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                EmptyState(item.name, L("Open this file with a compatible app on your phone."))
                Button(onClick = { model.exclusive { openExternal(model.context, exportCopy(model.context, file), item.mime) } }) { Text(L("Open in another app")) }
            }
        }
    }
}

private data class PreparedMedia(val file: File, val bitmap: Bitmap?)

/** Download, decode and publish the same result to preloading and visible pages. */
private class GalleryPreloader(private val model: AppModel, private val scope: CoroutineScope) {
    private val identity = model.identity
    private val jobs = mutableMapOf<String, Deferred<Result<PreparedMedia?>>>()
    private val prepared = mutableStateMapOf<String, PreparedMedia>()
    private var retained = emptySet<File>()

    private fun key(item: DriveObject) = "${item.id}:${item.cid}:${item.size}"
    fun ready(item: DriveObject): PreparedMedia? = prepared[key(item)]

    fun stop() { jobs.values.forEach { it.cancel() }; jobs.clear(); prepared.clear() }

    suspend fun load(item: DriveObject): PreparedMedia {
        val ready = ready(item)
        android.util.Log.i("LifeDrivePreload", "Media selected: prepared=${ready != null}")
        if (ready != null) return ready
        // A current page can join a disk-only lookup begun while it was behind
        // the viewer. If that lookup misses, start the normal foreground read.
        return start(item).await().getOrThrow()
            ?: start(item).await().getOrThrow()
            ?: error("The selected media could not be prepared")
    }

    suspend fun loadCached(item: DriveObject): PreparedMedia? {
        ready(item)?.let { return it }
        val held = identity ?: return null
        // A missing original should still show its thumbnail immediately, even
        // if a foreground download of the same item is already in progress.
        val exists = withContext(Dispatchers.IO) {
            model.localCopyFile(held, item).let { it.isFile && it.length() == item.size }
        }
        if (!exists) return null
        return start(item, cachedOnly = true).await().getOrThrow()
    }

    // All job/map ownership stays on the UI thread; only file work and decoding
    // run on IO. A page awaiting a preload cannot cancel the gallery-owned job.
    private fun start(item: DriveObject, cachedOnly: Boolean = false): Deferred<Result<PreparedMedia?>> {
        val key = key(item)
        jobs[key]?.let { if (!it.isCompleted || key in prepared) return it }
        val task = scope.async<Result<PreparedMedia?>>(start = CoroutineStart.LAZY) {
            try {
                val held = identity ?: throw CancellationException("No identity")
                if (model.identity?.scope != held.scope) throw CancellationException("Identity changed")
                if (item.network && item.mime.startsWith("image/") && item.size !in 1..(128L * 1024 * 1024)) error(L("This image is too large to preview."))
                val coverGeneration = CoverCache.generation
                val started = android.os.SystemClock.elapsedRealtime()
                var downloaded = started
                val result = MediaReadPriority.read {
                    val file = if (cachedOnly) withContext(Dispatchers.IO) {
                        model.localCopyFile(held, item).takeIf { it.isFile && it.length() == item.size }
                    } else model.localCopy(item, reportProgress = false)
                    if (file == null) return@read null
                    downloaded = android.os.SystemClock.elapsedRealtime()
                    withContext(Dispatchers.IO) {
                        val bitmap = if (item.mime.startsWith("image/")) decodeGalleryImage(file) else null
                        ensureActive()
                        if (model.identity?.scope != held.scope) throw CancellationException("Identity changed")
                        // Reuse the oriented image already decoded for fullscreen
                        // so Files has its cover before the gallery closes.
                        if (bitmap != null && CoverCache.load(model.context, held.scope, item) == null) {
                            val scale = minOf(1f, 240f / maxOf(bitmap.width, bitmap.height))
                            val cover = Bitmap.createScaledBitmap(bitmap,
                                (bitmap.width * scale).roundToInt().coerceAtLeast(1),
                                (bitmap.height * scale).roundToInt().coerceAtLeast(1), true)
                            CoverCache.save(model.context, held.scope, item, cover, expectedGeneration = coverGeneration)
                        }
                        PreparedMedia(file, bitmap)
                    }
                }
                currentCoroutineContext().ensureActive()
                if (model.identity?.scope != held.scope) throw CancellationException("Identity changed")
                if (result == null) return@async Result.success(null)
                prepared[key] = result
                android.util.Log.i("LifeDrivePreload", "Media ready: image=${result.bitmap != null}, file=${downloaded - started}ms, decode=${android.os.SystemClock.elapsedRealtime() - downloaded}ms")
                val keep = retained
                withContext(Dispatchers.IO) { MediaLocalFiles.prune(model.context, held, result.file, keep) }
                Result.success(result)
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                android.util.Log.w("LifeDrivePreload", "Media preparation failed: ${e.javaClass.simpleName}")
                Result.failure(e)
            }
        }
        jobs[key] = task
        task.start()
        return task
    }

    fun update(items: List<DriveObject>, index: Int, loadedItem: String?, foreground: Boolean) {
        val held = identity
        val current = items.getOrNull(index)
        if (!foreground || held == null || model.identity?.scope != held.scope || current == null) { stop(); return }
        // Only the page on screen reads from a network drive; its neighbours never start a download.
        val upcoming = items.asSequence().drop(index + 1).filter { Covers.kind(it) && !it.network }.take(2).toList()
        // Keep the images just viewed decoded, and warm older originals from
        // disk as the user swipes back. Only the next two may start downloads.
        val previous = items.subList(0, index).asReversed().asSequence().filter { Covers.kind(it) && !it.network }.take(2).toList()
        val window = previous + current + upcoming
        val wanted = window.map(::key).toSet()
        for (key in jobs.keys.toList()) if (key !in wanted) jobs.remove(key)?.cancel()
        for (key in prepared.keys.toList()) if (key !in wanted) prepared.remove(key)
        retained = window.map { model.localCopyFile(held, it) }.toSet()
        previous.filter { it.mime.startsWith("image/") }.forEach { start(it, cachedOnly = true) }
        if (loadedItem != current.id) return
        // Two independent jobs: a large video or failed neighbor cannot hold up the other.
        upcoming.forEach { start(it) }
    }
}

/** Bound decoded memory for current, two previous and two upcoming photos. */
private fun decodeGalleryImage(file: File): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    val pixelBudget = minOf(4L * 1024 * 1024, Runtime.getRuntime().maxMemory() / 96)
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 4096 ||
        (bounds.outWidth.toLong() / sample) * (bounds.outHeight.toLong() / sample) > pixelBudget) sample *= 2
    val image = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
    val orientation = runCatching { android.media.ExifInterface(file.path)
        .getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1) }.getOrDefault(1)
    return oriented(image, orientation).also { rotated ->
        if (rotated !== image) image.recycle()
        rotated.prepareToDraw()
    }
}

/**
 * A picture fitted to the screen: pinch or double-tap to zoom, drag to pan
 * within its edges, fling to keep moving (Telephoto). The zoom is kept when the
 * full picture replaces the cover.
 *
 * The content is described by its shape at a fixed scale, fitted like the Image,
 * so the cover and the full photo occupy the same bounds and the zoom carries
 * over when one replaces the other.
 */
@Composable private fun ZoomableImage(item: DriveObject, image: Bitmap, zoom: me.saket.telephoto.zoomable.ZoomableState,
                                     onLongClick: (Offset) -> Unit) {
    LaunchedEffect(image.width * 10_000L / maxOf(1, image.height)) {
        zoom.setContentLocation(me.saket.telephoto.zoomable.ZoomableContentLocation.scaledToFitAndCenterAligned(
            androidx.compose.ui.geometry.Size(1000f * image.width / maxOf(1, image.height), 1000f)))
    }
    Image(image.asImageBitmap(), item.name, Modifier.fillMaxSize().clipToBounds().zoomable(zoom, onLongClick = onLongClick),
        alignment = Alignment.Center, contentScale = ContentScale.Fit)
}

@Composable private fun PDFPreview(file: File) {
    var failure by remember(file) { mutableStateOf<String?>(null) }
    val pages by produceState(0, file) {
        try { value = withContext(Dispatchers.IO) { PdfRenderer(ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)).use { it.pageCount } } }
        catch (e: CancellationException) { throw e } catch (_: Exception) { failure = L("This PDF is locked or cannot be read by Android.") }
    }
    if (failure != null) { EmptyState(L("Couldn’t open PDF"), failure!!); return }
    LazyColumn { items(pages) { index ->
        val bitmap by produceState<Bitmap?>(null, file, index) { try { value = withContext(Dispatchers.IO) {
            PdfRenderer(ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)).use { renderer -> renderer.openPage(index).use { page ->
                val width = minOf(1440, page.width * 2); val height = (width.toDouble() / page.width * page.height).toInt().coerceIn(1, 8192)
                Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also { it.eraseColor(android.graphics.Color.WHITE); page.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY) }
            } }
        } } catch (e: CancellationException) { throw e } catch (_: Exception) { failure = L("This PDF page could not be rendered.") } }
        bitmap?.let { Image(it.asImageBitmap(), L("Page {0}", index + 1), Modifier.fillMaxWidth().padding(vertical = 4.dp), contentScale = ContentScale.FillWidth) }
    } }
}

/**
 * Playback controls drawn in Compose, inside the preview dialog. A MediaController
 * panel attaches to the activity's window, which lies beneath this dialog, so its
 * controls were never visible.
 */
@Composable private fun MediaPlayback(model: AppModel, item: DriveObject, poster: Bitmap?, failure: (String) -> Unit,
                                     onLongClick: (Offset) -> Unit, onLoaded: () -> Unit) {
    val showActions by rememberUpdatedState(onLongClick)
    val mediaLoaded by rememberUpdatedState(onLoaded)
    var player by remember { mutableStateOf<StreamPlayer?>(null) }
    var visible by remember { mutableStateOf(true) }
    var playing by remember { mutableStateOf(false) }
    var position by remember { mutableIntStateOf(0) }; var duration by remember { mutableIntStateOf(0) }
    var dragging by remember { mutableStateOf<Float?>(null) }
    var touched by remember { mutableIntStateOf(0) }
    LaunchedEffect(player) { val p = player ?: return@LaunchedEffect; while (true) { playing = p.isPlaying(); duration = p.getDuration(); position = p.getCurrentPosition(); delay(250) } }
    LaunchedEffect(visible, playing, touched, dragging) { if (visible && playing && dragging == null) { delay(3000); visible = false } }
    Box(Modifier.fillMaxSize()) {
        AndroidView(factory = { context -> StreamPlayer(context, model, item, poster, failure, onLoaded = { mediaLoaded() }).also { player = it } }, Modifier.fillMaxSize(), onRelease = { it.release() })
        Box(Modifier.matchParentSize().pointerInput(item.id) {
            detectTapGestures(onTap = { visible = !visible; touched++ }, onLongPress = { showActions(it) })
        }.semantics {
            onClick { visible = !visible; touched++; true }
            onLongClick(label = L("Actions for {0}", item.name)) { showActions(Offset.Zero); true }
        })
        val p = player
        if (visible && p != null && duration > 0) {
            IconButton(onClick = { if (playing) p.pause() else p.start(); playing = !playing; touched++ },
                Modifier.align(Alignment.Center).size(72.dp).background(Color.Black.copy(alpha = 0.45f), CircleShape)) {
                Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) L("Pause") else L("Play"), Modifier.size(44.dp), tint = Color.White)
            }
            Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Color.Black.copy(alpha = 0.45f)).navigationBarsPadding().padding(horizontal = 16.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(clock(dragging?.toInt() ?: position), color = Color.White, style = MaterialTheme.typography.labelMedium)
                Slider(dragging ?: position.toFloat(), { dragging = it }, Modifier.weight(1f).padding(horizontal = 12.dp), valueRange = 0f..duration.toFloat(),
                    onValueChangeFinished = { dragging?.let { p.seekTo(it.toInt()); position = it.toInt() }; dragging = null; touched++ },
                    colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Color.White, inactiveTrackColor = Color.White.copy(alpha = 0.3f)))
                Text(clock(duration), color = Color.White, style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}
private fun clock(ms: Int) = (ms / 1000).let { if (it >= 3600) "%d:%02d:%02d".format(it / 3600, it / 60 % 60, it % 60) else "%d:%02d".format(it / 60, it % 60) }

/** Full-screen playback with bounded read-ahead and explicit preparation/buffering feedback. */
private class StreamPlayer(context: Context, model: AppModel, item: DriveObject, poster: Bitmap?, failure: (String) -> Unit,
                           onLoaded: () -> Unit) : FrameLayout(context) {
    private val player = MediaPlayer()
    private var ready = false
    private var released = false
    private var preparing = true
    private var buffering = false
    private var seeking = false
    private var reading = false
    private var wantsPlayback = true
    private val main = Handler(Looper.getMainLooper())
    private val spinner = ProgressBar(context).apply {
        isIndeterminate = true
        indeterminateTintList = android.content.res.ColorStateList.valueOf(android.graphics.Color.WHITE)
        contentDescription = L("Loading video")
    }
    private val showReadSpinner = Runnable { reading = true; updateSpinner() }
    // A texture participates in the page's translation and clipping on Android 10,
    // unlike the separate window surface that could lag behind a dragged page.
    private val surface = TextureView(context).apply { isOpaque = false }
    private var outputSurface: Surface? = null
    private var sourceAssigned = false
    private var videoWidth = 0
    private var videoHeight = 0
    private val held = model.identity ?: error(L("Pair this phone first"))
    // The poster covers the surface until the first frame is drawn; the spinner draws above it.
    private val posterView = poster?.let { android.widget.ImageView(context).apply { setImageBitmap(it); scaleType = android.widget.ImageView.ScaleType.FIT_CENTER } }
    private val source = VideoDataSource(context, held, item, model.localCopyFile(held, item)) { waiting ->
        main.post {
            if (!released) {
                main.removeCallbacks(showReadSpinner)
                if (waiting) main.postDelayed(showReadSpinner, 300)
                else { reading = false; updateSpinner() }
            }
        }
    }
    init {
        setBackgroundColor(android.graphics.Color.TRANSPARENT)
        addView(surface, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER))
        posterView?.let { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER)) }
        val spinnerSize = (48 * resources.displayMetrics.density).roundToInt()
        addView(spinner, LayoutParams(spinnerSize, spinnerSize, Gravity.CENTER))
        updateSpinner()
        player.setOnVideoSizeChangedListener { _, width, height -> updateVideoSize(width, height) }
        player.setOnPreparedListener {
            updateVideoSize(player.videoWidth, player.videoHeight)
            ready = true; preparing = false; player.start(); updateSpinner()
            // Preparation is the reliable loaded signal, including codecs that
            // do not send a separate first-frame information callback.
            if (!released) onLoaded()
        }
        player.setOnInfoListener { _, what, _ ->
            when (what) {
                MediaPlayer.MEDIA_INFO_BUFFERING_START -> buffering = true
                MediaPlayer.MEDIA_INFO_BUFFERING_END -> buffering = false
                MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START -> posterView?.visibility = GONE
            }
            updateSpinner(); false
        }
        player.setOnSeekCompleteListener { seeking = false; updateSpinner() }
        player.setOnCompletionListener { wantsPlayback = false; seeking = false; buffering = false; updateSpinner() }
        player.setOnErrorListener { _, what, extra ->
            android.util.Log.w("LifeDriveVideo", L("Playback failed ({0}, {1})", what, extra))
            ready = false; preparing = false; wantsPlayback = false; updateSpinner()
            failure(L("This video could not be loaded from your node. Check the connection, or download it and open it in a compatible player.")); true
        }
        surface.surfaceTextureListener = object : TextureView.SurfaceTextureListener {
            override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
                if (released) return
                try {
                    outputSurface?.release()
                    outputSurface = Surface(texture)
                    player.setSurface(outputSurface)
                    if (!sourceAssigned) {
                        player.setDataSource(source)
                        sourceAssigned = true
                        player.setVideoScalingMode(MediaPlayer.VIDEO_SCALING_MODE_SCALE_TO_FIT)
                        player.prepareAsync()
                    }
                }
                catch (e: Exception) { failure(e.message ?: L("Playback could not start")) }
            }
            override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) { }
            override fun onSurfaceTextureUpdated(texture: SurfaceTexture) { }
            override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
                if (!released) player.setSurface(null)
                outputSurface?.release()
                outputSurface = null
                return true
            }
        }
    }
    // The poster is a still of the film, not progress, so the spinner shows
    // above it while the node's bytes are still arriving.
    private fun updateSpinner() {
        spinner.visibility = if (!released && (preparing || (wantsPlayback && (buffering || reading || seeking)))) VISIBLE else GONE
    }
    private fun updateVideoSize(width: Int, height: Int) {
        if (width <= 0 || height <= 0 || (videoWidth == width && videoHeight == height)) return
        videoWidth = width; videoHeight = height
        requestLayout()
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        if (videoWidth <= 0 || videoHeight <= 0) return
        val availableWidth = (measuredWidth - paddingLeft - paddingRight).coerceAtLeast(1)
        val availableHeight = (measuredHeight - paddingTop - paddingBottom).coerceAtLeast(1)
        val scale = minOf(availableWidth.toDouble() / videoWidth, availableHeight.toDouble() / videoHeight)
        // Fit the video texture without stretching, centred within the page.
        surface.measure(
            MeasureSpec.makeMeasureSpec((videoWidth * scale).roundToInt().coerceIn(1, availableWidth), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec((videoHeight * scale).roundToInt().coerceIn(1, availableHeight), MeasureSpec.EXACTLY)
        )
    }
    fun release() {
        if (!released) {
            released = true; main.removeCallbacksAndMessages(null)
            source.close() // Cancel network reads before native release waits for them.
            player.release()
            outputSurface?.release(); outputSurface = null
            updateSpinner()
        }
    }
    fun start() { if (ready && !released) { wantsPlayback = true; player.start(); updateSpinner() } }
    fun pause() { if (ready && !released) { wantsPlayback = false; player.pause(); updateSpinner() } }
    fun getDuration() = if (ready && !released) player.duration else 0
    fun getCurrentPosition() = if (ready && !released) player.currentPosition else 0
    fun seekTo(pos: Int) { if (ready && !released) { seeking = true; updateSpinner(); player.seekTo(pos) } }
    fun isPlaying() = ready && !released && player.isPlaying
}

@Composable fun Scanner(scanned: (String) -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var allowed by remember { mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed = it }
    LaunchedEffect(Unit) { if (!allowed) permission.launch(Manifest.permission.CAMERA) }
    if (!allowed) { Column(Modifier.padding(24.dp)) { Text(L("Camera access is needed to scan the pairing code.")); Button(onClick = { permission.launch(Manifest.permission.CAMERA) }) { Text(L("Allow camera access")) } }; return }
    val executor = remember { Executors.newSingleThreadExecutor() }
    val preview = remember { Preview.Builder().build() }
    val analysis = remember { ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build() }
    val provider = remember { ProcessCameraProvider.getInstance(context) }
    var sent by remember { mutableStateOf(false) }
    var cameraError by remember { mutableStateOf<String?>(null) }
    val currentScanned by rememberUpdatedState(scanned)
    DisposableEffect(Unit) { onDispose { if (provider.isDone) runCatching { provider.get().unbind(preview, analysis) }; executor.shutdown() } }
    if (cameraError != null) { EmptyState(L("Camera unavailable"), cameraError!!); return }
    AndroidView(factory = { ctx -> PreviewView(ctx).apply {
        scaleType = PreviewView.ScaleType.FILL_CENTER
        val view = this
        provider.addListener({
            try {
                preview.surfaceProvider = view.surfaceProvider
                analysis.setAnalyzer(executor) { image ->
                    try {
                        if (!sent) {
                            val plane = image.planes[0]; val buffer = plane.buffer; val bytes = ByteArray(image.width * image.height)
                            for (row in 0 until image.height) for (column in 0 until image.width) bytes[row * image.width + column] = buffer.get(row * plane.rowStride + column * plane.pixelStride)
                            val luminance = PlanarYUVLuminanceSource(bytes, image.width, image.height, 0, 0, image.width, image.height, false)
                            val reader = MultiFormatReader().apply { setHints(mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))) }
                            val text = reader.decodeWithState(BinaryBitmap(HybridBinarizer(luminance))).text
                            Handler(Looper.getMainLooper()).post { if (!sent) { sent = true; currentScanned(text) } }
                        }
                    } catch (_: Exception) { } finally { image.close() }
                }
                provider.get().bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis)
            } catch (e: Exception) { cameraError = e.message ?: L("This device has no available camera.") }
        }, ContextCompat.getMainExecutor(ctx))
    } }, modifier = Modifier.fillMaxSize())
}
