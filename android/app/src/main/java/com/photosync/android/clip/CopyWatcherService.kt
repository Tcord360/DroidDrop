package com.photosync.android.clip

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.content.res.Resources
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import com.photosync.android.BuildConfig
import java.util.concurrent.Executors

/**
 * Sends what's copied on this phone by itself. Since Android 10, apps can't watch the clipboard
 * in the background, so this notices a tap on a copy button (or a "Copied" message) and then
 * opens an invisible one-pixel window for a moment: with the focus, reading is allowed.
 */
class CopyWatcherService : AccessibilityService() {
    companion object {
        private const val TAG = "ClipSync"

        fun isOn(context: Context): Boolean {
            val on = Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
            val me = ComponentName(context, CopyWatcherService::class.java)
            return on.split(':').any { ComponentName.unflattenFromString(it) == me }
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val loader = Executors.newSingleThreadExecutor()
    private var window: View? = null
    private val peek = Runnable { openWindow() }
    private val giveUp = Runnable { closeWindow() }

    override fun onServiceConnected() {
        val system = Resources.getSystem()
        CopyHints.systemWords = listOf(android.R.string.copy, android.R.string.cut, android.R.string.copyUrl)
            .mapNotNull { runCatching { system.getString(it).lowercase() }.getOrNull() }.toSet()
        Log.i(TAG, "Watching for copies")
        ClipSyncService.startIfOn(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        if (event.packageName == packageName) return
        if (BuildConfig.DEBUG) Log.d(TAG, "Event ${AccessibilityEvent.eventTypeToString(event.eventType)} " +
            "${event.packageName} ${event.className} ${event.text} ${event.contentDescription}")
        val prefs = ClipPrefs(this)
        if (!prefs.isPaired || !prefs.enabled) return
        // Android's own "copied" preview is a window of the system interface.
        val preview = event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            event.packageName == "com.android.systemui" && event.className?.contains("clipboard", ignoreCase = true) == true
        val fromSystem = event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED || event.packageName == "com.android.systemui"
        if (!preview && !(fromSystem && (event.text.any(CopyHints::matches) || CopyHints.matches(event.contentDescription)))) return
        Log.i(TAG, "Something was copied in ${event.packageName}") // never the text itself
        // Give the app a moment to put it on the clipboard.
        main.removeCallbacks(peek)
        main.postDelayed(peek, 250)
    }

    private fun openWindow() {
        if (window != null) return
        val view = object : View(this) {
            override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
                if (hasWindowFocus) { send(); closeWindow() }
            }
        }
        val params = WindowManager.LayoutParams(
            1, 1, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            // Keeps touches going to the app, and the keyboard where it is.
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM,
            PixelFormat.TRANSLUCENT,
        )
        runCatching { getSystemService(WindowManager::class.java).addView(view, params) }
            .onSuccess { window = view; main.postDelayed(giveUp, 1_000) }
            .onFailure { Log.w(TAG, "Couldn't open the window: $it") }
    }

    private fun closeWindow() {
        main.removeCallbacks(giveUp)
        window?.let { v -> runCatching { getSystemService(WindowManager::class.java).removeViewImmediate(v) } }
        window = null
    }

    private fun send() {
        val pending = runCatching { ClipboardIO.read(this, automatic = true) }.getOrNull()
        if (pending == null) { Log.i(TAG, "Nothing new on the clipboard"); return }
        ClipPrefs(this).lastClipTime = pending.time
        loader.execute {
            runCatching { pending.load(this) }.getOrNull()?.let { ClipSyncService.send(applicationContext, it) }
        }
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        closeWindow()
        loader.shutdown()
        super.onDestroy()
    }
}
