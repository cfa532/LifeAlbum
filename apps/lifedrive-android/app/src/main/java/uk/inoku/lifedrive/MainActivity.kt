package uk.inoku.lifedrive

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import uk.inoku.lifedrive.ui.LifeDriveUI
import uk.inoku.lifedrive.ui.theme.LifeDriveTheme

class MainActivity : ComponentActivity() {
    private val model get() = (application as LifeDriveApplication).model
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) accept(intent)
        model.appUpdater.installCompletedUpdate(this, fromForeground = true)
        setContent { LifeDriveTheme { LifeDriveUI(model) } }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); accept(intent) }
    private fun accept(intent: Intent) { if (intent.action == Intent.ACTION_VIEW) model.incomingLink = intent.data }
    override fun onStart() { super.onStart(); model.setForegroundActive(true) }
    override fun onStop() { model.setForegroundActive(false); super.onStop() }
    override fun onResume() { super.onResume(); model.resumeUploads(); model.appUpdater.installCompletedUpdate(this, fromForeground = true) }
}
