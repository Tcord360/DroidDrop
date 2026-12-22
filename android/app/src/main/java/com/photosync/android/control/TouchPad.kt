package com.photosync.android.control

import kotlin.math.abs
import kotlin.math.hypot

/**
 * Turns fingers on the glass into what a Mac trackpad does: one finger moves, a tap clicks, two fingers
 * scroll or right-click, tapping and then holding drags, three fingers switch between spaces and windows.
 * Positions are in dp, times in milliseconds.
 */
class TouchPad(private val out: Out) {
    interface Out {
        fun move(x: Float, y: Float)
        fun click(button: String)
        fun hold(on: Boolean)
        /** [phase] is begin, move or end; at the end [x] and [y] are the speed in dp per second. */
        fun scroll(phase: String, x: Float, y: Float)
        fun swipe(direction: String)
    }

    var speed = 1f

    private var count = 0          // fingers on the glass
    private var most = 0           // the most there were during this touch
    private var startedAt = 0L
    private var x = 0f
    private var y = 0f
    private var travelled = 0f
    private var fromX = 0f
    private var fromY = 0f
    private var lastAt = 0L
    private var scrolling = false
    private var swiped = false
    private var holding = false
    private var tappedAt = -10_000L
    private var vx = 0f
    private var vy = 0f

    /** Fingers were added or lifted. [cx] and [cy] are the middle of those that are left. */
    fun fingers(now: Int, cx: Float, cy: Float, at: Long) {
        val before = count
        count = now
        if (before == 0 && now > 0) {
            startedAt = at; most = 0; travelled = 0f; swiped = false; fromX = cx; fromY = cy
            // A tap right before this one: hold the button down, as on a Mac with tap to drag.
            if (now == 1 && at - tappedAt < DOUBLE) { holding = true; out.hold(true) }
        }
        if (now > most) { most = now; fromX = cx; fromY = cy }
        if (now != 2 && scrolling) {
            scrolling = false
            // Resting before lifting means: stop here.
            val moving = at - lastAt < 60
            out.scroll("end", if (moving) vx else 0f, if (moving) vy else 0f)
        }
        x = cx; y = cy; lastAt = at
        if (now > 0) return

        val tap = at - startedAt < TAP && travelled < SLOP
        if (holding) {
            holding = false
            // Two taps make a double click: the first already clicked, this one is the second.
            out.hold(false)
            tappedAt = -10_000L
            return
        }
        tappedAt = -10_000L
        if (!tap) return
        when (most) {
            1 -> { out.click("left"); tappedAt = at }
            2 -> out.click("right")
        }
    }

    /** The fingers moved; [cx] and [cy] are their middle. */
    fun moved(cx: Float, cy: Float, at: Long) {
        val dx = cx - x
        val dy = cy - y
        val dt = (at - lastAt).coerceAtLeast(1).toFloat()
        val before = travelled
        travelled += hypot(dx, dy)
        x = cx; y = cy; lastAt = at
        when {
            count == 1 && most == 1 -> {
                // Small wobbles belong to a tap, not to the pointer.
                if (travelled < SLOP && at - startedAt < TAP) return
                val gain = gain(hypot(dx, dy) / dt) * speed
                out.move(dx * gain, dy * gain)
            }
            count == 2 && most == 2 -> {
                if (!scrolling) {
                    if (travelled < SLOP) return
                    scrolling = true; vx = 0f; vy = 0f
                    out.scroll("begin", 0f, 0f)
                    if (before < SLOP) return
                }
                vx = 0.6f * vx + 0.4f * dx / dt * 1000
                vy = 0.6f * vy + 0.4f * dy / dt * 1000
                out.scroll("move", dx, dy)
            }
            count == 3 && !swiped -> {
                val sx = cx - fromX
                val sy = cy - fromY
                if (maxOf(abs(sx), abs(sy)) < SWIPE) return
                swiped = true
                out.swipe(if (abs(sx) > abs(sy)) (if (sx < 0) "left" else "right") else (if (sy < 0) "up" else "down"))
            }
        }
    }

    /** Android took the touch away. */
    fun cancel() {
        if (scrolling) out.scroll("end", 0f, 0f)
        if (holding) out.hold(false)
        scrolling = false; holding = false; count = 0; most = 0; tappedAt = -10_000L
    }

    companion object {
        private const val TAP = 220L
        private const val DOUBLE = 260L
        private const val SLOP = 6f
        private const val SWIPE = 48f

        /** Slow is precise, fast crosses the screen. [v] is in dp per millisecond. */
        fun gain(v: Float): Float = (0.9f + 1.5f * v).coerceAtMost(4f)
    }
}
