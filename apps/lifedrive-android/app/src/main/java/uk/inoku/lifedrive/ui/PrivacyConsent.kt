package uk.inoku.lifedrive.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import uk.inoku.lifedrive.core.L
import uk.inoku.lifedrive.core.Localization

/**
 * First-launch consent. Mainland store review requires the privacy policy to be
 * agreed before the app does anything: [MainActivity] shows only this screen
 * until consent is recorded, and no upload, discovery or permission request can
 * start behind it. On first launch no identity exists yet, so nothing runs
 * before the choice is made.
 */
object PrivacyConsent {
    private const val PREFS = "lifedrive.privacy-consent"
    fun agreed(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("agreed", false)
    fun agree(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("agreed", true).apply()
    }
}

@Composable
fun PrivacyConsentScreen(onAgree: () -> Unit, onDecline: () -> Unit) {
    val context = LocalContext.current
    // Mainland reviewers and users reach the ICP-filed mirror faster; every
    // other language keeps the global site used by the in-app settings.
    val policy = if (Localization.language() == "zh-Hans") "https://lepan.org.cn/privacy" else "https://lepan.org/privacy"
    Surface(Modifier.fillMaxSize()) {
        Column(
            Modifier.fillMaxSize().padding(28.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(L("Before you continue"), style = MaterialTheme.typography.headlineSmall)
            Text(
                L("LePan stores your files on your own devices. Read the Privacy Policy to see how your information is handled; you can use LePan once you agree."),
                style = MaterialTheme.typography.bodyLarge,
                modifier = Modifier.padding(top = 16.dp),
            )
            TextButton(
                onClick = { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(policy)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) },
                modifier = Modifier.padding(top = 4.dp),
            ) { Text(L("View Privacy Policy")) }
            Button(onClick = onAgree, modifier = Modifier.fillMaxWidth().padding(top = 20.dp)) {
                Text(L("Agree and continue"))
            }
            TextButton(onClick = onDecline, modifier = Modifier.fillMaxWidth()) {
                Text(L("Disagree and exit"))
            }
        }
    }
}
