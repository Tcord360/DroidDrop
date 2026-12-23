package com.photosync.android.control

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.ClipMessage
import com.photosync.android.link.LinkService
import com.photosync.android.link.LinkTunnels
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONObject
import java.nio.ByteBuffer

/** The Mac's screen on this phone. The Mac's side is MacScreen.swift. */
object MacScreen {
    enum class Problem { NOT_ALLOWED, OFF, FAILED, OLD_MAC, NO_DISPLAY }
    data class State(val problem: Problem? = null, val width: Int = 0, val height: Int = 0, val displays: Int = 1,
        /** The Mac waits for someone to say what the new display is for. */
        val asking: Boolean = false,
        /** How wide the Mac thinks a display of the phone's own is, in points. */
        val points: Int = 0)

    /** A display of the phone's own: this many pixels, and [tall] points high on the Mac. More points make everything smaller. */
    data class Extra(val width: Int, val height: Int, val tall: Int)

    val state = MutableStateFlow(State())

    /** What the Mac's pointer looks like: a picture, the size of the Mac's display it's made for, and where in it the tip is. */
    class Shape(val image: Bitmap, val width: Float, val height: Float, val tipX: Float, val tipY: Float, val displayWidth: Float)

    /** Hears about the pointer, on the main thread. Older Macs draw it in the picture instead, and say nothing. */
    interface Pointer {
        fun at(x: Float, y: Float)
        fun looksLike(shape: Shape)
    }
    var pointer: Pointer? = null
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var player: Player? = null
    private var extra: Extra? = null

    /** Shows one of the Mac's displays, or with [extra] one that the Mac gets for this phone. */
    fun start(context: Context, surface: Surface, extra: Extra? = null) {
        stop()
        this.extra = extra
        state.value = State()
        player = Player(context.applicationContext, surface)
        val m = JSONObject().put("t", "mac-screen-start").put("seen", true).put("pointer", extra == null)
        if (extra != null) m.put("extra", true).put("w", extra.width).put("h", extra.height).put("tall", extra.tall)
        LinkService.send(m)
    }

    fun stop() {
        val p = player ?: return
        player = null
        p.stop()
        // A display of the phone's own stays for a moment, so the windows on it don't move when the phone is only locked.
        LinkService.send(JSONObject().put("t", "mac-screen-stop").apply { if (extra != null) put("keep", true) })
    }

    /** Done with the phone's own display. */
    fun endExtra() {
        stop()
        extra = null
        LinkService.send(JSONObject().put("t", "mac-screen-stop"))
    }

    fun nextDisplay() = LinkService.send(JSONObject().put("t", "mac-screen-next"))

    /** The Mac's answer: where to get the video, or why not. */
    fun heard(m: ClipMessage) {
        val p = player ?: return
        val h = m.header
        when {
            !h.optBoolean("on") -> state.value = State(Problem.OFF)
            !h.optBoolean("allowed") -> state.value = State(Problem.NOT_ALLOWED)
            // An older Mac app would show a display it already has.
            extra != null && !h.optBoolean("extra") -> { stop(); state.value = State(Problem.OLD_MAC) }
            h.optBoolean("failed") -> state.value = State(Problem.NO_DISPLAY)
            h.optBoolean("waiting") -> state.value = state.value.copy(problem = null, asking = true)
            else -> { state.value = state.value.copy(problem = null, asking = false, displays = h.optInt("displays", 1), points = h.optInt("wide")); p.play(h.optString("id")); pointerAt(h) }
        }
    }

    private fun pointerAt(h: JSONObject) {
        if (h.has("x")) pointer?.at(h.optDouble("x").toFloat(), h.optDouble("y").toFloat())
    }

    private fun heardPointer(m: ClipMessage) {
        val h = m.header
        val image = if (m.payload.isEmpty()) null else BitmapFactory.decodeByteArray(m.payload, 0, m.payload.size)
        main.post {
            pointerAt(h)
            if (image != null) pointer?.looksLike(Shape(image, h.optDouble("w").toFloat(), h.optDouble("h").toFloat(),
                h.optDouble("tipX").toFloat(), h.optDouble("tipY").toFloat(), h.optDouble("of").toFloat()))
        }
    }

    private class Player(private val context: Context, private val surface: Surface) {
        @Volatile private var link: ClipLink? = null
        @Volatile private var stopped = false
        private var thread: Thread? = null

        fun play(id: String) {
            if (thread != null || stopped) return
            thread = Thread({ run(id) }, "mac-screen").apply { start() }
        }

        fun stop() {
            stopped = true
            val open = link
            // Closing touches the network, and the surface must not be used after this returns.
            Thread { open?.close() }.start()
            runCatching { thread?.join(800) }
        }

        private fun run(id: String) {
            var codec: MediaCodec? = null
            var drain: Thread? = null
            // Otherwise Android lets the Wi-Fi nap between pictures, and each nap is felt.
            val wifi = awakeWifi(context)
            fun end() { drain?.interrupt(); runCatching { drain?.join(300) }; codec?.run { runCatching { stop() }; release() }; codec = null }
            try {
                val open = LinkTunnels.open(context, id) ?: return
                link = open
                var waiting = true // for a picture that doesn't need earlier ones
                while (!stopped) {
                    val m = open.receive()
                    when (m.type) {
                        "format" -> {
                            end()
                            val w = m.header.getInt("w"); val h = m.header.getInt("h")
                            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h)
                            format.setByteBuffer("csd-0", ByteBuffer.wrap(H264.showAtOnce(m.payload)))
                            format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                            if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                            // The same for Samsung's and Qualcomm's decoders that don't know Android's name for it. Others ignore these.
                            format.setInteger("vendor.rtc-ext-dec-low-latency.enable", 1)
                            format.setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
                            val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                            codec = c
                            c.configure(format, surface, null, 0)
                            c.start()
                            drain = Thread({ show(c) }, "mac-screen-show").apply { start() }
                            waiting = true
                            state.value = state.value.copy(width = w, height = h)
                        }
                        "frame" -> {
                            val c = codec
                            if (c == null || waiting && !m.header.optBoolean("key")) { seen(open, m); continue }
                            waiting = false
                            var i = -1
                            while (i < 0 && !stopped) i = c.dequeueInputBuffer(100_000)
                            if (stopped) break
                            c.getInputBuffer(i)!!.put(m.payload)
                            c.queueInputBuffer(i, 0, m.payload.size, System.nanoTime() / 1000, 0)
                            seen(open, m)
                        }
                        "pointer" -> heardPointer(m)
                    }
                }
            } catch (e: Exception) {
                if (!stopped) { Log.w(PhoneScreen.TAG, "The Mac's screen ended: $e"); state.value = state.value.copy(problem = Problem.FAILED) }
            } finally {
                stopped = true
                end()
                link?.close()
                wifi?.let { runCatching { it.release() } }
            }
        }

        /** The Mac only sends more once the phone has had these, so pictures never queue up on the way. */
        private fun seen(open: ClipLink, m: ClipMessage) {
            if (m.header.has("n")) open.send(JSONObject().put("t", "seen").put("n", m.header.getLong("n")))
        }

        private fun show(codec: MediaCodec) {
            val info = MediaCodec.BufferInfo()
            try {
                while (!stopped && !Thread.interrupted()) {
                    var i = codec.dequeueOutputBuffer(info, 50_000)
                    if (i < 0) continue
                    // Several at once: only the newest is worth showing.
                    while (true) {
                        val next = codec.dequeueOutputBuffer(info, 0)
                        if (next == MediaCodec.INFO_TRY_AGAIN_LATER) break
                        if (next >= 0) { codec.releaseOutputBuffer(i, false); i = next }
                    }
                    codec.releaseOutputBuffer(i, true)
                }
            } catch (_: IllegalStateException) {} // stopped meanwhile
        }
    }
}
