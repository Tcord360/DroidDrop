package com.photosync.android.link

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.core.content.IntentCompat
import androidx.lifecycle.lifecycleScope
import com.photosync.android.MainActivity
import com.photosync.android.Prefs
import com.photosync.android.SharedUploads
import com.photosync.android.clip.ClipPrefs
import com.photosync.android.clip.ClipSendActivity
import com.photosync.android.ui.DroidDropTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * DroidDrop in Android's share menu. It asks nothing while the Mac is connected: files go to the folder chosen on the Mac
 * (Downloads at first), and text or a link to its clipboard. An invisible screen, because the share menu can only open one of those.
 */
class LinkShareActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val app = applicationContext
        val uris: List<Uri> = if (intent.action == Intent.ACTION_SEND_MULTIPLE)
            IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        else listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val link = LinkPrefs(this)
        val linked = link.isPaired && link.enabled
        val clip = ClipPrefs(this)
        when {
            uris.isEmpty() && text.isNullOrEmpty() -> done("There's nothing to send in that")
            uris.isEmpty() && clip.isPaired && clip.enabled -> done(ClipSendActivity.sendText(app, text!!))
            linked -> sendFiles(link, uris, text)
            // Without the connection for files, photos and videos can still go the way synced ones do.
            uris.isNotEmpty() && Prefs(this).isPaired && uris.all(::isMedia) ->
                copyThenClose(Prefs(this).macName ?: "your Mac", uris.size) { SharedUploads.enqueue(app, uris) }
            else -> {
                startActivity(Intent(this, MainActivity::class.java))
                done("Open DroidDrop and connect your Mac on the Mac tab first")
            }
        }
    }

    /** What was shared is copied into the outbox first. Then it goes, or this screen says that the Mac is away. */
    private fun sendFiles(link: LinkPrefs, uris: List<Uri>, text: String?) {
        val app = applicationContext
        val total = maxOf(uris.size, 1)
        val sending = "Sending ${if (total == 1) "" else "$total files "}to ${link.inbox} on ${link.macName}"
        val early = LinkService.state.value.connected
        if (early) say(app, sending) // before copying, because that takes a while for a long video
        else LinkService.startIfOn(app)
        lifecycleScope.launch {
            val ids = withContext(Dispatchers.IO) {
                val auto = link.sendLater
                if (uris.isEmpty()) listOfNotNull(runCatching { Outbox.add(app, "Shared text.txt", auto) { it.write(text!!.toByteArray()) } }.getOrNull())
                else uris.mapNotNull { uri -> runCatching { Outbox.add(app, uri, auto) }.getOrNull() }
            }
            if (ids.size < total) say(app, if (total == 1) "Couldn't read that" else "Couldn't read ${total - ids.size} of the $total files")
            if (ids.isEmpty()) return@launch finish()
            withContext(Dispatchers.IO) { LinkService.sendFiles(app, ids) }
            // The connection may only just be starting.
            val connected = withTimeoutOrNull(2_500) { LinkService.state.first { it.connected } } != null
            if (connected) {
                if (!early) say(app, sending)
                finish()
            } else {
                LinkService.hold(ids) // until it's decided
                setContent { DroidDropTheme { MacIsAway(link, ids, sending) } }
            }
        }
    }

    @Composable
    private fun MacIsAway(link: LinkPrefs, ids: List<String>, sending: String) {
        val app = applicationContext
        val state by LinkService.state.collectAsState()
        var later by remember { mutableStateOf(link.sendLater) }
        var decided by remember { mutableStateOf(false) }
        fun close(message: String, what: () -> Unit) {
            if (decided) return
            decided = true
            lifecycleScope.launch {
                withContext(Dispatchers.IO) { what() }
                done(message)
            }
        }
        fun keep() {
            val on = later
            close(if (on) "Goes to ${link.macName} when it's back" else "Not sent. It's on the Mac tab in DroidDrop.") { LinkService.sendLater(app, ids, on) }
        }
        LaunchedEffect(state.connected) { if (state.connected) close(sending) { LinkService.sendFiles(app, ids) } }
        AlertDialog(
            onDismissRequest = ::keep,
            title = { Text("${link.macName} isn't connected") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Text("It may be asleep or offline.")
                    Row(Modifier.fillMaxWidth().toggleable(value = later, role = Role.Switch) { later = it }, verticalAlignment = Alignment.CenterVertically) {
                        Text("Send automatically when it's back", Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurface)
                        Spacer(Modifier.width(16.dp))
                        Switch(checked = later, onCheckedChange = null)
                    }
                }
            },
            confirmButton = { TextButton(onClick = ::keep) { Text("OK") } },
            dismissButton = { TextButton(onClick = { close("Not sent") { LinkService.cancelFiles(app, ids) } }) { Text("Don't send") } },
        )
    }

    /** Copied before this screen closes: Android then takes back the right to read what was shared. */
    private fun copyThenClose(where: String, total: Int, copy: () -> Int) {
        // Said first, because copying a long video takes a while.
        say(applicationContext, if (total == 1) "Sending to $where" else "Sending $total files to $where")
        lifecycleScope.launch {
            val count = withContext(Dispatchers.IO) { runCatching(copy).getOrDefault(0) }
            if (count < total) say(applicationContext, if (total == 1) "Couldn't read that" else "Couldn't read ${total - count} of the $total files")
            finish()
        }
    }

    private fun isMedia(uri: Uri): Boolean {
        val type = runCatching { contentResolver.getType(uri) }.getOrNull() ?: intent.type ?: return false
        return type.startsWith("image/") || type.startsWith("video/")
    }

    private fun done(message: String) {
        say(applicationContext, message)
        finish()
    }

    private fun say(context: Context, message: String) = Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
}
