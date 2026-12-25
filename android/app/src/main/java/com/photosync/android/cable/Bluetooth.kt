package com.photosync.android.cable

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.util.Log
import androidx.annotation.RequiresApi
import com.photosync.android.clip.ClipLink
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.MacInfo
import org.json.JSONObject
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Straight to the Mac without any network, for when Wi-Fi, a hotspot and the cable are all gone. It's slow (some
 * 40 KB a second), so only Phone and Mac's own connection and the clipboard use it, never photos or screens.
 *
 * The Mac (Bluetooth.swift) says that it's there and on which channel, and the phone opens that. It's a CableMux, like the
 * cable. Nothing is paired in Android's settings: what goes over it is encrypted with DroidDrop's own key, as always.
 */
object Bluetooth {
    /** The Mac's address for ClipLink: Phone and Mac, and Clipboard Sync. */
    const val LINK = ClipLink.BLUETOOTH + "link"
    const val CLIP = ClipLink.BLUETOOTH + "clip"
    val PERMISSIONS = if (Build.VERSION.SDK_INT >= 31) arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT) else emptyArray()
    /** About what Bluetooth carries between a phone and a Mac, in bytes per second. */
    const val SPEED = 40_000L
    /** Files up to this size together just go. More takes long enough to ask first. */
    const val SMALL_FILE = 1_000_000L
    private const val TAG = "Bluetooth"

    interface Carrier : AutoCloseable { val input: InputStream; val output: OutputStream }

    /** What finds Macs nearby. The tests put something else here, because emulators have no Mac nearby. */
    interface Radio {
        fun isOn(context: Context): Boolean
        /** Ways to connect to each Mac nearby with DroidDrop, the closest first. Blocks for some seconds. */
        fun find(context: Context): List<() -> Carrier>
    }
    @Volatile var radio: Radio = if (Build.VERSION.SDK_INT >= 31) LowEnergy else NoRadio

    /** Before Android 12, looking for a device takes the permission to know where the phone is. */
    val isSupported: Boolean get() = radio !== NoRadio
    fun isAllowed(context: Context) = PERMISSIONS.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    /** Whether it's worth looking for the Mac this way: the person wants it, and the Mac said it takes part. */
    fun isReady(context: Context): Boolean {
        val prefs = LinkPrefs(context)
        return prefs.bluetooth && radio.isOn(context) && MacInfo.parse(prefs.macInfo)?.bluetooth.let { it != null && it != "off" && it != "missing" }
    }

    @Volatile private var mux: CableMux? = null
    private val doors = CableDoors { mux }
    init { ClipLink.bluetoothPort = { name -> if (mux != null) doors.port(name) else null } }

    /** Finds the Mac if there's no connection yet, and runs [open] over it. Null when that didn't work. Not for the main thread. */
    @Synchronized
    fun <T : Any> connect(context: Context, open: () -> T): T? {
        if (!isReady(context)) return null
        mux?.let { there ->
            runCatching(open).onSuccess { return it }
            // Someone else still uses it, so it is the right Mac: it just doesn't have this part.
            if (there.isUsed) return null
            there.end()
        }
        return try {
            radio.find(context).firstNotNullOfOrNull { way ->
                val carrier = runCatching(way).onFailure { Log.i(TAG, "Couldn't connect: $it") }.getOrNull() ?: return@firstNotNullOfOrNull null
                val m = begin(carrier) ?: return@firstNotNullOfOrNull null
                // Another Mac nearby doesn't have the key.
                runCatching(open).onFailure { Log.i(TAG, "Not this one: $it"); m.end() }.getOrNull()
            }
        } catch (_: InterruptedException) { Thread.currentThread().interrupt(); null }
    }

    private fun begin(carrier: Carrier): CableMux? {
        val answered = CountDownLatch(1)
        lateinit var m: CableMux
        // Everyone nearby can hear this, so it doesn't say who this is.
        m = CableMux(carrier.input, carrier.output, greeting = { JSONObject() }, slow = true, onMac = { if (it != null) answered.countDown() })
        // Ending is what makes it hang up, also while it still waits for the Mac to say something.
        m.onEnd = { runCatching { carrier.close() } }
        mux = m
        Thread({
            m.run()
            if (mux === m) mux = null
            Log.i(TAG, "Hung up")
        }, "bluetooth").apply { isDaemon = true; start() }
        val up = try { answered.await(8, TimeUnit.SECONDS) } catch (e: InterruptedException) { m.end(); throw e }
        if (!up) m.end() else Log.i(TAG, "Connected")
        return m.takeIf { up }
    }

    private object NoRadio : Radio {
        override fun isOn(context: Context) = false
        override fun find(context: Context) = emptyList<() -> Carrier>()
    }

    /** What the Mac announces: this, with the number of its channel in the last four digits. */
    const val SERVICE = "d201dd09-7a5e-4b0c-9d1f-6c1b5a3e0000"
    private const val CHANNEL_MASK = "ffffffff-ffff-ffff-ffff-ffffffff0000"

    fun channel(announced: UUID): Int? {
        val base = UUID.fromString(SERVICE)
        val same = announced.mostSignificantBits == base.mostSignificantBits && (announced.leastSignificantBits xor base.leastSignificantBits) ushr 16 == 0L
        return (announced.leastSignificantBits and 0xffff).toInt().takeIf { same && it > 0 }
    }

    @RequiresApi(31)
    @SuppressLint("MissingPermission") // isOn checks
    private object LowEnergy : Radio {
        private var lastScan = 0L
        private val watch = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "bluetooth-watch").apply { isDaemon = true } }

        private fun adapter(context: Context) = context.getSystemService(BluetoothManager::class.java)?.adapter
        override fun isOn(context: Context) = isAllowed(context) && adapter(context)?.isEnabled == true

        override fun find(context: Context): List<() -> Carrier> {
            val scanner = adapter(context)?.bluetoothLeScanner ?: return emptyList()
            // Android ignores an app that starts looking more than five times in 30 seconds.
            Thread.sleep((lastScan + 7_000 - System.currentTimeMillis()).coerceIn(0, 7_000))
            lastScan = System.currentTimeMillis()
            val found = ConcurrentHashMap<String, Pair<ScanResult, Int>>()
            val first = CountDownLatch(1)
            val callback = object : ScanCallback() {
                override fun onScanResult(type: Int, result: ScanResult) {
                    val channel = result.scanRecord?.serviceUuids?.firstNotNullOfOrNull { channel(it.uuid) } ?: return
                    found[result.device.address] = result to channel
                    first.countDown()
                }
                override fun onScanFailed(code: Int) { Log.w(TAG, "Can't look around: $code"); first.countDown() }
            }
            val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid.fromString(SERVICE), ParcelUuid.fromString(CHANNEL_MASK)).build()
            try {
                scanner.startScan(listOf(filter), ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), callback)
                if (first.await(6, TimeUnit.SECONDS)) Thread.sleep(500) // there may be more Macs
            } catch (e: RuntimeException) {
                Log.w(TAG, "Can't look around: $e") // Bluetooth was just turned off, or isn't allowed any more
            } finally { runCatching { scanner.stopScan(callback) } }
            Log.i(TAG, "Macs nearby: ${found.size}")
            return found.values.sortedByDescending { it.first.rssi }.map { (result, channel) -> { open(result.device, channel) } }
        }

        private fun open(device: BluetoothDevice, channel: Int): Carrier {
            val socket = device.createInsecureL2capChannel(channel)
            val giveUp = watch.schedule({ runCatching { socket.close() } }, 12, TimeUnit.SECONDS)
            try { socket.connect() } catch (e: Exception) { runCatching { socket.close() }; throw e } finally { giveUp.cancel(false) }
            return object : Carrier {
                override val input: InputStream = socket.inputStream
                override val output: OutputStream = socket.outputStream
                override fun close() = socket.close()
            }
        }
    }
}
