package com.photosync.android.control

/**
 * One finger on the screen, moved by the Mac. Android takes gestures in pieces and only accepts the
 * next piece once it finished the last, so what happens meanwhile waits here, and moves are combined.
 * Call everything on one thread.
 */
class Finger(private val screen: Screen) {
    interface Screen {
        /**
         * Draws one piece from [from] to [to]. [continues] is whether the finger was already down,
         * [stays] whether it stays down after. [done] says whether Android accepted all of it.
         */
        fun stroke(from: Point, to: Point, millis: Long, continues: Boolean, stays: Boolean, done: (Boolean) -> Unit)
    }

    data class Point(val x: Float, val y: Float)

    private sealed interface Step
    private data class Down(val at: Point) : Step
    private data class Move(val to: Point) : Step
    private data object Up : Step

    private val steps = ArrayDeque<Step>()
    private var busy = false
    /** Where Android has the finger; null when it's up. */
    private var at: Point? = null
    /** Counts resets, so a late answer to an old piece is ignored. */
    private var round = 0

    /** Whether the finger is down, or will be once everything that waits is done. */
    var isDown = false
        private set

    fun down(p: Point) {
        if (isDown) up()
        isDown = true
        steps += Down(p)
        next()
    }

    fun move(p: Point) {
        if (!isDown) return
        if (steps.lastOrNull() is Move) steps.removeLast()
        steps += Move(p)
        next()
    }

    fun up() {
        if (!isDown) return
        isDown = false
        steps += Up
        next()
    }

    /** Forgets everything, for when Android stopped answering or took the finger away. */
    fun reset() {
        round++
        steps.clear()
        busy = false
        at = null
        isDown = false
    }

    private fun next() {
        if (busy) return
        val step = steps.removeFirstOrNull() ?: return
        val from = at
        when (step) {
            is Down -> draw(step.at, step.at, PRESS, continues = false)
            is Move -> if (from == null) next() else draw(from, step.to, PIECE, continues = true)
            Up -> if (from == null) next() else draw(from, from, LIFT, continues = true, stays = false)
        }
    }

    private fun draw(from: Point, to: Point, millis: Long, continues: Boolean, stays: Boolean = true) {
        // Lifting while it still moves is what makes a list roll on, so that belongs to the last piece.
        val lifts = stays && continues && steps.firstOrNull() is Up
        if (lifts) steps.removeFirst()
        val down = stays && !lifts
        busy = true
        val mine = round
        screen.stroke(from, to, millis, continues, down) { ok ->
            if (mine != round) return@stroke
            busy = false
            if (ok) at = if (down) to else null
            else {
                // Someone touched the screen themselves. Skip the rest of this touch, up to the next one.
                at = null
                while (steps.isNotEmpty() && steps.first() !is Down) steps.removeFirst()
                if (steps.isEmpty()) isDown = false
            }
            next()
        }
    }

    private companion object {
        const val PRESS = 12L
        const val PIECE = 24L
        const val LIFT = 8L
    }
}
