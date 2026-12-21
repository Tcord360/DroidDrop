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
        // Networks the phone *uses* (Wi-Fi, mobile data, VPN) show up here; the hotspot it
        // *provides* doesn't. Whatever is left with a private address is our hotspot.
        @Suppress("DEPRECATION")
        val used = cm.allNetworks.mapNotNull { cm.getLinkProperties(it)?.interfaceName }.toSet()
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

    /** DropDroid Macs answering in these /24 networks. */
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
