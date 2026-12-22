package com.photosync.android.link

import android.content.Context
import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.ClipMessage
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest

/** Something in a folder on the Mac. [path] is what the Mac calls it: "home/Documents/a.txt". */
class MacFile(json: JSONObject) {
    enum class Kind { FILE, FOLDER, PACKAGE }

    val path: String = json.getString("path")
    val name: String = json.getString("name")
    val kind = when (json.optString("kind", "folder")) { "file" -> Kind.FILE; "package" -> Kind.PACKAGE; else -> Kind.FOLDER }
    val size: Long = json.optLong("size")
    /** In milliseconds, or 0 when it's unknown. */
    val modified: Long = json.optLong("modified")
    val writable: Boolean = json.optBoolean("write")
    /** Changes whenever the file does. */
    val rev: String = json.optString("rev")

    val isFolder get() = kind == Kind.FOLDER
    val isFile get() = kind == Kind.FILE
    val mime: String get() = Downloads.mimeOf(name)
    val hasPicture get() = isFile && mime.run { startsWith("image/") || startsWith("video/") || this == "application/pdf" }

    companion object {
        fun list(json: JSONArray): List<MacFile> = (0 until json.length()).map { MacFile(json.getJSONObject(it)) }
        fun parent(path: String) = path.substringBeforeLast('/', "")
        /** Folders first, and "Photo 2" before "Photo 10". */
        val BY_NAME: Comparator<MacFile> = compareBy<MacFile> { !it.isFolder }.thenBy { sortKey(it.name) }.thenBy { it.name }
        val BY_DATE: Comparator<MacFile> = compareBy<MacFile> { !it.isFolder }.thenByDescending { it.modified }.then(BY_NAME)
        private fun sortKey(name: String) = Regex("\\d+").replace(name.lowercase()) { it.value.trimStart('0').padStart(20, '0') }
    }
}

/** The Mac said no, or can't be reached ([AWAY]). The message is for the person. */
class MacFileException(val code: String, message: String) : IOException(message) {
    companion object {
        const val AWAY = "away"
        fun away() = MacFileException(AWAY, "Can't reach your Mac. Check that it's awake and on the same network.")
    }
}

/**
 * The Mac's files, over connections of their own so notifications and the rest don't have to wait. The Mac's side is
 * MacFiles.swift; README.md lists the messages. Everything here blocks: use it off the main thread.
 */
object MacFiles {
    private const val PIECE = 512 * 1024
    /** Few, because on the Mac they share a queue with the live screens. */
    private const val AHEAD = 2
    /** macOS can be asking the person at the Mac for permission before it answers. */
    private const val TIMEOUT_MS = 120_000
    private const val KEEP_MS = 30_000

    private class Idle(val link: ClipLink, val since: Long)
    private val idle = ArrayDeque<Idle>()
    private val busy = HashSet<ClipLink>()

    /** The connection to the Mac is gone: whatever still waits for an answer shouldn't. */
    fun lost() {
        val all = synchronized(this) { (idle.map { it.link } + busy).also { idle.clear(); busy.clear() } }
        all.forEach { it.close() }
    }

    fun roots(context: Context): List<MacFile> = MacFile.list(ask(context, "roots").header.getJSONArray("roots"))

    fun list(context: Context, path: String): List<MacFile> =
        MacFile.list(JSONArray(String(ask(context, "list") { put("path", path) }.payload))).map { MacEdits.latest(it) }

    fun stat(context: Context, path: String): MacFile =
        if ('/' !in path) roots(context).firstOrNull { it.path == path } ?: throw MacFileException("gone", "That disk isn't connected to your Mac")
        else MacEdits.latest(item(ask(context, "stat") { put("path", path) }))

    fun thumbnail(context: Context, path: String, px: Int): ByteArray = ask(context, "thumb") { put("path", path).put("px", px) }.payload

    fun makeFolder(context: Context, folder: String, name: String): MacFile =
        item(ask(context, "mkdir", fresh = true) { put("path", folder).put("name", name) })

    /** Another name, another folder, or both. */
    fun move(context: Context, path: String, name: String? = null, to: String? = null): MacFile =
        item(ask(context, "move", fresh = true) { put("path", path).putOpt("name", name).putOpt("to", to) })

    fun trash(context: Context, path: String) { ask(context, "trash", fresh = true) { put("path", path) } }

    class Saved(val file: MacFile, /** The original changed meanwhile, so this is a second file next to it. */ val conflict: Boolean)

    /**
     * Sends a whole file. The Mac only uses it once it's complete and undamaged. With [name] it's a new file in the folder
     * [path]; otherwise it takes the place of the file [path], as long as that's still at [rev].
     */
    fun save(context: Context, path: String, name: String?, rev: String?, input: InputStream, onProgress: (Long) -> Unit = {}): Saved {
        val link = take(context, fresh = true).first
        try {
            link.send(JSONObject().put("t", "write-begin").put("path", path).putOpt("name", name))
            answer(link)
            val sum = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(PIECE)
            var size = 0L
            var unanswered = 0
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                sum.update(buffer, 0, n)
                link.send(JSONObject().put("t", "write"), if (n == PIECE) buffer else buffer.copyOf(n))
                size += n
                if (++unanswered > AHEAD) { answer(link); unanswered-- }
                onProgress(size)
            }
            repeat(unanswered) { answer(link) }
            link.send(JSONObject().put("t", "write-end").put("path", path).putOpt("name", name).putOpt("rev", rev)
                .put("size", size).put("sha", hex(sum.digest())))
            val m = answer(link)
            give(link)
            return Saved(item(m), m.header.optBoolean("conflict"))
        } catch (e: Exception) {
            drop(link)
            throw e as? MacFileException ?: MacFileException.away()
        }
    }

    fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }

    /** Reads one file, in any order. Pieces that will be needed next are on their way already. Fails if the file changes on the Mac. */
    class Reader(context: Context, private val file: MacFile) : AutoCloseable {
        private val link = take(context, fresh = false).first
        private val pieces = object : LinkedHashMap<Long, ByteArray>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, ByteArray>) = size > AHEAD + 2
        }
        private val asked = ArrayDeque<Long>()
        private var last = -1L
        private var broken = false

        /** Fills [into], unless the file ends before that. Returns how much it is. */
        @Synchronized
        fun read(at: Long, into: ByteArray, count: Int = into.size): Int {
            if (broken) throw MacFileException.away()
            try {
                var done = 0
                while (done < count && at + done < file.size) {
                    val number = (at + done) / PIECE
                    val from = ((at + done) % PIECE).toInt()
                    val piece = piece(number)
                    if (from >= piece.size) throw MacFileException("changed", "It changed on the Mac in the meantime")
                    val n = minOf(count - done, piece.size - from)
                    piece.copyInto(into, done, from, from + n)
                    done += n
                }
                return done
            } catch (e: Exception) {
                broken = true
                throw e as? MacFileException ?: MacFileException.away()
            }
        }

        private fun piece(number: Long): ByteArray {
            pieces[number]?.let { if (number != last) { last = number; readAhead(number) }; return it }
            if (number !in asked) ask(number)
            if (number == last + 1) readAhead(number)
            last = number
            while (true) {
                val m = answer(link)
                val got = asked.removeFirst()
                pieces[got] = m.payload
                if (got == number) return m.payload
            }
        }

        private fun readAhead(number: Long) {
            for (next in number + 1..number + AHEAD)
                if (next * PIECE < file.size && next !in asked && next !in pieces) ask(next)
        }

        private fun ask(number: Long) {
            link.send(JSONObject().put("t", "read").put("path", file.path).put("rev", file.rev).put("at", number * PIECE).put("n", PIECE))
            asked += number
        }

        /** Not synchronized: it also ends a read that's still waiting. */
        override fun close() { if (broken || asked.isNotEmpty()) drop(link) else give(link) }
    }

    fun download(context: Context, file: MacFile, output: java.io.OutputStream, onProgress: (Long) -> Unit = {}) {
        Reader(context, file).use { reader ->
            val buffer = ByteArray(PIECE)
            var at = 0L
            while (at < file.size) {
                val n = reader.read(at, buffer)
                output.write(buffer, 0, n)
                at += n
                onProgress(at)
            }
        }
    }

    // ---- Connections ----

    private fun item(m: ClipMessage) = MacFile(m.header.getJSONObject("item"))

    private fun answer(link: ClipLink): ClipMessage {
        val m = link.receive()
        if (m.type != "ok") throw MacFileException(m.header.optString("code"), m.header.optString("error").ifEmpty { "Your Mac couldn't do that" })
        return m
    }

    /** One question, one answer. [fresh] for what mustn't happen twice: a connection that was idle may turn out to be dead. */
    private fun ask(context: Context, type: String, fresh: Boolean = false, fill: JSONObject.() -> Unit = {}): ClipMessage {
        val message = JSONObject().put("t", type).apply(fill)
        var (link, used) = take(context, fresh)
        while (true) {
            try {
                link.send(message)
                return answer(link).also { give(link) }
            } catch (e: MacFileException) {
                give(link)
                throw e
            } catch (e: Exception) {
                drop(link)
                if (!used) throw MacFileException.away()
                link = take(context, fresh = true).first
                used = false
            }
        }
    }

    /** A connection, and whether it was used before. */
    private fun take(context: Context, fresh: Boolean): Pair<ClipLink, Boolean> {
        val now = System.currentTimeMillis()
        val old = ArrayList<ClipLink>()
        val found = synchronized(this) {
            while (idle.isNotEmpty() && now - idle.first().since > KEEP_MS) old += idle.removeFirst().link
            (if (fresh) null else idle.removeLastOrNull()?.link)?.also { busy += it }
        }
        old.forEach { it.close() }
        if (found != null) return found to true
        if (MacInfo.parse(LinkPrefs(context).macInfo)?.files == null) throw MacFileException("old", "Update DroidDrop on your Mac first")
        val link = try { LinkTunnels.open(context, "files") } catch (e: Exception) { throw MacFileException.away() }
            ?: throw MacFileException("unpaired", "Connect Phone and Mac in DroidDrop first")
        link.setTimeout(TIMEOUT_MS)
        synchronized(this) { busy += link }
        return link to false
    }

    private fun give(link: ClipLink) {
        val keep = synchronized(this) {
            // Not there any more: the connection to the Mac was lost meanwhile.
            busy.remove(link) && (idle.size < 4).also { if (it) idle.addLast(Idle(link, System.currentTimeMillis())) }
        }
        if (!keep) link.close()
    }

    private fun drop(link: ClipLink) {
        synchronized(this) { busy -= link }
        link.close()
    }
}
