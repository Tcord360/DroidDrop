package com.photosync.android.clip

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.content.res.Resources
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import com.photosync.android.BuildConfig
import com.photosync.android.R
import java.util.concurrent.Executors

/**
 * Sends what's copied on this phone by itself. Since Android 10, apps can't watch the clipboard
 * in the background, so this notices a copy button, Android's preview or a "Copied" message, and then
 * opens an invisible one-pixel window for a moment: with the focus, reading is allowed.
 */
class CopyWatcherService : AccessibilityService() {
    companion object {
        private const val TAG = "ClipSync"

        /** When what may be a bar with a Copy button (over selected text) was last on screen. Outlives a restart of the service. */
        private var copyBarAt = 0L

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
        if (!noticesCopy(event)) return
        Log.i(TAG, "Something was copied in ${event.packageName}") // never the text itself
        // Give the app a moment to put it on the clipboard.
        main.removeCallbacks(peek)
        main.postDelayed(peek, 250)
    }

    private fun noticesCopy(event: AccessibilityEvent): Boolean {
        val now = SystemClock.elapsedRealtime()
        val says = event.text.any(CopyHints::matches) || CopyHints.matches(event.contentDescription)
        if (event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            // "DroidDrop pasted from your clipboard" is about this very app.
            return says && event.text.none { it.contains(getString(R.string.app_name)) }
        }
        if (event.packageName != "com.android.systemui") {
            // Android 14 often leaves the bar unnamed too: a bare popup with no text in it.
            val unnamedPopup = event.className == "android.widget.FrameLayout" && event.text.all { it.isNullOrBlank() }
            if (says || unnamedPopup) copyBarAt = now
            return false
        }
        // Android's own preview of what was copied. Android 14 doesn't say what the window is,
        // so there it only counts shortly after what may have been a bar with a Copy button.
        val preview = event.className?.contains("clipboard", ignoreCase = true) == true
        val afterCopyBar = copyBarAt > 0 && now - copyBarAt < 30_000
        if (afterCopyBar) copyBarAt = 0
        return says || preview || afterCopyBar
    }

    private fun openWindow() {
        if (window != null) return
        val view = object : View(this) {
            override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
                if (!hasWindowFocus) return
                send()
                // Not right here: Android still uses the window after this and would crash.
                main.post { closeWindow() }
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
