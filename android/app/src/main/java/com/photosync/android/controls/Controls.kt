package com.photosync.android.controls

/**
 * The controls DroidDrop offers to Glass Center (a control panel app of the same owner), and what each shows.
 * Plain values only, so it can be tested without a phone. [GlassControls] fills in [Now] and does what's tapped.
 */
object Controls {
    const val CONNECTION = "droiddrop.connection"
    const val CLIPBOARD = "droiddrop.send_clipboard"
    const val LOCK_MAC = "droiddrop.lock_mac"
    const val TRACKPAD = "droiddrop.trackpad"
    const val MAC_SCREEN = "droiddrop.mac_screen"
    const val SECOND_DISPLAY = "droiddrop.second_display"
    const val MAC_FILES = "droiddrop.mac_files"
    const val SYNC_PHOTOS = "droiddrop.sync_photos"
    const val DEX = "droiddrop.dex"

    /** How things are at this moment. */
    data class Now(
        /** Phone and Mac: set up, switched on, its service alive, connected, and only by Bluetooth. */
        val paired: Boolean = false, val on: Boolean = false, val running: Boolean = false,
        val connected: Boolean = false, val bluetooth: Boolean = false,
        val macName: String = "your Mac",
        /** What the Mac said about itself. Null where it never said. */
        val locked: Boolean? = null, val files: Boolean = false, val dex: Boolean = false,
        val samsung: Boolean = false,
        val clipPaired: Boolean = false, val clipOn: Boolean = false, val clipConnected: Boolean = false,
        val photosPaired: Boolean = false, val syncing: Boolean = false, val lastSync: String? = null,
    ) {
        val linked get() = paired && on && running && connected
        /** Enough for screens and files. */
        val fast get() = linked && !bluetooth
    }

    data class Control(
        val id: String, val name: String, val kind: String, val color: Long,
        val on: Boolean = false, val status: String = "", val enabled: Boolean = true,
        val closesPanel: Boolean = false, val needsUnlock: Boolean = false,
    )

    private const val BLUE = 0xFF0A84FFL
    private const val GREEN = 0xFF30D158L
    private const val ORANGE = 0xFFFF9F0AL
    private const val PURPLE = 0xFFBF5AF2L

    /** Why something that needs the connection can't be used now, or null when it can. */
    fun missing(now: Now, needsFast: Boolean = false): String? = when {
        !now.paired -> "Connect your Mac in DroidDrop first"
        !now.on -> "The Mac connection is off"
        !now.linked -> away(now)
        needsFast && now.bluetooth -> "Needs Wi-Fi, a hotspot or a cable"
        else -> null
    }

    private fun away(now: Now) = "${now.macName.replaceFirstChar { it.uppercase() }} isn't connected"

    fun all(now: Now): List<Control> {
        val link = missing(now)
        val fast = missing(now, needsFast = true)
        fun status(problem: String?, ready: String) = when {
            problem == null -> ready
            !now.paired -> "Not set up"
            !now.on -> "Connection off"
            !now.linked -> "Not connected"
            else -> "Needs Wi-Fi"
        }
        return listOf(
            Control(CONNECTION, "Mac connection", "toggle", BLUE,
                on = now.paired && now.on && now.running,
                status = when {
                    !now.paired -> "Not set up"
                    !now.on -> "Off"
                    !now.running -> "Stopped"
                    !now.connected -> "Looking…"
                    now.bluetooth -> "Bluetooth"
                    else -> "Connected"
                },
                enabled = now.paired, needsUnlock = true),
            Control(CLIPBOARD, "Send clipboard", "button", BLUE,
                status = when {
                    !now.clipPaired || !now.clipOn -> "Not set up"
                    now.clipConnected -> "Ready"
                    else -> "Sends later"
                },
                enabled = now.clipPaired && now.clipOn, closesPanel = true, needsUnlock = true),
            Control(LOCK_MAC, "Lock Mac", "button", ORANGE,
                on = now.linked && now.locked == true,
                status = status(link, when (now.locked) { true -> "Locked"; false -> "Unlocked"; null -> "Update Mac app" }),
                enabled = link == null && now.locked == false),
            Control(TRACKPAD, "Mac trackpad", "open", BLUE,
                status = status(link, "Ready"), enabled = link == null, closesPanel = true, needsUnlock = true),
            Control(MAC_SCREEN, "Mac screen", "open", BLUE,
                status = status(fast, "Ready"), enabled = fast == null, closesPanel = true, needsUnlock = true),
            Control(SECOND_DISPLAY, "Second display", "open", PURPLE,
                status = status(fast, "Ready"), enabled = fast == null, closesPanel = true, needsUnlock = true),
            Control(MAC_FILES, "Mac files", "open", BLUE,
                status = status(fast, if (now.files) "Ready" else "Update Mac app"),
                enabled = fast == null && now.files, closesPanel = true, needsUnlock = true),
            Control(SYNC_PHOTOS, "Sync photos", "button", GREEN,
                on = now.syncing,
                status = when {
                    !now.photosPaired -> "Not set up"
                    now.syncing -> "Syncing…"
                    else -> now.lastSync ?: "Not synced yet"
                },
                enabled = now.photosPaired && !now.syncing),
            Control(DEX, "DeX on Mac", "button", PURPLE,
                status = status(fast, when { !now.samsung -> "Samsung only"; !now.dex -> "Update Mac app"; else -> "Ready" }),
                enabled = fast == null && now.samsung && now.dex, needsUnlock = true),
        )
    }

    /** What to tell when [control] is tapped while it isn't enabled. */
    fun whyNot(control: Control, now: Now): String = when (control.id) {
        CONNECTION -> "Connect your Mac in DroidDrop first"
        CLIPBOARD -> "Set up Clipboard sync in DroidDrop first"
        SYNC_PHOTOS -> if (now.syncing) "Already syncing" else "Pair your Mac for photos in DroidDrop first"
        LOCK_MAC -> missing(now) ?: if (now.locked == true) "Your Mac is already locked" else "Update DroidDrop on your Mac first"
        TRACKPAD -> missing(now) ?: away(now)
        MAC_FILES -> missing(now, true) ?: "Update DroidDrop on your Mac first"
        DEX -> missing(now, true) ?: if (!now.samsung) "DeX needs a Samsung phone" else "Update DroidDrop on your Mac first"
        else -> missing(now, true) ?: away(now)
    }
}
