package com.photosync.android.dex

import android.os.Build
import android.os.Looper
import android.os.Process
import org.json.JSONObject
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.PrintStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.system.exitProcess

/**
 * Tells the Mac where the fingers are while it mirrors this screen. No app may see touches meant for others, so like
 * [DexServer] this runs as the user "shell": the Mac starts it over adb (PhoneTouches.swift), or [DexHelper] does.
 *
 *     CLASSPATH=<this app's apk> app_process / com.photosync.android.dex.TouchServer
 *
 * It only reads the touchscreen, and ends when the other side hangs up. Messages are framed like [DexServer]'s.
 */
object TouchServer {
    /** What [DexHelper] is asked for in place of a size. */
    const val ASK = "touches"

    private val out = FileOutputStream(FileDescriptor.out)

    @JvmStatic
    fun main(args: Array<String>) {
        // Whatever Android prints would end up between our messages.
        System.setOut(PrintStream(FileOutputStream(FileDescriptor.err)))
        try {
            @Suppress("DEPRECATION")
            Looper.prepareMainLooper()
            val shell = Shell()
            val screens = TouchReader.screens(shell.command("getevent", "-lp"))
            send(JSONObject().put("t", "touches").put("screens", screens.size))
            for (screen in screens) Thread({ read(screen, shell) }, "touches").start()
            Thread({
                while (System.`in`.read() != -1) { /* It ends when the other side hangs up. */ }
                exitProcess(0)
            }, "touches-end").start()
            Looper.loop()
        } catch (e: Throwable) {
            System.err.println("Touches: $e")
            exitProcess(1)
        }
    }

    private fun read(screen: TouchReader.Companion.Screen, shell: Shell) {
        val reader = TouchReader(screen.maxX, screen.maxY)
        // A time (two longs), then type, code and value.
        val time = if (Build.VERSION.SDK_INT >= 23 && Process.is64Bit()) 16 else 8
        val piece = ByteArray((time + 8) * 64)
        var rotation = 0
        try {
            FileInputStream(screen.path).use { input ->
                while (true) {
                    val n = input.read(piece)
                    if (n < 0) break
                    val events = ByteBuffer.wrap(piece, 0, n).order(ByteOrder.nativeOrder())
                    for (at in 0..n - time - 8 step time + 8) {
                        for (t in reader.read(events.getShort(at + time).toInt(), events.getShort(at + time + 2).toInt(), events.getInt(at + time + 4))) {
                            // The picture can't turn under a finger that stays down, mostly; asking for each move costs too much.
                            if (t.kind == TouchReader.Kind.DOWN) rotation = shell.rotation(0)
                            val (x, y) = TouchReader.turned(t.x, t.y, rotation)
                            send(JSONObject().put("t", "touch").put("k", t.kind.name.lowercase()).put("i", t.finger)
                                .put("x", x.toDouble()).put("y", y.toDouble()))
                        }
                    }
                }
            }
        } catch (e: java.io.IOException) {
            System.err.println("Touches: $e")
        }
    }

    @Synchronized
    private fun send(header: JSONObject) {
        val json = header.toString().toByteArray()
        try {
            out.write(ByteBuffer.allocate(8 + json.size).putInt(4 + json.size).putInt(json.size).put(json).array())
        } catch (_: java.io.IOException) { exitProcess(0) }
    }
}
