package com.photosync.android.control

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.accessibilityservice.InputMethod
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import com.photosync.android.R
import com.photosync.android.clip.ClipMessage
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import org.json.JSONObject

/**
 * Lets the Mac's trackpad and keyboard control this phone: a pointer on top of everything, touches where
 * it points, and typing in the text field that has the focus. Android only gives this to an accessibility
 * service, which the person turns on. It doesn't ask for what's on the screen, and gets no events.
 */
class PhoneControlService : AccessibilityService(), Finger.Screen {
    companion object {
        private const val TAG = "Control"
        private const val CHANNEL = "storage" // "Questions from your Mac"
        private const val NOTIFICATION = 82
        private val main = Handler(Looper.getMainLooper())
        /** Typing waits for the app that gets it, and that can be this one, so never on the main thread. */
        private val typing by lazy { Handler(HandlerThread("typing").apply { start() }.looper) }

        @Volatile private var running: PhoneControlService? = null

        fun isOn(context: Context): Boolean {
            val on = Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
            val me = ComponentName(context, PhoneControlService::class.java)
            return on.split(':').any { ComponentName.unflattenFromString(it) == me }
        }

        /** Whether the Mac asked for this and Android didn't allow it yet. */
        @Volatile private var wanted = false
        @Volatile private var wantedScreen = false

        fun handle(context: Context, m: ClipMessage) {
            main.post {
                val service = running
                when (m.type) {
                    "touch-start" -> if (service != null) service.begin(m.header.optBoolean("screen")) else {
                        wanted = true
                        wantedScreen = m.header.optBoolean("screen")
                        report(on = false, allowed = false)
                        ask(context)
                    }
                    "touch-stop" -> { wanted = false; answered(context); service?.end() }
                    "touch" -> service?.touch(m.header)
                }
            }
        }

        /** The Mac is gone. */
        fun lost() { main.post { wanted = false; running?.end() } }

        private fun report(on: Boolean, allowed: Boolean) = LinkService.send(JSONObject().put("t", "touch-state")
            .put("on", on).put("allowed", allowed).put("typing", Build.VERSION.SDK_INT >= 33))

        private fun ask(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Questions from your Mac", NotificationManager.IMPORTANCE_HIGH))
            nm.notify(NOTIFICATION, NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_link)
                .setContentTitle("Let ${LinkPrefs(context).macName} control this phone?")
                .setContentText("Tap, open Installed apps and turn on \"DroidDrop: control from your Mac\".")
                .setStyle(NotificationCompat.BigTextStyle())
                .setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(context, 3, Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                .build())
        }

        private fun answered(context: Context) = context.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION)
    }

    private val finger = Finger(this)
    private var pointer: Pointer? = null
    private var x = 0f
    private var y = 0f
    private var pressed = false
    /** Where the finger is while it scrolls; the pointer itself stays put. */
    private var scroll: Finger.Point? = null
    private var stroke: GestureDescription.StrokeDescription? = null
    private var wifi: WifiManager.WifiLock? = null
    private val stuck = Runnable { Log.w(TAG, "No answer to a gesture"); finger.reset(); stroke = null }

    override fun onServiceConnected() {
        running = this
        answered(this)
        if (wanted) { wanted = false; begin(wantedScreen) }
    }

    override fun onUnbind(intent: Intent?): Boolean { leave(); return super.onUnbind(intent) }
    override fun onDestroy() { leave(); super.onDestroy() }
    override fun onAccessibilityEvent(event: AccessibilityEvent) {}
    override fun onInterrupt() {}

    private fun leave() {
        if (running !== this) return
        running = null
        val was = pointer != null
        end()
        if (was) report(on = false, allowed = false)
    }

    // ---- Start and stop ----

    /** [screen]: the Mac shows this screen and has its own pointer on it, so there's no need for ours. */
    private fun begin(screen: Boolean) {
        if (pointer == null) {
            val view = Pointer(this)
            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                // Seen but never in the way: touches and the keyboard go to what's below.
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
                PixelFormat.TRANSLUCENT,
            )
            params.title = "DroidDrop pointer"
            if (Build.VERSION.SDK_INT >= 30) {
                params.fitInsetsTypes = 0
                params.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            } else if (Build.VERSION.SDK_INT >= 28) {
                params.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
            try { getSystemService(WindowManager::class.java).addView(view, params) } catch (e: Exception) {
                Log.w(TAG, "Couldn't show the pointer: $e")
                return report(on = false, allowed = true)
            }
            pointer = view
            // There's a real keyboard now. The setting only lasts while this service has it.
            softKeyboardController.showMode = SHOW_MODE_HIDDEN
            wifi = runCatching {
                @Suppress("DEPRECATION")
                val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF
                applicationContext.getSystemService(WifiManager::class.java).createWifiLock(mode, "DroidDrop:control")
                    .apply { setReferenceCounted(false); acquire() }
            }.getOrNull()
        }
        pointer?.hidden = screen
        wakeScreen()
        report(on = true, allowed = true)
    }

    private fun end() {
        if (finger.isDown) finger.up()
        pressed = false; scroll = null
        pointer?.let { runCatching { getSystemService(WindowManager::class.java).removeViewImmediate(it) } } ?: return
        pointer = null
        runCatching { softKeyboardController.showMode = SHOW_MODE_AUTO }
        wifi?.let { runCatching { it.release() } }
        wifi = null
    }

    private fun wakeScreen() {
        val power = getSystemService(PowerManager::class.java)
        if (power.isInteractive) return
        @Suppress("DEPRECATION")
        runCatching {
            power.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP, "DroidDrop:control").acquire(3_000)
        }.onFailure { Log.w(TAG, "Couldn't turn the screen on: $it") }
    }

    // ---- What the Mac does ----

    private fun touch(m: JSONObject) {
        val view = pointer ?: return
        val density = resources.displayMetrics.density
        val dx = m.optDouble("x", 0.0).toFloat() * density
        val dy = m.optDouble("y", 0.0).toFloat() * density
        when (m.optString("k")) {
            "move" -> {
                x = (x + dx).coerceIn(0f, view.right() - 1)
                y = (y + dy).coerceIn(0f, view.bottom() - 1)
                view.show(x, y, pressed)
                if (pressed) finger.move(Finger.Point(x, y))
            }
            "to" -> {
                x = (m.optDouble("x", 0.0).toFloat() * view.right()).coerceIn(0f, view.right() - 1)
                y = (m.optDouble("y", 0.0).toFloat() * view.bottom()).coerceIn(0f, view.bottom() - 1)
                view.show(x, y, pressed)
                if (pressed) finger.move(Finger.Point(x, y))
            }
            "button" -> {
                val on = m.optBoolean("on")
                if (on == pressed) return
                pressed = on
                scroll = null
                if (on) { wakeScreen(); finger.down(Finger.Point(x, y)) } else finger.up()
                view.show(x, y, pressed)
            }
            "scroll" -> if (!pressed) scroll(m.optString("p"), dx, dy, view)
            "text" -> if (Build.VERSION.SDK_INT >= 33) typing.post { type(m.optString("s")) }
            "key" -> typing.post { key(m.optString("key"), m.optBoolean("shift")) }
            "do" -> typing.post { action(m.optString("do")) }
        }
    }

    /** Scrolling is a finger that starts at the pointer and is put back when it runs out of screen. */
    private fun scroll(phase: String, dx: Float, dy: Float, view: Pointer) {
        // Away from the edges, where Android has gestures of its own.
        val left = view.right() * 0.1f; val right = view.right() * 0.9f
        val top = view.bottom() * 0.12f; val bottom = view.bottom() * 0.88f
        fun start() = Finger.Point(x.coerceIn(left, right), y.coerceIn(top, bottom))
        when (phase) {
            "begin", "move" -> {
                val from = scroll ?: start().also { finger.down(it) }
                var to = Finger.Point(from.x + dx, from.y + dy)
                if (to.x < left || to.x > right || to.y < top || to.y > bottom) {
                    finger.up()
                    val again = start()
                    finger.down(again)
                    to = Finger.Point((again.x + dx).coerceIn(left, right), (again.y + dy).coerceIn(top, bottom))
                }
                finger.move(to)
                scroll = to
            }
            "end" -> { if (scroll != null) finger.up(); scroll = null }
        }
    }

    private fun action(name: String) {
        when (name) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "lock" -> if (Build.VERSION.SDK_INT >= 28) performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
            "copy" -> menu(android.R.id.copy)
            "cut" -> menu(android.R.id.cut)
            "paste" -> menu(android.R.id.paste)
            "all" -> menu(android.R.id.selectAll)
            "undo" -> menu(android.R.id.undo)
        }
    }

    // ---- Typing ----

    /** The text around the cursor before the last key that moves it, until that has been waited for. */
    private var beforeMove: String? = null
    /** The last key, or "" for text, and when that was. */
    private var lastTyped: String? = null
    private var lastTypedAt = 0L

    private fun typed(what: String) { lastTyped = what; lastTypedAt = SystemClock.uptimeMillis() }

    /**
     * Many apps work out what a key does from what they drew last, so right after something else was typed
     * it would act on old text, or on none. This gives them two frames. A key that repeats doesn't wait.
     */
    @RequiresApi(33)
    private fun settle(connection: InputMethod.AccessibilityInputConnection, next: String) {
        if (lastTyped == null || lastTyped == next || SystemClock.uptimeMillis() - lastTypedAt > 500) return
        repeat(2) {
            SystemClock.sleep(20)
            connection.getSurroundingText(0, 0, 0) // answered once the app isn't busy drawing
        }
    }

    @RequiresApi(33)
    private fun type(text: String) {
        val connection = inputMethod?.currentInputConnection ?: return
        waitForCursor(connection)
        connection.commitText(text, 1, null)
        typed("")
    }

    private fun menu(id: Int) {
        if (Build.VERSION.SDK_INT < 33) return
        val connection = inputMethod?.currentInputConnection ?: return
        waitForCursor(connection)
        settle(connection, "menu $id")
        if (id == android.R.id.selectAll) beforeMove = cursor(connection)
        connection.performContextMenuAction(id)
        typed("menu $id")
    }

    /** Many apps only move the cursor with their next frame, and until then text still goes to the old place. */
    @RequiresApi(33)
    private fun waitForCursor(connection: InputMethod.AccessibilityInputConnection) {
        val before = beforeMove ?: return
        beforeMove = null
        // At the start or end of the text it doesn't move at all, so not for long.
        val end = SystemClock.uptimeMillis() + 250
        while (cursor(connection) == before && SystemClock.uptimeMillis() < end) SystemClock.sleep(8)
    }

    @RequiresApi(33)
    private fun cursor(connection: InputMethod.AccessibilityInputConnection): String? =
        connection.getSurroundingText(500, 1, 0)?.let { "${it.offset} ${it.selectionStart} ${it.selectionEnd} ${it.text}" }

    private fun key(name: String, shift: Boolean) {
        val code = when (name) {
            "return" -> KeyEvent.KEYCODE_ENTER
            "tab" -> KeyEvent.KEYCODE_TAB
            "delete" -> KeyEvent.KEYCODE_DEL
            "forward-delete" -> KeyEvent.KEYCODE_FORWARD_DEL
            "left" -> KeyEvent.KEYCODE_DPAD_LEFT
            "right" -> KeyEvent.KEYCODE_DPAD_RIGHT
            "up" -> KeyEvent.KEYCODE_DPAD_UP
            "down" -> KeyEvent.KEYCODE_DPAD_DOWN
            "home" -> KeyEvent.KEYCODE_MOVE_HOME
            "end" -> KeyEvent.KEYCODE_MOVE_END
            "page-up" -> KeyEvent.KEYCODE_PAGE_UP
            "page-down" -> KeyEvent.KEYCODE_PAGE_DOWN
            else -> return
        }
        if (Build.VERSION.SDK_INT < 33) return
        val field = inputMethod
        val connection = field?.currentInputConnection
        if (field != null && connection != null) {
            // Return sends, searches or goes on where the keyboard's own Enter key would.
            val options = field.currentInputEditorInfo?.imeOptions ?: 0
            val action = options and android.view.inputmethod.EditorInfo.IME_MASK_ACTION
            if (code == KeyEvent.KEYCODE_ENTER && !shift && options and android.view.inputmethod.EditorInfo.IME_FLAG_NO_ENTER_ACTION == 0 &&
                action != android.view.inputmethod.EditorInfo.IME_ACTION_NONE && action != android.view.inputmethod.EditorInfo.IME_ACTION_UNSPECIFIED)
                return connection.performEditorAction(action)
            val moves = code != KeyEvent.KEYCODE_DEL && code != KeyEvent.KEYCODE_FORWARD_DEL
            if (lastTyped != name) waitForCursor(connection)
            settle(connection, name)
            if (moves) beforeMove = cursor(connection)
            val now = SystemClock.uptimeMillis()
            val meta = if (shift) KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON else 0
            for (press in intArrayOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) connection.sendKeyEvent(KeyEvent(now, now, press, code, 0, meta))
            // The app puts keys in its queue once more, so text sent right away would overtake them.
            // An answer from it means they're in there, ahead of whatever comes next.
            connection.getSurroundingText(0, 0, 0)
            typed(name)
            return
        }
        Log.i(TAG, "No text field for $name")
        // No text field: move through buttons and lists instead.
        when (code) {
            KeyEvent.KEYCODE_DPAD_UP -> performGlobalAction(GLOBAL_ACTION_DPAD_UP)
            KeyEvent.KEYCODE_DPAD_DOWN -> performGlobalAction(GLOBAL_ACTION_DPAD_DOWN)
            KeyEvent.KEYCODE_DPAD_LEFT -> performGlobalAction(GLOBAL_ACTION_DPAD_LEFT)
            KeyEvent.KEYCODE_DPAD_RIGHT -> performGlobalAction(GLOBAL_ACTION_DPAD_RIGHT)
            KeyEvent.KEYCODE_ENTER -> performGlobalAction(GLOBAL_ACTION_DPAD_CENTER)
        }
    }

    // ---- Touching ----

    override fun stroke(from: Finger.Point, to: Finger.Point, millis: Long, continues: Boolean, stays: Boolean, done: (Boolean) -> Unit) {
        val path = Path().apply { moveTo(from.x, from.y); lineTo(to.x, to.y) }
        val before = stroke
        main.removeCallbacks(stuck)
        val accepted = runCatching {
            val piece = if (continues && before != null) before.continueStroke(path, 0, millis, stays)
                else GestureDescription.StrokeDescription(path, 0, millis, stays)
            stroke = if (stays) piece else null
            dispatchGesture(GestureDescription.Builder().addStroke(piece).build(), object : GestureResultCallback() {
                override fun onCompleted(g: GestureDescription?) { main.removeCallbacks(stuck); done(true) }
                override fun onCancelled(g: GestureDescription?) { main.removeCallbacks(stuck); stroke = null; done(false) }
            }, main)
        }.onFailure { Log.w(TAG, "Gesture refused: $it") }.getOrDefault(false)
        if (accepted) main.postDelayed(stuck, 2_000) else { stroke = null; main.post { done(false) } }
    }

    /** Covers the screen but only draws the pointer: moving a window around would lag behind. */
    @SuppressLint("ViewConstructor")
    private inner class Pointer(context: Context) : View(context) {
        private val unit = resources.displayMetrics.density
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK }
        private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = 2f * unit; strokeJoin = Paint.Join.ROUND
        }
        private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x66808080 }
        private val arrow = Path().apply {
            for ((i, p) in listOf(0f to 0f, 0f to 17f, 4f to 13.2f, 6.8f to 19.4f, 9.6f to 18.2f, 6.9f to 12.2f, 12.3f to 12.2f).withIndex())
                if (i == 0) moveTo(p.first * unit, p.second * unit) else lineTo(p.first * unit, p.second * unit)
            close()
        }
        private val origin = IntArray(2)
        private var px = 0f
        private var py = 0f
        private var down = false
        private var placed = false
        var hidden = false
            set(v) { field = v; invalidate() }

        fun right(): Float = (origin[0] + width).coerceAtLeast(1).toFloat()
        fun bottom(): Float = (origin[1] + height).coerceAtLeast(1).toFloat()

        fun show(x: Float, y: Float, pressed: Boolean) { px = x; py = y; down = pressed; invalidate() }

        override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
            getLocationOnScreen(origin)
            if (width == 0 || height == 0) return
            // In the middle at first, and still on the screen after it turned.
            if (!placed) { placed = true; this@PhoneControlService.x = right() / 2; this@PhoneControlService.y = bottom() / 2 }
            this@PhoneControlService.x = this@PhoneControlService.x.coerceIn(0f, right() - 1)
            this@PhoneControlService.y = this@PhoneControlService.y.coerceIn(0f, bottom() - 1)
            show(this@PhoneControlService.x, this@PhoneControlService.y, down)
        }

        override fun onDraw(canvas: Canvas) {
            if (hidden) return
            canvas.translate(px - origin[0], py - origin[1])
            if (down) canvas.drawCircle(0f, 0f, 16 * unit, ring)
            canvas.drawPath(arrow, edge)
            canvas.drawPath(arrow, fill)
        }
    }
}
