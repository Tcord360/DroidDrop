package com.photosync.android.control

import android.annotation.SuppressLint
import android.content.Context
import android.os.Bundle
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.pointerInteropFilter
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.photosync.android.R
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import com.photosync.android.ui.DroidDropTheme
import kotlinx.coroutines.delay

/** This phone as the Mac's trackpad and keyboard. */
class TrackpadActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enableEdgeToEdge()
        setContent { DroidDropTheme { Trackpad(onClose = ::finish) } }
    }

    // Also when it comes back after the Mac let go.
    override fun onStart() { super.onStart(); MacControl.start() }
    override fun onStop() { MacControl.stop(); super.onStop() }
}

private class Key(val label: String, val name: String, val spoken: String = label)

private val keys = listOf(
    Key("esc", "escape", "Escape"), Key("tab", "tab", "Tab"),
    Key("←", "left", "Left"), Key("↑", "up", "Up"), Key("↓", "down", "Down"), Key("→", "right", "Right"),
    Key("⌫", "delete", "Delete"), Key("⏎", "return", "Return"),
)
private val modifiers = listOf(Key("⌘", "cmd", "Command"), Key("⌥", "alt", "Option"), Key("⌃", "ctrl", "Control"), Key("⇧", "shift", "Shift"))

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Trackpad(onClose: () -> Unit) {
    val view = LocalView.current
    val mac = remember { LinkPrefs(view.context).macName }
    val link by LinkService.state.collectAsState()
    val answer by MacControl.answer.collectAsState()
    var held by remember { mutableStateOf(setOf<String>()) }
    var used by remember { mutableStateOf(false) }
    var silent by remember { mutableStateOf(false) }
    val keyboard = remember { MacKeyboard(view.context) }
    val settings = remember { view.context.getSharedPreferences("control", Context.MODE_PRIVATE) }
    var speed by remember { mutableFloatStateOf(settings.getFloat("speed", 1f)) }
    val pad = remember { TouchPad(MacControl) }
    pad.speed = speed

    // The connection came back while this is open.
    LaunchedEffect(link.connected) { if (link.connected && MacControl.answer.value == MacControl.Answer.NONE) MacControl.start() }
    LaunchedEffect(link.connected, answer) {
        silent = false
        if (link.connected && answer == MacControl.Answer.NONE) { delay(4_000); silent = true }
    }

    fun send(key: String) {
        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        keyboard.startOver()
        MacControl.key(key, held)
        held = emptySet()
    }
    keyboard.onText = { change ->
        if (held.isNotEmpty() && change.text.isNotEmpty()) {
            MacControl.key(change.text.take(1), held)
            held = emptySet()
            keyboard.startOver()
        } else {
            repeat(change.backspaces) { MacControl.key("delete") }
            if (change.text.isNotEmpty()) MacControl.text(change.text)
        }
    }
    keyboard.onDelete = { MacControl.key("delete", held); held = emptySet() }

    val problem = when {
        !link.connected -> "Looking for $mac…"
        answer == MacControl.Answer.OFF -> "Turned off on your Mac. In DroidDrop there, open Settings › Phone and turn on \"Let the phone control this Mac\"."
        answer == MacControl.Answer.NOT_ALLOWED -> "Your Mac has to allow this first. Follow the steps in the window on your Mac."
        silent -> "No answer. Update DroidDrop on your Mac first."
        else -> null
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(mac, maxLines = 1) },
                navigationIcon = { IconButton(onClick = onClose) { Icon(painterResource(R.drawable.sym_arrow_back), "Close", Modifier.size(24.dp)) } },
                actions = {
                    TextButton(onClick = {
                        speed = when { speed < 0.9f -> 1f; speed < 1.3f -> 1.6f; else -> 0.6f }
                        settings.edit().putFloat("speed", speed).apply()
                    }) { Text(when { speed < 0.9f -> "Slow"; speed < 1.3f -> "Normal"; else -> "Fast" } + " pointer") }
                    IconButton(onClick = { keyboard.toggle() }) { Icon(painterResource(R.drawable.sym_keyboard), "Keyboard", Modifier.size(24.dp)) }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
            )
        },
    ) { inner ->
        Column(
            Modifier.fillMaxSize().padding(inner).consumeWindowInsets(inner).imePadding().padding(horizontal = 12.dp).padding(bottom = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // Has the focus for the phone's keyboard. What's typed shows up on the Mac, not here.
            AndroidView({ keyboard.field }, Modifier.size(1.dp))
            Surface(Modifier.fillMaxWidth().weight(1f), shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                Box(Modifier.fillMaxSize().systemGestureExclusion().touches(pad) { used = true; keyboard.startOver() }, contentAlignment = Alignment.Center) {
                    val hint = problem ?: if (used) null else
                        "Tap to click\nTap with two fingers to right-click\nSlide two fingers to scroll\nTap, then hold and slide to drag\nSwipe three fingers for Mission Control and spaces"
                    if (hint != null) Text(hint, Modifier.padding(24.dp), style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Row(Modifier.fillMaxWidth().height(64.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                MouseButton("left", "Left button", Modifier.weight(1f)) { keyboard.startOver() }
                MouseButton("right", "Right button", Modifier.weight(1f)) { keyboard.startOver() }
            }
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                modifiers.forEach { k -> KeyCap(k, on = k.name in held) { held = if (k.name in held) held - k.name else held + k.name } }
                keys.forEach { k -> KeyCap(k) { send(k.name) } }
            }
        }
    }
}

@Composable
private fun KeyCap(key: Key, on: Boolean = false, onClick: () -> Unit) = Surface(
    onClick = onClick, Modifier.height(48.dp).widthIn(min = 52.dp).semantics { contentDescription = key.spoken },
    shape = RoundedCornerShape(12.dp),
    color = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceContainerHigh,
) { Box(Modifier.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) { Text(key.label, style = MaterialTheme.typography.titleMedium) } }

/** Pressed for as long as the finger is on it, so it can drag together with the trackpad. */
@Composable
private fun MouseButton(name: String, spoken: String, modifier: Modifier, onPress: () -> Unit) {
    var down by remember { mutableStateOf(false) }
    val view = LocalView.current
    val press by rememberUpdatedState(onPress)
    // Leaving the screen with a finger on it must not leave the Mac's button pressed.
    DisposableEffect(Unit) { onDispose { if (down) MacControl.button(name, false) } }
    Box(modifier.fillMaxHeight().clip(RoundedCornerShape(16.dp))
        .background(if (down) MaterialTheme.colorScheme.surfaceContainerHighest else MaterialTheme.colorScheme.surfaceContainerHigh)
        .semantics { contentDescription = spoken; onClick { MacControl.click(name); true } }
        .pointerInput(name) {
            awaitEachGesture {
                awaitFirstDown()
                press()
                view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                down = true
                MacControl.button(name, true)
                try { waitForUpOrCancellation() } finally { down = false; MacControl.button(name, false) }
            }
        })
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun Modifier.touches(pad: TouchPad, onTouch: () -> Unit): Modifier {
    val density = LocalDensity.current.density
    val view = LocalView.current
    val touched by rememberUpdatedState(onTouch)
    return pointerInteropFilter { e ->
        /** The middle of the fingers, without the one that's just being lifted. */
        fun middle(without: Int = -1): Pair<Float, Float> {
            val left = (0 until e.pointerCount).filter { it != without }
            if (left.isEmpty()) return e.x / density to e.y / density
            return left.map { e.getX(it) }.average().toFloat() / density to left.map { e.getY(it) }.average().toFloat() / density
        }
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (e.actionMasked == MotionEvent.ACTION_DOWN) { touched(); view.parent?.requestDisallowInterceptTouchEvent(true) }
                val (x, y) = middle(); pad.fingers(e.pointerCount, x, y, e.eventTime)
            }
            MotionEvent.ACTION_MOVE -> { val (x, y) = middle(); pad.moved(x, y, e.eventTime) }
            MotionEvent.ACTION_POINTER_UP -> { val (x, y) = middle(e.actionIndex); pad.fingers(e.pointerCount - 1, x, y, e.eventTime) }
            MotionEvent.ACTION_UP -> pad.fingers(0, e.x / density, e.y / density, e.eventTime)
            MotionEvent.ACTION_CANCEL -> pad.cancel()
        }
        true
    }
}
