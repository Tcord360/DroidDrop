package com.photosync.android.controls

import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import androidx.core.content.ContextCompat
import com.photosync.android.Prefs
import com.photosync.android.R
import com.photosync.android.SyncWorker
import com.photosync.android.clip.ClipPrefs
import com.photosync.android.clip.ClipSendActivity
import com.photosync.android.clip.ClipSyncService
import com.photosync.android.control.MacScreenActivity
import com.photosync.android.control.TrackpadActivity
import com.photosync.android.link.LinkPrefs
import com.photosync.android.link.LinkService
import com.photosync.android.link.MacFilesActivity
import com.photosync.android.link.MacInfo
import java.util.concurrent.ConcurrentHashMap

/** Reads [Controls] from the app, and does what's tapped. Reading only looks at what's there: it starts nothing. */
object GlassControls {
    private val icons = ConcurrentHashMap<String, Bitmap>()

    fun now(context: Context): Controls.Now {
        val link = LinkPrefs(context)
        val state = LinkService.state.value
        val info = LinkService.mac.value ?: MacInfo.parse(link.macInfo)
        val clip = ClipPrefs(context)
        val photos = Prefs(context)
        return Controls.Now(
            paired = link.isPaired, on = link.enabled, running = LinkService.isRunning,
            connected = state.connected, bluetooth = state.bluetooth, macName = link.macName,
            locked = info?.locked, files = info?.files != null, dex = info?.dex == true,
            samsung = Build.MANUFACTURER.equals("samsung", ignoreCase = true),
            clipPaired = clip.isPaired, clipOn = clip.enabled, clipConnected = ClipSyncService.state.value.connected,
            photosPaired = photos.isPaired, syncing = SyncWorker.isRunning, lastSync = photos.lastResult,
        )
    }

    fun list(context: Context, withIcons: Boolean = true): Bundle {
        val controls = ArrayList(Controls.all(now(context)).map { c ->
            Bundle().apply {
                putString("id", c.id)
                putString("name", c.name)
                putString("kind", c.kind)
                if (withIcons) putParcelable("icon", icon(context, c.id))
                putInt("color", c.color.toInt())
                putBoolean("on", c.on)
                putFloat("value", 0f)
                putString("status", c.status)
                putBoolean("enabled", c.enabled)
                putBoolean("closesPanel", c.closesPanel)
                putBoolean("needsUnlock", c.needsUnlock)
            }
        })
        return Bundle().apply { putInt("version", 1); putParcelableArrayList("controls", controls) }
    }

    /** [on]: what a toggle should become; null flips it. */
    fun tap(context: Context, id: String?, on: Boolean? = null): Bundle {
        val now = now(context)
        val control = Controls.all(now).find { it.id == id } ?: return result(false, "DroidDrop doesn't have this control")
        if (!control.enabled) return result(false, Controls.whyNot(control, now))
        return when (control.id) {
            Controls.CONNECTION -> connect(context, on ?: !control.on)
            Controls.CLIPBOARD -> opens(context, 1, ClipSendActivity.sendClipboard(context))
            Controls.LOCK_MAC -> { LinkService.lockMac(); result(true) }
            Controls.TRACKPAD -> opens(context, 2, Intent(context, TrackpadActivity::class.java))
            Controls.MAC_SCREEN -> opens(context, 3, Intent(context, MacScreenActivity::class.java))
            Controls.SECOND_DISPLAY -> opens(context, 4,
                Intent(context, MacScreenActivity::class.java).putExtra(MacScreenActivity.EXTRA_DISPLAY, true))
            Controls.MAC_FILES -> opens(context, 5, Intent(context, MacFilesActivity::class.java))
            Controls.SYNC_PHOTOS -> { SyncWorker.syncNow(context); result(true) }
            Controls.DEX -> { LinkService.startDex(); result(true) }
            else -> result(false, "DroidDrop doesn't have this control")
        }
    }

    private fun connect(context: Context, on: Boolean): Bundle {
        LinkPrefs(context).enabled = on
        if (!on) {
            LinkService.stop(context)
            return result(true)
        }
        val started = runCatching { ContextCompat.startForegroundService(context, Intent(context, LinkService::class.java)) }
        // Android may refuse a service from the background. A screen of this app may start it.
        return if (started.isSuccess) result(true) else opens(context, 6, Intent(context, GlassStartActivity::class.java))
    }

    private fun opens(context: Context, request: Int, intent: Intent): Bundle = result(true).apply {
        // Lends what DroidDrop itself may do from the background, on top of what Glass Center may.
        val lend = if (Build.VERSION.SDK_INT >= 34) ActivityOptions.makeBasic()
            .setPendingIntentCreatorBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED).toBundle() else null
        putParcelable("open", PendingIntent.getActivity(context, 7_000 + request, intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE, lend))
    }

    fun result(ok: Boolean, message: String = ""): Bundle = Bundle().apply { putBoolean("ok", ok); putString("message", message) }

    /** 96 x 96, white on nothing. Drawn once. */
    private fun icon(context: Context, id: String): Bitmap = icons.getOrPut(id) {
        val drawable = ContextCompat.getDrawable(context, when (id) {
            Controls.CONNECTION -> R.drawable.sym_laptop_mac
            Controls.CLIPBOARD -> R.drawable.sym_content_paste
            Controls.LOCK_MAC -> R.drawable.sym_lock
            Controls.TRACKPAD -> R.drawable.sym_trackpad_input
            Controls.MAC_SCREEN -> R.drawable.sym_desktop_mac
            Controls.SECOND_DISPLAY -> R.drawable.sym_add_to_queue
            Controls.MAC_FILES -> R.drawable.sym_folder_open
            Controls.SYNC_PHOTOS -> R.drawable.sym_sync
            else -> R.drawable.sym_open_in_new
        })!!.mutate()
        drawable.setTint(Color.WHITE)
        Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888).also {
            drawable.setBounds(8, 8, 88, 88)
            drawable.draw(Canvas(it))
        }
    }
}
