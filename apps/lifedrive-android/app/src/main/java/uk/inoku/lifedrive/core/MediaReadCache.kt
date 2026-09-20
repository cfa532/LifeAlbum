package uk.inoku.lifedrive.core

import android.content.Context
import kotlinx.coroutines.sync.Mutex
import java.io.File

/** A preview that had to read the original leaves it for the full-image viewer. */
object MediaLocalFiles {
    private val locks = Array(64) { Mutex() }
    private fun key(item: DriveObject) = hex(sha("${item.area}:${item.readPath}:${item.cid}".toByteArray()))
    fun file(context: Context, identity: Credential, item: DriveObject) =
        File(context.cacheDir, "drive-${identity.scope}/${key(item)}/${validName(item.name)}")
    fun lock(identity: Credential, item: DriveObject) =
        locks[((identity.scope + key(item)).hashCode() and Int.MAX_VALUE) % locks.size]

    fun prune(context: Context, identity: Credential, keep: File) {
        val files = File(context.cacheDir, "drive-${identity.scope}").listFiles().orEmpty()
            .flatMap { it.listFiles().orEmpty().filter { file -> file.isFile && !file.name.startsWith('.') } }
            .sortedBy { it.lastModified() }
        var bytes = files.sumOf { it.length() }
        for (file in files) {
            if (bytes <= 512L * 1024 * 1024) break
            if (file == keep) continue
            val length = file.length()
            if (file.delete()) bytes -= length
        }
    }
}
