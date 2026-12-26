package com.photosync.android.clip

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.photosync.android.Discovery
import com.photosync.android.FoundMac
import com.photosync.android.LocalScan
import com.photosync.android.MainActivity
import com.photosync.android.R
import com.photosync.android.cable.Bluetooth
import com.photosync.android.cable.Cable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** Keeps a connection to the paired Mac and passes clips both ways. */
class ClipSyncService : Service() {
    data class State(val connected: Boolean = false, val problem: String? = null, val event: String? = null)

    companion object {
        const val SERVICE_TYPE = "_macclip._tcp."
        /** Clips older than this aren't delivered any more. */
        private const val CATCH_UP_MS = 10 * 60_000L
        /** Takes some 25 seconds over Bluetooth. Larger pictures wait for something faster. */
        const val MOST_BY_BLUETOOTH = 1_000_000
        private const val CHANNEL = "clipsync"
        private const val NOTIFICATION = 77
        private const val TAG = "ClipSync"

        val state = MutableStateFlow(State())

        @Volatile private var running: ClipSyncService? = null
        /** The last thing copied here, until the Mac confirms it. */
        @Volatile private var outgoing: Clip? = null

        fun startIfOn(context: Context) {
            val prefs = ClipPrefs(context)
            if (!prefs.isPaired || !prefs.enabled) return
            // Android can refuse this from the background; the next time the app opens it works.
            runCatching { ContextCompat.startForegroundService(context, Intent(context, ClipSyncService::class.java)) }
                .onFailure { Log.w(TAG, "Couldn't start: $it") }
        }

        fun stop(context: Context) {
            outgoing = null
            context.stopService(Intent(context, ClipSyncService::class.java))
            state.value = State()
        }

        /** Sends a clip to the Mac now, or as soon as it's reachable again. */
        fun send(context: Context, clip: Clip) {
            outgoing = clip
            val service = running
            if (service != null) service.sendOutgoing() else startIfOn(context)
        }

        /** The cable was plugged in or pulled: use it, or do without. */
        fun cableChanged(context: Context) { running?.cableChanged() ?: startIfOn(context) }

        /** Phone and Mac found something better: it's there for this too. */
        fun leaveBluetooth() { running?.run { if (near) link?.close() } }

        /** Every Mac with Clipboard Sync on this network, or the one at the other end of the cable. */
        suspend fun findMacs(context: Context): List<FoundMac> {
            val wired = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { Cable.state.value?.takeIf { Cable.answers("clip") } }
            if (wired != null) return listOf(FoundMac(wired.macName, Cable.CLIP, ClipLink.DEFAULT_PORT))
            val bonjour = Discovery(context).browse(SERVICE_TYPE, 5_000)
            val hotspot = LocalScan.openHosts(LocalScan.hotspotPrefixes(context), ClipLink.DEFAULT_PORT)
                .filter { h -> bonjour.none { it.host == h } }
                .map { FoundMac("Mac on your hotspot", it, ClipLink.DEFAULT_PORT) }
            return bonjour + hotspot
        }
    }

    private lateinit var prefs: ClipPrefs
    private val main = Handler(Looper.getMainLooper())
    private val sender = Executors.newSingleThreadExecutor()
    private val timer = Executors.newSingleThreadScheduledExecutor()
    private val wake = LinkedBlockingQueue<Unit>(1)
    @Volatile private var link: ClipLink? = null
    /** Whether [link] goes over the cable. */
    @Volatile private var wired = false
    /** [link] goes over Bluetooth, until there's something better. */
    @Volatile private var near = false
    @Volatile private var lastHeard = 0L
    @Volatile private var stopped = false
    private var worker: Thread? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        prefs = ClipPrefs(this)
        running = this
        Cable.start(this)
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, "Clipboard sync", NotificationManager.IMPORTANCE_MIN))
        ContextCompat.registerReceiver(this, screenOn, IntentFilter(Intent.ACTION_SCREEN_ON), ContextCompat.RECEIVER_NOT_EXPORTED)
        ContextCompat.registerReceiver(this, screenOn, LocalScan.hotspotChanges, ContextCompat.RECEIVER_NOT_EXPORTED)
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(network)
        timer.scheduleWithFixedDelay({ ping() }, 25, 25, TimeUnit.SECONDS)
        timer.scheduleWithFixedDelay({ seekBetter() }, 120, 120, TimeUnit.SECONDS)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            ServiceCompat.startForeground(this, NOTIFICATION, notification(),
                if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0)
        } catch (e: Exception) {
            Log.w(TAG, "Couldn't stay in the foreground: $e")
            stopSelf()
            return START_NOT_STICKY
        }
        if (!prefs.isPaired || !prefs.enabled) { stopSelf(); return START_NOT_STICKY }
        if (worker == null) worker = Thread({ run() }, "clipsync").apply { isDaemon = true; start() } else kick()
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        if (running === this) running = null
        unregisterReceiver(screenOn)
        runCatching { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network) }
        timer.shutdownNow()
        sender.shutdown()
        worker?.interrupt()
        val open = link
        Thread { open?.close() }.start() // closing touches the network
        super.onDestroy()
    }

    // ---- Connection ----

    private val screenOn = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = kick()
    }
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = kick()
    }

    /** Something changed (screen on, other network): check the connection or try again right away. */
    private fun kick() {
        wake.offer(Unit)
        if (link == null || stopped) return
        runCatching {
            val asked = System.currentTimeMillis()
            timer.execute { ping() }
            if (near) timer.schedule({ seekBetter() }, 3, TimeUnit.SECONDS)
            timer.schedule({ if (lastHeard < asked) link?.close() }, if (near) 20 else 4, TimeUnit.SECONDS)
        }
    }

    /** Hangs up Bluetooth when the Mac answers where it was before: the next connection goes there. */
    private fun seekBetter() {
        if (!near || stopped) return
        val host = prefs.host?.takeIf { !LocalScan.isElsewhere(this, it) } ?: return
        if (runCatching { java.net.Socket().use { it.connect(java.net.InetSocketAddress(host, prefs.port), 2_000) } }.isSuccess) link?.close()
    }

    private fun cableChanged() {
        wake.offer(Unit)
        // What's being sent right now goes again on the next connection.
        if (Cable.isUp && !wired) runCatching { sender.execute { if (Cable.answers("clip")) link?.close() } }
    }

    private fun ping() {
        val open = link ?: return
        sender.execute { runCatching { open.send(JSONObject().put("t", "ping")) }.onFailure { open.close() } }
    }

    private fun run() {
        val waits = longArrayOf(1, 3, 8, 20, 60, 180) // seconds
        var attempt = 0
        while (!stopped) {
            val open = connect(search = attempt != 1)
            if (open != null) {
                attempt = 0
                link = open
                lastHeard = System.currentTimeMillis()
                update { it.copy(connected = true, problem = null) }
                sendOutgoing()
                try {
                    while (!stopped) { val m = open.receive(); lastHeard = System.currentTimeMillis(); handle(m, open) }
                } catch (e: Exception) {
                    Log.i(TAG, "Disconnected: $e")
                } finally {
                    link = null
                    open.close()
                    if (!stopped) update { it.copy(connected = false) }
                }
            }
            if (stopped) break
            try {
                val most = if (LocalScan.hotspotPrefixes(this).isNotEmpty()) 15L else if (Bluetooth.isReady(this)) 90L else 180L // as in LinkService
                if (wake.poll(waits[attempt.coerceAtMost(waits.size - 1)].coerceAtMost(most), TimeUnit.SECONDS) != null) attempt = 0 else attempt++
            } catch (_: InterruptedException) { break }
        }
    }

    /** Tries the address that worked last, then looks around the network. */
    private fun connect(search: Boolean): ClipLink? {
        val key = prefs.key ?: return null
        var refused = false
        fun attempt(host: String, port: Int): ClipLink? = try {
            ClipLink.connect(host, port, prefs.phoneId, prefs.phoneName, key).also { prefs.saveAddress(host, port) }
        } catch (e: RefusedException) {
            refused = refused || e.code == "unknown-phone"; null
        } catch (e: Exception) { null }

        wired = false
        near = false
        if (Cable.isUp) runCatching { ClipLink.connect(Cable.CLIP, 0, prefs.phoneId, prefs.phoneName, key) }.onSuccess { wired = true; return it }
        val known = prefs.host to prefs.port
        known.first?.takeIf { !LocalScan.isElsewhere(this, it) }?.let { host -> attempt(host, known.second)?.let { return it } }
        if (!stopped) Bluetooth.connect(this) { ClipLink.connect(Bluetooth.CLIP, 0, prefs.phoneId, prefs.phoneName, key) }?.let { near = true; return it }
        val canReach = LocalScan.onWifi(this) || LocalScan.hotspotPrefixes(this).isNotEmpty()
        if (search && canReach && !stopped) {
            val macs = runCatching { runBlocking { findMacs(this@ClipSyncService) } }.getOrDefault(emptyList())
                .filter { (it.host to it.port) != known }
                .sortedByDescending { it.serviceName == prefs.serviceName }
            for (mac in macs) attempt(mac.host, mac.port)?.let { return it }
        }
        if (!stopped) update {
            it.copy(connected = false, problem = if (refused) "Your Mac doesn't know this phone any more. Disconnect and set it up again." else null)
        }
        return null
    }

    private fun handle(m: ClipMessage, from: ClipLink) {
        when (m.type) {
            "ack" -> if (outgoing?.id == m.header.optString("id")) outgoing = null
            "clip" -> {
                sender.execute { runCatching { from.send(JSONObject().put("t", "ack").put("id", m.header.optString("id"))) } }
                if (m.header.optLong("age") > CATCH_UP_MS || m.payload.isEmpty()) return
                val clip = Clip(m.header.optString("id"), m.header.optString("kind"), m.header.optString("mime"),
                    m.payload, System.currentTimeMillis())
                if (clip.kind != Clip.TEXT && clip.kind != Clip.IMAGE) return
                main.post {
                    runCatching { ClipboardIO.write(this, clip) }
                        .onSuccess { update { it.copy(event = if (clip.isText) "Got text from your Mac" else "Got a picture from your Mac") } }
                        .onFailure { Log.w(TAG, "Couldn't write the clipboard: $it") }
                }
            }
        }
    }

    private fun sendOutgoing() {
        val clip = outgoing ?: return
        if (System.currentTimeMillis() - clip.copiedAtMs > CATCH_UP_MS) { outgoing = null; return }
        val open = link ?: return kick()
        if (near && clip.data.size > MOST_BY_BLUETOOTH) return update { it.copy(event = "This picture is too large for Bluetooth. It goes when there's something faster.") }
        sender.execute {
            runCatching { open.send(clip) }
                .onSuccess { update { it.copy(event = if (clip.isText) "Text went to your Mac" else "Picture went to your Mac") } }
                .onFailure { open.close() }
        }
    }

    // ---- Notification ----

    @Synchronized
    private fun update(change: (State) -> State) {
        val before = state.value
        state.value = change(before)
        if (before.connected != state.value.connected) main.post {
            if (!stopped) getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification())
        }
    }

    private fun notification(): Notification {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_clip)
            .setContentTitle("Clipboard sync")
            .setContentText(if (state.value.connected) "Connected to ${prefs.macName}" else "Looking for ${prefs.macName}")
            .setOngoing(true).setShowWhen(false).setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setContentIntent(PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java), flags))
            .addAction(0, "Send clipboard", PendingIntent.getActivity(this, 2, ClipSendActivity.sendClipboard(this), flags))
            .build()
    }
}

/** Picks clipboard sync up again after a restart or an app update. */
class ClipBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED)
            ClipSyncService.startIfOn(context)
    }
}
