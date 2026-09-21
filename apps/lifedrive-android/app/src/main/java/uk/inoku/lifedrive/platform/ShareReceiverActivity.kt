package uk.inoku.lifedrive.platform

import uk.inoku.lifedrive.core.L

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uk.inoku.lifedrive.core.IdentityStore
import uk.inoku.lifedrive.ui.theme.LifeDriveTheme

/**
 * What other apps share lands here: the system share sheet and every "open
 * with" chooser offer LifeDrive through this activity's intent filters, and
 * the received file becomes an ordinary background upload into
 * Shared/&lt;sending app&gt;, filing shares the same way as the iOS app.
 *
 * A share grant only lasts while this activity lives, so the bytes are taken
 * now behind a small progress card; the activity finishes itself once the
 * copy is durable. An unpaired phone keeps the files and uploads them after
 * pairing.
 */
class ShareReceiverActivity : ComponentActivity() {

    private var status by mutableStateOf(L("Saving to LifeDrive…"))

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A rotation while the copy runs must not re-receive the share.
        if (savedInstanceState != null) { finish(); return }
        setContent { LifeDriveTheme { card() } }
        lifecycleScope.launch {
            val outcome = receive(intent)
            withContext(Dispatchers.Main) {
                Toast.makeText(this@ShareReceiverActivity, outcome, Toast.LENGTH_LONG).show()
                finish()
            }
        }
    }

    @Composable
    private fun card() {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Card {
                Row(
                    Modifier.padding(horizontal = 22.dp, vertical = 18.dp),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CircularProgressIndicator(Modifier.size(26.dp), strokeWidth = 3.dp)
                    Column {
                        Text(L("LifeDrive"))
                        Text(status)
                    }
                }
            }
        }
    }

    private suspend fun receive(intent: Intent): String = withContext(Dispatchers.IO) {
        val uris = collect(intent)
        if (uris.isEmpty()) return@withContext L("Nothing to save. LifeDrive receives files, not text or links.")
        val folder = folderFor(sourcePackage())
        val credential = IdentityStore(this@ShareReceiverActivity).load()
        if (credential == null) {
            val stored = PendingShares.store(this@ShareReceiverActivity, uris, folder)
            return@withContext if (stored > 0)
                L("Saved {0} file{1}. It uploads once LifeDrive is paired.", stored, if (stored == 1) "" else "s")
            else L("The shared file could not be read.")
        }
        try {
            Uploads.add(this@ShareReceiverActivity, credential, uris, folder)
            L("Saving {0} file{1} to {2}. You can leave this screen.", uris.size, if (uris.size == 1) "" else "s", folder.removePrefix("/"))
        } catch (e: Exception) {
            L("LifeDrive could not save the shared file. {0}", e.message.orEmpty())
        }
    }

    /** Streams first, then clip data, then a bare open-with data URI. */
    @Suppress("DEPRECATION")
    private fun collect(intent: Intent): List<Uri> {
        val streams: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND_MULTIPLE ->
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            Intent.ACTION_SEND ->
                listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
            else -> emptyList()
        }
        val clipped = intent.clipData?.let { clip -> (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri } }.orEmpty()
        return streams.ifEmpty { clipped }.ifEmpty { listOfNotNull(intent.data) }
    }

    /** The share sheet does not say who sent the file; the referrer usually does. */
    @Suppress("DEPRECATION")
    private fun sourcePackage(): String? =
        referrer?.host
            ?: (intent.getParcelableExtra(Intent.EXTRA_REFERRER) as? Uri)?.host
            ?: callingPackage

    companion object {
        private val known = mapOf(
            "com.android.chrome" to "Chrome",
            "com.facebook.orca" to "Messenger",
            "com.google.android.apps.photos" to "Photos",
            "com.google.android.gm" to "Gmail",
            "com.instagram.android" to "Instagram",
            "com.sina.weibo" to "Weibo",
            "com.tencent.mm" to "WeChat",
            "com.tencent.mobileqq" to "QQ",
            "com.twitter.android" to "X",
            "com.whatsapp" to "WhatsApp",
            "jp.naver.line.android" to "LINE",
            "org.telegram.messenger" to "Telegram",
        )

        /** Shared/<sending app> in the drive, or Shared itself when the sender is unknown. */
        fun folderFor(packageName: String?): String {
            val id = packageName.orEmpty()
            if (id.isEmpty()) return "/Shared"
            known[id]?.let { return "/Shared/$it" }
            val last = id.substringAfterLast('.')
            return if (last.isEmpty()) "/Shared" else "/Shared/$last"
        }
    }
}
