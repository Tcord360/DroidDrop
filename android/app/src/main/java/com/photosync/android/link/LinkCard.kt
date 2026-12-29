package com.photosync.android.link

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.photosync.android.Discovery
import com.photosync.android.MacClient
import com.photosync.android.Prefs
import com.photosync.android.R
import com.photosync.android.UnauthorizedException
import com.photosync.android.cable.Bluetooth
import com.photosync.android.cable.Cable
import com.photosync.android.calendar.CalendarLink
import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.PairedMac
import com.photosync.android.clip.RefusedException
import com.photosync.android.control.ControlCard
import com.photosync.android.media.MediaOptions
import com.photosync.android.ui.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.CompletableFuture

/** The "Phone and Mac" part of the app's screen. Only shown once the phone is paired for photos. [resumed] changes when the app comes back to the front. */
@Composable
fun LinkCard(photos: Prefs, resumed: Int) {
    val context = LocalContext.current
    val prefs = remember { LinkPrefs(context) }
    var paired by remember { mutableStateOf(prefs.isPaired) }
    if (paired) key(resumed) { Connected(prefs, onForget = { LinkService.forget(context); paired = false }) }
    else SetUp(photos, prefs, onPaired = { LinkService.startIfOn(context); paired = true })
}

@Composable
private fun Connected(prefs: LinkPrefs, onForget: () -> Unit) {
    val context = LocalContext.current
    val state by LinkService.state.collectAsState()
    var on by remember { mutableStateOf(prefs.enabled) }
    var notes by remember { mutableStateOf(prefs.sendNotifications) }
    var alarms by remember { mutableStateOf(prefs.sendAlarms) }
    val allowed = PhoneNotifications.isAllowed(context)
    var explain by remember { mutableStateOf(false) }
    var disconnect by remember { mutableStateOf(false) }

    val live by LinkService.mac.collectAsState()
    val saved = remember { MacInfo.parse(prefs.macInfo) }
    val info = live ?: saved
    LaunchedEffect(state.connected) { if (state.connected) LinkService.askAboutMac() }

    FilesToMac(connected = on && state.connected, prefs)
    MacDetails(prefs.macName, info, connected = state.connected) {
        Group { LockItem(connected = on && state.connected, info) } // up here, so it never takes scrolling
    }
    Group {
        SwitchItem(R.drawable.sym_sync, "Connection", when {
            !on -> "Off"
            state.connected && state.cable -> "Connected with a cable"
            state.connected && state.bluetooth -> "Connected by Bluetooth. Photos, screens and storage wait for something faster."
            state.connected -> "Connected"
            else -> "Looking for your Mac…"
        }, on) {
            on = it; prefs.enabled = it
            if (it) LinkService.startIfOn(context) else LinkService.stop(context)
        }
        if (state.problem != null || state.event != null) Block {
            state.problem?.let { Detail(it, error = true) }
            state.event?.let { Detail(it) }
        }
        if (Bluetooth.isSupported) BluetoothOption(prefs, info, connected = on && state.connected)
    }
    ControlCard(connected = on && state.connected, bluetooth = state.bluetooth, dex = info?.dex == true, mirror = info?.mirror == true)
    Group("Phone and Mac") {
        SwitchItem(R.drawable.sym_notifications, "Notifications on your Mac",
            if (allowed) "Close them or reply from the Mac" else "Allow access to see and answer them there",
            allowed && notes) {
            if (allowed) { notes = it; prefs.sendNotifications = it } else explain = true
        }
        if (allowed && notes) Item(R.drawable.sym_apps, "Apps that send notifications", prefs.noteChoice.summary(),
            onClick = { context.startActivity(Intent(context, NoteAppsActivity::class.java)) })
        MacNotesOption(info, connected = on && state.connected)
        MediaOptions(prefs, allowed) { explain = true }
        SwitchItem(R.drawable.sym_alarm, "Alarms on your Mac",
            if (allowed) "When one rings here, stop or snooze it there" else "Allow access to notifications to stop or snooze them there",
            allowed && alarms) {
            if (allowed) { alarms = it; prefs.sendAlarms = it; Alarms.tellAll(context) } else { prefs.sendAlarms = true; explain = true }
        }
        if (AlarmPresser.isNeeded && allowed && alarms) AlarmButtonsOption()
        StorageOption(prefs)
        CalendarOption(prefs)
        if (info?.isLaptop == true) MacBatteryOptions(prefs)
        Item(R.drawable.sym_folder, "Your Mac's files", when {
            info != null && info.files == null -> "Update DroidDrop on your Mac to open them here"
            state.connected && state.bluetooth -> TOO_SLOW
            state.connected -> "Open, change and download them. They're in Android's Files app too."
            else -> "Works once your Mac is connected"
        }, onClick = if (state.connected && !state.bluetooth && info?.files != null) ({ context.startActivity(Intent(context, MacFilesActivity::class.java)) }) else null)
        Item(R.drawable.sym_download, "Files", "Share a file and choose DroidDrop: it goes straight to ${info?.inbox ?: prefs.inbox} on your Mac, where you can choose another folder. Files from your Mac arrive in Download, in the DroidDrop folder.")
        Item(R.drawable.sym_ring_volume, "Find this phone", "Click the bell in DroidDrop on your Mac and it rings, even on silent")
        Item(R.drawable.sym_link_off, "Disconnect Phone and Mac", onClick = { disconnect = true })
    }

    if (disconnect) ConfirmDialog("Disconnect Phone and Mac?", "Notifications, files, storage and finding this phone stop. Photos keep syncing.",
        "Disconnect", onDismiss = { disconnect = false }, onConfirm = onForget)
    if (explain) AlertDialog(
        onDismissRequest = { explain = false },
        title = { Text("Allow notifications") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Turn on DroidDrop in the screen that opens. Your notifications only go to your own Mac, encrypted.")
                Text("If Android says it's a restricted setting: open App info, tap ⋮ at the top, choose Allow restricted settings, and try again.")
            }
        },
        confirmButton = {
            TextButton(onClick = { explain = false; notes = true; prefs.sendNotifications = true; openListenerSettings(context) }) { Text("Open settings") }
        },
        dismissButton = {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
            }) { Text("App info") }
        },
    )
}

/** What's too much for Bluetooth says this. */
const val TOO_SLOW = "Too much for Bluetooth. It works with Wi-Fi, a hotspot or a cable."

@Composable
private fun BluetoothOption(prefs: LinkPrefs, info: MacInfo?, connected: Boolean) {
    val context = LocalContext.current
    var on by remember { mutableStateOf(prefs.bluetooth) }
    var allowed by remember { mutableStateOf(Bluetooth.isAllowed(context)) }
    fun turn(value: Boolean) { on = value; prefs.bluetooth = value; LinkService.bluetoothChanged(context) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        allowed = Bluetooth.isAllowed(context)
        // After two times "no", Android doesn't ask any more: then it's only in the app's settings.
        if (allowed) turn(true) else context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
    }
    SwitchItem(R.drawable.sym_bluetooth, "Bluetooth as a backup", when {
        !allowed || !on -> "For notifications, copied text and small files when there's no Wi-Fi, hotspot or cable"
        !Bluetooth.radio.isOn(context) -> "Turn on Bluetooth on this phone"
        info == null -> "It starts once your Mac is connected"
        info.bluetooth == null -> "Update DroidDrop on your Mac first"
        info.bluetooth == "on" -> "Ready for when there's no Wi-Fi, hotspot or cable"
        prefs.bluetoothUntold && !connected -> "It starts once your Mac is connected"
        info.bluetooth == "off" -> "Turned off on your Mac, in DroidDrop's settings under Phone"
        info.bluetooth == "denied" -> "Your Mac has to allow it: System Settings › Privacy & Security › Bluetooth"
        info.bluetooth == "unpowered" -> "Turn on Bluetooth on your Mac"
        info.bluetooth == "missing" -> "Update MacMod's on your Mac first"
        info.bluetooth == "none" -> "Your Mac can't do this"
        info.bluetooth == "failed" -> "Your Mac couldn't open Bluetooth. Restart your Mac"
        else -> "Look at your Mac: it asks whether DroidDrop may use Bluetooth"
    }, allowed && on) { if (allowed || !it) turn(it) else ask.launch(Bluetooth.PERMISSIONS) }
}

/** Files on their way to the Mac, and files that wait for it. Not there when there are none. */
@Composable
private fun FilesToMac(connected: Boolean, prefs: LinkPrefs) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val progress by Sending.progress.collectAsState()
    val version by Outbox.version.collectAsState()
    val bluetooth = connected && LinkService.state.collectAsState().value.bluetooth
    val items by produceState(emptyList<Outbox.Item>(), version) { value = withContext(Dispatchers.IO) { Outbox.items(context) } }
    fun change(what: () -> Unit) { scope.launch(Dispatchers.IO) { what() } }
    val now = progress
    if (now != null && connected) Group("Files to your Mac") {
        Block {
            Text(now.title, style = MaterialTheme.typography.bodyLarge)
            LinearProgressIndicator(progress = { now.percent / 100f }, modifier = Modifier.fillMaxWidth())
            Detail(now.detail)
            FilledTonalButton(onClick = { change { LinkService.cancelSending(context) } }) { Text("Cancel") }
        }
    } else if (items.isNotEmpty()) Group("Files to your Mac") {
        val ids = items.map { it.id }
        val auto = items.all { it.auto }
        val size = items.sumOf { it.size }
        // Too large to just go over Bluetooth: sending it now takes "anyway".
        val waitsForWifi = bluetooth && items.any { !it.slow }
        SwitchItem(R.drawable.sym_upload, if (waitsForWifi) "Send with Wi-Fi" else "Send when ${prefs.macName} is back",
            "${Outbox.describe(items)} · ${SendTime.size(size)}. " + when {
                waitsForWifi -> "Waits for Wi-Fi, a hotspot or a cable. By Bluetooth it takes about ${SendTime.left(size, Bluetooth.SPEED.toDouble())}."
                auto -> "Goes by itself."
                else -> "Waits until you send it."
            }, auto) { on ->
            change { LinkService.sendLater(context, ids, on) }
        }
        Block {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton(enabled = connected, onClick = { change { if (waitsForWifi) Outbox.setSlow(context, ids); LinkService.sendFiles(context, ids) } }) { Text(if (waitsForWifi) "Send anyway" else "Send now") }
                TextButton(onClick = { change { LinkService.cancelFiles(context, ids) } }) { Text("Don't send") }
            }
        }
    }
}

/** Locks the Mac with one tap. */
@Composable
private fun LockItem(connected: Boolean, info: MacInfo?) {
    var asked by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    val locked = info?.locked
    LaunchedEffect(asked, locked, connected) {
        if (locked == true || !connected) { asked = false; failed = false }
        if (asked) { delay(5_000); asked = false; failed = true }
    }
    Item(R.drawable.sym_lock, "Lock your Mac", when {
        !connected -> "Works once your Mac is connected"
        info != null && locked == null -> "Update DroidDrop on your Mac first"
        locked == true -> "Your Mac is locked"
        asked -> "Locking…"
        failed -> "That didn't work. Tap to try again."
        else -> "Tap to lock it right away"
    }, onClick = if (connected && locked == false && !asked) ({ failed = false; asked = true; LinkService.lockMac() }) else null)
}

/** Samsung's clock only stops for its own buttons. */
@Composable
private fun AlarmButtonsOption() {
    val context = LocalContext.current
    val on = AlarmPresser.isOn(context)
    var explain by remember { mutableStateOf(false) }
    fun open() = context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
    SwitchItem(R.drawable.sym_touch_app, "Stop alarms from your Mac",
        if (on) "Your Mac can press Dismiss and Snooze in Samsung's Clock" else "Samsung's Clock needs this before your Mac can stop an alarm",
        on) { if (it) explain = true else open() }
    if (explain) AlertDialog(
        onDismissRequest = { explain = false },
        title = { Text("Stop alarms from your Mac") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("In Accessibility, open Installed apps, choose \"DroidDrop: stop alarms from your Mac\" and turn it on.")
                Text("DroidDrop then presses the Clock's own buttons when you choose one on your Mac. It only looks at the Clock, and only at that moment.")
                Text("If Android says it's a restricted setting: open App info, tap ⋮ at the top, choose Allow restricted settings, and try again.")
            }
        },
        confirmButton = { TextButton(onClick = { explain = false; open() }) { Text("Open Accessibility") } },
        dismissButton = {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
            }) { Text("App info") }
        },
    )
}

/** The Mac's notifications on this phone. The Mac keeps the choice, so this needs it. */
@Composable
private fun MacNotesOption(info: MacInfo?, connected: Boolean) {
    val context = LocalContext.current
    val notes = info?.notes
    // Shown at once; the Mac answers with how it is then.
    var chosen by remember(notes) { mutableStateOf<Boolean?>(null) }
    val on = chosen ?: (notes != null && notes != "off")
    SwitchItem(R.drawable.sym_notifications, "Your Mac's notifications here", when {
        info != null && notes == null -> "Update DroidDrop on your Mac first"
        !connected -> "Change this while your Mac is connected"
        notes == "denied" -> "On your Mac, open DroidDrop's settings, under Phone: macOS has to allow it"
        on -> "They show on this phone, also while your Mac is locked"
        else -> "See what comes in on your Mac"
    }, on) {
        if (connected && notes != null) { chosen = it; LinkService.showMacNotes(context, it) }
    }
    if (on && notes == "on") Item(R.drawable.sym_apps, "Mac apps that send notifications", "Choose which ones show here",
        onClick = { context.startActivity(Intent(context, MacNoteAppsActivity::class.java)) })
}

/** Notifications here about the Mac's battery. The ones about this phone's are chosen on the Mac. */
@Composable
private fun MacBatteryOptions(prefs: LinkPrefs) {
    var low by remember { mutableStateOf(prefs.macLowAlert) }
    var high by remember { mutableStateOf(prefs.macHighAlert) }
    var choosingLow by remember { mutableStateOf(false) }
    var choosingHigh by remember { mutableStateOf(false) }
    fun lowLabel(level: Int) = if (level == 0) "Never" else "At $level% or less"
    fun highLabel(level: Int) = when (level) { 0 -> "Never"; 100 -> "When it's full"; else -> "At $level%" }

    Item(R.drawable.sym_notifications, "Mac battery low", lowLabel(low), onClick = { choosingLow = true })
    Item(R.drawable.sym_bolt, "Mac charged", highLabel(high), onClick = { choosingHigh = true })

    if (choosingLow) ChoiceDialog("Mac battery low", listOf(0, 5, 10, 15, 20, 25, 30, 40, 50).map { Choice(it, lowLabel(it)) }, low,
        onDismiss = { choosingLow = false }) { low = it; prefs.macLowAlert = it; choosingLow = false }
    if (choosingHigh) ChoiceDialog("Mac charged", listOf(0, 50, 60, 70, 75, 80, 85, 90, 95, 100).map { Choice(it, highLabel(it)) }, high,
        onDismiss = { choosingHigh = false }) { high = it; prefs.macHighAlert = it; choosingHigh = false }
}

@Composable
private fun StorageOption(prefs: LinkPrefs) {
    val context = LocalContext.current
    var on by remember { mutableStateOf(prefs.shareStorage) }
    var allowed by remember { mutableStateOf(PhoneStorage.isAllowed(context)) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { allowed = PhoneStorage.isAllowed(context) }
    LaunchedEffect(on, allowed) { LinkService.storageChanged() }
    SwitchItem(R.drawable.sym_folder_open, "Storage on your Mac",
        if (allowed) "Open this phone's files in Finder" else "Allow file access to open this phone's files in Finder",
        allowed && on) {
        if (allowed) { on = it; prefs.shareStorage = it }
        else {
            on = true; prefs.shareStorage = true
            if (Build.VERSION.SDK_INT >= 30) context.startActivity(PhoneStorage.settings(context)) else ask.launch(PhoneStorage.OLD_PERMISSIONS)
        }
    }
}

@Composable
private fun CalendarOption(prefs: LinkPrefs) {
    val context = LocalContext.current
    var on by remember { mutableStateOf(prefs.shareCalendars) }
    var allowed by remember { mutableStateOf(CalendarLink.isAllowed(context)) }
    fun turn(value: Boolean) { on = value; prefs.shareCalendars = value; LinkService.calendarsChanged() }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        allowed = CalendarLink.isAllowed(context)
        if (allowed) turn(true) else CalendarLink.openSettingsIfRefused(context)
    }
    SwitchItem(R.drawable.sym_calendar_month, "Calendars on your Mac",
        if (allowed && on) "Choose what to merge in DroidDrop's settings on your Mac, under Calendar" else "Merge this phone's calendars with the ones on your Mac",
        allowed && on) { if (allowed || !it) turn(it) else ask.launch(CalendarLink.PERMISSIONS) }
}

private fun openListenerSettings(context: Context) {
    val list = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
    val own = if (Build.VERSION.SDK_INT >= 30) Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
        .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, PhoneNotifications.component(context).flattenToString()) else list
    runCatching { context.startActivity(own) }.onFailure { context.startActivity(list) }
}

@Composable
private fun SetUp(photos: Prefs, prefs: LinkPrefs, onPaired: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    // While a code is on screen: the code, the Mac's name, and where the answer goes.
    var question by remember { mutableStateOf<Triple<String, String, CompletableFuture<Boolean>>?>(null) }
    var answered by remember { mutableStateOf(false) }

    /** Runs on a background thread. Asks over the paired photo connection, then agrees on a key. */
    suspend fun pair(): Pair<PairedMac, Int> {
        val token = photos.token ?: throw UnauthorizedException()
        val port = runCatching { photos.macClient(token)!!.openLink(prefs.phoneId) }.getOrElse { first ->
            if (first is UnauthorizedException || first is MacClient.TooOldException) throw first
            // The Mac may have another address now.
            val mac = Discovery(context).discover().firstOrNull { it.serviceName == photos.serviceName || it.serviceName == photos.macName }
                ?: throw first
            MacClient(mac.host, mac.port, token).openLink(prefs.phoneId).also { photos.host = mac.host; photos.port = mac.port }
        }
        return ClipLink.pair(if (MacClient.cablePort(true) != null) Cable.LINK else photos.host!!, port, prefs.phoneId, prefs.phoneName) { code, name ->
            val answer = CompletableFuture<Boolean>()
            // If this screen is gone, nobody can answer.
            if (scope.launch { answered = false; question = Triple(code, name, answer) }.isCancelled) answer.complete(false)
            answer.get()
        } to port
    }

    fun connect() {
        busy = true; error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { pair() } }
            busy = false; question = null
            result.onSuccess { (mac, port) -> prefs.savePairing(mac, port); onPaired() }.onFailure {
                error = when {
                    it is MacClient.TooOldException -> "Update DroidDrop on your Mac first."
                    it is UnauthorizedException -> it.message
                    it is RefusedException -> "Your Mac is busy with another phone. Try again in a moment."
                    it.message == "Pairing cancelled" -> null
                    answered -> "That didn't work. Try again, and choose Yes on your Mac too."
                    else -> "Can't reach your Mac. Check that DroidDrop is open there and that both are on the same network."
                }
            }
        }
    }

    Group {
        Block {
            Text("Phone and Mac", style = MaterialTheme.typography.titleLarge)
            Detail("Notifications on your Mac, files both ways, and a ring when you can't find this phone.")
            error?.let { Detail(it, error = true) }
            BigButton(if (busy) "Connecting…" else "Connect", enabled = !busy, onClick = ::connect)
        }
    }

    question?.let { (code, name, answer) ->
        DisposableEffect(answer) { onDispose { answer.complete(false) } } // does nothing once it's answered
        CodeDialog(name, code, if (answered) "Now click Yes, Same Code on your Mac." else null) { yes ->
            if (yes) answered = true
            answer.complete(yes)
        }
    }
}
