package uk.inoku.lifedrive.ui

import android.Manifest
import android.content.pm.PackageManager
import android.util.Size
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.view.CameraController
import androidx.camera.view.LifecycleCameraController
import androidx.camera.view.PreviewView
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.mlkit.vision.barcode.BarcodeScanner
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.ZoomSuggestionOptions
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import uk.inoku.lifedrive.core.L

@androidx.annotation.OptIn(ExperimentalGetImage::class)
@Composable fun Scanner(scanned: (String) -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var allowed by remember { mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed = it }
    LaunchedEffect(Unit) { if (!allowed) permission.launch(Manifest.permission.CAMERA) }
    if (!allowed) {
        Column(Modifier.padding(24.dp)) {
            Text(L("Camera access is needed to scan the pairing code."))
            Button(onClick = { permission.launch(Manifest.permission.CAMERA) }) { Text(L("Allow camera access")) }
        }
        return
    }

    var cameraError by remember { mutableStateOf(false) }
    if (cameraError) {
        EmptyState(L("Camera unavailable"), L("Close the scanner and try again, or choose an identity file instead."))
        return
    }
    val mainExecutor = remember(context) { ContextCompat.getMainExecutor(context) }
    val controller = remember(context) {
        LifecycleCameraController(context).apply {
            cameraSelector = CameraSelector.DEFAULT_BACK_CAMERA
            setEnabledUseCases(CameraController.IMAGE_ANALYSIS)
            imageAnalysisBackpressureStrategy = ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST
            imageAnalysisResolutionSelector = ResolutionSelector.Builder()
                .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
                .setResolutionStrategy(ResolutionStrategy(Size(1920, 1080), ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                .build()
            isTapToFocusEnabled = true
            isPinchToZoomEnabled = true
        }
    }
    val previewView = remember(controller) {
        PreviewView(context).apply {
            // Show the whole frame, including the quiet border of a dense QR code.
            scaleType = PreviewView.ScaleType.FIT_CENTER
            this.controller = controller
        }
    }
    val currentScanned by rememberUpdatedState(scanned)
    var hasFlash by remember { mutableStateOf(false) }
    var torch by remember { mutableStateOf(false) }
    DisposableEffect(controller, lifecycleOwner) {
        // Analyzer and task callbacks use the main executor. ML Kit does its
        // decoding in the background; the ImageProxy stays open until it finishes.
        var active = true
        var delivered = false
        var processing = false
        var scanner: BarcodeScanner? = null
        val initialized = controller.initializationFuture
        initialized.addListener({
            if (active) try {
                initialized.get()
                controller.bindToLifecycle(lifecycleOwner)
                hasFlash = controller.cameraInfo?.hasFlashUnit() == true
                val maxZoom = minOf(controller.cameraInfo?.zoomState?.value?.maxZoomRatio ?: 1f, 4f)
                val options = BarcodeScannerOptions.Builder()
                    .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
                    .setZoomSuggestionOptions(ZoomSuggestionOptions.Builder { ratio ->
                        if (!active || delivered) false else {
                            controller.setZoomRatio(ratio.coerceIn(1f, maxZoom))
                            true
                        }
                    }.setMaxSupportedZoomRatio(maxZoom).build())
                    .build()
                val decoder = BarcodeScanning.getClient(options)
                scanner = decoder
                controller.setImageAnalysisAnalyzer(mainExecutor) { frame ->
                    val mediaImage = frame.image
                    if (!active || delivered || processing || mediaImage == null) {
                        frame.close()
                    } else {
                        processing = true
                        try {
                            decoder.process(InputImage.fromMediaImage(mediaImage, frame.imageInfo.rotationDegrees))
                                .addOnSuccessListener(mainExecutor) { codes ->
                                    val text = codes.firstNotNullOfOrNull { it.rawValue?.takeIf(String::isNotBlank) }
                                    if (active && !delivered && text != null) {
                                        delivered = true
                                        currentScanned(text)
                                    }
                                }
                                .addOnFailureListener(mainExecutor) { if (active) cameraError = true }
                                .addOnCompleteListener(mainExecutor) {
                                    frame.close()
                                    processing = false
                                    if (!active) decoder.close()
                                }
                        } catch (_: Exception) {
                            frame.close()
                            processing = false
                            if (active) cameraError = true
                        }
                    }
                }
            } catch (_: Exception) {
                if (active) cameraError = true
            }
        }, mainExecutor)
        onDispose {
            active = false
            controller.clearImageAnalysisAnalyzer()
            controller.unbind()
            if (!processing) scanner?.close()
        }
    }

    Column(Modifier.fillMaxSize().background(Color.Black)) {
        AndroidView(factory = { previewView }, modifier = Modifier.fillMaxWidth().weight(1f))
        Surface {
            Column(Modifier.fillMaxWidth().padding(16.dp)) {
                Text(L("Keep the whole QR code in view. Tap to focus; pinch to zoom."), style = MaterialTheme.typography.bodyMedium)
                if (hasFlash) TextButton(onClick = {
                    val requested = !torch
                    val result = controller.enableTorch(requested)
                    result.addListener({
                        runCatching { result.get() }.onSuccess { torch = requested }
                    }, mainExecutor)
                }) { Text(L(if (torch) "Turn light off" else "Turn light on")) }
            }
        }
    }
}
