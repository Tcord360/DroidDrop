package com.photosync.android.dex

import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import android.system.Os
import com.photosync.android.control.VideoSize
import org.json.JSONObject
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileDescriptor
import java.io.FileOutputStream
import java.io.IOException
import java.io.PrintStream
import java.nio.ByteBuffer
import kotlin.system.exitProcess

/**
 * DeX on the Mac: makes a display that Samsung's DeX starts on, sends its picture, and gives it a mouse and a keyboard.
 *
 * This isn't part of the running app. The Mac starts it over adb (DexScreen.swift), as the user "shell", because only that
 * one may make such a display:
 *
 *     CLASSPATH=<this app's apk> app_process / com.photosync.android.dex.DexServer 1920x1200/160
 *
 * After that come, if given, the way to make the display ("auto", "display" or "overlay") and how many megabits a second the
 * picture may take. Without a cable [DexHelper] starts this instead.
 *
 * Messages go over standard input and output, framed like the ones between phone and Mac (README.md). When the Mac hangs up
 * or the cable comes out, Android often kills this at once, so a second process puts everything back ([afterwards]).
 *
 * How to do this without being an app was learned from scrcpy (github.com/Genymobile/scrcpy, Apache License 2.0).
 */
object DexServer {
    /** Samsung's first version where DeX starts on a display like this. */
    private const val ONE_UI_8 = 80000
    /** From here on, windows only work on displays that can switch between mirroring and their own content. */
    private const val ONE_UI_8_5 = 80500

    private val out = FileOutputStream(FileDescriptor.out)
    private lateinit var shell: Shell
    private lateinit var leftovers: Leftovers
    private var picture: VirtualDisplay? = null
    private var hands: Hands? = null
    /** Kept, because its input closes when this is thrown away. */
    private var helper: Process? = null
    private var displayId = -1
    @Volatile private var wantsKeyFrame = false
    @Volatile private var ended = false
    private val lock = Any()

    @JvmStatic
    fun main(args: Array<String>) {
        // Whatever Android prints would end up between our messages.
        System.setOut(PrintStream(FileOutputStream(FileDescriptor.err)))
        // Android would end this at once, and leave the display and the settings as they are.
        Thread.setDefaultUncaughtExceptionHandler { _, e -> failed(e) }
        if (args.firstOrNull() == "afterwards") return afterwards(args[1])
        try {
            val (size, dpi) = parse(args.firstOrNull() ?: "")
            @Suppress("DEPRECATION")
            Looper.prepareMainLooper()
            shell = Shell()
            leftovers = Leftovers(shell)
            // From a time that was cut off. If the one before this is still busy putting things back, it goes first.
            if (waitFor(5_000) { leftovers.claim() }) {
                leftovers.putBack()
                leftovers.unclaim()
            }
            refusal()?.let { why -> return end(JSONObject().put("t", "error").put("code", why)) }
            ProcessBuilder("app_process", "/", DexServer::class.java.name, "afterwards", Hands.PORT)
                .redirectOutput(File("/dev/null")).redirectError(File("/dev/null")).start().also { helper = it }
            Thread({ run(size, dpi, args.getOrNull(1) ?: "auto", args.getOrNull(2)?.toIntOrNull()?.coerceIn(2, 60) ?: 24) }, "dex").start()
            Looper.loop()
        } catch (e: Throwable) { failed(e) }
    }

    /** Another process, which waits until the first is gone, however that happened, and puts everything back. */
    private fun afterwards(port: String) {
        runCatching { Os.setsid() } // or it's killed together with the first
        try {
            @Suppress("DEPRECATION")
            Looper.prepareMainLooper()
            val shell = Shell()
            val leftovers = Leftovers(shell)
            waitFor(10_000) { leftovers.claim() }
            while (System.`in`.read() != -1) { /* It ends when the first process does. */ }
            runCatching { shell.untie(port) }
            leftovers.putBack()
        } finally { exitProcess(0) }
    }

    /** "1920x1200/160" */
    fun parse(text: String): Pair<VideoSize, Int> {
        val m = Regex("(\\d{3,4})x(\\d{3,4})/(\\d{2,3})").matchEntire(text) ?: throw IllegalArgumentException("Not a size: $text")
        val (w, h, dpi) = m.destructured
        return VideoSize.fit(w.toInt(), h.toInt(), 3840) to dpi.toInt()
    }

    private fun refusal(): String? = when {
        shell.isSamsung && shell.oneUI < ONE_UI_8 -> "old-one-ui"
        Build.VERSION.SDK_INT < 36 -> "old-android"
        else -> null
    }

    private fun run(size: VideoSize, dpi: Int, way: String, megabits: Int) {
        try {
            shell.wake()
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            codec.configure(format(size, megabits), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = codec.createInputSurface()
            codec.start()

            val needsSwitch = shell.oneUI >= ONE_UI_8_5 || Build.VERSION.SDK_INT >= 37
            var used = "display"
            if (way != "overlay") {
                picture = shell.newDisplay("DeX", size, dpi, surface, needsSwitch)
                displayId = picture!!.display.displayId
                // Older versions can't say; there it's only sure when windows never needed this.
                if (way == "auto" && needsSwitch && !waitFor(2_000) { shell.hasWindows(displayId) ?: (Build.VERSION.SDK_INT >= 37) }) {
                    picture!!.release()
                    picture = null
                }
            }
            if (picture == null) {
                // The way Android's developer options pretend there's a second screen. The phone shows a small copy of it.
                used = "overlay"
                val before = shell.displays().toSet()
                leftovers.change("global", "overlay_display_devices", "${size.width}x${size.height}/$dpi${if (shell.isSamsung) ",hdmi" else ""}")
                if (!waitFor(10_000) { shell.displays().any { it !in before && shell.isOverlay(it) } }) throw IOException("Android made no second display")
                displayId = shell.displays().first { it !in before && shell.isOverlay(it) }
                picture = shell.mirror("DeX picture", size, displayId, surface)
            }
            if (shell.oneUI >= ONE_UI_8_5) shell.command("wm", "set-display-windowing-mode", "-d", "$displayId", "5") // apps in windows
            shell.hideKeyboard(displayId)
            // The Mac already did that to what comes from its trackpad.
            leftovers.change("system", "mouse_pointer_acceleration_enabled", "0")
            // Android 16 ignores that before 16 QPR2 (One UI 8.5), and makes fast movements almost five times as big.
            // This much slower, a normal movement stays about as big as on the Mac.
            leftovers.change("system", "pointer_speed", if (shell.hasFlatMouse()) "0" else "-4")
            hands = Hands(shell, displayId)

            send(JSONObject().put("t", "dex").put("dex", shell.isSamsung).put("display", displayId).put("way", used)
                .put("android", Build.VERSION.SDK_INT).put("oneui", shell.oneUI))
            Thread({ listen() }, "dex-mac").start()
            Thread({ look() }, "dex-look").apply { isDaemon = true; start() }
            film(codec, size)
        } catch (e: Throwable) { failed(e) }
    }

    private fun waitFor(ms: Long, check: () -> Boolean): Boolean {
        val end = SystemClock.elapsedRealtime() + ms
        while (!check()) {
            if (SystemClock.elapsedRealtime() > end) return false
            Thread.sleep(100)
        }
        return true
    }

    // ---- The Mac ----

    @Synchronized
    private fun send(header: JSONObject, payload: ByteArray = ByteArray(0)) {
        val json = header.toString().toByteArray()
        out.write(ByteBuffer.allocate(8 + json.size + payload.size).putInt(4 + json.size + payload.size).putInt(json.size).put(json).put(payload).array())
    }

    private fun listen() {
        val input = DataInputStream(FileInputStream(FileDescriptor.`in`).buffered())
        try {
            while (true) {
                val frame = ByteArray(input.readInt().also { if (it !in 4..65536) throw IOException("Bad message") })
                input.readFully(frame)
                val length = ByteBuffer.wrap(frame).int
                if (length !in 0..frame.size - 4) throw IOException("Bad message")
                val m = JSONObject(String(frame, 4, length))
                when (m.optString("t")) {
                    "mouse" -> hands?.mouse(m.optInt("b"), m.optInt("x"), m.optInt("y"), m.optInt("w"), m.optInt("h"))
                    "keys" -> hands?.keys(m.optInt("m"), m.optJSONArray("k")?.let { a -> List(a.length()) { a.optInt(it) } } ?: emptyList())
                    "key-frame" -> wantsKeyFrame = true
                    "wake" -> shell.wake()
                }
            }
        } catch (_: EOFException) { end() } catch (e: Throwable) { failed(e) }
    }

    /** Keeps the phone awake, because DeX stands still when it sleeps, and says whether it's locked. */
    private fun look() {
        var locked: Boolean? = null
        while (!ended) {
            shell.stayAwake()
            val now = shell.isLocked()
            if (now != locked) runCatching { send(JSONObject().put("t", "locked").put("on", now)) }.onFailure { return end() }
            locked = now
            Thread.sleep(1_000)
        }
    }

    private fun failed(e: Throwable) {
        System.err.println("DeX: $e")
        end(JSONObject().put("t", "error").put("code", "failed").put("error", "$e"))
    }

    private fun end(last: JSONObject? = null) {
        synchronized(lock) {
            if (ended) return
            ended = true
            // If the Mac stopped reading, this would wait forever.
            if (last != null) Thread { runCatching { send(last) } }.apply { isDaemon = true; start(); join(1_000) }
            runCatching { hands?.close() }
            runCatching { picture?.release() }
            runCatching { leftovers.putBack() }
        }
        exitProcess(0)
    }

    // ---- The picture ----

    private fun format(size: VideoSize, megabits: Int) = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, size.width, size.height).apply {
        setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        // Small text on a big screen, and usually a cable to carry it.
        setInteger(MediaFormat.KEY_BIT_RATE, megabits * 1_000_000)
        setInteger(MediaFormat.KEY_FRAME_RATE, 60)
        setFloat(MediaFormat.KEY_MAX_FPS_TO_ENCODER, 60f)
        setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 10)
        setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 100_000) // a still screen gets sharp
        setInteger(MediaFormat.KEY_PRIORITY, 0)
        setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        setInteger(MediaFormat.KEY_LATENCY, 1)
    }

    private fun film(codec: MediaCodec, size: VideoSize) {
        val info = MediaCodec.BufferInfo()
        while (!ended) {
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
            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) send(JSONObject().put("t", "format").put("w", size.width).put("h", size.height), bytes)
            else send(JSONObject().put("t", "frame").put("key", info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0), bytes)
        }
    }
}
