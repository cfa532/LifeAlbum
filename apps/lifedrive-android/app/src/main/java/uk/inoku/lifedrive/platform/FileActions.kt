package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.content.ClipData
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import java.io.File

fun shareText(context: Context, text: String) {
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), L("Share")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
fun exportUri(context: Context, file: File): Uri = FileProvider.getUriForFile(context, "${context.packageName}.exports", file)
fun shareAttachment(context: Context, file: File, mediaType: String) {
    val uri = exportUri(context, file)
    val intent = Intent(Intent.ACTION_SEND).setType(mediaType).putExtra(Intent.EXTRA_STREAM, uri)
        .apply { clipData = ClipData.newRawUri(file.name, uri) }.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(intent, L("Share {0}", file.name)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
suspend fun exportCopy(context: Context, file: File): File = withContext(Dispatchers.IO) {
    val dir = File(context.cacheDir, "exports/${b64(randomBytes(12))}").apply { mkdirs() }
    file.copyTo(File(dir, file.name))
}
suspend fun saveMedia(context: Context, item: DriveObject, client: DriveClient, progress: suspend (Long, Long) -> Unit) = withContext(Dispatchers.IO) {
    val type = item.mime
    val collection = if (type.startsWith("video/")) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    val values = ContentValues().apply {
        put(MediaStore.MediaColumns.DISPLAY_NAME, item.name); put(MediaStore.MediaColumns.MIME_TYPE, type)
        put(MediaStore.MediaColumns.RELATIVE_PATH, if (type.startsWith("video/")) "${Environment.DIRECTORY_MOVIES}/LifeDrive" else "${Environment.DIRECTORY_PICTURES}/LifeDrive")
        put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val uri = context.contentResolver.insert(collection, values) ?: error(L("Android could not create the photo or video"))
    try {
        // Pending MediaStore files survive cache trimming; publish only after
        // the complete download and remote content-version verification.
        context.contentResolver.openOutputStream(uri)?.use { client.downloadTo(item, it, progress) } ?: error(L("Android could not open the destination"))
        currentCoroutineContext().ensureActive()
        check(context.contentResolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null) == 1) { L("Android could not finish saving") }
    } catch (e: Exception) { context.contentResolver.delete(uri, null, null); throw e }
}
fun openExternal(context: Context, file: File, type: String) {
    context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(exportUri(context, file), type)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
}
fun validCID(cid: String): Boolean {
    val base58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    return when {
        cid.startsWith("Qm") -> cid.length == 46 && cid.all { it in base58 }
        cid.startsWith('b') -> cid.length in 10..128 && cid.drop(1).all { it in "abcdefghijklmnopqrstuvwxyz234567" }
        cid.startsWith('z') -> cid.length in 10..128 && cid.drop(1).all { it in base58 }
        else -> false
    }
}

/** A name miss and an unreadable/unsupported document are distinct outcomes. */
suspend fun contentMatch(model: AppModel, item: DriveObject, query: String): Boolean? = withContext(Dispatchers.IO) {
    if (item.folder || item.area == "backups" || item.size > 20 * 1024 * 1024) return@withContext null
    val extensions = setOf("txt", "md", "csv", "json", "xml", "html", "htm", "css", "js", "jsx", "ts", "tsx", "swift", "go", "py", "rb", "rs", "c", "h", "cpp", "hpp", "java", "kt", "sh", "sql", "toml", "svg", "srt", "vtt", "yaml", "yml", "log")
    val pdf = item.mime == "application/pdf" || item.name.endsWith(".pdf", true)
    if (!pdf && !item.mime.startsWith("text/") && item.name.substringAfterLast('.').lowercase() !in extensions) return@withContext null
    val file = model.localCopy(item)
    if (pdf) {
        if (Build.VERSION.SDK_INT < 35) return@withContext null
        val descriptor = android.os.ParcelFileDescriptor.open(file, android.os.ParcelFileDescriptor.MODE_READ_ONLY)
        android.graphics.pdf.PdfRenderer(descriptor).use { renderer ->
            var hasText = false
            repeat(renderer.pageCount) { index ->
                currentCoroutineContext().ensureActive()
                renderer.openPage(index).use { page ->
                    for (part in page.textContents) { if (part.text.isNotBlank()) hasText = true; if (part.text.contains(query, true)) return@withContext true }
                }
            }
            return@withContext if (hasText) false else null
        }
    }
    val bytes = file.readBytes()
    val utf16 = bytes.size >= 2 && ((bytes[0] == 0xff.toByte() && bytes[1] == 0xfe.toByte()) || (bytes[0] == 0xfe.toByte() && bytes[1] == 0xff.toByte()))
    val decoder = (if (utf16) Charsets.UTF_16 else Charsets.UTF_8).newDecoder()
    val text = runCatching { decoder.decode(java.nio.ByteBuffer.wrap(bytes)).toString() }.getOrNull() ?: return@withContext null
    if ('\u0000' in text) null else text.contains(query, true)
}
