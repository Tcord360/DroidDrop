package com.photosync.android

import android.graphics.Bitmap
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.photosync.android.controls.GlassProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** The controls as Glass Center gets them: through ContentResolver.call. */
@RunWith(AndroidJUnit4::class)
class GlassTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    private fun call(method: String, id: String? = null, extras: Bundle? = null) =
        context.contentResolver.call(GlassProvider.URI, method, id, extras)!!

    @Suppress("DEPRECATION")
    @Test fun listsNineControlsQuickly() {
        call("list")
        val start = SystemClock.elapsedRealtime()
        val answer = call("list")
        val took = SystemClock.elapsedRealtime() - start
        Log.i("GlassTest", "list took $took ms")
        assertTrue("took $took ms", took < 100)
        val controls = answer.getParcelableArrayList<Bundle>("controls")!!
        assertEquals(9, controls.size)
        for (c in controls) {
            val icon = c.getParcelable<Bitmap>("icon")!!
            assertEquals(96, icon.width)
            assertEquals(96, icon.height)
            assertTrue(c.getString("name")!!.isNotEmpty())
        }
    }

    @Test fun aTapBeforeSetUpSaysWhy() {
        val answer = call("tap", "droiddrop.lock_mac")
        assertFalse(answer.getBoolean("ok"))
        assertEquals("Connect your Mac in DroidDrop first", answer.getString("message"))
    }

    @Test fun onlyGlassCenterWithItsOwnKey() {
        assertFalse(GlassProvider.isAllowed(context, null))
        assertFalse(GlassProvider.isAllowed(context, "com.example.other"))
        // The right name isn't enough: here it isn't installed, so there's no key to match.
        assertFalse(GlassProvider.isAllowed(context, GlassProvider.CALLER))
        assertTrue(Build.VERSION.SDK_INT >= 28)
    }
}
