package com.photosync.android.dex

/**
 * Turns what a touchscreen's driver reports (Linux's multi-touch protocol B) into fingers that go down, move and go up.
 * The place is a fraction of the screen the way it's built, before any turning.
 */
class TouchReader(private val maxX: Int, private val maxY: Int) {
    enum class Kind { DOWN, MOVE, UP }
    data class Touch(val kind: Kind, val finger: Int, val x: Float, val y: Float)

    private class Finger {
        var down = false
        var told = false
        /** A new finger took this slot before the old one was reported gone. */
        var replaced = false
        var changed = false
        var x = 0
        var y = 0
    }

    private val fingers = sortedMapOf<Int, Finger>()
    private var slot = 0

    /** One event. Returns what happened once the driver says that's all for now. */
    fun read(type: Int, code: Int, value: Int): List<Touch> {
        if (type == EV_SYN && code == SYN_DROPPED) return lift()
        if (type == EV_SYN && code == SYN_REPORT) return report()
        if (type != EV_ABS) return emptyList()
        if (code == SLOT) { slot = value; return emptyList() }
        val f = fingers.getOrPut(slot) { Finger() }
        when (code) {
            TRACKING_ID -> {
                if (value >= 0 && f.told) f.replaced = true
                f.down = value >= 0
                f.changed = true
            }
            POSITION_X -> { f.x = value; f.changed = true }
            POSITION_Y -> { f.y = value; f.changed = true }
        }
        return emptyList()
    }

    private fun report(): List<Touch> {
        val out = mutableListOf<Touch>()
        for ((n, f) in fingers) {
            if (!f.changed) continue
            f.changed = false
            val x = (f.x.toFloat() / maxX).coerceIn(0f, 1f)
            val y = (f.y.toFloat() / maxY).coerceIn(0f, 1f)
            if (f.replaced) { out += Touch(Kind.UP, n, x, y); f.told = false; f.replaced = false }
            if (f.down) out += Touch(if (f.told) Kind.MOVE else Kind.DOWN, n, x, y)
            else if (f.told) out += Touch(Kind.UP, n, x, y)
            f.told = f.down
        }
        return out
    }

    /** Events got lost, so nobody knows which fingers are still there. */
    private fun lift(): List<Touch> {
        val out = fingers.filterValues { it.told }.map { (n, f) -> Touch(Kind.UP, n, f.x.toFloat() / maxX, f.y.toFloat() / maxY) }
        // Their places stay: the driver doesn't say again what didn't change.
        for (f in fingers.values) { f.down = false; f.told = false; f.replaced = false; f.changed = false }
        return out
    }

    companion object {
        private const val EV_SYN = 0
        private const val EV_ABS = 3
        private const val SYN_REPORT = 0
        private const val SYN_DROPPED = 3
        const val SLOT = 0x2f
        const val POSITION_X = 0x35
        const val POSITION_Y = 0x36
        const val TRACKING_ID = 0x39

        /** Where a place on the screen as it's built is after Android turned the picture ([rotation]: Surface.ROTATION_…). */
        fun turned(x: Float, y: Float, rotation: Int): Pair<Float, Float> = when (rotation) {
            1 -> y to 1 - x
            2 -> 1 - x to 1 - y
            3 -> 1 - y to x
            else -> x to y
        }

        data class Screen(val path: String, val maxX: Int, val maxY: Int)

        /**
         * The touchscreens in what `getevent -lp` prints: devices with places for fingers. Those that say they're on the
         * screen itself, or when none does (an emulator), all that aren't touchpads.
         */
        fun screens(getevent: String): List<Screen> = getevent.split("add device ").let { all ->
            found(all.filter { "INPUT_PROP_DIRECT" in it }).ifEmpty { found(all.filter { "INPUT_PROP_POINTER" !in it }) }
        }

        private fun found(blocks: List<String>): List<Screen> = blocks.mapNotNull { block ->
            val path = Regex("/dev/input/event\\d+").find(block)?.value ?: return@mapNotNull null
            fun max(name: String) = Regex("$name\\s*:.*?max (\\d+)").find(block)?.groupValues?.get(1)?.toIntOrNull()
            val x = max("ABS_MT_POSITION_X") ?: return@mapNotNull null
            val y = max("ABS_MT_POSITION_Y") ?: return@mapNotNull null
            if (x <= 0 || y <= 0) null else Screen(path, x, y)
        }
    }
}
