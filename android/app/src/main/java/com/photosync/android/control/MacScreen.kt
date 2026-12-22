package com.photosync.android.control

import android.content.Context
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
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
    enum class Problem { NOT_ALLOWED, OFF, FAILED }
    data class State(val problem: Problem? = null, val width: Int = 0, val height: Int = 0, val displays: Int = 1)

    val state = MutableStateFlow(State())
    @Volatile private var player: Player? = null

    fun start(context: Context, surface: Surface) {
        stop()
        state.value = State()
        player = Player(context.applicationContext, surface)
        LinkService.send(JSONObject().put("t", "mac-screen-start"))
    }

    fun stop() {
        val p = player ?: return
        player = null
        p.stop()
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
            else -> { state.value = state.value.copy(problem = null, displays = h.optInt("displays", 1)); p.play(h.optString("id")) }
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
                            format.setByteBuffer("csd-0", ByteBuffer.wrap(m.payload))
                            format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                            if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                            val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                            codec = c
                            c.configure(format, surface, null, 0)
                            c.start()
                            drain = Thread({ show(c) }, "mac-screen-show").apply { start() }
                            waiting = true
                            state.value = state.value.copy(width = w, height = h)
                        }
                        "frame" -> {
                            val c = codec ?: continue
                            if (waiting && !m.header.optBoolean("key")) continue
                            waiting = false
                            var i = -1
                            while (i < 0 && !stopped) i = c.dequeueInputBuffer(100_000)
                            if (stopped) break
                            c.getInputBuffer(i)!!.put(m.payload)
                            c.queueInputBuffer(i, 0, m.payload.size, System.nanoTime() / 1000, 0)
                        }
                    }
                }
            } catch (e: Exception) {
                if (!stopped) { Log.w(PhoneScreen.TAG, "The Mac's screen ended: $e"); state.value = state.value.copy(problem = Problem.FAILED) }
            } finally {
                stopped = true
                end()
                link?.close()
            }
        }

        private fun show(codec: MediaCodec) {
            val info = MediaCodec.BufferInfo()
            try {
                while (!stopped && !Thread.interrupted()) {
                    val i = codec.dequeueOutputBuffer(info, 50_000)
                    if (i >= 0) codec.releaseOutputBuffer(i, true)
                }
            } catch (_: IllegalStateException) {} // stopped meanwhile
        }
    }
}
