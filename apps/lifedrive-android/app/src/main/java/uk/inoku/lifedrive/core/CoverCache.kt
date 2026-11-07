package uk.inoku.lifedrive.core

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import java.io.ByteArrayOutputStream
import java.io.File

/** The longest edge a cover needs: covers show at thumbnail size, so a larger source is sampled down as it decodes. */
const val COVER_MAX_EDGE = 480

/** Read the source's bounds first, then decode it no larger than [maxEdge] allows. */
internal fun decodeSampled(maxEdge: Int, decode: (BitmapFactory.Options) -> Bitmap?): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    decode(bounds)
    return decode(BitmapFactory.Options().apply { inSampleSize = maxOf(1, maxOf(bounds.outWidth, bounds.outHeight) / maxEdge) })
}

/** Disposable previews; the identity and immutable content ID isolate each entry. */
object CoverCache {
    @Volatile var generation = 0L
        private set

    @Synchronized fun clear(context: Context): Boolean {
        generation++
        memory.evictAll()
        originals.clear()
        return File(context.filesDir, "covers").let { !it.exists() || it.deleteRecursively() }
    }

    private val memory = object : LruCache<String, Bitmap>(16 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private val originals = mutableSetOf<String>()
    private fun key(scope: String, item: DriveObject) = "$scope:${hex(sha("${item.area}:${item.readPath}:${item.cid}".toByteArray()))}"
    // Keep the bounded thumbnail store alongside the saved listing. Android may
    // aggressively evict cacheDir between launches on a nearly full device.
    private fun directory(context: Context, scope: String) = File(context.filesDir, "covers/$scope")
    private fun file(context: Context, scope: String, item: DriveObject) = File(directory(context, scope), key(scope, item).substringAfter(':'))

    // Called on Dispatchers.IO. A file without a content ID cannot safely be reused.
    @Synchronized fun load(context: Context, scope: String, item: DriveObject): Bitmap? {
        if (item.cid.isEmpty()) return null
        val key = key(scope, item)
        memory.get(key)?.let { return it }
        return runCatching {
            if (item.network) {
                val bytes = NetworkContentCache.preview(context, NetworkContentCache.key(scope, item)) ?: return@runCatching null
                return@runCatching decodeSampled(COVER_MAX_EDGE) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, it) }?.also { memory.put(key, it) }
            }
            val stored = file(context, scope, item)
            if (!stored.isFile || stored.length() > 2 * 1024 * 1024) return@runCatching null
            decodeSampled(COVER_MAX_EDGE) { BitmapFactory.decodeFile(stored.path, it) }?.also {
                memory.put(key, it)
                stored.setLastModified(System.currentTimeMillis())
            }
        }.getOrNull()
    }

    @Synchronized fun loadOriginal(context: Context, scope: String, item: DriveObject): Bitmap? =
        if (key(scope, item) in originals) load(context, scope, item) else null

    @Synchronized fun save(context: Context, scope: String, item: DriveObject, image: Bitmap, expectedGeneration: Long = generation, original: Boolean = false) {
        if (item.cid.isEmpty() || expectedGeneration != generation) return
        val key = key(scope, item)
        if (!original && key in originals && load(context, scope, item) != null) return
        if (original) originals += key
        memory.put(key, image)
        if (item.network) {
            runCatching {
                val bytes = ByteArrayOutputStream().also { check(image.compress(Bitmap.CompressFormat.JPEG, 80, it)) }.toByteArray()
                NetworkContentCache.savePreview(context, NetworkContentCache.key(scope, item), bytes, NetworkContentCache.generation)
            }
            return
        }
        runCatching {
            val directory = directory(context, scope).apply { mkdirs() }
            val temporary = File.createTempFile(".cover-", ".png", directory)
            try {
                temporary.outputStream().use { check(image.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                check(temporary.renameTo(file(context, scope, item)))
            } finally { temporary.delete() }
            val covers = directory.listFiles().orEmpty().filter { !it.name.startsWith('.') }.sortedBy { it.lastModified() }
            var bytes = covers.sumOf { it.length() }
            for (old in covers) {
                if (bytes <= 64 * 1024 * 1024L) break
                val length = old.length()
                if (old.delete()) bytes -= length
            }
        }
    }

    @Synchronized fun forget(context: Context, scope: String) {
        memory.snapshot().keys.filter { it.startsWith("$scope:") }.forEach(memory::remove)
        originals.removeAll { it.startsWith("$scope:") }
        directory(context, scope).deleteRecursively()
    }
}
