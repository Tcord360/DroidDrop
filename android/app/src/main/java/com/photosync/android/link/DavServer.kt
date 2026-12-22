package com.photosync.android.link

import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.text.Normalizer
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID

/**
 * Lets the Mac use folders of this phone as a disk. It speaks WebDAV, which Finder can mount, over any
 * pair of streams: here, an encrypted connection to the paired Mac. No Android code, so it runs in tests.
 *
 * With one folder in [roots], that folder is the disk; with more, each is a folder on it.
 * [base] is the path every request has to start with. [changed] hears about new, moved and deleted files.
 */
class DavServer(
    private val roots: Map<String, File>,
    private val macFiles: File,
    private val base: String,
    private val changed: (File) -> Unit = {},
) {
    private class Fail(val status: Int) : IOException("HTTP $status")

    private class Request(val method: String, val path: String, val headers: Map<String, String>, val body: Body)

    private val baseParts = base.split('/').filter { it.isNotEmpty() }

    /** Answers requests until the other side closes the connection. */
    fun serve(input: InputStream, output: OutputStream) {
        val source = input.buffered(PIECE)
        val out = output.buffered(PIECE)
        while (true) {
            val request = read(source, out) ?: return
            var close = request.headers["connection"].equals("close", ignoreCase = true)
            val answer = Answer(out, request.method == "HEAD")
            try {
                handle(request, answer)
            } catch (e: Exception) {
                if (answer.started || e is EOFException) throw e
                val full = e.message?.let { "ENOSPC" in it || "No space" in it } == true
                val status = (e as? Fail)?.status ?: if (full) 507 else if (e is IOException || e is SecurityException) 403 else 500
                // Don't take in gigabytes that have nowhere to go.
                if (!request.body.isSmall) close = true
                answer.send(status, close = close)
            }
            out.flush()
            if (close) return
            request.body.skipRest()
        }
    }

    // ---- Requests ----

    private fun handle(r: Request, answer: Answer) {
        val parts = parts(r.path)
        // Take in the whole question before answering: an answer that comes too early confuses macOS.
        if (r.method == "PROPFIND" || r.method == "PROPPATCH" || r.method == "LOCK") r.body.readSmall()
        when (r.method) {
            "OPTIONS" -> answer.send(200, mapOf("DAV" to "1, 2", "MS-Author-Via" to "DAV",
                "Allow" to "OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY, PROPFIND, PROPPATCH, LOCK, UNLOCK"))
            "PROPFIND" -> list(parts, r.headers["depth"] != "0", answer)
            "GET", "HEAD" -> get(file(parts), r, answer)
            "PUT" -> put(writable(parts), r, answer)
            "MKCOL" -> {
                val dir = writable(parts)
                if (r.body.readSmall().isNotEmpty()) throw Fail(415)
                if (dir.exists()) throw Fail(405)
                if (dir.parentFile?.isDirectory != true) throw Fail(409)
                if (!dir.mkdir()) throw Fail(403)
                answer.send(201)
            }
            "DELETE" -> {
                val file = writable(parts)
                if (!file.exists()) throw Fail(404)
                val gone = file.deleteRecursively()
                report(file)
                if (!gone) throw Fail(403)
                extras(parts).deleteRecursively()
                answer.send(204)
            }
            "MOVE", "COPY" -> relocate(parts, r, answer)
            "PROPPATCH" -> {
                // Dates and flags from the Mac: Android has nowhere to keep them, and Finder only needs a yes.
                if (!file(parts).exists()) throw Fail(404)
                answer.xml(207, multistatus { append("<D:response><D:href>${href(parts)}</D:href>" +
                    "<D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>") })
            }
            "LOCK" -> lock(writable(parts), r, answer)
            "UNLOCK" -> answer.send(204)
            else -> throw Fail(501)
        }
    }

    private fun get(file: File, r: Request, answer: Answer) {
        if (file.isDirectory) return answer.send(200) // Finder only asks whether it's there
        if (!file.isFile) throw Fail(404)
        val tag = tag(file)
        val size = file.length()
        val headers = mutableMapOf("ETag" to tag, "Last-Modified" to httpDate(file.lastModified()),
            "Accept-Ranges" to "bytes", "Content-Type" to "application/octet-stream")
        if (r.headers["if-none-match"]?.contains(tag) == true) return answer.send(304, headers)
        val range = r.headers["range"].takeIf { r.headers["if-range"].let { it == null || it == tag } }?.let { range(it, size) }
        if (range != null && range.isEmpty()) return answer.send(416, headers + ("Content-Range" to "bytes */$size"))
        if (range != null) headers["Content-Range"] = "bytes ${range.first}-${range.last}/$size"
        val from = range?.first ?: 0
        var left = if (range != null) range.last - range.first + 1 else size
        if (r.method == "HEAD") return answer.head(if (range != null) 206 else 200, headers, left)
        RandomAccessFile(file, "r").use { input ->
            input.seek(from)
            answer.head(if (range != null) 206 else 200, headers, left)
            val buffer = ByteArray(PIECE)
            while (left > 0) {
                val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
                if (n < 0) throw IOException("The file got shorter") // the Mac notices the missing part
                answer.out.write(buffer, 0, n)
                left -= n
            }
        }
    }

    /** null: send everything. Empty: past the end of the file. */
    private fun range(header: String, size: Long): LongRange? {
        val m = Regex("""bytes=(\d*)-(\d*)""").matchEntire(header.trim()) ?: return null
        val (a, b) = m.destructured
        val first = a.toLongOrNull()
        val last = b.toLongOrNull()
        return when {
            first != null -> first..minOf(last ?: Long.MAX_VALUE, size - 1)
            last != null -> maxOf(0, size - last)..size - 1
            else -> null
        }
    }

    private fun put(file: File, r: Request, answer: Answer) {
        if (file.isDirectory) throw Fail(405)
        val folder = file.parentFile!!
        needFolder(file)
        val expected = (r.headers["x-expected-entity-length"] ?: r.headers["content-length"])?.toLongOrNull() ?: 0
        if (expected > folder.usableSpace) throw Fail(507)
        val existed = file.exists()
        // Written next to it first, so an interrupted copy never damages the file that was there.
        val part = File(folder, UPLOAD + UUID.randomUUID())
        try {
            part.outputStream().use { r.body.copyTo(it, PIECE) }
            Files.move(part.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
        } finally {
            part.delete()
        }
        report(file)
        answer.send(if (existed) 204 else 201, mapOf("ETag" to tag(file)))
    }

    private fun relocate(parts: List<String>, r: Request, answer: Answer) {
        val from = if (r.method == "MOVE") writable(parts) else file(parts)
        val target = parts(URI(r.headers["destination"] ?: throw Fail(400)).rawPath ?: throw Fail(400))
        val to = writable(target)
        if (!from.exists()) throw Fail(404)
        needFolder(to)
        val existed = to.exists()
        // Changing only capitals: to Android it's the same file.
        val same = existed && Files.isSameFile(from.toPath(), to.toPath())
        if (same && (r.method == "COPY" || from.name == to.name)) throw Fail(403)
        if (!same) {
            if (isInside(to, from) || isInside(from, to)) throw Fail(403)
            if (existed && r.headers["overwrite"].equals("F", ignoreCase = true)) throw Fail(412)
            if (existed && (to.isDirectory || from.isDirectory) && !to.deleteRecursively()) throw Fail(403)
        }
        if (r.method == "MOVE") {
            if (!from.renameTo(to)) { // to or from an SD card
                copy(from, to, deep = true)
                if (!from.deleteRecursively()) throw Fail(403)
            }
            extras(parts).let { if (it.isDirectory) { extras(target).deleteRecursively(); extras(target).parentFile?.mkdirs(); it.renameTo(extras(target)) } }
            report(from)
        } else copy(from, to, deep = r.headers["depth"] != "0")
        report(to)
        answer.send(if (existed && !same) 204 else 201)
    }

    private fun copy(from: File, to: File, deep: Boolean) {
        if (from.isFile) { from.copyTo(to, overwrite = true, bufferSize = PIECE); return }
        if (!to.isDirectory && !to.mkdir()) throw Fail(403)
        if (deep) for (child in from.listFiles().orEmpty()) copy(child, File(to, child.name), true)
    }

    /** Only one Mac uses this, so every lock is granted. Finder won't write without one. */
    private fun lock(file: File, r: Request, answer: Answer) {
        val held = Regex("<([^<>]*opaquelocktoken:[^<>]*)>|<(urn:uuid:[^<>]*)>").find(r.headers["if"].orEmpty())
        val token = held?.groupValues?.drop(1)?.firstOrNull { it.isNotEmpty() } ?: "opaquelocktoken:${UUID.randomUUID()}"
        var status = 200
        if (!file.exists()) {
            needFolder(file)
            if (!file.createNewFile()) throw Fail(403)
            status = 201
        }
        answer.xml(status, """<?xml version="1.0" encoding="utf-8"?><D:prop xmlns:D="DAV:"><D:lockdiscovery><D:activelock>""" +
            "<D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>infinity</D:depth>" +
            "<D:timeout>Second-3600</D:timeout><D:locktoken><D:href>${escape(token)}</D:href></D:locktoken>" +
            "</D:activelock></D:lockdiscovery></D:prop>", mapOf("Lock-Token" to "<$token>"))
    }

    // ---- Folders ----

    private fun list(parts: List<String>, children: Boolean, answer: Answer) {
        val here = if (parts.isEmpty() && roots.size > 1) null else file(parts)
        if (here != null && !here.exists()) throw Fail(404)
        val xml = multistatus {
            entry(parts, here)
            if (!children) return@multistatus
            if (here == null) for ((name, root) in roots) entry(parts + name, root)
            else if (here.isDirectory) {
                for (child in here.listFiles().orEmpty()) {
                    if (!child.name.startsWith(UPLOAD)) entry(parts + child.name, child)
                    else if (System.currentTimeMillis() - child.lastModified() > 86_400_000) child.delete() // left by a crash
                }
                for (child in extras(parts).listFiles().orEmpty()) if (child.isFile) entry(parts + child.name, child)
            }
        }
        answer.xml(207, xml)
    }

    private fun multistatus(content: StringBuilder.() -> Unit) =
        StringBuilder("""<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">""").apply(content).append("</D:multistatus>").toString()

    private fun StringBuilder.entry(parts: List<String>, file: File?) {
        val folder = file == null || file.isDirectory
        append("<D:response><D:href>").append(href(parts)).append(if (folder) "/" else "").append("</D:href><D:propstat><D:prop>")
        append("<D:displayname>").append(escape(parts.lastOrNull() ?: baseParts.lastOrNull().orEmpty())).append("</D:displayname>")
        val modified = file?.lastModified() ?: 0
        append("<D:getlastmodified>").append(httpDate(modified)).append("</D:getlastmodified>")
        append("<D:creationdate>").append(Instant.ofEpochMilli(modified / 1000 * 1000)).append("</D:creationdate>")
        if (folder) {
            append("<D:resourcetype><D:collection/></D:resourcetype>")
            val disk = file ?: roots.values.first()
            val free = disk.usableSpace
            append("<D:quota-available-bytes>").append(free).append("</D:quota-available-bytes>")
            append("<D:quota-used-bytes>").append((disk.totalSpace - free).coerceAtLeast(0)).append("</D:quota-used-bytes>")
        } else {
            append("<D:resourcetype/><D:getcontentlength>").append(file!!.length()).append("</D:getcontentlength>")
            append("<D:getetag>").append(escape(tag(file))).append("</D:getetag>")
            append("<D:getcontenttype>application/octet-stream</D:getcontenttype>")
        }
        append("<D:supportedlock><D:lockentry><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockentry></D:supportedlock>")
        append("</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")
    }

    // ---- Paths ----

    /** The path inside the disk. Anything outside [base] doesn't exist. */
    private fun parts(raw: String): List<String> {
        val all = raw.substringBefore('?').split('/').filter { it.isNotEmpty() }
            .map { URLDecoder.decode(it.replace("+", "%2B"), "UTF-8") }
        if (all.size < baseParts.size || all.take(baseParts.size).map(::composed) != baseParts.map(::composed)) throw Fail(404)
        return all.drop(baseParts.size).onEach {
            if (it == ".." || it == "." || '/' in it || '\u0000' in it) throw Fail(400)
        }
    }

    private fun file(parts: List<String>): File {
        if (parts.isNotEmpty() && isMacFile(parts.last())) return File(extras(parts.dropLast(1)), parts.last())
        var rest = parts
        val root = if (roots.size > 1) {
            rest = parts.drop(1)
            roots.entries.firstOrNull { composed(it.key) == composed(parts.firstOrNull() ?: throw Fail(403)) }?.value ?: throw Fail(404)
        } else roots.values.first()
        return rest.fold(root) { folder, name -> child(folder, name) }
    }

    /** Like [file], but not the disk itself. */
    private fun writable(parts: List<String>): File {
        val depth = if (roots.size > 1) 2 else 1
        if (parts.size < depth && parts.lastOrNull()?.let(::isMacFile) != true) throw Fail(403)
        return file(parts)
    }

    /** Macs and phones can spell é differently (one character or two): find the one that's there. */
    private fun child(folder: File, name: String): File {
        val asked = File(folder, name)
        if (name.all { it.code < 128 } || asked.exists()) return asked
        val composed = File(folder, composed(name))
        if (composed.exists()) return composed
        return File(folder, Normalizer.normalize(name, Normalizer.Form.NFD)).takeIf { it.exists() } ?: composed
    }

    /** Finder's own notes about a folder. They're kept apart, so they don't litter the phone. */
    private fun isMacFile(name: String) = name.startsWith("._") || name == ".DS_Store"

    private fun extras(parts: List<String>) = parts.fold(File(macFiles, "disk")) { f, name -> File(f, composed(name)) }

    /** The folder something goes in has to be there already, except for Finder's notes. */
    private fun needFolder(file: File) {
        val folder = file.parentFile
        if (folder?.isDirectory == true) return
        if (isInside(file, macFiles)) folder?.mkdirs() else throw Fail(409)
    }

    private fun report(file: File) { if (!isInside(file, macFiles)) changed(file) }

    private fun isInside(file: File, folder: File) = "${file.absolutePath}/".startsWith("${folder.absolutePath}/")

    private fun href(parts: List<String>) = (baseParts + parts).joinToString("") { "/" + URLEncoder.encode(it, "UTF-8").replace("+", "%20") }

    // ---- HTTP ----

    private fun read(input: InputStream, out: OutputStream): Request? {
        var first = line(input) ?: return null
        if (first.isEmpty()) first = line(input) ?: return null
        val start = first.split(' ')
        if (start.size != 3) throw IOException("Not HTTP")
        val headers = HashMap<String, String>()
        while (true) {
            val line = line(input) ?: throw EOFException()
            if (line.isEmpty()) break
            if (headers.size > 100) throw IOException("Too many headers")
            headers[line.substringBefore(':').trim().lowercase(Locale.ROOT)] = line.substringAfter(':', "").trim()
        }
        val chunked = headers["transfer-encoding"]?.contains("chunked", ignoreCase = true) == true
        val length = headers["content-length"]?.let { it.toLongOrNull()?.takeIf { n -> n >= 0 } ?: throw IOException("Bad length") } ?: 0
        val ask: (() -> Unit)? = if (headers["expect"].equals("100-continue", ignoreCase = true)) {
            { out.write("HTTP/1.1 100 Continue\r\n\r\n".toByteArray()); out.flush() }
        } else null
        val path = if (start[1].startsWith("http")) URI(start[1]).rawPath else start[1]
        return Request(start[0], path, headers, Body(input, if (chunked) -1 else length, ask))
    }

    /** What comes with a request: [length] bytes, or pieces that each say how long they are (-1). */
    private class Body(private val input: InputStream, length: Long, private var ask: (() -> Unit)?) : InputStream() {
        private val chunked = length < 0
        private var left = if (chunked) 0 else length
        private var done = length == 0L
        val isSmall get() = done || (!chunked && ask == null && left < 1_000_000)

        override fun read(): Int = ByteArray(1).let { if (read(it, 0, 1) < 0) -1 else it[0].toInt() and 255 }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (done) return -1
            ask?.let { ask = null; it() }
            if (chunked && left == 0L) {
                left = line(input)?.substringBefore(';')?.trim()?.toLongOrNull(16)?.takeIf { it >= 0 } ?: throw EOFException()
                if (left == 0L) {
                    while (!(line(input) ?: throw EOFException()).isEmpty()) { /* trailers */ }
                    done = true
                    return -1
                }
            }
            val n = input.read(b, off, minOf(left, len.toLong()).toInt())
            if (n < 0) throw EOFException()
            left -= n
            if (left == 0L) { if (chunked) line(input) else done = true }
            return n
        }

        fun skipRest() { val b = ByteArray(16_384); while (read(b, 0, b.size) >= 0) { /* on to the next request */ } }

        fun readSmall(): ByteArray {
            val out = ByteArrayOutputStream()
            val b = ByteArray(4096)
            while (true) {
                val n = read(b, 0, b.size)
                if (n < 0) return out.toByteArray()
                out.write(b, 0, n)
                if (out.size() > 1_000_000) throw Fail(413)
            }
        }
    }

    private class Answer(val out: OutputStream, private val headOnly: Boolean) {
        var started = false

        fun head(status: Int, headers: Map<String, String>, length: Long) {
            started = true
            val text = StringBuilder("HTTP/1.1 $status ${REASONS[status] ?: "Status"}\r\n")
            for ((k, v) in headers) text.append("$k: $v\r\n")
            if (status != 204 && status != 304) text.append("Content-Length: $length\r\n")
            out.write(text.append("Date: ${httpDate(System.currentTimeMillis())}\r\n\r\n").toString().toByteArray())
        }

        fun send(status: Int, headers: Map<String, String> = emptyMap(), close: Boolean = false) =
            head(status, if (close) headers + ("Connection" to "close") else headers, 0)

        fun xml(status: Int, text: String, headers: Map<String, String> = emptyMap()) {
            val bytes = text.toByteArray()
            head(status, headers + ("Content-Type" to "text/xml; charset=\"utf-8\""), bytes.size.toLong())
            if (!headOnly) out.write(bytes)
        }
    }

    private companion object {
        const val PIECE = 256 * 1024
        const val UPLOAD = ".dropdroid-upload-"
        val REASONS = mapOf(200 to "OK", 201 to "Created", 204 to "No Content", 206 to "Partial Content", 207 to "Multi-Status",
            304 to "Not Modified", 400 to "Bad Request", 403 to "Forbidden", 404 to "Not Found", 405 to "Method Not Allowed",
            409 to "Conflict", 412 to "Precondition Failed", 413 to "Too Large", 415 to "Unsupported Media Type",
            416 to "Range Not Satisfiable", 500 to "Internal Server Error", 501 to "Not Implemented", 507 to "Insufficient Storage")
        val HTTP_DATE: DateTimeFormatter = DateTimeFormatter.ofPattern("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).withZone(ZoneOffset.UTC)

        fun httpDate(ms: Long): String = HTTP_DATE.format(Instant.ofEpochMilli(ms))
        fun tag(file: File) = "\"${file.length().toString(36)}-${file.lastModified().toString(36)}\""
        fun composed(s: String): String = Normalizer.normalize(s, Normalizer.Form.NFC)
        fun escape(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
            .filter { it >= ' ' }

        fun line(input: InputStream): String? {
            val out = ByteArrayOutputStream()
            while (true) {
                val c = input.read()
                if (c < 0) { if (out.size() == 0) return null; throw EOFException() }
                if (c == '\n'.code) return out.toString("UTF-8").trimEnd('\r')
                out.write(c)
                if (out.size() > 32_768) throw IOException("Line too long")
            }
        }
    }
}
