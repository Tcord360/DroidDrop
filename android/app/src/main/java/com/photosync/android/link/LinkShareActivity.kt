package com.photosync.android.link

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.core.content.IntentCompat
import androidx.lifecycle.lifecycleScope
import com.photosync.android.MainActivity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** "Mac Downloads" in Android's share menu: sends any file to the Downloads folder on the Mac. */
class LinkShareActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = LinkPrefs(this)
        if (!prefs.isPaired || !prefs.enabled) {
            Toast.makeText(this, "Open DropDroid and connect your Mac under Phone and Mac first", Toast.LENGTH_LONG).show()
            startActivity(Intent(this, MainActivity::class.java))
            finish()
            return
        }
        val uris: List<Uri> = if (intent.action == Intent.ACTION_SEND_MULTIPLE)
            IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        else listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val app = applicationContext
        lifecycleScope.launch {
            // Copied first: Android takes back the right to read them once this screen closes.
            val count = withContext(Dispatchers.IO) {
                if (uris.isEmpty() && !text.isNullOrEmpty())
                    runCatching { Outbox.add(app, "Shared text.txt") { it.write(text.toByteArray()) } }.fold({ 1 }, { 0 })
                else uris.count { uri -> runCatching { Outbox.add(app, uri) }.isSuccess }
            }
            if (count > 0) LinkService.sendFiles(app)
            Toast.makeText(app, when (count) {
                0 -> "Couldn't read that"
                1 -> "Sending to Downloads on ${prefs.macName}"
                else -> "Sending $count files to Downloads on ${prefs.macName}"
            }, Toast.LENGTH_SHORT).show()
            finish()
        }
    }
}
