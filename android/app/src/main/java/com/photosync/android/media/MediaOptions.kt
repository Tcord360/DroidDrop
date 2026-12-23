package com.photosync.android.media

import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import com.photosync.android.R
import com.photosync.android.link.LinkPrefs
import com.photosync.android.ui.SwitchItem

/** The two switches in the Mac tab. [allowed] is whether this app may read notifications, which Android wants for media too; [ask] explains that. */
@Composable
fun MediaOptions(prefs: LinkPrefs, allowed: Boolean, ask: () -> Unit) {
    val context = LocalContext.current
    var mac by remember { mutableStateOf(prefs.macMedia) }
    var phone by remember { mutableStateOf(prefs.phoneMedia) }
    SwitchItem(R.drawable.sym_music_note, "What plays on your Mac", "Control it from this phone's media player and widgets", mac) {
        mac = it; prefs.macMedia = it
        MediaLink.changed(context)
    }
    SwitchItem(R.drawable.sym_play_circle, "What plays here, on your Mac",
        if (allowed) "See and control it on the Mac" else "Allow notification access to see and control it on the Mac", allowed && phone) {
        if (allowed) { phone = it; prefs.phoneMedia = it; MediaLink.changed(context) }
        else { phone = true; prefs.phoneMedia = true; ask() }
    }
}
