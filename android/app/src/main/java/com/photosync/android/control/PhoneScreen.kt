package com.photosync.android.control

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Display
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import com.photosync.android.R
import com.photosync.android.clip.ClipLink
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import com.photosync.android.link.LinkTunnels
import com.photosync.android.link.PhoneNotifications
import org.json.JSONObject

/**
 * Shows this phone's screen on the Mac. Android asks the person every time ([ScreenAskActivity]); after that
 * [ScreenService] sends the screen as video, over an encrypted connection of its own.
 */
object PhoneScreen {
    const val TAG = "Screen"
    private const val CHANNEL = "storage" // "Questions from your Mac"
    private const val NOTIFICATION = 83
    private const val ID = "id"

    private const val PATIENCE = 120_000L
    /** The question that still waits for a tap, and since when. */
    private var waiting: Pair<String, Long>? = null

    /** The notification that was clicked on the Mac, and its app. It opens once the Mac may see it. */
    private var note: Pair<String, String>? = null

    private var askedAt = -PATIENCE

    /** The person tapped Mirror here, so the app is in front and the question may come up by itself. */
    fun askedHere() { askedAt = SystemClock.elapsedRealtime() }

    /** The Mac wants to see the screen. [id] is how it recognizes the connection; [key] and [pkg] are the notification to open, if any. */
    fun ask(context: Context, id: String, key: String = "", pkg: String = "") {
        note = if (key.isEmpty()) null else key to pkg
        val open = Intent(context, ScreenAskActivity::class.java).putExtra(ID, id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        // Android only lets the question come up by itself while Control from your Mac is on.
        if ((PhoneControlService.isOn(context) || SystemClock.elapsedRealtime() - askedAt < 15_000) && runCatching { context.startActivity(open) }.isSuccess) return
        waiting = id to SystemClock.elapsedRealtime()
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Questions from your Mac", NotificationManager.IMPORTANCE_HIGH))
        nm.notify(NOTIFICATION, NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle("Show this screen on ${LinkPrefs(context).macName}?")
            .setContentText("Tap to choose. Your Mac asked for it.")
            .setAutoCancel(true).setTimeoutAfter(PATIENCE)
            .setContentIntent(PendingIntent.getActivity(context, 4, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            .build())
    }

    /**
     * The app came to the front. Android 16 puts an app's notifications in a bundle that only opens the app,
     * so a question that's still waiting comes up here too.
     */
    fun appOpened(activity: Activity) {
        val (id, since) = waiting ?: return
        if (SystemClock.elapsedRealtime() - since < PATIENCE)
            activity.startActivity(Intent(activity, ScreenAskActivity::class.java).putExtra(ID, id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        waiting = null
    }

    /** The person said yes, and [activity] is still in front, which Android wants for opening something. */
    fun openNote(activity: Activity) {
        note?.let { (key, pkg) -> PhoneNotifications.open(activity, key, pkg) }
        note = null
    }

    fun answered(context: Context) {
        waiting = null
        context.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION)
    }

    fun stop(context: Context) {
        answered(context)
        context.stopService(Intent(context, ScreenService::class.java))
    }

    fun refused(id: String) = LinkService.send(JSONObject().put("t", "screen-off").put("id", id))

    fun id(intent: Intent?): String = intent?.getStringExtra(ID) ?: ""
    fun start(context: Context, id: String, result: Int, data: Intent) = ContextCompat.startForegroundService(context,
        Intent(context, ScreenService::class.java).putExtra(ID, id).putExtra("result", result).putExtra("data", data))
}

/** Nothing but Android's own question. */
class ScreenAskActivity : ComponentActivity() {
    private val ask = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        val data = r.data
        if (r.resultCode == Activity.RESULT_OK && data != null) {
            PhoneScreen.start(this, PhoneScreen.id(intent), r.resultCode, data)
            PhoneScreen.openNote(this)
        } else PhoneScreen.refused(PhoneScreen.id(intent))
        finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        PhoneScreen.answered(this)
        if (savedInstanceState != null) return
        val manager = getSystemService(MediaProjectionManager::class.java)
        // The whole screen: with a single app there would be nothing to go back to.
        ask.launch(if (Build.VERSION.SDK_INT >= 34) manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            else manager.createScreenCaptureIntent())
    }
}

class ScreenService : Service() {
    private companion object {
        const val CHANNEL = "screen"
        const val NOTIFICATION = 84
        const val STOP = "com.photosync.android.STOP_SCREEN"
        const val LONGEST = 1920
    }

    private val main = Handler(Looper.getMainLooper())
    private var projection: MediaProjection? = null
    private var worker: Thread? = null
    @Volatile private var id = ""
    @Volatile private var link: ClipLink? = null
    @Volatile private var stopped = false
    @Volatile private var wantsKeyFrame = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == STOP) { stopSelf(); return START_NOT_STICKY }
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, "Your screen on your Mac", NotificationManager.IMPORTANCE_LOW))
        val data = IntentCompat.getParcelableExtra(intent, "data", Intent::class.java)
        try {
            ServiceCompat.startForeground(this, NOTIFICATION, notification(),
                if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else 0)
            id = PhoneScreen.id(intent)
            projection?.let { old -> projection = null; old.stop() }
            val p = getSystemService(MediaProjectionManager::class.java).getMediaProjection(intent.getIntExtra("result", 0), data!!)!!
            p.registerCallback(object : MediaProjection.Callback() {
                // The person stopped it from the status bar, or locked the phone.
                override fun onStop() { if (projection === p) stopSelf() }
            }, main)
            projection = p
            if (worker == null) worker = Thread({ run(p) }, "screen").apply { start() }
        } catch (e: Exception) {
            Log.w(PhoneScreen.TAG, "Couldn't start: $e")
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopped = true
        worker?.interrupt()
        val open = link
        Thread { open?.close() }.start()
        projection?.let { p -> projection = null; runCatching { p.stop() } }
        PhoneScreen.refused(id)
        super.onDestroy()
    }

    private fun notification(): Notification {
        val stop = PendingIntent.getService(this, 5, Intent(this, ScreenService::class.java).setAction(STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_link)
            .setContentTitle("${LinkPrefs(this).macName} shows this screen").setContentText("Encrypted, and only on your Mac")
            .setOngoing(true).addAction(0, "Stop", stop).build()
    }

    private fun screenSize() = Point().also {
        @Suppress("DEPRECATION")
        getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY).getRealSize(it)
    }

    /** How Android turned the picture (Surface.ROTATION_…), so the Mac can turn with it. */
    private fun quarters() = getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY).rotation

    // ---- Video ----

    private fun run(projection: MediaProjection) {
        var picture: VirtualDisplay? = null
        try {
            val open = LinkTunnels.open(this, id) ?: throw java.io.IOException("Not paired")
            link = open
            if (stopped) return
            // The Mac says when it lost the thread, and hangs up when its window closes.
            Thread({
                runCatching { while (true) if (open.receive().type == "key-frame") wantsKeyFrame = true }
                main.post { stopSelf() }
            }, "screen-answers").apply { isDaemon = true; start() }

            while (!stopped) {
                val screen = screenSize()
                val turn = quarters()
                val size = VideoSize.fit(screen.x, screen.y, LONGEST)
                Log.i(PhoneScreen.TAG, "Sending ${size.width}x${size.height}")
                val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                try {
                    codec.configure(format(size), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                    val surface = codec.createInputSurface()
                    codec.start()
                    val density = resources.displayMetrics.densityDpi
                    // One picture for the whole time: Android 14 doesn't allow a second.
                    picture?.run { resize(size.width, size.height, density); this.surface = surface }
                        ?: run { picture = projection.createVirtualDisplay("DroidDrop", size.width, size.height, density,
                            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, main) }
                    send(codec, open, size, screen, turn)
                    picture?.surface = null
                    surface.release()
                } finally {
                    runCatching { codec.stop() }
                    codec.release()
                }
            }
        } catch (e: Exception) {
            if (!stopped) Log.w(PhoneScreen.TAG, "Ended: $e")
        } finally {
            picture?.release()
            link?.close()
            main.post { stopSelf() }
        }
    }

    private fun format(size: VideoSize) = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, size.width, size.height).apply {
        setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        setInteger(MediaFormat.KEY_BIT_RATE, 10_000_000)
        setInteger(MediaFormat.KEY_FRAME_RATE, 60)
        setFloat(MediaFormat.KEY_MAX_FPS_TO_ENCODER, 60f)
        setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 10)
        // A still screen gets sharp, and the Mac always has a recent picture.
        setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 150_000)
        setInteger(MediaFormat.KEY_PRIORITY, 0)
        if (Build.VERSION.SDK_INT >= 29) setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        if (Build.VERSION.SDK_INT >= 26) setInteger(MediaFormat.KEY_LATENCY, 1)
    }

    /** Until the screen turns. When the network is slow, sending waits and Android skips pictures. */
    private fun send(codec: MediaCodec, open: ClipLink, size: VideoSize, screen: Point, turn: Int) {
        val info = MediaCodec.BufferInfo()
        var looked = SystemClock.elapsedRealtime()
        while (!stopped) {
            // Looking beats waiting for Android to tell: that can come before the new size is there, and only once.
            if (SystemClock.elapsedRealtime() - looked > 200) {
                if (screenSize() != screen || quarters() != turn) return
                looked = SystemClock.elapsedRealtime()
            }
            if (wantsKeyFrame) {
                wantsKeyFrame = false
                codec.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
            }
            val i = codec.dequeueOutputBuffer(info, 100_000)
            if (i < 0) continue
            val bytes = ByteArray(info.size)
            codec.getOutputBuffer(i)!!.run { position(info.offset); limit(info.offset + info.size); get(bytes) }
            codec.releaseOutputBuffer(i, false)
            if (bytes.isEmpty()) continue
            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0)
                open.send(JSONObject().put("t", "format").put("w", size.width).put("h", size.height).put("r", turn), bytes)
            else open.send(JSONObject().put("t", "frame").put("key", info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0), bytes)
        }
    }
}
