package uk.inoku.lifedrive.core

import androidx.compose.runtime.*
import kotlinx.coroutines.*

/** Reachability of the paired node, independent of sign-in and file errors. */
object NodeConnection {
    var offline by mutableStateOf(false); private set
    private val worker = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var identity = ""
    private var generation = 0L
    private var replies = 0L
    private var nextCheck = 0L
    private var probe: (suspend () -> Unit)? = null
    private var pending: Deferred<Unit>? = null
    private var timer: Job? = null
    private var active = false
    var recovered: (() -> Unit)? = null

    // Lifecycle methods are called by AppModel on the main thread.
    fun configure(scope: String, ping: suspend () -> Unit) {
        if (identity == scope) { probe = ping; return }
        reset(); identity = scope; probe = ping
        worker.launch { check() }
    }
    fun reset() {
        generation++; pending?.cancel(); pending = null; timer?.cancel()
        identity = ""; probe = null; offline = false; nextCheck = 0
    }
    fun setActive(value: Boolean) { active = value; schedule() }
    suspend fun responded(scope: String) = withContext(Dispatchers.Main.immediate) {
        if (identity.isEmpty() || scope != identity) return@withContext
        replies++
        val wasOffline = offline
        offline = false; timer?.cancel()
        if (wasOffline) recovered?.invoke()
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
                if (reached) responded(expected) else if (before == replies) offline = true
                nextCheck = android.os.SystemClock.elapsedRealtime() + 300_000
                pending = null; schedule()
            }
        }
        pending = task; task.start(); task.await()
    }
    suspend fun <T> request(scope: String, readOnly: Boolean, action: suspend () -> T): T {
        val (run, before) = withContext(Dispatchers.Main.immediate) { generation to replies }
        try {
            return action().also { if (withContext(Dispatchers.Main.immediate) { run == generation }) responded(scope) }
        } catch (e: CancellationException) { throw e }
        catch (error: Exception) {
            if (!connectionFailure(error) || !withContext(Dispatchers.Main.immediate) { run == generation && scope == identity }) throw error
            if (readOnly) {
                delay(2000)
                if (!withContext(Dispatchers.Main.immediate) { run == generation }) throw CancellationException()
                try { return action().also { if (withContext(Dispatchers.Main.immediate) { run == generation }) responded(scope) } }
                catch (e: CancellationException) { throw e }
                catch (e: Exception) { if (!connectionFailure(e)) throw e }
            }
            if (withContext(Dispatchers.Main.immediate) { run == generation && before == replies }) check(1)
            throw error
        }
    }
    fun connectionFailure(error: Exception) = error is java.net.SocketException || error is java.net.SocketTimeoutException ||
        error is java.net.UnknownHostException || error is java.io.EOFException || error.message == L("Your node could not be reached.")
    fun readOnly(op: String) = op in setOf("identity.get", "content.state", "drive_list", "trash_list", "drive_search", "health", "profile_get",
        "storage_get", "devices.list", "household.members", "share_list", "pending_list", "file_read", "file.ticket", "access_check", "upload_status")
}
