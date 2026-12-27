package com.photosync.android.dex

import com.photosync.android.dex.TouchReader.Kind.DOWN
import com.photosync.android.dex.TouchReader.Kind.MOVE
import com.photosync.android.dex.TouchReader.Kind.UP
import com.photosync.android.dex.TouchReader.Touch
import org.junit.Assert.assertEquals
import org.junit.Test

class TouchReaderTest {
    private val reader = TouchReader(1000, 2000)
    private fun abs(code: Int, value: Int) = assertEquals(emptyList<Touch>(), reader.read(3, code, value))
    private fun report() = reader.read(0, 0, 0)

    @Test fun aFingerGoesDownMovesAndGoesUp() {
        abs(TouchReader.TRACKING_ID, 7); abs(TouchReader.POSITION_X, 500); abs(TouchReader.POSITION_Y, 500)
        assertEquals(listOf(Touch(DOWN, 0, 0.5f, 0.25f)), report())
        abs(TouchReader.POSITION_Y, 1000)
        assertEquals(listOf(Touch(MOVE, 0, 0.5f, 0.5f)), report())
        assertEquals(emptyList<Touch>(), report())
        abs(TouchReader.TRACKING_ID, -1)
        assertEquals(listOf(Touch(UP, 0, 0.5f, 0.5f)), report())
    }

    @Test fun twoFingersAndLostEvents() {
        abs(TouchReader.TRACKING_ID, 1); abs(TouchReader.SLOT, 1); abs(TouchReader.TRACKING_ID, 2); abs(TouchReader.POSITION_X, 1000)
        assertEquals(listOf(Touch(DOWN, 0, 0f, 0f), Touch(DOWN, 1, 1f, 0f)), report())
        assertEquals(listOf(Touch(UP, 0, 0f, 0f), Touch(UP, 1, 1f, 0f)), reader.read(0, 3, 0))
    }

    @Test fun turnsWithThePicture() {
        // The top right of the screen as it's built is the top left after a quarter turn to the left.
        assertEquals(0f to 0f, TouchReader.turned(1f, 0f, 1))
        assertEquals(0f to 0f, TouchReader.turned(1f, 1f, 2))
        assertEquals(0f to 0f, TouchReader.turned(0f, 1f, 3))
    }

    @Test fun findsTheTouchscreen() {
        val printed = """
            add device 1: /dev/input/event2
              name:     "gpio_keys"
              events:
                KEY (0001): KEY_POWER
            add device 2: /dev/input/event5
              name:     "sec_touchscreen"
              events:
                ABS (0003): ABS_MT_SLOT           : value 0, min 0, max 9, fuzz 0, flat 0, resolution 0
                            ABS_MT_POSITION_X     : value 0, min 0, max 4095, fuzz 0, flat 0, resolution 0
                            ABS_MT_POSITION_Y     : value 0, min 0, max 8191, fuzz 0, flat 0, resolution 0
              input props:
                INPUT_PROP_DIRECT
        """.trimIndent()
        assertEquals(listOf(TouchReader.Companion.Screen("/dev/input/event5", 4095, 8191)), TouchReader.screens(printed))
        // An emulator's doesn't say it's on the screen.
        assertEquals(1, TouchReader.screens(printed.replace("INPUT_PROP_DIRECT", "<none>")).size)
        assertEquals(0, TouchReader.screens(printed.replace("INPUT_PROP_DIRECT", "INPUT_PROP_POINTER")).size)
    }
}
