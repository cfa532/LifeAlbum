package uk.inoku.lifedrive.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import uk.inoku.lifedrive.core.*

@Composable internal fun ProfileAvatar(model: AppModel) {
    val identity = model.identity
    val cid = model.profile.optString("avatar_cid")
    val name = model.profile.optString("display_name").trim()
    val image by produceState<Bitmap?>(null, identity?.scope, cid) {
        value = null
        val held = identity ?: return@produceState
        if (!validContentID(cid)) return@produceState
        try {
            val photo = withContext(Dispatchers.IO) {
                val origin = NodeResolver(model.context, held.node, held.endpoint).current()
                val data = Http.request(origin.trimEnd('/') + "/ipfs/" + Uri.encode(cid), maxBytes = 1_500_000)
                BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = 2 })
            }
            if (model.identity?.scope == held.scope && model.profile.optString("avatar_cid") == cid) value = photo
        } catch (e: CancellationException) { throw e } catch (_: Exception) { /* The profile initials remain visible. */ }
    }
    Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
        Box(Modifier.size(32.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer)
            .semantics { contentDescription = name.ifEmpty { L("Profile") } }, contentAlignment = Alignment.Center) {
            if (image != null) Image(image!!.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else if (name.isNotEmpty()) Text(String(Character.toChars(name.codePointAt(0))).uppercase(), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onPrimaryContainer)
            else Icon(Icons.Outlined.Person, null, Modifier.size(19.dp), tint = MaterialTheme.colorScheme.onPrimaryContainer)
        }
    }
}
