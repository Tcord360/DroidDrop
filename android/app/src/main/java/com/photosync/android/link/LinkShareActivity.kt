package com.photosync.android.link

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.core.content.IntentCompat
import androidx.lifecycle.lifecycleScope
import com.photosync.android.MainActivity
import com.photosync.android.Prefs
import com.photosync.android.SharedUploads
import com.photosync.android.clip.ClipPrefs
import com.photosync.android.clip.ClipSendActivity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * DroidDrop in Android's share menu. It asks nothing: files go to the folder chosen on the Mac (Downloads at first),
 * and text or a link to its clipboard. An invisible screen, because the share menu can only open one of those.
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
            linked -> copyThenClose("${link.inbox} on ${link.macName}", maxOf(uris.size, 1)) {
                val count = if (uris.isEmpty()) add { Outbox.add(app, "Shared text.txt") { it.write(text!!.toByteArray()) } }
                    else uris.sumOf { uri -> add { Outbox.add(app, uri) } }
                if (count > 0) LinkService.sendFiles(app)
                count
            }
            // Without the connection for files, photos and videos can still go the way synced ones do.
            uris.isNotEmpty() && Prefs(this).isPaired && uris.all(::isMedia) ->
                copyThenClose(Prefs(this).macName ?: "your Mac", uris.size) { SharedUploads.enqueue(app, uris) }
            else -> {
                startActivity(Intent(this, MainActivity::class.java))
                done("Open DroidDrop and connect your Mac on the Mac tab first")
            }
        }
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

    private fun add(what: () -> Unit): Int = if (runCatching(what).isSuccess) 1 else 0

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
