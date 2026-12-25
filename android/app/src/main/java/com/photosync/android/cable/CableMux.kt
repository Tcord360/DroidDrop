package com.photosync.android.cable

import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * Many connections over one cable. Each starts at a port of this phone that only this phone can reach, has
 * a name, and ends at DroidDrop on the Mac (CableMux.swift). README.md describes the protocol.
 *
 * [greeting] adds to what the Mac hears first. [onMac] gets the Mac's answer, or null when it's gone. [slow] is for
 * Bluetooth: it keeps little waiting, says less by itself, and ends when nothing uses it any more.
 */
class CableMux(
    private val input: InputStream,
    private val output: OutputStream,
    private val greeting: (session: String) -> JSONObject,
    private val onMac: (JSONObject?) -> Unit,
    private val slow: Boolean = false,
) {
    companion object {
        const val HELLO = 0; const val PING = 1; const val PONG = 2; const val OPEN = 3; const val DATA = 4
        const val CREDIT = 5; const val END = 6; const val RESET = 7; const val PAD = 8; const val AGAIN = 9
        const val HEADER = 7
        /** What Android's driver reads and writes in one go. */
        const val LARGEST = 16384
        const val WINDOW = 512 * 1024
        val MAGIC = "DroidDrop cable\n".toByteArray()
        private const val SILENCE_NS = 20_000_000_000L
        private const val SLOW_SILENCE_NS = 45_000_000_000L
        private const val UNUSED_NS = 15_000_000_000L

        fun frame(kind: Int, stream: Int = 0, payload: ByteArray = ByteArray(0), at: Int = 0, n: Int = payload.size): ByteArray =
            ByteBuffer.allocate(HEADER + n).put(kind.toByte()).putInt(stream).putShort(n.toShort()).put(payload, at, n).array()
    }

    private inner class Stream(val id: Int, val socket: Socket) {
        // Guarded by [lock].
        val outgoing = ArrayDeque<ByteArray>()
        var waiting = 0
        var at = 0
        var credit = WINDOW
        var readAll = false
        var saidEnd = false
        var heardEnd = false
        /** What came from the Mac; an empty piece is the end. */
        val incoming = LinkedBlockingQueue<ByteArray>()
    }

    private val lock = Object()
    private val control = ArrayDeque<ByteArray>()
    private val streams = LinkedHashMap<Int, Stream>()
    private var session = ""
    private var nextId = 1
    private var isUp = false
    private var ended = false
    @Volatile private var lastHeard = System.nanoTime()
    private var lastUsed = System.nanoTime()
    /** Called once, when it ends. Set before [run]. */
    @Volatile var onEnd: () -> Unit = {}
    /** Whether something goes over it right now. */
    val isUsed: Boolean get() = synchronized(lock) { streams.isNotEmpty() }
    private val threads = Executors.newCachedThreadPool { r -> Thread(r, "cable").apply { isDaemon = true } }
    private val timer = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "cable-timer").apply { isDaemon = true } }

    /** Carries everything until the cable is out. Blocks. */
    fun run() {
        startOver()
        threads.execute(::write)
        (if (slow) 8L else 2L).let { timer.scheduleWithFixedDelay(::tick, it, it, TimeUnit.SECONDS) }
        try { read() } catch (_: IOException) {} finally { end() }
    }

    /** Ends everything that goes over the cable. The carrier is closed by whoever opened it. */
    fun end() {
        synchronized(lock) { if (ended) return; ended = true; lock.notifyAll() }
        timer.shutdownNow()
        lost()
        threads.shutdown()
        onEnd()
    }

    /** Introduces this phone again, for example when it has another Mac's token now. */
    fun startOver() {
        lost()
        synchronized(lock) {
            session = UUID.randomUUID().toString()
            lastHeard = System.nanoTime()
            sayHello()
        }
    }

    private fun sayHello() {
        if (control.any { it[0].toInt() == HELLO }) return
        val json = greeting(session).put("v", 1).put("session", session).toString().toByteArray()
        say(HELLO, payload = MAGIC + json)
    }

    private fun lost() {
        val open: List<Stream>
        val was: Boolean
        synchronized(lock) {
            was = isUp
            isUp = false
            open = streams.values.toList()
            streams.clear()
            control.clear()
            lock.notifyAll()
        }
        open.forEach(::close)
        if (was) onMac(null)
    }

    private fun tick() {
        val now = System.nanoTime()
        val quiet = now - lastHeard > if (slow) SLOW_SILENCE_NS else SILENCE_NS
        val unused = synchronized(lock) {
            if (streams.isNotEmpty()) lastUsed = now
            slow && now - lastUsed > UNUSED_NS
        }
        if (slow && (quiet || unused)) return end() // finding the Mac again starts a new one
        synchronized(lock) {
            if (ended) return
            // Not the greeting's own answer: a Mac app that starts later has to hear it too.
            if (!isUp) return sayHello()
            if (!quiet && control.isEmpty()) return say(PING)
        }
        if (quiet) startOver()
    }

    // ---- From the Mac ----

    private fun read() {
        val piece = ByteArray(LARGEST)
        var buffer = ByteArray(LARGEST * 8)
        var end = 0
        while (true) {
            val n = input.read(piece)
            if (n < 0) return
            if (n == 0) continue
            lastHeard = System.nanoTime()
            // A Mac that starts over does so at the start of a piece, whatever was still underway.
            if (n >= HEADER + MAGIC.size && piece[0].toInt() == HELLO && MAGIC.indices.all { piece[HEADER + it] == MAGIC[it] }) end = 0
            if (end + n > buffer.size) buffer = buffer.copyOf((end + n) * 2)
            System.arraycopy(piece, 0, buffer, end, n)
            end += n
            var at = 0
            while (end - at >= HEADER) {
                val b = ByteBuffer.wrap(buffer, at, HEADER)
                val kind = b.get().toInt()
                val stream = b.int
                val length = b.short.toInt() and 0xffff
                if (kind !in HELLO..AGAIN || length > LARGEST - HEADER) { at = end; startOver(); break }
                if (end - at < HEADER + length) break
                handle(kind, stream, buffer.copyOfRange(at + HEADER, at + HEADER + length))
                at += HEADER + length
            }
            System.arraycopy(buffer, at, buffer, 0, end - at)
            end -= at
        }
    }

    private fun handle(kind: Int, id: Int, payload: ByteArray) {
        when (kind) {
            HELLO -> {
                val answer = runCatching { JSONObject(String(payload, MAGIC.size, payload.size - MAGIC.size)) }.getOrNull() ?: return
                synchronized(lock) {
                    if (answer.optString("session") != session || isUp) return
                    isUp = true
                }
                onMac(answer)
            }
            AGAIN -> startOver()
            PING -> synchronized(lock) { say(PONG) }
            DATA -> synchronized(lock) { streams[id] }?.incoming?.add(payload)
            END -> synchronized(lock) { streams[id] }?.incoming?.add(ByteArray(0))
            CREDIT -> synchronized(lock) {
                val s = streams[id] ?: return
                if (payload.size == 4) s.credit += ByteBuffer.wrap(payload).int
                lock.notifyAll()
            }
            RESET -> synchronized(lock) { streams.remove(id).also { lock.notifyAll() } }?.let(::close)
        }
    }

    // ---- To the Mac ----

    /** With [lock] held. */
    private fun say(kind: Int, stream: Int = 0, payload: ByteArray = ByteArray(0)) {
        if (ended) return
        control.addLast(frame(kind, stream, payload))
        lock.notifyAll()
    }

    private fun write() {
        val batch = ByteArray(LARGEST)
        try {
            while (true) {
                var n = 0
                synchronized(lock) {
                    while (!ended) { n = fill(batch); if (n > 0) break; lock.wait() }
                    if (ended) return
                }
                // USB only hands over a full piece or one that ends in the middle of a packet.
                if (n % 512 == 0 && n != LARGEST) { frame(PAD).copyInto(batch, n); n += HEADER }
                output.write(batch, 0, n)
                output.flush()
            }
        } catch (_: IOException) {
            // Reading ends as well when the cable is out. When it isn't, the Mac's silence starts over.
        } catch (_: InterruptedException) {}
    }

    /** With [lock] held. Everyone gets a turn, so a long file doesn't hold up the rest. */
    private fun fill(batch: ByteArray): Int {
        var n = 0
        while (control.isNotEmpty()) {
            val next = control.first()
            val hello = next[0].toInt() == HELLO
            // A greeting goes by itself, so it's at the start of a piece.
            if (n + next.size > LARGEST || (hello && n > 0)) return n
            next.copyInto(batch, n)
            n += next.size
            control.removeFirst()
            if (hello) return n
        }
        var idle = 0
        while (idle < streams.size && LARGEST - n > HEADER) {
            val s = streams.values.first()
            streams.remove(s.id); streams[s.id] = s // to the back of the line
            val piece = s.outgoing.firstOrNull()
            val size = if (piece == null) 0 else minOf(piece.size - s.at, s.credit, LARGEST - n - HEADER)
            if (piece != null && size > 0) {
                ByteBuffer.wrap(batch, n, LARGEST - n).put(DATA.toByte()).putInt(s.id).putShort(size.toShort()).put(piece, s.at, size)
                n += HEADER + size
                s.at += size
                s.credit -= size
                s.waiting -= size
                if (s.at == piece.size) { s.outgoing.removeFirst(); s.at = 0 }
                idle = 0
                lock.notifyAll()
            } else idle++
            if (s.outgoing.isEmpty() && s.readAll && !s.saidEnd && LARGEST - n >= HEADER) {
                s.saidEnd = true
                frame(END, s.id).copyInto(batch, n)
                n += HEADER
                if (s.heardEnd) { streams.remove(s.id); threads.execute { close(s) } }
            }
        }
        return n
    }

    // ---- Connections ----

    /** Something on this phone connected to the port for [name]. Hangs up when there's no Mac. */
    fun open(name: String, socket: Socket) {
        val s = synchronized(lock) {
            if (!isUp || ended) null
            else Stream(nextId++, socket).also { streams[it.id] = it; say(OPEN, it.id, name.toByteArray()) }
        } ?: return socket.close()
        runCatching {
            socket.tcpNoDelay = true
            threads.execute { fromApp(s) }
            threads.execute { toApp(s) }
        }.onFailure { drop(s) }
    }

    private fun fromApp(s: Stream) {
        try {
            val from = s.socket.getInputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                synchronized(lock) { while (s.waiting > (if (slow) 16 else 128) * 1024 && streams[s.id] === s) lock.wait() }
                val n = from.read(buffer)
                synchronized(lock) {
                    if (streams[s.id] !== s) return
                    if (n < 0) s.readAll = true
                    else if (n > 0) { s.outgoing.addLast(buffer.copyOf(n)); s.waiting += n }
                    lock.notifyAll()
                }
                if (n < 0) return
            }
        } catch (_: IOException) { drop(s) } catch (_: InterruptedException) {}
    }

    private fun toApp(s: Stream) {
        try {
            val to = s.socket.getOutputStream()
            var taken = 0
            while (true) {
                val piece = s.incoming.take()
                if (synchronized(lock) { streams[s.id] !== s }) return
                if (piece.isEmpty()) {
                    s.socket.shutdownOutput()
                    val done = synchronized(lock) { s.heardEnd = true; s.saidEnd.also { if (it) streams.remove(s.id) } }
                    if (done) close(s)
                    return
                }
                to.write(piece)
                taken += piece.size
                if (taken >= WINDOW / 4) {
                    synchronized(lock) { say(CREDIT, s.id, ByteBuffer.allocate(4).putInt(taken).array()) }
                    taken = 0
                }
            }
        } catch (_: IOException) { drop(s) } catch (_: InterruptedException) {}
    }

    private fun drop(s: Stream) {
        val was = synchronized(lock) {
            (streams[s.id] === s).also { if (it) { streams.remove(s.id); say(RESET, s.id) } }
        }
        if (was) close(s)
    }

    private fun close(s: Stream) {
        runCatching { s.socket.close() }
        s.incoming.add(ByteArray(0)) // so its thread stops waiting
    }
}

/** The ports on this phone that lead to the Mac, by name. They stay the same for as long as the app runs. */
class CableDoors(private val mux: () -> CableMux?) {
    private val doors = ConcurrentHashMap<String, ServerSocket>()

    fun port(name: String): Int = doors.getOrPut(name) {
        ServerSocket(0, 16, InetAddress.getByName("127.0.0.1")).also { door ->
            Thread({
                while (true) {
                    val visitor = try { door.accept() } catch (_: IOException) { break }
                    mux()?.open(name, visitor) ?: runCatching { visitor.close() }
                }
            }, "cable-$name").apply { isDaemon = true; start() }
        }
    }.localPort
}
