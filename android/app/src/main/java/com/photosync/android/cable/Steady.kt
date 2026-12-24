package com.photosync.android.cable

import org.json.JSONObject
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Connections to the Mac that go on when the way there changes: from the cable to Wi-Fi and back. Each starts
 * at a port of this phone that only this phone can reach, like [CableDoors]. Both ends keep what the other
 * hasn't confirmed yet, and send it again over the next way (SteadyServer.swift). README.md has the protocol.
 *
 * [routes] gives the ways to the Mac, best first. [identity] is what the Mac knows this phone by, and the
 * key they share: without that key nobody can take over a connection.
 */
class Steady(
    private val routes: () -> List<Route>,
    private val identity: () -> Pair<String, ByteArray>?,
    private val onMac: (JSONObject) -> Unit = {},
    private val graceMs: Long = 15_000,
) {
    /** [connect] may take a while and fails when it doesn't lead anywhere. */
    class Route(val wired: Boolean, val connect: () -> Socket)

    companion object {
        const val DATA = 0; const val ACK = 1; const val END = 2; const val RESET = 3; const val PING = 4; const val PONG = 5
        const val HEADER = 5
        private const val PIECE = 64 * 1024
        private const val LARGEST = 1024 * 1024
        /** How much may be underway: enough for a fast cable, but not seconds of video on slow Wi-Fi. */
        private const val LEAST = 256L * 1024
        private const val MOST = 4L * 1024 * 1024
        private const val CONFIRM = 32L * 1024
        private const val SILENCE_MS = 5_000L

        fun proof(key: ByteArray, words: String): String = Base64.getEncoder().encodeToString(
            Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal("droiddrop-steady $words".toByteArray()))
    }

    private val streams = ConcurrentHashMap<String, Stream>()
    private val doors = ConcurrentHashMap<String, ServerSocket>()
    private val threads = Executors.newCachedThreadPool { r -> Thread(r, "steady").apply { isDaemon = true } }
    private val timer = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "steady-timer").apply { isDaemon = true } }
    /** The Mac answered like one that knows this, at least once. */
    @Volatile private var worked = false
    @Volatile private var refusedAt = 0L

    /** The port on this phone that leads to that part of the Mac, or null when it can't work now. */
    fun port(name: String): Int? {
        if (identity() == null || (!worked && refusedAt != 0L && System.nanoTime() - refusedAt < 60_000_000_000L)) return null
        return doors.getOrPut(name) {
            ServerSocket().also { door ->
                door.receiveBufferSize = PIECE * 2 // What waits here, waits twice.
                door.bind(java.net.InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 16)
                Thread({
                    while (true) {
                        val visitor = try { door.accept() } catch (_: IOException) { doors.remove(name, door); break } // the next gets another
                        Stream(name, visitor).start()
                    }
                }, "steady-$name").apply { isDaemon = true; start() }
            }
        }.localPort
    }

    /** The cable is in: everything goes on over that. */
    fun prefer() { streams.values.forEach { s -> threads.execute { s.moveToCable() } } }

    /** The network changed: finds out soon whether what's underway still gets through. */
    fun check() { streams.values.forEach { it.check(always = true) } }

    private class Pipe(val wired: Boolean, val socket: Socket, val input: DataInputStream) {
        val output = socket.getOutputStream()!!
        fun send(kind: Int, payload: ByteArray = ByteArray(0)) =
            output.write(ByteBuffer.allocate(HEADER + payload.size).put(kind.toByte()).putInt(payload.size).put(payload).array())
        fun send(kind: Int, count: Long) = send(kind, ByteBuffer.allocate(8).putLong(count).array())
        fun close() { runCatching { socket.close() } }
    }

    private class Gone : IOException("The Mac doesn't know this connection")

    private inner class Stream(val name: String, val visitor: Socket) {
        val id = UUID.randomUUID().toString()
        /** Held while writing to [pipe], so that everything goes in order. Taken before [lock]. */
        private val writing = Any()
        private val lock = Object()
        // Guarded by [lock]. The end counts as one byte.
        private val kept = ArrayDeque<ByteArray>()
        private var keptFrom = 0L
        private var written = 0L
        private var saidEnd = false
        private var limit = LEAST * 2
        private var measured = 0L
        private var measuredAt = System.nanoTime()
        private var received = 0L
        private var delivered = 0L
        private var heardEnd = false
        private var closed = false
        private var pipe: Pipe? = null
        private var next: Pipe? = null
        private var tries = 0L
        /** What came from the Mac; an empty piece is the end. */
        private val incoming = LinkedBlockingQueue<ByteArray>()
        @Volatile private var lastHeard = System.nanoTime()
        @Volatile private var checking = false

        fun start() {
            streams[id] = this
            runCatching { visitor.tcpNoDelay = true; visitor.sendBufferSize = PIECE * 2; threads.execute(::carry) }.onFailure { close() }
        }

        // ---- The way to the Mac ----

        private fun carry() {
            var lostAt = System.nanoTime()
            var started = false
            while (!isClosed()) {
                val open = try { attach(started) } catch (_: Gone) { return close() }
                if (open == null) {
                    if (!started || System.nanoTime() - lostAt > graceMs * 1_000_000) return close()
                    synchronized(lock) { if (next == null && !closed) lock.wait(300) }
                    continue
                }
                // Made while this one was still being set up: moveToCable makes another when it's needed.
                synchronized(lock) { next.also { next = null } }?.close()
                if (!started) {
                    started = true
                    threads.execute(::fromApp)
                    threads.execute(::toApp)
                }
                // Came in while this was being set up.
                if (!open.wired && routes().firstOrNull()?.wired == true) threads.execute(::moveToCable)
                try { listen(open) } catch (_: IOException) {}
                open.close()
                synchronized(writing) { synchronized(lock) { if (pipe === open) pipe = null } }
                lostAt = System.nanoTime()
            }
        }

        private fun attach(again: Boolean): Pipe? {
            synchronized(lock) { next.also { next = null } }?.let { p -> introduce(p, again)?.let { return it } }
            for (route in routes()) {
                if (isClosed()) return null
                val p = runCatching { pipe(route) }.getOrNull() ?: continue
                introduce(p, again)?.let { return it }
            }
            return null
        }

        private fun pipe(route: Route): Pipe {
            val socket = route.connect()
            try {
                socket.tcpNoDelay = true
                socket.soTimeout = 5_000
                return Pipe(route.wired, socket, DataInputStream(socket.getInputStream().buffered(PIECE)))
            } catch (e: IOException) { socket.close(); throw e }
        }

        /** Tells the Mac which connection this is and how far it got, and sends what the Mac missed. */
        private fun introduce(p: Pipe, again: Boolean): Pipe? {
            try {
                val (phone, key) = identity() ?: throw Gone()
                val (n, got) = synchronized(lock) { ++tries to received }
                val hello = JSONObject().put("t", "steady").put("v", 1).put("id", phone).put("s", id).put("name", name)
                    .put("n", n).put("got", got).put("proof", proof(key, "phone $phone $id $name $n $got")).toString().toByteArray()
                p.output.write(ByteBuffer.allocate(4 + hello.size).putInt(hello.size).put(hello).array())
                val size = p.input.read().let { first ->
                    if (first < 0) { if (!worked) refusedAt = System.nanoTime(); throw IOException("Refused") }
                    (first shl 24) or (p.input.readUnsignedByte() shl 16) or p.input.readUnsignedShort()
                }
                if (size !in 2..65536) throw IOException("Not a steady Mac")
                val m = JSONObject(String(ByteArray(size).also(p.input::readFully)))
                if (m.optString("t") != "steady") { if (!worked) refusedAt = System.nanoTime(); throw IOException("Not a steady Mac") }
                val theirs = m.optLong("got")
                if (m.optString("proof") != proof(key, "mac $id $n $theirs ${m.optBoolean("gone")}")) throw IOException("Not the paired Mac")
                worked = true
                if (m.optBoolean("gone")) throw Gone()
                if (!again) onMac(m)
                p.socket.soTimeout = 0
                lastHeard = System.nanoTime()
                synchronized(writing) {
                    val missed = synchronized(lock) {
                        if (closed) throw IOException("Closed")
                        if (theirs < keptFrom || theirs > written) throw Gone()
                        confirmed(theirs)
                        pipe = p
                        kept.toList()
                    }
                    // The first may be there in part.
                    var skip = (theirs - synchronized(lock) { keptFrom }).toInt()
                    for (piece in missed) {
                        if (piece.isEmpty()) p.send(END) else p.send(DATA, if (skip > 0) piece.copyOfRange(skip, piece.size) else piece)
                        skip = 0
                    }
                }
                return p
            } catch (e: Gone) { p.close(); throw e } catch (_: Exception) {
                p.close()
                synchronized(lock) { if (pipe === p) pipe = null }
                return null
            }
        }

        fun moveToCable() {
            if (synchronized(lock) { pipe.let { it == null || it.wired } }) return
            val route = routes().firstOrNull()?.takeIf { it.wired } ?: return
            // First the new way, so the old one is only let go when there is one.
            val p = runCatching { pipe(route) }.getOrNull() ?: return
            val old = synchronized(lock) { pipe?.takeIf { !it.wired && next == null && !closed }?.also { next = p } } ?: return p.close()
            old.close()
        }

        private fun listen(p: Pipe) {
            while (true) {
                val kind = p.input.readUnsignedByte()
                val size = p.input.readInt()
                if (size !in 0..LARGEST) throw IOException("Bad piece")
                val payload = if (size == 0) ByteArray(0) else ByteArray(size).also(p.input::readFully)
                lastHeard = System.nanoTime()
                when (kind) {
                    DATA -> if (size > 0) { synchronized(lock) { received += size }; incoming.add(payload) }
                    END -> { synchronized(lock) { received++ }; incoming.add(payload) }
                    ACK -> if (size == 8) { synchronized(lock) { confirmed(ByteBuffer.wrap(payload).long) }; closeIfDone() }
                    RESET -> return close(tell = false)
                    PING -> threads.execute { write { it.send(PONG) } }
                }
            }
        }

        /** With [lock] held: the Mac has everything up to here. */
        private fun confirmed(count: Long) {
            if (count > written) return
            while (kept.isNotEmpty()) {
                val size = maxOf(1, kept.first().size)
                if (keptFrom + size > count) break
                keptFrom += size
                measured += size
                kept.removeFirst()
            }
            // As much as goes through in about a seventh of a second.
            val time = System.nanoTime() - measuredAt
            if (time > 100_000_000) {
                limit = (measured * 150_000_000.0 / time).toLong().coerceIn(LEAST, MOST)
                measured = 0
                measuredAt = System.nanoTime()
            }
            lock.notifyAll()
        }

        /** Failing is no problem: it goes again over the next way. */
        private fun write(what: (Pipe) -> Unit) = synchronized(writing) {
            val p = synchronized(lock) { pipe } ?: return@synchronized
            try { what(p) } catch (_: IOException) { p.close() }
        }

        /** Wi-Fi that's gone often says nothing. What waits for an answer finds out. */
        fun check(always: Boolean = false) {
            if (checking) return
            checking = true
            timer.schedule({
                val p = synchronized(lock) { pipe }
                val waits = synchronized(lock) { kept.isNotEmpty() && !closed }
                if (p == null || !(waits || always) || System.nanoTime() - lastHeard < SILENCE_MS * 500_000) {
                    checking = false
                    if (waits) check()
                } else {
                    val asked = System.nanoTime()
                    threads.execute { write { it.send(PING) } }
                    timer.schedule({
                        checking = false
                        if (lastHeard < asked) p.close() else if (waits) check()
                    }, SILENCE_MS, TimeUnit.MILLISECONDS)
                }
            }, if (always) 0 else SILENCE_MS / 2, TimeUnit.MILLISECONDS)
        }

        // ---- The app ----

        private fun fromApp() {
            try {
                val from: InputStream = visitor.getInputStream()
                val buffer = ByteArray(PIECE)
                while (true) {
                    synchronized(lock) { while (!closed && written - keptFrom >= limit) lock.wait() }
                    val n = from.read(buffer)
                    if (n == 0) continue
                    val piece = if (n < 0) ByteArray(0) else buffer.copyOf(n)
                    synchronized(writing) {
                        synchronized(lock) {
                            if (closed) return
                            kept.addLast(piece)
                            written += maxOf(1, piece.size)
                            if (n < 0) saidEnd = true
                        }
                        write { if (n < 0) it.send(END) else it.send(DATA, piece) }
                    }
                    check()
                    if (n < 0) return
                }
            } catch (_: IOException) { close() } catch (_: InterruptedException) {}
        }

        private fun toApp() {
            try {
                val to = visitor.getOutputStream()
                var told = 0L
                while (true) {
                    val piece = incoming.take()
                    if (isClosed()) return
                    if (piece.isEmpty()) visitor.shutdownOutput() else to.write(piece)
                    val now = synchronized(lock) { delivered += maxOf(1, piece.size); if (piece.isEmpty()) heardEnd = true; delivered }
                    if (now - told >= CONFIRM || incoming.isEmpty()) { told = now; write { it.send(ACK, now) } }
                    if (piece.isEmpty()) return closeIfDone()
                }
            } catch (_: IOException) { close() } catch (_: InterruptedException) {}
        }

        private fun isClosed() = synchronized(lock) { closed }

        private fun closeIfDone() { if (synchronized(lock) { heardEnd && saidEnd && kept.isEmpty() }) close(tell = false) }

        private fun close(tell: Boolean = true) {
            val (p, n) = synchronized(lock) {
                if (closed) return
                closed = true
                lock.notifyAll()
                pipe to next
            }
            streams.remove(id)
            runCatching { visitor.close() }
            incoming.add(ByteArray(0)) // so its thread stops waiting
            n?.close()
            if (p != null) threads.execute {
                // Not when the way is stuck: closing it says enough then.
                timer.schedule({ p.close() }, 2, TimeUnit.SECONDS)
                synchronized(writing) { runCatching { if (tell) p.send(RESET) } }
                p.close()
            }
        }
    }
}
