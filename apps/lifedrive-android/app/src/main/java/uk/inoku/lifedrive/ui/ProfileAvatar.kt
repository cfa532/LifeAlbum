package uk.inoku.lifedrive.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Paint
import android.graphics.RectF
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import java.io.File
import java.io.ByteArrayOutputStream
import kotlin.math.abs
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*

@Composable internal fun ProfileAvatar(model: AppModel) {
    val identity = model.identity
    var showing by remember(identity?.scope) { mutableStateOf(false) }
    val cid = model.profile.optString("avatar_cid")
    val name = model.profile.optString("display_name").trim()
    // The avatar leaves composition whenever Files leaves its root, so the decoded
    // picture comes from a cache keyed by CID rather than from this state alone.
    val image by produceState(ProfileAvatarCache.image(cid), identity?.scope, cid) {
        value = ProfileAvatarCache.image(cid)
        if (value != null) return@produceState
        val held = identity ?: return@produceState
        if (!validContentID(cid)) return@produceState
        try {
            val photo = withContext(Dispatchers.IO) {
                val data = ProfileAvatarCache.data(model.context, cid) {
                    val resolver = NodeResolver(model.context, held.node, held.endpoint)
                    NodeConnection.request(held.scope, true) {
                        resolver.attempt { origin -> Http.request(origin.trimEnd('/') + "/ipfs/" + Uri.encode(cid), maxBytes = 1_500_000) }
                    }
                }
                BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = 2 })
                    ?.also { ProfileAvatarCache.remember(cid, it) }
            }
            if (model.identity?.scope == held.scope && model.profile.optString("avatar_cid") == cid) value = photo
        } catch (e: CancellationException) { throw e } catch (_: Exception) { /* The profile initials remain visible. */ }
    }
    Box(Modifier.size(48.dp).clickable { showing = true }, contentAlignment = Alignment.Center) {
        Box(Modifier.size(32.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer)
            .semantics { contentDescription = name.ifEmpty { L("Profile") } }, contentAlignment = Alignment.Center) {
            if (image != null) Image(image!!.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else if (name.isNotEmpty()) Text(String(Character.toChars(name.codePointAt(0))).uppercase(), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onPrimaryContainer)
            else Icon(Icons.Outlined.Person, null, Modifier.size(19.dp), tint = MaterialTheme.colorScheme.onPrimaryContainer)
        }
    }
    if (showing) key(identity?.scope) { AvatarViewer(model, image) { showing = false } }
}


/** Profile pictures by IPFS CID. A CID names immutable content and a new photo changes the
 *  profile's CID, so a cached copy never goes stale. Bytes live in cacheDir (the system may clear
 *  them; they are fetched again); the decoded toolbar picture is kept in memory for this run. */
internal object ProfileAvatarCache {
    private val images = android.util.LruCache<String, Bitmap>(4)
    fun image(cid: String): Bitmap? = if (cid.isEmpty()) null else images.get(cid)
    fun remember(cid: String, image: Bitmap) { images.put(cid, image) }
    /** The photo's bytes from the local cache, else from [fetch], which are then cached. */
    suspend fun data(context: android.content.Context, cid: String, fetch: suspend () -> ByteArray): ByteArray {
        val file = java.io.File(java.io.File(context.cacheDir, "profile-avatars"), cid)
        if (file.isFile) return file.readBytes().also { CacheRetention.touch(file) }
        val data = fetch()
        file.parentFile?.mkdirs()
        val partial = java.io.File(file.parentFile, "$cid.partial")
        partial.writeBytes(data)
        partial.renameTo(file)
        return data
    }
}

@Composable private fun AvatarViewer(model: AppModel, original: Bitmap?, dismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    var photo by remember { mutableStateOf(original) }
    var draft by remember { mutableStateOf<Bitmap?>(null) }
    var busy by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf("") }
    LaunchedEffect(original) { photo = original }
    // Opening the avatar always checks; foreground checks use the shared five-minute limit.
    LaunchedEffect(model.identity?.scope) {
        try { model.refreshProfile(force = true) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { /* Keep the current picture available offline. */ }
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            busy = true; failure = ""
            scope.launch {
                try {
                    draft = withContext(Dispatchers.IO) {
                        val file = File.createTempFile("avatar-", ".image", model.context.cacheDir)
                        try {
                            model.context.contentResolver.openInputStream(uri)!!.use { input ->
                                file.outputStream().use { output ->
                                    val buffer = ByteArray(64 * 1024); var total = 0L
                                    while (true) {
                                        val count = input.read(buffer); if (count < 0) break
                                        total += count; require(total <= 64L * 1024 * 1024) { L("That image could not be opened.") }
                                        output.write(buffer, 0, count)
                                    }
                                }
                            }
                            decodeGalleryImage(file) ?: error(L("That image could not be opened."))
                        } finally { file.delete() }
                    }
                } catch (e: CancellationException) { throw e }
                catch (e: Exception) { failure = e.localizedMessage ?: L("That image could not be opened.") }
                finally { busy = false }
            }
        }
    }
    Dialog(onDismissRequest = { if (!busy) { if (draft != null) draft = null else dismiss() } },
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize(), color = Color.Black, contentColor = Color.White) {
            val editing = draft
            if (editing != null) AvatarCropEditor(editing, busy, failure, cancel = { draft = null }, save = { bitmap ->
                busy = true; failure = ""
                scope.launch {
                    try {
                        val bytes = withContext(Dispatchers.Default) {
                            ByteArrayOutputStream().use { output -> check(bitmap.compress(Bitmap.CompressFormat.JPEG, 85, output)); output.toByteArray() }
                        }
                        model.saveAvatar(bytes)
                        photo = bitmap; draft = null
                    } catch (e: CancellationException) { throw e }
                    catch (e: Exception) { failure = e.localizedMessage ?: L("Could not save changes.") }
                    finally { busy = false }
                }
            }) else Column(Modifier.fillMaxSize().systemBarsPadding()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = dismiss) { Text(L("Close"), color = Color.White) }
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = { picker.launch("image/*") }, enabled = !busy) { Text(L("Edit"), color = Color.White) }
                }
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    if (photo != null) Image(photo!!.asImageBitmap(), L("Profile"), Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
                    else Icon(Icons.Outlined.Person, L("Profile"), Modifier.size(120.dp))
                    if (busy) CircularProgressIndicator(color = Color.White)
                }
                if (failure.isNotEmpty()) Text(failure, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp))
            }
        }
    }
}

@Composable private fun AvatarCropEditor(photo: Bitmap, busy: Boolean, failure: String, cancel: () -> Unit, save: (Bitmap) -> Unit) {
    var zoom by remember(photo) { mutableFloatStateOf(1f) }
    var offset by remember(photo) { mutableStateOf(Offset.Zero) }
    var side by remember { mutableFloatStateOf(1f) }
    fun constrain(value: Offset, scale: Float): Offset {
        val base = maxOf(side / photo.width, side / photo.height) * scale
        val x = abs(photo.width * base - side) / 2
        val y = abs(photo.height * base - side) / 2
        return Offset(value.x.coerceIn(-x, x), value.y.coerceIn(-y, y))
    }
    fun destination(size: Float): RectF {
        val scale = maxOf(size / photo.width, size / photo.height) * zoom
        val x = (size - photo.width * scale) / 2 + offset.x * size / side
        val y = (size - photo.height * scale) / 2 + offset.y * size / side
        return RectF(x, y, x + photo.width * scale, y + photo.height * scale)
    }
    Column(Modifier.fillMaxSize().systemBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = cancel, enabled = !busy) { Text(L("Cancel"), color = Color.White) }
            Text(L("Adjust profile picture"), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
            TextButton(onClick = {
                val bitmap = Bitmap.createBitmap(512, 512, Bitmap.Config.ARGB_8888)
                AndroidCanvas(bitmap).apply {
                    drawColor(android.graphics.Color.BLACK)
                    drawBitmap(photo, null, destination(512f), Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
                }
                save(bitmap)
            }, enabled = !busy) { Text(L("Save"), color = Color.White) }
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            val stage = minOf(maxWidth - 32.dp, maxHeight - 16.dp, 440.dp).coerceAtLeast(1.dp)
            Canvas(Modifier.size(stage).onSizeChanged { side = it.width.toFloat(); offset = constrain(offset, zoom) }
                .pointerInput(photo, busy) { if (!busy) detectTransformGestures { _, pan, scale, _ ->
                    zoom = (zoom * scale).coerceIn(0.25f, 5f)
                    offset = constrain(offset + pan, zoom)
                } }) {
                drawIntoCanvas { canvas ->
                    canvas.nativeCanvas.apply {
                        val checkpoint = save()
                        clipRect(0f, 0f, size.width, size.height)
                        drawBitmap(photo, null, destination(size.width), Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
                        restoreToCount(checkpoint)
                    }
                }
                val path = androidx.compose.ui.graphics.Path().apply {
                    fillType = androidx.compose.ui.graphics.PathFillType.EvenOdd
                    addRect(androidx.compose.ui.geometry.Rect(Offset.Zero, size))
                    addOval(androidx.compose.ui.geometry.Rect(Offset.Zero, size))
                }
                drawPath(path, Color.Black.copy(alpha = 0.5f))
                drawCircle(Color.White.copy(alpha = 0.8f), style = androidx.compose.ui.graphics.drawscope.Stroke(1.dp.toPx()))
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(L("Zoom"))
            Slider(value = zoom, onValueChange = { zoom = it; offset = constrain(offset, zoom) }, valueRange = 0.25f..5f, enabled = !busy, modifier = Modifier.weight(1f).padding(start = 12.dp))
        }
        if (failure.isNotEmpty()) Text(failure, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp))
        if (busy) CircularProgressIndicator(Modifier.padding(12.dp), color = Color.White)
    }
}
