package com.photosync.android.control

import com.photosync.android.clip.ClipMessage
import com.photosync.android.link.LinkService
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONArray
import org.json.JSONObject

/** This phone as the Mac's trackpad and keyboard. The Mac's side is ControlServer.swift; README.md lists the messages. */
object MacControl : TouchPad.Out {
    enum class Answer { NONE, READY, NOT_ALLOWED, OFF }

    /** What the Mac said about being controlled, since this was last opened. */
    val answer = MutableStateFlow(Answer.NONE)

    private class Pending(var x: Float, var y: Float)
    private val lock = Any()
    private var moving: Pending? = null
    private var scrolling: Pending? = null
    private var going: Pending? = null

    fun start() {
        answer.value = Answer.NONE
        LinkService.send(JSONObject().put("t", "control-start"))
    }

    fun stop() = event(JSONObject().put("t", "control-stop"))

    fun heard(m: ClipMessage) {
        answer.value = when {
            !m.header.optBoolean("on") -> Answer.OFF
            m.header.optBoolean("allowed") -> Answer.READY
            else -> Answer.NOT_ALLOWED
        }
    }

    fun lost() { answer.value = Answer.NONE }

    /** Everything but moving and scrolling ends the piece that's being collected, so the order stays right. */
    private fun event(m: JSONObject) {
        synchronized(lock) { moving = null; scrolling = null; going = null }
        LinkService.send(m)
    }

    private fun input(kind: String) = JSONObject().put("t", "input").put("k", kind)

    /** While the network is busy, moves add up instead of piling up. */
    private fun collect(current: Pending?, x: Float, y: Float, keep: (Pending?) -> Unit, message: (Pending) -> JSONObject) {
        if (current != null) { current.x += x; current.y += y; return }
        val mine = Pending(x, y)
        keep(mine)
        LinkService.sendLate {
            synchronized(lock) {
                if (moving === mine) moving = null
                if (scrolling === mine) scrolling = null
                message(mine)
            }
        }
    }

    private fun number(v: Float): Double = Math.round(v * 100) / 100.0

    override fun move(x: Float, y: Float) = synchronized(lock) {
        scrolling = null
        collect(moving, x, y, { moving = it }) { input("move").put("x", number(it.x)).put("y", number(it.y)) }
    }

    override fun scroll(phase: String, x: Float, y: Float) {
        if (phase != "move") return event(input("scroll").put("p", phase).put("x", number(x)).put("y", number(y)))
        synchronized(lock) {
            moving = null
            collect(scrolling, x, y, { scrolling = it }) { input("scroll").put("p", "move").put("x", number(it.x)).put("y", number(it.y)) }
        }
    }

    fun button(name: String, on: Boolean) = event(input("button").put("b", name).put("on", on))

    override fun click(button: String) { button(button, true); button(button, false) }

    /** "drag": the tap that may have come right before isn't the first half of a double click. */
    override fun hold(on: Boolean) = event(input("button").put("b", "left").put("on", on).put("drag", true))

    /** To a place on the Mac's screen, as fractions of it. While the network is busy, only the last one counts. */
    fun moveTo(x: Float, y: Float) = synchronized(lock) {
        going?.let { it.x = x; it.y = y; return }
        val mine = Pending(x, y)
        going = mine
        LinkService.sendLate {
            synchronized(lock) {
                if (going === mine) going = null
                input("to").put("x", mine.x.toDouble()).put("y", mine.y.toDouble())
            }
        }
    }

    override fun swipe(direction: String) = when (direction) {
        "up" -> key("up", listOf("ctrl"))
        "down" -> key("down", listOf("ctrl"))
        // Fingers push the current space aside, as on a Mac.
        "left" -> key("right", listOf("ctrl"))
        else -> key("left", listOf("ctrl"))
    }

    fun text(s: String) = event(input("text").put("s", s))

    /** [name] is a key's name ("return", "left") or the character on it. */
    fun key(name: String, modifiers: Collection<String> = emptyList()) =
        event(input("key").put("key", name).put("mods", JSONArray(modifiers)))
}
