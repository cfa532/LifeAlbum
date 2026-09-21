package uk.inoku.lifedrive

import android.app.Application
import uk.inoku.lifedrive.core.AppModel

class LifeDriveApplication : Application() {
    override fun attachBaseContext(base: android.content.Context) {
        super.attachBaseContext(base)
        uk.inoku.lifedrive.core.Localization.initialize(this)
    }
    val model by lazy { AppModel(this) }
    override fun onCreate() {
        super.onCreate()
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
