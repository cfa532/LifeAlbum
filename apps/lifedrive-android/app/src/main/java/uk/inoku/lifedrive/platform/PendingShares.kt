package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import uk.inoku.lifedrive.core.Credential
import uk.inoku.lifedrive.core.b64
import uk.inoku.lifedrive.core.randomBytes
import uk.inoku.lifedrive.core.validName
import java.io.File

/**
 * What other apps shared while this phone was not paired, mirroring the iOS
 * share inbox: the bytes are taken while the share grant is still open, and
 * the files join the ordinary upload queue once an identity exists.
 */
object PendingShares {
    private fun root(context: Context) = File(context.filesDir, "pending-shares")
    private fun index(context: Context) = File(root(context), "index.json")

    data class Record(val id: String, val folder: String, val name: String)

    private fun read(context: Context): List<Record> = runCatching {
        val array = JSONArray(index(context).readText())
        (0 until array.length()).map { i ->
            val entry = array.getJSONObject(i)
            Record(entry.getString("id"), entry.getString("folder"), entry.getString("name"))
        }
    }.getOrDefault(emptyList())

    private fun write(context: Context, records: List<Record>) {
        root(context).mkdirs()
        index(context).writeText(JSONArray().apply {
            records.forEach { put(JSONObject().put("id", it.id).put("folder", it.folder).put("name", it.name)) }
        }.toString())
    }

    private fun file(context: Context, record: Record) = File(File(root(context), record.id), record.name)

    /** Copies what was shared before anything is said about uploading it. */
    suspend fun store(context: Context, uris: List<Uri>, folder: String): Int = withContext(Dispatchers.IO) {
        var stored = 0
        val records = read(context).toMutableList()
        for (uri in uris) {
            var displayed = uri.lastPathSegment?.substringAfterLast('/').orEmpty()
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst() && !it.isNull(0)) displayed = it.getString(0)
            }
            val name = try { validName(displayed) } catch (_: Exception) { "" }.ifEmpty { "File" }
            val record = Record(b64(randomBytes(16)), folder, name)
            val directory = File(root(context), record.id)
            directory.mkdirs()
            try {
                val partial = File(directory, ".copying")
                context.contentResolver.openInputStream(uri)?.use { input ->
                    partial.outputStream().use { output -> input.copyTo(output) }
                } ?: error(L("The shared file could not be opened"))
                check(partial.renameTo(File(directory, record.name))) { L("Could not keep the shared file") }
                records.add(record)
                stored++
            } catch (e: Exception) {
                directory.deleteRecursively()
            }
        }
        write(context, records)
        stored
    }

    /** Moves what arrived while unpaired into the upload queue. Returns how many were queued. */
    suspend fun drain(context: Context, credential: Credential): Int = withContext(Dispatchers.IO) {
        var queued = 0
        for (record in read(context)) {
            val source = file(context, record)
            if (!source.exists()) {
                remove(context, record)
                continue
            }
            try {
                Uploads.add(context, credential,
                    listOf(FileProvider.getUriForFile(context, "${context.packageName}.exports", source)),
                    record.folder)
                remove(context, record)
                queued++
            } catch (_: Exception) {
                // A staged copy failed to queue; keep it for the next open.
            }
        }
        queued
    }

    private fun remove(context: Context, record: Record) {
        File(root(context), record.id).deleteRecursively()
        write(context, read(context).filterNot { it.id == record.id })
    }
}
