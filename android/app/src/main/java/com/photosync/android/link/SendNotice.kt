package com.photosync.android.link

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.core.app.NotificationCompat
import com.photosync.android.MainActivity
import com.photosync.android.R

/** The notification about files for the Mac: a bar while they're sent, and which ones wait for the Mac. */
class SendNotice(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val prefs = LinkPrefs(context)
    private var startedAt = 0L
    private var shownAt = 0L
    private var finished = false
    private var count = 0
    private var name = ""
    private var waiting = ""
    /** Why the Mac refused a file, if it did. */
    @Volatile var problem: String? = null

    init {
        // High, so the bar comes on screen when it starts. Without a sound: it's no news.
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Files to your Mac", NotificationManager.IMPORTANCE_HIGH)
            .apply { setSound(null, null); enableVibration(false); setShowBadge(false) })
    }

    @Synchronized fun sending() {
        val p = Sending.progress.value ?: return // cancelled meanwhile
        val now = System.currentTimeMillis()
        if (startedAt == 0L) { startedAt = now; shownAt = 0; finished = false }
        count = p.count; name = p.name
        // What's there in a moment doesn't need a bar, and Android skips updates that come too fast.
        val all = p.sent >= p.total
        if (now - startedAt < 700 || (now - shownAt < 500 && (!all || finished))) return
        shownAt = now
        finished = all
        waiting = ""
        post(builder().setContentTitle(p.title).setContentText(p.detail).setSubText("${p.percent}%")
            .setProgress(100, p.percent, false)
            .setOngoing(true).setOnlyAlertOnce(true).setCategory(NotificationCompat.CATEGORY_PROGRESS)
            // Android 16 and newer: also in the status bar and on the lock screen. Older ones ignore it.
            .addExtras(Bundle().apply {
                putBoolean("android.requestPromotedOngoing", true)
                putString("android.shortCriticalText", "${p.percent}%")
            })
            .addAction(0, "Cancel", service(LinkService.CANCEL_FILES, 5)))
    }

    /** Nothing is being sent any more. */
    @Synchronized fun sent() {
        val shown = shownAt != 0L || waiting.isNotEmpty()
        startedAt = 0; shownAt = 0; waiting = ""
        val error = problem
        problem = null
        if (error != null) return post(builder().setContentTitle("A file didn't arrive").setContentText(error))
        if (!shown) return
        post(builder().setContentTitle(if (count == 1) name else "$count files")
            .setContentText("In ${prefs.inbox} on ${prefs.macName}").setSilent(true).setTimeoutAfter(6_000))
    }

    /** [items] go when the Mac is back. [unsent] were being sent when it went away, and only go when the person wants that. */
    @Synchronized fun waiting(items: List<Outbox.Item>, unsent: List<Outbox.Item>) {
        val bar = shownAt != 0L
        startedAt = 0; shownAt = 0
        val now = (unsent + items).joinToString { it.id }
        if (now == waiting && !bar) return // so one that was swiped away stays away
        waiting = now
        if (now.isEmpty()) return manager.cancel(ID)
        if (unsent.isNotEmpty()) post(builder().setContentTitle("${prefs.macName} isn't connected")
            .setContentText("${Outbox.describe(unsent)} ${if (unsent.size == 1) "wasn't" else "weren't"} sent")
            .addAction(0, "Send when it's back", service(LinkService.SEND_LATER, 6)).addAction(0, "Don't send", service(LinkService.CANCEL_FILES, 5)))
        else post(builder().setContentTitle("Waiting for ${prefs.macName}")
            .setContentText("${Outbox.describe(items)} ${if (items.size == 1) "goes" else "go"} when it's back")
            .setSilent(true).addAction(0, "Don't send", service(LinkService.CANCEL_FILES, 5)))
    }

    private fun builder() = NotificationCompat.Builder(context, CHANNEL).setSmallIcon(R.drawable.sym_upload)
        .setShowWhen(false).setAutoCancel(true)
        .setContentIntent(PendingIntent.getActivity(context, 4, MainActivity.macTab(context), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))

    private fun service(action: String, code: Int) = PendingIntent.getService(context, code, Intent(context, LinkService::class.java).setAction(action),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun post(b: NotificationCompat.Builder) { runCatching { manager.notify(ID, b.build()) } }

    private companion object { const val CHANNEL = "sending"; const val ID = 96 }
}
