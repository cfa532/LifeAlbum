package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.AppModel
import android.content.Context

/** Mainland stores own updates for this flavor; self-update code is not included. */
class AppUpdater(@Suppress("UNUSED_PARAMETER") model: AppModel) {
    val supported = false
    val checking = false
    val downloading = false
    val progress = 0f
    val available: AppUpdateRelease? = null
    val status: String? = null
    fun check() = Unit
    fun dismiss() = Unit
    fun clear() = Unit
    fun startDownload(context: Context) = Unit
    fun installCompletedUpdate(context: Context, fromForeground: Boolean) = Unit
}
