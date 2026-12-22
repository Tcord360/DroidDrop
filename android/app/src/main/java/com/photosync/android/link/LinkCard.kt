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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.photosync.android.Discovery
import com.photosync.android.MacClient
import com.photosync.android.Prefs
import com.photosync.android.UnauthorizedException
import com.photosync.android.clip.ClipLink
import com.photosync.android.clip.PairedMac
import com.photosync.android.clip.RefusedException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.CompletableFuture

/** The "Phone and Mac" part of the app's screen. Only shown once the phone is paired for photos. */
@Composable
fun LinkCard(photos: Prefs) {
    val context = LocalContext.current
    val prefs = remember { LinkPrefs(context) }
    var paired by remember { mutableStateOf(prefs.isPaired) }
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Phone and Mac", style = MaterialTheme.typography.titleMedium)
            if (paired) Connected(prefs, onForget = { LinkService.forget(context); paired = false })
            else SetUp(photos, prefs, onPaired = { LinkService.startIfOn(context); paired = true })
        }
    }
}

@Composable
private fun Small(text: String, error: Boolean = false) = Text(
    text, style = MaterialTheme.typography.bodySmall,
    color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
private fun Option(title: String, detail: String, on: Boolean, onChange: (Boolean) -> Unit) =
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { Text(title); Small(detail) }
        Spacer(Modifier.width(12.dp))
        Switch(checked = on, onCheckedChange = onChange)
    }

@Composable
private fun Connected(prefs: LinkPrefs, onForget: () -> Unit) {
    val context = LocalContext.current
    val state by LinkService.state.collectAsState()
    var on by remember { mutableStateOf(prefs.enabled) }
    var notes by remember { mutableStateOf(prefs.sendNotifications) }
    val allowed = PhoneNotifications.isAllowed(context) // the screen redraws when you come back from Settings
    var explain by remember { mutableStateOf(false) }

    Option(prefs.macName, when {
        !on -> "Off"
        state.connected -> "Connected"
        else -> "Looking for your Mac…"
    }, on) {
        on = it; prefs.enabled = it
        if (it) LinkService.startIfOn(context) else LinkService.stop(context)
    }
    state.problem?.let { Small(it, error = true) }
    state.event?.let { Small(it) }

    HorizontalDivider()
    if (allowed) Option("Notifications on your Mac", "Close them or reply from the Mac.", notes) { notes = it; prefs.sendNotifications = it }
    else {
        Text("Notifications on your Mac")
        Small("See this phone's notifications on your Mac, close them there, and reply to messages. Android asks you to allow this first.")
        Button(onClick = { explain = true }) { Text("Allow notifications") }
    }
    StorageOption(prefs)
    Text("Files")
    Small("Share any file and choose \"Mac Downloads\". Files from your Mac arrive in Download, in the DropDroid folder.")
    Text("Find this phone")
    Small("Click the bell in DropDroid on your Mac, and this phone rings, even on silent.")
    TextButton(onClick = onForget) { Text("Disconnect Phone and Mac") }

    if (explain) AlertDialog(
        onDismissRequest = { explain = false },
        title = { Text("Allow notifications") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Turn on DropDroid in the screen that opens. Your notifications only go to your own Mac, encrypted.")
                Text("If Android says it's a restricted setting: open App info, tap ⋮ at the top, choose Allow restricted settings, and try again.")
            }
        },
        confirmButton = { TextButton(onClick = { explain = false; openListenerSettings(context) }) { Text("Open settings") } },
        dismissButton = {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
            }) { Text("App info") }
        },
    )
}

@Composable
private fun StorageOption(prefs: LinkPrefs) {
    val context = LocalContext.current
    var on by remember { mutableStateOf(prefs.shareStorage) }
    var allowed by remember { mutableStateOf(PhoneStorage.isAllowed(context)) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { allowed = PhoneStorage.isAllowed(context) }
    LaunchedEffect(on, allowed) { LinkService.storageChanged() }
    if (allowed) Option("Storage on your Mac", "Open this phone's files in Finder.", on) { on = it; prefs.shareStorage = it }
    else {
        Text("Storage on your Mac")
        Small("Open this phone's files in Finder, over Wi-Fi. Only your own Mac can, and it's encrypted. Android asks you to allow access to all files first.")
        Button(onClick = {
            if (Build.VERSION.SDK_INT >= 30) context.startActivity(PhoneStorage.settings(context)) else ask.launch(PhoneStorage.OLD_PERMISSIONS)
        }) { Text("Allow file access") }
    }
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
        val saved = photos.host
        val port = runCatching { MacClient(saved!!, photos.port, token).openLink(prefs.phoneId) }.getOrElse { first ->
            if (first is UnauthorizedException || first is MacClient.TooOldException) throw first
            // The Mac may have another address now.
            val mac = Discovery(context).discover().firstOrNull { it.serviceName == photos.serviceName || it.serviceName == photos.macName }
                ?: throw first
            MacClient(mac.host, mac.port, token).openLink(prefs.phoneId).also { photos.host = mac.host; photos.port = mac.port }
        }
        return ClipLink.pair(photos.host!!, port, prefs.phoneId, prefs.phoneName) { code, name ->
            val answer = CompletableFuture<Boolean>()
            scope.launch { answered = false; question = Triple(code, name, answer) }
            answer.get()
        } to port
    }

    Small("Get this phone's notifications on your Mac, send files both ways, and ring this phone when you can't find it.")
    Button(enabled = !busy, onClick = {
        busy = true; error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) { runCatching { pair() } }
            busy = false; question = null
            result.onSuccess { (mac, port) -> prefs.savePairing(mac, port); onPaired() }.onFailure {
                error = when {
                    it is MacClient.TooOldException -> "Update DropDroid on your Mac first."
                    it is UnauthorizedException -> it.message
                    it is RefusedException -> "Your Mac is busy with another phone. Try again in a moment."
                    it.message == "Pairing cancelled" -> null
                    answered -> "That didn't work. Try again, and choose Yes on your Mac too."
                    else -> "Can't reach your Mac. Check that DropDroid is open there and that both are on the same network."
                }
            }
        }
    }) { Text(if (busy) "Connecting…" else "Connect") }
    error?.let { Small(it, error = true) }

    question?.let { (code, name, answer) ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text("Does $name show this code?") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("${code.take(3)} ${code.drop(3)}", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
                    if (answered) Text("Now click Yes, Same Code on your Mac.")
                }
            },
            confirmButton = { TextButton(enabled = !answered, onClick = { answered = true; answer.complete(true) }) { Text("Yes, same code") } },
            dismissButton = { TextButton(enabled = !answered, onClick = { answer.complete(false) }) { Text("No") } },
        )
    }
}
