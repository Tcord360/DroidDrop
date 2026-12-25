package com.photosync.android.link

import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.ClipMessage
import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * Sends one file in pieces over the connection. The other side answers "file-ok" or "file-error".
 * Once [stop] says so it ends early, and the other side refuses what it got.
 */
fun ClipLink.sendFile(id: String, name: String, size: Long, input: InputStream, onProgress: (Long) -> Unit = {}, stop: () -> Boolean = { false }) {
    send(JSONObject().put("t", "file-begin").put("id", id).put("name", name).put("size", size))
    val buffer = ByteArray(FileReceiver.CHUNK)
    var sent = 0L
    while (sent < size && !stop()) {
        val n = input.read(buffer, 0, minOf(buffer.size.toLong(), size - sent).toInt())
        if (n < 0) break // shorter than it was: the Mac sees that it's incomplete
        send(JSONObject().put("t", "file-data").put("id", id), if (n == buffer.size) buffer else buffer.copyOf(n))
        sent += n
        onProgress(sent)
    }
    send(JSONObject().put("t", "file-end").put("id", id))
}

/** Puts the pieces of files from the Mac together. [open] makes the place where a file goes. */
class FileReceiver(private val open: (name: String) -> Target) {
    /** Where one file is written. Exactly one of [finish] and [abandon] is called at the end. */
    interface Target {
        val output: OutputStream
        fun finish()
        fun abandon()
    }

    private class Incoming(val target: Target, val size: Long) { var got = 0L }

    private val incoming = HashMap<String, Incoming>()
    /** A file is on its way. */
    @Volatile var isBusy = false
        private set
    /** Files that arrived; a Mac that missed the confirmation sends them again. */
    private val done = HashSet<String>()

    /** Handles a "file-…" message and returns the answer for the Mac, if there is one. */
    fun handle(m: ClipMessage): JSONObject? = take(m).also { isBusy = incoming.isNotEmpty() }

    private fun take(m: ClipMessage): JSONObject? {
        val id = m.header.optString("id")
        return try {
            when (m.type) {
                "file-begin" -> {
                    if (id in done) return ok(id)
                    incoming.remove(id)?.let(::abandon)
                    incoming[id] = Incoming(open(safeName(m.header.optString("name"))), m.header.optLong("size"))
                    null
                }
                "file-data" -> {
                    incoming[id]?.let { it.target.output.write(m.payload); it.got += m.payload.size }
                    null
                }
                "file-end" -> {
                    val file = incoming[id] ?: return null
                    if (file.got != file.size) throw IOException("The file arrived incomplete")
                    file.target.output.close()
                    file.target.finish()
                    incoming.remove(id)
                    done += id
                    ok(id)
                }
                else -> null
            }
        } catch (e: Exception) {
            incoming.remove(id)?.let(::abandon)
            JSONObject().put("t", "file-error").put("id", id).put("error", "The phone couldn't save it: ${e.message}")
        }
    }

    /** The connection is gone; what was half done starts over later. */
    fun reset() {
        incoming.values.forEach(::abandon)
        incoming.clear()
        isBusy = false
    }

    private fun abandon(file: Incoming) {
        runCatching { file.target.output.close() }
        runCatching { file.target.abandon() }
    }

    private fun ok(id: String) = JSONObject().put("t", "file-ok").put("id", id)

    companion object {
        const val CHUNK = 512 * 1024

        fun safeName(name: String): String =
            name.substringAfterLast('/').replace(Regex("[\\\\:*?\"<>|\\p{Cntrl}]"), "_").trim().trimStart('.').take(200).ifEmpty { "File" }
    }
}
