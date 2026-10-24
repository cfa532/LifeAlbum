package uk.inoku.lifedrive.ui

import android.content.Context
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.widget.FrameLayout
import android.widget.MediaController
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*
import java.io.IOException

private class SharedRangeSource(private val share: SharedMedia, private val item: DriveObject) : MediaDataSource() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val pieces = LinkedHashMap<Long, ByteArray>(6, .75f, true)
    @Volatile private var closed = false
    override fun getSize() = item.size
    @Synchronized override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (closed || position >= item.size) return -1
        try {
            val start = position / (1024 * 1024) * (1024 * 1024)
            val bytes = pieces[start] ?: runBlocking {
                scope.async { withTimeout(60000) { share.read(item, start, minOf(1024 * 1024L, item.size - start).toInt()) } }.await()
            }.also { pieces[start] = it; while (pieces.size > 6) pieces.remove(pieces.keys.first()) }
            val index = (position - start).toInt()
            val length = minOf(size, bytes.size - index)
            if (length <= 0) return -1
            bytes.copyInto(buffer, offset, index, index + length)
            return length
        } catch (e: Exception) { throw IOException("Shared media read failed", e) }
    }
    override fun close() { closed = true; scope.cancel() }
}

internal class SharedNativePlayer(context: Context, share: SharedMedia, item: DriveObject, failure: (String) -> Unit) : FrameLayout(context), MediaController.MediaPlayerControl {
    private val source = SharedRangeSource(share, item)
    private val player = MediaPlayer()
    private val surface = SurfaceView(context)
    private val controls = MediaController(context)
    private var ready = false
    private var released = false
    init {
        addView(surface, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER))
        controls.setMediaPlayer(this); controls.setAnchorView(this)
        setOnClickListener { controls.show(3000) }
        surface.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) { if (!released) player.setDisplay(holder) }
            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
            override fun surfaceDestroyed(holder: SurfaceHolder) { if (!released) player.setDisplay(null) }
        })
        player.setOnPreparedListener { ready = true; it.start(); controls.show(2000) }
        player.setOnVideoSizeChangedListener { _, w, h -> post {
            if (w > 0 && h > 0 && width > 0 && height > 0) {
                val scale = minOf(width.toFloat() / w, height.toFloat() / h)
                surface.layoutParams = LayoutParams((w * scale).toInt().coerceAtLeast(1), (h * scale).toInt().coerceAtLeast(1), Gravity.CENTER)
            }
        } }
        player.setOnErrorListener { _, _, _ -> if (!released) failure(L("This media could not be played.")); true }
        try { player.setDataSource(source); player.prepareAsync() }
        catch (_: Exception) { failure(L("This media could not be played.")) }
    }
    fun close() { if (released) return; released = true; controls.hide(); source.close(); player.release() }
    override fun start() { if (ready && !released) player.start() }
    override fun pause() { if (ready && !released) player.pause() }
    override fun getDuration() = if (ready && !released) player.duration else 0
    override fun getCurrentPosition() = if (ready && !released) player.currentPosition else 0
    override fun seekTo(position: Int) { if (ready && !released) player.seekTo(position) }
    override fun isPlaying() = ready && !released && player.isPlaying
    override fun getBufferPercentage() = 0
    override fun canPause() = true
    override fun canSeekBackward() = true
    override fun canSeekForward() = true
    override fun getAudioSessionId() = if (!released) player.audioSessionId else 0
}
