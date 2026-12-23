package com.photosync.android.link

import android.content.Context
import com.photosync.android.Prefs
import com.photosync.android.cable.Cable
import com.photosync.android.clip.ClipLink

/** More encrypted connections to the Mac, for what would hold up the main one. */
object LinkTunnels {
    /** [id] tells the Mac what this one is for. Returns null when the phone isn't paired. */
    fun open(context: Context, id: String): ClipLink? {
        val prefs = LinkPrefs(context)
        val key = prefs.key ?: return null
        runCatching { return ClipLink.connect(Cable.STEADY, 0, prefs.phoneId, prefs.phoneName, key, id) }
        if (Cable.isUp) runCatching { return ClipLink.connect(Cable.LINK, 0, prefs.phoneId, prefs.phoneName, key, id) }
        val host = Prefs(context).host?.takeIf { it != Cable.HOST } ?: return null
        return ClipLink.connect(host, prefs.port, prefs.phoneId, prefs.phoneName, key, id)
    }
}
