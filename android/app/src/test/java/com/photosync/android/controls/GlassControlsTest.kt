package com.photosync.android.controls

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassControlsTest {
    private val ready = Controls.Now(
        paired = true, on = true, running = true, connected = true, macName = "Mac mini",
        locked = false, files = true, dex = true, samsung = true,
        clipPaired = true, clipOn = true, clipConnected = true, photosPaired = true,
    )

    private fun all(now: Controls.Now) = Controls.all(now).associateBy { it.id }

    @Test fun idsNeverChange() = assertEquals(
        listOf("connection", "send_clipboard", "lock_mac", "trackpad", "mac_screen", "second_display", "mac_files", "sync_photos", "dex")
            .map { "droiddrop.$it" },
        Controls.all(Controls.Now()).map { it.id })

    @Test fun everythingWorksWhenConnected() {
        assertTrue(all(ready).values.all { it.enabled })
        assertEquals("Connected", all(ready)[Controls.CONNECTION]!!.status)
        assertTrue(all(ready)[Controls.CONNECTION]!!.on)
    }

    @Test fun nothingWorksBeforeSetUp() {
        val none = all(Controls.Now())
        assertTrue(none.values.none { it.enabled || it.on })
        assertEquals("Connect your Mac in DroidDrop first", Controls.whyNot(none[Controls.TRACKPAD]!!, Controls.Now()))
    }

    @Test fun bluetoothCarriesNoScreen() {
        val now = ready.copy(bluetooth = true)
        val c = all(now)
        assertTrue(c[Controls.TRACKPAD]!!.enabled)
        assertTrue(c[Controls.LOCK_MAC]!!.enabled)
        for (id in listOf(Controls.MAC_SCREEN, Controls.SECOND_DISPLAY, Controls.MAC_FILES, Controls.DEX)) {
            assertFalse(id, c[id]!!.enabled)
            assertEquals("Needs Wi-Fi", c[id]!!.status)
        }
    }

    @Test fun aLockedMacIsntLockedAgain() {
        val now = ready.copy(locked = true)
        val lock = all(now)[Controls.LOCK_MAC]!!
        assertFalse(lock.enabled)
        assertEquals("Locked", lock.status)
        assertEquals("Your Mac is already locked", Controls.whyNot(lock, now))
    }

    @Test fun whatShowsOrSendsNeedsUnlocking() {
        val open = all(ready).values.filter { !it.needsUnlock }.map { it.id }
        assertEquals(listOf(Controls.LOCK_MAC, Controls.SYNC_PHOTOS), open)
    }

    @Test fun aMacThatIsAway() {
        val now = ready.copy(connected = false, macName = "your Mac")
        assertEquals("Looking…", all(now)[Controls.CONNECTION]!!.status)
        assertEquals("Your Mac isn't connected", Controls.whyNot(all(now)[Controls.MAC_SCREEN]!!, now))
    }
}
