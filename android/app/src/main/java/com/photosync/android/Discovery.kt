package com.photosync.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import com.photosync.android.cable.Cable
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import java.net.Inet4Address

data class FoundMac(val serviceName: String, val host: String, val port: Int)

/** Finds DroidDrop Macs on the local network via Bonjour / mDNS. */
class Discovery(private val context: Context) {
    companion object {
        const val SERVICE_TYPE = "_photosync._tcp."
    }

    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager

    /** Browses for [durationMs] and returns every DroidDrop Mac that could be resolved. */
    suspend fun discover(durationMs: Long = 6_000): List<FoundMac> {
        // Nothing beats the cable.
        val wired = Cable.mac()
        if (wired != null && (Cable.state.value?.ours == true || !Prefs(context).isPaired)) return listOf(wired)
        // Macs on this phone's hotspot, where Bonjour often doesn't reach. That's quick, and without Wi-Fi there's no other place.
        val hotspot = LocalScan.scan(LocalScan.hotspotPrefixes(context))
        if (hotspot.isNotEmpty() && !LocalScan.onWifi(context)) return hotspot
        val bonjour = browse(SERVICE_TYPE, durationMs)
        return bonjour + hotspot.filter { h -> bonjour.none { it.host == h.host } }
    }

    /** Browses for one kind of Bonjour service and resolves what it finds. */
    suspend fun browse(serviceType: String, durationMs: Long): List<FoundMac> {
        val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val lock = wifi.createMulticastLock("droiddrop-discovery").apply { setReferenceCounted(false); acquire() }
        val found = mutableListOf<NsdServiceInfo>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) {
                synchronized(found) { if (found.none { it.serviceName == info.serviceName }) found.add(info) }
            }
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        try {
            try {
                nsd.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, listener)
                delay(durationMs)
            } finally {
                runCatching { nsd.stopServiceDiscovery(listener) }
            }
            val snapshot = synchronized(found) { found.toList() }
            // Older Android versions can only resolve one service at a time, so go one by one.
            return snapshot.mapNotNull { resolve(it) }
        } finally {
            lock.release()
        }
    }

    @Suppress("DEPRECATION")
    private suspend fun resolve(info: NsdServiceInfo): FoundMac? {
        val done = CompletableDeferred<NsdServiceInfo?>()
        nsd.resolveService(info, object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) { done.complete(null) }
            override fun onServiceResolved(serviceInfo: NsdServiceInfo) { done.complete(serviceInfo) }
        })
        val r = withTimeoutOrNull(5_000) { done.await() } ?: return null
        val addr = r.host ?: return null
        val host = if (addr is Inet4Address) addr.hostAddress else addr.hostAddress?.substringBefore('%')
        return host?.let { FoundMac(r.serviceName, it, r.port) }
    }
}
