package uk.inoku.lifedrive.platform

data class AppUpdateRelease(
    val versionCode: Int,
    val versionName: String,
    val packageID: String,
    val size: Long,
    val sha256: String,
    val mission: String,
    val downloadURL: String,
)
