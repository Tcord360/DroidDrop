package com.photosync.android.link

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.core.app.NotificationCompat
import com.photosync.android.R

/**
 * Presses Dismiss or Snooze on the alarm of Samsung's clock. That clock doesn't put buttons on its notification and
 * doesn't listen to other apps, so what's left is its own buttons on the screen. Only used at the moment the person
 * chooses one on the Mac, and only looks at the clock's windows.
 */
class AlarmPresser : AccessibilityService() {
    companion object {
        private const val TAG = "Link"
        private const val CHANNEL = "storage" // "Questions from your Mac"
        private const val NOTIFICATION = 83
        /** How long [press] can take. */
        const val MILLIS = 6_000L
        private val main = Handler(Looper.getMainLooper())
        @Volatile private var running: AlarmPresser? = null

        /** Only Samsung's clock needs this. */
        val isNeeded get() = Build.MANUFACTURER.equals("samsung", ignoreCase = true)

        fun isOn(context: Context): Boolean {
            val on = Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
            val me = ComponentName(context, AlarmPresser::class.java)
            return on.split(':').any { ComponentName.unflattenFromString(it) == me }
        }

        val isReady get() = running != null

        /**
         * Presses the button until [rings] says it's over, or time is up. [title] is the alarm's name, which could look
         * like a button's; [open] shows the alarm when the clock has nothing on the screen.
         */
        fun press(pkg: String, title: String, dismiss: Boolean, open: () -> Unit, rings: () -> Boolean) {
            val service = running ?: return
            service.wake()
            service.attempt(Job(pkg, title, dismiss, open, rings), 0)
        }

        /** What the clock shows, for finding out why its button wasn't found. Without the names of alarms. */
        fun describe(pkg: String, title: String): String = running?.let { s -> runCatching { s.describe(pkg, title) }.getOrElse { "$it" } } ?: "off"

        fun ask(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Questions from your Mac", NotificationManager.IMPORTANCE_HIGH))
            nm.notify(NOTIFICATION, NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.sym_alarm)
                .setContentTitle("Stop alarms from ${LinkPrefs(context).macName}?")
                .setContentText("Tap, open Installed apps and turn on \"DroidDrop: stop alarms from your Mac\".")
                .setStyle(NotificationCompat.BigTextStyle())
                .setAutoCancel(true)
                .setContentIntent(PendingIntent.getActivity(context, 4, Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                .build())
        }
    }

    private class Job(val pkg: String, val title: String, var dismiss: Boolean, val open: () -> Unit, val rings: () -> Boolean)

    override fun onServiceConnected() {
        running = this
        getSystemService(NotificationManager::class.java).cancel(NOTIFICATION)
    }
    override fun onUnbind(intent: Intent?): Boolean { if (running === this) running = null; return super.onUnbind(intent) }
    override fun onDestroy() { if (running === this) running = null; super.onDestroy() }
    override fun onAccessibilityEvent(event: AccessibilityEvent) {}
    override fun onInterrupt() {}

    private fun wake() {
        val power = getSystemService(PowerManager::class.java)
        if (power.isInteractive) return
        @Suppress("DEPRECATION")
        runCatching {
            power.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP, "DroidDrop:alarm").acquire(5_000)
        }.onFailure { Log.w(TAG, "Couldn't turn the screen on: $it") }
    }

    /** A click first, then a tap, then a swipe: on the lock screen Samsung's buttons can want to be dragged away. */
    private fun attempt(job: Job, n: Int, found: Int = 0) {
        if (n * 700L >= MILLIS || !job.rings()) return
        val button = runCatching { find(job) }.onFailure { Log.w(TAG, "Couldn't look at the clock: $it") }.getOrNull()
        if (button == null) {
            Log.i(TAG, "No alarm button on the screen yet")
            if (n == 2) job.open()
            // A timer, or an alarm with snoozing off. Stopped without snoozing, this app rings again by itself.
            if (n == 4 && !job.dismiss) job.dismiss = true
        } else {
            val at = Rect().also { button.getBoundsInScreen(it) }
            val how = found % 3
            val done = when (how) {
                0 -> clickable(button, at)?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true || tap(at)
                1 -> tap(at)
                else -> swipe(at)
            }
            Log.i(TAG, "Pressed the clock's ${if (job.dismiss) "Dismiss" else "Snooze"} ($how): $done")
        }
        main.postDelayed({ attempt(job, n + 1, if (button == null) found else found + 1) }, 700)
    }

    private fun roots(pkg: String): List<AccessibilityNodeInfo> =
        (windows.mapNotNull { it.root } + listOfNotNull(rootInActiveWindow)).filter { it.packageName?.toString() == pkg }.distinct()

    private fun all(node: AccessibilityNodeInfo, into: MutableList<AccessibilityNodeInfo> = ArrayList()): List<AccessibilityNodeInfo> {
        if (into.size < 300) {
            into += node
            for (i in 0 until node.childCount) node.getChild(i)?.let { all(it, into) }
        }
        return into
    }

    private fun label(n: AccessibilityNodeInfo) = (n.text ?: n.contentDescription)?.toString()?.trim().orEmpty()
    private fun id(n: AccessibilityNodeInfo) = n.viewIdResourceName?.substringAfter('/').orEmpty()

    private fun find(job: Job): AccessibilityNodeInfo? {
        val shown = roots(job.pkg).flatMap { all(it) }.filter { it.isVisibleToUser }
        return AlarmScreen.find(shown.map { AlarmScreen.Thing(id(it), label(it), it.isClickable) }, job.title, job.dismiss)?.let { shown[it] }
    }

    /** The button itself or what's around its text, but not something so big that it holds other buttons too. */
    private fun clickable(node: AccessibilityNodeInfo, at: Rect): AccessibilityNodeInfo? {
        var n: AccessibilityNodeInfo? = node
        repeat(3) {
            val b = Rect().also { n?.getBoundsInScreen(it) }
            if (b.width().toLong() * b.height() > at.width().toLong() * at.height() * 6) return null
            if (n?.isClickable == true) return n
            n = n?.parent
        }
        return null
    }

    private fun tap(at: Rect) = gesture(at.exactCenterX(), at.exactCenterY(), at.exactCenterX(), at.exactCenterY() + 1, 60)

    /** Towards the side with the most room. */
    private fun swipe(at: Rect): Boolean {
        val width = resources.displayMetrics.widthPixels
        val x = at.exactCenterX()
        val to = if (x > width / 2f) x - width * 0.45f else x + width * 0.45f
        return gesture(x, at.exactCenterY(), to, at.exactCenterY(), 300)
    }

    private fun gesture(x: Float, y: Float, toX: Float, toY: Float, millis: Long): Boolean = runCatching {
        val path = Path().apply { moveTo(x, y); lineTo(toX, toY) }
        dispatchGesture(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, millis)).build(), null, null)
    }.onFailure { Log.w(TAG, "Gesture refused: $it") }.getOrDefault(false)

    private fun describe(pkg: String, title: String): String {
        val out = StringBuilder("windows ${windows.joinToString(",") { "${it.type}:${it.root?.packageName}" }}")
        for (root in roots(pkg)) for (n in all(root)) {
            val label = label(n)
            val id = id(n)
            if (id.isEmpty() && label.isEmpty() && !n.isClickable) continue
            val at = Rect().also { n.getBoundsInScreen(it) }
            // A name or a time only counts by its length.
            val text = if (label != title && AlarmScreen.isButtonWord(label)) label else "${label.length}"
            out.append("\n${n.className?.toString()?.substringAfterLast('.')} $id [$text]${if (n.isClickable) " click" else ""}${if (n.isVisibleToUser) "" else " hidden"} ${at.toShortString()}")
        }
        return out.toString()
    }
}
