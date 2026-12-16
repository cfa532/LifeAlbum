package uk.inoku.lifedrive.core

import android.content.Context
import java.net.URI
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel

/** Public discovery never receives a credential or a device signature. */
class NodeResolver(context: Context, private val node: String, private val initial: String = "") {
    private val prefs = context.getSharedPreferences("node-routes", Context.MODE_PRIVATE)
    init { watchNetwork(context.applicationContext) }
    suspend fun current(): String {
        val seen = generation
        val cached = prefs.getString(node, null)
        val work = synchronized(jobs) {
            // A saved route is the node's until a request through it fails (retire)
            // or the network changes; discovery runs only when there is none.
            if (cached != null) return cached
            jobs[node]?.takeIf { it.isActive } ?: discovery.async {
                // A discovery begun on the previous network must not supply a route.
                discover()?.also { if (seen == generation) prefs.edit().putString(node, it).apply() }
            }.also { jobs[node] = it }
        }
        val found = try { work.await() } catch (e: CancellationException) {
            // A network change cancels the shared discovery, not this caller.
            currentCoroutineContext().ensureActive()
            if (seen != generation) return current()
            throw e
        }
        if (seen != generation) return current()
        return found ?: error(L("Your node could not be reached."))
    }
    /** Whether [origin] is still the address in use: false once a request through it has failed or the network has changed. */
    fun holds(origin: String) = prefs.getString(node, null) == origin
    /** One try of a request at the node's address, which is given up if the connection fails, so
     *  that the next try looks the node up again instead of repeating a dead address. */
    suspend fun <T> attempt(action: suspend (String) -> T): T {
        val origin = current()
        try { return action(origin) }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { if (NodeConnection.connectionFailure(e)) retire(origin); throw e }
    }
    /** A slow failure must not erase a newer route another request has already found. */
    fun retire(failed: String? = null) {
        val saved = prefs.getString(node, null)
        if (failed != null && saved != null && saved != failed) return
        prefs.edit().remove(node).apply()
    }
    private suspend fun discover(): String? = supervisorScope {
        val results = Channel<String>(Channel.UNLIMITED)
        val tasks = mutableListOf<Job>()
        suspend fun probe(address: String) {
            try { if (Http.rpc(address, "GetVar", listOf("", "hostid"), 4000)?.toString() == node) results.send(address) }
            catch (e: CancellationException) { throw e } catch (_: Exception) { }
        }
        listOfNotNull(prefs.getString(node, null), initial.takeIf { valid(it) }).distinct().forEach { tasks += launch { probe(it) } }
        // Leither boot pages: setParam lists every node running the app. The
        // .cn name is served from the Shanghai mirror (ICP-filed domain), so a
        // mainland device need not reach AV1 for first-run discovery.
        listOf("http://drive.lepan.org", "http://drive.lepan.org.cn").forEach { page ->
            tasks += launch {
                try {
                    val html = Http.request(page, timeout = 8000, maxBytes = 2 * 1024 * 1024).toString(Charsets.UTF_8)
                    val candidates = Regex("\"([^\"\\s]+:[0-9]+)\"\\s*,\\s*[0-9.]+").findAll(html)
                        .map { "http://" + it.groupValues[1] }.filter(::valid).distinct().take(4).toList()
                    candidates.map { address -> launch {
                        try {
                            val ips = Http.rpc(address, "GetVar", listOf("", "ips", node), 4000) as? String ?: return@launch
                            val routes = ips.split(',').map { "http://" + it.trim() }.filter(::valid).distinct()
                            // LAN gets a short head start, then public addresses race independently, so several
                            // stale LAN interfaces cannot delay access over mobile data.
                            val local = routes.filter(::isLocal); val wide = routes.filterNot(::isLocal)
                            suspend fun race(batches: List<String>) = batches.chunked(4).forEach { batch ->
                                coroutineScope { batch.map { launch { probe(it) } }.joinAll() }
                            }
                            coroutineScope {
                                if (local.isNotEmpty()) launch { race(local) }
                                if (wide.isNotEmpty()) launch { if (local.isNotEmpty()) delay(250); race(wide) }
                            }
                        } catch (e: CancellationException) { throw e } catch (_: Exception) { }
                    } }.joinAll()
                } catch (e: CancellationException) { throw e } catch (_: Exception) { }
            }
        }
        val closing = launch { tasks.joinAll(); results.close() }
        val first = results.receiveCatching().getOrNull()
        tasks.forEach { it.cancel() }; closing.cancel()
        first
    }
    companion object {
        private val discovery = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        private val jobs = ConcurrentHashMap<String, Deferred<String?>>()
        @Volatile private var generation = 0L
        private var watching = false

        /** Saved routes describe the network they were found on. Discard them, and any search in progress, when the default network changes. */
        @Synchronized private fun watchNetwork(context: Context) {
            if (watching) return
            val manager = context.getSystemService(android.net.ConnectivityManager::class.java) ?: return
            watching = true
            // The first callback describes the current network, not a transition.
            var initial = true
            // Watching is an optimization: a refused registration leaves failure retirement.
            runCatching {
                manager.registerDefaultNetworkCallback(object : android.net.ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: android.net.Network) {
                        if (initial) { initial = false; return }
                        changed(context)
                    }
                    override fun onLost(network: android.net.Network) { changed(context) }
                })
            }
        }
        private fun changed(context: Context) {
            generation++
            synchronized(jobs) { jobs.values.forEach { it.cancel() }; jobs.clear() }
            context.getSharedPreferences("node-routes", Context.MODE_PRIVATE).edit().clear().apply()
        }
        private fun isLocal(value: String): Boolean {
            val octets = runCatching { URI(value).host }.getOrNull().orEmpty().split('.').mapNotNull { it.toIntOrNull() }
            return octets.size == 4 && (octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 172 && octets[1] in 16..31))
        }
        private fun valid(value: String): Boolean = runCatching {
            val uri = URI(value); val host = uri.host?.removeSurrounding("[", "]") ?: return false
            if (uri.scheme !in listOf("http", "https") || uri.userInfo != null || uri.query != null || uri.fragment != null || uri.path.orEmpty() !in listOf("", "/")) return false
            if (host == "localhost" || host == "::1" || host.startsWith("127.") || host.startsWith("169.254.") || host.startsWith("fe80:", true)) return false
            val octets = host.split('.').mapNotNull { it.toIntOrNull() }
            !(octets.size == 4 && (octets[0] == 0 || octets[0] >= 224 || (octets[0] == 100 && octets[1] in 64..127)))
        }.getOrDefault(false)
    }
}
