package com.photosync.android.link

import android.content.Context
import android.os.Build
import com.photosync.android.clip.PairedMac
import java.util.Base64
import java.util.UUID

/** Settings of the encrypted connection to DroidDrop on the Mac. Not backed up to the Mac: this has the key. */
class LinkPrefs(context: Context) {
    private val sp = context.getSharedPreferences("link", Context.MODE_PRIVATE)

    val phoneId: String
        get() = sp.getString("phoneId", null) ?: UUID.randomUUID().toString().also { sp.edit().putString("phoneId", it).commit() }
    val phoneName: String
        get() = "${Build.MANUFACTURER.replaceFirstChar(Char::uppercase)} ${Build.MODEL}".trim()

    val macName: String get() = sp.getString("macName", null) ?: "your Mac"
    val port: Int get() = sp.getInt("port", 8768)
    /** The Mac's addresses on its own networks, as it said itself. */
    val macHosts: List<String> get() = sp.getString("macHosts", null)?.split(" ")?.filter { it.isNotEmpty() } ?: emptyList()
    fun saveMac(hosts: List<String>, port: Int) {
        sp.edit().apply { if (hosts.isNotEmpty()) putString("macHosts", hosts.joinToString(" ")); if (port in 1..65535) putInt("port", port) }.apply()
    }
    val key: ByteArray? get() = sp.getString("key", null)?.let { Base64.getDecoder().decode(it) }
    val isPaired: Boolean get() = sp.contains("key")

    var enabled: Boolean
        get() = sp.getBoolean("enabled", true)
        set(v) = sp.edit().putBoolean("enabled", v).apply()
    var sendNotifications: Boolean
        get() = sp.getBoolean("sendNotifications", true)
        set(v) = sp.edit().putBoolean("sendNotifications", v).apply()

    /** Whether an alarm that rings here shows on the Mac. */
    var sendAlarms: Boolean
        get() = sp.getBoolean("sendAlarms", true)
        set(v) = sp.edit().putBoolean("sendAlarms", v).apply()

    /** The clock app whose alarm rang last. Its icon is for this app's own alarms too. */
    var clock: String?
        get() = sp.getString("clock", null)
        set(v) = sp.edit().putString("clock", v).apply()

    /** Whether a file for a Mac that's away goes by itself once it's back: what the person chose last. */
    var sendLater: Boolean
        get() = sp.getBoolean("sendLater", true)
        set(v) = sp.edit().putBoolean("sendLater", v).apply()

    /** A notification here when the Mac's battery is down to this level, or has charged to that one. 0 is off. */
    var macLowAlert: Int
        get() = sp.getInt("macLowAlert", 20)
        set(v) = sp.edit().putInt("macLowAlert", v).apply()
    var macHighAlert: Int
        get() = sp.getInt("macHighAlert", 100)
        set(v) = sp.edit().putInt("macHighAlert", v).apply()
    /** What was said about it, also before this app restarted. */
    var macBatterySaid: BatteryAlerts
        get() = BatteryAlerts(sp.getInt("macLowSaid", 0), sp.getInt("macHighSaid", 0))
        set(v) = sp.edit().putInt("macLowSaid", v.lowSaid).putInt("macHighSaid", v.highSaid).apply()

    /** Which apps' notifications go to the Mac. */
    var noteChoice: NoteChoice
        get() = NoteChoice(sp.getBoolean("notesFromNewApps", true), sp.getStringSet("notesExceptions", null)?.toSet() ?: emptySet())
        set(v) = sp.edit().putBoolean("notesFromNewApps", v.standard).putStringSet("notesExceptions", v.exceptions).apply()

    /** Apps that sent something but aren't among the apps with an icon, so they can be turned off too. */
    var noteSenders: Set<String>
        get() = sp.getStringSet("noteSenders", null)?.toSet() ?: emptySet()
        set(v) = sp.edit().putStringSet("noteSenders", v).apply()

    /** Whether the Mac may open this phone's storage. Android has to allow it too (PhoneStorage). */
    var shareStorage: Boolean
        get() = sp.getBoolean("shareStorage", true)
        set(v) = sp.edit().putBoolean("shareStorage", v).apply()

    /** Whether the Mac may merge its calendars with this phone's. Android has to allow it too (CalendarLink). */
    var shareCalendars: Boolean
        get() = sp.getBoolean("shareCalendars", false)
        set(v) = sp.edit().putBoolean("shareCalendars", v).apply()

    /** What plays on the Mac is a media session here; and what plays here shows on the Mac. */
    var macMedia: Boolean
        get() = sp.getBoolean("macMedia", true)
        set(v) = sp.edit().putBoolean("macMedia", v).apply()
    var phoneMedia: Boolean
        get() = sp.getBoolean("phoneMedia", true)
        set(v) = sp.edit().putBoolean("phoneMedia", v).apply()

    /** Bluetooth when there's no other way to the Mac. Android has to allow it too (Bluetooth.kt). */
    var bluetooth: Boolean
        get() = sp.getBoolean("bluetooth", false)
        set(v) = sp.edit().putBoolean("bluetooth", v).putBoolean("bluetoothUntold", true).apply()
    /** Whether the Mac still has to hear about that choice. */
    var bluetoothUntold: Boolean
        get() = sp.getBoolean("bluetoothUntold", false)
        set(v) = sp.edit().putBoolean("bluetoothUntold", v).apply()

    /** The last "mac" message, so the Mac's details are there when it's away too. */
    var macInfo: String?
        get() = sp.getString("macInfo", null)
        set(v) = sp.edit().putString("macInfo", v).apply()

    /** The name of the folder on the Mac that shared files go to. */
    val inbox: String get() = MacInfo.parse(macInfo)?.inbox ?: "Downloads"

    fun savePairing(mac: PairedMac, port: Int) = sp.edit()
        .putString("macName", mac.name).putInt("port", port)
        .putString("key", Base64.getEncoder().encodeToString(mac.key)).putBoolean("enabled", true).apply()

    fun savePort(port: Int) = sp.edit().putInt("port", port).apply()

    fun forgetMac() = sp.edit().remove("macName").remove("port").remove("key").remove("macInfo").remove("bluetooth").remove("bluetoothUntold")
        .remove("macLowSaid").remove("macHighSaid").apply()
}
