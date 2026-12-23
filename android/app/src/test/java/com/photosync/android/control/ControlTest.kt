package com.photosync.android.control

import com.photosync.android.control.Finger.Point
import org.junit.Assert.*
import org.junit.Test

class ControlTest {
    /** Answers when the test says so, like Android's gesture queue. */
    private class Glass : Finger.Screen {
        val drawn = ArrayList<String>()
        private val answers = ArrayDeque<(Boolean) -> Unit>()
        override fun stroke(from: Point, to: Point, millis: Long, continues: Boolean, stays: Boolean, done: (Boolean) -> Unit) {
            check(answers.isEmpty()) { "a piece before the last one was done" }
            drawn += "${if (continues) "-" else "v"}${from.x.toInt()}>${to.x.toInt()}${if (stays) "-" else "^"}"
            answers += done
        }
        fun answer(ok: Boolean = true) = answers.removeFirst()(ok)
        fun finish() { while (answers.isNotEmpty()) answer() }
    }

    private fun p(x: Int) = Point(x.toFloat(), 0f)

    @Test fun tapsAndHolds() {
        val g = Glass(); val f = Finger(g)
        f.down(p(5)); g.answer()
        assertEquals(listOf("v5>5-"), g.drawn) // still held: that's a long press
        f.up(); g.finish()
        assertEquals(listOf("v5>5-", "-5>5^"), g.drawn)
    }

    @Test fun combinesMovesAndLiftsWhileMoving() {
        val g = Glass(); val f = Finger(g)
        f.down(p(0)); f.move(p(1)); f.move(p(2)); g.answer()
        f.move(p(3)); f.move(p(4)); f.up()
        f.down(p(9)); f.up(); g.finish()
        assertEquals(listOf("v0>0-", "-0>2-", "-2>4^", "v9>9-", "-9>9^"), g.drawn)
    }

    @Test fun aTouchByHandEndsOnlyThatTouch() {
        val g = Glass(); val f = Finger(g)
        f.down(p(0)); f.move(p(1)); f.up(); f.down(p(7)); f.up()
        g.answer(false); g.finish()
        assertEquals(listOf("v0>0-", "v7>7-", "-7>7^"), g.drawn)
        f.down(p(3)); g.answer(false)
        assertFalse(f.isDown)
        f.move(p(4)); f.up(); g.finish()
        assertEquals("v3>3-", g.drawn.last())
    }

    private class Heard : TouchPad.Out {
        val all = ArrayList<String>()
        var x = 0f; var y = 0f
        override fun move(x: Float, y: Float) { this.x += x; this.y += y; if (all.lastOrNull() != "move") all += "move" }
        override fun click(button: String) { all += button }
        override fun hold(on: Boolean) { all += if (on) "hold" else "release" }
        override fun scroll(phase: String, x: Float, y: Float) {
            if (phase == "move") { this.x += x; this.y += y }
            val s = if (phase == "end") "end${if (y == 0f) "" else if (y < 0) "-" else "+"}" else phase
            if (all.lastOrNull() != s) all += s
        }
        override fun swipe(direction: String) { all += direction }
    }

    @Test fun trackpad() {
        fun touch(run: TouchPad.() -> Unit) = Heard().also { TouchPad(it).run() }
        fun TouchPad.slide(fingers: Int, dx: Float, dy: Float, from: Long = 0) {
            fingers(fingers, 100f, 100f, from)
            for (i in 1..10) moved(100 + dx * i / 10, 100 + dy * i / 10, from + 16L * i)
            fingers(0, 100 + dx, 100 + dy, from + 170)
        }
        assertEquals(listOf("left"), touch { fingers(1, 9f, 9f, 0); moved(10f, 9f, 40); fingers(0, 10f, 9f, 80) }.all)
        assertEquals(listOf("right"), touch { fingers(1, 9f, 9f, 0); fingers(2, 20f, 9f, 20); fingers(1, 9f, 9f, 80); fingers(0, 9f, 9f, 90) }.all)
        assertEquals(emptyList<String>(), touch { fingers(1, 9f, 9f, 0); fingers(0, 9f, 9f, 900) }.all)
        val moved = touch { slide(1, 100f, 0f) }
        assertEquals(listOf("move"), moved.all)
        assertTrue("${moved.x}", moved.x in 100f..300f && moved.y == 0f)
        assertEquals(listOf("left", "hold", "move", "release"), touch { fingers(1, 9f, 9f, 0); fingers(0, 9f, 9f, 60); slide(1, 60f, 0f, 150) }.all)
        assertEquals(listOf("begin", "move", "end-"), touch { slide(2, 0f, -80f) }.all)
        assertEquals(listOf("begin", "move", "end"), touch {
            fingers(2, 0f, 0f, 0); for (i in 1..5) moved(0f, 10f * i, 16L * i); fingers(0, 0f, 50f, 400)
        }.all)
        assertEquals(listOf("up"), touch { slide(3, 5f, -90f) }.all)
        assertEquals(listOf("left"), touch { slide(3, -90f, 5f) }.all)
    }

    @Test fun touchscreen() {
        fun touch(run: TouchPad.() -> Unit) = Heard().also { TouchPad(it, direct = true).run() }
        assertEquals(listOf("left"), touch { fingers(1, 9f, 9f, 0); fingers(0, 10f, 9f, 80) }.all)
        val slid = touch { fingers(1, 9f, 100f, 0); for (i in 1..10) moved(9f, 100f - 10 * i, 16L * i); fingers(0, 9f, 0f, 170) }
        assertEquals(listOf("begin", "move", "end-"), slid.all)
        assertEquals(-90f, slid.y, 0.1f) // as far as the finger, but for the first step
        // Soon after a tap it still scrolls.
        assertEquals(listOf("left", "begin", "move", "end"), touch {
            fingers(1, 9f, 9f, 0); fingers(0, 9f, 9f, 60)
            fingers(1, 9f, 9f, 150); for (i in 1..5) moved(9f, 9f + 10 * i, 150 + 16L * i); fingers(0, 9f, 59f, 500)
        }.all)
        val dragged = touch { fingers(1, 9f, 9f, 0); heldLongEnough(); for (i in 1..5) moved(9f + 10 * i, 9f, 500 + 2L * i); fingers(0, 59f, 9f, 600) }
        assertEquals(listOf("hold", "move", "release"), dragged.all)
        assertEquals(50f, dragged.x, 0.1f) // no faster than the finger
        assertEquals(listOf("right"), touch { fingers(1, 9f, 9f, 0); heldLongEnough(); fingers(0, 9f, 9f, 600) }.all)
    }

    @Test fun trackpadOnThePicture() {
        class Out : TouchPad.Out {
            val all = ArrayList<String>()
            private fun add(s: String) { if (all.lastOrNull() != s) all += s }
            override fun move(x: Float, y: Float) = add("move")
            override fun click(button: String) = add(button)
            override fun hold(on: Boolean) = add(if (on) "hold" else "release")
            override fun scroll(phase: String, x: Float, y: Float) = add(phase)
            override fun swipe(direction: String) = add(direction)
            override fun zoom(factor: Float, x: Float, y: Float, dx: Float, dy: Float) = add(if (factor > 1) "bigger" else "smaller")
            override fun felt() = add("felt")
        }
        fun on(run: TouchPad.() -> Unit) = Out().also { TouchPad(it).run() }.all
        fun TouchPad.slide(from: Long) { for (i in 1..5) moved(50f + 10 * i, 50f, from + 16L * i) }

        // Holding still, then sliding, drags. Lifting without sliding is a right-click.
        assertEquals(listOf("felt", "hold", "move", "release"), on { fingers(1, 50f, 50f, 0); moved(52f, 50f, 300); heldLongEnough(); slide(500); fingers(0, 100f, 50f, 700) })
        assertEquals(listOf("felt", "right"), on { fingers(1, 50f, 50f, 0); heldLongEnough(); fingers(0, 50f, 50f, 600) })
        // So does sliding right after a tap, and two taps are two clicks.
        assertEquals(listOf("left", "hold", "move", "release"), on { fingers(1, 50f, 50f, 0); fingers(0, 50f, 50f, 60); fingers(1, 50f, 50f, 150); slide(150); fingers(0, 100f, 50f, 300) })
        val clicks = ArrayList<String>()
        TouchPad(object : TouchPad.Out {
            override fun move(x: Float, y: Float) {}
            override fun click(button: String) { clicks += button }
            override fun hold(on: Boolean) { clicks += "hold" }
            override fun scroll(phase: String, x: Float, y: Float) {}
            override fun swipe(direction: String) {}
        }).run { fingers(1, 5f, 5f, 0); fingers(0, 5f, 5f, 60); fingers(1, 5f, 5f, 150); fingers(0, 5f, 5f, 210) }
        assertEquals(listOf("left", "left"), clicks)
        // A finger that's sliding isn't holding still.
        assertEquals(listOf("move"), on { fingers(1, 50f, 50f, 0); slide(0); assertFalse(isWaiting); heldLongEnough(); fingers(0, 100f, 50f, 700) })
        // Two fingers: apart zooms, along scrolls. A second finger ends a drag.
        assertEquals(listOf("bigger"), on {
            fingers(1, 50f, 50f, 0); fingers(2, 80f, 50f, 10, 60f); moved(80f, 50f, 20, 75f); moved(81f, 50f, 30, 90f); fingers(1, 50f, 50f, 40); fingers(0, 50f, 50f, 50)
        })
        assertEquals(listOf("begin", "move", "end"), on {
            fingers(2, 80f, 50f, 0, 60f); for (i in 1..5) moved(80f, 50f + 10 * i, 16L * i, 60f + i); fingers(0, 80f, 100f, 90)
        })
        assertEquals(listOf("felt", "hold", "move", "release"), on { fingers(1, 50f, 50f, 0); heldLongEnough(); slide(500); fingers(2, 90f, 50f, 600, 40f); fingers(0, 90f, 50f, 900) })
    }

    @Test fun promisesPicturesInOrder() {
        fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
        val pps = "0000000168eb"
        // 2560x1664, five pictures to refer back to, and not a word about their order.
        val plain = "0000000167640033ac2cac02800d19"
        assertEquals("0000000167640033ac2cac02800d1a01e1108dc0$pps", hex(H264.showAtOnce(bytes(plain + pps))))
        // Once it's there, nothing changes any more.
        assertEquals("0000000167640033ac2cac02800d1a01e1108dc0$pps", hex(H264.showAtOnce(bytes("0000000167640033ac2cac02800d1a01e1108dc0$pps"))))
        assertEquals("010203", hex(H264.showAtOnce(bytes("010203"))))
    }

    @Test fun videoSizes() {
        assertEquals(VideoSize(880, 1920), VideoSize.fit(1080, 2340, 1920))
        assertEquals(VideoSize(720, 1280), VideoSize.fit(720, 1280, 1920))
    }

    @Test fun mirrorsTyping() {
        fun c(a: String, b: String) = TextMirror.change(a, b).let { it.backspaces to it.text }
        assertEquals(0 to "l", c("hel", "hell"))
        assertEquals(1 to "", c("hello", "hell"))
        assertEquals(2 to "he ", c("teh", "the "))
        assertEquals(1 to "", c("a😀", "a"))
        assertEquals(1 to "😁", c("a😀", "a😁"))
    }
}
