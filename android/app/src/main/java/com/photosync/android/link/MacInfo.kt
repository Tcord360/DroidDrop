package com.photosync.android.link

import org.json.JSONObject
import java.util.Locale
import kotlin.math.roundToInt

/** What the Mac says about itself: the "mac" message. Everything is optional, for Macs that can't tell. */
class MacInfo(json: JSONObject) {
    data class Screen(val name: String, val size: String, val pixels: String)

    val model: String? = json.text("model")
    val chip: String? = json.text("chip")
    val system: String? = json.text("system")
    /** Memory is counted in powers of two, storage isn't: the way Apple does. */
    val memory: String? = json.optLong("memory").takeIf { it > 0 }?.let { "${(it / 1_073_741_824.0).roundToInt()} GB" }
    val disk: Long = json.optLong("disk")
    val free: Long = json.optLong("free").coerceIn(0, maxOf(disk, 0))
    /** Whether its files can be opened here: "on", "off", or "ask" when the Mac will ask first. Null for an older DroidDrop. */
    val files: String? = json.text("files")
    /** Whether this phone can start DeX there. False for an older DroidDrop. */
    val dex: Boolean = json.optBoolean("dex")
    val mirror: Boolean = json.optBoolean("mirror")
    /** Whether it can be reached over Bluetooth: "on", "off", or what's in the way. Null for an older DroidDrop. */
    val bluetooth: String? = json.text("bluetooth")
    /** Whether it's locked. Null for an older DroidDrop, which can't be locked from here. */
    val locked: Boolean? = if (json.has("locked")) json.optBoolean("locked") else null
    /** The folder there that shared files go to. An older DroidDrop always uses Downloads. */
    val inbox: String = json.text("inbox") ?: "Downloads"
    /** Whether its notifications show here: "on", "off", or "denied" when macOS has to allow it. Null for an older DroidDrop. */
    val notes: String? = json.text("notes")
    val isLaptop: Boolean = model?.startsWith("MacBook") == true
    val screens: List<Screen> = json.optJSONArray("screens")?.let { list ->
        (0 until list.length()).mapNotNull { list.optJSONObject(it) }.mapNotNull { s ->
            val inches = s.optDouble("inches", 0.0)
            val pixels = if (s.optInt("width") > 0 && s.optInt("height") > 0) "${s.optInt("width")} × ${s.optInt("height")}" else ""
            val size = if (inches > 0) "${number(inches)}-inch" else pixels
            if (size.isEmpty()) null
            else Screen(if (s.optBoolean("builtin")) "Built-in screen" else s.text("name") ?: "Screen", size, if (inches > 0) pixels else "")
        }
    }.orEmpty()

    companion object {
        private fun JSONObject.text(key: String) = optString(key).trim().take(80).ifEmpty { null }
        private fun number(n: Double) = String.format(Locale.US, "%.1f", n).removeSuffix(".0")

        /** "512 GB", "1.5 TB" */
        fun size(bytes: Long): String =
            if (bytes >= 1_000_000_000_000) "${number(bytes / 1e12)} TB" else "${(bytes / 1e9).roundToInt()} GB"

        fun parse(text: String?): MacInfo? = text?.let { runCatching { MacInfo(JSONObject(it)) }.getOrNull() }
    }
}
