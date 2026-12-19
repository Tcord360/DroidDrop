package com.photosync.android

import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.Socket

/** Talks to a PhotoSync server on localhost:8765 (the Mac app, or test/mock_mac.py). */
class MacClientTest {
    private fun serverUp() = runCatching { Socket("127.0.0.1", 8765).close() }.isSuccess

    @Test fun fullRoundTrip() {
        assumeTrue("No server on :8765", serverUp())
        val anon = MacClient("127.0.0.1", 8765)
        assertEquals("Test Mac", anon.ping())
        assertThrows(Exception::class.java) { anon.pair("000000", "Phone") }
        val pr = anon.pair("123456", "Pixel 9 Pro")

        val c = MacClient("127.0.0.1", 8765, pr.token)
        val keys = listOf("DCIM/Camera/IMG 1.jpg|5", "DCIM/Camera/VID_2.mp4|3000000")
        assertEquals(keys.toSet(), c.missing(keys))

        val big = ByteArray(3_000_000) { (it % 251).toByte() }
        var progress = 0L
        c.upload(keys[1], "VID_2 ü.mp4", "video/mp4", 1734600000000, big.size.toLong(), big.inputStream()) { progress += it }
        assertEquals(big.size.toLong(), progress)
        assertEquals(setOf(keys[0]), c.missing(keys))

        assertThrows(UnauthorizedException::class.java) { MacClient("127.0.0.1", 8765, "bad").missing(keys) }
    }
}
