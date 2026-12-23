package com.photosync.android.dex

import android.content.ContentProvider
import android.content.ContentValues
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import com.photosync.android.clip.ClipLink
import org.json.JSONObject
import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer

/** The app's end of [DexHelper]: whether it's there, and a line from it to the Mac. */
object DexLine {
    @Volatile private var helper: IBinder? = null
    /** Called when the helper came or went. */
    @Volatile var onChange: () -> Unit = {}
    /** The helper notices by this when the app is gone. */
    private val here = Binder()

    val isReady: Boolean get() = helper?.isBinderAlive == true

    /** The helper says it's there. Only [DexDoor] calls this, after it made sure who that is. */
    @Synchronized
    fun came(from: Bundle, app: String): Bundle {
        val new = from.getBinder("helper")
        val answer = when {
            new == null -> "leave"
            from.getString("from") != app -> "renew" // from before an update
            isReady && helper != new -> "leave"
            else -> "stay"
        }
        if (answer == "stay" && helper != new) {
            new!!.linkToDeath({ gone(new) }, 0)
            helper = new
            onChange()
        }
        return Bundle().apply { putString("answer", answer); putBinder("app", here) }
    }

    @Synchronized
    private fun gone(which: IBinder) {
        if (helper != which) return
        helper = null
        onChange()
    }

    private fun <T> ask(code: Int, fill: (Parcel) -> Unit, read: (Parcel) -> T): T {
        val to = helper ?: throw IOException("The helper isn't running")
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            fill(data)
            to.transact(code, data, reply, 0)
            reply.readException()
            return read(reply)
        } finally { data.recycle(); reply.recycle() }
    }

    fun quit() { runCatching { ask(DexHelper.QUIT, {}, {}) } }

    /** Starts DeX and carries its messages to the Mac and back, until either hangs up. [connect] opens the line to the Mac. */
    fun carry(size: String, connect: () -> ClipLink) {
        val (from, to) = ask(DexHelper.OPEN, { it.writeString(size) }) { it.readFileDescriptor() to it.readFileDescriptor() }
        ParcelFileDescriptor.AutoCloseInputStream(from).use { input ->
            ParcelFileDescriptor.AutoCloseOutputStream(to).use { output ->
                connect().use { mac ->
                    mac.setTimeout(45_000) // the Mac says something every 10 seconds, or it's gone
                    Thread({
                        try {
                            while (true) {
                                val m = mac.receive()
                                if (m.type == "here") { mac.send(m.header); continue }
                                val json = m.header.toString().toByteArray()
                                output.write(ByteBuffer.allocate(8 + json.size + m.payload.size).putInt(4 + json.size + m.payload.size).putInt(json.size)
                                    .put(json).put(m.payload).array())
                            }
                        } catch (_: Exception) {} finally {
                            runCatching { output.close() } // DeX ends, and with it the loop below
                            mac.close()
                        }
                    }, "dex-mac").start()
                    val dex = DataInputStream(input.buffered(65536))
                    while (true) {
                        val length = try { dex.readInt() } catch (_: java.io.EOFException) { return }
                        if (length !in 4..ClipLink.MAX_FRAME) throw IOException("Bad message")
                        val frame = ByteArray(length).also { dex.readFully(it) }
                        val n = ByteBuffer.wrap(frame).int
                        if (n !in 0..length - 4) throw IOException("Bad message")
                        mac.send(JSONObject(String(frame, 4, n)), frame.copyOfRange(4 + n, length))
                    }
                }
            }
        }
    }
}

/** Where [DexHelper] reports. Every app can knock here, so it only opens for the user "shell". */
class DexDoor : ContentProvider() {
    override fun onCreate() = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        if (Binder.getCallingUid() != SHELL) throw SecurityException("Not for apps")
        if (method != "helper" || extras == null) throw IllegalArgumentException(method)
        return DexLine.came(extras, context!!.applicationInfo.sourceDir)
    }

    override fun query(uri: Uri, projection: Array<String>?, selection: String?, selectionArgs: Array<String>?, sortOrder: String?) = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<String>?) = 0

    private companion object { const val SHELL = 2000 }
}
