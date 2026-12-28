package com.photosync.android.link

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.graphics.BitmapFactory
import androidx.core.app.NotificationCompat
import com.photosync.android.MainActivity
import com.photosync.android.R
import com.photosync.android.clip.ClipMessage

/** A notification of the Mac's, as it says it in "mac-note". */
data class MacNote(val key: String, val app: String, val title: String, val sub: String, val text: String, val time: Long) {
    /** What stands on the first line, and below it. */
    val heading: String get() = title.ifEmpty { app }
    val body: String get() = listOf(sub, text).filter { it.isNotEmpty() }.joinToString("\n")

    /** Whether this phone shows the same already, such as a chat message that came in on both. */
    fun isTwinOf(otherTitle: String, otherText: String): Boolean {
        val mine = plain(text)
        val theirs = plain(otherText)
        if (mine.isEmpty() || theirs.isEmpty()) return false
        val sameTitle = plain(title) == plain(otherTitle)
        if (mine == theirs) return sameTitle || mine.length >= 8
        // Apps shorten a text, or put who wrote it in front.
        return sameTitle && (mine in theirs || theirs in mine)
    }

    private fun plain(s: String) = s.lowercase().filter { it.isLetterOrDigit() }
}

/** The notifications here that are the Mac's. */
class MacNoteNotice(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    fun heard(m: ClipMessage) {
        val h = m.header
        val note = MacNote(h.optString("key"), h.optString("app"), h.optString("title"), h.optString("sub"), h.optString("text"), h.optLong("when"))
        if (note.key.isEmpty()) return
        val twin = PhoneNotifications.active().any {
            val extras = it.notification.extras
            it.packageName != context.packageName && note.isTwinOf(
                extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty(),
                extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty())
        }
        if (twin) return
        val macName = LinkPrefs(context).macName
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Your Mac's notifications", NotificationManager.IMPORTANCE_DEFAULT))
        val icon = if (m.payload.isEmpty()) null else BitmapFactory.decodeByteArray(m.payload, 0, m.payload.size)
        // A locked screen only says which app, unless the person shows everything there.
        val hidden = NotificationCompat.Builder(context, CHANNEL).setSmallIcon(R.drawable.ic_link)
            .setContentTitle(note.app).setContentText("Notification on $macName").build()
        manager.notify(note.key, ID, NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setLargeIcon(icon)
            .setContentTitle(note.heading)
            .setContentText(note.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(note.body))
            .setSubText(if (note.title.isEmpty()) macName else "${note.app} · $macName")
            .setWhen(note.time)
            .setShowWhen(true)
            .setGroup("mac-" + h.optString("id"))
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .setContentIntent(PendingIntent.getActivity(context, ID, MainActivity.macTab(context), PendingIntent.FLAG_IMMUTABLE))
            .setAutoCancel(true)
            .build())
    }

    /** It was cleared on the Mac. */
    fun gone(key: String) = manager.cancel(key, ID)

    fun clear() = manager.activeNotifications.filter { it.id == ID }.forEach { manager.cancel(it.tag, ID) }

    private companion object {
        const val CHANNEL = "mac-notes"
        const val ID = 43
    }
}
