package com.photosync.android.cable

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
import java.util.Base64
import java.util.Random
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/** The phone's end of a connection that changes ways, against the stand-in Mac (steady_peer.py). */
class SteadyTest {
    private val script = listOf("src/test/steady_peer.py", "app/src/test/steady_peer.py").map(::File).firstOrNull { it.exists() }
    private val key = ByteArray(32) { it.toByte() }
    private lateinit var mac: Process
    private lateinit var echo: ServerSocket
    private var port = 0
    @Volatile private var cable = false
    private val wired = AtomicInteger()
    private val wifi = AtomicInteger()
    @Volatile private var knownKey = key

    private fun way(count: AtomicInteger) = Steady.Route(count === wired) { count.incrementAndGet(); Socket("127.0.0.1", port) }
    private val steady = Steady({ if (cable) listOf(way(wired), way(wifi)) else listOf(way(wifi)) }, { "phone" to knownKey }, graceMs = 3_000)

    @Before fun start() {
        assumeTrue(script != null && runCatching { ProcessBuilder("python3", "--version").start().waitFor() == 0 }.getOrDefault(false))
        echo = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        thread(isDaemon = true) {
            while (true) {
                val s = runCatching { echo.accept() }.getOrNull() ?: break
                thread(isDaemon = true) { runCatching { s.use { it.getInputStream().copyTo(it.getOutputStream()); it.shutdownOutput() } } }
            }
        }
        mac = ProcessBuilder("python3", script!!.path, "mac", "0", "echo=${echo.localPort}", "nobody=1", "--phone", "phone:" + Base64.getEncoder().encodeToString(key))
            .redirectError(ProcessBuilder.Redirect.INHERIT).start()
        port = mac.inputStream.bufferedReader().readLine().removePrefix("PORT ").toInt()
    }

    @After fun stop() {
        if (::mac.isInitialized) mac.destroy()
        if (::echo.isInitialized) echo.close()
    }

    private fun say(line: String) = mac.outputStream.run { write("$line\n".toByteArray()); flush() }
    private fun open() = Socket("127.0.0.1", steady.port("echo")!!).apply { soTimeout = 20_000 }
    private fun InputStream.exactly(n: Int) = ByteArray(n).also { java.io.DataInputStream(this).readFully(it) }

    /** Sends [size] bytes there and back while [meanwhile] happens. */
    private fun thereAndBack(size: Int, meanwhile: () -> Unit) {
        val data = ByteArray(size).also { Random(1).nextBytes(it) }
        open().use { s ->
            val sender = thread { s.getOutputStream().write(data); s.shutdownOutput() }
            val other = thread { meanwhile() }
            assertArrayEquals(data, s.getInputStream().exactly(size))
            assertEquals(-1, s.getInputStream().read())
            sender.join(); other.join()
        }
    }

    @Test fun carriesEverything() = thereAndBack(20_000_000) {}

    @Test fun goesOnWhenTheCableComesInAndOut() {
        thereAndBack(60_000_000) {
            repeat(6) {
                Thread.sleep(60)
                cable = !cable
                if (cable) steady.prefer() else say("drop")
            }
        }
        assertTrue("it used the cable ${wired.get()} times and Wi-Fi ${wifi.get()} times", wired.get() >= 1 && wifi.get() >= 2)
    }

    @Test fun movesToTheCableWithoutTraffic() {
        open().use { s ->
            s.getOutputStream().write(5); assertEquals(5, s.getInputStream().read())
            cable = true
            steady.prefer()
            Thread.sleep(300)
            assertEquals(1, wired.get())
            s.getOutputStream().write(6); assertEquals(6, s.getInputStream().read())
        }
    }

    @Test fun waitsForAWayButNotForever() {
        open().use { s ->
            s.getOutputStream().write(5); assertEquals(5, s.getInputStream().read())
            say("off")
            s.getOutputStream().write(6)
            Thread.sleep(1_000)
            say("on")
            assertEquals(6, s.getInputStream().read())
            say("off")
            assertEquals(-1, runCatching { s.getInputStream().read() }.getOrDefault(-1))
        }
    }

    @Test fun hangsUpWhenNobodyIsThereOrItIsAnotherMac() {
        assertEquals(-1, runCatching { Socket("127.0.0.1", steady.port("nobody")!!).use { it.getInputStream().read() } }.getOrDefault(-1))
        knownKey = ByteArray(32)
        assertEquals(-1, runCatching { open().use { it.getInputStream().read() } }.getOrDefault(-1))
    }

    @Test fun leavesAMacAloneThatIsTooOld() {
        ServerSocket(0, 5, InetAddress.getByName("127.0.0.1")).use { old ->
            thread(isDaemon = true) { runCatching { while (true) old.accept().use { it.getInputStream().read(ByteArray(4096)) } } }
            port = old.localPort
            assertEquals(-1, runCatching { open().use { it.getInputStream().read() } }.getOrDefault(-1))
            assertNull(steady.port("echo"))
        }
    }

    @Test fun isQuick() {
        open().use { s ->
            s.tcpNoDelay = true
            val start = System.nanoTime()
            repeat(500) { s.getOutputStream().write(it); assertEquals(it and 255, s.getInputStream().read()) }
            val each = (System.nanoTime() - start) / 500_000
            assertTrue("$each µs there and back", each < 5_000)
        }
    }
}
