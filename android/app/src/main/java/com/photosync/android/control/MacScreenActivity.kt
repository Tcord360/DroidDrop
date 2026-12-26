package com.photosync.android.control

import android.content.Context
import android.content.pm.ActivityInfo
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.photosync.android.R
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import com.photosync.android.ui.DroidDropTheme
import kotlinx.coroutines.delay

/**
 * The Mac's screen on this phone, to look at. The glass works as the Mac's trackpad, and there's a keyboard.
 * With [EXTRA_DISPLAY], the phone is a display of its own next to the Mac's.
 */
class MacScreenActivity : ComponentActivity() {
    private val isExtra get() = intent.getBooleanExtra(EXTRA_DISPLAY, false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enableEdgeToEdge()
        setContent { DroidDropTheme { Screen(if (isExtra) ::display else null, onClose = ::finish, onFull = ::fill) } }
    }

    override fun onStart() { super.onStart(); MacControl.start() }
    override fun onStop() { MacControl.stop(); super.onStop() }
    override fun onDestroy() {
        if (isExtra && isFinishing) MacScreen.endExtra()
        super.onDestroy()
    }

    /** All of this phone's screen, on its side. */
    private fun display(): MacScreen.Extra {
        val (w, h) = if (Build.VERSION.SDK_INT >= 30) windowManager.maximumWindowMetrics.bounds.run { width() to height() }
        else android.graphics.Point().also { @Suppress("DEPRECATION") windowManager.defaultDisplay.getRealSize(it) }.run { x to y }
        return MacScreen.Extra(maxOf(w, h), minOf(w, h), DisplaySize.saved(this).tall)
    }

    /** Only the picture, turned to fit if the Mac's screen is wide. */
    private fun fill(on: Boolean, wide: Boolean) {
        requestedOrientation = if (on && wide) ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE else ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        // With this one, the back gesture works right away. With the other, the first swipe only brings the bars back.
        bars.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
        if (on) bars.hide(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime()) else bars.show(WindowInsetsCompat.Type.systemBars())
    }

    companion object { const val EXTRA_DISPLAY = "display" }
}

/** How much fits on a display of the phone's own. [tall] is its height in the Mac's points. */
private enum class DisplaySize(val label: String, val tall: Int) {
    LARGE("Larger text", 540), MEDIUM("Standard", 720), SMALL("More space", 900);

    fun save(context: Context) = context.getSharedPreferences("control", Context.MODE_PRIVATE).edit().putString("display", name).apply()

    companion object {
        fun saved(context: Context): DisplaySize {
            val name = context.getSharedPreferences("control", Context.MODE_PRIVATE).getString("display", null)
            return entries.firstOrNull { it.name == name } ?: MEDIUM
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun Screen(extra: (() -> MacScreen.Extra)?, onClose: () -> Unit, onFull: (on: Boolean, wide: Boolean) -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val mac = remember { LinkPrefs(context).macName }
    val link by LinkService.state.collectAsState()
    val screen by MacScreen.state.collectAsState()
    val control by MacControl.answer.collectAsState()
    val typing = rememberTyping()
    var picture by remember { mutableStateOf<MacScreenView?>(null) }
    var slow by remember { mutableStateOf(false) }
    var wide by remember { mutableStateOf(true) }
    var filled by remember { mutableStateOf(false) }
    var full by rememberSaveable { mutableStateOf(extra != null) } // a second display is for looking at
    val hint = { Toast.makeText(context, if (extra == null) "Swipe back to leave full screen" else "Swipe back for the keyboard and other options", Toast.LENGTH_SHORT).show() }

    if (extra != null) LaunchedEffect(Unit) { hint() }

    // The first time, the activity and the picture's view ask by themselves.
    val connected = link.connected && !link.bluetooth
    var wasConnected by remember { mutableStateOf(connected) }
    LaunchedEffect(connected) {
        if (connected && !wasConnected) { MacControl.start(); picture?.restart() }
        wasConnected = connected
    }
    LaunchedEffect(screen.width == 0, screen.problem) {
        slow = false
        if (screen.width == 0 && screen.problem == null) { delay(8_000); slow = true }
    }

    // Whoever swipes the bars back in gets to use them for a moment.
    val bars = WindowInsets.areStatusBarsVisible
    if (screen.width > 0) wide = screen.width > screen.height
    LaunchedEffect(full, wide, bars) {
        if (full && bars) delay(if (filled) 3_000 else 0)
        filled = full
        onFull(full, wide)
    }
    BackHandler(full) { full = false }

    val problem = when {
        !link.connected -> "Looking for $mac…"
        link.bluetooth -> "Only connected by Bluetooth now. The picture comes back with Wi-Fi, a hotspot or a cable."
        screen.problem == MacScreen.Problem.OFF -> "Turned off on your Mac. In DroidDrop there, open Settings › Phone and turn on \"Let the phone control this Mac\"."
        screen.problem == MacScreen.Problem.NOT_ALLOWED -> "Your Mac has to allow this first. Follow the steps in the window on your Mac."
        screen.problem == MacScreen.Problem.FAILED -> "The picture stopped."
        screen.problem == MacScreen.Problem.OLD_MAC -> "Your Mac needs the newest DroidDrop for this. Update it there first."
        screen.problem == MacScreen.Problem.NO_DISPLAY -> "Your Mac couldn't add a display. Update DroidDrop there, or try again."
        screen.width == 0 && screen.asking -> "If your Mac asks what to do with the new display, choose Extend there."
        screen.width == 0 && slow -> "No picture yet. Check that DroidDrop on your Mac is up to date and the Mac isn't asleep."
        screen.width == 0 -> "Getting the picture…"
        else -> null
    }

    Column(Modifier.fillMaxSize().background(Color.Black).then(if (full) Modifier else Modifier.safeDrawingPadding().imePadding())) {
        if (!full) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose) { Icon(painterResource(R.drawable.sym_arrow_back), "Close", Modifier.size(24.dp), tint = Color.White) }
            Text(mac, Modifier.weight(1f), color = Color.White, style = MaterialTheme.typography.titleMedium, maxLines = 1)
            if (screen.displays > 1) TextButton(onClick = { MacScreen.nextDisplay() }) { Text("Next display", color = Color.White) }
            if (extra != null) SizeMenu { picture?.restart() }
            IconButton(onClick = { full = true; hint() }) { Icon(painterResource(R.drawable.sym_fullscreen), "Full screen", Modifier.size(24.dp), tint = Color.White) }
            IconButton(onClick = { typing.toggleKeyboard() }) { Icon(painterResource(R.drawable.sym_keyboard), "Keyboard", Modifier.size(24.dp), tint = Color.White) }
        }
        Box(Modifier.fillMaxWidth().weight(1f).clipToBounds(), contentAlignment = Alignment.Center) {
            TypingField(typing) // behind the picture, where it takes no room
            AndroidView({ MacScreenView(it, extra, onTouch = { typing.startOver() }).also { v -> picture = v } },
                Modifier.fillMaxSize(), update = { it.points = screen.points; it.show(screen.width, screen.height) })
            if (problem != null) Column(Modifier.padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(problem, color = Color.White, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge)
                if (connected && screen.problem != null) Button(onClick = { picture?.restart() }) { Text("Try again") }
            }
        }
        if (!full && problem == null && control == MacControl.Answer.NOT_ALLOWED)
            Text("You can look, but your Mac has to allow clicking and typing first. The steps are on its screen.",
                Modifier.padding(horizontal = 16.dp, vertical = 8.dp), color = Color.White, style = MaterialTheme.typography.bodyMedium)
        if (!full) KeyRow(typing, Modifier.padding(8.dp))
    }
}

@Composable
private fun SizeMenu(onChange: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    var open by remember { mutableStateOf(false) }
    var size by remember { mutableStateOf(DisplaySize.saved(context)) }
    Box {
        TextButton(onClick = { open = true }) { Text("Size", color = Color.White) }
        DropdownMenu(open, onDismissRequest = { open = false }) {
            DisplaySize.entries.forEach { s ->
                DropdownMenuItem({ Text(s.label) }, onClick = {
                    open = false
                    if (s != size) { size = s; s.save(context); onChange() }
                }, trailingIcon = if (s == size) ({ Icon(painterResource(R.drawable.sym_check), "Chosen", Modifier.size(20.dp)) }) else null)
            }
        }
    }
}
