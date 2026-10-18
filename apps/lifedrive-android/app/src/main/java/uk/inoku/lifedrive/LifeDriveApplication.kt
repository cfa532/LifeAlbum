package uk.inoku.lifedrive

import android.app.Application
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import uk.inoku.lifedrive.core.IdentityStore
import uk.inoku.lifedrive.platform.Backups
import uk.inoku.lifedrive.core.AppModel

class LifeDriveApplication : Application() {
    override fun attachBaseContext(base: android.content.Context) {
        super.attachBaseContext(base)
        uk.inoku.lifedrive.core.Localization.initialize(this)
    }
    val model by lazy { AppModel(this) }
    override fun onCreate() {
        super.onCreate()
        val connectivity = getSystemService(ConnectivityManager::class.java)
        connectivity.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            private var eligible = false
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                val credential = IdentityStore(this@LifeDriveApplication).load() ?: return
                if (credential.transport == "legacy") return
                val prefs = getSharedPreferences("sync-${credential.scope}", MODE_PRIVATE)
                val allowed = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
                    (!prefs.getBoolean("wifi", true) || capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
                if (allowed && !eligible) Backups.resume(this@LifeDriveApplication, credential)
                eligible = allowed
            }
            override fun onLost(network: Network) { eligible = false }
        })
        // Invitations and export copies are temporary, never part of identity storage.
        java.util.concurrent.Executors.newSingleThreadExecutor().apply {
            execute {
                val expiry = System.currentTimeMillis() - 24 * 60 * 60_000L
                java.io.File(cacheDir, "exports").listFiles().orEmpty().filter { it.lastModified() < expiry }.forEach { it.deleteRecursively() }
                shutdown()
            }
        }
    }
}
