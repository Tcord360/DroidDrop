package com.photosync.android.link

import android.app.Notification
import android.app.NotificationManager
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import org.json.JSONObject
import java.io.ByteArrayOutputStream

/** Which notifications are worth showing on the Mac. Kept free of Android calls so it can be tested. */
object NoteFilter {
    private val skippedCategories = setOf(Notification.CATEGORY_TRANSPORT, Notification.CATEGORY_PROGRESS,
        Notification.CATEGORY_SERVICE, Notification.CATEGORY_NAVIGATION, Notification.CATEGORY_CALL)

    fun wanted(ownPackage: Boolean, flags: Int, category: String?, importance: Int): Boolean =
        !ownPackage &&
            flags and (Notification.FLAG_ONGOING_EVENT or Notification.FLAG_FOREGROUND_SERVICE or
                Notification.FLAG_GROUP_SUMMARY or Notification.FLAG_LOCAL_ONLY) == 0 &&
            category !in skippedCategories &&
            importance >= NotificationManager.IMPORTANCE_DEFAULT // silent here, silent there
}

/** Passes notifications on to the Mac, and does what the person chose there. Android starts it once it's allowed. */
class PhoneNotifications : NotificationListenerService() {
    companion object {
        private const val TAG = "Link"
        @Volatile private var running: PhoneNotifications? = null

        fun isAllowed(context: Context) = context.packageName in NotificationManagerCompat.getEnabledListenerPackages(context)

        fun component(context: Context) = ComponentName(context, PhoneNotifications::class.java)

        /** Closed on the Mac: close it here too. */
        fun dismiss(key: String) { running?.let { l -> runCatching { l.cancelNotification(key) } } }

        fun reply(key: String, text: String) { running?.answer(key, text) }
    }

    /** What the Mac was last told per notification, so progress ticks and re-posts don't repeat it. */
    private val shown = object : LinkedHashMap<String, String>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>) = size > 200
    }

    /** Answers sent from the Mac, per notification. */
    private val answers = HashMap<String, String>()

    override fun onListenerConnected() { running = this }
    override fun onListenerDisconnected() { if (running === this) running = null }
    override fun onDestroy() { if (running === this) running = null; super.onDestroy() }

    override fun onNotificationPosted(sbn: StatusBarNotification, ranking: RankingMap) {
        if (!LinkPrefs(this).sendNotifications || !LinkService.isConnected) return
        val n = sbn.notification
        val rank = Ranking()
        val importance = if (ranking.getRanking(sbn.key, rank)) rank.importance else NotificationManager.IMPORTANCE_DEFAULT
        if (!NoteFilter.wanted(sbn.packageName == packageName, n.flags, n.category, importance)) return
        val title = n.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val text = (n.extras.getCharSequence(Notification.EXTRA_TEXT) ?: n.extras.getCharSequence(Notification.EXTRA_BIG_TEXT))
            ?.toString().orEmpty().take(1000)
        if (title.isEmpty() && text.isEmpty()) return
        if (shown.put(sbn.key, "$title\n$text") == "$title\n$text") return
        // Messaging apps add your own answer to the notification; that's no news for the Mac.
        if (synchronized(answers) { answers.remove(sbn.key) }.let { it != null && text.endsWith(it) }) return
        val app = runCatching { packageManager.getApplicationLabel(packageManager.getApplicationInfo(sbn.packageName, 0)).toString() }
            .getOrDefault(sbn.packageName)
        val header = JSONObject().put("t", "note").put("key", sbn.key).put("pkg", sbn.packageName).put("app", app)
            .put("title", title.take(200)).put("text", text).put("reply", replyAction(n) != null)
        LinkService.send(header) { icon(sbn) }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        if (shown.remove(sbn.key) != null) LinkService.send(JSONObject().put("t", "note-gone").put("key", sbn.key))
    }

    /** The sender's picture if there is one, otherwise the app's icon. */
    private fun icon(sbn: StatusBarNotification): ByteArray = runCatching {
        val drawable: Drawable = sbn.notification.getLargeIcon()?.loadDrawable(this)
            ?: packageManager.getApplicationIcon(sbn.packageName)
        val bitmap = Bitmap.createBitmap(128, 128, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, 128, 128)
        drawable.draw(Canvas(bitmap))
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }.getOrDefault(ByteArray(0))

    private fun replyAction(n: Notification): Notification.Action? =
        n.actions?.firstOrNull { a -> a.remoteInputs?.any { it.allowFreeFormInput } == true }

    private fun answer(key: String, text: String) {
        runCatching {
            val n = getActiveNotifications(arrayOf(key)).firstOrNull()?.notification ?: return
            val action = replyAction(n) ?: return
            val results = Bundle()
            action.remoteInputs.filter { it.allowFreeFormInput }.forEach { results.putCharSequence(it.resultKey, text) }
            val intent = Intent()
            RemoteInput.addResultsToIntent(action.remoteInputs, intent, results)
            synchronized(answers) { answers[key] = text }
            action.actionIntent.send(this, 0, intent)
        }.onFailure { Log.w(TAG, "Couldn't reply: $it") }
    }
}
