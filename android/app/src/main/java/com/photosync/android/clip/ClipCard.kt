package com.photosync.android.clip

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.photosync.android.FoundMac
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.CompletableFuture

/** The Clipboard sync part of the app's screen. */
@Composable
fun ClipCard() {
    val context = LocalContext.current
    val prefs = remember { ClipPrefs(context) }
    var paired by remember { mutableStateOf(prefs.isPaired) }
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Clipboard sync", style = MaterialTheme.typography.titleMedium)
            if (paired) Connected(prefs, onForget = { ClipSyncService.stop(context); prefs.forgetMac(); paired = false })
            else SetUp(prefs, onPaired = { ClipSyncService.startIfOn(context); paired = true })
        }
    }
}

@Composable
private fun Small(text: String, error: Boolean = false) = Text(
    text, style = MaterialTheme.typography.bodySmall,
    color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
private fun Connected(prefs: ClipPrefs, onForget: () -> Unit) {
    val context = LocalContext.current
    val state by ClipSyncService.state.collectAsState()
    var on by remember { mutableStateOf(prefs.enabled) }
    val automatic = CopyWatcherService.isOn(context) // the screen redraws when you come back from Settings
    var explain by remember { mutableStateOf(false) }

    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(prefs.macName)
            Small(when {
                !on -> "Off"
                state.connected -> "Connected"
                else -> "Looking for your Mac…"
            })
        }
        Switch(checked = on, onCheckedChange = {
            on = it; prefs.enabled = it
            if (it) ClipSyncService.startIfOn(context) else ClipSyncService.stop(context)
        })
    }
    state.problem?.let { Small(it, error = true) }
    state.event?.let { Small(it) }

    HorizontalDivider()
    Text("Mac to phone")
    Small("What you copy on your Mac is ready to paste here.")
    Text("Phone to Mac")
    if (automatic) Small("What you copy here goes to your Mac by itself.")
    else {
        Small("Android doesn't let apps see what you copy in the background. Turn on DropDroid under Accessibility and it goes by itself. " +
            "Without that, use \"Send to Mac\" in the menu of selected text, or the \"Send clipboard\" tile in Quick Settings.")
        Button(onClick = { explain = true }) { Text("Send automatically") }
    }
    TextButton(onClick = onForget) { Text("Disconnect from this Mac") }

    if (explain) AlertDialog(
        onDismissRequest = { explain = false },
        title = { Text("Send automatically") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("In Accessibility, open Installed apps (or Downloaded apps), choose \"DropDroid: send what I copy\" and turn it on.")
                Text("It only looks for copy buttons and \"copied\" messages, and then sends the clipboard to your own Mac.")
                Text("If Android says it's a restricted setting: open App info, tap ⋮ at the top, choose Allow restricted settings, and try again.")
            }
        },
        confirmButton = {
            TextButton(onClick = { explain = false; context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }) { Text("Open Accessibility") }
        },
        dismissButton = {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
            }) { Text("App info") }
        },
    )
}

@Composable
private fun SetUp(prefs: ClipPrefs, onPaired: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var open by remember { mutableStateOf(false) }
    var searching by remember { mutableStateOf(false) }
    var macs by remember { mutableStateOf<List<FoundMac>>(emptyList()) }
    var address by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    // While a code is on screen: the code, the Mac's name, and where the answer goes.
    var question by remember { mutableStateOf<Triple<String, String, CompletableFuture<Boolean>>?>(null) }
    var waiting by remember { mutableStateOf<String?>(null) }

    fun search() {
        searching = true; error = null
        scope.launch {
            macs = runCatching { ClipSyncService.findMacs(context) }.getOrDefault(emptyList())
            searching = false
            if (macs.isEmpty()) error = "No Mac found. Check that Clipboard Sync is on in MacMod's and that both are on the same network, or on your phone's hotspot."
        }
    }

    fun pair(mac: FoundMac) {
        busy = true; error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ClipLink.pair(mac.host, mac.port, prefs.phoneId, prefs.phoneName) { code, name ->
                        val answer = CompletableFuture<Boolean>()
                        scope.launch { question = Triple(code, name, answer) }
                        answer.get()
                    }
                }
            }
            busy = false; question = null; waiting = null
            result.onSuccess { prefs.savePairing(it, mac.serviceName, mac.host, mac.port); onPaired() }
                .onFailure {
                    error = when {
                        it is RefusedException && it.code == "not-pairing" -> "On your Mac, open Clipboard Sync in MacMod's Settings and click Pair a Phone. Then try again."
                        it is RefusedException -> "Your Mac is busy with another phone. Try again in a moment."
                        it.message == "Pairing cancelled" -> null
                        it is java.net.SocketTimeoutException || it is java.net.ConnectException || it is java.net.NoRouteToHostException ->
                            "Couldn't reach a Mac at ${mac.host}. School and office Wi-Fi often block this: then connect the Mac to your phone's hotspot."
                        else -> "That didn't work. Try again, and check the code on your Mac too."
                    }
                }
        }
    }

    Small("Copy on your Mac and paste here, and the other way around. Needs the Clipboard Sync tool in MacMod's.")
    if (!open) {
        Button(onClick = { open = true; search() }) { Text("Set up clipboard sync") }
        return
    }
    Small("On your Mac, open Clipboard Sync in MacMod's Settings and click Pair a Phone. Then choose your Mac:")
    if (searching) Row(verticalAlignment = Alignment.CenterVertically) {
        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
        Spacer(Modifier.width(10.dp)); Text("Looking for Macs…")
    }
    macs.forEach { mac ->
        OutlinedButton(onClick = { pair(mac) }, enabled = !busy, modifier = Modifier.fillMaxWidth()) { Text(mac.serviceName) }
    }
    error?.let { Small(it, error = true) }
    TextButton(onClick = { search() }, enabled = !searching && !busy) { Text("Look again") }
    OutlinedTextField(
        value = address, onValueChange = { address = it.trim() }, singleLine = true,
        label = { Text("Or type the Mac's address") },
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri), modifier = Modifier.fillMaxWidth(),
    )
    Button(enabled = !busy && address.isNotBlank(), onClick = {
        pair(FoundMac("", address.substringBefore(':'), address.substringAfter(':', "").toIntOrNull() ?: ClipLink.DEFAULT_PORT))
    }) { Text("Connect") }

    question?.let { (code, name, answer) ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text("Does $name show this code?") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("${code.take(3)} ${code.drop(3)}", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
                    waiting?.let { Text(it) }
                }
            },
            confirmButton = {
                TextButton(enabled = waiting == null, onClick = { waiting = "Now click Yes, Pair on your Mac."; answer.complete(true) }) { Text("Yes, same code") }
            },
            dismissButton = {
                TextButton(enabled = waiting == null, onClick = { answer.complete(false) }) { Text("No") }
            },
        )
    }
}
