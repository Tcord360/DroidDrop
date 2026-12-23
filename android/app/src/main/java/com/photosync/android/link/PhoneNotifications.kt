package com.photosync.android.link

import android.app.ActivityOptions
import android.app.Notification
import android.app.NotificationManager
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import com.photosync.android.media.MediaLink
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

        /** All notifications that show now, or none when we may not know. */
        fun active(): List<StatusBarNotification> = running?.let { l -> runCatching { l.activeNotifications.toList() }.getOrNull() }.orEmpty()

        fun reply(key: String, text: String) { running?.answer(key, text) }

        /**
         * Clicked on the Mac, with this screen showing there: does what a tap on the notification does, or opens its
         * app when it's gone. Android only allows that while one of our screens is in front, or Control from your Mac is on.
         */
        fun open(context: Context, key: String, pkg: String) {
            val listener = running
            val n = listener?.let { l -> runCatching { l.getActiveNotifications(arrayOf(key)) }.getOrNull()?.firstOrNull()?.notification }
            val tap = n?.contentIntent
            val opened = tap != null && runCatching {
                val options = if (Build.VERSION.SDK_INT >= 34) ActivityOptions.makeBasic()
                    .setPendingIntentBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED).toBundle() else null
                tap.send(context, 0, null, null, null, null, options)
            }.onFailure { Log.w(TAG, "Couldn't open the notification: $it") }.isSuccess
            if (opened) {
                if (n!!.flags and Notification.FLAG_AUTO_CANCEL != 0) dismiss(key)
                return
            }
            val app = context.packageManager.getLaunchIntentForPackage(pkg) ?: return
            runCatching { context.startActivity(app.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }.onFailure { Log.w(TAG, "Couldn't open $pkg: $it") }
        }
    }

    /** What the Mac was last told per notification, so progress ticks and re-posts don't repeat it. */
    private val shown = object : LinkedHashMap<String, String>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>) = size > 200
    }

    /** Answers sent from the Mac, per notification. */
    private val answers = HashMap<String, String>()

    override fun onListenerConnected() {
        running = this
        runCatching { activeNotifications.forEach { Alarms.posted(this, it) } } // one may be ringing already
        MediaLink.changed(this)
    }
    override fun onListenerDisconnected() { if (running === this) { running = null; Alarms.lost() } }
    override fun onDestroy() { if (running === this) { running = null; Alarms.lost() }; super.onDestroy() }

    override fun onNotificationPosted(sbn: StatusBarNotification, ranking: RankingMap) {
        if (Alarms.posted(this, sbn) || Alarms.isAnswered(this, sbn)) return
        val prefs = LinkPrefs(this)
        if (!prefs.sendNotifications || !LinkService.isConnected) return
        val n = sbn.notification
        val rank = Ranking()
        val importance = if (ranking.getRanking(sbn.key, rank)) rank.importance else NotificationManager.IMPORTANCE_DEFAULT
        if (!NoteFilter.wanted(sbn.packageName == packageName, n.flags, n.category, importance)) return
        NoteApps.sent(this, sbn.packageName)
        if (!prefs.noteChoice.sends(sbn.packageName)) return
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
            // For a click on the Mac: what's needed to find the same thing on the app's website.
            .put("time", sbn.postTime).put("when", n.`when`).put("group", n.extras.getBoolean(Notification.EXTRA_IS_GROUP_CONVERSATION))
            .put("msg", n.category == Notification.CATEGORY_MESSAGE ||
                n.extras.getString(Notification.EXTRA_TEMPLATE) == Notification.MessagingStyle::class.java.name)
        n.extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.let { header.put("sub", it.toString().take(200)) }
        n.shortcutId?.let { header.put("chat", it.take(200)) }
        AppSite.of(this, sbn.packageName)?.let { header.put("site", it) }
        // A sender's picture or just the app's icon: a Mac that shows the app's icon already doesn't need the second.
        header.put("photo", n.getLargeIcon() != null)
        LinkService.send(header) { icon(sbn) }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        Alarms.removed(sbn.key)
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
