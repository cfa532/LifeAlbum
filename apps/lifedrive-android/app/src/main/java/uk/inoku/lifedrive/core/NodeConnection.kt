package uk.inoku.lifedrive.core

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlin.coroutines.CoroutineContext

/** Reachability of the paired node, independent of sign-in and file errors. */
object NodeConnection {
    var offline by mutableStateOf(false); private set
    private val worker = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    // Written only on the main thread, but read by requests on any thread: a request must never
    // wait for the main thread. Video reads run on a media binder thread while the main thread sits
    // in a synchronous MediaPlayer call that is itself waiting on that read, so a request that
    // suspended here for the main thread could never be answered and the screen froze for good.
    @Volatile private var identity = ""
    @Volatile private var generation = 0L
    @Volatile private var replies = 0L
    private var nextCheck = 0L
    private var failedChecks = 0
    private var probe: (suspend () -> Unit)? = null
    private var pending: Deferred<Unit>? = null
    private var timer: Job? = null
    // Whether the app is in front, and how many times it has left: together they tell a read
    // whether the app went away while it was running. Read by requests on any thread.
    private val front = MutableStateFlow(false)
    @Volatile private var departures = 0L
    private val active get() = front.value
    var recovered: (() -> Unit)? = null

    /** Marks a WorkManager job's requests. Android lets that work run behind the app, so its
     *  failures are real and its own retry rules handle them. */
    object BackgroundWork : CoroutineContext.Element, CoroutineContext.Key<BackgroundWork> {
        override val key: CoroutineContext.Key<*> get() = this
    }

    // Lifecycle methods are called by AppModel on the main thread.
    fun configure(scope: String, ping: suspend () -> Unit) {
        if (identity == scope) { probe = ping; return }
        reset(); identity = scope; probe = ping
        worker.launch { check() }
    }
    fun reset() {
        generation++; pending?.cancel(); pending = null; timer?.cancel()
        identity = ""; probe = null; offline = false; nextCheck = 0; failedChecks = 0
    }
    /** Returning to the front verifies the connection at once, whether or not it was Offline: a
     *  stopped app's sockets may be gone, and the screens that reload on return should find either a
     *  connection the check just re-made (a failed probe retires the address, so the second attempt
     *  rediscovers the node) or the Offline row -- never an error about a connection lost while the
     *  app was away. */
    fun setActive(value: Boolean) {
        if (active && !value) departures++
        front.value = value
        timer?.cancel()
        if (!value) return
        nextCheck = 0; failedChecks = 0
        worker.launch { check() }
    }
    // Fire and forget: the state it updates lives on the main thread, but the caller is a request.
    fun responded(scope: String) {
        worker.launch {
            if (identity.isEmpty() || scope != identity) return@launch
            replies++
            val wasOffline = offline
            offline = false; timer?.cancel()
            nextCheck = 0; failedChecks = 0
            if (wasOffline) recovered?.invoke()
        }
    }
    private fun schedule() {
        timer?.cancel()
        if (!active || !offline || identity.isEmpty()) return
        timer = worker.launch {
            delay((nextCheck - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0))
            check()
        }
    }
    suspend fun check(attempts: Int = 2): Unit = withContext(Dispatchers.Main.immediate) {
        pending?.let { it.await(); return@withContext }
        val action = probe ?: return@withContext
        val run = generation; val before = replies; val expected = identity
        val task = worker.async(start = CoroutineStart.LAZY) {
            var reached = false
            for (attempt in 0 until attempts) {
                try {
                    if (attempt > 0) delay(2000)
                    action(); reached = true; break
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) { }
            }
            if (run == generation) {
                if (reached) responded(expected) else if (before == replies) {
                    offline = true
                    // 15 s, doubling to 5 min. Only a check that was due counts, so a burst of
                    // failing requests cannot push the next one out.
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (now >= nextCheck) {
                        failedChecks++
                        nextCheck = now + minOf(300_000L, 15_000L shl (failedChecks - 1).coerceIn(0, 5))
                    }
                }
                pending = null; schedule()
            }
        }
        pending = task; task.start(); task.await()
    }
    /** Whether [error] is a lost connection to a node that has now also failed a check. A request
     *  does not wait for that check (see [request]), so whoever is deciding what to tell the person
     *  waits for it here. */
    suspend fun offlineExplains(error: Exception): Boolean = connectionFailure(error) && withContext(Dispatchers.Main.immediate) {
        if (!offline) check(1)
        offline
    }
    /** Every read of the node goes through here, so this is where a read survives the app
     *  leaving the screen. One begun in front that fails after the app left (the network is cut
     *  for a stopped app sooner or later) is not the node's doing and does not reach the person:
     *  it runs again as soon as the app is back, and a screen awaiting it gets its answer later.
     *  Writes keep their own rules, and so does background work. */
    suspend fun <T> request(scope: String, replayable: Boolean, action: suspend () -> T): T {
        if (!replayable || !active || currentCoroutineContext()[BackgroundWork] != null) return send(scope, replayable, action)
        while (true) {
            val departed = departures
            try { return send(scope, true, action) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (departures == departed) throw e
                front.first { it }
            }
        }
    }
    private suspend fun <T> send(scope: String, replayable: Boolean, action: suspend () -> T): T {
        val run = generation; val before = replies
        try {
            return action().also { if (run == generation) responded(scope) }
        } catch (e: CancellationException) { throw e }
        catch (error: Exception) {
            if (!connectionFailure(error) || !(run == generation && scope == identity)) throw error
            if (replayable) {
                delay(2000)
                if (run != generation) throw CancellationException()
                try { return action().also { if (run == generation) responded(scope) } }
                catch (e: CancellationException) { throw e }
                catch (e: Exception) { if (!connectionFailure(e)) throw e }
            }
            // The probe's answer only updates the offline state, so the failure is not held for it.
            if (run == generation && before == replies) worker.launch { check(1) }
            throw error
        }
    }
    fun connectionFailure(error: Exception) = error is java.net.SocketException || error is java.net.SocketTimeoutException ||
        error is java.net.UnknownHostException || error is java.io.EOFException || error.message == L("Your node could not be reached.")
    /** A catalog change may go again after a lost connection when it names its operation: the node
     *  keeps a receipt per operation_id and answers a repeat with the first result, even when the
     *  first attempt did land and only its reply was lost. Without an ID the node would use each
     *  attempt's nonce, and the change would simply run twice. A network folder import and a video
     *  conversion are the same: the node hands a repeat the job its operation_id already started. */
    fun repeatableChange(op: String, values: Map<String, String>) =
        op in setOf("folder_create", "object_move", "object_copy", "backup_copy_to_files", "object_trash", "trash_restore", "object_purge",
            "network.import_folder", "video.convert") && "operation_id" in values
    fun readOnly(op: String) = op in setOf("identity.get", "content.state", "drive_list", "trash_list", "drive_search", "health", "profile_get",
        "storage_get", "devices.list", "household.members", "share_list", "share_status", "pending_list", "file_read", "file_get_info", "file.ticket", "access_check", "upload_status",
        "video_poster", "network.list", "network.browse", "network.read", "network.preview", "network.previews", "network.discover", "network.shares", "thumbnails",
        "video.convert_failures", "chat.deletions")
}
