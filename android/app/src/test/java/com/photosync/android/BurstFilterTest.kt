package com.photosync.android

import org.junit.Assert.assertEquals
import org.junit.Test

class BurstFilterTest {
    private fun kept(vararg names: String, folder: String = "DCIM/Camera"): List<String> {
        val frames = names.map { BurstFilter.Frame(folder, it) }
        return BurstFilter.keep(frames).sorted().map { names[it] }
    }

    @Test fun keepsOnlyTheCover() {
        assertEquals(listOf("20261221_091500_003_COVER.jpg"),
            kept("20261221_091500_001.jpg", "20261221_091500_002.jpg", "20261221_091500_003_COVER.jpg", "20261221_091500_004.jpg"))
    }

    @Test fun firstFrameWhenNoCover() {
        assertEquals(listOf("20261221_091500_001.jpg"),
            kept("20261221_091500_002.jpg", "20261221_091500_001.jpg", "20261221_091500_003.jpg"))
    }

    @Test fun normalPhotosAndSeparateBurstsUntouched() {
        assertEquals(
            listOf("20261221_091500.jpg", "20261221_091500(1).jpg", "IMG_1234.jpg",
                   "20261221_091500_001_COVER.jpg", "20261221_091501_001.jpg", "20261221_091502_005.jpg"),
            kept("20261221_091500.jpg", "20261221_091500(1).jpg", "IMG_1234.jpg",
                 "20261221_091500_001_COVER.jpg", "20261221_091500_002.jpg",
                 "20261221_091501_001.jpg", "20261221_091501_002.jpg",
                 "20261221_091502_005.jpg"))
    }

    @Test fun videosAreNeverBursts() {
        assertEquals(listOf("20261221_091500_001.mp4", "20261221_091500_002.mp4"),
            kept("20261221_091500_001.mp4", "20261221_091500_002.mp4"))
    }

    @Test fun burstStillBeingTakenWaits() {
        val now = 1_000_000L
        val frames = listOf(
            BurstFilter.Frame("DCIM/Camera", "20261221_091500_001.jpg", now - 3_000),
            BurstFilter.Frame("DCIM/Camera", "20261221_091500_002.jpg", now - 1_000),
            BurstFilter.Frame("DCIM/Camera", "IMG_1.jpg", now - 500),
        )
        val r = BurstFilter.filter(frames, now)
        assertEquals(setOf(2), r.keep)
        assertEquals(2, r.waiting)
        assertEquals(setOf(0, 2), BurstFilter.filter(frames, now + 20_000).keep)
    }

    @Test fun modes() {
        val names = listOf("20261221_091500_001.jpg", "20261221_091500_002_COVER.jpg", "IMG_1.jpg", "20261221_091600_001.jpg")
        val frames = names.map { BurstFilter.Frame("DCIM/Camera", it) }
        val far = Long.MAX_VALUE / 2
        assertEquals(setOf(1, 2, 3), BurstFilter.filter(frames, far, BurstMode.BEST).keep)
        assertEquals(setOf(0, 1, 2, 3), BurstFilter.filter(frames, far, BurstMode.ALL).keep)
        assertEquals(setOf(0, 1, 2, 3), BurstFilter.filter(frames, far, BurstMode.ALBUMS).keep)
        assertEquals("a lone _001 isn't a burst", setOf(2, 3), BurstFilter.filter(frames, far, BurstMode.NONE).keep)
        assertEquals("20261221_091500", BurstFilter.burstId("20261221_091500_002_COVER.jpg"))
        assertEquals(null, BurstFilter.burstId("IMG_1.jpg"))
    }
}
