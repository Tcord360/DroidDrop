package com.photosync.android

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket

/**
 * Finds the Mac on the phone's own hotspot. Bonjour often doesn't work there, so this
 * knocks on port 8765 of each address in the hotspot's small network (a /24).
 * It never scans Wi-Fi networks the phone has joined (school, office, home).
 */
object LocalScan {
    /** "192.168.43." for each hotspot / tethering network this phone is running. */
    fun hotspotPrefixes(context: Context): List<String> {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        // Networks the phone *uses* (Wi-Fi, mobile data, VPN) lead somewhere else, so they have a default route. The hotspot
        // it *provides* isn't listed, or, as on Android 17, is listed as Wi-Fi without one.
        @Suppress("DEPRECATION")
        val used = cm.allNetworks.mapNotNull { n ->
            val link = cm.getLinkProperties(n) ?: return@mapNotNull null
            val caps = cm.getNetworkCapabilities(n)
            val leadsOut = link.routes.any { it.isDefaultRoute } || caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true ||
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            link.interfaceName.takeIf { leadsOut }
        }.toSet()
        val result = mutableListOf<String>()
        val interfaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList() }.getOrNull() ?: return result
        for (nif in interfaces) {
            if (!runCatching { nif.isUp && !nif.isLoopback }.getOrDefault(false) || nif.name in used) continue
            if (nif.name.startsWith("rmnet") || nif.name.startsWith("tun") || nif.name.startsWith("dummy")) continue
            for (a in nif.interfaceAddresses) {
                val ip = a.address as? Inet4Address ?: continue
                if (!ip.isSiteLocalAddress || a.networkPrefixLength < 24) continue
                val b = ip.address
                result += "${b[0].toInt() and 255}.${b[1].toInt() and 255}.${b[2].toInt() and 255}."
            }
        }
        return result.distinct()
    }

    fun onUnmeteredNetwork(context: Context): Boolean {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    fun onWifi(context: Context): Boolean {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        return cm.getNetworkCapabilities(cm.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
    }

    /**
     * Whether [host] can't be the Mac now: an address of a network at home, say, while this phone is only on mobile
     * data. Trying takes long then, and some providers even answer.
     */
    fun isElsewhere(context: Context, host: String): Boolean {
        val b = runCatching { host.split(".").map(String::toInt) }.getOrNull()?.takeIf { it.size == 4 } ?: return false
        val private = b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && b[1] in 16..31
        if (!private || hotspotPrefixes(context).any { host.startsWith(it) }) return false
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return true
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }

    /** Android tells no app when a hotspot starts, except with these. Nothing tells when a Mac joins it. */
    val hotspotChanges = android.content.IntentFilter().apply {
        addAction("android.net.conn.TETHER_STATE_CHANGED")
        addAction("android.net.wifi.WIFI_AP_STATE_CHANGED")
    }

    /** DroidDrop Macs answering in these /24 networks. */
    suspend fun scan(prefixes: List<String>, port: Int = 8765, timeoutMs: Int = 350): List<FoundMac> =
        openHosts(prefixes, port, timeoutMs).mapNotNull { host ->
            withContext(Dispatchers.IO) { runCatching { FoundMac(MacClient(host, port).ping(), host, port) }.getOrNull() }
        }

    /** Addresses in these /24 networks where something listens on [port]. */
    suspend fun openHosts(prefixes: List<String>, port: Int, timeoutMs: Int = 350): List<String> =
        withContext(Dispatchers.IO) {
            coroutineScope {
                prefixes.flatMap { p -> (1..254).map { "$p$it" } }
                    .chunked(64)
                    .flatMap { batch ->
                        batch.map { host ->
                            async {
                                val open = runCatching {
                                    Socket().use { it.connect(InetSocketAddress(host, port), timeoutMs) }
                                }.isSuccess
                                host.takeIf { open }
                            }
                        }.awaitAll()
                    }
                    .filterNotNull()
            }
        }
}
