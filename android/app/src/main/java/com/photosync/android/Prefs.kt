package com.photosync.android

import android.content.Context
import org.json.JSONObject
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
    /** How bursts are handled (best shot, all, all with albums, none). */
    var burstMode: BurstMode
        get() = BurstMode.from(sp.getString("burstMode", null)
            ?: if (sp.getBoolean("burstBestOnly", true)) "BEST" else "ALL")
        set(v) = sp.edit().putString("burstMode", v.name).apply()

    /** When Wi-Fi blocks the Mac (school, office), reach it over the phone's own hotspot. */
    var hotspotFallback: Boolean
        get() = sp.getBoolean("hotspotFallback", true)
        set(v) = sp.edit().putBoolean("hotspotFallback", v).apply()

    /** Send each new photo as soon as it's taken (when the Mac can be reached). */
    var instantUpload: Boolean
        get() = sp.getBoolean("instantUpload", false)
        set(v) = sp.edit().putBoolean("instantUpload", v).apply()
    /** Seconds to wait after the last new photo before sending (0 = immediately). */
    var instantDelaySeconds: Int
        get() = sp.getInt("instantDelay", 2)
        set(v) = sp.edit().putInt("instantDelay", v).apply()

    /** Only media added on/after this time (epoch ms) is synced. 0 = whole library. */
    var cutoffMs: Long
        get() = sp.getLong("cutoffMs", 0L)
        set(v) = sp.edit().putLong("cutoffMs", v).apply()

    /** The Mac's wake timetable while asleep (0 = it doesn't wake by itself). */
    var macWakeIntervalMinutes: Int
        get() = sp.getInt("macWakeInterval", 0)
        set(v) = sp.edit().putInt("macWakeInterval", v).apply()

    /** Set by the Stop button; any sync that started before this time ends. */
    var stopRequestedAt: Long
        get() = sp.getLong("stopRequestedAt", 0L)
        set(v) = sp.edit().putLong("stopRequestedAt", v).commit().let { }

    /** The Mac only wants night-time syncs while this phone is charging. */
    var macRequirePhoneCharging: Boolean
        get() = sp.getBoolean("macRequirePhoneCharging", false)
        set(v) = sp.edit().putBoolean("macRequirePhoneCharging", v).apply()

    /** The Mac skips night-time syncs while this phone is below this battery % (0 = no limit). */
    var macPhoneMinBattery: Int
        get() = sp.getInt("macPhoneMinBattery", 0)
        set(v) = sp.edit().putInt("macPhoneMinBattery", v).apply()

    // ---- Status ----
    var lastResult: String?
        get() = sp.getString("lastResult", null)
        set(v) = sp.edit().putString("lastResult", v).apply()

    /** The options that are backed up to the Mac. */
    fun settingsJson(): JSONObject = JSONObject()
        .put("includeVideos", includeVideos)
        .put("cameraOnly", cameraOnly)
        .put("wifiOnly", wifiOnly)
        .put("autoSync", autoSync)
        .put("cutoffMs", cutoffMs)
        .put("instantUpload", instantUpload)
        .put("hotspotFallback", hotspotFallback)
        .put("burstMode", burstMode.name)
        .put("instantDelay", instantDelaySeconds)

    fun applySettings(j: JSONObject) {
        if (j.has("includeVideos")) includeVideos = j.getBoolean("includeVideos")
        if (j.has("cameraOnly")) cameraOnly = j.getBoolean("cameraOnly")
        if (j.has("wifiOnly")) wifiOnly = j.getBoolean("wifiOnly")
        if (j.has("autoSync")) autoSync = j.getBoolean("autoSync")
        if (j.has("cutoffMs")) cutoffMs = j.getLong("cutoffMs")
        if (j.has("instantUpload")) instantUpload = j.getBoolean("instantUpload")
        if (j.has("hotspotFallback")) hotspotFallback = j.getBoolean("hotspotFallback")
        if (j.has("burstMode")) burstMode = BurstMode.from(j.getString("burstMode"))
        if (j.has("instantDelay")) instantDelaySeconds = j.getInt("instantDelay")
    }

    /** The paired Mac: over the cable if there is one, and otherwise at its last address. */
    fun macClient(token: String): MacClient? =
        if (MacClient.cablePort(true) != null) MacClient(MacClient.CABLE, 0, token) else host?.let { MacClient(it, port, token) }

    /** Sends the current options to the Mac in the background (best effort). */
    fun backUpToMac() {
        val token = token ?: return
        val settings = settingsJson()
        Thread { runCatching { macClient(token)?.saveSettings(settings) } }.start()
    }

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
