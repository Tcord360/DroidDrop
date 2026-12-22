package com.photosync.android.control

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build

/** Keeps the Wi-Fi from saving power, which costs up to a few tenths of a second each time. Release it when done. */
fun awakeWifi(context: Context): WifiManager.WifiLock? = runCatching {
    @Suppress("DEPRECATION")
    val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF
    context.applicationContext.getSystemService(WifiManager::class.java)!!.createWifiLock(mode, "DroidDrop:control")
        .apply { setReferenceCounted(false); acquire() }
}.getOrNull()
