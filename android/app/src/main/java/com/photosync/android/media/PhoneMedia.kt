package com.photosync.android.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import com.photosync.android.link.PhoneNotifications
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/**
 * What plays on this phone, for the Mac. Android tells that to apps that may read notifications.
 * Runs on the main thread, except for the pictures.
 */
object PhoneMedia {
    private const val TAG = "Link"
    /** Apps that show here what a computer plays: KDE Connect, which GSConnect and Valent use too, and Zorin Connect. */
    private val computers = setOf("org.kde.kdeconnect_tp", "com.zorinos.zorin_connect")
    private val main = Handler(Looper.getMainLooper())
    private val pictures = Executors.newSingleThreadExecutor()

    private var context: Context? = null
    private var manager: MediaSessionManager? = null
    private val players = LinkedHashMap<MediaController, MediaController.Callback>()
    private var current: MediaController? = null
    /** The Mac wants to know. */
    private var wanted = false
    /** What each player with its sound elsewhere shows, and since when. */
    private val news = HashMap<MediaSession.Token, Pair<String, Long>>()
    private const val SURE = 3000L

    // What the Mac was told on this connection. Only touched on the pictures' thread.
    private var told: Track? = null
    private var silent = false
    private var sentArt = ""

    fun start(app: Context) {
        context = app
        if (manager != null) stopListening()
        listen()
    }

    fun stop() {
        stopListening()
        wanted = false
        pictures.execute(::forget)
    }

    private fun forget() { told = null; silent = false; sentArt = "" }

    fun asked(on: Boolean) {
        wanted = on
        pictures.execute(::forget)
        if (manager != null) stopListening()
        listen()
    }

    private val changed = MediaSessionManager.OnActiveSessionsChangedListener { follow(it.orEmpty()) }

    private fun listen() {
        val context = context ?: return
        if (!wanted) return
        if (!LinkPrefs(context).phoneMedia || !PhoneNotifications.isAllowed(context)) return look()
        val m = context.getSystemService(MediaSessionManager::class.java)
        runCatching {
            m.addOnActiveSessionsChangedListener(changed, PhoneNotifications.component(context), main)
            manager = m
            follow(m.getActiveSessions(PhoneNotifications.component(context)))
        }.onFailure { Log.w(TAG, "Can't see what plays: $it") }
    }

    private fun stopListening() {
        manager?.removeOnActiveSessionsChangedListener(changed)
        manager = null
        follow(emptyList())
    }

    /** Never our own session: that's the Mac's media, and would go round and round. Nor another computer's. */
    private fun follow(all: List<MediaController>) {
        val now = all.filter { it.packageName != context?.packageName && it.packageName !in computers }
        val tokens = now.map { it.sessionToken }.toSet()
        players.entries.removeAll { (player, callback) ->
            (player.sessionToken !in tokens).also { if (it) runCatching { player.unregisterCallback(callback) } }
        }
        val known = players.keys.map { it.sessionToken }.toSet()
        for (player in now) if (player.sessionToken !in known) {
            val callback = object : MediaController.Callback() {
                override fun onPlaybackStateChanged(state: PlaybackState?) = soon()
                override fun onMetadataChanged(metadata: MediaMetadata?) = soon()
                override fun onSessionDestroyed() = soon()
            }
            player.registerCallback(callback, main)
            players[player] = callback
        }
        soon()
    }

    /** Players change several things in a row for one song. */
    private fun soon() {
        main.removeCallbacks(looking)
        main.postDelayed(looking, 200)
    }
    private val looking = Runnable { look() }

    private fun look() {
        val context = context ?: return
        if (!wanted) return
        val now = SystemClock.elapsedRealtime()
        news.keys.retainAll(players.keys.map { it.sessionToken }.toSet())
        for (p in players.keys) {
            val what = "${title(p)}/${isPlaying(p)}"
            if (isElsewhere(p) && news[p.sessionToken]?.first != what) news[p.sessionToken] = what to now
        }
        // Spotify shows on every device what one of them plays, and can know it sooner than the Mac says it here.
        val unsure = players.keys.filter { isElsewhere(it) && now - (news[it.sessionToken]?.second ?: 0) < SURE }
        if (unsure.isNotEmpty()) {
            main.removeCallbacks(looking)
            main.postDelayed(looking, SURE)
            // What the Mac shows now stays until then.
            if (unsure.any { it.sessionToken == current?.sessionToken } && players.keys.none { it !in unsure && !repeatsMac(it) && isPlaying(it) }) return
        }
        val usable = players.keys.filter { title(it) != null && it !in unsure && !repeatsMac(it) }
        val player = usable.firstOrNull { isPlaying(it) } ?: usable.firstOrNull { it.sessionToken == current?.sessionToken } ?: usable.firstOrNull()
        current = player
        val meta = player?.metadata
        val track = player?.let { track(context, it) }
        pictures.execute { tell(context, track, meta) }
    }

    /** The Mac's own playback, shown by an app here: it would come back to the Mac as if it were the phone's. */
    private fun repeatsMac(p: MediaController) =
        (title(p).equals(MacMedia.title, ignoreCase = true) && (MacMedia.isPlaying || !isPlaying(p) || isElsewhere(p))) || (isElsewhere(p) && MacMedia.isPlaying)

    fun macChanged() { if (wanted) soon() }

    private fun title(p: MediaController): String? = p.metadata?.let {
        it.getString(MediaMetadata.METADATA_KEY_TITLE)?.ifBlank { null } ?: it.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)?.ifBlank { null }
    }

    /** The sound comes out of something else, like a speaker, or the Mac. */
    private fun isElsewhere(p: MediaController) = p.playbackInfo?.playbackType == MediaController.PlaybackInfo.PLAYBACK_TYPE_REMOTE

    private fun isPlaying(p: MediaController) = when (p.playbackState?.state) {
        PlaybackState.STATE_PLAYING, PlaybackState.STATE_BUFFERING, PlaybackState.STATE_FAST_FORWARDING, PlaybackState.STATE_REWINDING,
        PlaybackState.STATE_SKIPPING_TO_NEXT, PlaybackState.STATE_SKIPPING_TO_PREVIOUS -> true
        else -> false
    }

    private fun track(context: Context, p: MediaController): Track? {
        val m = p.metadata ?: return null
        val s = p.playbackState
        val now = SystemClock.elapsedRealtime()
        val playing = isPlaying(p)
        val rate = s?.playbackSpeed?.takeIf { it > 0 } ?: 1f
        var position = (s?.position ?: 0).coerceAtLeast(0)
        if (s?.state == PlaybackState.STATE_PLAYING && s.lastPositionUpdateTime > 0) position += ((now - s.lastPositionUpdateTime) * rate).toLong()
        val duration = m.getLong(MediaMetadata.METADATA_KEY_DURATION).coerceAtLeast(0)
        val actions = s?.actions ?: 0
        fun may(vararg any: Long) = any.any { actions and it != 0L }
        val can = buildSet {
            if (may(PlaybackState.ACTION_PLAY, PlaybackState.ACTION_PLAY_PAUSE)) add(Track.PLAY)
            if (may(PlaybackState.ACTION_PAUSE, PlaybackState.ACTION_PLAY_PAUSE)) add(Track.PAUSE)
            if (may(PlaybackState.ACTION_SKIP_TO_NEXT)) add(Track.NEXT)
            if (may(PlaybackState.ACTION_SKIP_TO_PREVIOUS)) add(Track.PREVIOUS)
            if (may(PlaybackState.ACTION_SEEK_TO) && duration > 0) add(Track.SEEK)
        }
        val app = runCatching { context.packageManager.run { getApplicationLabel(getApplicationInfo(p.packageName, 0)).toString() } }.getOrDefault("")
        fun text(key: String) = m.getString(key).orEmpty()
        return Track(title(p) ?: return null,
            text(MediaMetadata.METADATA_KEY_ARTIST).ifBlank { text(MediaMetadata.METADATA_KEY_ALBUM_ARTIST) }.ifBlank { text(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE) },
            text(MediaMetadata.METADATA_KEY_ALBUM), app, p.packageName, playing, position, now, duration, rate, can)
    }

    // ---- Telling the Mac ----

    private fun tell(context: Context, new: Track?, meta: MediaMetadata?) {
        if (new == null) {
            if (!silent) LinkService.send(JSONObject().put("t", "media").put("on", false))
            silent = true
            told = null
            return
        }
        val bitmap = meta?.let { runCatching { picture(context, it) }.getOrNull() }
        val track = new.copy(art = bitmap?.let(::name).orEmpty())
        val now = SystemClock.elapsedRealtime()
        if (told?.looksLike(track, now) == true) return
        told = track
        silent = false
        val payload = if (bitmap != null && track.art != sentArt) jpeg(bitmap) else ByteArray(0)
        if (payload.isNotEmpty()) sentArt = track.art
        LinkService.send(track.message(now)) { payload }
    }

    private fun picture(context: Context, m: MediaMetadata): Bitmap? {
        val found = sequenceOf(MediaMetadata.METADATA_KEY_ALBUM_ART, MediaMetadata.METADATA_KEY_ART, MediaMetadata.METADATA_KEY_DISPLAY_ICON)
            .firstNotNullOfOrNull { m.getBitmap(it) }
            ?: sequenceOf(MediaMetadata.METADATA_KEY_ALBUM_ART_URI, MediaMetadata.METADATA_KEY_ART_URI, MediaMetadata.METADATA_KEY_DISPLAY_ICON_URI)
                .mapNotNull { m.getString(it) }.filter { it.startsWith("content:") }
                .firstNotNullOfOrNull { uri -> runCatching { context.contentResolver.openInputStream(Uri.parse(uri)).use(BitmapFactory::decodeStream) }.getOrNull() }
            ?: return null
        val soft = if (found.config == Bitmap.Config.HARDWARE) found.copy(Bitmap.Config.ARGB_8888, false) else found
        val longest = maxOf(soft.width, soft.height)
        return if (longest <= 480) soft
        else Bitmap.createScaledBitmap(soft, (soft.width * 480 / longest).coerceAtLeast(1), (soft.height * 480 / longest).coerceAtLeast(1), true)
    }

    /** Android hands out a new copy of the picture each time, so look at what's on it. */
    private fun name(b: Bitmap): String {
        val pixels = IntArray(32 * 32)
        Bitmap.createScaledBitmap(b, 32, 32, true).getPixels(pixels, 0, 32, 0, 0, 32, 32)
        return "%dx%d-%08x".format(b.width, b.height, pixels.contentHashCode())
    }

    private fun jpeg(b: Bitmap): ByteArray = ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()

    // ---- Doing what the Mac asks ----

    fun run(command: String, position: Long) {
        val controls = current?.transportControls ?: return
        when (command) {
            Track.PLAY -> controls.play()
            Track.PAUSE -> controls.pause()
            Track.NEXT -> controls.skipToNext()
            Track.PREVIOUS -> controls.skipToPrevious()
            Track.SEEK -> if (position >= 0) controls.seekTo(position)
        }
        // The Mac shows at once what it asked for. If the player did something else, it has to hear that.
        main.postDelayed({ pictures.execute { told = null }; look() }, 1500)
    }
}
