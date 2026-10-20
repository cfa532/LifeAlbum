package uk.inoku.lifedrive.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.core.content.ContextCompat
import uk.inoku.lifedrive.core.AppModel
import uk.inoku.lifedrive.core.L
import uk.inoku.lifedrive.platform.Backups

/** The same explicit consent and Android permissions from either sync entry point. */
@Composable
fun rememberSyncEnableAction(model: AppModel, onChanged: () -> Unit = {}): (String) -> Unit {
    val credential = model.identity ?: return {}
    val prefs = remember(credential.scope) { model.settings() }
    val changed by rememberUpdatedState(onChanged)
    var consent by remember(credential.scope) { mutableStateOf("") }
    var requestedScope by remember { mutableStateOf<String?>(null) }
    var chooseAfterNotification by remember(credential.scope) { mutableStateOf(false) }
    fun current() = model.identity?.scope == credential.scope && requestedScope == credential.scope
    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null && current()) {
            if (uri.authority == "${model.context.packageName}.documents") model.message = L("LifeDrive cannot back up its own Files location.")
            else try {
                model.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                val folders = prefs.getStringSet("folders", emptySet()).orEmpty() + uri.toString()
                prefs.edit().putStringSet("folders", folders).remove("error-Files").commit()
                changed()
                Backups.schedule(model.context, credential, true)
            } catch (error: Exception) { model.message = error.message }
        }
    }
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (current() && chooseAfterNotification) {
            chooseAfterNotification = false
            folderPicker.launch(null)
        }
    }
    fun enabled(source: String) {
        changed()
        chooseAfterNotification = source == "Files" && prefs.getStringSet("folders", emptySet()).orEmpty().isEmpty()
        // Files cannot run until the picker has supplied a source folder.
        if (!chooseAfterNotification) Backups.schedule(model.context, credential, true)
        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(model.context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else if (chooseAfterNotification) {
            chooseAfterNotification = false
            folderPicker.launch(null)
        }
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
        if (current()) {
            val allowed = grants.filterKeys { it != Manifest.permission.ACCESS_MEDIA_LOCATION }.any { it.value }
            prefs.edit().putBoolean("Photos", allowed).commit()
            if (allowed) enabled("Photos")
            else {
                changed()
                model.message = L("Photo access is off. Allow access in Android Settings to enable photo sync.")
            }
        }
    }
    val root = prefs.getString("root", "/Phone sync ${credential.scope.take(16)}").orEmpty()
    if (consent.isNotEmpty()) AlertDialog(onDismissRequest = { consent = "" },
        title = { Text(if (consent == "Photos") L("Enable photo sync?") else L("Enable folder sync?")) },
        text = { Text(if (consent == "Photos")
            L("Allow LifeDrive to automatically copy all existing and future photos and videos that you permit, with their original metadata, to node {0} in {1}/Photos. Sync never deletes originals. You can turn this off anytime.", model.nodeLabel.orEmpty(), root)
            else L("Allow LifeDrive to automatically copy existing, new and changed files from folders you select, including subfolders, to node {0} in {1}/Files. Sync never deletes originals. You can remove folders or turn this off anytime.", model.nodeLabel.orEmpty(), root)) },
        confirmButton = { TextButton(onClick = {
            val source = consent
            consent = ""
            if (current()) {
                if (source == "Photos") photos.launch(arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION) + when {
                    Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
                    Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
                    else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
                }) else {
                    prefs.edit().putBoolean("Files", true).commit()
                    enabled("Files")
                }
            }
        }) { Text(L("Agree and enable")) } },
        dismissButton = { TextButton(onClick = { consent = "" }) { Text(L("Cancel")) } })
    return { source ->
        if (model.identity?.scope == credential.scope && source in listOf("Photos", "Files")) {
            requestedScope = credential.scope
            if (source == "Files" && prefs.getBoolean("Files", false)) folderPicker.launch(null)
            else consent = source
        }
    }
}
