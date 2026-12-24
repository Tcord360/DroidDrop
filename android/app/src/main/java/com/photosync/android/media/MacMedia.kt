package com.photosync.android.media

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.photosync.android.MainActivity
import com.photosync.android.R
import com.photosync.android.clip.ClipMessage
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import org.json.JSONObject

/**
 * What plays on the Mac, as a media session of this phone: Android's own player, the lock screen, watches and widget apps
 * show and control it like any other. It never takes audio focus, because no sound comes out of this phone, so music here
 * just goes on. Everything runs on the main thread.
 */
object MacMedia {
    private const val CHANNEL = "mac-media"
    private const val NOTIFICATION = 81
    private const val DISMISSED = "com.photosync.android.MAC_MEDIA_DISMISSED"

    private var session: MediaSession? = null
    private var track: Track? = null
    /** The Mac sends each picture once. */
    private var art = ""
    private var picture: Bitmap? = null
    /** Swiped away: not again until it plays something else, or plays again. */
    private var dismissed: Track? = null
    private var posted = ""
    private var listening = false

    /** For PhoneMedia: a player here that shows the Mac's playback as its own, like Spotify, is no news for the Mac. */
    val title: String? get() = track?.title
    val isPlaying: Boolean get() = track?.playing == true

    fun heard(context: Context, m: ClipMessage) {
        val new = Track.parse(m.header, SystemClock.elapsedRealtime())
        if (m.payload.isNotEmpty()) {
            art = new?.art.orEmpty()
            picture = BitmapFactory.decodeByteArray(m.payload, 0, m.payload.size)
        }
        show(context, new, if (new != null && new.art.isNotEmpty() && new.art == art) picture else null)
    }

    fun show(context: Context?, new: Track?, picture: Bitmap?) {
        track = new
        val gone = dismissed
        if (new == null || context == null) return end()
        if (gone != null) {
            if (gone.title == new.title && !(new.playing && !gone.playing)) {
                dismissed = new
                return
            }
            dismissed = null
        }
        val session = session ?: start(context).also { session = it }
        session.setMetadata(MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, new.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, new.artist.ifEmpty { new.app })
            .putString(MediaMetadata.METADATA_KEY_ALBUM, new.album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, if (new.duration > 0) new.duration else -1)
            .apply { if (picture != null) putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, picture) }
            .build())
        session.setPlaybackState(state(new))
        if (!session.isActive) session.isActive = true
        val now = listOf(new.title, new.artist, new.app, new.playing, new.can.sorted(), if (picture == null) "" else new.art).toString()
        if (now != posted) {
            posted = now
            context.getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification(context, session, new, picture))
        }
    }

    private fun end() {
        session?.run { isActive = false; release() }
        session = null
        dismissed = null
        posted = ""
        appContext?.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION)
    }

    private var appContext: Context? = null

    private fun start(context: Context): MediaSession {
        appContext = context
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Playing on your Mac", NotificationManager.IMPORTANCE_LOW))
        if (!listening) {
            listening = true
            ContextCompat.registerReceiver(context, object : BroadcastReceiver() {
                override fun onReceive(c: Context, intent: Intent) {
                    val was = track ?: return
                    end()
                    dismissed = was
                }
            }, IntentFilter(DISMISSED), ContextCompat.RECEIVER_NOT_EXPORTED)
        }
        return MediaSession(context, "DroidDrop: your Mac").apply {
            setCallback(buttons, Handler(Looper.getMainLooper()))
            setSessionActivity(open(context))
        }
    }

    private fun open(context: Context) = PendingIntent.getActivity(context, 3, Intent(context, MainActivity::class.java),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun state(t: Track): PlaybackState {
        var actions = 0L
        if (Track.PLAY in t.can) actions = actions or PlaybackState.ACTION_PLAY
        if (Track.PAUSE in t.can) actions = actions or PlaybackState.ACTION_PAUSE
        if (Track.PLAY in t.can && Track.PAUSE in t.can) actions = actions or PlaybackState.ACTION_PLAY_PAUSE
        if (Track.NEXT in t.can) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
        if (Track.PREVIOUS in t.can) actions = actions or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        if (Track.SEEK in t.can && t.duration > 0) actions = actions or PlaybackState.ACTION_SEEK_TO
        return PlaybackState.Builder().setActions(actions)
            .setState(if (t.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, t.position, if (t.playing) t.rate else 0f, t.at)
            .build()
    }

    /** From Android 13 on, Android draws its own buttons from the session; older versions and some launchers use these. */
    private fun notification(context: Context, session: MediaSession, t: Track, picture: Bitmap?): Notification {
        val mac = LinkPrefs(context).macName
        val style = Notification.MediaStyle().setMediaSession(session.sessionToken)
        val b = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.sym_music_note)
            .setContentTitle(t.title).setContentText(t.artist)
            .setSubText(if (t.app.isEmpty()) mac else "${t.app} · $mac")
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setShowWhen(false).setOnlyAlertOnce(true).setOngoing(t.playing)
            .setContentIntent(open(context))
            .setDeleteIntent(PendingIntent.getBroadcast(context, 1, Intent(DISMISSED).setPackage(context.packageName),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        picture?.let { b.setLargeIcon(it) }
        var shown = 0
        fun button(command: String, icon: Int, name: String) {
            if (command !in t.can) return
            val key = PendingIntent.getBroadcast(context, 10 + shown, Intent(PRESSED).setPackage(context.packageName).putExtra("do", command),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            b.addAction(Notification.Action.Builder(Icon.createWithResource(context, icon), name, key).build())
            shown++
        }
        listenForButtons(context)
        button(Track.PREVIOUS, android.R.drawable.ic_media_previous, "Previous")
        if (t.playing) button(Track.PAUSE, android.R.drawable.ic_media_pause, "Pause") else button(Track.PLAY, android.R.drawable.ic_media_play, "Play")
        button(Track.NEXT, android.R.drawable.ic_media_next, "Next")
        style.setShowActionsInCompactView(*IntArray(shown) { it })
        return b.setStyle(style).build()
    }

    private const val PRESSED = "com.photosync.android.MAC_MEDIA_BUTTON"
    private var hasButtons = false

    private fun listenForButtons(context: Context) {
        if (hasButtons) return
        hasButtons = true
        ContextCompat.registerReceiver(context, object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) { intent.getStringExtra("do")?.let { tell(it) } }
        }, IntentFilter(PRESSED), ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    private val buttons = object : MediaSession.Callback() {
        override fun onPlay() = tell(Track.PLAY)
        override fun onPause() = tell(Track.PAUSE)
        override fun onStop() = tell(Track.PAUSE)
        override fun onSkipToNext() = tell(Track.NEXT)
        override fun onSkipToPrevious() = tell(Track.PREVIOUS)
        override fun onSeekTo(pos: Long) = tell(Track.SEEK, pos)
    }

    private fun tell(command: String, position: Long? = null) {
        val t = track ?: return
        LinkService.send(JSONObject().put("t", "media-do").put("do", command).apply { position?.let { put("pos", it.coerceAtLeast(0)) } })
        // Shown at once; the Mac says how it really is.
        val now = SystemClock.elapsedRealtime()
        val then = t.copy(position = position ?: t.positionAt(now), at = now,
            playing = when (command) { Track.PLAY -> true; Track.PAUSE -> false; else -> t.playing })
        track = then
        session?.setPlaybackState(state(then))
    }
}
