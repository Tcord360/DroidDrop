package com.photosync.android.clip

import android.content.Context
import android.os.Build
import java.util.Base64
import java.util.UUID

/** Clipboard sync's settings. Kept apart from DropDroid's, which are backed up to the Mac: this has the key. */
class ClipPrefs(context: Context) {
    private val sp = context.getSharedPreferences("clipsync", Context.MODE_PRIVATE)

    val phoneId: String
        get() = sp.getString("phoneId", null) ?: UUID.randomUUID().toString().also { sp.edit().putString("phoneId", it).commit() }
    val phoneName: String
        get() = "${Build.MANUFACTURER.replaceFirstChar(Char::uppercase)} ${Build.MODEL}".trim()

    val macName: String get() = sp.getString("macName", null) ?: "Mac"
    val serviceName: String? get() = sp.getString("serviceName", null)
    val host: String? get() = sp.getString("host", null)
    val port: Int get() = sp.getInt("port", ClipLink.DEFAULT_PORT)
    val key: ByteArray? get() = sp.getString("key", null)?.let { Base64.getDecoder().decode(it) }
    val isPaired: Boolean get() = sp.contains("key")

    var enabled: Boolean
        get() = sp.getBoolean("enabled", true)
        set(v) = sp.edit().putBoolean("enabled", v).apply()

    /** When the clip that was last handled was copied (the clipboard's own clock). */
    var lastClipTime: Long
        get() = sp.getLong("lastClipTime", 0)
        set(v) = sp.edit().putLong("lastClipTime", v).apply()

    fun savePairing(mac: PairedMac, serviceName: String, host: String, port: Int) = sp.edit()
        .putString("macName", mac.name).putString("serviceName", serviceName.ifBlank { mac.name })
        .putString("host", host).putInt("port", port)
        .putString("key", Base64.getEncoder().encodeToString(mac.key)).putBoolean("enabled", true).apply()

    fun saveAddress(host: String, port: Int) = sp.edit().putString("host", host).putInt("port", port).apply()

    fun forgetMac() = sp.edit().remove("macName").remove("serviceName").remove("host").remove("port").remove("key").apply()
}
