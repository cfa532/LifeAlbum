package uk.inoku.lifedrive.core

import android.content.Context
import java.net.URI
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel

/** Public discovery never receives a credential or a device signature. */
class NodeResolver(context: Context, private val node: String, private val initial: String = "") {
    private val prefs = context.getSharedPreferences("node-routes", Context.MODE_PRIVATE)
    suspend fun current(): String {
        val cached = prefs.getString(node, null)
        val work = synchronized(jobs) {
            // Range reads must not launch gateway discovery for every chunk.
            val now = android.os.SystemClock.elapsedRealtime()
            if (cached != null && now - (lastDiscovery[node] ?: -60_000L) < 60_000L) return cached
            jobs[node]?.takeIf { it.isActive } ?: discovery.async {
                discover()?.also { prefs.edit().putString(node, it).apply() }
            }.also { jobs[node] = it; lastDiscovery[node] = now }
        }
        cached?.let { return it }
        return work.await() ?: error(L("Your node could not be reached."))
    }
    fun retire() { prefs.edit().remove(node).apply(); lastDiscovery.remove(node) }
    private suspend fun discover(): String? = supervisorScope {
        val results = Channel<String>(Channel.UNLIMITED)
        val tasks = mutableListOf<Job>()
        suspend fun probe(address: String) {
            try { if (Http.rpc(address, "GetVar", listOf("", "hostid"), 4000)?.toString() == node) results.send(address) }
            catch (e: CancellationException) { throw e } catch (_: Exception) { }
        }
        listOfNotNull(prefs.getString(node, null), initial.takeIf { valid(it) }).distinct().forEach { tasks += launch { probe(it) } }
        // drive.lepan.org is a Leither boot page: its setParam lists every node running the app.
        listOf("http://drive.lepan.org").forEach { page ->
            tasks += launch {
                try {
                    val html = Http.request(page, timeout = 8000, maxBytes = 2 * 1024 * 1024).toString(Charsets.UTF_8)
                    val candidates = Regex("\"([^\"\\s]+:[0-9]+)\"\\s*,\\s*[0-9.]+").findAll(html)
                        .map { "http://" + it.groupValues[1] }.filter(::valid).distinct().take(4).toList()
                    candidates.map { address -> launch {
                        try {
                            val ips = Http.rpc(address, "GetVar", listOf("", "ips", node), 4000) as? String ?: return@launch
                            ips.split(',').map { "http://" + it.trim() }.filter(::valid).distinct().chunked(4).forEach { batch ->
                                coroutineScope { batch.map { launch { probe(it) } }.joinAll() }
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
        private val lastDiscovery = ConcurrentHashMap<String, Long>()
        private fun valid(value: String): Boolean = runCatching {
            val uri = URI(value); val host = uri.host?.removeSurrounding("[", "]") ?: return false
            if (uri.scheme !in listOf("http", "https") || uri.userInfo != null || uri.query != null || uri.fragment != null || uri.path.orEmpty() !in listOf("", "/")) return false
            if (host == "localhost" || host == "::1" || host.startsWith("127.") || host.startsWith("169.254.") || host.startsWith("fe80:", true)) return false
            val octets = host.split('.').mapNotNull { it.toIntOrNull() }
            !(octets.size == 4 && (octets[0] == 0 || octets[0] >= 224 || (octets[0] == 100 && octets[1] in 64..127)))
        }.getOrDefault(false)
    }
}
