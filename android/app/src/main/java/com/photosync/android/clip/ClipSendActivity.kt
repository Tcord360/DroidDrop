package com.photosync.android.clip

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.quicksettings.TileService
import android.widget.Toast
import com.photosync.android.MainActivity
import java.util.UUID

/**
 * An invisible screen that sends something to the Mac and closes: the clipboard (from the
 * Quick Settings tile or the notification) or selected text. Android only lets
 * an app read the clipboard while it's in front, which is why this has to be a screen.
 */
class ClipSendActivity : Activity() {
    companion object {
        private const val ACTION_CLIPBOARD = "com.photosync.android.SEND_CLIPBOARD"
        fun sendClipboard(context: Context): Intent = Intent(context, ClipSendActivity::class.java)
            .setAction(ACTION_CLIPBOARD).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

        /** Puts [text] on the Mac's clipboard. Gives what to tell the person. */
        fun sendText(context: Context, text: String): String {
            ClipSyncService.send(context, Clip(UUID.randomUUID().toString(), Clip.TEXT, "text/plain", text.toByteArray(), System.currentTimeMillis()))
            return sendingMessage(ClipPrefs(context))
        }

        private fun sendingMessage(prefs: ClipPrefs) =
            if (ClipSyncService.state.value.connected) "Copied to ${prefs.macName}" else "Goes to ${prefs.macName} when it's in reach"
    }

    private var handled = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = ClipPrefs(this)
        if (!prefs.isPaired || !prefs.enabled) {
            done("Set up Clipboard sync in DroidDrop first")
            startActivity(Intent(this, MainActivity::class.java))
            return
        }
        val text = when (intent.action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)
            else -> return // the clipboard, once this screen has the focus
        }
        if (text.isNullOrEmpty()) return done("Nothing to send")
        done(sendText(applicationContext, text.toString()))
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || handled) return
        handled = true
        val pending = ClipboardIO.read(this, automatic = false) ?: return done("The clipboard is empty")
        val prefs = ClipPrefs(this)
        prefs.lastClipTime = pending.time
        Thread {
            val clip = runCatching { pending.load(applicationContext) }.getOrNull()
            if (clip != null) ClipSyncService.send(applicationContext, clip)
            runOnUiThread { done(if (clip != null) sendingMessage(prefs) else "Couldn't read that, or it's too big") }
        }.start()
    }

    private fun done(message: String) {
        handled = true
        Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        finish()
    }
}

/** "Send clipboard" in Quick Settings. */
class ClipTileService : TileService() {
    override fun onClick() {
        val intent = ClipSendActivity.sendClipboard(this)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 3, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION", "StartActivityAndCollapseDeprecated")
            startActivityAndCollapse(intent)
        }
    }
}
