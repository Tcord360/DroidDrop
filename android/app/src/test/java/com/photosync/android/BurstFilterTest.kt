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
}
