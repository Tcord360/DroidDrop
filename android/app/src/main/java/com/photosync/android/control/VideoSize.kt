package com.photosync.android.control

/** A size that video encoders accept: not too big, and in steps of 16. */
data class VideoSize(val width: Int, val height: Int) {
    companion object {
        fun fit(width: Int, height: Int, longest: Int): VideoSize {
            val scale = minOf(1f, longest.toFloat() / maxOf(width, height))
            fun step(v: Int) = (Math.round(v * scale / 16) * 16).coerceAtLeast(16)
            return VideoSize(step(width), step(height))
        }
    }
}
