package uk.inoku.lifedrive.ui

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaDataSource
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.ProxyFileDescriptorCallback
import android.os.storage.StorageManager
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.view.Gravity
import android.view.TextureView
import android.widget.ImageView
import android.widget.ProgressBar
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.util.VLCVideoLayout
import uk.inoku.lifedrive.core.L
import java.io.File
import java.io.IOException
import kotlin.math.roundToInt

/** One libVLC per process: it loads its modules once, and each player on it is cheap. */
private object Vlc {
    @Volatile private var instance: LibVLC? = null
    fun get(context: Context): LibVLC = instance ?: synchronized(this) {
        instance ?: LibVLC(context.applicationContext).also { instance = it }
    }
}

/**
 * Plays the containers Android's own player has no demuxer for (see [uk.inoku.lifedrive.core.playsWithVlc])
 * with libVLC, as VLCVideoView does on iOS. A streamed video is read through the same range
 * source the built-in player uses, handed to libVLC as a seekable file descriptor, so the
 * node's bytes still arrive in bounded, cached reads and a seek fetches only what it needs.
 */
internal class VlcVideoPlayer private constructor(
    context: Context,
    private val source: MediaDataSource?,
    file: File?,
    poster: Bitmap?,
    failure: (String) -> Unit,
    private val onLoaded: () -> Unit,
    private val onPreparing: (Boolean) -> Unit,
) : PlaybackView(context) {
    /** Streams [source], which this player closes when it is released. */
    constructor(context: Context, source: MediaDataSource, poster: Bitmap?, failure: (String) -> Unit,
                onLoaded: () -> Unit, onPreparing: (Boolean) -> Unit) : this(context, source, null, poster, failure, onLoaded, onPreparing)
    /** Plays a complete copy already on this phone. */
    constructor(context: Context, file: File, poster: Bitmap?, failure: (String) -> Unit,
                onLoaded: () -> Unit, onPreparing: (Boolean) -> Unit) : this(context, null, file, poster, failure, onLoaded, onPreparing)

    private val player = MediaPlayer(Vlc.get(context))
    private val layout = VLCVideoLayout(context)
    private val main = Handler(Looper.getMainLooper())
    private var descriptor: ParcelFileDescriptor? = null
    // Kept here because the player's media getter retains the media on every read.
    private var hasMedia = false
    private var viewsAttached = false
    private var started = false
    private var released = false
    private var preparing = true
    private var buffering = false
    private var ended = false
    private var wantsPlayback = true
    @Volatile private var reading = false
    private val spinner = ProgressBar(context).apply {
        isIndeterminate = true
        indeterminateTintList = android.content.res.ColorStateList.valueOf(android.graphics.Color.WHITE)
        contentDescription = L("Loading video")
    }
    // The poster covers the video until libVLC has an output to draw into.
    private val posterView = poster?.let { ImageView(context).apply { setImageBitmap(it); scaleType = ImageView.ScaleType.FIT_CENTER } }
    private val showReadSpinner = Runnable { reading = true; updateSpinner() }
    private val hideReadSpinner = Runnable { reading = false; updateSpinner() }

    init {
        addView(layout, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER))
        posterView?.let { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER)) }
        val spinnerSize = (48 * resources.displayMetrics.density).roundToInt()
        addView(spinner, LayoutParams(spinnerSize, spinnerSize, Gravity.CENTER))
        val failed = if (file != null) L("This media could not be played.")
            else L("This video could not be loaded from your node. Check the connection, or download it and open it in a compatible player.")
        player.setEventListener { event ->
            when (event.type) {
                MediaPlayer.Event.Buffering -> buffering = event.buffering < 100f
                // Playing is the loaded signal; preparation ends with it.
                MediaPlayer.Event.Playing -> { wantsPlayback = true; if (preparing) { preparing = false; onLoaded() } }
                MediaPlayer.Event.Paused, MediaPlayer.Event.Stopped -> wantsPlayback = false
                MediaPlayer.Event.Vout -> if (event.voutCount > 0) posterView?.visibility = GONE
                MediaPlayer.Event.EndReached -> { ended = true; wantsPlayback = false; buffering = false }
                MediaPlayer.Event.EncounteredError -> { preparing = false; wantsPlayback = false; buffering = false; failure(failed) }
            }
            updateSpinner()
        }
        try {
            val vlc = Vlc.get(context)
            val media = if (file != null) Media(vlc, file.absolutePath) else Media(vlc, open(source!!).fileDescriptor)
            player.media = media
            media.release() // The player keeps its own reference.
            hasMedia = true
        } catch (e: Exception) {
            preparing = false; wantsPlayback = false
            failure(e.message ?: L("Playback could not start"))
        }
        updateSpinner()
    }

    /** A seekable descriptor whose reads are served from [source] on a thread of their own. */
    private fun open(source: MediaDataSource): ParcelFileDescriptor {
        val thread = HandlerThread("LePanVlcRead").apply { start() }
        val reads = object : ProxyFileDescriptorCallback() {
            override fun onGetSize() = source.size
            override fun onRead(offset: Long, size: Int, data: ByteArray): Int {
                main.removeCallbacks(hideReadSpinner)
                main.postDelayed(showReadSpinner, 300)
                try {
                    // A short read would be taken as the end of the file, so fill the request
                    // across the source's range boundaries.
                    var filled = 0
                    while (filled < size) {
                        val count = source.readAt(offset + filled, data, filled, size - filled)
                        if (count <= 0) break
                        filled += count
                    }
                    return filled
                } catch (e: IOException) {
                    throw ErrnoException("read", OsConstants.EIO)
                } finally {
                    main.removeCallbacks(showReadSpinner)
                    if (reading) main.post(hideReadSpinner)
                }
            }
            override fun onRelease() { thread.quitSafely() }
        }
        try {
            return context.getSystemService(StorageManager::class.java)
                .openProxyFileDescriptor(ParcelFileDescriptor.MODE_READ_ONLY, reads, Handler(thread.looper))
                .also { descriptor = it }
        } catch (e: Exception) { thread.quitSafely(); throw e }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (released || viewsAttached || !hasMedia) return
        player.attachViews(layout, null, false, true) // A texture moves with a dragged pager page.
        // On some phones (Pixel 10a) libVLC draws with zero alpha. An opaque texture copies that alpha into
        // the see-through viewer window, showing the screen behind it; blended, the backdrop stays.
        layout.findViewById<TextureView>(org.videolan.R.id.texture_video).isOpaque = false
        viewsAttached = true
        if (!started) { started = true; player.play() }
    }

    override fun onDetachedFromWindow() {
        if (viewsAttached) { player.detachViews(); viewsAttached = false }
        super.onDetachedFromWindow()
    }

    private fun updateSpinner() {
        keepScreenOn = !released && hasMedia && wantsPlayback
        val waiting = !released && (preparing || (wantsPlayback && (buffering || reading)))
        spinner.visibility = if (waiting) VISIBLE else GONE
        onPreparing(waiting)
    }

    override fun release() {
        if (released) return
        released = true
        main.removeCallbacksAndMessages(null)
        player.setEventListener(null)
        source?.close() // Cancel node reads first, so stopping libVLC does not wait on them.
        if (viewsAttached) { player.detachViews(); viewsAttached = false }
        updateSpinner()
        val descriptor = descriptor
        // Stopping joins libVLC's input thread; keep that wait off the main thread.
        Thread({ player.stop(); player.release(); runCatching { descriptor?.close() } }, "LePanVlcRelease").start()
    }

    override fun start() {
        if (released || !hasMedia) return
        wantsPlayback = true
        if (ended) {
            // An ended input cannot resume: stop it and play again from the start. libVLC
            // reads a duplicate of the descriptor, which shares its offset, so rewind it too.
            ended = false
            player.stop()
            descriptor?.let { Os.lseek(it.fileDescriptor, 0, OsConstants.SEEK_SET) }
        }
        player.play()
        updateSpinner()
    }
    override fun pause() { if (!released) { wantsPlayback = false; player.pause(); updateSpinner() } }
    override fun getDuration() = if (released) 0 else player.length.coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
    override fun getCurrentPosition() = if (released) 0 else player.time.coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
    override fun seekTo(pos: Int) { if (!released && player.isSeekable) player.setTime(pos.toLong()) }
    override fun isPlaying() = !released && player.isPlaying
}
