package com.photosync.android.cable

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** The phone's end of the cable against the stand-in Mac (cable_peer.py). */
class CableMuxTest {
    private val script = listOf("src/test/cable_peer.py", "app/src/test/cable_peer.py").map(::File).firstOrNull { it.exists() }
    private lateinit var mac: Process
    private lateinit var echo: ServerSocket
    private var cablePort = 0
    private val answers = LinkedBlockingQueue<String>()
    private var mux: CableMux? = null
    private val doors = CableDoors { mux }

    @Before fun start() {
        assumeTrue(script != null && runCatching { ProcessBuilder("python3", "--version").start().waitFor() == 0 }.getOrDefault(false))
        echo = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        thread(isDaemon = true) {
            while (true) {
                val s = runCatching { echo.accept() }.getOrNull() ?: break
                thread(isDaemon = true) { runCatching { s.use { it.getInputStream().copyTo(it.getOutputStream()); it.shutdownOutput() } } }
            }
        }
        mac = ProcessBuilder("python3", script!!.path, "mac", "0", "echo=${echo.localPort}", "nobody=1", "--token", "secret")
            .redirectError(ProcessBuilder.Redirect.INHERIT).start()
        cablePort = mac.inputStream.bufferedReader().readLine().removePrefix("PORT ").toInt()
        plugIn()
    }

    @After fun stop() {
        if (::mac.isInitialized) mac.destroy()
        if (::echo.isInitialized) echo.close()
        mux?.end()
    }

    /** Hands over at most what Android's driver does, and hardly ever a whole message. */
    private class Pieces(private val from: InputStream) : InputStream() {
        override fun read() = from.read()
        override fun read(b: ByteArray, off: Int, len: Int) = from.read(b, off, minOf(len, 1 + (Math.random() * CableMux.LARGEST).toInt()))
    }

    private fun plugIn(slow: Boolean = false) {
        val cable = Socket("127.0.0.1", cablePort)
        val m = CableMux(Pieces(cable.getInputStream()), cable.getOutputStream(),
            { JSONObject().put("phone", "p").put("name", "Test").put("paired", Cable.hash("secret")) },
            { a -> answers.add(if (a == null) "gone" else if (a.optString("proof") == Cable.proof("secret", a.getString("session"))) "ours" else "other") }, slow)
        mux = m
        thread(isDaemon = true) { m.run() }
        assertEquals("ours", answers.poll(10, TimeUnit.SECONDS))
    }

    private fun roundTrip(size: Int) {
        val data = ByteArray(size) { (it * 31 + size).toByte() }
        Socket("127.0.0.1", doors.port("echo")).use { s ->
            s.soTimeout = 20_000
            thread { s.getOutputStream().write(data); s.shutdownOutput() }
            assertArrayEquals(data, s.getInputStream().readBytes())
        }
    }

    @Test fun carriesConnectionsSideBySide() {
        listOf(1, 505, 512, 1017, CableMux.LARGEST - CableMux.HEADER, CableMux.LARGEST, 3_000_000).forEach(::roundTrip)
        val failed = LinkedBlockingQueue<Throwable>()
        (1..12).map { n -> thread { runCatching { roundTrip(400_000 * n) }.onFailure(failed::add) } }.forEach { it.join() }
        failed.firstOrNull()?.let { throw it }
    }

    @Test fun oneThatNobodyReadsDoesNotHoldUpTheRest() {
        val stuck = Socket("127.0.0.1", doors.port("echo"))
        thread(isDaemon = true) { runCatching { stuck.getOutputStream().write(ByteArray(40_000_000)) } }
        Thread.sleep(500)
        roundTrip(2_000_000)
        stuck.close()
        roundTrip(2_000_000)
    }

    @Test fun hangsUpWhenNobodyAnswersThere() {
        for (name in listOf("nobody", "unknown")) Socket("127.0.0.1", doors.port(name)).use {
            it.soTimeout = 5_000
            assertEquals(-1, it.getInputStream().read())
        }
    }

    @Test fun pullingTheCableEndsEverythingAndItComesBack() {
        val port = doors.port("echo")
        val open = Socket("127.0.0.1", port).apply { soTimeout = 5_000 }
        open.getOutputStream().write(7)
        assertEquals(7, open.getInputStream().read())
        mac.outputStream.run { write("out\n".toByteArray()); flush() }
        assertEquals("gone", answers.poll(5, TimeUnit.SECONDS))
        assertTrue(runCatching { open.getInputStream().read() }.getOrElse { if (it is java.net.SocketTimeoutException) throw it else -1 } < 0)
        Socket("127.0.0.1", port).use {
            it.soTimeout = 5_000
            assertTrue(runCatching { it.getInputStream().read() }.getOrElse { e -> if (e is java.net.SocketTimeoutException) throw e else -1 } < 0)
        }
        mac.outputStream.run { write("in\n".toByteArray()); flush() }
        plugIn()
        assertEquals(port, doors.port("echo"))
        roundTrip(100_000)
    }

    @Test fun byBluetoothItEndsWhenNothingUsesIt() {
        mac.outputStream.run { write("out\n".toByteArray()); flush() }
        assertEquals("gone", answers.poll(5, TimeUnit.SECONDS))
        mac.outputStream.run { write("in\n".toByteArray()); flush() }
        plugIn(slow = true)
        val over = java.util.concurrent.CountDownLatch(1)
        mux!!.onEnd = { over.countDown() }
        roundTrip(300_000)
        assertTrue(over.await(40, TimeUnit.SECONDS))
    }

    @Test fun findsTheChannelInWhatAMacAnnounces() {
        assertEquals(193, Bluetooth.channel(java.util.UUID.fromString("D201DD09-7A5E-4B0C-9D1F-6C1B5A3E00C1")))
        assertNull(Bluetooth.channel(java.util.UUID.fromString("D201DD09-7A5E-4B0C-9D1F-6C1B5A3E0000")))
        assertNull(Bluetooth.channel(java.util.UUID.fromString("D201DD09-7A5E-4B0C-9D1F-6C1B5A4E00C1")))
    }

    @Test fun startsOverOnTheSameCable() {
        roundTrip(1000)
        mux!!.startOver()
        assertEquals("gone", answers.poll(5, TimeUnit.SECONDS))
        assertEquals("ours", answers.poll(10, TimeUnit.SECONDS))
        roundTrip(1_000_000)
    }

    /** See CableMux.write: a multiple of 512 that isn't a full piece would wait in the driver forever. */
    @Test fun piecesForUsbNeverEndOnAPacket() {
        val seen = LinkedBlockingQueue<Int>()
        val out = object : java.io.OutputStream() {
            override fun write(b: Int) = Unit
            override fun write(b: ByteArray, off: Int, len: Int) { seen.add(len) }
        }
        for (length in 0..600) {
            seen.clear()
            val m = CableMux(java.io.PipedInputStream(java.io.PipedOutputStream()), out, { JSONObject().put("name", "x".repeat(length)) }, {})
            thread(isDaemon = true) { runCatching { m.run() } }
            val n = seen.poll(5, TimeUnit.SECONDS)!!
            assertTrue("$n", n % 512 != 0 || n == CableMux.LARGEST)
            m.end()
        }
    }
}
