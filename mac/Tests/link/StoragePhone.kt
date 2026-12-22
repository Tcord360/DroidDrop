// A stand-in phone that shares a folder, made of the Android app's own connection and WebDAV code.
//
//     storagephone link <port> <phone id> <folder>    pairs with DropDroid on this Mac and shares the folder
//     storagephone serve <port> <folder> [<folder>]   only the WebDAV part, for other test programs
//
// With "link", standard input takes "away" (hang up), "back" (connect again), "deny" and "allow".

import com.photosync.android.clip.ClipLink
import com.photosync.android.link.DavServer
import com.photosync.android.link.StorageTunnel
import org.json.JSONObject
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.util.Collections
import kotlin.concurrent.thread
import kotlin.system.exitProcess

fun main(args: Array<String>) {
    val port = args[1].toInt()
    val macFiles = File(System.getProperty("java.io.tmpdir"), "storagephone-${ProcessHandle.current().pid()}")
    if (args[0] == "serve") {
        val roots = args.drop(2).map(::File).associateBy { it.name }
        val server = ServerSocket(port, 50, InetAddress.getLoopbackAddress())
        println("serving")
        while (true) {
            val s = server.accept().apply { tcpNoDelay = true }
            thread { s.use { runCatching { DavServer(roots, macFiles, "").serve(it.getInputStream(), it.getOutputStream()) } } }
        }
    }
    val (id, folder) = args.drop(2)
    val key = ClipLink.pair("127.0.0.1", port, id, "Test Phone") { _, _ -> true }.key
    println("paired")
    var allowed = true
    var link: ClipLink? = null
    fun status() = link?.send(JSONObject().put("t", "storage").put("on", true).put("allowed", allowed).put("camera", "DCIM"))
    fun connect() {
        val tunnels = Collections.synchronizedSet(HashSet<StorageTunnel>())
        val open = ClipLink.connect("127.0.0.1", port, id, "Test Phone", key)
        link = open
        status()
        println("connected")
        thread {
            try {
                while (true) {
                    val m = open.receive()
                    if (m.type == "ping") open.send(JSONObject().put("t", "pong"))
                    if (m.type == "storage-ask") println("asked")
                    if (m.type != "storage-open") continue
                    thread {
                        runCatching {
                            StorageTunnel(ClipLink.connect("127.0.0.1", port, id, "Test Phone", key, m.header.getString("id"))).use {
                                tunnels += it
                                DavServer(mapOf("Phone" to File(folder)), macFiles, m.header.getString("base")).serve(it.input, it.output)
                                tunnels -= it
                            }
                        }.onFailure { println("tunnel ended: $it") }
                    }
                }
            } catch (e: Exception) { println("disconnected: $e") }
            tunnels.toList().forEach { it.close() }
        }
    }
    connect()
    while (true) when (readlnOrNull()) {
        "away" -> link?.close()
        "back" -> connect()
        "deny" -> { allowed = false; status() }
        "allow" -> { allowed = true; status() }
        null -> exitProcess(0)
    }
}
