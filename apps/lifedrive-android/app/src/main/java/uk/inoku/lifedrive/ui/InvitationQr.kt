package uk.inoku.lifedrive.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import org.json.JSONObject
import uk.inoku.lifedrive.core.L

/**
 * The QR code for a device or user invitation, so the other phone can scan it directly
 * instead of receiving a file. The iOS app has the same in InvitationQRView.swift.
 */
private val invitationQrFields = listOf(
    "type", "version", "app_id", "node_id", "endpoint", "transport",
    "transport_key", "certificate_sha256", "request_id", "secret",
)

/** The fields the phone's setup reads. The node enforces the expiry; the full invitation stays available as a file. */
fun invitationQrPayload(invitation: JSONObject): String {
    val subset = JSONObject()
    for (key in invitationQrFields) if (invitation.has(key)) subset.put(key, invitation.get(key))
    return subset.toString()
}

/** One pixel per module, scaled by whole pixels so the code stays sharp; the four-module quiet zone is part of the bitmap. */
private fun qrBitmap(text: String): Bitmap {
    val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0,
        mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 4, EncodeHintType.CHARACTER_SET to "UTF-8"))
    val bitmap = Bitmap.createBitmap(matrix.width, matrix.height, Bitmap.Config.ARGB_8888)
    for (x in 0 until matrix.width) for (y in 0 until matrix.height) bitmap.setPixel(x, y, if (matrix[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
    return bitmap
}

@Composable
fun InvitationQrDialog(payload: String, onSend: () -> Unit, onDone: () -> Unit) {
    val bitmap = remember(payload) { qrBitmap(payload) }
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(L("Scan this code on the other device")) },
        text = {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                // Dark modules on white whatever the theme: a scanner needs the contrast.
                Image(bitmap.asImageBitmap(), null, Modifier.size(260.dp).clip(RoundedCornerShape(12.dp)).background(Color.White),
                    contentScale = ContentScale.Fit, filterQuality = androidx.compose.ui.graphics.FilterQuality.None)
                Text(L("On that device, open LePan and go to Settings → Set up users → Scan QR code. The code works for ten minutes. Keep it private."),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
                    modifier = Modifier.padding(horizontal = 4.dp))
            }
        },
        confirmButton = { TextButton(onClick = onDone) { Text(L("Done")) } },
        dismissButton = { TextButton(onClick = onSend) { Text(L("Send invitation")) } },
    )
}
