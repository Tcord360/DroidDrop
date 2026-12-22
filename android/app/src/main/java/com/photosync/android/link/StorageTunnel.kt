package com.photosync.android.link

import com.photosync.android.clip.ClipLink
import org.json.JSONObject
import java.io.InputStream
import java.io.OutputStream

/** A second encrypted connection to the Mac that carries plain bytes, for [DavServer]. */
class StorageTunnel(private val link: ClipLink, private val busy: () -> Unit = {}) : AutoCloseable {
    val input = object : InputStream() {
        private var piece = ByteArray(0)
        private var at = 0

        override fun read(): Int = ByteArray(1).let { if (read(it, 0, 1) < 0) -1 else it[0].toInt() and 255 }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            while (at == piece.size) {
                piece = try { link.receive().payload } catch (_: java.io.EOFException) { return -1 }
                at = 0
                busy()
            }
            val n = minOf(len, piece.size - at)
            piece.copyInto(b, off, at, at + n)
            at += n
            return n
        }
    }

    val output = object : OutputStream() {
        override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)

        override fun write(b: ByteArray, off: Int, len: Int) {
            var from = off
            while (from < off + len) {
                val to = minOf(from + MAX_PIECE, off + len)
                link.send(JSONObject().put("t", "data"), b.copyOfRange(from, to))
                busy()
                from = to
            }
        }
    }

    override fun close() = link.close()

    private companion object { const val MAX_PIECE = 512 * 1024 }
}
