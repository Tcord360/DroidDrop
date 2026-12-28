package com.photosync.android.dex

import android.content.pm.ApplicationInfo
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.system.Os
import com.photosync.android.BuildConfig
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.system.exitProcess

/**
 * DeX on the Mac without a cable. Only the user "shell" may start DeX there, and only adb can become that one. So the Mac
 * starts this once over the cable (DexScreen.swift), and it stays until the phone restarts or USB debugging is turned off.
 *
 *     CLASSPATH=<this app's apk> setsid app_process / com.photosync.android.dex.DexHelper
 *
 * It gives the app a way to reach it ([DexDoor]) and listens to nobody else. The app connects it to the paired Mac
 * ([DexLine]). Shizuku (github.com/RikkaApps/Shizuku) showed that this can be done.
 */
object DexHelper {
    private const val PACKAGE = BuildConfig.APPLICATION_ID
    private lateinit var shell: Shell
    private var current: Process? = null
    /** [TouchServer], which runs beside DeX. */
    private var touches: Process? = null

    @JvmStatic
    fun main(args: Array<String>) {
        runCatching { Os.setsid() } // or it ends together with adb's connection
        try {
            @Suppress("DEPRECATION")
            Looper.prepareMainLooper()
            shell = Shell()
            Thread({ keepInTouch(Door()) }, "dex-helper").start()
            Looper.loop()
        } catch (e: Throwable) {
            System.err.println("DeX helper: $e")
            exitProcess(1)
        }
    }

    private fun app(): ApplicationInfo = shell.context.packageManager.getApplicationInfo(PACKAGE, 0)

    /** Tells the app that this is here, again each time it was away. It never starts the app: who closes that, wants it closed. */
    private fun keepInTouch(door: Door) {
        val mine = System.getenv("CLASSPATH")
        var failures = 0
        while (failures < 20) {
            try {
                app() // or it was removed
                if (ProcessBuilder("pidof", PACKAGE).start().waitFor() == 0) {
                    val answer = shell.call("$PACKAGE.dex", "helper", Bundle().apply {
                        putBinder("helper", door)
                        putString("from", mine)
                    }) ?: throw IllegalStateException("No answer")
                    when (answer.getString("answer")) {
                        "stay" -> {
                            val gone = CountDownLatch(1)
                            answer.getBinder("app")!!.linkToDeath({ gone.countDown() }, 0)
                            gone.await()
                        }
                        "renew" -> { // the app was updated
                            quietly("setsid", "app_process", "/", DexHelper::class.java.name)
                                .redirectInput(File("/dev/null")).redirectOutput(File("/dev/null")).start()
                            leave()
                        }
                        else -> leave() // there's one already
                    }
                }
                failures = 0
            } catch (e: Throwable) { // also for a moment while the app is updated
                System.err.println("DeX helper: $e")
                failures++
            }
            Thread.sleep(5_000)
        }
        leave()
    }

    /** With the app as it is now, because an update moves it. */
    private fun quietly(vararg command: String) = ProcessBuilder(*command).redirectError(File("/dev/null"))
        .apply { environment()["CLASSPATH"] = app().sourceDir }

    private fun leave() {
        hangUp(current)
        hangUp(touches)
        exitProcess(0)
    }

    @Synchronized
    private fun hangUp(p: Process?) {
        if (p == null) return
        if (p === current) current = null
        if (p === touches) touches = null
        runCatching { p.outputStream.close() } // then it puts everything back
        if (!p.waitFor(3, TimeUnit.SECONDS)) p.destroy()
    }

    /** Starts DeX, or for [TouchServer.ASK] the touches. Returns where its messages come from and where the Mac's go. */
    @Synchronized
    private fun open(size: String): Pair<ParcelFileDescriptor, ParcelFileDescriptor> {
        val p = if (size == TouchServer.ASK) {
            hangUp(touches)
            quietly("app_process", "/", TouchServer::class.java.name).start().also { touches = it }
        } else {
            DexServer.parse(size)
            hangUp(current)
            quietly("app_process", "/", DexServer::class.java.name, size, "auto", "12").start().also { current = it }
        }
        val (fromDex, dexSays) = ParcelFileDescriptor.createPipe()
        val (macSays, toDex) = ParcelFileDescriptor.createPipe()
        Thread({ pass(p.inputStream, ParcelFileDescriptor.AutoCloseOutputStream(dexSays)) }, "dex-out").start()
        Thread({ pass(ParcelFileDescriptor.AutoCloseInputStream(macSays), p.outputStream) }, "dex-in").start()
        return fromDex to toDex
    }

    /** Until either end hangs up; then the other does too. */
    private fun pass(from: InputStream, to: OutputStream) {
        val piece = ByteArray(65536)
        try {
            while (true) {
                val n = from.read(piece)
                if (n < 0) break
                to.write(piece, 0, n)
                to.flush()
            }
        } catch (_: java.io.IOException) {} finally {
            runCatching { to.close() }
            runCatching { from.close() }
        }
    }

    /** What the app can ask. */
    private class Door : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code != OPEN && code != QUIT) return super.onTransact(code, data, reply, flags)
            try {
                if (getCallingUid() != app().uid) throw SecurityException("Only for DroidDrop")
                if (code == QUIT) {
                    Thread { leave() }.start()
                    reply?.writeNoException()
                } else {
                    val (from, to) = open(data.readString() ?: "")
                    from.use { to.use { // the app gets copies
                        reply?.writeNoException()
                        reply?.writeFileDescriptor(from.fileDescriptor)
                        reply?.writeFileDescriptor(to.fileDescriptor)
                    } }
                }
            } catch (e: Exception) {
                reply?.setDataPosition(0)
                reply?.writeException(if (e is SecurityException || e is IllegalArgumentException) e else IllegalStateException("$e"))
            }
            return true
        }
    }

    const val OPEN = IBinder.FIRST_CALL_TRANSACTION
    const val QUIT = IBinder.FIRST_CALL_TRANSACTION + 1
}
