package com.photosync.android

/**
 * Samsung saves every frame of a burst as its own file, named with the burst's
 * timestamp and a frame number, and marks the frame the phone picked as best:
 *
 *   20261221_091500_001.jpg, 20261221_091500_002.jpg, 20261221_091500_003_COVER.jpg, ...
 *
 * With "send only the best shot" on, only the cover goes to the Mac (or the first frame
 * if no cover is marked). Other frames can still be sent from Gallery › Share › PhotoSync.
 */
object BurstFilter {
    private val pattern = Regex("""^(\d{8}_\d{6})_(\d{3})(_COVER)?\.(jpe?g|heic|heif)$""", RegexOption.IGNORE_CASE)

    data class Frame(val folder: String, val name: String, val addedMs: Long = 0)

    /** Which files to send now, and how many burst frames are held back for a moment. */
    data class Result(val keep: Set<Int>, val waiting: Int)

    /** A burst still being written (a frame added in the last few seconds) waits, so the best shot is known. */
    const val SETTLE_MS = 10_000L

    fun keep(files: List<Frame>): Set<Int> = filter(files, nowMs = Long.MAX_VALUE / 2).keep

    /** Files that aren't burst frames are always kept. */
    fun filter(files: List<Frame>, nowMs: Long): Result {
        val keep = HashSet<Int>()
        var waiting = 0
        val bursts = HashMap<String, MutableList<Pair<Int, MatchResult>>>()
        files.forEachIndexed { i, f ->
            val m = pattern.matchEntire(f.name)
            if (m == null) keep += i else bursts.getOrPut("${f.folder}/${m.groupValues[1]}") { mutableListOf() } += i to m
        }
        for (frames in bursts.values) {
            if (frames.maxOf { files[it.first].addedMs } > nowMs - SETTLE_MS) { waiting += frames.size; continue }
            if (frames.size == 1) { keep += frames[0].first; continue }
            val cover = frames.firstOrNull { it.second.groupValues[3].isNotEmpty() }
            keep += (cover ?: frames.minBy { it.second.groupValues[2].toInt() }).first
        }
        return Result(keep, waiting)
    }
}
