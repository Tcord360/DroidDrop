package com.photosync.android.media

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/** Something that plays, or is paused, here or on the Mac. Free of Android so it can be tested. [at] is on the same clock as the `now` it's compared with. */
data class Track(
    val title: String,
    val artist: String = "",
    val album: String = "",
    /** The app's name, and its id there. */
    val app: String = "",
    val pkg: String = "",
    val playing: Boolean = false,
    /** Where it was at the moment [at], in ms. */
    val position: Long = 0,
    val at: Long = 0,
    /** In ms; 0 for live streams and when the player doesn't say. */
    val duration: Long = 0,
    val rate: Float = 1f,
    val can: Set<String> = emptySet(),
    /** A name for the picture, that changes when the picture does. */
    val art: String = "",
) {
    fun positionAt(now: Long): Long {
        val p = if (playing) position + ((now - at) * rate.toDouble()).toLong() else position
        return p.coerceIn(0, if (duration > 0) duration else Long.MAX_VALUE)
    }

    /** Whether the other side would see a difference, apart from the time going by. */
    fun looksLike(other: Track, now: Long) =
        copy(position = 0, at = 0) == other.copy(position = 0, at = 0) && abs(positionAt(now) - other.positionAt(now)) < 1500

    fun message(now: Long): JSONObject = JSONObject().put("t", "media").put("on", true)
        .put("title", title.take(300)).put("artist", artist.take(300)).put("album", album.take(300)).put("app", app).put("pkg", pkg)
        .put("playing", playing).put("pos", positionAt(now)).put("rate", rate.toDouble()).put("can", JSONArray(can.sorted())).put("art", art)
        .apply { if (duration > 0) put("dur", duration) }

    companion object {
        const val PLAY = "play"
        const val PAUSE = "pause"
        const val NEXT = "next"
        const val PREVIOUS = "previous"
        const val SEEK = "seek"
        private val COMMANDS = setOf(PLAY, PAUSE, NEXT, PREVIOUS, SEEK)

        /** Null when the message says that nothing is playing. */
        fun parse(m: JSONObject, now: Long): Track? {
            val title = m.optString("title")
            if (!m.optBoolean("on") || title.isEmpty()) return null
            val can = m.optJSONArray("can")
            return Track(title, m.optString("artist"), m.optString("album"), m.optString("app"), m.optString("pkg"), m.optBoolean("playing"),
                m.optLong("pos").coerceAtLeast(0), now, m.optLong("dur").coerceAtLeast(0),
                m.optDouble("rate", 1.0).toFloat().takeIf { it > 0 && it <= 16 } ?: 1f,
                (0 until (can?.length() ?: 0)).map { can!!.optString(it) }.filterTo(LinkedHashSet()) { it in COMMANDS }, m.optString("art"))
        }
    }
}
