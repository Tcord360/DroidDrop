package com.photosync.android.link

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.storage.StorageManager
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.photosync.android.R
import java.io.File

/** This phone's storage as a disk on the Mac: what Android allows, which folders there are, and serving them. */
object PhoneStorage {
    private const val CHANNEL = "storage"
    private const val NOTIFICATION = 81

    fun isAllowed(context: Context): Boolean =
        if (Build.VERSION.SDK_INT >= 30) Environment.isExternalStorageManager()
        else ContextCompat.checkSelfPermission(context, Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED

    /** Android's own screen with the switch. Before Android 11 it's an ordinary question ([OLD_PERMISSIONS]). */
    fun settings(context: Context): Intent {
        val app = Uri.parse("package:${context.packageName}")
        return if (Build.VERSION.SDK_INT >= 30) Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, app)
        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app)
    }

    val OLD_PERMISSIONS = arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE)

    /** The Mac wants the storage, but Android doesn't allow it yet. */
    fun ask(context: Context, mac: String) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Questions from your Mac", NotificationManager.IMPORTANCE_HIGH))
        nm.notify(NOTIFICATION, NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle("Show this phone's files on $mac?")
            .setContentText("Tap, then turn on DroidDrop.")
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, 2, settings(context), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            .build())
    }

    fun answered(context: Context) = context.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION)

    private fun roots(context: Context): Map<String, File> {
        val internal = mapOf("Internal storage" to Environment.getExternalStorageDirectory())
        if (Build.VERSION.SDK_INT < 30) return internal
        val cards = context.getSystemService(StorageManager::class.java).storageVolumes.filter { !it.isPrimary }
            .mapNotNull { v -> v.directory?.takeIf { it.canRead() }?.let { v.getDescription(context).replace('/', '-') to it } }
        return internal + cards
    }

    /** Where the camera keeps its photos, seen from the Mac. */
    fun cameraPath(context: Context): String = (if (roots(context).size > 1) "Internal storage/" else "") +
        if (File(Environment.getExternalStorageDirectory(), "DCIM/Camera").isDirectory) "DCIM/Camera" else "DCIM"

    /** Answers the Mac's questions about files until it hangs up. */
    fun serve(context: Context, tunnel: StorageTunnel, base: String) {
        val macFiles = File(context.cacheDir, "mac-files")
        DavServer(roots(context), macFiles, base) { file ->
            // So photos turn up in, or disappear from, the phone's gallery.
            MediaScannerConnection.scanFile(context, arrayOf(file.path), null, null)
        }.serve(tunnel.input, tunnel.output)
    }

    /** Keeps the phone awake while the Mac is reading or writing, and half a minute after. */
    class Awake(context: Context) {
        private val lock = context.getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DroidDrop:storage").apply { setReferenceCounted(false) }
        @Volatile private var renewed = 0L

        fun busy() {
            val now = System.nanoTime()
            if (renewed != 0L && now - renewed < 5_000_000_000) return
            renewed = now
            lock.acquire(30_000)
        }

        fun end() { if (lock.isHeld) runCatching { lock.release() } }
    }
}
