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

internal class SharedRangeSource(private val share: SharedMedia, private val item: DriveObject) : MediaDataSource() {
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

internal class SharedNativePlayer(context: Context, share: SharedMedia, item: DriveObject, failure: (String) -> Unit, private val preparation: (Boolean) -> Unit) : FrameLayout(context), MediaController.MediaPlayerControl {
    private val source = SharedRangeSource(share, item)
    private val player = MediaPlayer()
    private val surface = SurfaceView(context)
    private val controls = MediaController(context)
    private var ready = false
    private var released = false
    private var videoWidth = 0
    private var videoHeight = 0
    init {
        keepScreenOn = true
        preparation(true)
        addView(surface, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER))
        controls.setMediaPlayer(this); controls.setAnchorView(this)
        setOnClickListener { controls.show(3000) }
        surface.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) { if (!released) player.setDisplay(holder) }
            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
            override fun surfaceDestroyed(holder: SurfaceHolder) { if (!released) player.setDisplay(null) }
        })
        player.setOnPreparedListener { ready = true; preparation(false); start(); controls.show(2000) }
        player.setOnCompletionListener { keepScreenOn = false }
        player.setOnInfoListener { _, what, _ ->
            if(what==MediaPlayer.MEDIA_INFO_BUFFERING_START)preparation(true)
            if(what==MediaPlayer.MEDIA_INFO_BUFFERING_END || what==MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START)preparation(false)
            false
        }
        player.setOnVideoSizeChangedListener { _, w, h -> post {
            if (w > 0 && h > 0) { videoWidth = w; videoHeight = h; requestLayout() }
        } }
        player.setOnErrorListener { _, _, _ -> keepScreenOn = false; preparation(false);if (!released) failure(L("This media could not be played.")); true }
        try { player.setDataSource(source); player.prepareAsync() }
        catch (_: Exception) { keepScreenOn = false; preparation(false);failure(L("This media could not be played.")) }
    }
    // Fit on every measure, as StreamPlayer does, so a rotation that now keeps this
    // view re-fits the film to the new screen instead of keeping the old size.
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        if (videoWidth <= 0 || videoHeight <= 0 || measuredWidth <= 0 || measuredHeight <= 0) return
        val scale = minOf(measuredWidth.toFloat() / videoWidth, measuredHeight.toFloat() / videoHeight)
        surface.measure(
            MeasureSpec.makeMeasureSpec((videoWidth * scale).toInt().coerceIn(1, measuredWidth), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec((videoHeight * scale).toInt().coerceIn(1, measuredHeight), MeasureSpec.EXACTLY)
        )
    }
    fun close() { if (released) return; released = true; keepScreenOn = false; controls.hide(); source.close(); player.release() }
    override fun start() { if (ready && !released) { player.start(); keepScreenOn = true } }
    override fun pause() { if (ready && !released) { player.pause(); keepScreenOn = false } }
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
