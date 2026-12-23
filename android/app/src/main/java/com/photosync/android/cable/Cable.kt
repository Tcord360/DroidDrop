package com.photosync.android.cable

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.net.LocalServerSocket
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import android.util.Log
import com.photosync.android.FoundMac
import com.photosync.android.MacClient
import com.photosync.android.Prefs
import com.photosync.android.SyncWorker
import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.ClipSyncService
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONObject
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * The cable between this phone and the Mac, used for everything while it's there. The Mac starts it: over
 * Android's accessory mode, or over adb when this phone allows USB debugging there.
 *
 * Anything that connects to the Mac can use [HOST], [LINK] or [CLIP] as the Mac's address.
 */
object Cable {
    /** The Mac's address for MacClient, for as long as the cable is there. */
    const val HOST = MacClient.CABLE
    /** The same for ClipLink: Phone and Mac, and Clipboard Sync. */
    const val LINK = ClipLink.CABLE + "link"
    const val CLIP = ClipLink.CABLE + "clip"
    private const val SOCKET = "com.photosync.android.cable"
    private const val TAG = "Cable"

    /** [ours] is whether it proved to be the Mac this phone is paired with for photos. */
    data class State(val macName: String, val ours: Boolean)

    /** Null without a cable, or when DroidDrop isn't open on the Mac. */
    val state = MutableStateFlow<State?>(null)
    val isUp: Boolean get() = state.value != null

    @Volatile private var mux: CableMux? = null
    @Volatile private var carrier: AutoCloseable? = null
    private var listening = false
    private val doors = CableDoors { mux }

    /** Uses a cable that's already there, and waits for one. Harmless to call often. */
    fun start(context: Context) {
        val app = context.applicationContext
        synchronized(this) {
            if (!listening) {
                listening = true
                MacClient.cablePort = { hasToken -> if (state.value.let { it != null && (it.ours || !hasToken) }) doors.port("photos") else null }
                ClipLink.cablePort = { name -> if (isUp) doors.port(name) else null }
                Thread({ listen(app) }, "cable-adb").apply { isDaemon = true; start() }
            }
        }
        openAccessory(app)
    }

    /** Like [start], and gives the Mac a moment to answer. Not for the main thread. */
    fun await(context: Context): Boolean {
        start(context)
        val until = System.currentTimeMillis() + 2_500
        while (carrier != null && !isUp && System.currentTimeMillis() < until) Thread.sleep(50)
        return isUp
    }

    /** This phone was just paired over the cable, so the Mac at the other end is its own. */
    fun paired() { mux?.let { m -> state.value = state.value?.copy(ours = true); Thread { m.startOver() }.start() } }

    /** The Mac at the other end, to pair with. */
    fun mac(): FoundMac? = state.value?.let { FoundMac(it.macName, HOST, 8765) }

    /** Whether something on the Mac answers under this name; an unknown one hangs up at once. */
    fun answers(name: String): Boolean = isUp && runCatching {
        java.net.Socket("127.0.0.1", doors.port(name)).use { it.soTimeout = 700; it.getInputStream().read() >= 0 }
    }.getOrElse { it is java.net.SocketTimeoutException }

    // ---- Accessory mode ----

    @Volatile private var asked = false

    fun openAccessory(context: Context, found: UsbAccessory? = null, ask: Boolean = false) {
        val usb = context.getSystemService(UsbManager::class.java) ?: return
        val accessory = found ?: runCatching { usb.accessoryList?.firstOrNull { it.manufacturer == "DroidDrop" } }.getOrNull()
        if (accessory == null) { asked = false; return }
        if (!usb.hasPermission(accessory)) {
            // Once per time it's plugged in: "no" is an answer too.
            if (ask && !asked) usb.also { asked = true }.requestPermission(accessory, PendingIntent.getActivity(context, 9, Intent(context, CableActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            return
        }
        synchronized(this) {
            if (carrier is ParcelFileDescriptor) return
            val open = runCatching { usb.openAccessory(accessory) }.onFailure { Log.w(TAG, "Couldn't open: $it") }.getOrNull() ?: return
            use(context.applicationContext, open, FileInputStream(open.fileDescriptor), FileOutputStream(open.fileDescriptor))
        }
    }

    // ---- adb ----

    /** The Mac's adb connects to this name. Only adb: other apps on this phone could reach it too. */
    private fun listen(context: Context) {
        val door = runCatching { LocalServerSocket(SOCKET) }.onFailure { Log.w(TAG, "No door for adb: $it") }.getOrNull() ?: return
        while (true) {
            val visitor = runCatching { door.accept() }.getOrNull() ?: return
            val uid = runCatching { visitor.peerCredentials.uid }.getOrDefault(-1)
            if (uid != Process.SHELL_UID && uid != 0) { runCatching { visitor.close() }; continue }
            synchronized(this) { use(context, AutoCloseable { runCatching { visitor.shutdownInput(); visitor.shutdownOutput() }; visitor.close() },
                visitor.inputStream, visitor.outputStream) }
        }
    }

    // ---- The connection ----

    private fun use(context: Context, from: AutoCloseable, input: InputStream, output: OutputStream) {
        val before = carrier
        val old = mux
        carrier = from
        val token = { Prefs(context).token }
        val next = CableMux(input, output, greeting = { _ ->
            JSONObject().put("phone", LinkPrefs(context).phoneId).put("name", LinkPrefs(context).phoneName).putOpt("paired", token()?.let(::hash))
        }, onMac = { answer -> if (carrier === from) changed(context, answer, token()) })
        mux = next
        state.value = null // until this one answers
        Thread({
            // The one before is of no use any more.
            old?.end()
            runCatching { before?.close() }
            next.run()
            synchronized(this) { if (carrier === from) { carrier = null; mux = null } }
            runCatching { from.close() }
        }, "cable-read").apply { isDaemon = true; start() }
    }

    private fun changed(context: Context, answer: JSONObject?, token: String?) {
        val now = answer?.let {
            State(it.optString("name", "Mac"), token != null && it.optString("proof") == proof(token, it.optString("session")))
        }
        Log.i(TAG, if (now == null) "No cable" else "Connected to ${now.macName}, ours: ${now.ours}")
        state.value = now
        LinkService.cableChanged(context)
        ClipSyncService.cableChanged(context)
        if (now?.ours == true && Prefs(context).autoSync) SyncWorker.syncNow(context, cable = true)
    }

    fun hash(token: String): String =
        Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest("droiddrop-cable-token $token".toByteArray()))

    fun proof(token: String, session: String): String = Base64.getEncoder().encodeToString(
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(token.toByteArray(), "HmacSHA256")) }.doFinal("droiddrop-cable-mac $session".toByteArray()))
}

/** Android starts this when the Mac asks to use the cable, once the person allowed it. Shows nothing. */
class CableActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION")
        val accessory = intent.getParcelableExtra<UsbAccessory>(UsbManager.EXTRA_ACCESSORY)
        // These keep the app running, and with it the cable.
        LinkService.startIfOn(this)
        ClipSyncService.startIfOn(this)
        Cable.start(this)
        if (accessory != null) Cable.openAccessory(this, accessory)
        finish()
    }
}
