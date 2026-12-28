package uk.inoku.lifedrive.core

import android.content.Context
import kotlinx.coroutines.sync.Mutex
import java.io.File
import java.util.concurrent.ConcurrentHashMap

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

    private val retained = ConcurrentHashMap<Any, Set<File>>()
    /** Files an open gallery has prepared; the shared cache sweep skips them until released. */
    fun retain(owner: Any, files: Set<File>) { retained[owner] = files }
    fun release(owner: Any) { retained.remove(owner) }
    fun retained(): Set<File> = retained.values.flatten().toSet()
}
