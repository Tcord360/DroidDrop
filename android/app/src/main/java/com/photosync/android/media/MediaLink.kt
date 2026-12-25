package com.photosync.android.media

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.photosync.android.clip.ClipMessage
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import org.json.JSONObject

/** Media controls both ways: what plays on the Mac shows here (MacMedia), and what plays here on the Mac (PhoneMedia). */
object MediaLink {
    private val main = Handler(Looper.getMainLooper())

    /** Connected to the Mac. */
    fun connected(context: Context) = main.post {
        PhoneMedia.start(context.applicationContext)
        LinkService.send(JSONObject().put("t", "media-ask").put("on", LinkPrefs(context).macMedia))
    }

    /** The Mac is gone: nobody can control what plays there. */
    fun lost() = main.post {
        PhoneMedia.stop()
        MacMedia.show(null, null, null)
    }

    /** The person changed a setting, or allowed reading notifications, which also covers what plays. */
    fun changed(context: Context) = main.post {
        if (!LinkService.isConnected) return@post
        PhoneMedia.start(context.applicationContext)
        val on = LinkPrefs(context).macMedia
        if (!on) MacMedia.show(null, null, null)
        LinkService.send(JSONObject().put("t", "media-ask").put("on", on))
    }

    fun handle(context: Context, m: ClipMessage) = main.post {
        when (m.type) {
            "media" -> if (LinkPrefs(context).macMedia) {
                MacMedia.heard(context.applicationContext, m)
                PhoneMedia.macChanged()
            }
            "media-ask" -> PhoneMedia.asked(m.header.optBoolean("on"))
            "media-do" -> PhoneMedia.run(m.header.optString("do"), m.header.optLong("pos", -1))
        }
    }
}
