package com.photosync.android.control

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.photosync.android.R
import com.photosync.android.link.LinkService
import com.photosync.android.link.TOO_SLOW
import com.photosync.android.ui.*

/** The Mac tab's part about controlling one with the other. [dex]: the Mac's DroidDrop can start DeX when this phone asks, [mirror]: mirror this screen. With [bluetooth], screens don't work. */
@Composable
fun ControlCard(connected: Boolean, bluetooth: Boolean, dex: Boolean, mirror: Boolean) {
    val context = LocalContext.current
    val fast = connected && !bluetooth
    val missing = if (connected) TOO_SLOW else "Works once your Mac is connected"
    val allowed = PhoneControlService.isOn(context)
    var dexAsked by remember { mutableStateOf(false) }
    var mirrorAsked by remember { mutableStateOf(false) }
    var explain by remember { mutableStateOf(false) }

    Group("Remote control") {
        Item(R.drawable.sym_trackpad_input, "Trackpad and keyboard",
            if (connected) "Use this phone to control your Mac" else "Works once your Mac is connected",
            onClick = if (connected) ({ context.startActivity(Intent(context, TrackpadActivity::class.java)) }) else null)
        Item(R.drawable.sym_desktop_mac, "Your Mac's screen",
            if (fast) "See it here, tap and type on it" else missing,
            onClick = if (fast) ({ context.startActivity(Intent(context, MacScreenActivity::class.java)) }) else null)
        Item(R.drawable.sym_add_to_queue, "Second display for your Mac",
            if (fast) "Put this phone next to your Mac and drag windows onto it" else missing,
            onClick = if (fast) ({ context.startActivity(Intent(context, MacScreenActivity::class.java).putExtra(MacScreenActivity.EXTRA_DISPLAY, true)) }) else null)
        Item(R.drawable.sym_fullscreen, "Mirror this screen to your Mac", when {
            !fast -> missing
            !mirror -> "Update DroidDrop on your Mac first"
            mirrorAsked -> "Look at your Mac, and allow it here if Android asks."
            else -> "Fills your Mac's screen and shows where you touch"
        }, onClick = if (fast && mirror) ({ LinkService.startMirror(); mirrorAsked = true }) else null)
        if (Build.MANUFACTURER.equals("samsung", ignoreCase = true)) Item(R.drawable.sym_open_in_new, "Start DeX on your Mac", when {
            !fast -> missing
            !dex -> "Update DroidDrop on your Mac first"
            dexAsked -> "Look at your Mac. If something's missing, it shows what to do."
            else -> "Fills your Mac's screen, with its trackpad and keyboard"
        }, onClick = if (fast && dex) ({ LinkService.startDex(); dexAsked = true }) else null)
        SwitchItem(R.drawable.sym_touch_app, "Control this phone from your Mac",
            if (allowed) "Choose Control Phone or Show Phone Screen in DroidDrop on your Mac" else "Use your Mac's trackpad and keyboard here",
            allowed) { if (it) explain = true else openAccessibility(context) }
    }

    if (explain) AlertDialog(
        onDismissRequest = { explain = false },
        title = { Text("Control from your Mac") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("In Accessibility, open Installed apps (or Downloaded apps), choose \"DroidDrop: control from your Mac\" and turn it on.")
                Text("Only your paired Mac can use it, and you see a pointer while it does." +
                    if (Build.VERSION.SDK_INT < 33) " Typing from the Mac needs Android 13 or newer." else "")
                Text("If Android says it's a restricted setting: open App info, tap ⋮ at the top, choose Allow restricted settings, and try again.")
            }
        },
        confirmButton = { TextButton(onClick = { explain = false; openAccessibility(context) }) { Text("Open Accessibility") } },
        dismissButton = {
            TextButton(onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
            }) { Text("App info") }
        },
    )
}

private fun openAccessibility(context: Context) = context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
