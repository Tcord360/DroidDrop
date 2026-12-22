package com.photosync.android.control

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.os.Bundle
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.photosync.android.R
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import com.photosync.android.ui.DroidDropTheme
import kotlinx.coroutines.delay
import kotlin.math.hypot

/** The Mac's screen on this phone, to look at, tap and type on. */
class MacScreenActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enableEdgeToEdge()
        setContent { DroidDropTheme { Screen(onClose = ::finish) } }
    }

    override fun onStart() { super.onStart(); MacControl.start() }
    override fun onStop() { MacControl.stop(); super.onStop() }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Screen(onClose: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val mac = remember { LinkPrefs(context).macName }
    val link by LinkService.state.collectAsState()
    val screen by MacScreen.state.collectAsState()
    val control by MacControl.answer.collectAsState()
    val typing = rememberTyping()
    var picture by remember { mutableStateOf<MacScreenView?>(null) }
    var slow by remember { mutableStateOf(false) }

    // The first time, the activity and the picture's view ask by themselves.
    var wasConnected by remember { mutableStateOf(link.connected) }
    LaunchedEffect(link.connected) {
        if (link.connected && !wasConnected) { MacControl.start(); picture?.restart() }
        wasConnected = link.connected
    }
    LaunchedEffect(screen.width == 0, screen.problem) {
        slow = false
        if (screen.width == 0 && screen.problem == null) { delay(8_000); slow = true }
    }

    val problem = when {
        !link.connected -> "Looking for $mac…"
        screen.problem == MacScreen.Problem.OFF -> "Turned off on your Mac. In DroidDrop there, open Settings › Phone and turn on \"Let the phone control this Mac\"."
        screen.problem == MacScreen.Problem.NOT_ALLOWED -> "Your Mac has to allow this first. Follow the steps in the window on your Mac."
        screen.problem == MacScreen.Problem.FAILED -> "The picture stopped."
        screen.width == 0 && slow -> "No picture yet. Check that DroidDrop on your Mac is up to date and the Mac isn't asleep."
        screen.width == 0 -> "Getting the picture…"
        else -> null
    }

    Column(Modifier.fillMaxSize().background(Color.Black).safeDrawingPadding().imePadding()) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose) { Icon(painterResource(R.drawable.sym_arrow_back), "Close", Modifier.size(24.dp), tint = Color.White) }
            Text(mac, Modifier.weight(1f), color = Color.White, style = MaterialTheme.typography.titleMedium, maxLines = 1)
            if (screen.displays > 1) TextButton(onClick = { MacScreen.nextDisplay() }) { Text("Next display", color = Color.White) }
            IconButton(onClick = { typing.toggleKeyboard() }) { Icon(painterResource(R.drawable.sym_keyboard), "Keyboard", Modifier.size(24.dp), tint = Color.White) }
        }
        TypingField(typing)
        Box(Modifier.fillMaxWidth().weight(1f).clipToBounds(), contentAlignment = Alignment.Center) {
            AndroidView({ MacScreenView(it, onTouch = { typing.startOver() }).also { v -> picture = v } },
                Modifier.fillMaxSize().semantics { contentDescription = "Your Mac's screen" }, update = { it.show(screen.width, screen.height) })
            if (problem != null) Column(Modifier.padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(problem, color = Color.White, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge)
                if (link.connected && screen.problem != null) Button(onClick = { picture?.restart() }) { Text("Try again") }
            }
        }
        if (problem == null && control == MacControl.Answer.NOT_ALLOWED)
            Text("You can look, but your Mac has to allow tapping and typing first. The steps are on its screen.",
                Modifier.padding(horizontal = 16.dp, vertical = 8.dp), color = Color.White, style = MaterialTheme.typography.bodyMedium)
        KeyRow(typing, Modifier.padding(8.dp))
    }
}

/** The picture itself: fits the view, and can be zoomed and moved. */
@SuppressLint("ViewConstructor")
class MacScreenView(context: Context, private val onTouch: () -> Unit) : TextureView(context), TextureView.SurfaceTextureListener, ScreenTouch.Out {
    private var surface: Surface? = null
    private var pictureWidth = 0
    private var pictureHeight = 0
    private var zoom = 1f
    private var panX = 0f
    private var panY = 0f
    private val touch = ScreenTouch(this, resources.displayMetrics.density)
    private val held = Runnable { touch.heldLongEnough() }

    init { surfaceTextureListener = this; isOpaque = false }

    fun restart() { surface?.let { MacScreen.start(context, it) } }

    fun show(width: Int, height: Int) {
        if (width == pictureWidth && height == pictureHeight) return
        pictureWidth = width; pictureHeight = height
        zoom = 1f; panX = 0f; panY = 0f
        place()
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, w: Int, h: Int) { surface = Surface(texture); restart(); place() }
    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, w: Int, h: Int) = place()
    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {}
    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        MacScreen.stop()
        surface?.release()
        surface = null
        return true
    }

    // ---- Where the picture is ----

    private val fit get() = if (pictureWidth == 0) 1f else minOf(width / pictureWidth.toFloat(), height / pictureHeight.toFloat())
    private val shownWidth get() = pictureWidth * fit * zoom
    private val shownHeight get() = pictureHeight * fit * zoom
    private val originX get() = (width - shownWidth) / 2 + panX
    private val originY get() = (height - shownHeight) / 2 + panY

    private fun place() {
        if (width == 0 || height == 0 || pictureWidth == 0) return
        // Never further than the picture's edge.
        val x = ((shownWidth - width) / 2).coerceAtLeast(0f)
        val y = ((shownHeight - height) / 2).coerceAtLeast(0f)
        panX = panX.coerceIn(-x, x)
        panY = panY.coerceIn(-y, y)
        setTransform(Matrix().apply { setScale(shownWidth / width, shownHeight / height); postTranslate(originX, originY) })
        invalidate()
    }

    override val isZoomed get() = zoom > 1.01f
    override fun pan(dx: Float, dy: Float) { panX += dx; panY += dy; place() }
    override fun zoom(factor: Float, x: Float, y: Float) {
        val before = zoom
        zoom = (zoom * factor).coerceIn(1f, 6f)
        val f = zoom / before
        // What's between the fingers stays there.
        panX = (x - width / 2f) * (1 - f) + panX * f
        panY = (y - height / 2f) * (1 - f) + panY * f
        place()
    }

    // ---- Touching it ----

    override fun point(x: Float, y: Float) {
        if (pictureWidth == 0) return
        MacControl.moveTo(((x - originX) / shownWidth).coerceIn(0f, 1f), ((y - originY) / shownHeight).coerceIn(0f, 1f))
    }
    override fun click(button: String) = MacControl.click(button)
    override fun hold(on: Boolean) = MacControl.hold(on)
    override fun scroll(phase: String, x: Float, y: Float) = MacControl.scroll(phase, x, y)
    override fun felt() { performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        fun middle(without: Int = -1): Triple<Float, Float, Float> {
            val left = (0 until e.pointerCount).filter { it != without }
            val x = left.map { e.getX(it) }.average().toFloat()
            val y = left.map { e.getY(it) }.average().toFloat()
            val span = if (left.size < 2) 0f else left.map { hypot(e.getX(it) - x, e.getY(it) - y) }.average().toFloat() * 2
            return Triple(x, y, span)
        }
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (e.actionMasked == MotionEvent.ACTION_DOWN) onTouch()
                val (x, y, s) = middle(); touch.fingers(e.pointerCount, x, y, s, e.eventTime)
            }
            MotionEvent.ACTION_MOVE -> { val (x, y, s) = middle(); touch.moved(e.pointerCount, x, y, s, e.eventTime) }
            MotionEvent.ACTION_POINTER_UP -> { val (x, y, s) = middle(e.actionIndex); touch.fingers(e.pointerCount - 1, x, y, s, e.eventTime) }
            MotionEvent.ACTION_UP -> touch.fingers(0, e.x, e.y, 0f, e.eventTime)
            MotionEvent.ACTION_CANCEL -> touch.cancel()
        }
        if (e.actionMasked == MotionEvent.ACTION_DOWN) postDelayed(held, ScreenTouch.HOLD) else if (!touch.isWaiting) removeCallbacks(held)
        return true
    }
}
