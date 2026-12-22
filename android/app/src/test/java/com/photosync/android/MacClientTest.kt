package com.photosync.android

import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.Socket

/** Talks to a DroidDrop server on localhost:8765 (the Mac app, or test/mock_mac.py). */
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

        // Back up settings, "reinstall", pair again and restore.
        c.saveSettings(org.json.JSONObject().put("wifiOnly", false).put("cutoffMs", 42L))
        val pr2 = anon.pair("123456", "Pixel 9 Pro")
        assertEquals(1, pr2.previous.size)
        assertTrue(pr2.previous[0].hasSettings)
        val c2 = MacClient("127.0.0.1", 8765, pr2.token)
        val restored = c2.restore(pr2.previous[0].id)
        assertEquals(42L, restored.getLong("cutoffMs"))
        assertFalse(restored.getBoolean("wifiOnly"))
        // History came along: the video uploaded before the reinstall isn't requested again.
        assertEquals(setOf(keys[0]), c2.missing(keys))
    }
}
