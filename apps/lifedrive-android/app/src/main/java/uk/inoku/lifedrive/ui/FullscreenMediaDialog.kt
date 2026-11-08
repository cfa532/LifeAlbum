package uk.inoku.lifedrive.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.FastOutLinearInEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.launch

/** One Compose-owned transition for every fullscreen media viewer, with no second window animation.
 * The fraction uses measured layer height, so its first frame is below the screen even before layout.
 * Compose's animation clock respects the system animation-duration setting. */
@Composable internal fun FullscreenMediaDialog(
    dismiss: () -> Unit,
    content: @Composable (close: () -> Unit, transitioning: Boolean) -> Unit,
) {
    val fraction = remember { Animatable(1f) }
    val scope = rememberCoroutineScope()
    val dismissLatest by rememberUpdatedState(dismiss)
    var closing by remember { mutableStateOf(false) }
    var entering by remember { mutableStateOf(true) }
    val close: () -> Unit = {
        if (!closing) {
            closing = true
            scope.launch {
                fraction.animateTo(1f, tween(220, easing = FastOutLinearInEasing))
                dismissLatest()
            }
        }
    }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val view = LocalView.current
        DisposableEffect(view) {
            val window = (view.parent as DialogWindowProvider).window
            window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT))
            window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            window.setDimAmount(0f)
            window.setWindowAnimations(0)
            WindowCompat.getInsetsController(window, view).apply {
                isAppearanceLightStatusBars = false
                isAppearanceLightNavigationBars = false
                systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                hide(WindowInsetsCompat.Type.systemBars())
            }
            onDispose { }
        }
        LaunchedEffect(Unit) {
            try { fraction.animateTo(0f, tween(480, easing = LinearOutSlowInEasing)) }
            finally { entering = false }
        }
        Box(Modifier.fillMaxSize().clipToBounds()) {
            Box(Modifier.fillMaxSize().graphicsLayer { translationY = size.height * fraction.value }) {
                content(close, closing || entering)
            }
        }
    }
}

/** Swipe down to close a viewer that has no pager-level handling of its own (the Files
 *  viewer has): the content follows the finger, leaves past the threshold, else springs back. */
internal fun Modifier.dragDownToClose(close: () -> Unit): Modifier = composed {
    var offset by remember { mutableFloatStateOf(0f) }
    var height by remember { mutableFloatStateOf(0f) }
    val scope = rememberCoroutineScope()
    val closeLatest by rememberUpdatedState(close)
    onSizeChanged { height = it.height.toFloat() }
        .swipeDownToDismiss(enabled = { true }, onDrag = { offset = it.y }, onFinish = { exit ->
            scope.launch {
                animate(offset, if (exit) height else 0f,
                    animationSpec = if (exit) tween(180) else spring(dampingRatio = 0.85f, stiffness = 500f)) { value, _ -> offset = value }
                if (exit) closeLatest()
            }
        })
        .graphicsLayer { translationY = offset }
}
