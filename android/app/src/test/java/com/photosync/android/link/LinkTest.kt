package com.photosync.android.link

import android.app.Notification
import com.photosync.android.clip.ClipMessage
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream

class LinkTest {
    private class Memory : FileReceiver.Target {
        override val output = ByteArrayOutputStream()
        var finished = false
        var abandoned = false
        override fun finish() { finished = true }
        override fun abandon() { abandoned = true }
    }

    private fun m(type: String, payload: ByteArray = ByteArray(0), size: Int = 0) =
        ClipMessage(JSONObject().put("t", type).put("id", "1").put("name", "../a:b.txt").put("size", size), payload)

    @Test fun putsAFileTogether() {
        val made = ArrayList<Memory>()
        var name = ""
        val r = FileReceiver { name = it; Memory().also(made::add) }
        assertNull(r.handle(m("file-begin", size = 5)))
        assertEquals("a_b.txt", name)
        assertNull(r.handle(m("file-data", "hel".toByteArray())))
        assertNull(r.handle(m("file-data", "lo".toByteArray())))
        assertEquals("file-ok", r.handle(m("file-end"))!!.getString("t"))
        assertEquals("hello", made.single().output.toString())
        assertTrue(made.single().finished && !made.single().abandoned)
        // The Mac missed the answer and sends it again: confirmed, not saved twice.
        assertEquals("file-ok", r.handle(m("file-begin", size = 5))!!.getString("t"))
        assertEquals(1, made.size)
    }

    @Test fun incompleteFilesAreThrownAway() {
        val made = ArrayList<Memory>()
        val r = FileReceiver { Memory().also(made::add) }
        r.handle(m("file-begin", size = 5))
        r.handle(m("file-data", "hel".toByteArray()))
        assertEquals("file-error", r.handle(m("file-end"))!!.getString("t"))
        assertTrue(made[0].abandoned && !made[0].finished)
        r.handle(m("file-begin", size = 5))
        r.reset()
        assertTrue(made[1].abandoned)
        assertEquals("file-error", FileReceiver { throw java.io.IOException("full") }.handle(m("file-begin"))!!.getString("t"))
    }

    @Test fun onlyRealNotificationsGoToTheMac() {
        val normal = 3
        assertTrue(NoteFilter.wanted(false, Notification.FLAG_AUTO_CANCEL, Notification.CATEGORY_MESSAGE, normal))
        assertFalse("our own", NoteFilter.wanted(true, 0, null, normal))
        assertFalse("ongoing", NoteFilter.wanted(false, Notification.FLAG_ONGOING_EVENT, null, normal))
        assertFalse("group header", NoteFilter.wanted(false, Notification.FLAG_GROUP_SUMMARY, null, normal))
        assertFalse("music player", NoteFilter.wanted(false, 0, Notification.CATEGORY_TRANSPORT, normal))
        assertFalse("silent", NoteFilter.wanted(false, 0, null, 2))
    }
}
