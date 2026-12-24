package player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ComponentName
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.media.AudioAttributes
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.IBinder
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.util.Log

/** What a widget app has too: it's how Android lets an app see and control media. */
class Listener : NotificationListenerService()

/**
 * Started with the action "start" it plays a song without sound, and its buttons work. "stop" ends that.
 * "widget" does what a widget app would: presses `do` on what DroidDrop plays, and logs what it sees there.
 */
class PlayerService : Service() {
    private var session: MediaSession? = null
    private var song = 1
    private var name: String? = null
    private var playing = true
    private var position = 30_000L
    private var at = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("player", "Player", NotificationManager.IMPORTANCE_LOW))
        val note = Notification.Builder(this, "player").setSmallIcon(android.R.drawable.ic_media_play).setContentTitle("Test player")
        when (intent.action) {
            "start" -> {
                val s = session ?: MediaSession(this, "player").also { session = it; it.setCallback(buttons); it.isActive = true }
                song = 1; playing = true; position = 30_000
                name = intent.getStringExtra("title")
                // Like Spotify when another device plays.
                if (intent.getBooleanExtra("remote", false)) s.setPlaybackToRemote(object : VolumeProvider(VOLUME_CONTROL_ABSOLUTE, 10, 5) {})
                else s.setPlaybackToLocal(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())
                at = SystemClock.elapsedRealtime()
                startForeground(1, note.setStyle(Notification.MediaStyle().setMediaSession(s.sessionToken)).build())
                show()
            }
            "stop" -> { startForeground(1, note.build()); session?.release(); session = null; stopSelf() }
            "widget" -> { if (session == null) startForeground(1, note.build()); widget(intent.getStringExtra("do"), intent.getIntExtra("pos", 0)) }
        }
        return START_NOT_STICKY
    }

    private fun now() = if (playing) position + SystemClock.elapsedRealtime() - at else position

    private fun change(what: String, change: () -> Unit) {
        Log.i("Player", "pressed $what")
        position = now(); at = SystemClock.elapsedRealtime()
        change()
        show()
    }

    private val buttons = object : MediaSession.Callback() {
        override fun onPlay() = change("play") { playing = true }
        override fun onPause() = change("pause") { playing = false }
        override fun onSkipToNext() = change("next") { song++; position = 0 }
        override fun onSkipToPrevious() = change("previous") { song--; position = 0 }
        override fun onSeekTo(pos: Long) = change("seek") { position = pos }
    }

    private fun show() {
        val picture = Bitmap.createBitmap(900, 900, Bitmap.Config.ARGB_8888).apply { eraseColor(if (song == 1) Color.RED else Color.BLUE) }
        session?.setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, name ?: "Phone song $song")
            .putString(MediaMetadata.METADATA_KEY_ARTIST, "Phone band").putLong(MediaMetadata.METADATA_KEY_DURATION, 200_000)
            .putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, picture).build())
        session?.setPlaybackState(PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SEEK_TO or
                PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS)
            .setState(if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, position, if (playing) 1f else 0f, at).build())
    }

    private fun widget(press: String?, pos: Int) {
        val all = getSystemService(MediaSessionManager::class.java).getActiveSessions(ComponentName(this, Listener::class.java))
        val mac = all.firstOrNull { it.packageName == "com.photosync.android" }
        val m = mac?.metadata
        Log.i("Widget", "sees " + if (mac == null) "nothing" else listOf(m?.getString(MediaMetadata.METADATA_KEY_TITLE), m?.getString(MediaMetadata.METADATA_KEY_ARTIST),
            if (mac.playbackState?.state == PlaybackState.STATE_PLAYING) "playing" else "paused",
            m?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)?.width ?: 0).joinToString("/"))
        when (press) {
            "play" -> mac?.transportControls?.play()
            "pause" -> mac?.transportControls?.pause()
            "next" -> mac?.transportControls?.skipToNext()
            "seek" -> mac?.transportControls?.seekTo(pos.toLong())
        }
    }
}
