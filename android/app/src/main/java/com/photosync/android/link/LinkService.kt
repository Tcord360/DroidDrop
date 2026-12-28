package com.photosync.android.link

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
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.photosync.android.Discovery
import com.photosync.android.LocalScan
import com.photosync.android.MacClient
import com.photosync.android.MainActivity
import com.photosync.android.Prefs
import com.photosync.android.R
import com.photosync.android.cable.Bluetooth
import com.photosync.android.cable.Cable
import com.photosync.android.calendar.CalendarLink
import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.ClipMessage
import com.photosync.android.clip.ClipSyncService
import com.photosync.android.clip.RefusedException
import com.photosync.android.control.MacControl
import com.photosync.android.control.MacScreen
import com.photosync.android.control.PhoneControlService
import com.photosync.android.control.PhoneScreen
import com.photosync.android.control.awakeWifi
import com.photosync.android.dex.DexLine
import com.photosync.android.dex.TouchServer
import com.photosync.android.media.MediaLink
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Keeps the encrypted connection to DroidDrop on the Mac: notifications, files, battery and ringing.
 * It's Clipboard sync's connection (ClipLink) to another port, with other messages; README.md lists them.
 */
class LinkService : Service() {
    data class State(val connected: Boolean = false, val cable: Boolean = false, val bluetooth: Boolean = false, val problem: String? = null, val event: String? = null)

    companion object {
        private const val CHANNEL = "link"
        private const val RING_CHANNEL = "ring"
        private const val NOTIFICATION = 78
        private const val RING_NOTIFICATION = 79
        private const val STOP_RINGING = "com.photosync.android.STOP_RINGING"
        private const val TAG = "Link"
        /** Seconds between looking for something better than Bluetooth after a change; a network can take a while. */
        private val SEEK_AGAIN = longArrayOf(10, 30)
        const val CANCEL_FILES = "com.photosync.android.CANCEL_FILES"
        const val SEND_LATER = "com.photosync.android.SEND_LATER"

        val state = MutableStateFlow(State())
        /** About the paired Mac, once it answered since the app started. */
        val mac = MutableStateFlow<MacInfo?>(null)
        /** The Mac's apps that sent notifications. Null until it said. */
        val macApps = MutableStateFlow<List<MacApp>?>(null)
        val isConnected: Boolean get() = running?.link != null
        /** Whether the service is there, connected or still looking. */
        val isRunning: Boolean get() = running != null

        @Volatile private var running: LinkService? = null

        fun startIfOn(context: Context) {
            val prefs = LinkPrefs(context)
            if (!prefs.isPaired || !prefs.enabled) return
            // Android can refuse this from the background; the next time the app opens it works.
            runCatching { ContextCompat.startForegroundService(context, Intent(context, LinkService::class.java)) }
                .onFailure { Log.w(TAG, "Couldn't start: $it") }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, LinkService::class.java))
            state.value = State()
            MacDocuments.rootsChanged(context)
        }

        /** Ends the connection for good, for example when the phone is unpaired from the Mac. */
        fun forget(context: Context) {
            stop(context)
            MacEdits.giveUpAll(context)
            MacBatteryNotice(context).clear()
            MacNoteNotice(context).clear()
            macApps.value = null
            LinkPrefs(context).forgetMac()
            MacDocuments.rootsChanged(context)
            mac.value = null
            Outbox.clear(context)
        }

        /** The cable was plugged in or pulled: move to it, or do without. */
        fun cableChanged(context: Context) { running?.cableChanged() ?: startIfOn(context) }

        /** Sends a message if the Mac is connected right now. [payload] is made off the main thread. */
        fun send(header: JSONObject, payload: () -> ByteArray = { ByteArray(0) }) { running?.post(header, payload) }

        /** Like [send], but the message is only made when it's its turn, so what comes in meanwhile can still be part of it. */
        fun sendLate(message: () -> JSONObject) { running?.postLate(message) ?: message() }

        /** Tells the Mac which apps send notifications, after the person changed that here. */
        fun appsChanged() { running?.sendApps() }

        /** Asks the Mac about itself; how much storage is free changes. Older Macs don't answer. */
        fun askAboutMac() = send(JSONObject().put("t", "mac-ask"))

        /** Turns showing the Mac's notifications here on or off. The Mac keeps that, and answers with its details. */
        fun showMacNotes(context: Context, on: Boolean) {
            if (!on) MacNoteNotice(context).clear()
            send(JSONObject().put("t", "mac-notes-set").put("on", on))
        }

        fun askForMacApps() = send(JSONObject().put("t", "mac-apps-ask"))

        /** For one of the Mac's apps, or without [id] for all of them. */
        fun setMacApp(id: String?, on: Boolean) {
            macApps.value = macApps.value?.map { if (id == null || it.id == id) it.copy(on = on) else it }
            send(JSONObject().put("t", "mac-apps-set").put("on", on).apply { if (id != null) put("id", id) })
        }

        /** Locks the Mac's screen. It answers with its details once that's done. */
        fun lockMac() = send(JSONObject().put("t", "mac-lock"))

        /** Opens DeX on the Mac, which shows there what it still needs. */
        fun startDex() = send(JSONObject().put("t", "dex-start"))
        fun startMirror() {
            PhoneScreen.askedHere()
            send(JSONObject().put("t", "mirror-start"))
        }

        /** The person wants to see the Mac's files, but nobody at the Mac allowed it yet. */
        fun askForFiles() = send(JSONObject().put("t", "files-ask"))

        /** The person changed whether the Mac may open the storage, or came back from Android's settings. */
        fun storageChanged() { running?.sendStorage() }

        /** The person changed whether Bluetooth may be used, or allowed it. */
        fun bluetoothChanged(context: Context) {
            if (!LinkPrefs(context).bluetooth) ClipSyncService.leaveBluetooth()
            running?.bluetoothChanged()
        }

        /** The person changed whether the Mac may merge the calendars. */
        fun calendarsChanged() { running?.calendars?.tell() }

        /** Files that go on this connection or the next one, also when they don't go by themselves. */
        private val asked = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        /** Being sent, but not any more. */
        private val cancelled = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

        /** Were on their way when the connection was lost, and don't go again by themselves. */
        private val unsent = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

        /** Something new is in the outbox, or the person wants to send [ids] now. */
        fun sendFiles(context: Context, ids: Collection<String> = emptyList()) {
            asked += ids
            unsent -= ids.toSet()
            val service = running
            if (service != null) service.wakeFileSender(isNew = true) else startIfOn(context)
        }

        /** The person chose whether [ids] go by themselves when the Mac is back. */
        fun sendLater(context: Context, ids: Collection<String>, on: Boolean) {
            LinkPrefs(context).sendLater = on
            Outbox.setAuto(context, ids, on)
            hold(ids)
            sendFiles(context)
        }

        /** [ids] only go when they go by themselves. */
        fun hold(ids: Collection<String>) { asked -= ids.toSet(); unsent -= ids.toSet() }

        /** These don't go to the Mac after all. */
        fun cancelFiles(context: Context, ids: Collection<String>) {
            hold(ids)
            val service = running
            for (id in ids) {
                if (service != null && id in service.awaiting) cancelled += id
                Outbox.remove(context, id)
                Sending.drop(id)
            }
            service?.filesChanged()
        }

        /** Stops what's being sent. Files that wait for the person stay. */
        fun cancelSending(context: Context) = cancelFiles(context, Outbox.items(context).filter { mayGo(it) || it.id in unsent }.map { it.id })

        /** Whether [item] may go over the connection there is now. */
        private fun mayGo(item: Outbox.Item) = (item.auto || item.id in asked) && (item.slow || running?.near != true)
    }

    private lateinit var prefs: LinkPrefs
    private lateinit var ringer: Ringer
    private val main = Handler(Looper.getMainLooper())
    private val sender = Executors.newSingleThreadExecutor()
    private val timer = Executors.newSingleThreadScheduledExecutor()
    private val files = Executors.newSingleThreadExecutor()
    private val wake = LinkedBlockingQueue<Unit>(1)
    private val receiver = FileReceiver { name -> Downloads.target(applicationContext, name) }
    /** Files the Mac has all of but hasn't confirmed yet on this connection. */
    private val awaiting = java.util.Collections.synchronizedSet(HashSet<String>())
    private val tunnels = java.util.Collections.synchronizedSet(HashSet<StorageTunnel>())
    private val tunnelThreads = Executors.newCachedThreadPool()
    private lateinit var awake: PhoneStorage.Awake
    private lateinit var calendars: CalendarLink
    @Volatile private var link: ClipLink? = null
    /** Whether [link] goes over the cable. */
    @Volatile private var wired = false
    /** [link] goes on by itself when the cable comes in or out. */
    @Volatile private var steady = false
    /** [link] goes over Bluetooth, until there's something better. */
    @Volatile private var near = false
    /** A connection over the cable that takes over from the one over Wi-Fi, or either one from Bluetooth. */
    @Volatile private var successor: Way? = null
    private class Way(val link: ClipLink, val wired: Boolean = false, val steady: Boolean = false, val near: Boolean = false)
    /** Looks for something better than Bluetooth. */
    private val seeker = Executors.newSingleThreadScheduledExecutor()
    private var seeking: ScheduledFuture<*>? = null
    @Volatile private var lastHeard = 0L
    @Volatile private var stopped = false
    @Volatile private var lastStatus = ""
    private lateinit var notice: SendNotice
    private var worker: Thread? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        prefs = LinkPrefs(this)
        notice = SendNotice(this)
        ringer = Ringer(this) { on -> ringingChanged(on) }
        awake = PhoneStorage.Awake(this)
        calendars = CalendarLink(this, awake::busy) { header, payload -> post(header) { payload } }
        running = this
        DexLine.onChange = { sendDex() }
        Cable.start(this)
        MacDocuments.rootsChanged(this)
        getSystemService(NotificationManager::class.java).run {
            createNotificationChannel(NotificationChannel(CHANNEL, "Connection to your Mac", NotificationManager.IMPORTANCE_MIN))
            createNotificationChannel(NotificationChannel(RING_CHANNEL, "Ringing", NotificationManager.IMPORTANCE_HIGH)
                .apply { setSound(null, null) })
        }
        ContextCompat.registerReceiver(this, screenOn, IntentFilter(Intent.ACTION_SCREEN_ON), ContextCompat.RECEIVER_NOT_EXPORTED)
        ContextCompat.registerReceiver(this, screenOn, LocalScan.hotspotChanges, ContextCompat.RECEIVER_NOT_EXPORTED)
        ContextCompat.registerReceiver(this, battery, IntentFilter(Intent.ACTION_BATTERY_CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED)
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(network)
        timer.scheduleWithFixedDelay({ ping(); runCatching { sendStatus() } }, 25, 25, TimeUnit.SECONDS)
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
        if (intent?.action == STOP_RINGING) ringer.stop()
        // Not on the thread that sends files: that one is busy with the file to stop.
        if (intent?.action == CANCEL_FILES) timer.execute { runCatching { cancelSending(this) } }
        if (intent?.action == SEND_LATER) timer.execute { runCatching { sendLater(this, unsent.toList(), true) } }
        if (worker == null) worker = Thread({ run() }, "link").apply { isDaemon = true; start() } else kick()
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        if (running === this) { running = null; DexLine.onChange = {} }
        ringer.stop()
        unregisterReceiver(screenOn)
        unregisterReceiver(battery)
        runCatching { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network) }
        timer.shutdownNow()
        seeker.shutdownNow()
        files.shutdownNow()
        sender.shutdown()
        worker?.interrupt()
        tunnelThreads.shutdown()
        awake.end()
        calendars.close()
        val open = link
        val dex = dexTunnel
        val touches = touchTunnel
        filesChanged()
        Thread { open?.close(); successor?.link?.close(); dex?.close(); touches?.close(); closeTunnels() }.start() // closing touches the network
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
            Cable.networkChanged()
            if (near) seek(1, *SEEK_AGAIN)
            // Generous, because a big file on its way can hold up the answer.
            timer.schedule({ if (lastHeard < asked) link?.close() }, if (near) 20 else 10, TimeUnit.SECONDS)
        }
    }

    private fun cableChanged() {
        wake.offer(Unit)
        if (steady && link != null) update { it.copy(cable = Cable.isUp) }
        else if (near) seek(0, *SEEK_AGAIN)
        else if (Cable.isUp) runCatching { timer.execute(::moveToCable) }
    }

    /**
     * Opens a second connection over the cable and goes on there. The Mac hangs up the first one; what has
     * a connection of its own, like a screen that's being shown, doesn't notice.
     */
    private fun moveToCable() {
        val old = link ?: return
        if (stopped || wired || steady || near || !Cable.isUp) return
        val key = prefs.key ?: return
        // A file starts over on another connection: let it finish first.
        if (awaiting.isNotEmpty() || receiver.isBusy) { timer.schedule(::moveToCable, 3, TimeUnit.SECONDS); return }
        val next = runCatching { ClipLink.connect(Cable.LINK, 0, prefs.phoneId, prefs.phoneName, key) }.getOrNull()
            ?: return timer.schedule(::moveToCable, 3, TimeUnit.SECONDS).run {}
        val late = synchronized(tunnels) { (link !== old || stopped).also { if (!it) successor = Way(next, wired = true) } }
        if (late) return next.close()
        // Usually the Mac already did.
        timer.schedule({ old.close() }, 2, TimeUnit.SECONDS)
    }

    /** While it goes over Bluetooth: looks for something better after so many seconds, and again after each of [then]. */
    private fun seek(seconds: Long, vararg then: Long) {
        runCatching {
            synchronized(seeker) {
                seeking?.cancel(false)
                seeking = seeker.schedule({ if (!leaveBluetooth()) seek(then.firstOrNull() ?: 120, *then.drop(1).toLongArray()) }, seconds, TimeUnit.SECONDS)
            }
        }
    }

    /** Goes on over Wi-Fi, a hotspot or the cable, if one of them leads to the Mac. A file starts over there, which is still faster. */
    private fun leaveBluetooth(): Boolean {
        val old = link ?: return true
        if (stopped || !near) return true
        val better = Reach().run { known() ?: around() } ?: return false
        val late = synchronized(tunnels) { (link !== old || stopped).also { if (!it) successor = better } }
        if (late) { better.link.close(); return true }
        Log.i(TAG, "Leaves Bluetooth")
        runCatching { timer.schedule({ old.close() }, 2, TimeUnit.SECONDS) }
        ClipSyncService.leaveBluetooth()
        return true
    }

    private fun ping() = post(JSONObject().put("t", "ping"))

    private fun post(header: JSONObject, payload: () -> ByteArray = { ByteArray(0) }) {
        val open = link ?: return
        runCatching { sender.execute { runCatching { open.send(header, payload()) }.onFailure { open.close() } } }
    }

    private fun postLate(message: () -> JSONObject) {
        // Made even without a connection: whoever collects has to know that this one is gone.
        runCatching {
            sender.execute {
                val m = message()
                val open = link ?: return@execute
                runCatching { open.send(m) }.onFailure { open.close() }
            }
        }.onFailure { message() }
    }

    private fun run() {
        val waits = longArrayOf(1, 3, 8, 20, 60, 180) // seconds
        var attempt = 0
        while (!stopped) {
            val moved = successor
            successor = null
            val way = moved ?: connect(search = attempt != 1)
            if (way != null) {
                val open = way.link
                wired = way.wired; steady = way.steady; near = way.near
                attempt = 0
                awaiting.clear()
                link = open
                lastHeard = System.currentTimeMillis()
                update { it.copy(connected = true, cable = wired || steady && Cable.isUp, bluetooth = near, problem = null) }
                if (near) seek(2, *SEEK_AGAIN)
                lastStatus = ""
                lastStorage = ""
                sendStatus()
                sendStorage()
                calendars.tell()
                sendDex()
                sendBluetooth()
                askAboutMac()
                if (moved == null) MediaLink.connected(this)
                Alarms.tellAll(this)
                wakeFileSender()
                MacEdits.send(this)
                try {
                    while (!stopped) { val m = open.receive(); lastHeard = System.currentTimeMillis(); handle(m) }
                } catch (e: Exception) {
                    Log.i(TAG, "Disconnected: $e")
                } finally {
                    synchronized(tunnels) { link = successor?.link }
                    open.close()
                    receiver.reset()
                    if (link == null) lost()
                }
                if (link != null && !stopped) continue // it moved to the cable, or away from Bluetooth
            }
            if (stopped) break
            filesChanged()
            try {
                // The Mac joins this phone's hotspot some time after it starts, and nothing says when.
                val most = if (LocalScan.hotspotPrefixes(this).isNotEmpty()) 15L else if (Bluetooth.isReady(this)) 90L else 180L
                if (wake.poll(waits[attempt.coerceAtMost(waits.size - 1)].coerceAtMost(most), TimeUnit.SECONDS) != null) attempt = 0 else attempt++
            } catch (_: InterruptedException) { break }
        }
    }

    private fun lost() {
        closeTunnels()
        MacFiles.lost()
        PhoneControlService.lost()
        MacControl.lost()
        MediaLink.lost()
        unsent += asked
        asked.clear()
        cancelled.clear()
        Sending.clear()
        near = false
        main.post { ringer.stop() } // nobody could stop it from the Mac any more
        if (!stopped) update { it.copy(connected = false, cable = false, bluetooth = false) }
    }

    /** Tries the ways that worked before, then Bluetooth, then looks around the network. */
    private fun connect(search: Boolean): Way? {
        val reach = Reach()
        reach.known()?.let { return it }
        // Before looking around, which takes longer. When that would have worked too, it moves there soon after.
        if (!stopped) Bluetooth.connect(this) { reach.link(Bluetooth.LINK) }?.let { return Way(it, near = true) }
        if (search) reach.around()?.let { return it }
        if (!stopped) update {
            it.copy(connected = false, problem = if (reach.refused) "Your Mac doesn't know this phone any more. Disconnect and connect again." else null)
        }
        return null
    }

    /** One try to get to the Mac over the cable or a network. */
    private inner class Reach {
        private val key = prefs.key
        private val photos = Prefs(this@LinkService)
        /** The Mac doesn't know this phone. */
        var refused = false
            private set

        fun link(host: String, port: Int = 0) = ClipLink.connect(host, port, prefs.phoneId, prefs.phoneName, key ?: throw IOException("Not paired"))

        private fun attempt(host: String, port: Int = 0): ClipLink? = try { link(host, port) } catch (e: RefusedException) {
            refused = refused || e.code == "unknown-phone"; null
        } catch (e: Exception) { null }

        /** Tries the cable, then the address that worked last, and asks the Mac for its current port. */
        fun known(): Way? {
            if (key == null) return null
            attempt(Cable.STEADY)?.let { return Way(it, steady = true) }
            if (Cable.isUp) runCatching { link(Cable.LINK) }.onSuccess { return Way(it, wired = true) }
            val host = photos.host?.takeIf { it != Cable.HOST && !LocalScan.isElsewhere(this@LinkService, it) } ?: return null
            attempt(host, prefs.port)?.let { return Way(it) }
            val port = linkPort(host, photos.port)
            if (port != null && port != prefs.port) attempt(host, port)?.let { prefs.savePort(port); return Way(it) }
            return null
        }

        /** Looks around the network. */
        fun around(): Way? {
            val hotspots = LocalScan.hotspotPrefixes(this@LinkService)
            val canReach = LocalScan.onWifi(this@LinkService) || hotspots.isNotEmpty()
            Log.i(TAG, "Not at the last address. Looking around: $canReach, hotspot: $hotspots")
            if (!canReach || stopped || refused || key == null) return null
            val macs = runCatching { runBlocking { Discovery(this@LinkService).discover() } }.getOrDefault(emptyList())
                .sortedByDescending { it.serviceName == photos.serviceName }
            for (mac in macs) {
                val port = linkPort(mac.host, mac.port) ?: continue
                attempt(mac.host, port)?.let {
                    // It has the paired key, so this really is our Mac: photos can use the address too.
                    prefs.savePort(port); photos.host = mac.host; photos.port = mac.port
                    // Now that it's found, a connection that stays when the cable comes in or out.
                    attempt(Cable.STEADY)?.let { better -> it.close(); return Way(better, steady = true) }
                    return Way(it)
                }
            }
            return null
        }
    }

    private fun linkPort(host: String, port: Int): Int? = runCatching { MacClient(host, port).pingInfo().linkPort }.getOrNull()

    private fun handle(m: ClipMessage) {
        when (m.type) {
            "note-dismiss" -> PhoneNotifications.dismiss(m.header.optString("key"))
            "note-reply" -> PhoneNotifications.reply(m.header.optString("key"), m.header.optString("text"))
            "note-open" -> main.post { PhoneNotifications.open(applicationContext, m.header.optString("key"), m.header.optString("pkg")) }
            "alarm-dismiss", "alarm-snooze" -> main.post {
                Alarms.act(applicationContext, m.header.optString("id"), m.type == "alarm-snooze", m.header.optInt("minutes").coerceIn(0, 60))
            }
            "apps-ask" -> sendApps()
            "icon-ask" -> {
                val pkg = m.header.optString("pkg")
                post(JSONObject().put("t", "app-icon").put("pkg", pkg)) { AppIcon.png(applicationContext, pkg) }
            }
            "apps-set" -> {
                val on = m.header.optBoolean("on")
                val pkg = m.header.optString("pkg")
                NoteApps.change(this) { if (pkg.isEmpty()) NoteChoice.all(on) else it.with(pkg, on) }
                sendApps()
            }
            "mac" -> {
                val before = MacInfo.parse(prefs.macInfo)?.files
                val info = MacInfo(m.header)
                prefs.macInfo = m.header.toString()
                mac.value = info
                if (info.files != before) {
                    MacDocuments.rootsChanged(this)
                    if (info.files == "on") MacEdits.send(this)
                }
            }
            "mac-note" -> MacNoteNotice(this).heard(m)
            "mac-note-gone" -> MacNoteNotice(this).gone(m.header.optString("key"))
            "mac-apps" -> macApps.value = m.header.optJSONArray("apps")?.let { list ->
                (0 until list.length()).mapNotNull { list.optJSONObject(it) }.map { MacApp(it.optString("id"), it.optString("name"), it.optBoolean("on")) }
            }.orEmpty()
            "media", "media-ask", "media-do" -> MediaLink.handle(applicationContext, m)
            "mac-battery" -> MacBatteryNotice(this).heard(m.header.optInt("battery", -1), m.header.optBoolean("charging"))
            "ping" -> post(JSONObject().put("t", "pong"))
            "storage-open" -> openStorage(m.header.optString("id"), m.header.optString("base"))
            "storage-ask" -> askForStorage()
            "cal-ask", "cal-list", "cal-read", "cal-add", "cal-change", "cal-remove", "cal-new" -> calendars.handle(m.header)
            "dex-open" -> openDex(m.header.optString("id"), m.header.optString("size"))
            "dex-quit" -> DexLine.quit()
            "touches-open" -> openTouches(m.header.optString("id"))
            "ring" -> main.post { if (m.header.optBoolean("on")) ringer.start() else ringer.stop() }
            "touch-start", "touch-stop", "touch" -> PhoneControlService.handle(applicationContext, m)
            "control" -> MacControl.heard(m)
            "screen-ask" -> main.post { PhoneScreen.ask(applicationContext, m.header.optString("id"), m.header.optString("note"), m.header.optString("pkg")) }
            "screen-stop" -> main.post { PhoneScreen.stop(applicationContext) }
            "mac-screen" -> main.post { MacScreen.heard(m) }
            "file-begin", "file-data", "file-end" -> {
                val answer = receiver.handle(m) ?: return
                post(answer)
                if (answer.optString("t") == "file-ok") update { it.copy(event = "Got a file from your Mac") }
            }
            "file-got" -> pace?.heard(m)
            "file-ok", "file-error" -> {
                val id = m.header.optString("id")
                awaiting.remove(id)
                asked.remove(id)
                Outbox.remove(this, id)
                if (cancelled.remove(id)) return
                val error = m.header.optString("error")
                if (m.type == "file-error") notice.problem = error
                Sending.done(id)
                if (Sending.progress.value == null) notice.sent()
                update { it.copy(event = if (m.type == "file-ok") "Your file is in ${prefs.inbox} on your Mac" else "A file didn't arrive. $error") }
            }
        }
    }

    // ---- Bluetooth ----

    private fun bluetoothChanged() {
        sendBluetooth()
        if (near && !prefs.bluetooth) link?.close() else wake.offer(Unit)
    }

    /** The Mac takes part from when it's turned on here. Only the choice itself is told, so the Mac can still turn it off. */
    private fun sendBluetooth() {
        if (link == null || !prefs.bluetoothUntold) return
        prefs.bluetoothUntold = false
        post(JSONObject().put("t", "bluetooth").put("on", prefs.bluetooth))
    }

    /** Made when it's its turn, so several changes in a row all end with the latest. */
    private fun sendApps() { if (link != null) postLate { NoteApps.message(this) } }

    // ---- Files to the Mac ----

    /** For the file that's going over Bluetooth. */
    @Volatile private var pace: Pace? = null

    private fun wakeFileSender(isNew: Boolean = false) {
        if (link == null) { filesChanged(); return kick() }
        // Counted right away, so files that are added while others are being sent are part of the total.
        val going = Outbox.items(this).filter { mayGo(it) && it.id !in awaiting }
        if (going.isEmpty()) return filesChanged()
        Sending.add(going)
        val check = isNew && awaiting.isEmpty()
        runCatching {
            files.execute {
                if (check) checkMac()
                sendFiles(going)
            }
        }
    }

    /** The notification, when nothing is being sent: what goes once the Mac is back. */
    private fun filesChanged() {
        if (Sending.progress.value != null) return
        val items = if (link == null && !stopped) Outbox.items(this) else emptyList()
        notice.waiting(items.filter { it.auto }, unsent = items.filter { !it.auto && it.id in unsent })
    }

    /**
     * A Mac can go to sleep without saying so. Asked before the file goes, because the answer would
     * come after all of it on a slow connection; without one the file waits for the next connection.
     */
    private fun checkMac() {
        val open = link ?: return
        val start = System.currentTimeMillis()
        runCatching {
            timer.schedule({ if (link === open && lastHeard < start) open.close() }, if (near) 20 else 6, TimeUnit.SECONDS)
            open.send(JSONObject().put("t", "ping"))
        }
    }

    private fun sendFiles(items: List<Outbox.Item>) {
        val open = link ?: return
        for (item in items) {
            if (stopped || link !== open) return
            if (item.id in awaiting) continue
            if (!mayGo(item) || !item.file.exists()) { Sending.drop(item.id); continue } // changed meanwhile
            awaiting += item.id
            try {
                update { it.copy(event = null) }
                item.file.inputStream().use { input ->
                    open.sendFile(item.id, item.name, item.size, input, onProgress = { sent ->
                        Sending.moved(item.id, sent)
                        notice.sending()
                    }, stop = { item.id in cancelled }, pace = if (near) Pace(item.id) { link === open && !stopped }.also { pace = it } else null)
                }
            } catch (e: Exception) {
                // Still in the outbox; it goes again on the next connection.
                Log.i(TAG, "File interrupted: $e")
                open.close()
                return
            }
        }
    }

    // ---- Storage ----

    @Volatile private var lastStorage = ""

    /** Tells the Mac whether it can open the storage, when that changed. */
    private fun sendStorage() {
        if (link == null) return
        val allowed = PhoneStorage.isAllowed(this)
        if (allowed) PhoneStorage.answered(this)
        val camera = if (allowed) PhoneStorage.cameraPath(this) else ""
        val now = "${prefs.shareStorage} $allowed $camera"
        if (now == lastStorage) return
        lastStorage = now
        post(JSONObject().put("t", "storage").put("on", prefs.shareStorage).put("allowed", allowed).put("camera", camera))
        if (!prefs.shareStorage || !allowed) runCatching { tunnelThreads.execute { closeTunnels() } }
    }

    /** Android doesn't say when the person turns it on, and they may never open the app: look every second for a while. */
    private fun askForStorage() {
        if (PhoneStorage.isAllowed(this)) return sendStorage()
        PhoneStorage.ask(this, prefs.macName)
        watching?.cancel(false)
        val until = System.currentTimeMillis() + 180_000
        watching = timer.scheduleWithFixedDelay({
            if (PhoneStorage.isAllowed(this)) sendStorage()
            if (PhoneStorage.isAllowed(this) || System.currentTimeMillis() > until) watching?.cancel(false)
        }, 1, 1, TimeUnit.SECONDS)
    }
    @Volatile private var watching: java.util.concurrent.ScheduledFuture<*>? = null

    /** The Mac has something to ask about files: give it a connection of its own, so nothing else has to wait. */
    private fun openStorage(id: String, base: String) {
        if (!prefs.shareStorage || !PhoneStorage.isAllowed(this)) return sendStorage()
        if (base.length < 16 || tunnels.size >= 32) return
        awake.busy()
        val main = link
        runCatching {
            tunnelThreads.execute {
                try {
                    StorageTunnel(LinkTunnels.open(this, id) ?: return@execute, awake::busy).use {
                        tunnels += it
                        try { if (link === main && !stopped) PhoneStorage.serve(this, it, base) } finally { tunnels -= it }
                    }
                } catch (e: Exception) { Log.i(TAG, "Storage connection ended: $e") }
            }
        }
    }

    private fun closeTunnels() = synchronized(tunnels) { tunnels.toList() }.forEach { it.close() }

    // ---- DeX on the Mac ----

    @Volatile private var dexTunnel: ClipLink? = null

    /** Whether DeX can start without a cable. With [id]: the Mac asked for it just now, but it didn't work. */
    private fun sendDex(id: String? = null) = post(JSONObject().put("t", "dex-state").put("ready", DexLine.isReady).putOpt("id", id))

    /** DeX gets a connection of its own, like the storage. */
    private fun openDex(id: String, size: String) {
        runCatching {
            tunnelThreads.execute {
                dexTunnel?.close()
                val wifi = awakeWifi(this)
                try {
                    DexLine.carry(size) { LinkTunnels.open(this, id)?.also { dexTunnel = it } ?: throw IOException("No Mac") }
                } catch (e: Exception) {
                    Log.i(TAG, "DeX ended: $e")
                    if (!stopped) sendDex(id)
                } finally { wifi?.release() }
            }
        }
    }

    // ---- Where the fingers are, while the Mac mirrors this screen ----

    @Volatile private var touchTunnel: ClipLink? = null

    private fun openTouches(id: String) {
        runCatching {
            tunnelThreads.execute {
                touchTunnel?.close()
                try {
                    DexLine.carry(TouchServer.ASK) { LinkTunnels.open(this, id)?.also { touchTunnel = it } ?: throw IOException("No Mac") }
                } catch (e: Exception) { Log.i(TAG, "Touches ended: $e") }
            }
        }
    }

    // ---- Battery ----

    @Volatile private var percent = -1
    @Volatile private var charging = false

    private val battery = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            if (level < 0 || scale <= 0) return
            percent = level * 100 / scale
            charging = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
            sendStatus()
        }
    }

    /** Only when something changed since the last time. */
    private fun sendStatus() {
        if (percent < 0 || link == null) return
        val mobile = MobileSignal.read(this)
        val now = "$percent $charging $mobile"
        if (now == lastStatus) return
        lastStatus = now
        post(JSONObject().put("t", "status").put("battery", percent).put("charging", charging)
            .putOpt("signal", mobile?.level).putOpt("network", mobile?.kind))
    }

    // ---- Ringing ----

    private fun ringingChanged(on: Boolean) {
        post(JSONObject().put("t", "ringing").put("on", on))
        val nm = getSystemService(NotificationManager::class.java)
        if (!on) return nm.cancel(RING_NOTIFICATION)
        val stop = PendingIntent.getService(this, 1, Intent(this, LinkService::class.java).setAction(STOP_RINGING),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        nm.notify(RING_NOTIFICATION, NotificationCompat.Builder(this, RING_CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle("Here I am!")
            .setContentText("${prefs.macName} is looking for this phone. Tap to stop.")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setContentIntent(stop).setDeleteIntent(stop)
            .addAction(0, "Stop", stop)
            .build())
    }

    // ---- Notification ----

    private fun update(change: (State) -> State) {
        var before: State
        do { before = state.value } while (!state.compareAndSet(before, change(before)))
        if (before.connected != state.value.connected || before.bluetooth != state.value.bluetooth) main.post {
            if (!stopped) getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification())
        }
    }

    private fun notification(): Notification = NotificationCompat.Builder(this, CHANNEL)
        .setSmallIcon(R.drawable.ic_link)
        .setContentTitle("Phone and Mac")
        .setContentText(if (state.value.connected) "Connected to ${prefs.macName}${if (state.value.cable) " with a cable" else if (state.value.bluetooth) " by Bluetooth" else ""}" else "Looking for ${prefs.macName}")
        .setOngoing(true).setShowWhen(false).setSilent(true)
        .setPriority(NotificationCompat.PRIORITY_MIN)
        .setContentIntent(PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        .build()
}

/** Picks the connection up again after a restart or an app update. */
class LinkBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            SnoozeAlarm.restore(context)
            LinkService.startIfOn(context)
        }
    }
}
