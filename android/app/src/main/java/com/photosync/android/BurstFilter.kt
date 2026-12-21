package com.photosync.android

/**
 * Samsung saves every frame of a burst as its own file, named with the burst's
 * timestamp and a frame number, and marks the frame the phone picked as best:
 *
 *   20261221_091500_001.jpg, 20261221_091500_002.jpg, 20261221_091500_003_COVER.jpg, ...
 *
 * With "send only the best shot" on, only the cover goes to the Mac (or the first frame
 * if no cover is marked). Other frames can still be sent from Gallery › Share › DroidDrop.
 */
enum class BurstMode(val label: String, val description: String) {
    BEST("Best shot only", "The shot your phone picked. Share others with Send to Mac."),
    ALL("All shots", "Every frame of a burst goes to Photos."),
    ALBUMS("All shots, album per burst", "Every frame, with each burst in its own album in Photos."),
    NONE("Don't send bursts", "Bursts stay on the phone. Share the shots you want with Send to Mac.");

    companion object {
        fun from(name: String?) = entries.firstOrNull { it.name == name } ?: BEST
    }
}

object BurstFilter {
    private val pattern = Regex("""^(\d{8}_\d{6})_(\d{3})(_COVER)?\.(jpe?g|heic|heif)$""", RegexOption.IGNORE_CASE)

    data class Frame(val folder: String, val name: String, val addedMs: Long = 0)

    /** Which files to send now, and how many burst frames are held back for a moment. */
    data class Result(val keep: Set<Int>, val waiting: Int)

    /** A burst still being written (a frame added in the last few seconds) waits, so the best shot is known. */
    const val SETTLE_MS = 10_000L

    fun keep(files: List<Frame>): Set<Int> = filter(files, nowMs = Long.MAX_VALUE / 2).keep

    /** The burst a file belongs to ("20261221_091500"), or null if it isn't a burst frame. */
    fun burstId(name: String): String? = pattern.matchEntire(name)?.groupValues?.get(1)

    /** Applies a [BurstMode]. Bursts still being taken wait (except in ALL/ALBUMS, which send everything). */
    fun filter(files: List<Frame>, nowMs: Long, mode: BurstMode): Result = when (mode) {
        BurstMode.BEST -> filter(files, nowMs)
        BurstMode.ALL, BurstMode.ALBUMS -> Result(files.indices.toSet(), 0)
        BurstMode.NONE -> {
            val groups = files.mapIndexedNotNull { i, f -> burstId(f.name)?.let { "${f.folder}/$it" to i } }
                .groupBy({ it.first }, { it.second })
            val drop = groups.values.filter { it.size > 1 }.flatten().toSet()
            Result(files.indices.toSet() - drop, 0)
        }
    }

    /** Best-shot filtering. Files that aren't burst frames are always kept. */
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
