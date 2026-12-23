package com.photosync.android.clip

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.photosync.android.FoundMac
import com.photosync.android.R
import com.photosync.android.cable.Cable
import com.photosync.android.ui.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.CompletableFuture

/** The Clipboard sync part of the app's screen. [resumed] changes when the app comes back to the front. */
@Composable
fun ClipCard(resumed: Int) {
    val context = LocalContext.current
    val prefs = remember { ClipPrefs(context) }
    var paired by remember { mutableStateOf(prefs.isPaired) }
    Group("Clipboard") {
        if (paired) key(resumed) { Connected(prefs, onForget = { ClipSyncService.stop(context); prefs.forgetMac(); paired = false }) }
        else SetUp(prefs, onPaired = { ClipSyncService.startIfOn(context); paired = true })
    }
}

@Composable
private fun Connected(prefs: ClipPrefs, onForget: () -> Unit) {
    val context = LocalContext.current
    val state by ClipSyncService.state.collectAsState()
    var on by remember { mutableStateOf(prefs.enabled) }
    val automatic = CopyWatcherService.isOn(context)
    var explain by remember { mutableStateOf(false) }
    var disconnect by remember { mutableStateOf(false) }
    fun openAccessibility() = context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))

    SwitchItem(R.drawable.sym_content_paste, "Clipboard sync", when {
        !on -> "Off"
        state.connected -> "Connected to ${prefs.macName}"
        else -> "Looking for ${prefs.macName}…"
    }, on) {
        on = it; prefs.enabled = it
        if (it) ClipSyncService.startIfOn(context) else ClipSyncService.stop(context)
    }
    if (state.problem != null || state.event != null) Block {
        state.problem?.let { Detail(it, error = true) }
        state.event?.let { Detail(it) }
    }
    SwitchItem(R.drawable.sym_bolt, "Send what I copy",
        if (automatic) "Goes to your Mac by itself" else "Off. You can still use Send to Mac in the text menu, or the Quick Settings tile.",
        automatic) { if (it) explain = true else openAccessibility() }
    Item(R.drawable.sym_link_off, "Disconnect clipboard", onClick = { disconnect = true })

    if (disconnect) ConfirmDialog("Disconnect the clipboard?", "Copying and pasting between this phone and ${prefs.macName} stops. You can set it up again any time.",
        "Disconnect", onDismiss = { disconnect = false }, onConfirm = onForget)
    if (explain) AlertDialog(
        onDismissRequest = { explain = false },
        title = { Text("Send what I copy") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("In Accessibility, open Installed apps (or Downloaded apps), choose \"DroidDrop: send what I copy\" and turn it on.")
                Text("It only looks for copy buttons and \"copied\" messages, and then sends the clipboard to your own Mac.")
                Text("If Android says it's a restricted setting: open App info, tap ⋮ at the top, choose Allow restricted settings, and try again.")
            }
        },
        confirmButton = { TextButton(onClick = { explain = false; openAccessibility() }) { Text("Open Accessibility") } },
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
            if (macs.isEmpty()) error = "No Mac found. Check that clipboard sync is on in DroidDrop's settings on your Mac, under Clipboard, and that both are on the same network, or on your phone's hotspot."
        }
    }

    fun pair(mac: FoundMac) {
        busy = true; error = null
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ClipLink.pair(mac.host, mac.port, prefs.phoneId, prefs.phoneName) { code, name ->
                        val answer = CompletableFuture<Boolean>()
                        // If this screen is gone, nobody can answer.
                        if (scope.launch { question = Triple(code, name, answer) }.isCancelled) answer.complete(false)
                        answer.get()
                    }
                }
            }
            busy = false; question = null; waiting = null
            result.onSuccess { prefs.savePairing(it, mac.serviceName, mac.host, mac.port); onPaired() }
                .onFailure {
                    error = when {
                        it is RefusedException && it.code == "not-pairing" -> "In DroidDrop's settings on your Mac, open Clipboard and click Pair a Phone. Then try again."
                        it is RefusedException -> "Your Mac is busy with another phone. Try again in a moment."
                        it.message == "Pairing cancelled" -> null
                        it is java.net.SocketTimeoutException || it is java.net.ConnectException || it is java.net.NoRouteToHostException ->
                            "Couldn't reach a Mac at ${mac.host}. School and office Wi-Fi often block this: then connect the Mac to your phone's hotspot."
                        else -> "That didn't work. Try again, and check the code on your Mac too."
                    }
                }
        }
    }

    if (!open) {
        Item(R.drawable.sym_content_paste, "Set up clipboard sync", "Copy on your Mac and paste here, or the other way around",
            onClick = { open = true; search() })
        return
    }
    Block {
        Text("Choose your Mac", style = MaterialTheme.typography.titleLarge)
        Detail("In DroidDrop's settings on your Mac, open Clipboard and click Pair a Phone.")
        if (searching) Searching("Looking for Macs…")
        error?.let { Detail(it, error = true) }
    }
    macs.forEach { mac -> Item(R.drawable.sym_laptop_mac, mac.serviceName, if (mac.host == Cable.CLIP) "Connected with a cable" else mac.host, onClick = { if (!busy) pair(mac) }) }
    Item(R.drawable.sym_refresh, "Look again", onClick = { if (!searching && !busy) search() })
    Block {
        OutlinedTextField(
            value = address, onValueChange = { address = it.trim() }, singleLine = true,
            label = { Text("Or type the Mac's address") }, shape = RoundedCornerShape(16.dp),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri), modifier = Modifier.fillMaxWidth(),
        )
        BigButton("Connect", enabled = !busy && address.isNotBlank()) {
            pair(FoundMac("", address.substringBefore(':'), address.substringAfter(':', "").toIntOrNull() ?: ClipLink.DEFAULT_PORT))
        }
    }

    question?.let { (code, name, answer) ->
        DisposableEffect(answer) { onDispose { answer.complete(false) } } // does nothing once it's answered
        CodeDialog(name, code, waiting) { yes ->
            if (yes) waiting = "Now click Yes, Pair on your Mac."
            answer.complete(yes)
        }
    }
}
