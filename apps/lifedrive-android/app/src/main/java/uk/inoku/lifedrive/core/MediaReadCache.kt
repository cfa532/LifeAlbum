package uk.inoku.lifedrive.core

import android.content.Context
import kotlinx.coroutines.sync.Mutex
import java.io.File

/** A preview that had to read the original leaves it for the full-image viewer. */
object MediaLocalFiles {
    @Volatile var generation = 0L
        private set

    /** Only disposable viewer data. Upload staging and export copies live elsewhere. */
    fun clear(context: Context): Boolean {
        generation++
        val roots = context.cacheDir.listFiles() ?: return false
        return roots.filter { it.isDirectory && (it.name.startsWith("drive-") || it.name.startsWith("video-")) }
            .map { it.deleteRecursively() }.all { it }
    }

    private val locks = Array(64) { Mutex() }
    private fun key(item: DriveObject) = hex(sha("${item.area}:${item.readPath}:${item.cid}".toByteArray()))
    fun file(context: Context, identity: Credential, item: DriveObject) =
        if (item.network) File(NetworkContentCache.downloads(context, identity.scope), "${NetworkContentCache.driveFolder(item.driveID)}/${key(item)}/${validName(item.name)}")
        else File(context.cacheDir, "drive-${identity.scope}/${key(item)}/${validName(item.name)}")
    fun lock(identity: Credential, item: DriveObject) =
        locks[((identity.scope + key(item)).hashCode() and Int.MAX_VALUE) % locks.size]

    fun prune(context: Context, identity: Credential, keep: File, retained: Set<File> = emptySet()) {
        val files = File(context.cacheDir, "drive-${identity.scope}").listFiles().orEmpty()
            .flatMap { it.listFiles().orEmpty().filter { file -> file.isFile && !file.name.startsWith('.') } }
            .sortedBy { it.lastModified() }
        var bytes = files.sumOf { it.length() }
        for (file in files) {
            if (bytes <= 512L * 1024 * 1024) break
            if (file == keep || file in retained) continue
            val length = file.length()
            if (file.delete()) bytes -= length
        }
    }
}
