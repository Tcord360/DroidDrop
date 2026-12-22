package com.photosync.android.link

import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File

/** Requests as the Mac makes them. The mac tests mount this server in macOS itself. */
class DavServerTest {
    @get:Rule val temp = TemporaryFolder()
    private lateinit var disk: File
    private lateinit var macFiles: File
    private val changed = mutableListOf<String>()

    @Before fun setUp() { disk = temp.newFolder("disk"); macFiles = File(temp.root, "mac") }

    private fun ask(request: String, roots: Map<String, File> = mapOf("Phone" to disk)): String {
        val out = ByteArrayOutputStream()
        runCatching { DavServer(roots, macFiles, "/secret/My Phone") { changed += it.name }.serve(request.toByteArray().inputStream(), out) }
        return out.toString("UTF-8")
    }

    private fun status(answer: String) = answer.substringAfter(' ').take(3).toInt()

    private fun send(method: String, path: String, vararg headers: String, body: String = "") =
        ask("$method /secret/My%20Phone$path HTTP/1.1\r\n" + headers.joinToString("") { "$it\r\n" } +
            (if (body.isNotEmpty()) "Content-Length: ${body.length}\r\n" else "") + "\r\n$body")

    @Test fun `only answers for the address the Mac made up`() {
        File(disk, "a.txt").writeText("hello")
        assertEquals(200, status(send("GET", "/a.txt")))
        assertEquals(404, status(ask("GET /a.txt HTTP/1.1\r\n\r\n")))
        assertEquals(404, status(ask("GET /wrong/My%20Phone/a.txt HTTP/1.1\r\n\r\n")))
    }

    @Test fun `never leaves the folder`() {
        File(temp.root, "private.txt").writeText("secret")
        for (path in listOf("/../private.txt", "/%2e%2e/private.txt", "/..%2Fprivate.txt", "/a/../../private.txt"))
            assertEquals(path, 400, status(send("GET", path)))
        assertEquals(400, status(send("MOVE", "/x", "Destination: http://127.0.0.1/secret/My%20Phone/%2e%2e/y")))
        assertEquals(403, status(send("DELETE", "/")))
        assertTrue(disk.isDirectory)
    }

    @Test fun `takes files in pieces, and several requests on one connection`() {
        val answer = ask("PUT /secret/My%20Phone/b.txt HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n" +
            "GET /secret/My%20Phone/b.txt HTTP/1.1\r\nRange: bytes=6-\r\n\r\n")
        assertEquals(201, status(answer))
        assertTrue(answer, "206 Partial Content" in answer && "bytes 6-10/11" in answer && answer.endsWith("\r\n\r\nworld"))
        assertEquals("hello world", File(disk, "b.txt").readText())
        assertEquals(listOf("b.txt"), changed)
    }

    @Test fun `an interrupted copy leaves the old file alone`() {
        File(disk, "c.txt").writeText("old")
        ask("PUT /secret/My%20Phone/c.txt HTTP/1.1\r\nContent-Length: 100\r\n\r\nnew but cut o")
        assertEquals("old", File(disk, "c.txt").readText())
        assertEquals(listOf("c.txt"), disk.list()!!.toList())
    }

    @Test fun `refuses what doesn't fit`() {
        assertEquals(507, status(send("PUT", "/huge", "X-Expected-Entity-Length: 9000000000000000", body = "x")))
        assertFalse(File(disk, "huge").exists())
    }

    @Test fun `finder's own files don't end up on the phone`() {
        assertEquals(201, status(send("PUT", "/.DS_Store", body = "x")))
        assertEquals(201, status(send("LOCK", "/sub/._a.txt")))
        assertEquals(204, status(send("PUT", "/sub/._a.txt", body = "x")))
        assertEquals(200, status(send("GET", "/sub/._a.txt")))
        assertTrue(".DS_Store" in send("PROPFIND", "/", "Depth: 1"))
        assertEquals(0, disk.list()!!.size)
        assertEquals(0, changed.size)
        assertEquals(204, status(send("DELETE", "/.DS_Store")))
        assertFalse(".DS_Store" in send("PROPFIND", "/", "Depth: 1"))
    }

    @Test fun `finds accents however they are spelled`() {
        File(disk, "Caf\u00e9.txt").writeText("x")
        assertEquals(200, status(send("GET", "/Cafe%CC%81.txt")))
        assertEquals(204, status(send("PUT", "/Cafe%CC%81.txt", body = "y")))
        assertEquals(1, disk.list()!!.size)
    }

    @Test fun `moves without losing anything`() {
        File(disk, "a").writeText("a"); File(disk, "b").writeText("b"); File(disk, "folder").mkdir()
        fun move(from: String, to: String, vararg more: String) =
            status(send("MOVE", from, "Destination: http://127.0.0.1:1/secret/My%20Phone$to", *more))
        assertEquals(412, move("/a", "/b", "Overwrite: F"))
        assertEquals("b", File(disk, "b").readText())
        assertEquals(403, move("/folder", "/folder/inside"))
        assertEquals(403, move("/a", "/a"))
        assertEquals(204, move("/a", "/b"))
        assertEquals("a", File(disk, "b").readText())
        assertEquals(201, move("/b", "/folder/c"))
        assertEquals("a", File(disk, "folder/c").readText())
    }

    @Test fun `an SD card shows up as a second folder`() {
        val card = temp.newFolder("card")
        val roots = mapOf("Internal storage" to disk, "SD card" to card)
        val list = ask("PROPFIND /secret/My%20Phone/ HTTP/1.1\r\nDepth: 1\r\n\r\n", roots)
        assertTrue(list, "/secret/My%20Phone/Internal%20storage/" in list && "/secret/My%20Phone/SD%20card/" in list)
        assertEquals(201, status(ask("PUT /secret/My%20Phone/SD%20card/x HTTP/1.1\r\nContent-Length: 1\r\n\r\nx", roots)))
        assertTrue(File(card, "x").isFile)
        assertEquals(403, status(ask("DELETE /secret/My%20Phone/SD%20card HTTP/1.1\r\n\r\n", roots)))
    }
}
