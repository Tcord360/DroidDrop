package com.photosync.android

import android.content.Context
import java.io.File

/** All app settings plus the local "already synced" cache. */
class Prefs(context: Context) {
    private val sp = context.getSharedPreferences("photosync", Context.MODE_PRIVATE)
    private val syncedFile = File(context.filesDir, "synced_keys.txt")

    // ---- Paired Mac ----
    var macName: String?
        get() = sp.getString("macName", null)
        set(v) = sp.edit().putString("macName", v).apply()
    var serviceName: String?
        get() = sp.getString("serviceName", null)
        set(v) = sp.edit().putString("serviceName", v).apply()
    var host: String?
        get() = sp.getString("host", null)
        set(v) = sp.edit().putString("host", v).apply()
    var port: Int
        get() = sp.getInt("port", 8765)
        set(v) = sp.edit().putInt("port", v).apply()
    var token: String?
        get() = sp.getString("token", null)
        set(v) = sp.edit().putString("token", v).apply()

    val isPaired: Boolean get() = token != null && host != null

    // ---- Options ----
    var includeVideos: Boolean
        get() = sp.getBoolean("includeVideos", true)
        set(v) = sp.edit().putBoolean("includeVideos", v).apply()
    var cameraOnly: Boolean
        get() = sp.getBoolean("cameraOnly", false)
        set(v) = sp.edit().putBoolean("cameraOnly", v).apply()
    var wifiOnly: Boolean
        get() = sp.getBoolean("wifiOnly", true)
        set(v) = sp.edit().putBoolean("wifiOnly", v).apply()
    var autoSync: Boolean
        get() = sp.getBoolean("autoSync", true)
        set(v) = sp.edit().putBoolean("autoSync", v).apply()
    /** Only media added on/after this time (epoch ms) is synced. 0 = whole library. */
    var cutoffMs: Long
        get() = sp.getLong("cutoffMs", 0L)
        set(v) = sp.edit().putLong("cutoffMs", v).apply()

    // ---- Status ----
    var lastResult: String?
        get() = sp.getString("lastResult", null)
        set(v) = sp.edit().putString("lastResult", v).apply()

    fun forgetMac() {
        sp.edit().remove("macName").remove("serviceName").remove("host").remove("token").apply()
        clearSyncedCache()
    }

    // ---- Synced cache (keys the Mac has confirmed) ----
    @Synchronized
    fun loadSynced(): MutableSet<String> =
        if (syncedFile.exists()) syncedFile.readLines().filter { it.isNotBlank() }.toHashSet() else HashSet()

    @Synchronized
    fun addSynced(keys: Collection<String>) {
        if (keys.isEmpty()) return
        syncedFile.appendText(keys.joinToString("\n", postfix = "\n"))
    }

    @Synchronized
    fun clearSyncedCache() {
        syncedFile.delete()
    }
}
