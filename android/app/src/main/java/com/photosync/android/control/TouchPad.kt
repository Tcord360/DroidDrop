package com.photosync.android.control

import kotlin.math.abs
import kotlin.math.hypot

/**
 * Turns fingers on the glass into what a Mac trackpad does: one finger moves, a tap clicks, two fingers
 * scroll or right-click, tapping and then sliding drags, three fingers switch between spaces and windows.
 * On the picture of the Mac's screen, two fingers can zoom too, and holding still starts a drag.
 * With [direct], it's a touchscreen instead: one finger scrolls what's under it, and moves only while it drags.
 * Positions are in dp, times in milliseconds.
 */
class TouchPad(private val out: Out, private val direct: Boolean = false) {
    interface Out {
        fun move(x: Float, y: Float)
        fun click(button: String)
        fun hold(on: Boolean)
        /** [phase] is begin, move or end; at the end [x] and [y] are the speed in dp per second. */
        fun scroll(phase: String, x: Float, y: Float)
        fun swipe(direction: String)
        /** Two fingers spread or pinched around [x], [y], which moved by [dx], [dy]. */
        fun zoom(factor: Float, x: Float, y: Float, dx: Float, dy: Float) {}
        /** A little shake: the finger rested long enough to drag or right-click. */
        fun felt() {}
    }

    var speed = 1f

    private var count = 0          // fingers on the glass
    private var most = 0           // the most there were during this touch
    private var startedAt = 0L
    private var x = 0f
    private var y = 0f
    private var span = 0f          // how far two fingers are apart
    private var travelled = 0f     // the furthest from where these fingers began
    private var fromX = 0f
    private var fromY = 0f
    private var fromSpan = 0f
    private var lastAt = 0L
    private var scrolling = false
    private var zooming = false
    private var swiped = false
    private var again = false      // a tap came right before this touch
    private var rested = false     // the finger stayed where it was for [HOLD]
    private var holding = false
    private var tappedAt = -10_000L
    private var vx = 0f
    private var vy = 0f

    /** Whether one finger is still where it landed; call [heldLongEnough] after [HOLD] if it is. */
    val isWaiting get() = count == 1 && most == 1 && travelled < SLOP && !holding && !rested

    /** Fingers were added or lifted. [cx] and [cy] are the middle of those that are left. */
    fun fingers(now: Int, cx: Float, cy: Float, at: Long, apart: Float = 0f) {
        val before = count
        count = now
        if (before == 0 && now > 0) {
            startedAt = at; most = 0; travelled = 0f; swiped = false; rested = false
            again = now == 1 && at - tappedAt < DOUBLE
        }
        most = maxOf(most, now)
        fromX = cx; fromY = cy; fromSpan = apart
        // A second finger ends a drag, so the button never stays down unnoticed.
        if (now > 1 && holding) { holding = false; out.hold(false) }
        if (now != 2) {
            zooming = false
            if (scrolling) {
                scrolling = false
                // Resting before lifting means: stop here.
                val moving = at - lastAt < 60
                out.scroll("end", if (moving) vx else 0f, if (moving) vy else 0f)
            }
        }
        x = cx; y = cy; span = apart; lastAt = at
        if (now > 0) return

        tappedAt = -10_000L
        if (holding) { holding = false; return out.hold(false) }
        if (travelled >= SLOP || swiped) return
        when {
            most == 1 && rested -> out.click(if (again) "left" else "right")
            at - startedAt >= TAP -> {}
            // The Mac makes a double click of two that are close together.
            most == 1 -> { out.click("left"); tappedAt = at }
            most == 2 -> out.click("right")
        }
    }

    /** The finger stayed where it was for [HOLD]: sliding drags from now on, lifting right-clicks. */
    fun heldLongEnough() {
        if (!isWaiting) return
        rested = true
        out.felt()
    }

    /** The fingers moved; [cx] and [cy] are their middle. */
    fun moved(cx: Float, cy: Float, at: Long, apart: Float = 0f) {
        val dx = cx - x
        val dy = cy - y
        val dt = (at - lastAt).coerceAtLeast(1).toFloat()
        val stretch = if (span > 0) apart / span else 1f
        travelled = maxOf(travelled, hypot(cx - fromX, cy - fromY))
        x = cx; y = cy; span = apart; lastAt = at
        when {
            count == 1 && most == 1 -> {
                // Small wobbles belong to a tap or to holding still, not to the pointer.
                if (travelled < SLOP) return
                if (direct && !rested) return scrolled(dx, dy, dt)
                if ((again || rested) && !holding) { holding = true; out.hold(true) }
                if (direct) return out.move(dx, dy)
                val gain = gain(hypot(dx, dy) / dt) * speed
                out.move(dx * gain, dy * gain)
            }
            count == 2 && most == 2 -> {
                if (!scrolling && !zooming) {
                    if (fromSpan > 0 && abs(apart - fromSpan) > PINCH && abs(apart - fromSpan) > hypot(cx - fromX, cy - fromY)) {
                        zooming = true
                        travelled = SLOP
                    } else if (travelled >= SLOP) scrolled(dx, dy, dt)
                    return
                }
                if (zooming) return out.zoom(stretch, cx, cy, dx, dy)
                scrolled(dx, dy, dt)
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

    private fun scrolled(dx: Float, dy: Float, dt: Float) {
        if (!scrolling) {
            scrolling = true; vx = 0f; vy = 0f
            return out.scroll("begin", 0f, 0f)
        }
        vx = 0.6f * vx + 0.4f * dx / dt * 1000
        vy = 0.6f * vy + 0.4f * dy / dt * 1000
        out.scroll("move", dx, dy)
    }

    /** Android took the touch away. */
    fun cancel() {
        if (scrolling) out.scroll("end", 0f, 0f)
        if (holding) out.hold(false)
        scrolling = false; zooming = false; holding = false; count = 0; most = 0; tappedAt = -10_000L
    }

    companion object {
        const val HOLD = 450L
        private const val TAP = 220L
        private const val DOUBLE = 260L
        private const val SLOP = 6f
        private const val PINCH = 10f
        private const val SWIPE = 48f

        /** Slow is precise, fast crosses the screen. [v] is in dp per millisecond. */
        fun gain(v: Float): Float = (0.9f + 1.5f * v).coerceAtMost(4f)
    }
}
