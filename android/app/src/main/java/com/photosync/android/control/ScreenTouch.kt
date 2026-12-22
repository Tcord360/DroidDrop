package com.photosync.android.control

import kotlin.math.abs
import kotlin.math.hypot

/**
 * Fingers on the picture of the Mac's screen. A tap clicks there, holding right-clicks, holding and then
 * sliding drags, two fingers scroll or zoom. One finger scrolls too, or moves the picture when zoomed in.
 * Positions are in pixels of the view, times in milliseconds.
 */
class ScreenTouch(private val out: Out, private val density: Float) {
    interface Out {
        /** The pointer to a place on the view. */
        fun point(x: Float, y: Float)
        fun click(button: String)
        fun hold(on: Boolean)
        fun scroll(phase: String, x: Float, y: Float)
        fun pan(dx: Float, dy: Float)
        fun zoom(factor: Float, x: Float, y: Float)
        val isZoomed: Boolean
        /** A little shake, so holding long enough can be felt. */
        fun felt()
    }

    private enum class Mode { NONE, WAITING, HELD, DRAG, PAN, SCROLL, ZOOM, DONE }
    private var mode = Mode.NONE
    private var x = 0f
    private var y = 0f
    private var span = 0f
    private var startX = 0f
    private var startY = 0f
    private var startSpan = 0f
    private var lastAt = 0L
    private var vx = 0f
    private var vy = 0f

    private val slop = 10 * density

    /** Whether a finger is resting; call [heldLongEnough] after [HOLD] if it still is. */
    val isWaiting get() = mode == Mode.WAITING

    fun fingers(count: Int, cx: Float, cy: Float, newSpan: Float, at: Long) {
        when {
            count == 0 -> {
                when (mode) {
                    Mode.WAITING -> { out.point(x, y); out.click("left") }
                    Mode.HELD -> out.click("right")
                    else -> finish(at)
                }
                mode = Mode.NONE
                return
            }
            count == 1 && mode == Mode.NONE -> mode = Mode.WAITING
            // A second finger starts something else, one that's lifted ends it.
            count >= 2 && (mode == Mode.WAITING || mode == Mode.PAN) -> mode = Mode.NONE
            count == 1 -> { finish(at); mode = Mode.DONE }
        }
        x = cx; y = cy; span = newSpan; lastAt = at
        startX = cx; startY = cy; startSpan = newSpan
    }

    fun heldLongEnough() {
        if (mode != Mode.WAITING) return
        mode = Mode.HELD
        out.point(x, y)
        out.felt()
    }

    fun moved(count: Int, cx: Float, cy: Float, newSpan: Float, at: Long) {
        val far = hypot(cx - startX, cy - startY) > slop
        val ratio = if (startSpan > 0) newSpan / startSpan else 1f
        if (count == 1) when (mode) {
            Mode.WAITING -> if (far) { if (out.isZoomed) mode = Mode.PAN else beginScroll() } else return
            Mode.HELD -> if (far) { mode = Mode.DRAG; out.hold(true) } else return
            else -> {}
        } else if (mode == Mode.NONE) when {
            abs(ratio - 1) > 0.08f && abs(newSpan - startSpan) > slop -> mode = Mode.ZOOM
            far -> beginScroll()
            else -> return
        }
        val dx = cx - x
        val dy = cy - y
        val dt = (at - lastAt).coerceAtLeast(1).toFloat()
        when (mode) {
            Mode.DRAG -> out.point(cx, cy)
            Mode.PAN -> out.pan(dx, dy)
            Mode.ZOOM -> { out.pan(dx, dy); if (span > 0) out.zoom(newSpan / span, cx, cy) }
            Mode.SCROLL -> {
                vx = 0.6f * vx + 0.4f * dx / density / dt * 1000
                vy = 0.6f * vy + 0.4f * dy / density / dt * 1000
                out.scroll("move", dx / density, dy / density)
            }
            else -> {}
        }
        x = cx; y = cy; span = newSpan; lastAt = at
    }

    private fun beginScroll() {
        mode = Mode.SCROLL
        vx = 0f; vy = 0f
        out.point(startX, startY)
        out.scroll("begin", 0f, 0f)
    }

    private fun finish(at: Long) {
        if (mode == Mode.DRAG) out.hold(false)
        if (mode == Mode.SCROLL) (at - lastAt < 60).let { out.scroll("end", if (it) vx else 0f, if (it) vy else 0f) }
    }

    fun cancel() {
        if (mode == Mode.DRAG) out.hold(false)
        if (mode == Mode.SCROLL) out.scroll("end", 0f, 0f)
        mode = Mode.NONE
    }

    companion object { const val HOLD = 420L }
}
