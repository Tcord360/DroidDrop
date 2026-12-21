package com.photosync.android

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.core.content.IntentCompat
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Appears as "Send to Mac" in Android's share menu. Takes the shared photos/videos,
 * keeps a private copy, and sends them in the background (retrying if the Mac is
 * asleep or away), then closes straight away.
 */
class ShareActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = Prefs(this)
        val uris: List<Uri> = when (intent?.action) {
            Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE ->
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> emptyList()
        }
        if (!prefs.isPaired) {
            Toast.makeText(this, "Open PhotoSync and pair with your Mac first", Toast.LENGTH_LONG).show()
            startActivity(Intent(this, MainActivity::class.java))
            finish()
            return
        }
        if (uris.isEmpty()) { finish(); return }

        lifecycleScope.launch {
            val count = withContext(Dispatchers.IO) { runCatching { SharedUploads.enqueue(applicationContext, uris) }.getOrDefault(0) }
            val what = if (count == 1) "1 item" else "$count items"
            val msg = if (count > 0) "Sending $what to ${prefs.macName ?: "your Mac"}" else "Couldn't read the shared items"
            Toast.makeText(applicationContext, msg, Toast.LENGTH_SHORT).show()
            finish()
        }
    }
}
