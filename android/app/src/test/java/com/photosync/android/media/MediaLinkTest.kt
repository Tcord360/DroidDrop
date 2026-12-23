package com.photosync.android.media

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MediaLinkTest {
    private val song = Track("Song", "Band", app = "Music", pkg = "a.b", playing = true, position = 10_000, at = 1_000, duration = 60_000, can = setOf("play", "seek"), art = "x")

    @Test fun timeGoesBy() {
        assertEquals(15_000, song.positionAt(6_000))
        assertEquals(20_000, song.copy(rate = 2f).positionAt(6_000))
        assertEquals(10_000, song.copy(playing = false).positionAt(6_000))
        assertEquals("never past the end", 60_000, song.positionAt(1_000_000))
        assertEquals("a live stream has no end", 1_009_000, song.copy(duration = 0).positionAt(1_000_000))
    }

    @Test fun onlyRealChangesAreNews() {
        assertTrue(song.looksLike(song.copy(position = 15_100, at = 6_000), 7_000))
        assertFalse("seeked", song.looksLike(song.copy(position = 40_000, at = 6_000), 7_000))
        assertFalse(song.looksLike(song.copy(playing = false), 1_000))
        assertFalse(song.looksLike(song.copy(art = "y"), 1_000))
    }

    @Test fun arrivesAsItWasSent() {
        val got = Track.parse(JSONObject(song.message(6_000).toString()), 99)!!
        assertEquals(song.copy(position = 15_000, at = 99), got)
        assertEquals(0, Track.parse(song.copy(duration = 0).message(0), 0)!!.duration)
    }

    @Test fun strangeMessagesDoNoHarm() {
        fun parse(s: String) = Track.parse(JSONObject(s), 0)
        assertNull(parse("""{"on":false,"title":"x"}"""))
        assertNull(parse("""{"on":true}"""))
        val t = parse("""{"on":true,"title":"x","pos":-5,"dur":"no","rate":0,"can":["play","explode",3]}""")!!
        assertEquals(listOf(0L, 0L, setOf("play"), 1f), listOf(t.position, t.duration, t.can, t.rate))
    }
}
