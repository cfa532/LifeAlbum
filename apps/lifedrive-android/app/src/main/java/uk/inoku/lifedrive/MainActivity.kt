package uk.inoku.lifedrive

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import uk.inoku.lifedrive.ui.LifeDriveUI
import uk.inoku.lifedrive.ui.PrivacyConsent
import uk.inoku.lifedrive.ui.PrivacyConsentScreen
import uk.inoku.lifedrive.ui.theme.LifeDriveTheme

class MainActivity : ComponentActivity() {
    private val model get() = (application as LifeDriveApplication).model
    private var privacyAgreed by mutableStateOf(false)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        privacyAgreed = PrivacyConsent.agreed(this)
        if (savedInstanceState == null) accept(intent)
        if (privacyAgreed) model.appUpdater.installCompletedUpdate(this, fromForeground = true)
        setContent {
            LifeDriveTheme {
                if (privacyAgreed) LifeDriveUI(model)
                else PrivacyConsentScreen(
                    onAgree = { PrivacyConsent.agree(this); privacyAgreed = true },
                    onDecline = { finish() },
                )
            }
        }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); accept(intent) }
    private fun accept(intent: Intent) { if (intent.action == Intent.ACTION_VIEW) model.incomingLink = intent.data }
    override fun onStart() { super.onStart(); model.setForegroundActive(true) }
    override fun onStop() { model.setForegroundActive(false); super.onStop() }
    override fun onResume() {
        super.onResume()
        // Nothing resumes behind the consent screen; uploads and the completed-
        // update handoff only run for a user who has agreed.
        if (!privacyAgreed) return
        model.resumeUploads(); model.appUpdater.installCompletedUpdate(this, fromForeground = true)
    }
}
