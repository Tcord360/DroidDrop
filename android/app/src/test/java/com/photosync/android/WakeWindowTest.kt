package com.photosync.android

import org.junit.Assert.assertEquals
import org.junit.Test

class WakeWindowTest {
    private val hour = 3_600_000L

    @Test fun syncsJustAfterTheMacsNextWake() {
        val base = 1_766_000_000_000L / hour * hour          // some exact hour
        // 10 minutes past: next sync is at the next hour + 40 s
        assertEquals(base + hour + 40_000, WakeWindowScheduler.nextSyncTime(base + 10 * 60_000, 60))
        // 20 s past the hour: this hour's window is still coming up
        assertEquals(base + 40_000, WakeWindowScheduler.nextSyncTime(base + 20_000, 60))
        // every 15 minutes
        assertEquals(base + 15 * 60_000 + 40_000, WakeWindowScheduler.nextSyncTime(base + 60_000, 15))
    }
}
