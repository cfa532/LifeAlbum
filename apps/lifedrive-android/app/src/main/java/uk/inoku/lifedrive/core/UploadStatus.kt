package uk.inoku.lifedrive.core

/** Transfer state is independent of WorkManager's RUNNING state: several
 * workers can be running while only one owns the upload lock. */
enum class UploadPhase(val active: Boolean = false, val priority: Int = 0) {
    WAITING,
    PREPARING(true, 5),
    SENDING(true, 5),
    SAVING(true, 5),
    RETRYING(priority = 2),
    STOPPED(priority = 4),
    CANCELLING(priority = 3);

    fun status(percent: Int = 0): String = when (this) {
        WAITING -> L("Waiting to start…")
        PREPARING -> L("Preparing file…")
        SENDING -> if (percent >= 100) L("File sent. Preparing to save…") else L("Sending · {0}%", percent.coerceIn(0, 100))
        SAVING -> L("Saving on your node…")
        RETRYING -> L("Waiting to retry automatically…")
        STOPPED -> L("Upload stopped. Tap Retry uploads.")
        CANCELLING -> L("Cancellation pending. It will retry when you reopen the app.")
    }
}

data class UploadItem(
    val id: String,
    val name: String,
    val phase: UploadPhase,
    val percent: Int = 0,
    val detail: String = "",
    val cancellable: Boolean = phase != UploadPhase.SAVING && phase != UploadPhase.CANCELLING,
) {
    val status: String get() = phase.status(percent)
}
