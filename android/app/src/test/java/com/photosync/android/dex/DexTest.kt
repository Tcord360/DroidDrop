package com.photosync.android.dex

import com.photosync.android.control.VideoSize
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class DexTest {
    @Test fun `a size comes with how big things are, in steps an encoder takes`() {
        assertEquals(VideoSize(1920, 1200) to 160, DexServer.parse("1920x1200/160"))
        assertEquals(VideoSize(2560, 1664) to 213, DexServer.parse("2560x1664/213"))
        assertEquals(VideoSize(1920, 1088) to 160, DexServer.parse("1920x1080/160"))
        assertThrows(IllegalArgumentException::class.java) { DexServer.parse("big; rm -rf /") }
    }

    @Test fun `the mouse says its buttons and how far it moved`() {
        assertArrayEquals(Hid.bytes("01 05 00 fc ff 00 00"), Hid.mouse(1, 5, -4, 0, 0))
        assertArrayEquals(Hid.bytes("00 ff 7f 01 80 7f 81"), Hid.mouse(0, 99_999, -99_999, 500, -500))
    }

    @Test fun `the keyboard says which keys are down`() {
        assertArrayEquals(Hid.bytes("01 00 06 00 00 00 00 00"), Hid.keys(1, listOf(6)))
        assertArrayEquals(Hid.bytes("00 00 01 01 01 01 01 01"), Hid.keys(0, listOf(4, 5, 6, 7, 8, 9, 10)))
    }

    @Test fun `Linux gets a device with its name, place and description`() {
        val m = ByteBuffer.wrap(Hid.create("DroidDrop mouse", "droiddrop:1", Hid.bytes("05 01"), 7)).order(ByteOrder.nativeOrder())
        fun text(at: Int, n: Int) = String(ByteArray(n) { m.get(at + it) })
        assertEquals(11, m.getInt(0))
        assertEquals("DroidDrop mouse", text(4, 15))
        assertEquals("droiddrop:1", text(132, 11))
        assertEquals(2, m.getShort(260).toInt())
        assertEquals(7, m.getInt(268))
        assertEquals(282, m.capacity())
    }
}
