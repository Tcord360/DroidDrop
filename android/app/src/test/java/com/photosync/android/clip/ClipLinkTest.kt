package com.photosync.android.clip

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.HttpURLConnection
import java.net.Socket
import java.net.URL

/** Talks to the stand-in Mac: `python3 src/test/clip_peer.py mac`. */
class ClipLinkTest {
    private val control = "http://127.0.0.1:8767"
    private fun serverUp() = runCatching { Socket("127.0.0.1", 8767).close() }.isSuccess
    private fun state() = JSONObject(URL("$control/").readText())
    private fun post(path: String, body: ByteArray) = (URL("$control$path").openConnection() as HttpURLConnection).run {
        requestMethod = "POST"; doOutput = true; outputStream.use { it.write(body) }
        JSONObject(inputStream.readBytes().decodeToString())
    }

    @Test fun pairsAndSyncsBothWays() {
        assumeTrue("No stand-in Mac on :8766", serverUp())
        var code = ""
        val mac = ClipLink.pair("127.0.0.1", 8766, "phone-1", "Pixel") { c, name -> assertEquals("Test Mac", name); code = c; true }
        assertEquals("both sides show the same code", state().getString("code"), code)

        ClipLink.connect("127.0.0.1", 8766, "phone-1", "Pixel", mac.key).use { link ->
            link.send(Clip("c1", Clip.TEXT, "text/plain", "Hoi Mac ☕".toByteArray(), System.currentTimeMillis()))
            assertEquals("ack", link.receive().type)
            val picture = ClipCrypto.randomBytes(3_000_000)
            link.send(Clip("c2", Clip.IMAGE, "image/png", picture, System.currentTimeMillis()))
            assertEquals("ack", link.receive().type)
            val clips = state().getJSONArray("clips")
            assertEquals("Hoi Mac ☕", clips.getJSONObject(clips.length() - 2).getString("text"))
            assertEquals(3_000_000, clips.getJSONObject(clips.length() - 1).getInt("size"))

            post("/text", "Hallo 👋".toByteArray())
            assertEquals("Hallo 👋", link.receive().payload.decodeToString())
            // The stand-in Mac answers once the picture is sent, which needs us to be reading.
            val posting = Thread { post("/image", picture) }.apply { start() }
            assertArrayEquals(picture, link.receive().payload)
            posting.join()
        }

        assertThrows(Exception::class.java) { ClipLink.connect("127.0.0.1", 8766, "phone-1", "Pixel", ByteArray(32)) }
        assertEquals("unknown-phone", assertThrows(RefusedException::class.java) {
            ClipLink.connect("127.0.0.1", 8766, "stranger", "Pixel", mac.key)
        }.code)
    }

    @Test fun cancellingDoesNotPair() {
        assumeTrue("No stand-in Mac on :8766", serverUp())
        assertThrows(Exception::class.java) { ClipLink.pair("127.0.0.1", 8766, "phone-2", "Pixel") { _, _ -> false } }
        assertThrows(RefusedException::class.java) { ClipLink.connect("127.0.0.1", 8766, "phone-2", "Pixel", ByteArray(32)) }
    }

    @Test fun recognizesCopyButtonsAndMessages() {
        for (s in listOf("Copy", "Copied to clipboard", "Kopiëren", "Gekopieerd naar klembord", "Link kopiëren", "Knippen", "Copy link"))
            assertTrue(s, CopyHints.matches(s))
        for (s in listOf("Copyright 2026", "Send", "Paste", "Plakken", "Photocopy shop", "", "x".repeat(200) + " copy"))
            assertFalse(s, CopyHints.matches(s))
    }
}
