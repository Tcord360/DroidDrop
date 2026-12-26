package com.photosync.android.clip

import org.json.JSONObject
import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.security.interfaces.ECPublicKey
import java.util.Base64

/** Something that was copied. */
class Clip(val id: String, val kind: String, val mime: String, val data: ByteArray, val copiedAtMs: Long) {
    val isText get() = kind == TEXT
    companion object { const val TEXT = "text"; const val IMAGE = "image" }
}

class ClipMessage(val header: JSONObject, val payload: ByteArray) {
    val type: String get() = header.optString("t")
}

class PairedMac(val id: String, val name: String, val key: ByteArray)

/** The Mac answered, but doesn't want this phone ("unknown-phone", "not-pairing", "busy"). */
class RefusedException(val code: String) : IOException(code)

/** An open, encrypted connection to a paired Mac. Calls block; use it off the main thread. */
class ClipLink private constructor(private val socket: Socket) : AutoCloseable {
    private val input = DataInputStream(socket.getInputStream().buffered())
    private lateinit var channel: ClipChannel

    private fun readFrame(max: Int): ByteArray {
        val length = input.readInt()
        if (length <= 0 || length > max) throw IOException("Bad message")
        return ByteArray(length).also { input.readFully(it) }
    }

    private fun writeFrame(frame: ByteArray) = socket.getOutputStream().run {
        write(ByteBuffer.allocate(4 + frame.size).putInt(frame.size).put(frame).array()); flush()
    }

    private fun sendPlain(json: JSONObject) = writeFrame(json.toString().toByteArray())

    private fun readPlain(): JSONObject {
        val m = JSONObject(String(readFrame(4096)))
        if (m.optString("t") == "error") throw RefusedException(m.optString("code"))
        return m
    }

    @Synchronized
    fun send(header: JSONObject, payload: ByteArray = ByteArray(0)) {
        val json = header.toString().toByteArray()
        writeFrame(channel.seal(ByteBuffer.allocate(4 + json.size + payload.size).putInt(json.size).put(json).put(payload).array()))
    }

    fun send(clip: Clip) = send(
        JSONObject().put("t", "clip").put("id", clip.id).put("kind", clip.kind).put("mime", clip.mime)
            .put("age", (System.currentTimeMillis() - clip.copiedAtMs).coerceAtLeast(0)),
        clip.data,
    )

    fun receive(): ClipMessage {
        val plain = channel.open(readFrame(MAX_FRAME))
        val length = ByteBuffer.wrap(plain).int
        if (length < 0 || length > plain.size - 4) throw IOException("Bad message")
        return ClipMessage(JSONObject(String(plain, 4, length)), plain.copyOfRange(4 + length, plain.size))
    }

    /** How long [receive] waits; 0 is forever. */
    fun setTimeout(ms: Int) { socket.soTimeout = ms }

    override fun close() { runCatching { socket.close() } }

    companion object {
        const val DEFAULT_PORT = 8766
        const val MAX_FRAME = 24 * 1024 * 1024
        /** Longer than the 25 s between our pings, so silence means the connection is gone. */
        private const val READ_TIMEOUT_MS = 60_000

        /** In front of a name, as a host: that part of the Mac at the other end of the cable (Cable.kt). */
        const val CABLE = "cable:"
        /** The port on this phone that leads to that part of the Mac, or null without a cable. */
        @Volatile var cablePort: (name: String) -> Int? = { null }

        /** The same, but over the cable or Wi-Fi, whichever is there, and it stays when that changes (Steady.kt). */
        const val STEADY = "steady:"
        /** The port on this phone for that, or null when the Mac's app is too old for it. */
        @Volatile var steadyPort: (name: String) -> Int? = { null }

        /** The same over Bluetooth, once that's connected (Bluetooth.kt). */
        const val BLUETOOTH = "bluetooth:"
        @Volatile var bluetoothPort: (name: String) -> Int? = { null }

        private fun b64(b: ByteArray): String = Base64.getEncoder().encodeToString(b)
        private fun JSONObject.bytes(key: String): ByteArray = Base64.getDecoder().decode(getString(key))

        private fun open(host: String, port: Int): ClipLink {
            val socket = Socket()
            try {
                val address = when {
                    host.startsWith(CABLE) -> InetSocketAddress("127.0.0.1", cablePort(host.removePrefix(CABLE)) ?: throw IOException("The cable isn't connected"))
                    host.startsWith(STEADY) -> InetSocketAddress("127.0.0.1", steadyPort(host.removePrefix(STEADY)) ?: throw IOException("The Mac can't do that yet"))
                    host.startsWith(BLUETOOTH) -> InetSocketAddress("127.0.0.1", bluetoothPort(host.removePrefix(BLUETOOTH)) ?: throw IOException("No Bluetooth"))
                    else -> InetSocketAddress(host, port)
                }
                socket.connect(address, 4_000)
                socket.soTimeout = 10_000
                socket.tcpNoDelay = true
                return ClipLink(socket)
            } catch (e: Exception) { socket.close(); throw e }
        }

        /**
         * Pairs with a Mac. [confirm] gets the code and the Mac's name, and returns whether the
         * person says the Mac shows the same code. Then the Mac has to agree as well.
         */
        fun pair(host: String, port: Int, phoneId: String, phoneName: String, confirm: (String, String) -> Boolean): PairedMac {
            open(host, port).use { link ->
                val mine = ClipCrypto.newKeyPair()
                val phoneKey = ClipCrypto.encode(mine.public as ECPublicKey)
                val phoneNonce = ClipCrypto.randomBytes(16)
                link.sendPlain(JSONObject().put("t", "pair").put("v", 1).put("id", phoneId).put("name", phoneName)
                    .put("c", b64(ClipCrypto.commitment(phoneKey, phoneNonce))))
                val m = link.readPlain()
                val macKey = m.bytes("pk")
                val macNonce = m.bytes("n")
                link.sendPlain(JSONObject().put("t", "pair-open").put("pk", b64(phoneKey)).put("n", b64(phoneNonce)))
                val key = ClipCrypto.pairKey(mine, macKey, phoneKey, phoneNonce, macNonce)
                link.channel = ClipChannel(key, phoneNonce, macNonce)
                val name = m.optString("name", "Mac")
                if (!confirm(ClipCrypto.code(phoneKey, macKey, phoneNonce, macNonce), name)) throw IOException("Pairing cancelled")
                link.send(JSONObject().put("t", "confirm"))
                link.socket.soTimeout = 120_000
                if (link.receive().type != "confirm") throw IOException("Pairing failed")
                return PairedMac(m.getString("id"), name, key)
            }
        }

        /**
         * Connects to a paired Mac. Fails unless the other side has the paired key. With [tunnel], the
         * connection carries what the Mac asked for under that id (StorageTunnel), and may stay silent.
         */
        fun connect(host: String, port: Int, phoneId: String, phoneName: String, key: ByteArray, tunnel: String? = null): ClipLink {
            val link = open(host, port)
            try {
                val phoneNonce = ClipCrypto.randomBytes(16)
                link.sendPlain(JSONObject().put("t", "hello").put("v", 1).put("id", phoneId).put("n", b64(phoneNonce)))
                link.channel = ClipChannel(key, phoneNonce, link.readPlain().bytes("n"))
                link.send(JSONObject().put("t", "ready").put("name", phoneName).putOpt("tunnel", tunnel)
                    .putOpt("way", if (host.startsWith(BLUETOOTH)) "bluetooth" else null)) // so the Mac leaves out what's too much for it
                if (link.receive().type != "ready") throw IOException("Not the paired Mac")
                link.socket.soTimeout = if (tunnel == null) READ_TIMEOUT_MS else 0
                return link
            } catch (e: Exception) { link.close(); throw e }
        }
    }
}
